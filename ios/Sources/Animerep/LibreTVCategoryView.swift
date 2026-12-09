import SwiftUI

/// 分类列表页（个人版）：首页目录新增的“电影”/“电视剧”入口，
/// 以及影视搜索页目录点进来都到这里。
///
/// 列表走用户自己填的 CMS 源：先按源的分类树（ac=list）找到该分类的
/// type_id、再用 videolist&t= 拉；源没给分类接口时兜底按 type_name 分。
/// 原有动漫共和国的分类与接口不动。
struct LibreTVCategoryView: View {
    let category: LibreTVCategory

    /// 影视源提供方（与搜索页共用同一选择，存在本机）。
    @AppStorage("limi.libretv.provider") private var providerRaw = "cms"
    private var provider: LibreTVProvider {
        LibreTVProvider(rawValue: providerRaw) ?? .cms
    }

    @State private var items: [LibreTVVideo] = []
    @State private var page = 1
    @State private var hasLoaded = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?

    private var hasSource: Bool {
        provider == .juzi || LibreTVSource.configuredBaseURL != nil
    }

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        VStack(spacing: 0) {
            // 源选择（与搜索页共用）：橘子没有电影 / 电视剧分类树，
            // 选橘子时这里只给说明，入口在影视搜索页。
            Picker("影视源", selection: $providerRaw) {
                Text(LibreTVProvider.cms.displayName).tag("cms")
                Text(LibreTVProvider.juzi.displayName).tag("juzi")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            if provider == .juzi {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("橘子源没有\(category.title)分类")
                        .foregroundColor(.secondary)
                    Text("橘子没有电影 / 电视剧分类树，去影视搜索页选“橘子 4K”按片名搜；默认优先自建4K-3（真 4K，HEVC，VLC 软解）。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !hasSource {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("还没填影视源")
                        .foregroundColor(.secondary)
                    Text("去“我的”页 → 影视源，粘贴自己的源地址，只存本机。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, items.isEmpty {
                VStack(spacing: 12) {
                    ErrorBanner(message: errorMessage)
                    Button("重新加载") {
                        Task { await load(page: 1) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasLoaded, items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("该分类下没有内容")
                        .foregroundColor(.secondary)
                    Text("源可能没有这个分类，换个源再试。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if let errorMessage {
                        // 翻页失败：已加载的列表保留，只在顶部提示，可点重试继续翻页。
                        VStack(spacing: 8) {
                            ErrorBanner(message: errorMessage)
                            Button("重试加载更多") {
                                Task { await loadMore() }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(items) { video in
                            NavigationLink(value: video) {
                                LibreTVVideoCard(video: video)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if video.id == items.last?.id {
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
                    if !items.isEmpty {
                        Text("画质不保证 4K，多数源只有 1080P。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 8)
                    }
                }
            }
        }
        .navigationTitle(category.title)
        .task { await load(page: 1) }
    }

    private func load(page: Int) async {
        // 橘子没有分类树，不走 CMS 的分类接口。
        guard provider == .cms else { return }
        guard hasSource else { return }
        if page == 1 {
            guard !hasLoaded else { return }
            isLoading = true
        } else {
            isLoadingMore = true
        }
        errorMessage = nil
        do {
            let list = try await LibreTVSource.categoryVideos(for: category, page: page)
            if page == 1 {
                items = list
                hasLoaded = true
            } else {
                var seen = Set(items.map(\.id))
                items.append(contentsOf: list.filter { seen.insert($0.id).inserted })
            }
            self.page = page
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
        isLoadingMore = false
    }

    private func loadMore() async {
        guard !isLoading, !isLoadingMore, hasLoaded else { return }
        await load(page: page + 1)
    }
}
