import CryptoKit
import Foundation

/// 看看鸭 kankanya rc 线（普通画质兜底）：只取 rc（地址3）一条线。
///
/// 定位：普通画质线，韩剧最高 1080P（上游按片换，byteimg/移动云/
/// 365yg/腾讯/死链都出现过），放 1080P 档最后兜底，排在其他
/// 1080P 线之后；不进 4K 档。明确屏蔽 rh（地址8，假源：1×1 PNG
/// 填充的 customHls）和 rf（地址6，上游已停），其他线（rb/re/
/// ff/lz/bf/yz 等 CMS 线播单大面积 403/404）也一律不取，只认
/// player_aaaa 的 from == "rc"。rc 本身有死链和 16 秒片段概率，
/// 解析失败/解出占位都回 nil，梯子继续往下走，不黑屏、不卡死。
///
/// 链路（纯算法，无登录无付费，记录
/// ~/workspace/korean-4k/reverse-others/kankanya.md §3）：
///   镜像逐个试（.me/.fun/.tv/.la/.art/.cc 走 kkyplayer，.pro 走
///   yaplay）；GET /static/js/playerconfig.js 免验证发现 parse
///   路径（index.php → api.php），发现失败用各镜像默认路径；
///   过门：GET 首页若是宝塔人机验证页，从验证页 JS 现取 62 字符表
///   （不硬编码原文），POST /robot.php（value=encrypt(当前页 URL)、
///   token=encrypt(base64(Unix 秒))，encrypt = 表内右移 3 + 每字
///   前后随机填充 + base64），存 PHPSESSID cookie 供页面请求；
///   搜索 /search/-------------.html?wd=&page=1 → TitleMatch 选片；
///   详情找全部 /play/{id}-{sid}-{集}.html，逐 sid（页面出现顺序）
///   取播放页 player_aaaa，只接受 from=rc，url 按 encrypt 字段
///   解一层得 vid；POST api.php 只交 vid（无 cookie/无 Referer/
///   无签名，vid 即凭证），先判 code==200（403 是 vid 过期，
///   重取播放页 vid 再试一次），data.url 按 urlmode 用
///   Decode1/Decode2 纯算法解出直链。
///
/// 62 字符表同时供 robot encrypt 与 Decode2 用，必须拿到：首页
/// 已是真站（该镜像没挂验证）时先不强求——后续搜索/详情/播放页
/// 若回验证页，getPage 会现取表过门；真到 Decode2 还没表，再去
/// 其他镜像首页的验证页取表（同一张表，跨镜像共用并缓存）。
/// 实在取不到表，该镜像失败、换下一个。
///
/// 媒体请求不要带 Referer（抖音系 CDN 带站内 Referer 回 403、
/// 不带才 206）——那是播放器侧的事，这里只返回 URL，调用方
/// 播放时只带普通 UA。解出的直链时效短（签名 15 分钟–24 小时），
/// 播前现解析、不可缓存。
enum KankanyaSource {
    private struct Mirror {
        let base: String
        /// playerconfig 发现失败时的默认解析端点。
        let defaultAPIPath: String
    }

    /// 镜像候选（顺序即尝试顺序）：.me 本轮全链实测过，排第一；
    /// .pro 是 yaplay 解析器，其余是 kkyplayer。
    private static let mirrors: [Mirror] = [
        Mirror(base: "https://www.kankanya.me", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.fun", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.tv", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.la", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.art", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.cc", defaultAPIPath: "/kkyplayer/api.php"),
        Mirror(base: "https://www.kankanya.pro", defaultAPIPath: "/yaplay/api.php"),
    ]

    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 "
        + "Mobile/15E148 Safari/604.1"

    /// 严格百分号编码的放行集（只放 ASCII 非保留字）：片名中文、
    /// vid 里的 +/=、encrypt 出的 base64 都必须编码，否则 + 被
    /// 服务端当空格解。注意不能用 CharacterSet.alphanumerics，
    /// 它含中文等 Unicode 字母，会把片名原样留在 URL 里。
    private static let percentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static let base64Alphabet = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    /// cookie 手工按镜像管（存 PHPSESSID、逐请求带），关掉共享
    /// cookie 库，避免镜像之间串会话、或旧会话让首页直接是真站
    /// 却拿不到 62 字符表。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 15
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    struct SearchHit {
        let id: String
        let name: String
        let year: String?
    }

    /// 一次 resolve 内跨镜像共享的状态：62 字符表（同一张表，
    /// 哪个镜像的验证页先取到就缓存给后面用）。
    private final class SharedState {
        var table: [UInt8]?
    }

    /// 单个镜像的尝试上下文：解析端点、过门 cookie、全局截止时间。
    private final class MirrorContext {
        let mirror: Mirror
        let shared: SharedState
        let deadline: Date
        var apiURL: String
        var cookie: String?

        init(mirror: Mirror, shared: SharedState, deadline: Date) {
            self.mirror = mirror
            self.shared = shared
            self.deadline = deadline
            self.apiURL = mirror.base + mirror.defaultAPIPath
        }

        var table: [UInt8]? {
            get { shared.table }
            set { shared.table = newValue }
        }
    }

    private struct HTTPResult {
        let status: Int
        let data: Data
        let setCookie: String?
    }

    /// 解析入口：逐个镜像试 rc 线，第一个解出直链的返回。
    /// 总超时约 35 秒；全部镜像失败/没这部片/无 rc 线都回 nil
    ///（梯子继续往下走）。allowCam=false（默认）时枪版标题不取。
    static func resolve(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false
    ) async -> String? {
        await withTimeout(35) {
            let shared = SharedState()
            // fetch 的单请求超时按剩余时间收紧，留 1 秒给解码收尾。
            let deadline = Date().addingTimeInterval(34)
            for mirror in mirrors {
                if Date() >= deadline { break }
                do {
                    return try await resolveOnMirror(
                        mirror, shared: shared, deadline: deadline,
                        title: title, year: year,
                        partIndex: max(partIndex, 0), allowCam: allowCam)
                } catch {
                    continue  // 单镜像失败换下一个，总超时内继续
                }
            }
            throw QualityError.notFound
        }
    }

    /// 单镜像全链：发现解析端点 → 首页过门 → 搜索选片 → 详情
    /// 逐 sid 找 rc → 播放页 vid → POST api.php 解直链。
    private static func resolveOnMirror(
        _ mirror: Mirror, shared: SharedState, deadline: Date,
        title: String, year: String?, partIndex: Int, allowCam: Bool
    ) async throws -> String {
        let ctx = MirrorContext(mirror: mirror, shared: shared, deadline: deadline)
        ctx.apiURL = await discoverAPIURL(ctx) ?? mirror.base + mirror.defaultAPIPath
        // 首页过门（已是真站则直接过；网络失败说明镜像基本死了，
        // 抛错换下一个，不再浪费搜索请求）。
        _ = try await getPage(ctx, path: "/", referer: nil)
        let hits = try await search(ctx, title: title)
        guard let hit = TitleMatch.pick(
            hits, name: \.name, year: \.year, title: title, videoYear: year,
            allowCam: allowCam)
        else { throw QualityError.notFound }
        let lines = try await detailLines(ctx, vodId: hit.id)
        for line in lines {
            let episodes = line.episodes
            let episode: Int
            if episodes.count == 1 {
                episode = episodes[0]  // 单集（电影）取唯一集
            } else if partIndex < episodes.count {
                episode = episodes[partIndex]
            } else {
                // 集数不足 partIndex：不 clamp 到最后一集播错集，
                // 这条线失败（若是 rc 也一样），继续看下一条 sid。
                continue
            }
            do {
                if let url = try await playLine(
                    ctx, vodId: hit.id, sid: line.sid, episode: episode)
                {
                    return url
                }
            } catch {
                // 单条 sid 网络失败不拖死整个镜像，继续下一条；
                // 总预算耗尽才抛错换镜像。
                if Date() >= deadline { throw error }
                continue
            }
        }
        throw QualityError.notFound
    }

    // MARK: - 解析端点发现 / 过门

    /// GET /static/js/playerconfig.js（免验证、不带 cookie）取
    /// player_list 里任一源的 parse 字段，index.php 换 api.php
    /// 即取流端点；镜像换解析器名也能自动发现。失败回 nil，
    /// 调用方用镜像默认路径，不因此判镜像死。
    private static func discoverAPIURL(_ ctx: MirrorContext) async -> String? {
        guard let result = try? await fetch(
            ctx, urlString: ctx.mirror.base + "/static/js/playerconfig.js",
            cookie: nil, referer: nil, timeoutCap: 4),
            (200..<300).contains(result.status)
        else { return nil }
        let js = htmlString(result.data)
        // playerconfig 是 JSON 形态 "parse":"\/kkyplayer\/index.php?vid="，
        // parse 两边带引号，旧正则 parse\s*: 匹配不到、发现恒失败。
        for raw in regexCaptures(pattern: #""?parse"?\s*:\s*["']([^"']+)["']"#, in: js) {
            let parse = raw.replacingOccurrences(of: "\\/", with: "/")
            guard parse.contains("index.php") else { continue }
            var path = parse.components(separatedBy: "?").first ?? parse
            path = path.replacingOccurrences(of: "index.php", with: "api.php")
            if path.hasPrefix("http") { return path }
            if path.hasPrefix("/") { return ctx.mirror.base + path }
            return ctx.mirror.base + "/" + path
        }
        return nil
    }

    /// GET 页面（带过门 cookie）：回验证页就现取 62 表过门、
    /// 带新 cookie 重请求一次；仍是验证页或非 2xx 抛错。
    /// 搜索/详情/播放页会话过期回验证页时也走这里重过门一次。
    private static func getPage(
        _ ctx: MirrorContext, path: String, referer: String?
    ) async throws -> String {
        let urlString = ctx.mirror.base + path
        var result = try await fetch(
            ctx, urlString: urlString, cookie: ctx.cookie, referer: referer)
        updateCookie(ctx, result)
        var html = htmlString(result.data)
        if isGatePage(html) {
            try await passGate(ctx, gateHTML: html, pageURL: urlString)
            result = try await fetch(
                ctx, urlString: urlString, cookie: ctx.cookie, referer: referer)
            updateCookie(ctx, result)
            html = htmlString(result.data)
            if isGatePage(html) { throw QualityError.invalidResponse }
        }
        guard (200..<300).contains(result.status), !html.isEmpty else {
            throw QualityError.invalidResponse
        }
        return html
    }

    /// 验证页判定：含 robot.php，且有「人机验证」字样或能取到
    /// 62 字符表（真站页面不会引用 robot.php）。
    private static func isGatePage(_ html: String) -> Bool {
        html.contains("robot.php")
            && (html.contains("人机验证") || extractTable(html) != nil)
    }

    /// 从验证页 JS 现取 62 字符表：引号包住的 62 位字母数字串，
    /// 且 62 个字符互不重复（表是字母数字的一个排列；借此跳过
    /// 页面里其他同长度的 token）。原文不硬编码进包。
    private static func extractTable(_ html: String) -> [UInt8]? {
        for candidate in regexCaptures(
            pattern: #"["']([A-Za-z0-9]{62})["']"#, in: html)
        {
            let bytes = [UInt8](candidate.utf8)
            if bytes.count == 62, Set(bytes).count == 62 {
                return bytes
            }
        }
        return nil
    }

    /// POST /robot.php 过门：value=encrypt(当前页完整 URL)、
    /// token=encrypt(base64(Unix 秒))。成功回 {"msg":"ok"} +
    /// PHPSESSID cookie；这里不强判 msg，以重请求拿到真站为准。
    private static func passGate(
        _ ctx: MirrorContext, gateHTML: String, pageURL: String
    ) async throws {
        guard let table = extractTable(gateHTML) else {
            throw QualityError.invalidResponse
        }
        ctx.table = table
        let seconds = String(Int(Date().timeIntervalSince1970))
        let value = encrypt(pageURL, table: table)
        let token = encrypt(
            Data(seconds.utf8).base64EncodedString(), table: table)
        let body = "value=\(percentEncode(value))&token=\(percentEncode(token))"
        let result = try await fetch(
            ctx, urlString: ctx.mirror.base + "/robot.php",
            method: "POST", body: body,
            contentType: "application/x-www-form-urlencoded",
            cookie: ctx.cookie, referer: pageURL)
        updateCookie(ctx, result)
    }

    /// robot encrypt：逐字符在 62 表中右移 3 位（模 62），不在表
    /// 中的字符原样；每字符前后各插一个表中随机字符；拼串 base64。
    /// Decode2 是它的逆（取中间字左移 3）。
    private static func encrypt(_ string: String, table: [UInt8]) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(string.utf8.count * 3)
        for byte in string.utf8 {
            let code = table.firstIndex(of: byte).map { table[($0 + 3) % 62] } ?? byte
            out.append(table[Int.random(in: 0..<62)])
            out.append(code)
            out.append(table[Int.random(in: 0..<62)])
        }
        return Data(out).base64EncodedString()
    }

    /// Decode2 还没表时的兜底取表：去其他镜像首页（不带 cookie
    /// 必然回验证页）现取。同一张表跨镜像共用；都取不到回 nil，
    /// 该镜像失败。首页已是真站、且搜索/详情/播放页也没回过
    /// 验证页时才会走到这里（urlmode=1 时根本不需要表）。
    private static func fetchTableFallback(_ ctx: MirrorContext) async -> [UInt8]? {
        if let table = ctx.table { return table }
        // 已实测首页回验证页的镜像排前面，少白跑请求。
        let knownGated = [
            "https://www.kankanya.cc", "https://www.kankanya.pro",
            "https://www.kankanya.me",
        ]
        let candidates = mirrors.sorted {
            (knownGated.firstIndex(of: $0.base) ?? knownGated.count)
                < (knownGated.firstIndex(of: $1.base) ?? knownGated.count)
        }
        for mirror in candidates where mirror.base != ctx.mirror.base {
            if Date() >= ctx.deadline { break }
            guard let result = try? await fetch(
                ctx, urlString: mirror.base + "/",
                cookie: nil, referer: nil, timeoutCap: 4),
                let table = extractTable(htmlString(result.data))
            else { continue }
            ctx.table = table
            return table
        }
        return nil
    }

    // MARK: - 搜索 / 详情

    /// GET /search/-------------.html?wd={片名}&page=1（带 cookie；
    /// 回验证页由 getPage 重过门一次）。搜索页 HTML 结构未实抓
    /// 定型，按宽容正则解析 detail 链接附近的标题/年份。
    private static func search(
        _ ctx: MirrorContext, title: String
    ) async throws -> [SearchHit] {
        let path = "/search/-------------.html?wd=\(percentEncode(title))&page=1"
        let html = try await getPage(
            ctx, path: path, referer: ctx.mirror.base + "/")
        return parseSearchHits(html)
    }

    /// 宽容解析搜索结果：每个 /detail/{id}.html 首次出现处起、
    /// 到下一个不同 id 出现处（上限约 3500 字）为该条的窗口，
    /// 窗口内按优先级找标题（class 带 title 的元素文本 → detail
    /// 锚文本 → title/alt 属性 → h2/h3 文本），年份取窗口内
    /// 第一个四位年份。找不到标题的条目丢弃，不拿搜索词冒充。
    private static func parseSearchHits(_ html: String) -> [SearchHit] {
        let ns = html as NSString
        guard let regex = try? NSRegularExpression(
            pattern: #"/detail/([A-Za-z0-9]+)\.html"#)
        else { return [] }
        let matches = regex.matches(
            in: html, range: NSRange(location: 0, length: ns.length))
        var occurrences: [(id: String, location: Int)] = []
        for match in matches where match.numberOfRanges > 1 {
            occurrences.append(
                (id: ns.substring(with: match.range(at: 1)),
                 location: match.range.location))
        }
        var hits: [SearchHit] = []
        var seen = Set<String>()
        for (index, occurrence) in occurrences.enumerated() {
            guard seen.insert(occurrence.id).inserted else { continue }
            // 窗口起点回退到锚标签开头（title 属性可能在 href 前）。
            var start = occurrence.location
            let backStart = max(0, occurrence.location - 300)
            let anchor = ns.range(
                of: "<a", options: .backwards,
                range: NSRange(location: backStart, length: occurrence.location - backStart))
            if anchor.location != NSNotFound { start = anchor.location }
            var end = min(ns.length, start + 3500)
            for later in occurrences[(index + 1)...] where later.id != occurrence.id {
                end = min(end, later.location)
                break
            }
            guard end > start else { continue }
            let window = ns.substring(
                with: NSRange(location: start, length: end - start))
            guard let name = extractTitle(window: window, vodId: occurrence.id)
            else { continue }
            let year = firstMatch(
                pattern: #"(?:^|[^0-9])((?:19|20)[0-9]{2})(?:[^0-9]|$)"#,
                in: window)
            hits.append(SearchHit(id: occurrence.id, name: name, year: year))
        }
        return hits
    }

    /// 窗口内找标题：逐个模式试、逐个候选验（去标签去空白、
    /// 解 HTML 实体），跳过按钮文案和纯数字。
    private static func extractTitle(window: String, vodId: String) -> String? {
        let patterns = [
            #"class="[^"]*title[^"]*"[^>]*>(?:\s*<[^>]+>)*\s*([^<]+)"#,
            #"<a[^>]*href="/detail/\#(vodId)\.html"[^>]*>([^<]+)</a>"#,
            #"title\s*=\s*"([^"]+)""#,
            #"alt\s*=\s*"([^"]+)""#,
            #"<h[23][^>]*>(?:\s*<[^>]+>)*\s*([^<]+)"#,
        ]
        let blocked: Set<String> = [
            "立即播放", "播放", "详情", "查看详情", "更多",
            "HD", "SD", "4K", "1080P", "720P", "蓝光", "高清", "超清",
        ]
        for pattern in patterns {
            for candidate in regexCaptures(pattern: pattern, in: window) {
                let name = cleanText(candidate)
                if name.isEmpty || blocked.contains(name.uppercased()) { continue }
                if name.allSatisfy({ $0.isNumber }) { continue }
                // 集数备注（更新至12集/全12集）不是标题。
                if name.contains("更新至") { continue }
                if name.range(
                    of: #"^(?:全|第)?[0-9]+集$"#, options: .regularExpression) != nil
                { continue }
                return name
            }
        }
        return nil
    }

    /// 去标签、解常见 HTML 实体、压空白。
    private static func cleanText(_ raw: String) -> String {
        var text = raw.replacingOccurrences(
            of: #"<[^>]+>"#, with: " ", options: .regularExpression)
        for (entity, replacement) in [
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// GET /detail/{id}.html → 全部线路：(sid, 集号列表) 按 sid
    /// 在页面首次出现的顺序，集号去重升序（partIndex 按此取集）。
    private static func detailLines(
        _ ctx: MirrorContext, vodId: String
    ) async throws -> [(sid: Int, episodes: [Int])] {
        let html = try await getPage(
            ctx, path: "/detail/\(vodId).html", referer: ctx.mirror.base + "/")
        var order: [Int] = []
        var bySid: [Int: [Int]] = [:]
        for (sidText, episodeText) in allMatches(
            pattern: #"/play/\#(vodId)-([0-9]+)-([0-9]+)\.html"#, in: html)
        {
            guard let sid = Int(sidText), let episode = Int(episodeText)
            else { continue }
            if bySid[sid] == nil {
                bySid[sid] = []
                order.append(sid)
            }
            if bySid[sid]?.contains(episode) == false {
                bySid[sid]?.append(episode)
            }
        }
        return order.map { (sid: $0, episodes: (bySid[$0] ?? []).sorted()) }
    }

    // MARK: - 播放页 vid / POST api.php

    /// 一条 sid 的取流：播放页 player_aaaa 只接受 from=rc
    ///（rh 假源、rf 已停、其他线全部屏蔽，直接跳过该 sid）；
    /// POST api.php 先判 code，403（vid 过期）重取播放页 vid
    /// 再试一次；解出 http 地址且不是百度占位才返回。
    private static func playLine(
        _ ctx: MirrorContext, vodId: String, sid: Int, episode: Int
    ) async throws -> String? {
        for attempt in 0...1 {
            let html = try await getPage(
                ctx, path: "/play/\(vodId)-\(sid)-\(episode).html",
                referer: ctx.mirror.base + "/detail/\(vodId).html")
            guard let player = parsePlayerAAAA(html),
                qualityStringValue(player["from"]) == "rc",
                let rawURL = qualityStringValue(player["url"]),
                let vid = decodeVID(
                    rawURL, encrypt: qualityStringValue(player["encrypt"]) ?? "0"),
                !vid.isEmpty
            else { return nil }
            let (code, data) = try await postAPI(ctx, vid: vid)
            if code == 403 {
                if attempt == 0 { continue }  // vid 过期：重取再试一次
                return nil
            }
            guard code == 200, let data,
                let encodedURL = qualityStringValue(data["url"])
            else { return nil }
            let decoded: String?
            switch qualityStringValue(data["urlmode"]).flatMap(Int.init) {
            case 2:
                if let table = await fetchTableFallback(ctx) {
                    decoded = decode2(encodedURL, table: table)
                } else {
                    decoded = nil  // 取不到 62 表，该镜像失败
                }
            case 1:
                decoded = decode1(encodedURL)
            default:
                decoded = encodedURL  // 其他/缺失 urlmode 当明文
            }
            guard let url = decoded, isPlayableURL(url) else { return nil }
            return url
        }
        return nil
    }

    /// 播放页内嵌 player_aaaa={...} JSON（结尾 } 直接接
    /// </script> 无分号）：从第一个 { 起括号配平（认字符串与
    /// 转义）截出 JSON 再解析。
    private static func parsePlayerAAAA(_ html: String) -> [String: Any]? {
        guard let marker = html.range(of: "player_aaaa=")
            ?? html.range(of: "player_aaaa"),
            let brace = html[marker.upperBound...].firstIndex(of: "{")
        else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var end: String.Index?
        for index in html[brace...].indices {
            let char = html[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else if char == "\"" {
                inString = true
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 {
                    end = index
                    break
                }
            }
        }
        guard let end,
            let object = try? JSONSerialization.jsonObject(
                with: Data(String(html[brace...end]).utf8)),
            let player = object as? [String: Any]
        else { return nil }
        return player
    }

    /// player_aaaa.url 解一层得 vid：encrypt 0 明文 / 1 base64 /
    /// 2 base64 反转（反转串再 base64 解；解不出再试先解后反转）。
    private static func decodeVID(_ raw: String, encrypt: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch encrypt {
        case "1":
            return base64Bytes(value).map(latin1String)
        case "2":
            // 标准形是反转串再 base64 解；解出的 vid 应是 base64
            // 字符集令牌，不像令牌再试先解后反转。
            let primary = base64Bytes(String(value.reversed())).map(latin1String)
            if let primary, isTokenLike(primary) { return primary }
            if let bytes = base64Bytes(value) {
                let fallback = String(latin1String(bytes).reversed())
                if isTokenLike(fallback) { return fallback }
            }
            return primary
        default:
            return value
        }
    }

    /// vid 是 base64 字符集的不透明令牌（r 系长 224）。
    private static func isTokenLike(_ string: String) -> Bool {
        !string.isEmpty && string.utf8.allSatisfy {
            base64Alphabet.contains($0)
                || $0 == UInt8(ascii: "=") || $0 == UInt8(ascii: "-")
                || $0 == UInt8(ascii: "_")
        }
    }

    /// POST api.php，表单只有 vid（严格百分号编码）。实测无
    /// cookie、无 Referer、无签名均可，vid 本身即凭证；若回包
    /// 是验证页（该镜像 api 也挂了门），带过门 cookie 重试一次。
    /// 返回 (code, data)：code 403 时 data.url 是百度占位，
    /// 调用方须先判 code 再解，绝不能直接解了播。
    private static func postAPI(
        _ ctx: MirrorContext, vid: String
    ) async throws -> (code: Int?, data: [String: Any]?) {
        let body = "vid=\(percentEncode(vid))"
        var result = try await fetch(
            ctx, urlString: ctx.apiURL, method: "POST", body: body,
            contentType: "application/x-www-form-urlencoded",
            cookie: nil, referer: nil)
        if ctx.cookie != nil, isGatePage(htmlString(result.data)) {
            result = try await fetch(
                ctx, urlString: ctx.apiURL, method: "POST", body: body,
                contentType: "application/x-www-form-urlencoded",
                cookie: ctx.cookie, referer: nil)
        }
        guard let top = try? JSONSerialization.jsonObject(with: result.data)
            as? [String: Any]
        else { return (nil, nil) }
        return (
            code: qualityStringValue(top["code"]).flatMap(Int.init),
            data: top["data"] as? [String: Any]
        )
    }

    /// 解出地址可用性：http(s) 开头、无空格、host 非空，且不是
    /// 百度占位（死链/vid 过期时解出的就是它，判死换线）。
    private static func isPlayableURL(_ url: String) -> Bool {
        guard url.hasPrefix("http://") || url.hasPrefix("https://"),
            !url.contains(" ")
        else { return false }
        let afterScheme = url.dropFirst(url.hasPrefix("https://") ? 8 : 7)
        guard let first = afterScheme.first,
            first != "/", first != ":", first != "?", first != "#",
            let host = afterScheme.split(
                whereSeparator: { $0 == "/" || $0 == ":" || $0 == "?" || $0 == "#" }
            ).first.map({ $0.lowercased() }), !host.isEmpty
        else { return false }
        return !host.contains("baidu") && !host.contains("bdstatic")
    }

    // MARK: - Decode1 / Decode2（纯算法，latin1 字节语义用 [UInt8]）

    /// urlmode=2：base64 解后按 latin1 看字节，取下标 1、4、7…
    ///（每 3 字取第 2 个，encrypt 的随机填充位跳过），字符在
    /// 62 表中的下标左移 3（(idx+59)%62），不在表中原样保留。
    private static func decode2(_ encoded: String, table: [UInt8]) -> String? {
        guard let raw = base64Bytes(encoded) else { return nil }
        var indexOf: [UInt8: Int] = [:]
        for (index, byte) in table.enumerated() { indexOf[byte] = index }
        var out: [UInt8] = []
        out.reserveCapacity(raw.count / 3 + 1)
        for position in stride(from: 1, to: raw.count, by: 3) {
            let byte = raw[position]
            if let index = indexOf[byte] {
                out.append(table[(index + 59) % 62])
            } else {
                out.append(byte)
            }
        }
        return latin1String(out)
    }

    /// urlmode=1：base64 解后与 md5("test") 的 32 位小写 hex 串
    /// 逐字节异或（key 循环），结果按 latin1 转串再 base64 解得
    /// 文本，按 / 切三段：段1、段2 各 base64 解后 JSON 解析得
    /// 两张字符置换表 A、B，段3（余下以 / 拼回）base64 解得
    /// 密文 C；逐字在 B 中找下标 j 输出 A[j]，找不到原样。
    /// 置换表随包下发、无固定密钥，唯一常量是 md5("test")。
    private static func decode1(_ encoded: String) -> String? {
        guard let raw = base64Bytes(encoded) else { return nil }
        let key = [UInt8](
            Insecure.MD5.hash(data: Data("test".utf8))
                .map { String(format: "%02x", $0) }
                .joined().utf8)
        guard key.count == 32 else { return nil }
        let xored = raw.enumerated().map { $0.element ^ key[$0.offset % key.count] }
        // Python 侧是 xored 按 latin1 转串再 base64 解（非字母表
        // 字符被丢弃）；这里直接在字节上过滤字母表，等价且避开
        // String 编码坑。
        guard let threeBytes = base64Bytes(latin1String(xored)) else { return nil }
        let three = String(decoding: threeBytes, as: UTF8.self)
            .split(separator: "/", omittingEmptySubsequences: false)
        guard three.count >= 3,
            let tableA = permutationTable(String(three[0])),
            let tableB = permutationTable(String(three[1])),
            let cipherBytes = base64Bytes(three[2...].joined(separator: "/"))
        else { return nil }
        // B 元素是单字符字符串时才可能命中 C 的逐字查找（多字节
        // 字符按 Character 计，仍是单字）；同字多次出现取首次
        // 下标（与 Python list.index 一致），j 越界不映射。
        var mapping: [Character: String] = [:]
        for (index, element) in tableB.enumerated() where index < tableA.count {
            let chars = Array(element)
            if chars.count == 1, mapping[chars[0]] == nil {
                mapping[chars[0]] = tableA[index]
            }
        }
        let cipher = String(decoding: cipherBytes, as: UTF8.self)
        return cipher.map { mapping[$0] ?? String($0) }.joined()
    }

    /// 置换表段：base64 解后 JSON 数组，元素转字符串（字符串
    /// 原样、数字转文本、其他留空占位保下标对齐）。
    private static func permutationTable(_ segment: String) -> [String]? {
        guard let bytes = base64Bytes(segment),
            let object = try? JSONSerialization.jsonObject(with: Data(bytes)),
            let array = object as? [Any]
        else { return nil }
        return array.map { qualityStringValue($0) ?? "" }
    }

    /// 宽容 base64 解码到字节：只留字母表字符（丢弃填充与
    /// latin1 杂字节，与 Python b64decode 非严格模式一致），
    /// 再补齐填充。长度模 4 余 1 是非法 base64，回 nil。
    private static func base64Bytes(_ string: String) -> [UInt8]? {
        var filtered = [UInt8](string.utf8).filter { base64Alphabet.contains($0) }
        if filtered.count % 4 == 1 { return nil }
        while filtered.count % 4 != 0 {
            filtered.append(UInt8(ascii: "="))
        }
        guard let data = Data(
            base64Encoded: String(decoding: filtered, as: UTF8.self))
        else { return nil }
        return [UInt8](data)
    }

    /// latin1 字节转串：每字节即同码点字符，不走 UTF-8 解码，
    /// 避免高位字节被替换成 U+FFFD 破坏后续 base64/映射。
    private static func latin1String(_ bytes: [UInt8]) -> String {
        String(bytes.map { Character(UnicodeScalar($0)) })
    }

    // MARK: - HTTP / 小工具

    /// 单请求：超时按全局剩余时间收紧（上限 timeoutCap 秒），
    /// 剩余不足直接抛超时，不让尾巴请求拖过总预算。
    private static func fetch(
        _ ctx: MirrorContext, urlString: String,
        method: String = "GET", body: String? = nil,
        contentType: String? = nil, cookie: String?, referer: String?,
        timeoutCap: Double = 6
    ) async throws -> HTTPResult {
        let remaining = ctx.deadline.timeIntervalSinceNow
        guard remaining > 0.3 else { throw QualityError.timeout }
        guard let url = URL(string: urlString) else {
            throw QualityError.invalidResponse
        }
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: min(timeoutCap, remaining))
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let referer {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        if let body {
            request.httpBody = Data(body.utf8)
            if let contentType {
                request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            }
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QualityError.invalidResponse
        }
        return HTTPResult(
            status: http.statusCode, data: data,
            setCookie: http.value(forHTTPHeaderField: "Set-Cookie"))
    }

    /// 任一响应带 PHPSESSID 就更新过门 cookie（验证页先发的
    /// 会话、robot 成功后换发的会话都以最新为准）。
    private static func updateCookie(_ ctx: MirrorContext, _ result: HTTPResult) {
        guard let setCookie = result.setCookie,
            let value = firstMatch(
                pattern: #"PHPSESSID=([^;,]+)"#, in: setCookie),
            !value.isEmpty
        else { return }
        ctx.cookie = "PHPSESSID=\(value)"
    }

    private static func percentEncode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: percentAllowed) ?? string
    }

    /// HTML 字节转串：UTF-8 优先，失败按 latin1 兜底（正则要
    /// 找的都是 ASCII 标记，标题乱码时 TitleMatch 自然不命中）。
    private static func htmlString(_ data: Data) -> String {
        String(data: data, encoding: .utf8) ?? latin1String([UInt8](data))
    }

    /// 正则全部匹配的第 1 组。
    private static func regexCaptures(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                let capture = Range(match.range(at: 1), in: text)
            else { return nil }
            return String(text[capture])
        }
    }
}
