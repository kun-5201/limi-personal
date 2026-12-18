import SwiftUI

/// 整合搜索结果项：动漫（动漫共和国）与影视（CMS/默认路）两路结果
/// 合并在同一个网格里，点开进各自详情页。
enum UnifiedSearchItem: Identifiable {
    case anime(Video)
    case film(LibreTVVideo)

    var id: String {
        switch self {
        case .anime(let video): return "anime-\(video.id)"
        case .film(let video): return "film-\(video.source?.id ?? video.provider.rawValue)-\(video.vodId)"
        }
    }

    var badge: String {
        switch self {
        case .anime: return "动漫"
        case .film: return "影视"
        }
    }

    // MARK: - 去重（v1.0.37，用户定：同名只显示一个，不显示重复的）

    private var rawTitle: String {
        switch self {
        case .anime(let video): return video.name
        case .film(let video): return video.name
        }
    }

    /// 归一化标题：大小写/全半角折叠后只留字母数字（含汉字），
    /// 去掉空格标点。季/部等字保留，不同季不算重复。
    var normalizedTitle: String {
        let folded = rawTitle.folding(
            options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
            locale: nil)
        return String(folded.filter { $0.isLetter || $0.isNumber })
    }

    /// 年份取第一个四位数字；拿不到为 nil（不作为区分依据）。
    var dedupeYear: String? {
        let raw: String?
        switch self {
        case .anime(let video): raw = video.year
        case .film(let video): raw = video.year
        }
        guard let raw else { return nil }
        var digits = ""
        for ch in raw {
            if ch.isNumber {
                digits.append(ch)
                if digits.count == 4 { return digits }
            } else {
                digits = ""
            }
        }
        return nil
    }

    /// 类型桶：动漫/电影/电视剧/综艺/韩剧…。动漫路恒为动漫；
    /// 影视路按 typeName 认，认不出为 nil（不作为区分依据）。
    /// 同名但类型桶明确不同（如动漫版 vs 真人电视剧）保留两条。
    var dedupeBucket: String? {
        switch self {
        case .anime:
            return "动漫"
        case .film(let video):
            guard let typeName = video.typeName, !typeName.isEmpty else { return nil }
            if typeName.contains("动漫") || typeName.contains("动画") { return "动漫" }
            if typeName.contains("综艺") { return "综艺" }
            if typeName.contains("韩") { return "韩剧" }
            if typeName.contains("电影") || typeName.contains("片") { return "电影" }
            if typeName.contains("剧") { return "电视剧" }
            return nil
        }
    }

    /// 是否同一部：归一化标题相同，且年份不冲突（同年或一方缺失）、
    /// 类型桶不冲突（同桶或一方认不出）。同名不同年份保留多条。
    func isSameWork(as other: UnifiedSearchItem) -> Bool {
        guard !normalizedTitle.isEmpty,
              normalizedTitle == other.normalizedTitle else { return false }
        if let a = dedupeYear, let b = other.dedupeYear, a != b { return false }
        if let a = dedupeBucket, let b = other.dedupeBucket, a != b { return false }
        return true
    }

    /// 可达画质等级（用户定：重复的只显示画质最高的那个）。
    /// 判定口径只用已知路线能力 + 结果自带画质标签，不逐条解析直链：
    /// 动漫路能橘子/洛雪升真 4K、影视路梯子有 4K 档，两路可达等级同为 3；
    /// 标签标 4K 记 3、标 1080 记 2，取路线能力与标签的较高者。
    var qualityTier: Int {
        let label: String
        switch self {
        case .anime(let video): label = video.continu ?? ""
        case .film(let video): label = video.remarks ?? ""
        }
        let labelTier: Int
        if label.uppercased().contains("4K") {
            labelTier = 3
        } else if label.contains("1080") {
            labelTier = 2
        } else {
            labelTier = 0
        }
        return max(3, labelTier)
    }

    /// 保留优先级：先比可达画质等级，同级动漫标题优先动漫路
    /// （升 4K/登录/历史都在那条）、影视优先影视路，
    /// 再比信息完整度（封面/集数/年份）。
    var dedupeScore: Int {
        var completeness = 0
        var routePreference = 0
        switch self {
        case .anime(let video):
            routePreference = 1
            if let pic = video.pic, !pic.isEmpty { completeness += 2 }
            if video.continu?.isEmpty == false || (video.total ?? 0) > 0 { completeness += 1 }
            if dedupeYear != nil { completeness += 1 }
        case .film(let video):
            if dedupeBucket != "动漫" { routePreference = 1 }
            if let pic = video.pic, !pic.isEmpty { completeness += 2 }
            if video.remarks?.isEmpty == false { completeness += 1 }
            if dedupeYear != nil { completeness += 1 }
        }
        return qualityTier * 100 + routePreference * 10 + completeness
    }
}


/// 整合搜索状态模型（v1.0.36）：状态放 ObservableObject 里，
/// 两路结果回来在 MainActor 上追加发布。旧版把 @State 放在 View 里、
/// 用任务组子任务捕获 View 副本改状态，用户报搜索不到资源；
/// 接口本机复现两路都通（动漫《仙逆》3 条、CMS《空枪》2 条），
/// 改成模型持有状态后追加/发布路径单一可靠。
/// 影视路 provider=juzi 时橘子搜不到/失败再落回 CMS 搜；
/// 每路 15 秒超时封顶，一路慢不挡另一路先显示。
@MainActor
final class UnifiedSearchModel: ObservableObject {
    @Published private(set) var items: [UnifiedSearchItem] = []
    @Published private(set) var hasSearched = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingMore = false
    @Published private(set) var errorMessage: String?

    private var animePage = 1
    private var animeLoaded = 0
    private var animeTotal = 0
    private var filmPage = 1
    private var filmHasMore = false
    private var generation = 0
    private var keyword = ""
    private var provider: LibreTVProvider = .cms
    private let pageSize = 20

    func clear() {
        generation += 1
        items = []
        hasSearched = false
        isLoading = false
        isLoadingMore = false
        errorMessage = nil
        animePage = 1
        animeLoaded = 0
        animeTotal = 0
        filmPage = 1
        filmHasMore = false
    }

    func search(keyword raw: String, provider: LibreTVProvider) async {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        generation += 1
        let gen = generation
        keyword = key
        self.provider = provider
        items = []
        errorMessage = nil
        hasSearched = true
        isLoading = true
        isLoadingMore = false
        animePage = 1
        animeLoaded = 0
        animeTotal = 0
        filmPage = 1
        filmHasMore = false
        AppLog.log("[search] unified start keyword=\(key) provider=\(provider.rawValue)")

        async let animeOK: Bool = searchAnime(key: key, page: 1, gen: gen)
        async let filmOK: Bool = searchFilm(key: key, page: 1, gen: gen)
        let (a, f) = await (animeOK, filmOK)
        guard gen == generation else { return }
        isLoading = false
        if items.isEmpty, !a, !f {
            errorMessage = "搜索失败，请检查网络后重试"
        }
        AppLog.log("[search] unified done items=\(items.count) animeOK=\(a) filmOK=\(f)")
    }

    func loadMore() async {
        guard hasSearched, !isLoading, !isLoadingMore, !keyword.isEmpty else { return }
        let wantAnime = animeLoaded < animeTotal
        let wantFilm = filmHasMore
        guard wantAnime || wantFilm else { return }
        isLoadingMore = true
        let gen = generation
        let key = keyword
        if wantAnime {
            _ = await searchAnime(key: key, page: animePage + 1, gen: gen)
        }
        if wantFilm, gen == generation {
            _ = await searchFilm(key: key, page: filmPage + 1, gen: gen)
        }
        if gen == generation { isLoadingMore = false }
    }

    /// 动漫路一页：15 秒封顶，成功追加并返回 true。
    private func searchAnime(key: String, page: Int, gen: Int) async -> Bool {
        let data = await withTimeout(15) {
            try await APIClient.shared.search(key: key, limit: self.pageSize, page: page)
        }
        guard gen == generation else { return true }
        guard let data else {
            AppLog.log("[search] anime fail/timeout page=\(page)")
            return false
        }
        animePage = page
        animeTotal = data.total
        animeLoaded += data.items.count
        append(data.items.map { .anime($0) })
        AppLog.log("[search] anime page=\(page) got=\(data.items.count) total=\(data.total)")
        return true
    }

    /// 影视路一页：provider=juzi 先橘子、搜不到/失败落回 CMS；
    /// CMS 路内部已有其他源回落。每路 15 秒封顶。
    private func searchFilm(key: String, page: Int, gen: Int) async -> Bool {
        var list: [LibreTVVideo]?
        if provider == .juzi, page == 1 {
            let juzi = await withTimeout(15) {
                try await JuziSource.search(keyword: key, page: page)
            }
            if let juzi, !juzi.items.isEmpty {
                list = juzi.items.map { $0.toLibreTVVideo() }
                AppLog.log("[search] film juzi got=\(list?.count ?? 0)")
            } else {
                AppLog.log("[search] film juzi empty/fail, fallback cms")
            }
        }
        if list == nil {
            list = await withTimeout(15) {
                try await LibreTVSource.search(keyword: key, page: page)
            }
            if let list {
                AppLog.log("[search] film cms page=\(page) got=\(list.count)")
            }
        }
        guard gen == generation else { return true }
        guard let list else {
            AppLog.log("[search] film fail/timeout page=\(page)")
            return false
        }
        filmPage = page
        filmHasMore = !list.isEmpty
        append(list.map { .film($0) })
        return true
    }

    /// 追加并去重（v1.0.37）：同 id 跳过；同名同年份/同类型只留一条，
    /// 后到的重复条不追加，已显示的若后到路优先级更高则原地替换
    /// （同位置，不闪烁跳位）。两路先后到达与分页追加都走这里。
    private func append(_ newItems: [UnifiedSearchItem]) {
        var dropped = 0
        for item in newItems {
            if items.contains(where: { $0.id == item.id }) {
                dropped += 1
                continue
            }
            if let index = items.firstIndex(where: { $0.isSameWork(as: item) }) {
                dropped += 1
                if item.dedupeScore > items[index].dedupeScore {
                    items[index] = item
                }
                continue
            }
            items.append(item)
        }
        if dropped > 0 {
            AppLog.log("[search] dedupe dropped=\(dropped) kept=\(items.count)")
        }
    }
}

struct SearchView: View {
    @StateObject private var api = APIClient.shared
    // v1.0.4：首页搜索框点过来时用的聚焦请求位（AnimerepApp 持有，
    // 首页点搜索框置 true，聚完焦这里清掉）。
    @Binding var focusRequest: Bool
    @FocusState private var isSearchFocused: Bool
    // 影视路提供方（与首页分类共用同一选择，界面不显示选择器）。
    @AppStorage("limi.libretv.provider") private var providerRaw = "cms"
    private var provider: LibreTVProvider {
        LibreTVProvider(rawValue: providerRaw) ?? .cms
    }
    @State private var keyword = ""
    @StateObject private var model = UnifiedSearchModel()
    private var items: [UnifiedSearchItem] { model.items }
    private var hasSearched: Bool { model.hasSearched }
    private var isLoading: Bool { model.isLoading }
    private var isLoadingMore: Bool { model.isLoadingMore }
    private var errorMessage: String? { model.errorMessage }
    // v1.0.4：原版搜索页两块——热门搜索（/app/video/list 按 hits 排序取前 6，
    // 没有专用接口，名字不写死）+ 本机搜索关键词历史（UserDefaults 存，
    // 去重、最新在前、最多 20 个）。
    @State private var hotSearches: [Video] = []
    @State private var hotSearchLoaded = false
    @State private var searchHistory: [String] = []

    private let searchHistoryKey = "animerep.searchHistory"
    private let searchHistoryMax = 20

    init(focusRequest: Binding<Bool> = .constant(false)) {
        self._focusRequest = focusRequest
    }

    private let pageSize = 20
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 整合搜索（v1.0.35）：不再分动漫/影视，一个搜索框两路并行查，
                // 结果合并在一个网格。搜索框样式照原版：深灰圆角长条 + 放大镜，
                // 右边红色“搜索”文字按钮。
                HStack(spacing: 8) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(Color.white.opacity(0.7))
                        TextField("搜索动漫、电影、电视剧", text: $keyword)
                            .focused($isSearchFocused)
                            .foregroundColor(.white)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { Task { await search() } }
                        if !keyword.isEmpty {
                            Button {
                                keyword = ""
                                clearResults()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(Color.white.opacity(0.7))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(AnimerepTokens.darkCard)
                    .clipShape(RoundedRectangle(cornerRadius: AnimerepTokens.radius20))
                    Button("搜索") {
                        Task { await search() }
                    }
                    .fontWeight(.semibold)
                    .foregroundColor(AnimerepTokens.accent)
                }
                .padding()

                if isLoading, items.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, items.isEmpty {
                    ErrorBanner(message: errorMessage)
                } else if hasSearched, !isLoading, items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("没有找到相关内容")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !hasSearched {
                    // 未搜状态：原版两块——热门搜索 + 历史记录（点词条直接搜）；
                    // 有结果时只显示结果。
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            hotSearchSection
                            if !searchHistory.isEmpty {
                                searchHistorySection
                            }
                        }
                        .padding(.vertical, 8)
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(items) { item in
                                resultLink(item)
                                    .onAppear {
                                        if item.id == items.last?.id {
                                            Task { await loadMore() }
                                        }
                                    }
                            }
                        }
                        .padding(.horizontal)
                        if isLoading || isLoadingMore {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        if !items.isEmpty, !isLoading, !isLoadingMore {
                            Text("共 \(items.count) 条结果")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.bottom, 8)
                        }
                    }
                }
            }
            .navigationTitle("搜索")
            .navigationDestination(for: Video.self) { video in
                DetailView(video: video)
            }
            .navigationDestination(for: LibreTVVideo.self) { video in
                LibreTVDetailView(video: video)
            }
            .task {
                loadSearchHistory()
                await loadHotSearch()
            }
            .onAppear {
                // 首页点搜索框切过来时：请求位还在就聚焦（切 tab 时
                // 本页可能刚创建，onChange 还没挂上，onAppear 兜底）。
                if focusRequest { focusSearchField() }
            }
            .onChange(of: focusRequest) { newValue in
                if newValue { focusSearchField() }
            }
        }
    }

    /// 结果卡：动漫/影视各自原卡片，左上角小角标区分（照卡片已有
    /// 黑胶囊角标样式），点开进各自详情页。
    @ViewBuilder
    private func resultLink(_ item: UnifiedSearchItem) -> some View {
        switch item {
        case .anime(let video):
            NavigationLink(value: video) {
                VideoCard(video: video)
                    .overlay(alignment: .topLeading) { badge(item.badge) }
            }
            .buttonStyle(.plain)
        case .film(let video):
            NavigationLink(value: video) {
                LibreTVVideoCard(video: video)
                    .overlay(alignment: .topLeading) { badge(item.badge) }
            }
            .buttonStyle(.plain)
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.55), in: Capsule())
            .padding(6)
    }

    private func clearResults() {
        model.clear()
    }

    /// 首页搜索框点过来时聚焦输入框：切 tab 后视图刚出现，直接聚焦可能丢，
    /// 晚一拍再聚焦；聚完把请求位清掉。
    private func focusSearchField() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            isSearchFocused = true
            focusRequest = false
        }
    }

    // MARK: - 热门搜索（v1.0.4，按原版搜索页）

    /// 热门搜索：两列排名，前三名彩色数字块（1 红、2 橙、3 黄），后面灰色数字；
    /// 点词条填入关键词并立即搜。数据走真实 /app/video/list 按 hits 排序取前 6，
    /// 没有专用接口，名字不写死；取不到或为空显示原版空态“当前无热门搜索”。
    private var hotSearchSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("热门搜索")
                .font(.animerepBody(size: AnimerepTokens.size16, weight: .bold))
                .foregroundColor(AnimerepTokens.ink)
            if hotSearches.isEmpty {
                Text("当前无热门搜索")
                    .font(.animerepBody(size: AnimerepTokens.size14))
                    .foregroundColor(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    alignment: .leading, spacing: 12
                ) {
                    ForEach(Array(hotSearches.enumerated()), id: \.element.id) { index, video in
                        Button {
                            keyword = video.name
                            Task { await search() }
                        } label: {
                            HStack(spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.animerepBody(size: AnimerepTokens.size13, weight: .bold))
                                    .foregroundColor(hotRankTextColor(index))
                                    .frame(width: 20, height: 20)
                                    .background(
                                        hotRankColor(index),
                                        in: RoundedRectangle(cornerRadius: 5))
                                Text(video.name)
                                    .font(.animerepBody(size: AnimerepTokens.size14))
                                    .foregroundColor(AnimerepTokens.ink)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal)
    }

    private func hotRankColor(_ index: Int) -> Color {
        switch index {
        case 0: return AnimerepTokens.accent
        case 1: return Color.orange
        case 2: return Color.yellow
        default: return Color.black.opacity(0.08)
        }
    }

    private func hotRankTextColor(_ index: Int) -> Color {
        // 黄底配白字看不清，用墨色；红/橙底配白字，灰底配次级墨色。
        if index == 2 { return AnimerepTokens.ink }
        if index < 3 { return .white }
        return AnimerepTokens.ink2
    }

    private func loadHotSearch() async {
        guard !hotSearchLoaded else { return }
        hotSearchLoaded = true
        if let data = try? await api.videoList(sort: "hits", limit: 6, page: 1) {
            hotSearches = data.items
        }
    }

    // MARK: - 搜索历史（v1.0.4，本机关键词）

    /// 历史记录：灰色圆角词条 chips（自动换行），点词条填入并立即搜；
    /// 右上角垃圾桶直接清空（原版就是直接清，不弹确认）。
    private var searchHistorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("历史记录")
                    .font(.animerepBody(size: AnimerepTokens.size16, weight: .bold))
                    .foregroundColor(AnimerepTokens.ink)
                Spacer()
                Button {
                    clearSearchHistory()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            FlowLayout(spacing: 8) {
                ForEach(searchHistory, id: \.self) { word in
                    Button {
                        keyword = word
                        Task { await search() }
                    } label: {
                        Text(word)
                            .font(.animerepBody(size: AnimerepTokens.size14))
                            .foregroundColor(AnimerepTokens.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal)
    }

    private func loadSearchHistory() {
        searchHistory = UserDefaults.standard.stringArray(forKey: searchHistoryKey) ?? []
    }

    /// 每次成功搜索后记关键词：去重、最新在前、最多 20 个。
    private func saveSearchKeyword(_ word: String) {
        let key = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        var list = searchHistory.filter { $0 != key }
        list.insert(key, at: 0)
        if list.count > searchHistoryMax { list = Array(list.prefix(searchHistoryMax)) }
        searchHistory = list
        UserDefaults.standard.set(list, forKey: searchHistoryKey)
    }

    private func clearSearchHistory() {
        searchHistory = []
        UserDefaults.standard.removeObject(forKey: searchHistoryKey)
    }

    // MARK: - 整合搜索（v1.0.35，状态模型 v1.0.36）

    private func search() async {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        saveSearchKeyword(key)
        await model.search(keyword: key, provider: provider)
    }

    private func loadMore() async {
        await model.loadMore()
    }
}

/// 简单流式布局：历史记录 chips 按宽度自动换行（iOS 16+ Layout 协议）。
private struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let width = proposal.width ?? 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + spacing
                lineHeight = 0
            }
            lineHeight = max(lineHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: width, height: y + lineHeight)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for sub in subviews {
            let size = sub.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + spacing
                lineHeight = 0
            }
            sub.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            lineHeight = max(lineHeight, size.height)
            x += size.width + spacing
        }
    }
}
