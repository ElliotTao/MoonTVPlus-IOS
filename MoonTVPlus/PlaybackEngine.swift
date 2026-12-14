import KSPlayer
import AVFoundation
import SwiftUI

@MainActor
final class PlaybackEngine: ObservableObject, MediaPlayerDelegate {
    @Published private(set) var surface: UIView?
    @Published private(set) var loading = true
    @Published private(set) var playing = false
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var status = ""
    @Published var failure: String?
    @Published var fill = false { didSet { player?.contentMode = fill ? .scaleAspectFill : .scaleAspectFit } }
    @Published var speed: Float = 1 { didSet { player?.playbackRate = effectiveSpeed } }
    @Published var boosting = false { didSet { player?.playbackRate = effectiveSpeed } }
    var effectiveSpeed: Float { boosting ? 2 : speed }
    @Published var volume: Float = 1 { didSet { player?.playbackVolume = volume } }

    private var player: (any MediaPlayerProtocol)?
    private var plan: PlaybackPlan?
    private var timeout: Task<Void, Never>?
    private var seeking = UUID()
    private var resumeAt = 0.0
    private var ended = false
    private var filtered = false

    func open(_ plan: PlaybackPlan, at start: Double) {
        self.plan = plan
        resumeAt = start
        playing = true
        launch(native: plan.cookie != nil, filtered: plan.filtered != nil)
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
        engine.contentMode = fill ? .scaleAspectFill : .scaleAspectFit
        engine.delegate = self
        status = native ? "系统兼容" : "KSPlayer"
        if filtered { status += " · 已过滤 \(Int(plan.removed.rounded())) 秒" }
        else if plan.filtered != nil { status += " · 原始列表" }
        engine.prepareToPlay()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if !Task.isCancelled, self?.loading == true { self?.recover() }
        }
    }

    private func recover() {
        guard let player, let plan else { return }
        if position > 0 { resumeAt = position }
        if player is KSMEPlayer {
            launch(native: true, filtered: filtered)
        } else if filtered {
            launch(native: plan.cookie != nil, filtered: false)
        } else {
            stop()
            loading = false
            failure = "播放失败，请重试、换源或检查代理 Token。"
        }
    }

    private func releasePlayer() {
        seeking = UUID()
        timeout?.cancel()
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
        status = ""
        loading = true
    }

    func tick() {
        guard let player, player.isReadyToPlay else { return }
        if player.duration.isFinite, player.duration > 0 { duration = player.duration }
        if player.playbackState != .seeking, player.currentPlaybackTime.isFinite {
            position = max(0, player.currentPlaybackTime)
        }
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
        if resumeAt > 0, duration > resumeAt {
            seek(resumeAt)
        } else if playing { player.play() }
        resumeAt = 0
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
