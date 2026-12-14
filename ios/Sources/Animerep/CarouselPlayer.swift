import AVFoundation
import AVKit
import CoreMedia
import SwiftUI

/// 首页视频轮播：默认是哲风壁纸的宽屏动态壁纸（HaoCarouselSource 拉的
/// 一批 4 个预览视频，960x540 16:9，拉流播）；拉不到时用内置的 4 个
/// HEVC 视频（carousel1–4.mp4，720p 16:9，共约 24MB，打进 App bundle）兜底。
/// 每个视频静音自动播放、循环；切页时只播当前页（上一页暂停，省电省流量）。
/// 轮播卡片上不加任何标题/副标题——视频本身没有标题，不编假数据；
/// 点按视频全屏带声音播放。
final class CarouselPlayerManager: ObservableObject {
    static let videoNames = ["carousel1", "carousel2", "carousel3", "carousel4"]

    @Published private(set) var players: [AVQueuePlayer] = []
    /// 当前这批视频的地址（和 players 一一对应；点按全屏播的就是它）。
    private(set) var currentURLs: [URL] = []
    private var loopers: [AVPlayerLooper] = []

    init() {
        loadBundled()
    }

    /// 换一批远程视频（哲风壁纸）：旧播放器全停掉，重建 4 个静音循环播放器。
    func load(urls: [URL]) {
        pauseAll()
        var created: [AVQueuePlayer] = []
        var newLoopers: [AVPlayerLooper] = []
        for url in urls {
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 2
            item.preferredPeakBitRate = 2_500_000
            let player = AVQueuePlayer(playerItem: item)
            player.isMuted = true
            player.actionAtItemEnd = .none
            let looper = AVPlayerLooper(player: player, templateItem: item)
            newLoopers.append(looper)
            created.append(player)
        }
        loopers = newLoopers
        players = created
        currentURLs = urls
    }

    /// 内置视频兜底：bundle 里的 carousel1–4.mp4。
    func loadBundled() {
        let urls = Self.videoNames.compactMap {
            Bundle.main.url(forResource: $0, withExtension: "mp4")
        }
        load(urls: urls)
    }

    func play(index: Int) {
        for (i, player) in players.enumerated() {
            if i == index { player.play() } else { player.pause() }
        }
    }

    func pauseAll() {
        players.forEach { $0.pause() }
    }
    /// 离开首页释放解码器与缓冲，回首页由 play 重建当前项。
    func releaseAll() {
        players.forEach { $0.pause(); $0.replaceCurrentItem(with: nil) }
        loopers = []
    }

    func currentTime(index: Int) -> Double {
        guard players.indices.contains(index) else { return 0 }
        return players[index].currentTime().seconds
    }

    func url(index: Int) -> URL? {
        guard currentURLs.indices.contains(index) else { return nil }
        return currentURLs[index]
    }
}

/// 无控制条的视频层：AVPlayerLayer 铺满，用于轮播卡片。
struct CarouselVideoLayer: UIViewRepresentable {
    let player: AVQueuePlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        PlayerLayerView(player: player)
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) { uiView.bind(player) }
}

final class PlayerLayerView: UIView {
    private let playerLayer: AVPlayerLayer

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        playerLayer.videoGravity = .resizeAspectFill
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func bind(_ player: AVPlayer) {
        if playerLayer.player !== player { playerLayer.player = player }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }
}
