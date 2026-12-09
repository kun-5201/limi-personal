import Foundation
import CommonCrypto
import CryptoKit

/// 首页轮播的视频来源：哲风壁纸（haowallpaper.com）的宽屏动态壁纸。
///
/// 每次打开 App 换一批、在 App 里每 5 分钟再换一批：每次拉一页随机的
/// 电脑动态列表（wpType "3,4"，最热），取其中 4 条 16:9 的动态壁纸。
/// 内置的 4 个视频只作拉不到时的兜底。
/// 只调 16:9：wpType "3,4" 本来就是电脑动态（宽屏），再按宽高比
/// 1.7–1.85 过滤一次，竖屏（type 5/6）和其他比例进不来。
///
/// 画质（2026-12-10 本机实测，结论）：
/// - 4K 原画质走 /common/file/getCompleteUrl/<wtId>，返回 dw3 的原视频
///   直链（实测挑中的一条 rw=3840 rh=2160，即真 4K 源）。
/// - 必须带登录 token：匿名调回 401「未授权」，哪怕先验证通过也还是 401。
/// - 带登录 token 调回 HTTP 305、体 {"status":305,"msg":"[错误的请求 -> 3004]"}，
///   3004 就是站方的人机验证墙；走哲风 App 同款静默自动验证一次
///   （GET /pc/certify/challenge 拿题 → 本地算 SHA-256 工作量证明 →
///   POST /pc/certify/verify 提交，站方回「验证成功」）后重试，同一
///   session 里再调回 200、拿到原视频链接；换一个新 session 不验证
///   又是 305（验证状态存在 session 的 cookie 里；App 里全程用
///   URLSession.shared，cookie 会留下来，后面几张不用再验证）。
/// - x-hw-trace 头不用带：实测带与不带验证后都回 200，这里不带。
/// - token 绝不写进代码：用户自己在「我的」页粘贴哲风账号 token，
///   只存本机 UserDefaults（key limi.hao.token），不填时轮播仍用
///   960x540 预览（pre_cache_file 的 mp4，实测 960x540、H.264、3 秒左右
///   循环），直接拉流播。
/// - 原视频链接是 5 分钟一次性签名链接，AVPlayer 分段拉流/循环重播
///   可能第二次请求就失效；所以拿到链接立刻下载到 Caches 再播本地
///   文件（哲风 App 原图也是拿到立刻下载），单张下载失败就回落到
///   这张的 960x540 预览，不拖垮整批。
///
/// 接口就是哲风壁纸 App 自己的那套（AES-128-CBC + PKCS7，请求体加密后
/// 放 GET 参数 data；响应外层 {status,msg,data 密文}，同一密钥解密）：
/// GET https://haowallpaper.com/link/pc/wallpaper/wallpaperList
/// 密钥和格式照哲风 App 的 Crypto.swift 原样抄，不用重新发现。
/// 列表不用登录（匿名 token 即可）；视频地址是公开 CDN 直链。
enum HaoCarouselSource {
    static let apiBase = "https://haowallpaper.com/link"
    static let cdnBase = "https://img.haowallpaper.com"

    /// 注意第 10 位是大写字母 O，不是数字 0（和哲风 App 里同一串）。
    private static let key = "68zhehao2O776519"
    private static let iv = "aa176b7519e84710"

    /// 哲风壁纸登录 token：用户在「我的」页自己粘贴，只存本机
    /// UserDefaults，不进代码、不进 Git、不上传。见文件头画质说明。
    private static let tokenDefaultsKey = "limi.hao.token"

    static var savedToken: String? {
        let raw = UserDefaults.standard.string(forKey: tokenDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? nil : raw
    }

    static func saveToken(_ token: String) {
        let raw = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { clearToken(); return }
        UserDefaults.standard.set(raw, forKey: tokenDefaultsKey)
    }

    static func clearToken() {
        UserDefaults.standard.removeObject(forKey: tokenDefaultsKey)
    }

    enum HaoCarouselError: Error {
        case encryptFailed
        case decryptFailed
        case invalidResponse
        case serverError(String)
        case formatChanged
        case notEnoughVideos
        case needsHumanCheck
        case notLoggedIn
        case queued
    }

    /// 一批里挑中的一条：壁纸 id（拿原画质用）+ 960x540 预览地址（兜底）。
    private struct Pick: Hashable {
        let wtId: String
        let previewURL: URL
    }

    /// 拉一批：随机一页电脑动态里 4 条 16:9 动态壁纸。
    /// 有 token 就逐张拿 4K 原画质（下载到本地播），单张失败回落预览；
    /// 没 token 就直接用 4 条 960x540 预览。
    /// 不够 4 条再随机换一页试一次；还是不够就抛错，调用方用内置视频兜底。
    static func fetchBatch() async throws -> [URL] {
        let first = try await fetchPage(1)
        let total = first.total
        let maxPage = max(1, total / 12)
        var page = Int.random(in: 1...maxPage)
        var list = page == 1 ? first.items : try await fetchPage(page).items
        var picks = pickVideos(from: list)
        if picks.count < 4 {
            page = Int.random(in: 1...maxPage)
            list = try await fetchPage(page).items
            picks += pickVideos(from: list).filter { !picks.contains($0) }
        }
        guard picks.count >= 4 else { throw HaoCarouselError.notEnoughVideos }
        picks = Array(picks.prefix(4))
        guard let token = savedToken else { return picks.map { $0.previewURL } }
        // 有 token：逐张拿原画质；3004 时一整批只静默验证一次（验证状态
        // 存在 URLSession.shared 的 cookie 里，后面几张直接过）。
        let verifyState = VerifyState()
        var urls: [URL] = []
        for pick in picks {
            urls.append(await originalOrPreview(pick: pick, token: token, verifyState: verifyState))
        }
        pruneCache(keeping: Set(picks.map { $0.wtId }))
        return urls
    }

    /// 一批里 3004 只验证一次的记号（inout 不能跨 await，用盒子传）。
    private final class VerifyState {
        var verified = false
    }

    /// 单张：拿 4K 原画质下到本地；拿不到（没验证过、排队中、下载失败）
    /// 就回落到这张的 960x540 预览。
    private static func originalOrPreview(pick: Pick, token: String, verifyState: VerifyState) async -> URL {
        do {
            switch try await fetchOriginalURLWithVerify(wtId: pick.wtId, token: token, verifyState: verifyState) {
            case .url(let remote):
                if let local = try? await downloadToCache(remoteURL: remote, wtId: pick.wtId) {
                    return local
                }
                return pick.previewURL
            case .queued:
                return pick.previewURL
            }
        } catch {
            return pick.previewURL
        }
    }

    /// 拿原画质链接：3004 时静默自动验证一次后重试（一批只验证一次，
    /// verifyState 由调用方传进传出）。
    private static func fetchOriginalURLWithVerify(wtId: String, token: String, verifyState: VerifyState) async throws -> OriginalURLResult {
        do {
            return try await fetchOriginalURL(wtId: wtId, token: token)
        } catch HaoCarouselError.needsHumanCheck {
            guard !verifyState.verified else { throw HaoCarouselError.needsHumanCheck }
            verifyState.verified = true
            guard await autoVerifyHumanCheck(token: token) else {
                throw HaoCarouselError.needsHumanCheck
            }
            return try await fetchOriginalURL(wtId: wtId, token: token)
        }
    }

    /// 一页里挑 16:9 的宽屏动态：type 3/4（电脑动态）、带 videoPath、
    /// previewPath 是 .mp4、宽高比 1.7–1.85。
    /// 用 previewPath（pre_cache_file，实测 960x540 16:9），不用
    /// videoPath（video_reduce_file，又小、宽高比还不一定是 16:9）。
    private static func pickVideos(from items: [[String: Any]]) -> [Pick] {
        var picks: [Pick] = []
        for item in items {
            let type = intValue(item["type"])
            guard type == 3 || type == 4,
                  let wtId = item["wtId"] as? String, !wtId.isEmpty,
                  let videoPath = item["videoPath"] as? String, !videoPath.isEmpty,
                  let previewPath = item["previewPath"] as? String,
                  previewPath.hasSuffix(".mp4"),
                  let rw = doubleValue(item["rw"]),
                  let rh = doubleValue(item["rh"]), rh > 0
            else { continue }
            let ratio = rw / rh
            guard ratio > 1.7, ratio < 1.85 else { continue }
            if let url = URL(string: cdnBase + previewPath) {
                picks.append(Pick(wtId: wtId, previewURL: url))
            }
        }
        return picks
    }

    /// 一页列表：total + 原始条目字典（只取要用的字段，不建模型）。
    private static func fetchPage(_ page: Int) async throws -> (total: Int, items: [[String: Any]]) {
        let payload: [String: Any] = [
            "page": page, "rows": 12, "sortType": 3, "wpType": "3,4",
            "lbId": "", "isFavorites": false,
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
        guard let jsonString = String(data: jsonData, encoding: .utf8),
              let cipher = encryptBase64(plaintext: jsonString),
              let encoded = cipher.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let url = URL(string: apiBase + "/pc/wallpaper/wallpaperList?data=" + encoded)
        else { throw HaoCarouselError.encryptFailed }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://haowallpaper.com/homeView?isSel=false&page=1", forHTTPHeaderField: "Referer")
        request.setValue(anonymousToken(), forHTTPHeaderField: "token")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw HaoCarouselError.invalidResponse
        }
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let status = intValue(envelope["status"])
        else { throw HaoCarouselError.invalidResponse }
        guard status == 200 else {
            throw HaoCarouselError.serverError(envelope["msg"] as? String ?? "")
        }
        guard let cipherText = envelope["data"] as? String, !cipherText.isEmpty else {
            throw HaoCarouselError.invalidResponse
        }
        if cipherText.hasPrefix("hwa1.") { throw HaoCarouselError.formatChanged }
        guard let plain = decryptBase64(cipherText),
              let plainData = plain.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: plainData) as? [String: Any],
              let items = json["list"] as? [[String: Any]]
        else { throw HaoCarouselError.decryptFailed }
        return (total: intValue(json["total"]) ?? 0, items: items)
    }

    // MARK: - 4K 原画质：getCompleteUrl + 静默自动验证（哲风 App 2.1.14/2.1.15 同款）

    enum OriginalURLResult {
        case url(URL)
        case queued
    }

    /// 原图/原视频直链：GET /common/file/getCompleteUrl/<wtId>，登录 token
    /// 走 `token` 请求头；匿名调返回 401。成功返回原视频直链；原视频还在
    /// 生成时返回 202（queued）；登录 token 调到人机验证墙时 HTTP 305、
    /// 体 {"status":305,"msg":"[错误的请求 -> 3004]"}，抛 needsHumanCheck
    /// 让调用方静默验证后重试。x-hw-trace 不用带（本机实测带与不带都回 200）。
    /// 全程用 URLSession.shared：验证状态存在它的 cookie 里，重试才认。
    private static func fetchOriginalURL(wtId: String, token: String) async throws -> OriginalURLResult {
        guard let url = URL(string: apiBase + "/common/file/getCompleteUrl/\(wtId)") else {
            throw HaoCarouselError.invalidResponse
        }
        let (data, response) = try await URLSession.shared.data(for: baseRequest(url: url, token: token))
        guard let http = response as? HTTPURLResponse else { throw HaoCarouselError.invalidResponse }
        switch http.statusCode {
        case 200:
            break
        case 202:
            return .queued
        case 401:
            throw HaoCarouselError.notLoggedIn
        default:
            let msg = envelopeMessage(from: data)
            if msg.contains("3004") { throw HaoCarouselError.needsHumanCheck }
            throw HaoCarouselError.serverError(msg.isEmpty ? "HTTP \(http.statusCode)" : msg)
        }
        // 200：data 可能是明文 URL 字符串，也可能是通用外层
        // {status,msg,data}（data 是明文 URL 或 CBC 密文），也可能是
        // {"url": "..."} 对象——三种都兼容处理。
        if let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           text.hasPrefix("http"), let url = URL(string: text) {
            return .url(url)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HaoCarouselError.invalidResponse
        }
        if let status = intValue(json["status"]) {
            if status == 202 { return .queued }
            if status == 401 { throw HaoCarouselError.notLoggedIn }
            if status == 3004 { throw HaoCarouselError.needsHumanCheck }
            guard status == 200 else { throw HaoCarouselError.serverError(json["msg"] as? String ?? "") }
        }
        if let dataString = json["data"] as? String {
            if dataString.hasPrefix("hwa1.") { throw HaoCarouselError.formatChanged }
            let plain = dataString.hasPrefix("http")
                ? dataString
                : (decryptBase64(dataString) ?? "")
            let candidate = plain
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if candidate.hasPrefix("http"), let url = URL(string: candidate) {
                return .url(url)
            }
            if let plainData = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: plainData) as? [String: Any],
               let url = urlFromObject(obj) {
                return .url(url)
            }
        }
        if let dataObject = json["data"] as? [String: Any],
           let url = urlFromObject(dataObject) {
            return .url(url)
        }
        throw HaoCarouselError.invalidResponse
    }

    private static func urlFromObject(_ obj: [String: Any]) -> URL? {
        for key in ["url", "completeUrl", "fileUrl", "downloadUrl"] {
            if let value = obj[key] as? String,
               value.hasPrefix("http"), let url = URL(string: value) {
                return url
            }
        }
        return nil
    }

    private static func envelopeMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let msg = json["msg"] as? String, !msg.isEmpty {
            return msg
        }
        return ""
    }

    /// 原视频直链下载到 Caches/hao-carousel/<wtId>.mp4 再播本地文件。
    /// 同一 wtId 已下过就直接复用（原视频内容不变）；签名链接 5 分钟
    /// 过期、一次有效，播直链循环重播可能失效，所以不播直链。
    private static func downloadToCache(remoteURL: URL, wtId: String) async throws -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hao-carousel", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent("\(wtId).mp4")
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 180
        let (tmpURL, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw HaoCarouselError.invalidResponse
        }
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: tmpURL, to: dest)
        return dest
    }

    /// 只留当批的 4 个缓存文件，旧批的删掉，不让 4K 视频越攒越多。
    private static func pruneCache(keeping wtIds: Set<String>) {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("hao-carousel", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "mp4" {
            if !wtIds.contains(file.deletingPathExtension().lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Altcha 人机验证（哲风 App 2.1.14/2.1.15 同款，静默版）

    private struct AltchaChallenge {
        var algorithm: String
        var challenge: String
        var maxnumber: Int
        var salt: String
        var signature: String
    }

    /// Altcha 挑战：GET /pc/certify/challenge。先按明文 JSON 解，失败再按 envelope 解。
    private static func fetchCertifyChallenge(token: String) async throws -> AltchaChallenge {
        let url = URL(string: apiBase + "/pc/certify/challenge")!
        let (data, response) = try await URLSession.shared.data(for: baseRequest(url: url, token: token))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw HaoCarouselError.invalidResponse
        }
        if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let parsed = parseChallenge(dict) {
            return parsed
        }
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              intValue(envelope["status"]) == 200,
              let cipherText = envelope["data"] as? String, !cipherText.isEmpty,
              !cipherText.hasPrefix("hwa1."),
              let plain = decryptBase64(cipherText),
              let plainData = plain.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: plainData) as? [String: Any],
              let parsed = parseChallenge(dict)
        else { throw HaoCarouselError.invalidResponse }
        return parsed
    }

    private static func parseChallenge(_ dict: [String: Any]) -> AltchaChallenge? {
        guard let challenge = dict["challenge"] as? String, !challenge.isEmpty,
              let salt = dict["salt"] as? String, !salt.isEmpty,
              let signature = dict["signature"] as? String
        else { return nil }
        return AltchaChallenge(
            algorithm: dict["algorithm"] as? String ?? "SHA-256",
            challenge: challenge,
            maxnumber: intValue(dict["maxnumber"]) ?? 1_000_000,
            salt: salt,
            signature: signature)
    }

    /// Altcha 验证：POST /pc/certify/verify，明文 JSON 体 {"payload": base64}。
    /// 站方要的是把五字段拼成紧凑 JSON 再 Base64 后的 payload；直接发原字段
    /// 站方回 HTTP 400、永远通不过。返回是否通过。
    private static func verifyCertify(number: Int, challenge: AltchaChallenge, token: String) async throws -> Bool {
        let payloadObject: [String: Any] = [
            "algorithm": challenge.algorithm,
            "challenge": challenge.challenge,
            "number": number,
            "salt": challenge.salt,
            "signature": challenge.signature,
        ]
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payloadObject) else {
            return false
        }
        let payload = payloadData.base64EncodedString()
        var request = baseRequest(url: URL(string: apiBase + "/pc/certify/verify")!, method: "POST", token: token)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["payload": payload])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if let verified = json["verified"] as? Bool { return verified }
        if let status = intValue(json["status"]) { return status == 200 }
        return false
    }

    /// 静默自动验证：站方 3004 是服务端强制的，客户端关不掉，
    /// 但可以不弹界面、在后台自己算完再提交。拿题 → 本地算 SHA-256
    /// 工作量证明（找 number 使 SHA256(salt + number) 的十六进制以
    /// challenge 开头，盐原样用含 `?expires=...&` 后缀）→ verify。
    /// 全程无界面、无需用户点按；失败返回 false，调用方不再重试。
    private static func autoVerifyHumanCheck(token: String) async -> Bool {
        do {
            let challenge = try await fetchCertifyChallenge(token: token)
            var found: Int? = nil
            for number in 0..<challenge.maxnumber {
                if Task.isCancelled { return false }
                let digest = SHA256.hash(data: Data("\(challenge.salt)\(number)".utf8))
                let hex = digest.map { String(format: "%02x", $0) }.joined()
                if hex.hasPrefix(challenge.challenge) {
                    found = number
                    break
                }
                if number % 4096 == 0 {
                    await Task.yield()
                }
            }
            guard let number = found else { return false }
            return try await verifyCertify(number: number, challenge: challenge, token: token)
        } catch {
            return false
        }
    }

    /// 带 token 的通用请求：Accept + Referer + token（没 token 就匿名 ack_）。
    private static func baseRequest(url: URL, method: String = "GET", token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://haowallpaper.com/homeView?isSel=false&page=1", forHTTPHeaderField: "Referer")
        request.setValue(token ?? anonymousToken(), forHTTPHeaderField: "token")
        return request
    }

    /// 未登录时的匿名 token：ack_<毫秒时间戳><0–999999999 随机数>。
    private static func anonymousToken() -> String {
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        let random = Int.random(in: 0...999_999_999)
        return "ack_\(millis)\(random)"
    }

    /// 明文 JSON 字符串 -> Base64 密文（AES-128-CBC + PKCS7）。
    private static func encryptBase64(plaintext: String) -> String? {
        guard let plainData = plaintext.data(using: .utf8),
              let keyData = key.data(using: .utf8),
              let ivData = iv.data(using: .utf8),
              let cipherData = crypt(data: plainData, key: keyData, iv: ivData, operation: CCOperation(kCCEncrypt))
        else { return nil }
        return cipherData.base64EncodedString()
    }

    /// Base64 密文 -> 明文 JSON 字符串（去掉尾部 \0）。
    private static func decryptBase64(_ base64: String) -> String? {
        guard let cipherData = Data(base64Encoded: base64, options: .ignoreUnknownCharacters),
              let keyData = key.data(using: .utf8),
              let ivData = iv.data(using: .utf8),
              let plainData = crypt(data: cipherData, key: keyData, iv: ivData, operation: CCOperation(kCCDecrypt))
        else { return nil }
        var bytes = [UInt8](plainData)
        while bytes.last == 0 { bytes.removeLast() }
        return String(bytes: bytes, encoding: .utf8)
    }

    private static func crypt(data: Data, key: Data, iv: Data, operation: CCOperation) -> Data? {
        let bufferSize = data.count + kCCBlockSizeAES128
        var buffer = Data(count: bufferSize)
        var numBytes = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                data.withUnsafeBytes { dataPtr in
                    buffer.withUnsafeMutableBytes { bufferPtr in
                        CCCrypt(operation,
                                CCAlgorithm(kCCAlgorithmAES),
                                CCOptions(kCCOptionPKCS7Padding),
                                keyPtr.baseAddress, key.count,
                                ivPtr.baseAddress,
                                dataPtr.baseAddress, data.count,
                                bufferPtr.baseAddress, bufferSize,
                                &numBytes)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        buffer.count = numBytes
        return buffer
    }

    /// 站方数字字段有时是 Int、有时是字符串数字，两边都认。
    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let s = value as? String { return Int(s) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let n = value as? Double { return n }
        if let n = value as? Int { return Double(n) }
        if let s = value as? String { return Double(s) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}
