import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// 画质优先取片（v1.0.24）：电影电视剧不再固定死一个源播，
/// 而是每次按实际能拿到的最高画质取：
/// 4K（洛雪TV：B站 4096×1716、无名4K QQ 3840×1610）→ 1080P
/// （789 QQ 1920×804、CMS 直链 1920×800 档、其他内置 CMS 源
/// 同标题）→ 解析回落（937 解析、默认解析/麒麟兜底）；
/// 取不到高画质才回落，全部试完才报“没有可播的线路”。
/// v1.0.23：影视只留 4K 和 1080P，720P 不要，不列、不自动播、
/// 不回落；没有 4K 也没有 1080P 才报没有可播线路。
/// v1.0.24：75 条 CMS 全删，只留截图“普通线路”里的 4 条
/// （魔都、电影天堂、360资源、ikun）+ 自营巨量 1 条；
/// 片库、简云两级删掉；新增无名4K（QQ 真 4K）、789（QQ 1080P）、
/// 937 解析；闪电（要 RSA-OAEP+AES-GCM 加密 POST + 浏览器指纹，
/// 未实测通）与无名（只到分享页、已验线仅 540P，低于 1080P 底线）
/// 不接；臻享、蓝光、洛雪备用、麒麟 mv83mv2y、洛雪聚合、m1907
/// 实测不可用，不接。注意：limi 里的“麒麟” rung 是默认解析
/// svip.qlplayer.cyou，不是截图上的“麒麟”按钮（mv83mv2y）。
///
/// v1.0.25：滑块加自动解（先自动、失败换新题最多 3 次、再失败弹
/// v1.0.23 的手动页）；电影电视剧首页列表不动布局，只修电视剧
/// 分类根节点（见 LibreTVSource.resolveCategoryIDs）；多多 ZJ4K
/// 自建真 4K 进 4K 梯队（见 DduoSource，签名已攻克、不用 WASM）；
/// 内置 CMS 从 5 条加到 11 条（见 LibreTVSource.builtInSources）。
///
/// v1.0.28：好好看 hhkan2 超清2 进 4K 梯队（洛雪、ZJ4K 之后，
/// 韩剧兜底；用户定放 4K 档、不按画质实测分档）。
/// v1.0.29：统一接入三条新接口——多多 CO4K（App 接口，韩剧覆盖
/// 稀、常缺集，缺集自动落回）、好好看极速蓝光 dujia1（App 接口，
/// 实测与超清2 同 /1920/ 文件，画质未实测勿称真 4K，仍按用户
/// 要求放 4K 档，排超清2 网页路之前）、看看鸭 rc（普通画质，
/// 1080P 档最后兜底，屏蔽 rh 假源/rf 已停线）。
///
/// 动漫走动漫共和国那路不变（这里只管电影电视剧）。
/// 源名/源地址只在内部流转（换线、历史续播路由用），界面上不显示。

enum QualityError: Error {
    case notFound
    case invalidResponse
    case timeout
}

/// 带超时的异步执行：超时或抛错都返回 nil，调用方当“这路不通”继续回落。
func withTimeout<T>(_ seconds: Double, _ operation: @escaping () async throws -> T) async -> T? {
    do {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw QualityError.timeout
            }
            let result = try await group.next()
            group.cancelAll()
            return result
        }
    } catch {
        return nil
    }
}

/// 枪版过滤（v1.0.23）：自动取片不播枪版。
///
/// 匹配规则（只认标记，不认单个字）：
/// - “枪版”“抢版”“抢先版”按词组匹配：《空枪》这种只带“枪”字的正常片名
///   不含“枪版”二字，不受影响；“抢版”是枪版的另一种叫法，和“抢先版”
///   并列，都算枪版类；
/// - “HDTS”“HDTC”直接匹配；
/// - “CAM”“TS”“TC”只认独立标记（前后都不是英文字母）：
///   “CAM版”“TS-720P”“[TC]”算枪版，“Cameron”“Camera”“BTC”
///   这种嵌在英文单词里的不算。
enum CamFilter {
    static func isCam(_ text: String) -> Bool {
        if text.contains("枪版") || text.contains("抢版") || text.contains("抢先版") { return true }
        let upper = text.uppercased()
        if upper.contains("HDTS") || upper.contains("HDTC") { return true }
        return hasToken(upper, token: "CAM")
            || hasToken(upper, token: "TS")
            || hasToken(upper, token: "TC")
    }

    /// 独立标记：token 前后都不是 A-Z（中文/数字/符号/边界都算分隔）。
    private static func hasToken(_ upper: String, token: String) -> Bool {
        var searchFrom = upper.startIndex
        while let range = upper.range(of: token, range: searchFrom..<upper.endIndex) {
            let beforeOK = range.lowerBound == upper.startIndex
                || !upper[upper.index(before: range.lowerBound)].isLetter
            let afterOK = range.upperBound == upper.endIndex
                || !upper[range.upperBound].isLetter
            if beforeOK && afterOK { return true }
            searchFrom = range.upperBound
        }
        return false
    }
}

/// 标题匹配：精确匹配优先（同名多条时优先同年份），其次前缀匹配；
/// 解说/预告/花絮类排除（同名不同内容，播错比播不了更糟）。
/// allowCam=false（默认）时枪版标题也排除：片名/备注里带枪版标记的
/// 候选不进自动播放；allowCam=true 只在“只剩枪版”的探查里用。
enum TitleMatch {
    static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "　", with: "")
    }

    static func isExcluded(_ name: String) -> Bool {
        name.contains("解说") || name.contains("预告") || name.contains("花絮")
            || name.contains("抢先") || name.contains("速看")
    }

    static func pick<T>(
        _ items: [T], name: (T) -> String, year: (T) -> String?,
        title: String, videoYear: String?,
        allowCam: Bool = false,
        remarks: (T) -> String? = { _ in nil }
    ) -> T? {
        let target = normalized(title)
        guard !target.isEmpty else { return nil }
        let candidates = items.filter {
            !isExcluded(name($0))
                && (allowCam || (!CamFilter.isCam(name($0)) && !CamFilter.isCam(remarks($0) ?? "")))
        }
        let exact = candidates.filter { normalized(name($0)) == target }
        if let y = videoYear, !y.isEmpty,
            let sameYear = exact.first(where: { year($0) == y })
        {
            return sameYear
        }
        if let first = exact.first { return first }
        return candidates.first { normalized(name($0)).hasPrefix(target) }
    }
}

/// 小工具：JSON 里的值可能是数字也可能是字符串，都转成字符串。
func qualityStringValue(_ value: Any?) -> String? {
    switch value {
    case let s as String:
        return s.isEmpty ? nil : s
    case let n as NSNumber:
        return n.stringValue
    default:
        return nil
    }
}

/// HTML 里按正则取第一组；没匹配到返回 nil。
func firstMatch(pattern: String, in text: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern),
        let match = regex.firstMatch(
            in: text, range: NSRange(text.startIndex..., in: text)),
        match.numberOfRanges > 1,
        let range = Range(match.range(at: 1), in: text)
    else { return nil }
    return String(text[range])
}

/// HTML 里按正则取全部匹配（每条的第 1、2 组）。
func allMatches(pattern: String, in text: String) -> [(String, String)] {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(text.startIndex..., in: text)
    return regex.matches(in: text, range: range).compactMap { match in
        guard match.numberOfRanges > 2,
            let r1 = Range(match.range(at: 1), in: text),
            let r2 = Range(match.range(at: 2), in: text)
        else { return nil }
        return (String(text[r1]), String(text[r2]))
    }
}

// MARK: - 洛雪TV 真 4K（B站 4096×1716 + 无名4K QQ 3840×1610）

/// 洛雪TV（tv.lxyy.club）官方解析路：PoW 人机验证 → session →
/// 详情拿每集 playback_grant → json-player 拿 authorization →
/// POST json-parse 拿 DASH 直链。纯 HTTP、无登录；解析出的地址约
/// 2 小时有效，须播前现解析、不能缓存。
///
/// 实测（2026-12-10，本机 curl，《空枪》Bilibili 粤语版）：
/// MPD 在 hc.fuyingapi.top/bz/4KCache/，video_120 4096×1716
/// H.264 24fps 5.68Mbps，视频轨 6.83GB。VLC 可直接播 .mpd。
struct LxyyAttempt {
    /// 解析出的播放地址（Bilibili DASH mpd，优先；其次 QQ/优酷 m3u8）。
    let playbackURL: String?
    /// 各平台原地址（json-parse 失败时留给麒麟 rung 用）。
    let platformURLs: [String]
}

enum LxyySource {
    static let base = "https://tv.lxyy.club"
    private static let userAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    struct SearchHit {
        let id: String
        let name: String
        let year: String?
    }

    struct Episode {
        let name: String
        let url: String
        let grant: String
    }

    /// 4K 解析入口：先过 gate（滑块时按需弹验证页——这一步
    /// 不进 20 秒超时，用户滑滑块的时间不算在解析超时里），
    /// 再 20 秒封顶做搜索/详情/解析；超时/无结果都回 nil（梯子继续往下走）。
    /// allowCam=false（默认）时片名带枪版标记的结果不取。
    /// allowSliderPrompt=true 只在自动梯子（用户正等着播）时传，
    /// 画质面板后台刷新不弹验证页。
    static func resolve4K(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false,
        allowSliderPrompt: Bool = false
    ) async -> LxyyAttempt? {
        guard await ensureAccess(
            allowSliderPrompt: allowSliderPrompt,
            verificationKey: allowSliderPrompt ? "\(title)|\(partIndex)" : nil)
        else { return nil }
        return await withTimeout(20) {
            let hits = try await search(title: title)
            guard let hit = TitleMatch.pick(
                hits, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam)
            else { throw QualityError.notFound }
            let groups = try await detail(id: hit.id)
            var platformURLs: [String] = []
            for group in ["bilibili", "qq", "youku", "qiyi"] {
                if let ep = episode(groups[group], partIndex: partIndex) {
                    platformURLs.append(ep.url)
                }
            }
            // Bilibili（4096×1716 DASH）优先，其次无名4K QQ
            //（3840×1610 HEVC，真 4K）、QQ、优酷。
            // 爱奇艺没有对应的 json 路由，地址留给麒麟 rung。
            for (group, route) in [
                ("bilibili", "official_musbpyqz"),
                ("qq", "official_mx0bc9vn"),
                ("qq", "official_musbpyqz"),
                ("youku", "official_mxc8lzvc"),
            ] {
                guard let ep = episode(groups[group], partIndex: partIndex) else { continue }
                if let url = try? await parseEpisode(ep, route: route) {
                    return LxyyAttempt(playbackURL: url, platformURLs: platformURLs)
                }
            }
            // 解析全失败：平台地址留给麒麟 rung，播放地址空着。
            guard !platformURLs.isEmpty else { throw QualityError.notFound }
            return LxyyAttempt(playbackURL: nil, platformURLs: platformURLs)
        }
    }

    /// 789 解析（QQ 1080P，route official_mwieue15）：与洛雪4K
    /// 同一套流程（gate→session→grant→json-player→json-parse），
    /// 只解析 QQ 组。实测《空枪》QQ：腾讯 CDN m3u8，
    /// H.264 1920×804 24fps 约 1.34Mbps。B站那条是原生 MP4 直链
    /// （云速网盘，直拉 403 播不了），不试。
    /// gate 出滑块时 allowSliderPrompt=true 才弹验证页。
    static func resolve789(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false,
        allowSliderPrompt: Bool = false
    ) async -> String? {
        guard await ensureAccess(
            allowSliderPrompt: allowSliderPrompt,
            verificationKey: allowSliderPrompt ? "789|\(title)|\(partIndex)" : nil)
        else { return nil }
        return await withTimeout(20) {
            let hits = try await search(title: title)
            guard let hit = TitleMatch.pick(
                hits, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam)
            else { throw QualityError.notFound }
            let groups = try await detail(id: hit.id)
            guard let ep = episode(groups["qq"], partIndex: partIndex) else {
                throw QualityError.notFound
            }
            return try await parseEpisode(ep, route: "official_mwieue15")
        }
    }

    /// 平台原地址（不解析直链）：gate + 搜索 + 详情，
    /// 返回各平台（bilibili/qq/youku/qiyi）该集的原地址，
    /// 供 937 解析与麒麟 rung 用。解析直链失败时也调它补地址。
    static func platformURLs(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false
    ) async -> [String] {
        guard await ensureAccess() else { return [] }
        return await withTimeout(20) {
            let hits = try await search(title: title)
            guard let hit = TitleMatch.pick(
                hits, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam)
            else { throw QualityError.notFound }
            let groups = try await detail(id: hit.id)
            var urls: [String] = []
            for group in ["bilibili", "qq", "youku", "qiyi"] {
                if let ep = episode(groups[group], partIndex: partIndex) {
                    urls.append(ep.url)
                }
            }
            guard !urls.isEmpty else { throw QualityError.notFound }
            return urls
        } ?? []
    }

    /// 集号取集：单集（电影）取唯一那集；多集按位置取，越界取最后一集。
    private static func episode(_ episodes: [Episode]?, partIndex: Int) -> Episode? {
        guard let episodes, !episodes.isEmpty else { return nil }
        if episodes.count == 1 { return episodes[0] }
        return episodes[min(partIndex, episodes.count - 1)]
    }

    // MARK: 人机验证 + session

    private static func hasValidGateCookies() -> Bool {
        guard let url = URL(string: base + "/") else { return false }
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        return cookies.contains {
            $0.name.hasPrefix("mv_res_")
                && ($0.expiresDate == nil || $0.expiresDate! > Date())
        }
    }

    /// 先过 gate（已有 72h cookie 时跳过）再拿 session；都通才返回 true。
    /// gate 出滑块时：allowSliderPrompt=true（自动梯子、用户正等着播）
    /// 才弹验证页让用户手动滑；画质面板后台刷新不弹，直接回 false。
    /// 用户滑完后 WK 里的 72h Cookie 已抄到共享库，再确认一次。
    private static func ensureAccess(
        allowSliderPrompt: Bool = false, verificationKey: String? = nil
    ) async -> Bool {
        if !hasValidGateCookies() {
            switch await runGate() {
            case .verified:
                break
            case .sliderNeeded:
                guard allowSliderPrompt, let key = verificationKey,
                      await LxyyGateCoordinator.shared.requestVerification(key: key),
                      hasValidGateCookies()
                else { return false }
            case .failed:
                return false
            }
        }
        return await startSession()
    }

    /// gate 结果：verified（已有 72h cookie 或 PoW 解出或滑块自动解出）、
    /// sliderNeeded（站方出了滑块模式，自动解 3 次都失败，只能用户手动滑）、
    /// failed（网络/解析失败）。
    private enum GateResult {
        case verified
        case sliderNeeded
        case failed
    }

    /// GET turnstile_gate.php 取 PoW 挑战 → 解 SHA256(salt:nonce)
    /// 前 bits 位为 0 → POST 回去换 72h cookie。mode 是 slider
    ///（滑块验证）时先走自动解（v1.0.25：拿新题 → 定位缺口 →
    /// 拟人轨迹提交，失败换新题最多重提 3 次）；自动解 3 次都失败
    /// 才回 sliderNeeded，由调用方决定是否弹验证页让用户手动滑。
    private static func runGate() async -> GateResult {
        guard let url = URL(string: base + "/turnstile_gate.php") else { return .failed }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .failed }
        let payload = (top["data"] as? [String: Any]) ?? top
        if (payload["verified"] as? Bool) == true { return .verified }
        guard (payload["mode"] as? String) == "pow" else {
            // 不是 pow：slider 模式先走自动解，自动失败再报 sliderNeeded，
            // 其他未知 mode 当失败处理。
            if (payload["mode"] as? String) == "slider",
               await solveSliderAutomatically() {
                return .verified
            }
            return (payload["mode"] as? String) == "slider" ? .sliderNeeded : .failed
        }
        guard let challenge = payload["challenge"] as? [String: Any],
            let id = challenge["id"] as? String,
            let salt = challenge["salt"] as? String,
            let sig = challenge["sig"] as? String
        else { return .failed }
        let bits = challenge["bits"] as? Int ?? 14
        guard let solved = solvePoW(salt: salt, bits: bits) else { return .failed }
        var post = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        post.httpMethod = "POST"
        post.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        post.setValue(base + "/", forHTTPHeaderField: "Referer")
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "mode": "pow", "id": id, "sig": sig,
            "nonce": solved.nonce, "elapsed_ms": solved.ms,
        ]
        post.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (postData, postResponse) = try? await session.data(for: post),
            let postHTTP = postResponse as? HTTPURLResponse,
            (200..<300).contains(postHTTP.statusCode),
            let postTop = try? JSONSerialization.jsonObject(with: postData) as? [String: Any]
        else { return .failed }
        let postPayload = (postTop["data"] as? [String: Any]) ?? postTop
        return (postPayload["verified"] as? Bool) == true ? .verified : .failed
    }

    /// 解 PoW：找 nonce 使 SHA256(salt + ":" + nonce) 前 bits 位为 0。
    /// bits=14 时期望约 16384 次哈希，本机实测 24–71ms。
    private static func solvePoW(salt: String, bits: Int) -> (nonce: Int, ms: Int)? {
        guard let prefix = (salt + ":").data(using: .utf8) else { return nil }
        let shift = 32 - max(12, min(22, bits))
        let start = Date()
        var nonce = 0
        while nonce < 1_000_000 {
            var data = prefix
            data.append(String(nonce).data(using: .utf8)!)
            let digest = SHA256.hash(data: data)
            let bytes = [UInt8](digest.prefix(4))
            let word = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
            if (word >> shift) == 0 {
                return (nonce, max(1, Int(Date().timeIntervalSince(start) * 1000)))
            }
            nonce += 1
        }
        return nil
    }

    // MARK: - 滑块自动解（v1.0.25）

    /// 72h 人机验证 cookie 是否在共享 cookie 库里（自动解成功后服务端发的
    /// mv_res_human）。注意不能只查 hasValidGateCookies()——GET 拿题时发的
    /// mv_res_sid/vid 也带 mv_res_ 前缀，POST 失败时它们也在，不能当成功标志。
    private static func hasHumanCookie() -> Bool {
        guard let url = URL(string: base + "/") else { return false }
        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        return cookies.contains {
            $0.name == "mv_res_human"
                && ($0.expiresDate == nil || $0.expiresDate! > Date())
        }
    }

    /// 撞上滑块时先走自动解：拿新题 → 定位缺口 → 拟人轨迹提交；
    /// 失败换新题重提，最多 3 次；3 次都失败返回 false，
    /// 调用方再弹 v1.0.23 的手动滑块页（手动方案不删）。
    /// 只在确实需要 4K 且撞上滑块时才调（runGate 的 slider 分支），
    /// 不提前批量刷题；每次尝试都拿新题（题目一次提交即作废，
    /// 失败不能原题重提）。算法照实测报告
    /// ~/workspace/lxyy/slider-auto-check/REPORT.md：
    /// 11 次提交过 10 次，正常算法 6/6 全过，容差 +5 到 +8。
    private static func solveSliderAutomatically() async -> Bool {
        for _ in 0..<3 {
            if await solveSliderOnce() { return true }
        }
        return false
    }

    private static func solveSliderOnce() async -> Bool {
        guard let challenge = await fetchSliderChallenge(),
              let x = detectSliderGap(bgData: challenge.bgData, pieceData: challenge.pieceData)
        else { return false }
        // 提交前停 0.5–1s，更像人手；题有效期 181 秒，余量充足。
        try? await Task.sleep(nanoseconds: UInt64.random(in: 500_000_000...1_000_000_000))
        let durationMs = Int.random(in: 900...2000)
        let trail = humanTrail(finalKnobPx: x, durationMs: durationMs)
        guard await submitSlider(
            challenge: challenge, x: x, durationMs: durationMs, trail: trail)
        else { return false }
        // POST 回 verified:true 还不够：确认 72h cookie 真落进共享库了。
        return hasHumanCookie()
    }

    private struct SliderChallenge {
        let id: String
        let sig: String
        let bgData: Data
        let pieceData: Data
    }

    /// 拿滑块题：GET /turnstile_gate.php?mode=slider 可强制出题。
    /// 回包是顶层字段 {success, verified, mode:"slider",
    /// challenge:{id, sig, exp, width:300, height:150, piece_width:54,
    /// bg, piece}}；bg 是 300×150 JPEG data URL，piece 是 54×150 RGBA PNG。
    /// exp 有效期只有 181 秒，拿题后立即算立即提。
    /// 和提交共用同一个 URLSession（cookie 自动带上：GET 会发
    /// mv_res_sid + mv_res_vid，POST 必须带它们，不然回 403）。
    private static func fetchSliderChallenge() async -> SliderChallenge? {
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        guard let url = URL(string: base + "/turnstile_gate.php?mode=slider&_=\(stamp)") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let payload = (top["data"] as? [String: Any]) ?? top
        guard (payload["mode"] as? String) == "slider",
              let challenge = payload["challenge"] as? [String: Any],
              let id = challenge["id"] as? String,
              let sig = challenge["sig"] as? String,
              let bgString = challenge["bg"] as? String,
              let pieceString = challenge["piece"] as? String,
              let bgData = dataFromDataURL(bgString),
              let pieceData = dataFromDataURL(pieceString)
        else { return nil }
        if let exp = challenge["exp"] as? NSNumber,
           Date().timeIntervalSince1970 > exp.doubleValue { return nil }
        return SliderChallenge(id: id, sig: sig, bgData: bgData, pieceData: pieceData)
    }

    private static func dataFromDataURL(_ string: String) -> Data? {
        if let comma = string.firstIndex(of: ",") {
            return Data(base64Encoded: String(string[string.index(after: comma)...]))
        }
        return Data(base64Encoded: string)
    }

    /// 提交：POST /turnstile_gate.php，
    /// {mode:"slider", id, sig, x, duration_ms, trail}，x 是逻辑坐标
    ///（300 宽下的 piece 左缘）。成功回 verified:true，
    /// 服务端发 72h cookie mv_res_human。
    private static func submitSlider(
        challenge: SliderChallenge, x: Int, durationMs: Int, trail: [[Int]]
    ) async -> Bool {
        guard let url = URL(string: base + "/turnstile_gate.php") else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        request.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        let body: [String: Any] = [
            "mode": "slider", "id": challenge.id, "sig": challenge.sig,
            "x": Double(x), "duration_ms": durationMs, "trail": trail,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        let payload = (top["data"] as? [String: Any]) ?? top
        return (payload["verified"] as? Bool) == true
    }

    /// 拟人拖动轨迹：45–75 点、缓动（easeInOutCubic）+ y 抖动 ±2、
    /// 尾段微调；总时长 900–2000ms。服务端目前基本不查轨迹，
    /// 但留拟人轨迹防以后加严。点格式 [knob_px, dy, dt_ms]，
    /// 首点 [0, dy, 0]，末点 x = 目标、dt = 总时长。
    private static func humanTrail(finalKnobPx: Int, durationMs: Int) -> [[Int]] {
        let n = Int.random(in: 45...75)
        var dts = (0..<n).map { _ in Int.random(in: 8...30) }
        let total = dts.reduce(0, +)
        let scale = Double(durationMs) / Double(max(1, total))
        dts = dts.map { max(5, Int(Double($0) * scale)) }
        var points: [[Int]] = []
        var t = 0
        for k in 0...n {
            let f = Double(k) / Double(n)
            let e: Double
            if f < 0.5 {
                e = 4 * f * f * f
            } else {
                e = 1 - pow(-2 * f + 2, 3) / 2
            }
            var x = Double(finalKnobPx) * e
            if f > 0.92 { x += Double.random(in: -1.5...0.5) }
            x = max(0, min(Double(finalKnobPx) + 1, x))
            let dy = Int.random(in: -2...2)
            t += k < n ? dts[k] : 0
            points.append([Int(round(x)), dy, t])
        }
        points[points.count - 1][0] = finalKnobPx
        points[points.count - 1][2] = durationMs
        return points
    }

    /// 缺口定位（照实测报告的算法，离线 7 样本 + 线上 11 次提交验证过）：
    /// piece alpha 掩码定 y（缺口的 y 就是 piece 不透明区的 y），x 在
    /// 0–(bg宽-piece宽) 扫，分数 = 归一化边缘对齐 + 归一化内部深色占比，
    /// 取最高。RGB 模板匹配已证伪（缺口里是深色不是原图），不要走那条路。
    /// 返回逻辑坐标 x（300 宽下的 piece 左缘）。
    private static func detectSliderGap(bgData: Data, pieceData: Data) -> Int? {
        guard let bgImage = cgImage(from: bgData),
              let pieceImage = cgImage(from: pieceData),
              let bg = rgbaPixels(of: bgImage),
              let piece = rgbaPixels(of: pieceImage)
        else { return nil }
        let bgW = bg.width, bgH = bg.height
        let pieceW = piece.width, pieceH = piece.height
        guard bgW > pieceW, bgH > 0, pieceW >= 20, pieceH > 0 else { return nil }
        // piece alpha 掩码 + y 范围（alpha > 10 算不透明）。
        var mask = [Bool](repeating: false, count: pieceW * pieceH)
        var y0 = pieceH, y1 = -1
        for y in 0..<pieceH {
            for x in 0..<pieceW {
                if piece.pixels[(y * pieceW + x) * 4 + 3] > 10 {
                    mask[y * pieceW + x] = true
                    y0 = min(y0, y)
                    y1 = max(y1, y)
                }
            }
        }
        guard y1 >= y0 else { return nil }
        let maskH = y1 - y0 + 1
        // 背景灰度梯度幅值 + 深色掩码（缺口是深色拼图洞 + 白色描边）。
        var grad = [Float](repeating: 0, count: bgW * bgH)
        var dark = [Bool](repeating: false, count: bgW * bgH)
        func gray(_ x: Int, _ y: Int) -> Float {
            let i = (y * bgW + x) * 4
            return (Float(bg.pixels[i]) + Float(bg.pixels[i + 1]) + Float(bg.pixels[i + 2])) / 3
        }
        for y in 0..<bgH {
            for x in 0..<bgW {
                let i = (y * bgW + x) * 4
                let r = bg.pixels[i], g = bg.pixels[i + 1], b = bg.pixels[i + 2]
                dark[y * bgW + x] = r < 60 && g < 80 && b < 110 && b >= r
                let xm = max(0, x - 1), xp = min(bgW - 1, x + 1)
                let ym = max(0, y - 1), yp = min(bgH - 1, y + 1)
                let gx = (gray(xp, y) - gray(xm, y)) / 2
                let gy = (gray(x, yp) - gray(x, ym)) / 2
                grad[y * bgW + x] = (gx * gx + gy * gy).squareRoot()
            }
        }
        // 边界环（1px）与内缩 2px 的内部；腐蚀用 4 邻域，边界置 false。
        func erode(_ m: [Bool], _ w: Int, _ h: Int, times: Int) -> [Bool] {
            var cur = m
            for _ in 0..<times {
                var next = [Bool](repeating: false, count: w * h)
                for y in 1..<(h - 1) {
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        next[i] = cur[i] && cur[i - w] && cur[i + w] && cur[i - 1] && cur[i + 1]
                    }
                }
                cur = next
            }
            return cur
        }
        let maskRows = (0..<maskH).flatMap { dy in
            (0..<pieceW).map { mask[(y0 + dy) * pieceW + $0] }
        }
        let boundary = zip(maskRows, erode(maskRows, pieceW, maskH, times: 1)).map { $0.0 && !$0.1 }
        let interior = erode(maskRows, pieceW, maskH, times: 2)
        let maxX = bgW - pieceW
        var edgeScores = [Float](repeating: 0, count: maxX + 1)
        var intScores = [Float](repeating: 0, count: maxX + 1)
        let boundaryCount = max(1, boundary.filter { $0 }.count)
        let interiorCount = max(1, interior.filter { $0 }.count)
        for x in 0...maxX {
            var edgeSum: Float = 0
            var intSum: Float = 0
            for dy in 0..<maskH {
                for dx in 0..<pieceW {
                    let mi = dy * pieceW + dx
                    if boundary[mi] { edgeSum += grad[(y0 + dy) * bgW + x + dx] }
                    if interior[mi], dark[(y0 + dy) * bgW + x + dx] { intSum += 1 }
                }
            }
            edgeScores[x] = edgeSum / Float(boundaryCount)
            intScores[x] = intSum / Float(interiorCount)
        }
        func normalize(_ a: [Float]) -> [Float] {
            guard let lo = a.min(), let hi = a.max(), hi > lo else {
                return [Float](repeating: 0, count: a.count)
            }
            return a.map { ($0 - lo) / (hi - lo) }
        }
        let combined = zip(normalize(edgeScores), normalize(intScores)).map { $0.0 + $0.1 }
        guard let best = combined.enumerated().max(by: { $0.element < $1.element }) else { return nil }
        return best.offset
    }

    private static func cgImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        return image
    }

    /// 解成 RGBA8 像素（byteOrder32Big + premultipliedLast → 内存顺序 R,G,B,A）。
    /// piece 只用 alpha 通道；bg 只用 RGB。
    private static func rgbaPixels(of image: CGImage) -> (width: Int, height: Int, pixels: [UInt8])? {
        let width = image.width, height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (width, height, pixels)
    }

    /// POST /api/playback-session.php {} → {success:true, csrf}。
    private static func startSession() async -> Bool {
        guard let url = URL(string: base + "/api/playback-session.php") else { return false }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = "{}".data(using: .utf8)
        guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (top["success"] as? Bool) == true
    }

    // MARK: 搜索 / 详情 / 解析

    /// GET /api/proxy.php?action=search&wd=&page=1 → results；
    /// 只要 qilin（官采蓝光）源的结果。
    private static func search(title: String) async throws -> [SearchHit] {
        guard var components = URLComponents(string: base + "/api/proxy.php") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "action", value: "search"),
            URLQueryItem(name: "wd", value: title),
            URLQueryItem(name: "page", value: "1"),
        ]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["success"] as? Bool) == true,
            let results = top["results"] as? [[String: Any]]
        else { throw QualityError.invalidResponse }
        return results.compactMap { item in
            guard (item["source"] as? String) == "qilin",
                let id = qualityStringValue(item["id"]),
                let name = item["name"] as? String, !name.isEmpty
            else { return nil }
            return SearchHit(id: id, name: name, year: qualityStringValue(item["year"]))
        }
    }

    /// GET /api/proxy.php?action=detail&source=qilin&id= →
    /// details[0].episodes：每组 {group, episodes:[{name, url, playback_grant}]}。
    /// 没过 gate + session 时详情不带 grant，调方保证先过 gate。
    private static func detail(id: String) async throws -> [String: [Episode]] {
        guard var components = URLComponents(string: base + "/api/proxy.php") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "action", value: "detail"),
            URLQueryItem(name: "source", value: "qilin"),
            URLQueryItem(name: "id", value: id),
        ]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["success"] as? Bool) == true,
            let details = top["details"] as? [[String: Any]],
            let first = details.first,
            let groups = first["episodes"] as? [[String: Any]]
        else { throw QualityError.invalidResponse }
        var out: [String: [Episode]] = [:]
        for group in groups {
            guard let name = group["group"] as? String,
                let eps = group["episodes"] as? [[String: Any]]
            else { continue }
            out[name] = eps.compactMap { ep in
                guard let epName = ep["name"] as? String,
                    let epURL = ep["url"] as? String,
                    let grant = ep["playback_grant"] as? String,
                    !grant.isEmpty
                else { return nil }
                return Episode(name: epName, url: epURL, grant: grant)
            }
        }
        return out
    }

    /// json-player 拿 data-authorization → POST json-parse 拿直链。
    private static func parseEpisode(_ ep: Episode, route: String) async throws -> String {
        guard var components = URLComponents(string: base + "/json-player.php") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "route", value: route),
            URLQueryItem(name: "url", value: ep.url),
            URLQueryItem(name: "source", value: "qilin"),
            URLQueryItem(name: "grant", value: ep.grant),
        ]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(base + "/", forHTTPHeaderField: "Referer")
        let (htmlData, htmlResponse) = try await session.data(for: request)
        guard let htmlHTTP = htmlResponse as? HTTPURLResponse,
            (200..<300).contains(htmlHTTP.statusCode),
            let html = String(data: htmlData, encoding: .utf8),
            let authorization = firstMatch(pattern: #"data-authorization="([^"]+)""#, in: html),
            !authorization.isEmpty
        else { throw QualityError.invalidResponse }
        guard let parseURL = URL(string: base + "/api/json-parse.php") else {
            throw QualityError.invalidResponse
        }
        var post = URLRequest(url: parseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        post.httpMethod = "POST"
        post.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        post.setValue(base + "/", forHTTPHeaderField: "Referer")
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "route": route, "url": ep.url,
            "source": "qilin", "authorization": authorization,
        ]
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: post)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["success"] as? Bool) == true,
            let playURL = top["url"] as? String, playURL.hasPrefix("http")
        else { throw QualityError.invalidResponse }
        return playURL
    }
}

// MARK: - 937 解析（平台地址 → CMS 直链）

/// 937 解析（jx.937937.online）：纯 GET API，无登录、无 gate。
/// GET /api.php?action=resolve&url=<平台地址> → {status:"ready",
/// stream_url}，一次回 CMS 直链（实测《空枪》回电影天堂直链）。
/// 本质是平台地址翻译成 CMS 直链，画质就是 CMS 那档（约 1080P）；
/// dytt 链本机 403（CDN 按区域拦），手机待验。
enum Parse937Resolver {
    static let base = "https://jx.937937.online"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    /// 逐个试平台原地址，返回第一条解析出的直链。
    static func resolve(platformURLs: [String]) async -> String? {
        for platformURL in platformURLs {
            if let url = await resolveOne(platformURL: platformURL) {
                return url
            }
        }
        return nil
    }

    private static func resolveOne(platformURL: String) async -> String? {
        await withTimeout(12) {
            guard var components = URLComponents(string: base + "/api.php") else {
                throw QualityError.invalidResponse
            }
            components.queryItems = [
                URLQueryItem(name: "action", value: "resolve"),
                URLQueryItem(name: "url", value: platformURL),
            ]
            guard let url = components.url else { throw QualityError.invalidResponse }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
            request.setValue(
                "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                (top["status"] as? String) == "ready",
                let streamURL = top["stream_url"] as? String, streamURL.hasPrefix("http")
            else { throw QualityError.invalidResponse }
            return streamURL
        }
    }
}

// MARK: - 麒麟解析（最后一 rung）

/// 麒麟解析（svip.qlplayer.cyou）：取播放器页拿 apiToken（192 字符，
/// 单次有效）+ cookie → GET api/resolve.php?token= 拿 m3u8。
/// 实测《空枪》1920×804（0.76Mbps）；只放最后当兜底。
enum QilinResolver {
    static let base = "https://svip.qlplayer.cyou"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config)
    }()

    static func resolve(platformURL: String) async -> String? {
        await withTimeout(14) {
            guard let token = try await fetchToken(platformURL: platformURL) else {
                throw QualityError.notFound
            }
            return try await fetchResolvedURL(token: token)
        }
    }

    /// GET /?url=<平台地址> → 播放器页 HTML 里的 apiToken: "…"。
    private static func fetchToken(platformURL: String) async throws -> String? {
        guard var components = URLComponents(string: base + "/") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [URLQueryItem(name: "url", value: platformURL)]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let html = String(data: data, encoding: .utf8)
        else { throw QualityError.invalidResponse }
        return firstMatch(pattern: #"apiToken:\s*"([^"]+)""#, in: html)
    }

    /// GET /api/resolve.php?token=（须带播放器页 cookie，同一 session
    /// 自动带）→ {code:200, url}。
    private static func fetchResolvedURL(token: String) async throws -> String {
        guard var components = URLComponents(string: base + "/api/resolve.php") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [URLQueryItem(name: "token", value: token)]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["code"] as? Int) == 200,
            let playURL = top["url"] as? String, playURL.hasPrefix("http")
        else { throw QualityError.invalidResponse }
        return playURL
    }
}

// MARK: - 画质梯子

/// 画质梯子（CMS 路点播用）：按画质从高到低，每次返回下一个能解析出的
/// 候选（JuziResolved，复用会话现有的解析器 + 看门狗 + 换线机制）。
/// excluding 是已试过且播不了的 rung id——播失败的 rung 记进失败集合，
/// 换线时跳过它、试下一 rung；解析失败的 rung 当次直接跳过。
enum QualityLadder {
    static let lxyyID = "lxyy-4k"
    static let dduoID = "dduo-zj4k"
    static let dduoCO4KID = "dduo-co4k"
    static let hhkanAppID = "hhkan-app-4k"
    static let kankanyaID = "kankanya-rc"
    static let lxyy789ID = "lxyy-789"
    static let cmsDirectID = "cms-direct"
    static let hhkanID = "hhkan-4k"
    static let parse937ID = "parse-937"
    static let qilinID = "qilin"

    static func cmsOtherID(_ sourceID: String) -> String { "cms-" + sourceID }

    static func nextCMSCandidate(
        title: String, year: String?, partIndex: Int,
        directEpisodes: [LibreTVEpisode], currentSourceID: String?,
        excluding: Set<String>, allowCam: Bool = false
    ) async -> JuziResolved? {
        var platformURLs: [String] = []

        // 1. 洛雪TV 真 4K（B站 4096×1716、无名4K QQ 3840×1610）。
        // gate 出滑块时这里弹验证页（用户正等着播）：用户手动滑完
        // 回来继续 4K；点跳过/超时则这级作罢、往下回落。
        if !excluding.contains(lxyyID) {
            if let attempt = await LxyySource.resolve4K(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam,
                allowSliderPrompt: true)
            {
                platformURLs = attempt.platformURLs
                if let url = attempt.playbackURL {
                    return JuziResolved(url: url, source: lxyyID, sourceCN: "4K", is4K: false)
                }
            }
        }

        // 1b. 多多 ZJ4K 自建真 4K（HEVC 3840×1610/1616）。
        // 4K 档内排在洛雪之后：实测《空枪》《南京照相馆》洛雪 B 站
        // 码率更高（5.68/10.8Mbps，ZJ4K 约 2.9/4–9Mbps）；ZJ4K 是
        // 洛雪没有这部片、或过不去（撞滑块、502）时的 4K 兜底。
        // 解码失败/没这部片都回 nil，梯子继续往下走，不黑屏。
        if !excluding.contains(dduoID) {
            if let url = await DduoSource.resolve4K(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            {
                return JuziResolved(url: url, source: dduoID, sourceCN: "4K", is4K: false)
            }
        }

        // 1c. 多多 CO4K（App 接口）：韩剧覆盖稀、常只有前几集，
        // 缺集/Not Found 回 nil 自动落回，不黑屏。排在好好看之前：
        // CO4K 直链文件体积大（实测单集数 GB 级 DASH），更接近
        // 4K 档定位；画质未实测，不称真 4K。
        if !excluding.contains(dduoCO4KID) {
            if let url = await DduoSource.resolveCO4K(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            {
                return JuziResolved(url: url, source: dduoCO4KID, sourceCN: "4K", is4K: false)
            }
        }

        // 1d. 好好看极速蓝光 dujia1（App 接口，原网页组35“4K”线）：
        // 实测与超清2 同一 /1920/ 文件，画质未实测勿称真 4K，
        // 仍按用户要求放 4K 档。排超清2 网页路之前：App 路播前
        // 现解签名直链、不用过网页验证；失败再落网页路。
        if !excluding.contains(hhkanAppID) {
            if let url = await HhkanSource.resolveApp4K(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            {
                return JuziResolved(url: url, source: hhkanAppID, sourceCN: "4K", is4K: false)
            }
        }

        // 1e. 好好看超清2 网页路（用户定放 4K 档、不按画质实测
        // 分档；见 HhkanSource）。排在洛雪、ZJ4K、CO4K、极速蓝光
        // 之后做韩剧兜底：它们基本不收韩剧，这条收。
        if !excluding.contains(hhkanID) {
            if let url = await HhkanSource.resolve4K(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            {
                return JuziResolved(url: url, source: hhkanID, sourceCN: "4K", is4K: false)
            }
        }

        // 2. 789 QQ 1080P（1920×804）。
        if !excluding.contains(lxyy789ID) {
            if let url = await LxyySource.resolve789(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam,
                allowSliderPrompt: true)
            {
                return JuziResolved(url: url, source: lxyy789ID, sourceCN: "1080P", is4K: false)
            }
        }

        // 3. 当前详情的 CMS 直链（1920×800 档）。
        // 枪版不过自动梯子：当前这部片本身就是枪版标题/枪版集名时跳过，
        // 由 camOnlyCandidate 探查后在画质里标明枪版、让用户自己决定。
        if !excluding.contains(cmsDirectID), partIndex < directEpisodes.count,
           allowCam || (!CamFilter.isCam(title)
               && !CamFilter.isCam(directEpisodes[partIndex].name))
        {
            return JuziResolved(
                url: directEpisodes[partIndex].url,
                source: cmsDirectID, sourceCN: "1080P", is4K: false)
        }

        // 4. 其他内置 CMS 源：同标题精确匹配，逐个试（每源最多 2 次请求）。
        for source in LibreTVSource.fallbackSources(excludingCurrent: currentSourceID).prefix(4) {
            let rung = cmsOtherID(source.id)
            if excluding.contains(rung) { continue }
            if let url = await LibreTVSource.resolveEpisodeURL(
                title: title, year: year, partIndex: partIndex, source: source,
                allowCam: allowCam)
            {
                return JuziResolved(url: url, source: rung, sourceCN: "1080P", is4K: false)
            }
        }

        // 5. 937 解析：平台原地址 → CMS 直链（约 1080P）。
        // 平台地址不足时先补取一次（洛雪搜索 + 详情）。
        if !excluding.contains(parse937ID) {
            if platformURLs.isEmpty {
                platformURLs = await LxyySource.platformURLs(
                    title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            }
            if let url = await Parse937Resolver.resolve(platformURLs: platformURLs) {
                return JuziResolved(url: url, source: parse937ID, sourceCN: "1080P", is4K: false)
            }
        }

        // 6. 麒麟解析（默认解析 svip.qlplayer.cyou，须平台原地址，只当兜底）。
        if !excluding.contains(qilinID) {
            if platformURLs.isEmpty {
                platformURLs = await LxyySource.platformURLs(
                    title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            }
            for platformURL in platformURLs {
                if let url = await QilinResolver.resolve(platformURL: platformURL) {
                    return JuziResolved(url: url, source: qilinID, sourceCN: "1080P", is4K: false)
                }
            }
        }

        // 7. 看看鸭 rc（普通画质，韩剧最高 1080P）：1080P 档
        // 最后兜底，前面全灭才试；屏蔽 rh 假源/rf 已停线，
        // rc 死链回 nil，最终报没有可播线路。
        if !excluding.contains(kankanyaID) {
            if let url = await KankanyaSource.resolve(
                title: title, year: year, partIndex: partIndex, allowCam: allowCam)
            {
                return JuziResolved(
                    url: url, source: kankanyaID, sourceCN: "1080P", is4K: false)
            }
        }
        return nil
    }

    /// 画质面板用：并行解析全部 rung，返回每档实际能拿到的候选
    ///（按梯子顺序排，同画质只留第一个——面板列的是档位，不是源）。
    /// 枪版不进这里（allowCam=false）；播失败的 rung（excluding 里）
    /// 也不列。1080P 档一位都没有时才试 937 与麒麟兜底。
    static func allCandidates(
        title: String, year: String?, partIndex: Int,
        directEpisodes: [LibreTVEpisode], currentSourceID: String?,
        excluding: Set<String>
    ) async -> [JuziResolved] {
        // 当前详情本身就是枪版：直链 rung 不进面板（走 camOnlyCandidate）。
        let directIsCam = CamFilter.isCam(title)
            || (partIndex < directEpisodes.count
                && CamFilter.isCam(directEpisodes[partIndex].name))
        var platformURLs: [String] = []
        let found = await withTaskGroup(of: JuziResolved?.self) { group in
            if !excluding.contains(lxyyID) {
                group.addTask {
                    guard let attempt = await LxyySource.resolve4K(
                        title: title, year: year, partIndex: partIndex),
                        let url = attempt.playbackURL
                    else { return nil }
                    return JuziResolved(url: url, source: lxyyID, sourceCN: "4K", is4K: false)
                }
            }
            if !excluding.contains(dduoID) {
                group.addTask {
                    guard let url = await DduoSource.resolve4K(
                        title: title, year: year, partIndex: partIndex)
                    else { return nil }
                    return JuziResolved(url: url, source: dduoID, sourceCN: "4K", is4K: false)
                }
            }
            if !excluding.contains(dduoCO4KID) {
                group.addTask {
                    guard let url = await DduoSource.resolveCO4K(
                        title: title, year: year, partIndex: partIndex)
                    else { return nil }
                    return JuziResolved(url: url, source: dduoCO4KID, sourceCN: "4K", is4K: false)
                }
            }
            if !excluding.contains(hhkanAppID) {
                group.addTask {
                    guard let url = await HhkanSource.resolveApp4K(
                        title: title, year: year, partIndex: partIndex)
                    else { return nil }
                    return JuziResolved(url: url, source: hhkanAppID, sourceCN: "4K", is4K: false)
                }
            }
            if !excluding.contains(lxyy789ID) {
                group.addTask {
                    guard let url = await LxyySource.resolve789(
                        title: title, year: year, partIndex: partIndex)
                    else { return nil }
                    return JuziResolved(url: url, source: lxyy789ID, sourceCN: "1080P", is4K: false)
                }
            }
            if !excluding.contains(hhkanID) {
                group.addTask {
                    guard let url = await HhkanSource.resolve4K(
                        title: title, year: year, partIndex: partIndex)
                    else { return nil }
                    return JuziResolved(url: url, source: hhkanID, sourceCN: "4K", is4K: false)
                }
            }
            group.addTask {
                for source in LibreTVSource.fallbackSources(excludingCurrent: currentSourceID).prefix(4) {
                    let rung = cmsOtherID(source.id)
                    if excluding.contains(rung) { continue }
                    if let url = await LibreTVSource.resolveEpisodeURL(
                        title: title, year: year, partIndex: partIndex, source: source)
                    {
                        return JuziResolved(url: url, source: rung, sourceCN: "1080P", is4K: false)
                    }
                }
                return nil
            }
            var out: [JuziResolved] = []
            for await item in group {
                if let item { out.append(item) }
            }
            return out
        }
        // 直链 rung 是同步的，不进任务组，直接按梯子顺序放对位置。
        var ordered: [JuziResolved] = []
        if !excluding.contains(cmsDirectID), !directIsCam, partIndex < directEpisodes.count {
            ordered.append(JuziResolved(
                url: directEpisodes[partIndex].url,
                source: cmsDirectID, sourceCN: "1080P", is4K: false))
        }
        // 按梯子顺序排：4K（洛雪→ZJ4K→好好看超清2）→ 789 → 直链
        // → 其他源 → 937 → 麒麟。
        let rank: [String: Int] = [
            lxyyID: 0, dduoID: 1, dduoCO4KID: 2, hhkanAppID: 3,
            hhkanID: 4, lxyy789ID: 5, cmsDirectID: 6,
            parse937ID: 8, qilinID: 9, kankanyaID: 10,
        ]
        func rankOf(_ item: JuziResolved) -> Int {
            if let r = rank[item.source] { return r }
            if item.source.hasPrefix("cms-") { return 7 }
            return 9
        }
        ordered.append(contentsOf: found)
        // 整体按梯子顺序排（直链先放进数组、不能让它抢掉片库的 1080P 位置）。
        ordered.sort { rankOf($0) < rankOf($1) }
        // 同画质只留第一个（面板列档位，不是列源）。
        // 720P 不要：v1.0.23 起影视只留 4K 和 1080P，任何 720P 档都不列。
        var seenLabels = Set<String>()
        var deduped: [JuziResolved] = []
        for item in ordered
        where item.sourceCN != "720P" && seenLabels.insert(item.sourceCN).inserted {
            deduped.append(item)
        }
        // 1080P 档一位都没有：试 937 与麒麟兜底。
        // 平台原地址平时不取（洛雪那路 PoW + 搜索 + 详情整套重跑一次
        // 要 20 秒），只有这里需要时才调一次。
        if !deduped.contains(where: { $0.sourceCN == "1080P" }) {
            if platformURLs.isEmpty {
                platformURLs = await LxyySource.platformURLs(
                    title: title, year: year, partIndex: partIndex)
            }
            if !excluding.contains(parse937ID),
               let url = await Parse937Resolver.resolve(platformURLs: platformURLs)
            {
                deduped.append(JuziResolved(
                    url: url, source: parse937ID, sourceCN: "1080P", is4K: false))
            } else if !excluding.contains(qilinID) {
                for platformURL in platformURLs {
                    if let url = await QilinResolver.resolve(platformURL: platformURL) {
                        deduped.append(JuziResolved(
                            url: url, source: qilinID, sourceCN: "1080P", is4K: false))
                        break
                    }
                }
            }
            // 1080P 档仍一位都没有：看看鸭 rc 最后兜底。
            if !deduped.contains(where: { $0.sourceCN == "1080P" }),
                !excluding.contains(kankanyaID),
                let url = await KankanyaSource.resolve(
                    title: title, year: year, partIndex: partIndex)
            {
                deduped.append(JuziResolved(
                    url: url, source: kankanyaID, sourceCN: "1080P", is4K: false))
            }
        }
        return deduped
    }

    /// 只剩枪版时的探查：自动梯子全灭（allowCam=false 时）才调，
    /// 返回第一条枪版候选（sourceCN 标“枪版”），供画质面板标明、
    /// 让用户自己决定播不播；找不到回 nil（界面照实报没有可播线路）。
    /// 顺序：当前详情本身 → 其他 CMS 源。
    static func camOnlyCandidate(
        title: String, year: String?, partIndex: Int,
        directEpisodes: [LibreTVEpisode], currentSourceID: String?
    ) async -> JuziResolved? {
        if partIndex < directEpisodes.count,
           CamFilter.isCam(title) || CamFilter.isCam(directEpisodes[partIndex].name)
        {
            return JuziResolved(
                url: directEpisodes[partIndex].url,
                source: cmsDirectID, sourceCN: "枪版", is4K: false)
        }
        for source in LibreTVSource.fallbackSources(excludingCurrent: currentSourceID).prefix(4) {
            if let url = await LibreTVSource.resolveEpisodeURL(
                title: title, year: year, partIndex: partIndex, source: source,
                allowCam: true, onlyCam: true)
            {
                return JuziResolved(
                    url: url, source: cmsOtherID(source.id), sourceCN: "枪版", is4K: false)
            }
        }
        return nil
    }

    /// Juzi 路（默认路）的前置 4K：线路选“自动”时先试洛雪 4K，
    /// 没有/播不了再试多多 ZJ4K 4K，再没有才走 Juzi 自己的线路
    ///（含 4K-3）；手动选了线的尊重用户选择。
    /// gate 出滑块时这里也弹验证页（用户点了播放、正等着播）。
    static func lxyyCandidate(title: String, year: String?, partIndex: Int) async -> JuziResolved? {
        if let attempt = await LxyySource.resolve4K(
            title: title, year: year, partIndex: partIndex, allowSliderPrompt: true),
            let url = attempt.playbackURL
        {
            return JuziResolved(url: url, source: lxyyID, sourceCN: "4K", is4K: false)
        }
        if let url = await DduoSource.resolve4K(
            title: title, year: year, partIndex: partIndex)
        {
            return JuziResolved(url: url, source: dduoID, sourceCN: "4K", is4K: false)
        }
        if let url = await DduoSource.resolveCO4K(
            title: title, year: year, partIndex: partIndex)
        {
            return JuziResolved(url: url, source: dduoCO4KID, sourceCN: "4K", is4K: false)
        }
        if let url = await HhkanSource.resolveApp4K(
            title: title, year: year, partIndex: partIndex)
        {
            return JuziResolved(url: url, source: hhkanAppID, sourceCN: "4K", is4K: false)
        }
        if let url = await HhkanSource.resolve4K(
            title: title, year: year, partIndex: partIndex)
        {
            return JuziResolved(url: url, source: hhkanID, sourceCN: "4K", is4K: false)
        }
        return nil
    }
}
