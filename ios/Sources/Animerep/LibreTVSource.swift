import Foundation

/// 影视源（LibreTV 式“只接源”个人版）：通用 Apple CMS 客户端。
///
/// 只做搜索、分类、详情三件事，解析格式参考 LibreTV 的 cms-parser：
/// 搜索回 list（vod_id、vod_name、vod_pic、vod_year、vod_remarks 等），
/// 详情回 vod_play_url，格式是 $$$ 分线路、# 分集、$ 后是地址，
/// 优先取含 .m3u8 的线路，兜底再从 vod_content 里提取 m3u8。
///
/// 内置默认源：如意（用户 2026-12-10 定要内置，取代 2026-12-09
/// “不用焊死在软件里面”的决定）。没填源时默认用如意；用户自己在
/// “我的”页填的源优先；清除后回内置如意。源地址只在运行时用，
/// 界面不显示来源名。
enum LibreTVSource {
    /// 内置默认源（如意，苹果 CMS；实测最好：仙逆 170 集，
    /// 第 1 集 1920x816 1080P m3u8 直链无加密）。
    static let builtInBaseURL = "https://cj.rycjapi.com/api.php/provide/vod/"

    /// 本机存储键：只存用户自己填的源地址，不进代码、不进 Git。
    static let storeKey = "limi.libretv.baseURL"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config)
    }()

    private static let headers: [String: String] = [
        "User-Agent":
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36",
        "Accept": "application/json",
    ]

    // MARK: - 本机源地址（用户自己填）

    /// 归一化源地址：先从粘贴文本里提取第一个 http(s) 地址（用户可能
    /// 从聊天记录里连同反引号、引号、空格、换行一起复制进来），再去空白、
    /// 去尾部空查询/锚点与斜杠；必须是 http(s) 地址，否则返回 nil（不存）。
    static func normalizeBaseURL(_ raw: String) -> String? {
        let candidate = extractFirstURL(raw) ?? raw
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let stripped = trimmed
            .replacingOccurrences(of: "[?#]+$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        guard stripped.hasPrefix("http://") || stripped.hasPrefix("https://"),
            let url = URL(string: stripped), url.host != nil
        else { return nil }
        return stripped
    }

    /// 从一段文本里提取第一个 http(s) 地址；提不到返回 nil。
    /// 反引号、引号、括号、中文标点都不会被算进地址里。
    private static func extractFirstURL(_ text: String) -> String? {
        guard
            let range = text.range(
                of: #"https?://[^\s"'<>`\)\]。、，,;]+"#, options: .regularExpression)
        else { return nil }
        return String(text[range])
    }

    /// 用户已填的源地址（归一化后）；没填返回 nil。
    /// 注意：这只是用户自己填的值，不是实际用的地址；
    /// 实际用的地址看 effectiveBaseURL（没填时回内置如意）。
    static var configuredBaseURL: String? {
        guard let saved = UserDefaults.standard.string(forKey: storeKey),
            let normalized = normalizeBaseURL(saved)
        else { return nil }
        return normalized
    }

    /// 实际用的源地址：用户填的优先，没填用内置如意；永远非空。
    /// 用户清除自己填的源后，这里回到内置如意，不会变回“没源”。
    static var effectiveBaseURL: String {
        configuredBaseURL ?? builtInBaseURL
    }

    static func saveBaseURL(_ raw: String) {
        guard let normalized = normalizeBaseURL(raw) else { return }
        UserDefaults.standard.set(normalized, forKey: storeKey)
    }

    static func clearBaseURL() {
        UserDefaults.standard.removeObject(forKey: storeKey)
    }

    private static func requireBaseURL() throws -> String {
        // 内置如意后永远有源：用户没填也回内置如意，不再抛 noSourceConfigured。
        // 保留 throws 是为了不改所有调用点的 try，错误分支已走不到。
        effectiveBaseURL
    }

    // MARK: - 通用请求

    private static func apiURL(base: String, query: [String: String]) -> URL? {
        guard var components = URLComponents(string: base) else { return nil }
        var items = components.queryItems ?? []
        items.append(contentsOf: query.map { URLQueryItem(name: $0.key, value: $0.value) })
        components.queryItems = items
        return components.url
    }

    private static func fetchJSON(base: String, query: [String: String]) async throws -> Any {
        guard let url = apiURL(base: base, query: query) else {
            throw LibreTVError.invalidResponse
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let data: Data
        do {
            let (fetched, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LibreTVError.invalidResponse
            }
            data = fetched
        } catch let error as LibreTVError {
            throw error
        } catch {
            throw LibreTVError.network(error)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw LibreTVError.invalidResponse
        }
        return json
    }

    // MARK: - 搜索

    /// 搜索：{base}?ac=videolist&wd=关键词&pg=1（只取第 1 页）。
    static func search(keyword: String, page: Int = 1) async throws -> [LibreTVVideo] {
        let base = try requireBaseURL()
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return [] }
        let json = try await fetchJSON(
            base: base, query: ["ac": "videolist", "wd": key, "pg": String(page)])
        return parseSearchList(json)
    }

    // MARK: - 分类（电影 / 电视剧）

    /// 分类树：{base}?ac=list，取 class 数组（type_id、type_name、type_pid）。
    /// 源没给分类接口时返回空数组，调用方走 type_name 兜底。
    static func categories() async throws -> [LibreTVSourceCategory] {
        let base = try requireBaseURL()
        let json = try await fetchJSON(base: base, query: ["ac": "list"])
        guard let top = json as? [String: Any],
            let raw = top["class"] as? [[String: Any]]
        else { return [] }
        return raw.compactMap { item in
            guard let typeId = stringValue(item["type_id"]),
                let typeName = item["type_name"] as? String,
                !typeName.isEmpty
            else { return nil }
            return LibreTVSourceCategory(
                typeId: typeId, typeName: typeName,
                parentId: stringValue(item["type_pid"]))
        }
    }

    /// 从分类树里算电影 / 电视剧的 type_id：
    /// 电影 = 名字含“电影”的节点及其子节点；
    /// 电视剧 = 名字含“电视剧”的节点及其子节点（国产剧、港剧、韩剧等挂在它下面）。
    static func resolveCategoryIDs(
        from categories: [LibreTVSourceCategory]
    ) -> (movie: [String], tv: [String]) {
        func closure(of roots: [LibreTVSourceCategory]) -> [String] {
            var ids = Set(roots.map(\.typeId))
            var changed = true
            while changed {
                changed = false
                for cat in categories where !ids.contains(cat.typeId) {
                    if let parent = cat.parentId, ids.contains(parent) {
                        ids.insert(cat.typeId)
                        changed = true
                    }
                }
            }
            return Array(ids)
        }
        let movieRoots = categories.filter { $0.typeName.contains("电影") }
        let tvRoots = categories.filter { $0.typeName.contains("电视剧") }
        return (closure(of: movieRoots), closure(of: tvRoots))
    }

    /// 该分类的列表：{base}?ac=videolist&t={type_id}&pg={页}，
    /// 多个 type_id 并行拉、按 vod_id 去重，单个 id 失败只丢该 id 的结果。
    static func videoList(typeIDs: [String], page: Int = 1) async throws -> [LibreTVVideo] {
        let base = try requireBaseURL()
        let merged = await withTaskGroup(of: [LibreTVVideo].self) { group in
            for typeId in typeIDs {
                group.addTask {
                    guard let json = try? await fetchJSON(
                        base: base,
                        query: ["ac": "videolist", "t": typeId, "pg": String(page)])
                    else { return [] }
                    return parseSearchList(json)
                }
            }
            var all: [LibreTVVideo] = []
            for await items in group { all.append(contentsOf: items) }
            return all
        }
        var seen = Set<String>()
        return merged.filter { seen.insert($0.vodId).inserted }
    }

    /// 不筛选的列表：{base}?ac=videolist&pg={页}（分类兜底用）。
    static func videoListUnfiltered(page: Int = 1) async throws -> [LibreTVVideo] {
        let base = try requireBaseURL()
        let json = try await fetchJSON(base: base, query: ["ac": "videolist", "pg": String(page)])
        return parseSearchList(json)
    }

    /// 按 type_name 把列表分成电影 / 电视剧（源没给分类接口时的兜底）：
    /// 电影 = type_name 含“电影”；电视剧 = type_name 含“剧”（且不是电影）。
    static func splitByTypeName(
        _ items: [LibreTVVideo]
    ) -> (movie: [LibreTVVideo], tv: [LibreTVVideo]) {
        var movie: [LibreTVVideo] = []
        var tv: [LibreTVVideo] = []
        for item in items {
            let typeName = item.typeName ?? ""
            if typeName.contains("电影") {
                movie.append(item)
            } else if typeName.contains("剧") {
                tv.append(item)
            }
        }
        return (movie, tv)
    }

    /// 某分类的列表（首页目录与影视目录共用）：
    /// 先走分类树 → type_id → videolist&t=；树里没有该分类时，
    /// 兜底拉不筛选列表、按 type_name 分。
    /// Netflix 没有分类树：按关键词 “Netflix”搜，电影和电视剧都在里面。
    static func categoryVideos(for category: LibreTVCategory, page: Int = 1) async throws -> [LibreTVVideo] {
        if category == .netflix {
            return try await search(keyword: "Netflix", page: page)
        }
        let base = try requireBaseURL()
        _ = base
        if let categories = try? await categories(), !categories.isEmpty {
            let ids = resolveCategoryIDs(from: categories)
            let wanted = category == .movie ? ids.movie : ids.tv
            if !wanted.isEmpty {
                return try await videoList(typeIDs: wanted, page: page)
            }
        }
        let all = try await videoListUnfiltered(page: page)
        let split = splitByTypeName(all)
        return category == .movie ? split.movie : split.tv
    }

    // MARK: - 详情

    /// 详情：先走列表接口 {base}?ac=videolist&ids={vod_id}，
    /// 拿不到播放地址时再试 {base}?ac=detail&ids={vod_id}（同为 CMS 通用接口，
    /// 返回形态一致）；两处都没有分集时报错。
    static func detail(vodId: String) async throws -> LibreTVDetail {
        let base = try requireBaseURL()
        for action in ["videolist", "detail"] {
            guard let json = try? await fetchJSON(
                base: base, query: ["ac": action, "ids": vodId]),
                let parsed = parseDetail(json), !parsed.episodes.isEmpty
            else { continue }
            return parsed
        }
        throw LibreTVError.noEpisodes
    }

    // MARK: - 解析（纯函数，与 LibreTV cms-parser 同格式）

    /// 搜索/列表响应 → 统一结果列表。list 为 null 时视为空结果，不报错。
    static func parseSearchList(_ json: Any) -> [LibreTVVideo] {
        guard let top = json as? [String: Any] else { return [] }
        guard let list = top["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let vodId = stringValue(item["vod_id"]),
                let name = item["vod_name"] as? String,
                !name.isEmpty
            else { return nil }
            return LibreTVVideo(
                vodId: vodId,
                name: name,
                pic: item["vod_pic"] as? String,
                year: stringValue(item["vod_year"]),
                area: stringValue(item["vod_area"]),
                typeName: item["type_name"] as? String,
                remarks: stringValue(item["vod_remarks"]))
        }
    }

    /// 详情响应 → 统一详情。分集先从 vod_play_url 取，取不到再从
    /// vod_content 里提取 m3u8 直链（集名兜底为“正片”/“第 N 集”）。
    static func parseDetail(_ json: Any) -> LibreTVDetail? {
        guard let top = json as? [String: Any],
            let list = top["list"] as? [[String: Any]],
            let vod = list.first
        else { return nil }
        let vodId = stringValue(vod["vod_id"]) ?? ""
        let video = LibreTVVideo(
            vodId: vodId,
            name: (vod["vod_name"] as? String) ?? "",
            pic: vod["vod_pic"] as? String,
            year: stringValue(vod["vod_year"]),
            area: stringValue(vod["vod_area"]),
            typeName: vod["type_name"] as? String,
            remarks: stringValue(vod["vod_remarks"]))
        var episodes = extractEpisodes(from: (vod["vod_play_url"] as? String) ?? "")
        if episodes.isEmpty {
            let urls = extractM3U8URLs(from: (vod["vod_content"] as? String) ?? "")
            episodes = urls.enumerated().map { index, url in
                LibreTVEpisode(name: urls.count == 1 ? "正片" : "第\(index + 1)集", url: url)
            }
        }
        return LibreTVDetail(
            video: video,
            content: vod["vod_content"] as? String,
            episodes: episodes)
    }

    /// 从 vod_play_url 提取分集：格式是 线路1$$$线路2，集1$地址1#集2$地址2。
    /// 优先取含 .m3u8 直链的那条线路；都没有 m3u8 时回退第一条线路。
    /// 集名保留 $ 前面的文字（“第01集”/“正片”），空集名按位置补“第 N 集”。
    static func extractEpisodes(from playURL: String) -> [LibreTVEpisode] {
        guard !playURL.isEmpty else { return [] }
        let groups = playURL
            .components(separatedBy: "$$$")
            .map { group in
                group
                    .components(separatedBy: "#")
                    .compactMap { ep -> LibreTVEpisode? in
                        let parts = ep.split(
                            separator: "$", maxSplits: 1, omittingEmptySubsequences: false)
                        guard parts.count == 2 else { return nil }
                        let url = String(parts[1])
                        guard url.hasPrefix("http://") || url.hasPrefix("https://") else { return nil }
                        return LibreTVEpisode(name: String(parts[0]), url: url)
                    }
            }
            .filter { !$0.isEmpty }
        guard !groups.isEmpty else { return [] }
        let picked = groups.first { $0.contains { $0.url.contains(".m3u8") } } ?? groups[0]
        return picked.enumerated().map { index, ep in
            ep.name.isEmpty
                ? LibreTVEpisode(name: "第\(index + 1)集", url: ep.url) : ep
        }
    }

    /// 从简介文本里兜底提取 m3u8 直链（$https://…m3u8 形式，去重、去 $ 前缀）。
    static func extractM3U8URLs(from text: String) -> [String] {
        guard !text.isEmpty,
            let regex = try? NSRegularExpression(
                pattern: #"\$https?://[^"'\s]+?\.m3u8"#)
        else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        return regex.matches(in: text, range: range).compactMap { match in
            guard let r = Range(match.range, in: text) else { return nil }
            let url = String(text[r]).replacingOccurrences(of: "$", with: "")
            guard seen.insert(url).inserted else { return nil }
            return url
        }
    }

    /// vod_id 等字段可能是数字也可能是字符串，都转成字符串；空值返回 nil。
    private static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let s as String:
            return s.isEmpty ? nil : s
        case let n as NSNumber:
            return n.stringValue
        case let i as Int:
            return String(i)
        default:
            return nil
        }
    }
}

// MARK: - 模型

/// 影视源的提供方：两条路（自定义地址，或默认路）。
/// 详情页据此决定走哪套接口；搜索结果卡与跳转共用同一套 LibreTVVideo。
enum LibreTVProvider: String, Hashable {
    case cms
    case juzi

    /// 界面不显示提供方名字，这里只留内部区分用的叫法。
    var displayName: String {
        switch self {
        case .cms: return "自定义源"
        case .juzi: return "默认源"
        }
    }
}

/// 影视源搜索/列表里的一部片子（vod_id 是源站的字符串 id）。
struct LibreTVVideo: Identifiable, Hashable {
    let vodId: String
    let name: String
    let pic: String?
    let year: String?
    let area: String?
    let typeName: String?
    let remarks: String?
    /// 提供方（默认第一条路，旧调用点不用改；默认路搜索结果填 .juzi）。
    let provider: LibreTVProvider
    /// 服务端给的分类字段（默认路字段 9：电影 20、电视剧 21、动漫 23、
    /// 短剧 24；另一条路没有，留 nil，电影改按 typeName 含“电影”认）。
    /// 详情页靠它认电影：电影只显示一个“播放”按钮，不显示选集网格。
    let cateType: Int?

    init(
        vodId: String, name: String, pic: String? = nil, year: String? = nil,
        area: String? = nil, typeName: String? = nil, remarks: String? = nil,
        provider: LibreTVProvider = .cms, cateType: Int? = nil
    ) {
        self.vodId = vodId
        self.name = name
        self.pic = pic
        self.year = year
        self.area = area
        self.typeName = typeName
        self.remarks = remarks
        self.provider = provider
        self.cateType = cateType
    }

    var id: String { vodId }

    /// 映射给现有 Video / PlayerSession 用的 Int id：vod_id 能转数字就直接用，
    /// 否则用稳定的 FNV-1a 折叠（String.hashValue 每次启动会变，不能用）。
    /// 直连模式不走动漫共和国的历史/下载，这个 id 只在会话内用。
    var numericID: Int {
        if let number = Int(vodId) { return number }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in vodId.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int(truncatingIfNeeded: hash & 0x7FFF_FFFF_FFFF_FFFF)
    }

    /// 转现有 Video（只为复用 PlayerView / VideoCard 的展示与播放链路，
    /// 不走动漫共和国的详情/历史接口）。
    func toVideo() -> Video {
        Video(
            id: numericID, cid: nil, name: name, ename: nil,
            area: area, year: year, continu: remarks, total: nil,
            isend: nil, pic: pic, type: typeName, content: nil,
            actor: nil, director: nil, hits: nil, updated_at: nil,
            ischarge: nil, gold: nil)
    }
}

/// 一集：集名 + m3u8 直链。
struct LibreTVEpisode: Hashable {
    let name: String
    let url: String
}

/// 影视源详情：片子信息 + 分集直链列表。
struct LibreTVDetail {
    let video: LibreTVVideo
    let content: String?
    let episodes: [LibreTVEpisode]
}

/// 源站分类树里的一项（ac=list 的 class 数组）。
struct LibreTVSourceCategory {
    let typeId: String
    let typeName: String
    let parentId: String?
}

/// 首页目录里的新增入口：电影 / 电视剧 / Netflix。
/// Netflix 不是分类接口里的分类（电影=20、电视剧=21），它是按关键词
/// “Netflix”搜出来的片子，电影和电视剧都在里面；原有动漫频道
/// （日漫、国漫等）不在这里，全保留在首页。
enum LibreTVCategory: String, Hashable, CaseIterable, Identifiable {
    case movie
    case tv
    case netflix

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movie: return "电影"
        case .tv: return "电视剧"
        case .netflix: return "Netflix"
        }
    }
}

enum LibreTVError: LocalizedError {
    case noSourceConfigured
    case invalidResponse
    case network(Error)
    case noEpisodes

    var errorDescription: String? {
        switch self {
        case .noSourceConfigured: return "还没填影视源，去“我的”页填写自己的源地址"
        case .invalidResponse: return "源站返回异常"
        case .network(let error): return error.localizedDescription
        case .noEpisodes: return "该片没有找到可播的分集"
        }
    }
}
