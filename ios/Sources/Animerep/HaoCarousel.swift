import Foundation
import CommonCrypto

/// 首页轮播的视频来源：哲风壁纸（haowallpaper.com）的宽屏动态壁纸。
///
/// 每次打开 App 换一批、在 App 里每 5 分钟再换一批：每次拉一页随机的
/// 电脑动态列表（wpType "3,4"，最热），取其中 4 条 16:9 的预览视频。
/// 预览视频是站方 pre_cache_file 的 mp4（实测 960x540、H.264、3 秒左右
/// 循环），直接拉流播，不用下载进 bundle；内置的 4 个视频只作拉不到时的兜底。
/// 只调 16:9：wpType "3,4" 本来就是电脑动态（宽屏），再按宽高比
/// 1.7–1.85 过滤一次，竖屏（type 5/6）和其他比例进不来。
///
/// 画质说明：4K 原画质调不到——原图走 /common/file/getCompleteUrl，
/// 匿名调实测回 401「未授权」，必须登录；哲风登录本身未解决（用户报
/// 登录不上），且原图链接是 5 分钟一次性签名链接，播放器分段拉流也
/// 用不了。所以轮播用预览（960x540），先保证能播；等哲风登录修好
/// 再看原画质。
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

    enum HaoCarouselError: Error {
        case encryptFailed
        case decryptFailed
        case invalidResponse
        case serverError(String)
        case formatChanged
        case notEnoughVideos
    }

    /// 拉一批：随机一页电脑动态里 4 条 16:9 预览视频的地址。
    /// 不够 4 条再随机换一页试一次；还是不够就抛错，调用方用内置视频兜底。
    static func fetchBatch() async throws -> [URL] {
        let first = try await fetchPage(1)
        let total = first.total
        let maxPage = max(1, total / 12)
        var page = Int.random(in: 1...maxPage)
        var list = page == 1 ? first.items : try await fetchPage(page).items
        var urls = pickVideos(from: list)
        if urls.count < 4 {
            page = Int.random(in: 1...maxPage)
            list = try await fetchPage(page).items
            urls += pickVideos(from: list).filter { !urls.contains($0) }
        }
        guard urls.count >= 4 else { throw HaoCarouselError.notEnoughVideos }
        return Array(urls.prefix(4))
    }

    /// 一页里挑 16:9 的宽屏动态预览视频：type 3/4（电脑动态）、
    /// 带 videoPath、previewPath 是 .mp4、宽高比 1.7–1.85。
    /// 用 previewPath（pre_cache_file，实测 960x540 16:9），不用
    /// videoPath（video_reduce_file，又小、宽高比还不一定是 16:9）。
    private static func pickVideos(from items: [[String: Any]]) -> [URL] {
        var urls: [URL] = []
        for item in items {
            let type = intValue(item["type"])
            guard type == 3 || type == 4,
                  let videoPath = item["videoPath"] as? String, !videoPath.isEmpty,
                  let previewPath = item["previewPath"] as? String,
                  previewPath.hasSuffix(".mp4"),
                  let rw = doubleValue(item["rw"]),
                  let rh = doubleValue(item["rh"]), rh > 0
            else { continue }
            let ratio = rw / rh
            guard ratio > 1.7, ratio < 1.85 else { continue }
            if let url = URL(string: cdnBase + previewPath) {
                urls.append(url)
            }
        }
        return urls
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
