import KSPlayer
import AVFoundation
import AVKit
import SwiftUI

@MainActor
final class PlaybackEngine: NSObject, ObservableObject, MediaPlayerDelegate, AVPictureInPictureControllerDelegate {
    @Published private(set) var surface: UIView?
    @Published private(set) var loading = true
    @Published private(set) var playing = false
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var buffered = 0.0
    @Published private(set) var audioNames = [String]()
    @Published private(set) var subtitleNames = [String]()
    @Published private(set) var subtitleText = ""
    @Published private(set) var subtitleImage: UIImage?
    @Published private(set) var canPicture = false
    @Published var failure: String?
    @Published var aspect = "原始比例" { didSet { player?.contentMode = contentMode } }
    private var contentMode: UIView.ContentMode {
        switch aspect {
        case "原始比例": return .scaleAspectFit
        case "铺满屏幕": return .scaleAspectFill
        default: return .scaleToFill
        }
    }
    var autoPicture = true
    var compatible = false
    var pipActive: Bool { player?.pipController?.isPictureInPictureActive == true }
    private var avItem: AVPlayerItem? { (surface as? KSAVPlayerView)?.player.currentItem }
    private var subtitle: (any SubtitleInfo)?
    var webPosition: Double { filtered ? plan?.serverTime(position) ?? position : position }
    var webDuration: Double { filtered ? duration + (plan?.removed ?? 0) : duration }
    @Published var speed: Float = 1 { didSet { player?.playbackRate = effectiveSpeed } }
    @Published var boosting = false { didSet { player?.playbackRate = effectiveSpeed } }
    var effectiveSpeed: Float { boosting ? 2 : speed }
    @Published var volume: Float = 1 { didSet { player?.playbackVolume = volume } }

    private var player: (any MediaPlayerProtocol)?
    private var plan: PlaybackPlan?
    private var timeout: Task<Void, Never>?
    private var seeking = UUID()
    private var resumeAt = 0.0
    private(set) var ended = false
    private var filtered = false

    func open(_ plan: PlaybackPlan, at start: Double) {
        self.plan = plan
        resumeAt = start
        playing = true
        launch(native: compatible || plan.cookie != nil, filtered: plan.filtered != nil)
    }

    private func launch(native: Bool, filtered: Bool) {
        guard let plan else { return }
        releasePlayer()
        self.filtered = filtered
        loading = true
        ended = false
        let options = KSOptions()
        KSOptions.logLevel = .panic
        // KSPlayer's userAgent applies only to FFmpeg. AVFoundation reads avOptions.
        options.userAgent = PlaybackURL.userAgent
        options.avOptions[AVURLAssetHTTPUserAgentKey] = PlaybackURL.userAgent
        options.isAccurateSeek = true
        options.formatContextOptions["rw_timeout"] = 12_000_000
        options.formatContextOptions["protocol_whitelist"] = "http,https,tcp,tls,crypto,data,httpproxy"
        if let cookie = plan.cookie {
            options.avOptions[AVURLAssetHTTPCookiesKey] = [cookie]
        }
        let url = filtered ? plan.filtered ?? plan.original : plan.original
        let engine: any MediaPlayerProtocol
        if native { engine = KSAVPlayer(url: url, options: options) }
        else { engine = KSMEPlayer(url: url, options: options) }
        player = engine
        surface = engine.view
        engine.contentMode = contentMode
        engine.delegate = self
        (surface as? KSAVPlayerView)?.player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
        engine.prepareToPlay()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if !Task.isCancelled, self?.loading == true { self?.recover() }
        }
    }

    private func recover() {
        guard let player, let plan else { return }
        if position > 0 { resumeAt = webPosition }
        if player is KSMEPlayer {
            launch(native: true, filtered: filtered)
        } else if filtered {
            launch(native: compatible || plan.cookie != nil, filtered: false)
        } else {
            stop()
            loading = false
            failure = "播放失败，请重试、换源或检查代理 Token。"
        }
    }

    private func releasePlayer() {
        seeking = UUID()
        timeout?.cancel()
        if pipActive { player?.pipController?.stopPictureInPicture() }
        canPicture = false
        subtitle = nil
        audioNames = []
        subtitleNames = []
        subtitleText = ""
        subtitleImage = nil
        buffered = 0
        player?.delegate = nil
        player?.shutdown()
        player = nil
        surface = nil
    }

    func stop() {
        releasePlayer()
        boosting = false
        plan = nil
        playing = false
        position = 0
        duration = 0
        failure = nil
        ended = false
        loading = true
    }

    func tick() {
        guard let player, player.isReadyToPlay else { return }
        if player.duration.isFinite, player.duration > 0 { duration = player.duration }
        if player.playbackState != .seeking, player.currentPlaybackTime.isFinite {
            position = max(0, player.currentPlaybackTime)
        }
        if player.playableTime.isFinite { buffered = max(0, player.playableTime) }
        if let subtitle {
            let parts = subtitle.search(for: position)
            subtitleText = parts.compactMap { $0.text?.string }.joined(separator: "\n")
            subtitleImage = parts.compactMap { $0.image }.first
        }
        if pipActive && player.playbackState != .seeking { playing = player.isPlaying }
        loading = playing && player.loadState != .playable
        if !loading { timeout?.cancel() }
    }

    func toggle() {
        guard let player, player.isReadyToPlay else { return }
        if ended {
            playing = true
            seek(0)
        } else if playing {
            pause()
        } else {
            playing = true
            player.play()
        }
    }

    func pause() {
        boosting = false
        playing = false
        player?.pause()
    }

    func seek(_ seconds: Double) {
        guard let player, player.isReadyToPlay, duration > 0, seconds.isFinite else { return }
        let target = max(0, min(seconds, duration - 0.1))
        ended = false
        position = target
        let id = UUID()
        seeking = id
        player.seek(time: target) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.seeking == id else { return }
                if self.playing { self.player?.play() } else { self.player?.pause() }
            }
        }
    }

    func readyToPlay(player: some MediaPlayerProtocol) {
        guard player === self.player else { return }
        player.playbackRate = effectiveSpeed
        player.playbackVolume = volume
        tick()
        configurePicture()
        loadTracks()
        let start = filtered ? plan?.localTime(resumeAt) ?? resumeAt : resumeAt
        if start > 0, duration > start {
            seek(start)
        } else if playing { player.play() }
        resumeAt = 0
    }

    func togglePicture() {
        guard let pip = player?.pipController else { return }
        if pip.isPictureInPictureActive { pip.stopPictureInPicture() }
        else if pip.isPictureInPicturePossible { pip.startPictureInPicture() }
    }

    func configurePicture() {
        if AVPictureInPictureController.isPictureInPictureSupported(), let pip = player?.pipController {
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = autoPicture
            canPicture = true
        }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    private func group(_ type: AVMediaType) -> AVMediaSelectionGroup? {
        avItem?.asset.mediaSelectionGroup(forMediaCharacteristic: type == .audio ? .audible : .legible)
    }

    private func loadTracks() {
        func names(_ type: AVMediaType) -> [String] {
            if let options = group(type)?.options, !options.isEmpty { return options.map(\.displayName) }
            return player?.tracks(mediaType: type).enumerated().map { index, track in
                track.name.isEmpty ? (track.languageCode ?? "轨道 \(index + 1)") : track.name
            } ?? []
        }
        audioNames = names(.audio)
        subtitleNames = names(.subtitle)
        subtitle = player?.subtitleDataSouce?.infos.first { $0.isEnabled }
    }

    func select(_ type: AVMediaType, index: Int) {
        if let group = group(type), !group.options.isEmpty {
            avItem?.select(group.options.indices.contains(index) ? group.options[index] : nil, in: group)
            return
        }
        guard let player else { return }
        let tracks = player.tracks(mediaType: type)
        if type == .subtitle {
            subtitle = nil
            subtitleImage = nil
            subtitleText = ""
            for track in tracks { track.isEnabled = false }
        }
        guard tracks.indices.contains(index) else { return }
        let track = tracks[index]
        player.select(track: track)
        if type == .subtitle { subtitle = track as? any SubtitleInfo; track.isEnabled = true }
    }

    func changeLoadState(player: some MediaPlayerProtocol) {
        if player === self.player { tick() }
    }
    func changeBuffering(player: some MediaPlayerProtocol, progress: Int) {}
    func playBack(player: some MediaPlayerProtocol, loopCount: Int) {}

    func finish(player: some MediaPlayerProtocol, error: Error?) {
        guard player === self.player else { return }
        if error != nil || !player.isReadyToPlay { recover(); return }
        ended = true
        boosting = false
        playing = false
        loading = false
    }
}

struct VideoSurface: UIViewRepresentable {
    let surface: UIView?
    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.clipsToBounds = true
        container.isUserInteractionEnabled = false
        return container
    }
    func updateUIView(_ container: UIView, context: Context) {
        guard container.subviews.first !== surface else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        if let surface {
            surface.frame = container.bounds
            surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(surface)
        }
    }
}
