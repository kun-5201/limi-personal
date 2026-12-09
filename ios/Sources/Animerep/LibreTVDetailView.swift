import SwiftUI

/// 影视源详情页（个人版）：只展示 CMS 源给的信息 + 选集 + 现有 VLC 播放。
///
/// 不走动漫共和国的详情/收藏/下载/弹幕/历史接口：播放用 PlayerSession 的
/// 直连模式（playDirect），分集地址就是详情里解析出的 m3u8 直链；
/// 电影只有一集也能播（“播放”按钮 + 一格选集）。
/// 播放器形态与 DetailView 同一套（内嵌 PlayerView + 真转方向全屏）。
struct LibreTVDetailView: View {
    let video: LibreTVVideo

    @StateObject private var playerSession: PlayerSession
    @State private var isPlayerFullscreen = false

    @State private var detail: LibreTVDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var selectedPart: String?

    private let bg = AnimerepTokens.darkBackground
    private let card = AnimerepTokens.darkCard
    private let text = AnimerepTokens.darkText
    private let text2 = AnimerepTokens.darkText2
    private let accent = AnimerepTokens.accent

    private var episodes: [LibreTVEpisode] { detail?.episodes ?? [] }

    private var currentPart: String? {
        selectedPart ?? episodes.first?.name
    }

    init(video: LibreTVVideo) {
        self.video = video
        self._playerSession = StateObject(wrappedValue: PlayerSession(video: video.toVideo()))
    }

    var body: some View {
        GeometryReader { screen in
            let size = screen.size
            let globalOrigin = screen.frame(in: .global).origin
            ZStack(alignment: .bottom) {
                bg.ignoresSafeArea()
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            // 内嵌播放器固定在页面顶部（与 DetailView 同一做法：
                            // 全屏是同一播放器的状态切换，画面不换容器）。
                            Color.clear.frame(height: size.width * 9 / 16)
                            if isLoading {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                                    .padding()
                            } else if let errorMessage {
                                ErrorBanner(message: errorMessage)
                            } else {
                                titleSection
                                episodeSection
                                if let content = detail?.content, !content.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("简介")
                                            .font(.animerepDisplay(size: AnimerepTokens.size20, weight: .semibold))
                                            .foregroundColor(text)
                                        Text(content)
                                            .font(.animerepBody(size: AnimerepTokens.size14))
                                            .foregroundColor(text2)
                                    }
                                    .padding(.horizontal)
                                }
                            }
                        }
                        .padding(.bottom, 16)
                    }
                }
                // 唯一的播放器：一直挂在这里；全屏只是状态 + 真转方向，
                // 不建新页面、不重新接 drawable、不重建播放器。
                PlayerView(
                    session: playerSession,
                    isFullscreen: isPlayerFullscreen,
                    screenSize: size,
                    hostGlobalOrigin: globalOrigin,
                    safeAreaInsets: screen.safeAreaInsets,
                    onPlayTapped: { playSelected() },
                    onRequestFullscreen: { enterFullscreen() },
                    onClose: { exitFullscreen() }
                )
                .ignoresSafeArea()
                .zIndex(isPlayerFullscreen ? 100 : 0)
            }
        }
        .preferredColorScheme(.dark)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(bg, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar(isPlayerFullscreen ? .hidden : .visible, for: .navigationBar)
        .toolbar(isPlayerFullscreen ? .hidden : .visible, for: .tabBar)
        .statusBar(hidden: isPlayerFullscreen)
        .task { await loadDetail() }
        .onDisappear {
            if isPlayerFullscreen {
                OrientationLock.shared.exitFullscreen()
            }
            playerSession.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if isPlayerFullscreen {
                OrientationLock.shared.followPhysicalOrientation()
            }
        }
        .onChange(of: playerSession.currentPart) { part in
            if !part.isEmpty {
                selectedPart = part
            }
        }
    }

    private var titleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(video.name)
                .font(.animerepDisplay(size: AnimerepTokens.size25, weight: .bold))
                .foregroundColor(text)
                .lineLimit(2)
            let meta = [video.year, video.area, video.typeName].compactMap { $0 }.filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(meta.joined(separator: " / "))
                    .font(.animerepBody(size: AnimerepTokens.size14))
                    .foregroundColor(text2)
            }
            if let remarks = video.remarks, !remarks.isEmpty {
                Text(remarks)
                    .font(.animerepBody(size: AnimerepTokens.size14))
                    .foregroundColor(text2)
            }
            Text("影视源 · 画质不保证 4K，多数源只有 1080P。")
                .font(.animerepBody(size: AnimerepTokens.size13))
                .foregroundColor(text2)
        }
        .padding(.horizontal)
    }

    private var episodeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("选集")
                    .font(.animerepDisplay(size: AnimerepTokens.size20, weight: .semibold))
                    .foregroundColor(text)
                Spacer()
                Text("\(episodes.count) 集")
                    .font(.animerepBody(size: AnimerepTokens.size13))
                    .foregroundColor(text2)
            }
            .padding(.horizontal)
            if !episodes.isEmpty {
                // 一集的电影也有这个大按钮，点按直接播，不用再找选集格。
                Button {
                    playSelected()
                } label: {
                    HStack {
                        Image(systemName: "play.fill")
                        Text(currentPart == nil ? "播放" : "播放 \(currentPart!)")
                    }
                    .font(.animerepBody(size: AnimerepTokens.size16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(accent, in: RoundedRectangle(cornerRadius: AnimerepTokens.radius14))
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5),
                    spacing: 8
                ) {
                    ForEach(episodes, id: \.name) { episode in
                        let selected = selectedPart == episode.name
                            || (selectedPart == nil && episode.name == episodes.first?.name)
                        Button {
                            selectedPart = episode.name
                            playSelected()
                        } label: {
                            Text(episode.name)
                                .font(.animerepBody(size: AnimerepTokens.size14, weight: .semibold))
                                .foregroundColor(selected ? accent : text)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(card, in: RoundedRectangle(cornerRadius: AnimerepTokens.radius10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: AnimerepTokens.radius10)
                                        .stroke(selected ? accent : Color.clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func enterFullscreen() {
        OrientationLock.shared.enterFullscreen()
        withAnimation(.easeInOut(duration: 0.3)) {
            isPlayerFullscreen = true
        }
    }

    private func exitFullscreen() {
        OrientationLock.shared.exitFullscreen()
        withAnimation(.easeInOut(duration: 0.3)) {
            isPlayerFullscreen = false
        }
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            detail = try await LibreTVSource.detail(vodId: video.vodId)
            selectedPart = detail?.episodes.first?.name
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    /// 点播：在内嵌播放器里播，停留在详情页，不跳页。
    private func playSelected() {
        guard let detail, let part = currentPart else { return }
        selectedPart = part
        Task { await playerSession.playDirect(episodes: detail.episodes, part: part) }
    }
}
