import CryptoKit
import Foundation

/// 好好看 hhkan2 超清2 线（v1.0.28）：韩剧 1080P 兜底。
///
/// 实测（2026-12-16，本机直连）：站方两条标“秒播/4K”的线都是虚标——
/// 超清2（线路组 41）三部韩剧第 1 集全是 1920×1080 H.264
///（《梦响年代》约 2.81Mbps、《请回答1988》约 2.62Mbps、
/// 《鱿鱼游戏第一季》约 1.90Mbps，总码率含音频），不是 4K、也不是
/// H.265；另一条“4K”线（线路组 35）网页端 src 为空、弹
/// “当前线路仅供APP端观看”，网页 API 里也没有取播放地址的接口，
/// 提不出来，不接。所以这里只接超清2、只放 1080P 档，绝不冒充 4K。
///
/// 链路（全是网页 HTML，没有签名接口）：
///   搜索：GET / 取隐藏字段 t → GET /search?k={片名}&t={t}
///         （不带 t 搜不到结果）→ 解析 /detail/{id}.html + 标题/年份；
///   详情：GET /detail/{id}.html → 取线路组 41 的选集链接
///         /play/{id}-41-{集id}.html（按 data-index 排序）；
///   播放：GET 选集页 → HTML 里 playSource.src 就是带签名的 m3u8
///         直链（路径含 /1920/），无 Referer 校验、证书有效，
///         播放器可直接播；302 跳到 CDN 节点由播放器自己跟。
///
/// cdndefend 验证：全站先回 HTTP 850 挑战页（JS SHA1 工作量证明：
/// 找 i 使 SHA1(种子+i) 的第 n1、n1+1 字节等于目标值，n1 是种子
/// 首位十六进制数），解出后带 cdndefend_js_cookie 重请求即过。
/// 种子与出口 IP 绑定——请求必须同 IP（App 在用户手机上天然同 IP，
/// 且 URLSession 复用连接），换 IP 带旧 cookie 仍回 850。
/// 这里在 Swift 里复现 PoW（期望约 6.5 万次 SHA1，毫秒级），
/// 不需要浏览器；解不出/超时/没这部片都回 nil，梯子自动往下一
/// rung 走，不黑屏、不报错卡死。
enum HhkanSource {
    static let base = "https://www.hhkan2.com"

    /// 超清2 的线路组号（详情页选集链接 /play/{id}-41-{集id}.html）。
    /// “4K”线是组 35，网页端仅供 APP、src 为空，不接（见上）。
    private static let sourceGroup = "41"

    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 "
        + "Mobile/15E148 Safari/604.1"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }()

    /// 已解出的 cdndefend cookie（与出口 IP 绑定，换网后失效，
    /// 失效时请求会再回 850，重新解一次即可）。并发写无害。
    private static var defendCookie: String?

    struct SearchHit {
        let id: String
        let name: String
        let year: String?
    }

    /// 1080P 解析入口：搜索 → 详情取超清2 选集 → 播放页取 m3u8。
    /// 30 秒封顶；超时/无结果/解析失败都回 nil（梯子继续往下走）。
    static func resolve1080(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false
    ) async -> String? {
        await withTimeout(30) {
            let hits = try await search(title: title)
            guard let hit = TitleMatch.pick(
                hits, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam)
            else { throw QualityError.notFound }
            let episodeIDs = try await detailEpisodes(vodId: hit.id)
            guard !episodeIDs.isEmpty else { throw QualityError.notFound }
            let episodeID = episodeIDs[min(max(partIndex, 0), episodeIDs.count - 1)]
            return try await playURL(vodId: hit.id, episodeID: episodeID)
        }
    }

    // MARK: - 搜索 / 详情 / 播放页

    /// GET / 取搜索隐藏字段 t，再 GET /search?k=&t= 解析结果。
    /// 结果项：<a href="/detail/{id}.html" class="search-result-item">
    /// 内含 <div class="title">片名</div> 与 tags 首个 span 年份。
    private static func search(title: String) async throws -> [SearchHit] {
        let home = try await getHTML("/")
        guard let token = firstMatch(
            pattern: #"name="t"\s+value="([^"]+)""#, in: home)
        else { throw QualityError.invalidResponse }
        // t 是 base64（含 + / =），必须严格百分号编码，
        // 否则 + 会被服务端当空格解、搜索失效。
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encodedTitle = title.addingPercentEncoding(withAllowedCharacters: allowed),
            let encodedToken = token.addingPercentEncoding(withAllowedCharacters: allowed)
        else { throw QualityError.invalidResponse }
        let html = try await getHTML("/search?k=\(encodedTitle)&t=\(encodedToken)")
        let pattern =
            #"<a href="/detail/(\d+)\.html" class="search-result-item">[\s\S]*?<div class="title">([^<]+)</div>[\s\S]*?<div class="tags">\s*<span>(\d{4})</span>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw QualityError.invalidResponse
        }
        let range = NSRange(html.startIndex..., in: html)
        var seen = Set<String>()
        return regex.matches(in: html, range: range).compactMap { match in
            guard match.numberOfRanges > 3,
                let idRange = Range(match.range(at: 1), in: html),
                let nameRange = Range(match.range(at: 2), in: html),
                let yearRange = Range(match.range(at: 3), in: html)
            else { return nil }
            let id = String(html[idRange])
            guard seen.insert(id).inserted else { return nil }
            let name = String(html[nameRange])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            return SearchHit(id: id, name: name, year: String(html[yearRange]))
        }
    }

    /// GET /detail/{id}.html → 超清2（组 41）选集 id 列表，
    /// 按 data-index 升序（没有 data-index 时按页面顺序），去重。
    private static func detailEpisodes(vodId: String) async throws -> [String] {
        let html = try await getHTML("/detail/\(vodId).html")
        let pattern =
            #"href="/play/\#(vodId)-\#(sourceGroup)-(\d+)\.html"[^>]*data-index="(\d+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw QualityError.invalidResponse
        }
        let range = NSRange(html.startIndex..., in: html)
        var indexed: [(index: Int, order: Int, id: String)] = []
        var seen = Set<String>()
        for (order, match) in regex.matches(in: html, range: range).enumerated() {
            guard match.numberOfRanges > 1,
                let idRange = Range(match.range(at: 1), in: html)
            else { continue }
            let id = String(html[idRange])
            guard seen.insert(id).inserted else { continue }
            var index = order + 1
            if match.numberOfRanges > 2, match.range(at: 2).location != NSNotFound,
                let indexRange = Range(match.range(at: 2), in: html),
                let parsed = Int(html[indexRange])
            {
                index = parsed
            }
            indexed.append((index: index, order: order, id: id))
        }
        return indexed
            .sorted { ($0.index, $0.order) < ($1.index, $1.order) }
            .map(\.id)
    }

    /// GET /play/{id}-41-{集id}.html → playSource.src 的 m3u8 直链。
    /// 只认 /1920/（或更高 /3840/）路径：低于 1080P 的不冒充 1080P
    /// 档，宁可回落下一 rung（v1.0.23 起影视只留 4K 和 1080P）。
    private static func playURL(vodId: String, episodeID: String) async throws -> String {
        let html = try await getHTML("/play/\(vodId)-\(sourceGroup)-\(episodeID).html")
        guard let src = firstMatch(
            pattern: #"src:\s*"(https?://[^"]+\.m3u8[^"]*)""#, in: html),
            src.contains("/1920/") || src.contains("/3840/")
        else { throw QualityError.notFound }
        return src
    }

    // MARK: - 带 cdndefend 过盾的 GET

    /// GET HTML：先带已解 cookie 请求；回 850 挑战页就现解 PoW、
    /// 带新 cookie 重请求一次（同 session 复用连接、同出口 IP）。
    private static func getHTML(_ path: String) async throws -> String {
        let urlString = path.hasPrefix("http") ? path : base + path
        guard let url = URL(string: urlString) else {
            throw QualityError.invalidResponse
        }
        var (status, html) = try await fetch(url)
        if status == 850 || html.contains("cdndefend") {
            guard let cookie = solveDefend(challengeHTML: html) else {
                throw QualityError.invalidResponse
            }
            defendCookie = cookie
            // 浏览器脚本是 800ms 后刷新；照此节奏重请求。
            try? await Task.sleep(nanoseconds: 850_000_000)
            (status, html) = try await fetch(url)
        }
        guard (200..<300).contains(status), !html.isEmpty else {
            throw QualityError.invalidResponse
        }
        return html
    }

    private static func fetch(_ url: URL) async throws -> (Int, String) {
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie = defendCookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw QualityError.invalidResponse
        }
        return (http.statusCode, String(data: data, encoding: .utf8) ?? "")
    }

    /// 解 cdndefend PoW：挑战页数组里有 40 位 hex 种子与
    /// “cdndefend_js_cookie=” 前缀（顺序经混淆旋转，不靠位置取）；
    /// 目标字节从 `===0x..&&...===0x..` 里解析（现为 0xb0、0x0b）。
    /// 找 i 使 SHA1(种子+i) 第 n1、n1+1 字节等于目标
    ///（n1 = 种子首位十六进制数），cookie = 前缀 + 种子 + i。
    private static func solveDefend(challengeHTML: String) -> String? {
        guard let seed = firstMatch(
            pattern: #"'([0-9A-Fa-f]{40})'"#, in: challengeHTML),
            let firstDigit = seed.first, let n1 = Int(String(firstDigit), radix: 16)
        else { return nil }
        var targetA: UInt8 = 0xb0
        var targetB: UInt8 = 0x0b
        if let pair = allMatches(
            pattern: #"===0x([0-9a-fA-F]+)&&\S*?===0x([0-9a-fA-F]+)"#,
            in: challengeHTML).first,
            let parsedA = UInt8(pair.0, radix: 16),
            let parsedB = UInt8(pair.1, radix: 16)
        {
            targetA = parsedA
            targetB = parsedB
        }
        // 期望约 6.5 万次；上限放宽到 200 万，超了当解不出回落。
        for i in 0..<2_000_000 {
            let digest = Insecure.SHA1.hash(data: Data("\(seed)\(i)".utf8))
            let bytes = Array(digest)
            if bytes[n1] == targetA && bytes[n1 + 1] == targetB {
                return "cdndefend_js_cookie=\(seed)\(i)"
            }
        }
        return nil
    }
}
