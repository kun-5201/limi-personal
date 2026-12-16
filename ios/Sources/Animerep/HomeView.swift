import SwiftUI

/// 首页：按用户发的 4 张原版截图改版，设计语言按 lizikun 的 token 来
/// （纸面底、墨色字、lizikun 字号/圆角级数；频道选中态粉色液态玻璃按用户 10:50 定）。
/// 顶部大标题是页面内容的第一行（不是导航标题），标题文字是“limi”。
/// 轮播是哲风壁纸的宽屏动态壁纸（HaoCarouselSource 拉流，不再用 /app/banners/ 的图；
/// 内置的 4 个 HEVC 视频只作拉不到时的兜底）：静音自动循环播，一次只显示一个，
/// 30 秒自动切下一个（4 个循环），左右滑也能手动切；打开 App 换一批，
/// 在 App 里每 5 分钟再换一批；点按视频进 App 正常播放器播（有返回按钮，能回首页）。
/// v1.0.3：默认频道是“推荐”（原版默认推荐页：轮播 + 推荐·日漫 / 推荐·国漫分区，
/// 数据走真实 /app/video/list，按频道 + weight 权重取；没有专用推荐接口，
/// 分区来源见 loadRecommended）；每个分区标题行右侧常驻“查看更多”，点按进
/// 全部视频筛选页（带该分区的频道筛选）；上滑后顶部出现常驻顶栏显示品牌 limi。
/// v1.0.4：推荐页按原版复刻——不再只写死日漫/国漫两个分区，按 /app/channel/
/// 返回的全部顶级频道（顺序和名字都按接口来）各建一个“推荐·<频道名>”分区，
/// 各取 weight 前 10 条，每个分区标题行右侧都有常驻“查看更多”；没数据的分区跳过。
/// v1.0.4：首页顶部按原版加搜索行——频道 chips 行下方、轮播图上方；深灰圆角长条
///（放大镜 + “点击搜索视频”），点按切到搜索 tab 并聚焦输入框；右边红色圆形按钮
///（白色网格图标）进全部视频筛选页。为放这一行，顶部顺序按原版改成
/// 标题 → 频道 chips → 搜索行 → 轮播图 → 分区。
struct HomeView: View {
    @StateObject private var api = APIClient.shared
    @StateObject private var carousel = CarouselPlayerManager()
    // v1.0.4：首页搜索行点按要切 tab——selectedTab 是 AnimerepApp 的
    // TabView selection，searchFocusRequest 是让搜索页输入框聚焦的请求位。
    @Binding var selectedTab: Int
    @Binding var searchFocusRequest: Bool
    @State private var channels: [Channel] = []
    @State private var videos: [Video] = []
    @State private var total = 0
    @State private var page = 1
    @State private var isRecommended = true
    @State private var recommendedSections: [RecommendedSection] = []
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var carouselSelection = 0
    /// 轮播 30 秒自动切换：每 30 秒切到下一个，4 个循环；左右滑手动切
    /// 也会重计 30 秒（每个视频都播满 30 秒再切）。
    @Environment(\.scenePhase) private var scenePhase
    @State private var isHomeVisible = false
    @State private var carouselTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    /// 轮播换批：打开 App 换一次、在 App 里每 5 分钟再换一次。
    /// carouselBatchLoaded 只拦“打开就换”的那一次（切页回来不重换）。
    @State private var carouselBatchLoaded = false
    @State private var batchTimer = Timer.publish(every: 300, on: .main, in: .common).autoconnect()
    @State private var showAllVideos = false
    @State private var allVideosChannel: Channel?
    // 目录新增入口（影视源个人版）：Netflix / 电影 / 电视剧 / 韩剧 / 综艺。走影视源接口，
    // 不动原有动漫列表逻辑与推荐分区。点按后在首页直接切到该分类的列表
    //（和点动漫目录一样），不跳新页。
    @State private var libreTVCategorySelected: LibreTVCategory?
    @State private var libreTVItems: [LibreTVVideo] = []
    @State private var libreTVPage = 1
    @State private var libreTVServerPage = 1
    @State private var libreTVHasMore = true
    @State private var showStickyTopBar = false

    private let pageSize = 20
    /// 列表网格：每行 4 个卡片（推荐分区、动漫、Netflix、电影、电视剧都用这套）。
    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    init(
        selectedTab: Binding<Int> = .constant(0),
        searchFocusRequest: Binding<Bool> = .constant(false)
    ) {
        self._selectedTab = selectedTab
        self._searchFocusRequest = searchFocusRequest
        // 轮播页面的小圆点：白点 / 半透明白点（原版截图样式）。
        UIPageControl.appearance().currentPageIndicatorTintColor = .white
        UIPageControl.appearance().pageIndicatorTintColor = UIColor.white.withAlphaComponent(0.4)
    }

    var body: some View {
        GeometryReader { outer in
            NavigationStack {
                ZStack(alignment: .top) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 16) {
                            // 滚动位置探针：大标题滚出屏幕后顶栏出现。
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: ScrollOffsetKey.self,
                                    value: proxy.frame(in: .named("homeScroll")).minY)
                            }
                            .frame(height: 0)
                            Text("deadman")
                                .font(.animerepDisplay(size: AnimerepTokens.size39, weight: .bold))
                                .foregroundColor(AnimerepTokens.ink)
                                .padding(.horizontal)
                                .padding(.top, 32)
                            channelChips
                            homeSearchRow
                            videoCarousel
                            if isRecommended {
                                if recommendedSections.isEmpty {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 24)
                                } else {
                                    ForEach(recommendedSections) { section in
                                        recommendSection(
                                            title: "推荐·\(section.channel.name)",
                                            videos: section.videos,
                                            channel: section.channel)
                                    }
                                }
                            } else if libreTVCategorySelected != nil {
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(libreTVItems) { video in
                                        NavigationLink(value: video) {
                                            LibreTVVideoCard(video: video)
                                        }
                                        .buttonStyle(.plain)
                                        .onAppear {
                                            if video.id == libreTVItems.last?.id {
                                                Task { await loadMore() }
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal)
                                if isLoading, libreTVItems.isEmpty {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 24)
                                }
                                if isLoadingMore {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                                if !libreTVItems.isEmpty {
                                    Text("共 \(libreTVItems.count) 部")
                                        .font(.animerepBody(size: AnimerepTokens.size12))
                                        .foregroundColor(AnimerepTokens.ink3)
                                        .frame(maxWidth: .infinity)
                                        .padding(.bottom, 8)
                                }
                            } else {
                                LazyVGrid(columns: columns, spacing: 16) {
                                    ForEach(videos) { video in
                                        NavigationLink(value: video) {
                                            VideoCard(video: video)
                                        }
                                        .buttonStyle(.plain)
                                        .onAppear {
                                            if video.id == videos.last?.id {
                                                Task { await loadMore() }
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal)
                                if isLoadingMore {
                                    ProgressView()
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                }
                                if !videos.isEmpty, videos.count < total {
                                    Text("共 \(total) 部")
                                        .font(.animerepBody(size: AnimerepTokens.size12))
                                        .foregroundColor(AnimerepTokens.ink3)
                                        .frame(maxWidth: .infinity)
                                        .padding(.bottom, 8)
                                }
                            }
                        }
                    }
                    .coordinateSpace(name: "homeScroll")
                    .onPreferenceChange(ScrollOffsetKey.self) { minY in
                        let show = minY < -90
                        if show != showStickyTopBar { showStickyTopBar = show }
                    }
                    .background(AnimerepTokens.paper)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: Video.self) { video in
                        DetailView(video: video)
                    }
                    .navigationDestination(for: LibreTVVideo.self) { video in
                        LibreTVDetailView(video: video)
                    }
                    .navigationDestination(isPresented: $showAllVideos) {
                        AllVideosView(channel: allVideosChannel, allChannels: channels)
                    }
                    .refreshable { await reload() }
                    .task {
                        await initialLoad()
                        await refreshCarouselBatchIfNeeded()
                    }
                    .onAppear {
                        isHomeVisible = true
                        if carousel.players.first?.currentItem == nil, !carousel.currentURLs.isEmpty {
                            carousel.load(urls: carousel.currentURLs)
                        }
                        carousel.play(index: carouselSelection)
                    }
                    .onDisappear {
                        isHomeVisible = false
                        carousel.releaseAll()
                    }
                    .onChange(of: carouselSelection) { newValue in
                        carousel.play(index: newValue)
                        // 手动滑或自动切都重计 30 秒：切完的视频播满 30 秒再切下一个。
                        restartCarouselTimer()
                    }
                    .onReceive(carouselTimer) { _ in
                        // 只在首页可见、App 在前台时自动切；切到详情页、
                        // 别的 tab 或回后台都不切，回来才继续。
                        guard isHomeVisible, scenePhase == .active,
                              !carousel.players.isEmpty else { return }
                        carouselSelection = (carouselSelection + 1) % carousel.players.count
                    }
                    .onReceive(batchTimer) { _ in
                        // 在 App 里每 5 分钟换一批轮播视频：只在首页可见、
                        // App 在前台时换；切到别的 tab 或回后台时不换。
                        guard isHomeVisible, scenePhase == .active,
                              carouselBatchLoaded else { return }
                        Task { await refreshCarouselBatch() }
                    }
                    .overlay {
                        if isLoading, videos.isEmpty, !isRecommended {
                            ProgressView()
                        }
                    }
                    // 加载失败不弹提示：列表留空或留旧内容，下拉可重试。
                    // 上滑后常驻顶栏：品牌 limi（只改首页顶栏行为，App 图标名与
                    // bundle 显示名不动）。
                    if showStickyTopBar {
                        stickyTopBar(topInset: outer.safeAreaInsets.top)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showStickyTopBar)
        }
    }

    /// 上滑后顶部常驻顶栏：品牌 limi + 纸面底 + 底部分隔线。
    private func stickyTopBar(topInset: CGFloat) -> some View {
        VStack(spacing: 0) {
            AnimerepTokens.paper
                .frame(height: topInset)
            HStack {
                Text("deadman")
                    .font(.animerepDisplay(size: AnimerepTokens.size20, weight: .bold))
                    .foregroundColor(AnimerepTokens.ink)
                Spacer()
            }
            .padding(.horizontal)
            .frame(height: 48)
            .background(AnimerepTokens.paper)
            Divider()
        }
        .background(AnimerepTokens.paper)
        .shadow(color: .black.opacity(0.05), radius: 4, y: 2)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// 首页搜索行（v1.0.4，按原版频道页复刻）：频道 chips 行下方、轮播图上方；
    /// 深灰圆角长条，放大镜 + “点击搜索视频”；右边红色圆形按钮（白色网格图标）
    /// 进全部视频筛选页。点搜索框切到搜索 tab 并让输入框聚焦（不在首页再造
    /// 一个搜索框输入态，输入仍在 SearchView 里）。
    private var homeSearchRow: some View {
        HStack(spacing: 10) {
            Button {
                searchFocusRequest = true
                selectedTab = 1
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.7))
                    Text("点击搜索视频")
                        .font(.animerepBody(size: AnimerepTokens.size14))
                        .foregroundColor(Color.white.opacity(0.7))
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(AnimerepTokens.darkCard)
                .clipShape(RoundedRectangle(cornerRadius: AnimerepTokens.radius20))
            }
            .buttonStyle(.plain)
            Button {
                allVideosChannel = nil
                showAllVideos = true
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(AnimerepTokens.accent)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
    }

    /// 视频轮播：16:9 圆角卡片 + 底部居中小圆点；只放视频画面，不加标题。
    /// 一次只显示一个视频（4 个循环，左右滑手动切，30 秒自动切一个）。
    /// 只显示，不点按进入：点它不要进详情、不要播视频、不要跳转
    ///（用户定；之前“点不进去”不是 bug，就是不要进去）。
    private var videoCarousel: some View {
        TabView(selection: $carouselSelection) {
            ForEach(carousel.players.indices, id: \.self) { index in
                CarouselVideoLayer(player: carousel.players[index])
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .always))
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: AnimerepTokens.radius20))
        .padding(.horizontal)
    }

    /// 首页只留 7 个目录，按这个顺序：推荐、动漫、Netflix、电影、电视剧、韩剧、综艺。
    /// 原来的全部、日漫、国漫、剧场、美漫、特摄、动态漫、少儿、猜你想看
    /// 这些频道入口全删了；推荐分区本身保留（里面有国漫内容，是对的）。
    private var channelChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // “推荐”是默认目录（原来首页的推荐分区，按观看量排）。
                Button {
                    guard !isRecommended else { return }
                    isRecommended = true
                    libreTVCategorySelected = nil
                    Task { await loadRecommendedIfNeeded() }
                } label: {
                    Text("推荐")
                        .font(.animerepBody(size: AnimerepTokens.size16, weight: isRecommended ? .semibold : .regular))
                        .foregroundColor(isRecommended ? .white : Color.white.opacity(0.7))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassChipTinted(isRecommended ? AnimerepTokens.channelSelected : Color.black)
                }
                .buttonStyle(.plain)
                // “动漫”：全部动漫的列表（不过滤频道），和推荐同一套网格。
                animeChip
                // Netflix、电影、电视剧、韩剧、综艺：点按在首页直接切到该分类的列表，不跳新页。
                ForEach([LibreTVCategory.netflix, .movie, .tv, .korean, .variety]) { category in
                    libreTVChip(category: category)
                }
            }
            .padding(.horizontal)
        }
    }

    /// “动漫”目录：选中态是不推荐、且没选影视分类；点按切到全部动漫列表。
    private var animeChip: some View {
        let selected = !isRecommended && libreTVCategorySelected == nil
        return Button {
            guard !selected else { return }
            isRecommended = false
            libreTVCategorySelected = nil
            Task { await reload() }
        } label: {
            Text("动漫")
                .font(.animerepBody(size: AnimerepTokens.size16, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? .white : Color.white.opacity(0.7))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassChipTinted(selected ? AnimerepTokens.channelSelected : Color.black)
        }
        .buttonStyle(.plain)
    }

    /// 影视目录入口（和动漫目录同一个样式与选中态）：
    /// 点按在首页直接切到该分类的列表，不跳新页。
    private func libreTVChip(category: LibreTVCategory) -> some View {
        let selected = !isRecommended && libreTVCategorySelected == category
        return Button {
            guard !selected else { return }
            isRecommended = false
            libreTVCategorySelected = category
            Task { await loadLibreTV(page: 1) }
        } label: {
            Text(category.title)
                .font(.animerepBody(size: AnimerepTokens.size16, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? .white : Color.white.opacity(0.7))
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glassChipTinted(selected ? AnimerepTokens.channelSelected : Color.black)
        }
        .buttonStyle(.plain)
    }

    /// 推荐分区：标题行 + 每行 4 个卡片的网格（和动漫/影视列表同一套列数）；
    /// 右侧“查看更多”常驻可见，点按进全部视频筛选页（带该分区的频道筛选）。
    private func recommendSection(title: String, videos: [Video], channel: Channel?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title)
                    .font(.animerepBody(size: AnimerepTokens.size16, weight: .bold))
                    .foregroundColor(AnimerepTokens.ink)
                Spacer()
                Button {
                    allVideosChannel = channel
                    showAllVideos = true
                } label: {
                    HStack(spacing: 2) {
                        Text("查看更多")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .font(.animerepBody(size: AnimerepTokens.size14, weight: .semibold))
                    .foregroundColor(AnimerepTokens.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
            if videos.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(videos) { video in
                        NavigationLink(value: video) {
                            VideoCard(video: video)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func initialLoad() async {
        if !channels.isEmpty { return }
        if let list = try? await api.channels() {
            channels = list
        }
        if isRecommended {
            await loadRecommended()
        } else {
            await reload()
        }
    }

    private func loadRecommendedIfNeeded() async {
        if recommendedSections.isEmpty {
            await loadRecommended()
        }
    }

    /// 轮播计时重计：旧计时器停掉，重新发一个 30 秒的；切到下一个视频
    /// 后从 0 开始数 30 秒再切。
    private func restartCarouselTimer() {
        carouselTimer.upstream.connect().cancel()
        carouselTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()
    }

    /// 打开 App 换一批轮播视频：只换一次（切页回来不重换，每 5 分钟
    /// 的换批走 batchTimer）。拉到新的一批就从第 1 个开始播，30 秒
    /// 计时重计；拉不到（没网、站方格式变了）就留着内置视频，不报错、不给提示。
    private func refreshCarouselBatchIfNeeded() async {
        guard !carouselBatchLoaded else { return }
        carouselBatchLoaded = true
        await refreshCarouselBatch()
    }

    /// 换一批轮播视频：随机一页哲风壁纸宽屏动态里的 4 条。
    private func refreshCarouselBatch() async {
        do {
            let urls = try await HaoCarouselSource.fetchBatch()
            await MainActor.run {
                carousel.load(urls: urls)
                carouselSelection = 0
                carousel.play(index: 0)
                restartCarouselTimer()
            }
        } catch {
            // 拉不到就留着当前这批（首次是内置视频），不报错、不给提示。
        }
    }

    /// 推荐分区数据：没有专用推荐接口，用真实列表接口按频道拼，
    /// 按观看量（hits）排，不按默认 weight 顺序。
    /// 分区来源是 /app/channel/ 返回的全部顶级频道（实测 8 个：日漫 20、
    /// 国漫 21、剧场 22、美漫 23、特摄 25、少儿 32、动态漫 26、猜你想看 27），
    /// 每个频道取 hits 前 10 条；单个分区拉失败或没数据就跳过，不拖垮整页；
    /// 接口取不到频道时只保留原来写死的 20 日漫 / 21 国漫兜底。
    /// 分区之间也按观看量排：头条观看量最高的分区在最前面。
    private func loadRecommended() async {
        isLoading = true
        let sectionChannels: [Channel] =
            channels.isEmpty
            ? [
                Channel(id: 20, name: "日漫", types: nil, years: nil, areas: nil, oid: nil, pid: nil),
                Channel(id: 21, name: "国漫", types: nil, years: nil, areas: nil, oid: nil, pid: nil),
            ] : channels
        let loaded = await withTaskGroup(of: RecommendedSection?.self) { group in
            for channel in sectionChannels {
                group.addTask {
                    do {
                        let data = try await self.api.videoList(
                            channel: channel.id, sort: "hits", limit: 10, page: 1)
                        return data.items.isEmpty
                            ? nil : RecommendedSection(channel: channel, videos: data.items)
                    } catch {
                        return nil
                    }
                }
            }
            var sections: [RecommendedSection] = []
            for await section in group {
                if let section {
                    sections.append(section)
                    // 哪个分区先回来先显示，不等 8 个全回来拖住整页。
                    let snapshot = sections.sorted {
                        ($0.videos.compactMap(\.hits).max() ?? 0)
                            > ($1.videos.compactMap(\.hits).max() ?? 0)
                    }
                    await MainActor.run { self.recommendedSections = snapshot }
                }
            }
            return sections
        }
        _ = loaded
        if recommendedSections.isEmpty {
        }
        isLoading = false
    }

    private func reload() async {
        if libreTVCategorySelected != nil {
            await loadLibreTV(page: 1)
            return
        }
        if isRecommended {
            await loadRecommended()
            return
        }
        isLoading = true
        page = 1
        do {
            // “动漫”目录：全部动漫的列表，不过滤频道。
            let data = try await api.videoList(channel: nil, limit: pageSize, page: 1)
            videos = data.items
            total = data.total
        } catch {
        }
        isLoading = false
    }

    private func loadMore() async {
        if libreTVCategorySelected != nil {
            await loadLibreTV(page: libreTVPage + 1)
            return
        }
        guard !isRecommended, !isLoading, !isLoadingMore, videos.count < total else { return }
        isLoadingMore = true
        do {
            let next = page + 1
            let data = try await api.videoList(channel: nil, limit: pageSize, page: next)
            page = next
            videos.append(contentsOf: data.items)
            total = data.total
        } catch {
        }
        isLoadingMore = false
    }

    /// 首页电影 / 电视剧列表：默认路走分类接口（按服务端分类字段过滤），
    /// 另一条路走 CMS 分类接口。点按进详情能播，和动漫频道同一套跳转。
    private func loadLibreTV(page: Int) async {
        guard let category = libreTVCategorySelected else { return }
        if page == 1 {
            isLoading = true
            libreTVItems = []
            libreTVPage = 1
            libreTVServerPage = 1
            libreTVHasMore = true
        } else {
            guard libreTVHasMore, !isLoading, !isLoadingMore else { return }
            isLoadingMore = true
        }
        do {
            // 内置魔都后 CMS 路永远有源（没填用内置魔都），不再回落默认路；
            // 旧机存着 "juzi" 的仍走默认路（Juzi 代码保留）。
            let provider = LibreTVProvider(
                rawValue: UserDefaults.standard.string(forKey: "limi.libretv.provider") ?? "cms") ?? .cms
            let list: [LibreTVVideo]
            // 韩剧、综艺只走 CMS 路：默认路（Juzi）分类字段只有电影/电视剧，
            // 没有韩剧/综艺可过滤，硬走会把全部电视剧冒充。
            if provider == .juzi, category != .korean, category != .variety {
                // Netflix 不是分类接口里的分类：按关键词“Netflix”搜，
                // 电影和电视剧都在里面（JuziSource.netflixVideos，
                // 返回（本页条目，有没有下一页）；libreTVServerPage
                // 在这里就是下一页的搜索页码）。
                if category == .netflix {
                    let result = try await JuziSource.netflixVideos(
                        page: page == 1 ? 1 : libreTVServerPage)
                    list = result.items.map { $0.toLibreTVVideo() }
                    libreTVHasMore = result.hasMore
                    if result.hasMore { libreTVServerPage += 1 }
                } else {
                    let (found, next) = try await JuziSource.categoryVideos(
                        for: category, startingAt: page == 1 ? 1 : libreTVServerPage)
                    libreTVServerPage = next
                    list = found.map { $0.toLibreTVVideo() }
                }
            } else {
                list = try await LibreTVSource.categoryVideos(for: category, page: page)
            }
            if page == 1 {
                libreTVItems = list
            } else {
                var seen = Set(libreTVItems.map(\.id))
                libreTVItems.append(contentsOf: list.filter { seen.insert($0.id).inserted })
            }
            if list.isEmpty { libreTVHasMore = false }
            libreTVPage = page
        } catch {
        }
        isLoading = false
        isLoadingMore = false
    }
}

/// 推荐页的一个分区：一个顶级频道 + 它的 hits 前 10 条。
private struct RecommendedSection: Identifiable {
    let channel: Channel
    let videos: [Video]
    var id: Int { channel.id }
}

/// 首页滚动位置探针：内容顶部在 ScrollView 坐标系里的 minY。
private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
