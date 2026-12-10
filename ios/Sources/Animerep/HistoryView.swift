import SwiftUI

/// 历史行点按进详情页的导航目标：带上历史记的那一集（part / play 源）
/// 与看到的时间点，进详情页后默认选中那一集并从该时间点续播。
struct HistoryPlayTarget: Identifiable, Hashable {
    let id = UUID()
    let video: Video
    let part: String?
    let play: String?
    let resumeTime: Int
}

/// 本机影视历史行的导航目标：进影视详情页（LibreTVDetailView），
/// 不是动漫共和国详情页；默认选中历史记的那一集并从该时间点续播。
/// 之前本地历史不管动漫还是影视都走 HistoryPlayTarget 进动漫详情，
/// 影视的 id 在动漫体系里根本不存在，点按看到的就是动漫共和国的数据、
/// 播不了——这就是错路由，修掉。
struct HistoryLibreTVTarget: Identifiable, Hashable {
    let id = UUID()
    let video: LibreTVVideo
    let part: String?
    let resumeTime: Int
}

struct HistoryView: View {
    @StateObject private var api = APIClient.shared
    @State private var serverItems: [HistoryItem] = []
    @State private var localItems: [LocalHistoryItem] = []
    @State private var page = 1
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showLogin = false
    // v1.0.4：行点按进详情页用 NavigationPath 编程式导航——
    // navigationDestination(item:) 要 iOS 17+，本 App 最低 16.2，
    // 用 path.append + navigationDestination(for:)（iOS 16 可用），
    // 行样式也不变（不用 NavigationLink，不会多出 chevron）。
    @State private var navPath = NavigationPath()

    private let pageSize = 20

    var body: some View {
        NavigationStack(path: $navPath) {
            Group {
                if api.isLoggedIn {
                    serverList
                } else {
                    localList
                }
            }
            .navigationTitle("观看历史")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    // 点“清空”就是清空，不弹确认框。
                    if api.isLoggedIn, !serverItems.isEmpty {
                        Button("清空") { Task { await clearAll() } }
                    } else if !api.isLoggedIn, !localItems.isEmpty {
                        Button("清空") { Task { await clearAll() } }
                    }
                }
            }
            .sheet(isPresented: $showLogin) {
                LoginView()
            }
            .task { await load() }
            .onChange(of: api.isLoggedIn) { _ in
                Task { await load() }
            }
            .refreshable { await load() }
            .navigationDestination(for: HistoryPlayTarget.self) { target in
                DetailView(
                    video: target.video,
                    initialPart: target.part,
                    initialPlay: target.play,
                    resumeTime: Double(target.resumeTime),
                    autoPlay: true
                )
            }
            .navigationDestination(for: HistoryLibreTVTarget.self) { target in
                LibreTVDetailView(
                    video: target.video,
                    initialPart: target.part,
                    resumeTime: Double(target.resumeTime),
                    autoPlay: true
                )
            }
        }
    }

    /// 本机影视历史（直连播过的电影/电视剧）：登录时也显示在服务端
    /// 历史上面，点按回影视详情续播；只写本机，不动服务端历史。
    private var directLocalItems: [LocalHistoryItem] {
        localItems.filter(\.isLibreTV)
    }

    private var serverList: some View {
        Group {
            if isLoading, serverItems.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Text(errorMessage)
                        .foregroundColor(.secondary)
                    Button("重试") { Task { await load() } }
                        .fontWeight(.semibold)
                        .foregroundColor(AnimerepTokens.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassPill()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if serverItems.isEmpty, directLocalItems.isEmpty {
                emptyView(text: "暂无观看历史")
            } else {
                List {
                    if !directLocalItems.isEmpty {
                        Section("本机影视") {
                            ForEach(directLocalItems) { item in
                                historyRow(
                                    name: item.name,
                                    pic: item.pic,
                                    part: item.part,
                                    timePoint: item.timePoint
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if let target = libreTVTarget(for: item) {
                                        navPath.append(target)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        LocalHistoryStore.delete(item)
                                        localItems = LocalHistoryStore.load()
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                    ForEach(serverItems, id: \.itemId) { item in
                        historyRow(
                            name: item.videoName.isEmpty ? "未知视频" : item.videoName,
                            pic: item.videoPic,
                            part: item.part,
                            timePoint: item.time_point
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            // 服务端历史：有嵌套 video 直接用；没有就按 vid 构造
                            // 最小 Video 进详情页（详情页自己按 id 拉详情）。
                            // vid 也没有的行点按无反应（拉不到详情，不编假数据）。
                            if let target = serverTarget(for: item) {
                                navPath.append(target)
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task { await deleteItem(item) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var localList: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "info.circle")
                    .foregroundColor(.secondary)
                Text("未登录，仅显示本机历史；登录后同步服务端历史。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("登录") { showLogin = true }
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(AnimerepTokens.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .glassPill()
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            if localItems.isEmpty {
                emptyView(text: "暂无观看历史")
            } else {
                List {
                    ForEach(localItems) { item in
                        historyRow(
                            name: item.name,
                            pic: item.pic,
                            part: item.part,
                            timePoint: item.timePoint,
                            sourceName: item.sourceName
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            // 影视历史回影视详情续播，动漫历史回动漫详情。
                            if let target = libreTVTarget(for: item) {
                                navPath.append(target)
                            } else {
                                navPath.append(localTarget(for: item))
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                LocalHistoryStore.delete(item)
                                localItems = LocalHistoryStore.load()
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func historyRow(name: String, pic: String?, part: String?, timePoint: Int?, sourceName: String? = nil) -> some View {
        HStack(spacing: 12) {
            CoverImage(urlString: pic, aspect: 3.0 / 4.0)
                .frame(width: 54)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(name)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let part, !part.isEmpty {
                        Text(part)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    if let timePoint, timePoint > 0 {
                        Text("看到 \(formatTime(timePoint))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    // 本机影视历史：记的是哪个源播的，行里直接显示，
                    // 不用进播放页也能确认来源。
                    if let sourceName, !sourceName.isEmpty {
                        Text(sourceName)
                            .font(.caption)
                            .foregroundColor(AnimerepTokens.accent)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    /// 服务端历史行 → 导航目标：嵌套 video 有就直接用；没有但 vid 有值时
    /// 构造最小 Video（id / name / pic），详情页按 id 拉详情。vid 也没有
    /// 的行回 nil，点按无反应（不编假数据）。
    private func serverTarget(for item: HistoryItem) -> HistoryPlayTarget? {
        guard item.videoId > 0 else { return nil }
        let video = item.video ?? Video(
            id: item.videoId,
            cid: nil,
            name: item.videoName.isEmpty ? "未知视频" : item.videoName,
            ename: nil,
            area: nil,
            year: nil,
            continu: nil,
            total: nil,
            isend: nil,
            pic: item.videoPic,
            type: nil,
            content: nil,
            actor: nil,
            director: nil,
            hits: nil,
            updated_at: nil,
            ischarge: nil,
            gold: nil
        )
        return HistoryPlayTarget(
            video: video, part: item.part, play: item.play,
            resumeTime: item.time_point ?? 0)
    }

    /// 本机影视历史行 → 导航目标：按存的 provider/vodId 拼回
    /// LibreTVVideo，进影视详情页续播。不是影视（旧动漫数据）回 nil，
    /// 调用方走原来的 HistoryPlayTarget 进动漫详情。
    /// 存了源地址时把源也带上：详情必须走同一源拿（不同源的 vod_id
    /// 可能撞号），续播才不会串到别的源去。
    private func libreTVTarget(for item: LocalHistoryItem) -> HistoryLibreTVTarget? {
        guard item.isLibreTV, let vodId = item.vodId else { return nil }
        let provider = LibreTVProvider(rawValue: item.providerRaw ?? "") ?? .juzi
        let source: LibreTVSourceInfo?
        if let baseURL = item.sourceBaseURL, !baseURL.isEmpty {
            source = LibreTVSourceInfo(
                id: item.sourceName ?? "custom",
                name: item.sourceName ?? "自定义源",
                baseURL: baseURL)
        } else {
            source = nil
        }
        return HistoryLibreTVTarget(
            video: LibreTVVideo(
                vodId: vodId, name: item.name, pic: item.pic,
                typeName: item.typeName, provider: provider, cateType: item.cateType,
                source: source),
            part: item.part.isEmpty ? nil : item.part,
            resumeTime: item.timePoint)
    }

    /// 本机历史行 → 导航目标：用 vid / name / pic 构造最小 Video 进详情页。
    private func localTarget(for item: LocalHistoryItem) -> HistoryPlayTarget {
        HistoryPlayTarget(
            video: Video(
                id: item.vid,
                cid: nil,
                name: item.name,
                ename: nil,
                area: nil,
                year: nil,
                continu: nil,
                total: nil,
                isend: nil,
                pic: item.pic,
                type: nil,
                content: nil,
                actor: nil,
                director: nil,
                hits: nil,
                updated_at: nil,
                ischarge: nil,
                gold: nil
            ),
            part: item.part, play: item.play, resumeTime: item.timePoint)
    }

    private func emptyView(text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "clock")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text(text)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formatTime(_ seconds: Int) -> String {
        let h = seconds / 3600
        let m = (seconds % 3600) / 60
        let s = seconds % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func load() async {
        // 本机历史不管登不登录都加载：登录时本机影视那一段也要显示在
        // 服务端历史上面；未登录时整页就是本机历史。
        localItems = LocalHistoryStore.load()
        guard api.isLoggedIn else { return }
        isLoading = true
        errorMessage = nil
        do {
            serverItems = try await api.historyList(limit: pageSize, page: 1)
            page = 1
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func deleteItem(_ item: HistoryItem) async {
        guard let id = item.id else { return }
        do {
            try await api.deleteHistory(ids: [id])
            serverItems.removeAll { $0.id == id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clearAll() async {
        if api.isLoggedIn {
            do {
                try await api.clearHistory()
                serverItems = []
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            LocalHistoryStore.clear()
            localItems = []
        }
    }
}
