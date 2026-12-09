import SwiftUI

/// 影视搜索页（个人版）：搜用户自己填的 CMS 源或橘子 4K（橘汁 TV 私有接口），不碰动漫共和国接口。
///
/// 入口在搜索页分段“影视”里。CMS 源未填时只给提示，不请求；
/// 橘子不用填地址。目录（电影 / 电视剧）与搜索结果都走同一套源，
/// 点结果进 LibreTVDetailView 选集、用现有 VLC 播 m3u8。
struct LibreTVSearchView: View {
    /// 影视源提供方（本机存着，搜索页与分类页共用同一选择）：
    /// CMS 源（用户自己填的地址）或橘子 4K（橘汁 TV 私有接口）。
    @AppStorage("limi.libretv.provider") private var providerRaw = "cms"
    private var provider: LibreTVProvider {
        LibreTVProvider(rawValue: providerRaw) ?? .cms
    }

    @State private var keyword = ""
    @State private var results: [LibreTVVideo] = []
    @State private var hasSearched = false
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var searchPage = 1
    @State private var hasMoreResults = true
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
            // 源选择：CMS 源是用户自己填的地址；橘子 4K 是橘汁 TV 私有接口，
            // 不用填地址，默认优先自建4K-3（真 4K，HEVC，VLC 软解）。
            Picker("影视源", selection: $providerRaw) {
                Text(LibreTVProvider.cms.displayName).tag("cms")
                Text(LibreTVProvider.juzi.displayName).tag("juzi")
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .onChange(of: providerRaw) { _ in
                results = []
                hasSearched = false
                errorMessage = nil
            }
            // 搜索框：与动漫搜索同一套样式（深灰圆角长条 + 放大镜 + 红色搜索字）。
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(Color.white.opacity(0.7))
                    TextField("搜索电影、电视剧", text: $keyword)
                        .foregroundColor(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await search() } }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                            results = []
                            hasSearched = false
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

            if !hasSource {
                noSourceHint
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ErrorBanner(message: errorMessage)
            } else if hasSearched, results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("没有找到相关内容")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !hasSearched {
                // 未搜状态：CMS 源显示目录（电影 / 电视剧）；橘子没有
                // 电影/电视剧分类树，直接搜片名。
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if provider == .juzi {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("橘子源没有电影 / 电视剧分类，直接搜片名。")
                                    .font(.animerepBody(size: AnimerepTokens.size14))
                                    .foregroundColor(AnimerepTokens.ink)
                                Text("默认优先自建4K-3（真 4K，HEVC，VLC 软解），播不了自动换 NN蓝光。")
                                    .font(.animerepBody(size: AnimerepTokens.size13))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal)
                        } else {
                            directorySection
                        }
                        Text(
                            provider == .juzi
                                ? "自建4K-3 是真 4K（HEVC，VLC 软解）；其他线路多为 1080P。"
                                : "画质不保证 4K，多数源只有 1080P。"
                        )
                        .font(.animerepBody(size: AnimerepTokens.size13))
                        .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 8)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(results) { video in
                            NavigationLink(value: video) {
                                LibreTVVideoCard(video: video)
                            }
                            .buttonStyle(.plain)
                            .onAppear {
                                if video.id == results.last?.id {
                                    Task { await loadMore() }
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    if isLoadingMore {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    /// 没填源的提示：只提示去“我的”页填，不请求、不给示例地址。
    private var noSourceHint: some View {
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
    }

    /// 目录：电影 / 电视剧两个新增入口。
    /// 原有动漫分类（日漫、国漫等）全在首页，不动；这里只加这两个。
    private var directorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("目录")
                .font(.animerepBody(size: AnimerepTokens.size16, weight: .bold))
                .foregroundColor(AnimerepTokens.ink)
            ForEach(LibreTVCategory.allCases) { category in
                NavigationLink(value: category) {
                    HStack {
                        Text(category.title)
                            .font(.animerepBody(size: AnimerepTokens.size16, weight: .medium))
                            .foregroundColor(AnimerepTokens.ink)
                        Spacer()
                        Text("影视源")
                            .font(.animerepBody(size: AnimerepTokens.size13))
                            .foregroundColor(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(Color.black.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal)
    }

    private func search() async {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        guard hasSource else {
            errorMessage = LibreTVError.noSourceConfigured.localizedDescription
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let list: [LibreTVVideo]
            if provider == .juzi {
                let (_, items) = try await JuziSource.search(keyword: key, page: 1)
                list = items.map { $0.toLibreTVVideo() }
            } else {
                list = try await LibreTVSource.search(keyword: key, page: 1)
            }
            results = list
            searchPage = 1
            // CMS 接口不回总数：某页回空即视为到底。
            hasMoreResults = !list.isEmpty
            hasSearched = true
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard hasSearched, hasMoreResults, !isLoading, !isLoadingMore else { return }
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, hasSource else { return }
        isLoadingMore = true
        do {
            let list: [LibreTVVideo]
            if provider == .juzi {
                let (_, items) = try await JuziSource.search(keyword: key, page: searchPage + 1)
                list = items.map { $0.toLibreTVVideo() }
            } else {
                list = try await LibreTVSource.search(keyword: key, page: searchPage + 1)
            }
            if list.isEmpty {
                hasMoreResults = false
            } else {
                var seen = Set(results.map(\.id))
                results.append(contentsOf: list.filter { seen.insert($0.id).inserted })
                searchPage += 1
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingMore = false
    }
}

/// 影视源结果卡：封面先占位后渲染（与 VideoCard 同规则：文字先显示），
/// 下面是片名 + 类型/年份/备注。
struct LibreTVVideoCard: View {
    let video: LibreTVVideo

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverImage(urlString: video.pic, aspect: 3.0 / 4.0)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(alignment: .bottomLeading) {
                    if let remarks = video.remarks, !remarks.isEmpty {
                        Text(remarks)
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundColor(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .glassPill()
                            .padding(6)
                    }
                }
            Text(video.name)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(1)
            let meta = [video.typeName, video.year].compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(meta.joined(separator: " / "))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .clipped()
    }
}
