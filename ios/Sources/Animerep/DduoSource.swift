import CryptoKit
import Foundation

/// 多多影视 ZJ4K 自建真 4K（v1.0.25）：dduotv01.top 的 zijianm3u8 线。
///
/// 实测（2026-12-11，报告 ~/workspace/zhuiju-sites/sweep-20261211/REPORT-4K2K.md
/// 第 1 节）：三部片全是真 4K HEVC——《空枪》3840×1610 24fps、
/// 《南京照相馆》3840×1610 60fps、《疾风劲草》第 1 集 3840×1616 25fps
///（码率按片走，疾风只有 1.45–2.53Mbps，偏薄）。
///
/// 链路（另实现一套，不是 CMS）：搜索/详情接口 + 签名 + protobuf
/// 编解码（手写）+ POST 解码拿 m3u8 + VLC 播 AES-128 HLS。
/// 签名已攻克，不用 WASM（旧注释说 Swift 里实现 WASM 运行时不可行——
/// 现在签名公式直接复现，WASM 不需要了）：
///   sign = SHA256("finger={finger}&id=com.web.player&nonce={32 个 0}
///          &sk={sk}&time={毫秒戳}&v=1")，大写 hex；
///   finger/sk 是当前 WASM 构建里写死的常量，签名只绑时间戳、不绑
///   token/源名（2026-12-11 纯 Node 重建请求实测：POST 回
///   code=1“解码成功”，m3u8 与 WASM 路径逐字节相同；同日 03:5x
///   本机又跑通一次，公式与常量仍有效）。
/// 请求是 212 字节 protobuf：字段 1=token（明文，含 zijian_ 前缀）、
/// 2=源名（zijianm3u8）、3=时间戳毫秒（varint）、4=32 个 ASCII 0、
/// 5=签名、6=com.web.player、7=1。回包也是 protobuf：
/// 字段 1=code（varint，1=成功）、2=msg、3=m3u8 URL。
/// m3u8 是标准 AES-128 HLS（KEY URI + IV 都在 playlist 里），
/// auth_key 按整点过期——必须播前现解、不能缓存。
///
/// 风险：finger/sk 是当前 WASM 构建的常量，站方重编 WASM 就可能换掉；
/// 解码失败/没这部片都回 nil，梯子自动往下一 rung 走，不黑屏、不报错卡死。
/// BB蓝光（BBA）仍是 1920×804 不是 4K，不接；CO4K 是 APP 专属，网页端
/// 不给解，不接。
enum DduoSource {
    static let base = "https://dduotv01.top"

    /// 两个头都写死在站方 JS bundle 里，是静态常量；
    /// 缺头时所有接口回 {"code":456,"msg":"INVALID_LOGIN_USER"}。
    private static let webSign = "ddtvf65f3a83d6d9ad6f"
    private static let xClient = "8f3d2a1c7b6e5d4c9a0b1f2e3d4c5b6a"

    /// 签名常量（WASM 里 baked 的）：finger 与 sk。
    private static let finger = "WF-2c064bc5b3400788f31b848849bc3a60f835423ba2dfe69d7ea93974c216e4f2"
    private static let sk = "WEB-50a8e9c84a1dc05669a692ded99a2dac46527229e607a7be15db88dbc59059d1"
    private static let nonce = "00000000000000000000000000000000"
    private static let clientID = "com.web.player"
    private static let sourceName = "zijianm3u8"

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
        let token: String
    }

    /// 4K 解析入口：搜索 → 详情取 zijian 组 → 该集 token → POST 解码拿 m3u8。
    /// 25 秒封顶；超时/无结果/解码失败都回 nil（梯子继续往下走）。
    /// allowCam=false（默认）时片名带枪版标记的结果不取。
    static func resolve4K(
        title: String, year: String?, partIndex: Int, allowCam: Bool = false
    ) async -> String? {
        await withTimeout(25) {
            let hits = try await search(title: title)
            guard let hit = TitleMatch.pick(
                hits, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam)
            else { throw QualityError.notFound }
            let (froms, urls) = try await detail(vodId: hit.id)
            guard let zi = froms.firstIndex(of: sourceName), zi < urls.count else {
                throw QualityError.notFound
            }
            let episodes = parseEpisodes(urls[zi])
            guard let ep = episode(episodes, partIndex: partIndex) else {
                throw QualityError.notFound
            }
            return try await decode(token: ep.token)
        }
    }

    /// 集号取集：单集（电影）取唯一那集；多集按位置取，越界取最后一集。
    /// 电影的两集是普通话版/粤语版，partIndex 0 取普通话版。
    private static func episode(_ episodes: [Episode], partIndex: Int) -> Episode? {
        guard !episodes.isEmpty else { return nil }
        if episodes.count == 1 { return episodes[0] }
        return episodes[min(partIndex, episodes.count - 1)]
    }

    /// GET /api.php/web/search/index?wd=&page=&limit= → {code:200, data:[...]}。
    /// 注意搜索结果在 data 数组里（不是 list）；vod_id 可能是数字。
    private static func search(title: String) async throws -> [SearchHit] {
        guard var components = URLComponents(string: base + "/api.php/web/search/index") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [
            URLQueryItem(name: "wd", value: title),
            URLQueryItem(name: "page", value: ""),
            URLQueryItem(name: "limit", value: ""),
        ]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(webSign, forHTTPHeaderField: "web-sign")
        request.setValue(xClient, forHTTPHeaderField: "X-Client")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["code"] as? Int) == 200,
            let items = top["data"] as? [[String: Any]]
        else { throw QualityError.invalidResponse }
        return items.compactMap { item in
            guard let id = qualityStringValue(item["vod_id"]),
                let name = item["vod_name"] as? String, !name.isEmpty
            else { return nil }
            return SearchHit(id: id, name: name, year: qualityStringValue(item["vod_year"]))
        }
    }

    /// GET /api.php/web/vod/get_detail?vod_id= → {code:200,
    /// data:[{vod_play_from, vod_play_url}]}。返回两组平行数组：
    /// from（PAN1/zijianm3u8/CO4K/NBY/qsvip/BBA）与 play_url 分组。
    private static func detail(vodId: String) async throws -> ([String], [String]) {
        guard var components = URLComponents(string: base + "/api.php/web/vod/get_detail") else {
            throw QualityError.invalidResponse
        }
        components.queryItems = [URLQueryItem(name: "vod_id", value: vodId)]
        guard let url = components.url else { throw QualityError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue(webSign, forHTTPHeaderField: "web-sign")
        request.setValue(xClient, forHTTPHeaderField: "X-Client")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            (top["code"] as? Int) == 200,
            let items = top["data"] as? [[String: Any]],
            let first = items.first,
            let from = first["vod_play_from"] as? String,
            let playURL = first["vod_play_url"] as? String
        else { throw QualityError.invalidResponse }
        return (
            from.components(separatedBy: "$$$"),
            playURL.components(separatedBy: "$$$")
        )
    }

    /// zijian 组分集：每集是 `第N集$zijian_<token>`（电影是
    /// `普通话版$zijian_<token>#粤语版$zijian_<token>`）。
    private static func parseEpisodes(_ group: String) -> [Episode] {
        group.components(separatedBy: "#").compactMap { part in
            let pieces = part.split(separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2 else { return nil }
            let token = String(pieces[1])
            guard token.hasPrefix("zijian_") else { return nil }
            return Episode(name: String(pieces[0]), token: token)
        }
    }

    /// POST /api.php/web/decode/url（application/x-protobuf）→
    /// protobuf {code:1, msg:"解码成功", data: m3u8 URL}。
    private static func decode(token: String) async throws -> String {
        let timeMs = Int(Date().timeIntervalSince1970 * 1000)
        let body = buildDecodeRequest(token: token, timeMs: timeMs)
        guard let url = URL(string: base + "/api.php/web/decode/url") else {
            throw QualityError.invalidResponse
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue(webSign, forHTTPHeaderField: "web-sign")
        request.setValue(xClient, forHTTPHeaderField: "X-Client")
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let playURL = parseDecodeResponse(data), playURL.hasPrefix("http")
        else { throw QualityError.invalidResponse }
        return playURL
    }

    /// 签名：SHA256("finger={finger}&id=com.web.player&nonce={32 个 0}
    /// &sk={sk}&time={毫秒戳}&v=1")，大写 hex。只绑时间戳，不绑 token/源名。
    private static func sign(timeMs: Int) -> String {
        let plain = "finger=\(finger)&id=\(clientID)&nonce=\(nonce)&sk=\(sk)&time=\(timeMs)&v=1"
        return SHA256.hash(data: Data(plain.utf8)).map { String(format: "%02X", $0) }.joined()
    }

    // MARK: - protobuf（手写，请求 212 字节；只用到 varint 与 length-delimited）

    private static func varint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        repeat {
            var b = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { b |= 0x80 }
            out.append(b)
        } while v != 0
        return out
    }

    private static func lengthField(_ number: Int, _ string: String) -> Data {
        var out = Data()
        out.append(UInt8((number << 3) | 2))
        let bytes = Data(string.utf8)
        out.append(varint(UInt64(bytes.count)))
        out.append(bytes)
        return out
    }

    private static func varintField(_ number: Int, _ value: UInt64) -> Data {
        var out = Data()
        out.append(UInt8((number << 3) | 0))
        out.append(varint(value))
        return out
    }

    /// 请求：字段 1=token、2=源名、3=时间戳毫秒、4=32 个 0、5=签名、
    /// 6=com.web.player、7=1。
    private static func buildDecodeRequest(token: String, timeMs: Int) -> Data {
        var out = Data()
        out.append(lengthField(1, token))
        out.append(lengthField(2, sourceName))
        out.append(varintField(3, UInt64(timeMs)))
        out.append(lengthField(4, nonce))
        out.append(lengthField(5, sign(timeMs: timeMs)))
        out.append(lengthField(6, clientID))
        out.append(varintField(7, 1))
        return out
    }

    /// 回包：字段 1=code（varint，1=成功）、2=msg、3=m3u8 URL。
    private static func parseDecodeResponse(_ data: Data) -> String? {
        var code: UInt64?
        var playURL: String?
        var index = data.startIndex
        func readVarint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < data.endIndex {
                let byte = data[index]
                index = data.index(after: index)
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
                if shift >= 64 { return nil }
            }
            return nil
        }
        while index < data.endIndex {
            guard let key = readVarint() else { return nil }
            let number = Int(key >> 3)
            let wire = key & 7
            switch wire {
            case 0:
                guard let value = readVarint() else { return nil }
                if number == 1 { code = value }
            case 2:
                guard let length = readVarint(),
                    length <= UInt64(data.endIndex - index)
                else { return nil }
                let end = data.index(index, offsetBy: Int(length))
                if number == 3 {
                    playURL = String(data: data[index..<end], encoding: .utf8)
                }
                index = end
            default:
                return nil
            }
        }
        guard code == 1, let url = playURL, !url.isEmpty else { return nil }
        return url
    }
}
