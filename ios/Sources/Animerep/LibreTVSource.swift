import Foundation

/// 影视源（LibreTV 式“只接源”个人版）：通用 Apple CMS 客户端。
///
/// 只做搜索、分类、详情三件事，解析格式参考 LibreTV 的 cms-parser：
/// 搜索回 list（vod_id、vod_name、vod_pic、vod_year、vod_remarks 等），
/// 详情回 vod_play_url，格式是 $$$ 分线路、# 分集、$ 后是地址，
/// 优先取含 .m3u8 的线路，兜底再从 vod_content 里提取 m3u8。
///
/// 内置源（v1.0.22：西瓜影视 74 条全埋——影视类 39 条 + 成人源
/// 33 条 + 创享 1 条 + 荐片 1 条；另保留旧版非凡地址（cj.ffzyapi.com，
/// 不在 74 条里），合计 75 条。如意默认首选。源全埋进软件、界面上
/// 一个源都不显示（“我的”页不列源清单、不显示当前源，播放页“更多”
/// 里没有“当前源”，历史里不显示源名）；源的内部逻辑保留：内置源全在、
/// 默认如意、电影电视剧按画质梯子自动切换（见 QualitySources.swift）。
/// 用户自己填源的入口已藏起来，不填就用内置的。
/// 内置源的删除/恢复状态仍按本机 UserDefaults 走（旧机删过的保持删除）。
enum LibreTVSource {
    /// 内置源：id（本机存激活/删除状态用）、内部名、CMS 地址。
    /// 如意排第一，默认首选（实测最好：仙逆 170 集，
    /// 第 1 集 1920x816 1080P m3u8 直链无加密）。
    /// v1.0.21 曾排除 35 条成人源（与 limi 无关），v1.0.22 全补回：
    /// 成人源与其它源一样走搜索回落、标题精确匹配、画质梯子，
    /// 不单独开入口、不单独显示。荐片也埋进来了，但它搜词被忽略
    /// （实测搜“空枪”回无关的前 10 条），所以不进回落搜索（见
    /// searchIgnoredIDs，与最大/最大点播、百度云/艾旦同类处理）。
    static let builtInSources: [LibreTVSourceInfo] = [
        LibreTVSourceInfo(id: "ruyi", name: "如意", baseURL: "https://cj.rycjapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "hongniu", name: "红牛", baseURL: "https://www.hongniuzy2.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "iqiyi", name: "爱奇艺", baseURL: "https://iqiyizyapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "jisu", name: "极速", baseURL: "https://jszyapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "huohu", name: "火狐", baseURL: "https://hhzyapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "maoyan", name: "猫眼", baseURL: "https://api.maoyanapi.top/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "subo", name: "速博", baseURL: "https://subocaiji.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "xinlang", name: "新浪", baseURL: "https://api.xinlangapi.com/xinlangapi.php/provide/vod/"),
        LibreTVSourceInfo(id: "huya", name: "虎牙", baseURL: "https://www.huyaapi.com/api.php/provide/vod/from/hym3u8/"),
        LibreTVSourceInfo(id: "uku", name: "U酷", baseURL: "https://api.ukuapi88.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "wujin", name: "无尽", baseURL: "https://api.wujinapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "feifan", name: "非凡", baseURL: "http://cj.ffzyapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "guangsu", name: "光速", baseURL: "https://api.guangsuapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "dytt", name: "电影天堂", baseURL: "http://caiji.dyttzyapi.com/api.php/provide/vod/"),
        LibreTVSourceInfo(id: "moduo", name: "魔都", baseURL: "https://www.mdzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "zy360", name: "360资源", baseURL: "https://360zyzz.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "baofeng", name: "暴风", baseURL: "https://bfzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "wujin2", name: "无尽2", baseURL: "https://api.wujinapi.me/api.php/provide/vod"),
        LibreTVSourceInfo(id: "piaoling", name: "飘零", baseURL: "https://p2100.net/api.php/provide/vod"),
        LibreTVSourceInfo(id: "moduoAnime", name: "魔都动漫", baseURL: "https://caiji.moduapi.cc/api.php/provide/vod"),
        LibreTVSourceInfo(id: "jinying", name: "金鹰", baseURL: "https://jyzyapi.com/provide/vod/from/jinyingyun/at/json"),
        LibreTVSourceInfo(id: "douban", name: "豆瓣", baseURL: "https://caiji.dbzy5.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "maotai", name: "茅台", baseURL: "https://caiji.maotaizy.cc/api.php/provide/vod"),
        LibreTVSourceInfo(id: "liangzi", name: "量子", baseURL: "https://cj.lziapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "kuaiche", name: "快车", baseURL: "https://caiji.kuaichezy.org/api.php/provide/vod"),
        LibreTVSourceInfo(id: "shandian", name: "闪电", baseURL: "https://xsd.sdzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "wolong", name: "卧龙", baseURL: "https://wolongzyw.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "ikun", name: "iKun", baseURL: "https://ikunzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "liangzi2", name: "量子2", baseURL: "https://cj.lzcaiji.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "feifan2", name: "非凡2", baseURL: "https://api.ffzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "zuida", name: "最大", baseURL: "https://api.zuidapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "wangwang", name: "旺旺", baseURL: "https://api.wwzy.tv/api.php/provide/vod"),
        LibreTVSourceInfo(id: "baidu", name: "百度云", baseURL: "https://pz.v88.qzz.io/?url=https://api.apibdzy.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "aidan", name: "艾旦", baseURL: "https://pz.v88.qzz.io/?url=https://lovedan.net/api.php/provide/vod"),
        LibreTVSourceInfo(id: "zuida2", name: "最大点播", baseURL: "https://zuidazy.me/api.php/provide/vod"),
        LibreTVSourceInfo(id: "wangwang2", name: "旺旺短剧", baseURL: "https://wwzy.tv/api.php/provide/vod"),
        LibreTVSourceInfo(id: "youzhi", name: "优质", baseURL: "https://api.yzzy-api.com/inc/apijson.php"),
        LibreTVSourceInfo(id: "yaya", name: "鸭鸭", baseURL: "https://cj.yayazy.net/api.php/provide/vod"),
        LibreTVSourceInfo(id: "suoni", name: "索尼", baseURL: "https://suoniapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "yinghua", name: "樱花", baseURL: "https://m3u8.apiyhzy.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "chuangxiang", name: "创享", baseURL: "https://ys.cxkjg.cn/api/provide/vod"),
        LibreTVSourceInfo(id: "madou", name: "麻豆视频", baseURL: "https://91md.me/api.php/provide/vod"),
        LibreTVSourceInfo(id: "aivin", name: "AIvin", baseURL: "http://lbapiby.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "s155", name: "155资源", baseURL: "https://155api.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "yutu", name: "玉兔资源", baseURL: "https://apiyutu.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "fanhao", name: "番号资源", baseURL: "http://fhapi9.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "lsb", name: "老色逼", baseURL: "https://apilsbzy1.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "xiaoji", name: "小鸡资源", baseURL: "https://api.xiaojizy.live/provide/vod"),
        LibreTVSourceInfo(id: "hsck", name: "黄色仓库", baseURL: "https://hsckzy.xyz/api.php/provide/vod"),
        LibreTVSourceInfo(id: "danaizi", name: "大奶子", baseURL: "https://apidanaizi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "jkun", name: "jkun资源", baseURL: "https://jkunzyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "lebo", name: "乐播资源", baseURL: "https://lbapi9.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "naixiang", name: "奶香资源", baseURL: "https://Naixxzy.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "senlin", name: "森林资源", baseURL: "https://beiyong.slapibf.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "lajiao", name: "辣椒资源", baseURL: "https://apilj.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "shayu", name: "鲨鱼资源", baseURL: "https://shayuapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "doudou", name: "豆豆资源", baseURL: "https://api.douapi.cc/api.php/provide/vod"),
        LibreTVSourceInfo(id: "didi", name: "滴滴资源", baseURL: "https://api.ddapi.cc/api.php/provide/vod"),
        LibreTVSourceInfo(id: "heiliao", name: "黑料资源", baseURL: "https://www.heiliaozyapi.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "baiwan", name: "百万资源", baseURL: "https://api.bwzyz.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "taohua", name: "桃花资源", baseURL: "https://thzy1.me/api.php/provide/vod"),
        LibreTVSourceInfo(id: "jingpin", name: "精品资源", baseURL: "https://www.jingpinx.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "ck", name: "CK资源", baseURL: "https://ckzy.me/api.php/provide/vod"),
        LibreTVSourceInfo(id: "souav", name: "souavZY", baseURL: "https://api.souavzyw.net/api.php/provide/vod"),
        LibreTVSourceInfo(id: "xibao", name: "细胞资源", baseURL: "https://www.xxibaozyw.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "xiangjiao", name: "香蕉资源", baseURL: "https://www.xiangjiaozyw.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "meishaonv", name: "美少女", baseURL: "https://www.msnii.com/api/json.php"),
        LibreTVSourceInfo(id: "huangav", name: "黄AVZY", baseURL: "https://www.pgxdy.com/api/json.php"),
        LibreTVSourceInfo(id: "baipiao", name: "白嫖资源", baseURL: "https://www.kxgav.com/api/json.php"),
        LibreTVSourceInfo(id: "xingba", name: "杏吧资源", baseURL: "https://xingba222.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "dadi", name: "大地资源", baseURL: "https://dadiapi.com/feifei"),
        LibreTVSourceInfo(id: "semao", name: "色猫资源", baseURL: "https://caiji.semaozy.net/inc/apijson_vod.php/provide/vod"),
        LibreTVSourceInfo(id: "aosika", name: "奥斯卡", baseURL: "https://aosikazy.com/api.php/provide/vod"),
        LibreTVSourceInfo(id: "siwa", name: "丝袜资源", baseURL: "https://siwazyw.tv/api.php/provide/vod"),
        LibreTVSourceInfo(id: "jianpian", name: "荐片", baseURL: "https://www.kanmovie.com.cn/api/jianpian"),
    ]

    /// 回落搜索 / 画质梯子“其他源” rung 的优先顺序（本机 2026-12-10
    /// 探活 + 之前实测排的；本机不通不等于手机上播不了，顺序只是偏好）。
    /// 最大/最大点播搜词被忽略（回全库），百度云/艾旦代理 404，
    /// 这 4 个不进回落（仍留在内置源里）。
    static let fallbackSearchOrder: [String] = [
        "hongniu", "maoyan", "guangsu", "subo", "moduo", "zy360",
        "liangzi", "ikun", "jisu", "feifan2", "youzhi", "jinying",
        "huohu", "uku", "wujin", "wujin2", "feifan", "dytt",
        "iqiyi", "huya", "liangzi2", "baofeng", "moduoAnime",
        "piaoling", "douban", "maotai", "kuaiche", "shandian",
        "wolong", "wangwang", "yinghua", "suoni", "yaya",
        "wangwang2", "chuangxiang",
        // 成人源（v1.0.22 补回）：排在最后，普通源先试。
        "madou", "aivin", "s155", "yutu", "fanhao", "lsb", "xiaoji",
        "hsck", "danaizi", "jkun", "lebo", "naixiang", "senlin",
        "lajiao", "shayu", "doudou", "didi", "heiliao", "baiwan",
        "taohua", "jingpin", "ck", "souav", "xibao", "xiangjiao",
        "meishaonv", "huangav", "baipiao", "xingba", "dadi", "semao",
        "aosika", "siwa", "jianpian",
    ]

    /// 不进回落搜索的内置源 id（搜词被忽略或代理不通，见上）。
    static let searchIgnoredIDs: Set<String> = ["zuida", "zuida2", "baidu", "aidan", "jianpian"]

    /// 成人源 id（西瓜 74 条里的 🔞 组，v1.0.22 补回）：
    /// 成人内容只在成人源里，普通源搜不到；搜索回落与梯子第 4 rung
    /// 先试前面的普通源，没结果时再试成人源（见 search 与 QualityLadder），
    /// 这样成人片名也能搜到、播到；普通片名不受影响。
    static let adultSourceIDs: [String] = [
        "madou", "aivin", "s155", "yutu", "fanhao", "lsb", "xiaoji",
        "hsck", "danaizi", "jkun", "lebo", "naixiang", "senlin",
        "lajiao", "shayu", "doudou", "didi", "heiliao", "baiwan",
        "taohua", "jingpin", "ck", "souav", "xibao", "xiangjiao",
        "meishaonv", "huangav", "baipiao", "xingba", "dadi", "semao",
        "aosika", "siwa",
    ]

    /// 回落用的源：没被删的内置源（排除当前源与搜词被忽略的），
    /// 按 fallbackSearchOrder 排，没排进来的按内置顺序缀在后面。
    static func fallbackSources(excludingCurrent currentID: String?) -> [LibreTVSourceInfo] {
        let active = activeBuiltInSources.filter {
            $0.id != currentID && !searchIgnoredIDs.contains($0.id)
        }
        let rank = Dictionary(uniqueKeysWithValues: fallbackSearchOrder.enumerated().map { ($1, $0) })
        return active.sorted { (rank[$0.id] ?? 1000) < (rank[$1.id] ?? 1000) }
    }

    /// 本机存储键：只存用户自己填的源地址，不进代码、不进 Git。
    static let storeKey = "limi.libretv.baseURL"
    /// 本机存储键：用户删掉的内置源 id 列表（重启保持删除状态）。
    static let deletedBuiltInIDsKey = "limi.libretv.deletedBuiltInIDs"
    /// 本机存储键：当前在用的源 id（内置源 id，或 "custom" 表示用户填的源；
    /// 没存时默认如意）。
    static let activeSourceIDKey = "limi.libretv.activeSourceID"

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
    /// 实际用的地址看 currentSource（没填时走内置源）。
    static var configuredBaseURL: String? {
        guard let saved = UserDefaults.standard.string(forKey: storeKey),
            let normalized = normalizeBaseURL(saved)
        else { return nil }
        return normalized
    }

    /// 用户删掉的内置源 id 集合。
    static var deletedBuiltInIDs: Set<String> {
        get {
            Set(UserDefaults.standard.stringArray(forKey: deletedBuiltInIDsKey) ?? [])
        }
        set {
            UserDefaults.standard.set(Array(newValue), forKey: deletedBuiltInIDsKey)
        }
    }

    /// 没被删掉的内置源（按内置顺序，如意第一）。
    static var activeBuiltInSources: [LibreTVSourceInfo] {
        let deleted = deletedBuiltInIDs
        return builtInSources.filter { !deleted.contains($0.id) }
    }

    /// 当前在用的源 id：内置源 id，或 "custom"（用户填的源）；没存过是 nil。
    static var activeSourceID: String? {
        get { UserDefaults.standard.string(forKey: activeSourceIDKey) }
        set {
            if let id = newValue {
                UserDefaults.standard.set(id, forKey: activeSourceIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: activeSourceIDKey)
            }
        }
    }

    /// 当前在用的源：用户填的源（激活时）优先；否则按激活的内置源，
    /// 没激活过默认如意；激活的内置源被删了就回第一个没删的；
    /// 全部内置源都被删光且没填自定义源时返回 nil（没源可用）。
    static var currentSource: LibreTVSourceInfo? {
        if activeSourceID == "custom", let custom = configuredBaseURL {
            return LibreTVSourceInfo(id: "custom", name: "自定义源", baseURL: custom)
        }
        if let activeID = activeSourceID,
            let hit = activeBuiltInSources.first(where: { $0.id == activeID })
        {
            return hit
        }
        return activeBuiltInSources.first
    }

    /// 实际用的源地址；没源可用时返回 nil（全部内置源被删光且没填自定义源）。
    static var effectiveBaseURL: String? {
        currentSource?.baseURL
    }

    /// 切换到某个内置源（内部逻辑保留，界面上已不显示源清单）。
    static func setActiveBuiltIn(id: String) {
        guard builtInSources.contains(where: { $0.id == id }) else { return }
        activeSourceID = id
    }

    /// 删掉一个内置源：删了就不再用；删的正好是当前在用的源时，
    /// 激活回到第一个没删的（默认如意）。
    static func deleteBuiltIn(id: String) {
        var deleted = deletedBuiltInIDs
        deleted.insert(id)
        deletedBuiltInIDs = deleted
        if activeSourceID == id {
            activeSourceID = nil
        }
    }

    /// 恢复默认：清掉自定义源 + 恢复全部被删的内置源 + 回到如意。
    static func restoreDefaultSources() {
        UserDefaults.standard.removeObject(forKey: storeKey)
        UserDefaults.standard.removeObject(forKey: deletedBuiltInIDsKey)
        activeSourceID = nil
    }

    static func saveBaseURL(_ raw: String) {
        guard let normalized = normalizeBaseURL(raw) else { return }
        UserDefaults.standard.set(normalized, forKey: storeKey)
        // 填了自定义源就切过去用它。
        activeSourceID = "custom"
    }

    static func clearBaseURL() {
        UserDefaults.standard.removeObject(forKey: storeKey)
        // 清掉自定义源后回到内置源（默认如意）。
        if activeSourceID == "custom" {
            activeSourceID = nil
        }
    }

    private static func requireSource() throws -> LibreTVSourceInfo {
        guard let source = currentSource else { throw LibreTVError.noSourceConfigured }
        return source
    }

    private static func requireBaseURL() throws -> String {
        try requireSource().baseURL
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
    /// 结果带上查的是哪个源（详情和续播路由靠它确认，界面上不显示）。
    /// 第 1 页当前源搜不到时，在其他内置源里找（最多 3 个，每源 6 秒封顶），
    /// 直到有结果；翻页不回落（避免中途换源）。
    static func search(keyword: String, page: Int = 1) async throws -> [LibreTVVideo] {
        let source = try requireSource()
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return [] }
        let first = try await search(keyword: key, page: page, source: source)
        if page == 1, first.isEmpty {
            for alt in fallbackSources(excludingCurrent: source.id).prefix(3) {
                if let hit = await withTimeout(6, {
                    try await search(keyword: key, page: 1, source: alt)
                }), !hit.isEmpty {
                    return hit
                }
            }
            // 成人源第二阶段：成人内容只在成人源里，普通源都搜不到时
            // 再试成人源（同样每源 6 秒封顶、最多 3 个）；普通片名不受
            // 影响（成人源对普通片名回空）。没有这段，排在回落顺序末尾
            // 的成人源永远试不到，等于没加回来。
            for alt in fallbackSources(excludingCurrent: source.id).filter({
                adultSourceIDs.contains($0.id)
            }).prefix(3) {
                if let hit = await withTimeout(6, {
                    try await search(keyword: key, page: 1, source: alt)
                }), !hit.isEmpty {
                    return hit
                }
            }
        }
        return first
    }

    /// 指定源搜索（回落与画质梯子“其他源” rung 用）。
    static func search(keyword: String, page: Int = 1, source: LibreTVSourceInfo) async throws -> [LibreTVVideo] {
        let json = try await fetchJSON(
            base: source.baseURL, query: ["ac": "videolist", "wd": keyword, "pg": String(page)])
        return parseSearchList(json, source: source)
    }

    /// 某源里按标题找片、取某集直链（画质梯子“其他源” rung 用）：
    /// 标题精确匹配优先（同名多条时优先同年份），集号按位置取。
    /// allowCam=false（默认）：片名/备注/集名带枪版标记的不取；
    /// onlyCam=true：只取枪版的（“只剩枪版”的探查用）。
    static func resolveEpisodeURL(
        title: String, year: String?, partIndex: Int, source: LibreTVSourceInfo,
        allowCam: Bool = false, onlyCam: Bool = false
    ) async -> String? {
        guard let list = await withTimeout(5, {
            try await search(keyword: title, page: 1, source: source)
        }),
            let video = TitleMatch.pick(
                list, name: \.name, year: \.year, title: title, videoYear: year,
                allowCam: allowCam || onlyCam, remarks: \.remarks)
        else { return nil }
        let isCam = CamFilter.isCam(video.name)
            || CamFilter.isCam(video.remarks ?? "")
        guard let detail = await withTimeout(5, {
            try await detail(vodId: video.vodId, source: source)
        }), partIndex < detail.episodes.count
        else { return nil }
        let episode = detail.episodes[partIndex]
        let episodeIsCam = CamFilter.isCam(episode.name)
        if onlyCam {
            // 只取枪版：片名/备注/集名任一带枪版标记才算。
            guard isCam || episodeIsCam else { return nil }
        } else if !allowCam {
            // 默认不取枪版：片名/备注/集名任一带标记就不要。
            guard !isCam && !episodeIsCam else { return nil }
        }
        return episode.url
    }

    // MARK: - 分类（电影 / 电视剧）

    /// 分类树：{base}?ac=list，取 class 数组（type_id、type_name、type_pid）。
    /// 源没给分类接口时返回空数组，调用方走 type_name 兜底。
    static func categories() async throws -> [LibreTVSourceCategory] {
        let source = try requireSource()
        let json = try await fetchJSON(base: source.baseURL, query: ["ac": "list"])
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
        let source = try requireSource()
        let merged = await withTaskGroup(of: [LibreTVVideo].self) { group in
            for typeId in typeIDs {
                group.addTask {
                    guard let json = try? await fetchJSON(
                        base: source.baseURL,
                        query: ["ac": "videolist", "t": typeId, "pg": String(page)])
                    else { return [] }
                    return parseSearchList(json, source: source)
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
        let source = try requireSource()
        let json = try await fetchJSON(base: source.baseURL, query: ["ac": "videolist", "pg": String(page)])
        return parseSearchList(json, source: source)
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
        _ = try requireSource()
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
    /// source 是列表页那条片子记的源：详情必须走同一源拿（不同源的
    /// vod_id 可能撞号）；没传时用当前在用的源。
    static func detail(vodId: String, source: LibreTVSourceInfo? = nil) async throws -> LibreTVDetail {
        let resolved: LibreTVSourceInfo
        if let source {
            resolved = source
        } else {
            resolved = try requireSource()
        }
        let base = resolved.baseURL
        for action in ["videolist", "detail"] {
            guard let json = try? await fetchJSON(
                base: base, query: ["ac": action, "ids": vodId]),
                let parsed = parseDetail(json, source: resolved), !parsed.episodes.isEmpty
            else { continue }
            return parsed
        }
        throw LibreTVError.noEpisodes
    }

    // MARK: - 解析（纯函数，与 LibreTV cms-parser 同格式）

    /// 搜索/列表响应 → 统一结果列表。list 为 null 时视为空结果，不报错。
    /// source 是查的是哪个源，记进每条片子里（详情/播放页靠它确认来源）。
    static func parseSearchList(_ json: Any, source: LibreTVSourceInfo? = nil) -> [LibreTVVideo] {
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
                remarks: stringValue(item["vod_remarks"]),
                source: source)
        }
    }

    /// 详情响应 → 统一详情。分集先从 vod_play_url 取，取不到再从
    /// vod_content 里提取 m3u8 直链（集名兜底为“正片”/“第 N 集”）。
    static func parseDetail(_ json: Any, source: LibreTVSourceInfo? = nil) -> LibreTVDetail? {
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
            remarks: stringValue(vod["vod_remarks"]),
            source: source)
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

/// 一个影视源：id（本机存激活/删除状态用）、内部名、CMS 地址。
/// 搜出来/播的每条片子都带着它，详情、续播路由靠它确认这条走的是
/// 哪个源（只在内部流转，界面上不显示源名/源地址）。
struct LibreTVSourceInfo: Hashable {
    let id: String
    let name: String
    let baseURL: String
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
    /// 这条片子是哪个源查出来的（默认路的片子是 nil；另一条路的片子
    /// 搜出来时就记上，详情必须走同一源拿，播起来才能确认来源）。
    let source: LibreTVSourceInfo?

    init(
        vodId: String, name: String, pic: String? = nil, year: String? = nil,
        area: String? = nil, typeName: String? = nil, remarks: String? = nil,
        provider: LibreTVProvider = .cms, cateType: Int? = nil,
        source: LibreTVSourceInfo? = nil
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
        self.source = source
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
        case .noSourceConfigured: return "没有可用的影视源"
        case .invalidResponse: return "源站返回异常"
        case .network(let error): return error.localizedDescription
        case .noEpisodes: return "该片没有找到可播的分集"
        }
    }
}
