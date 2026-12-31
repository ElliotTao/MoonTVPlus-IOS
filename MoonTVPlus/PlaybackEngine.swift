import KSPlayer
import AVFoundation
import AVKit
import SwiftUI

// Only the speed control and the transient hint need to observe a hold.
@MainActor
final class PlaybackRate: ObservableObject {
    @Published private(set) var selected: Float = 1
    @Published private(set) var boosting = false
    var effective: Float { boosting ? 2 : selected }
    private let apply: (Float) -> Void

    init(apply: @escaping (Float) -> Void) {
        self.apply = apply
    }

    func select(_ speed: Float) {
        guard selected != speed else { return }
        if !boosting { apply(speed) }
        selected = speed
    }

    func hold(_ down: Bool) {
        guard boosting != down else { return }
        // Set the rate before publishing the hint and accessibility updates.
        if selected != 2 { apply(down ? 2 : selected) }
        boosting = down
    }
}

final class PlaybackOptions: KSOptions {
    // The current frame will be rendered. Skip its successor only if it is already
    // more than half a frame late, using the same tolerance as KSPlayer's clock.
    static func shouldSkipNextFrame(diff: TimeInterval, fps: Double, frameCount: Int) -> Bool {
        frameCount > 1 && fps > 0 && diff * fps < -1.5
    }

    override func videoClockSync(main: KSClock, nextVideoTime: TimeInterval, fps: Double,
                                 frameCount: Int) -> (Double, ClockProcessType) {
        let (diff, action) = super.videoClockSync(main: main, nextVideoTime: nextVideoTime,
                                                 fps: fps, frameCount: frameCount)
        // At 2× a 60 fps source needs two frames per display tick. KSPlayer normally
        // skips at most every other tick, so the picture can keep falling behind audio.
        if case .next = action, Self.shouldSkipNextFrame(diff: diff, fps: fps, frameCount: frameCount) {
            return (diff, .dropNextFrame)
        }
        return (diff, action)
    }
}

enum VideoAspect: String, CaseIterable {
    case original = "原始比例", fill = "铺满屏幕", wide = "16:9", classic = "4:3"

    var next: Self {
        switch self {
        case .original: return .fill
        case .fill: return .wide
        case .wide: return .classic
        case .classic: return .original
        }
    }

    var ratio: CGFloat? {
        switch self {
        case .wide: return 16.0 / 9
        case .classic: return 4.0 / 3
        default: return nil
        }
    }
}

@MainActor
final class PlaybackEngine: NSObject, ObservableObject, MediaPlayerDelegate, AVPictureInPictureControllerDelegate {
    @Published private(set) var surface: UIView?
    @Published private(set) var loading = true
    @Published private(set) var playing = false
    private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    private(set) var buffered = 0.0
    private(set) var audioIndex = -1
    private(set) var subtitleIndex = -1
    @Published private(set) var audioNames = [String]()
    @Published private(set) var subtitleNames = [String]()
    @Published private(set) var subtitleText = ""
    @Published private(set) var subtitleImage: UIImage?
    @Published private(set) var canPicture = false
    @Published var failure: String?
    @Published var aspect = VideoAspect.original { didSet { player?.contentMode = contentMode } }
    private var contentMode: UIView.ContentMode {
        switch aspect {
        case .original: return .scaleAspectFit
        case .fill: return .scaleAspectFill
        default: return .scaleToFill
        }
    }
    var autoPicture = true {
        didSet { if oldValue != autoPicture { configurePicture() } }
    }
    private weak var configuredPicture: AVPictureInPictureController?
    var castURL: URL? {
        plan?.castURL
    }
    var castPlan: PlaybackPlan? { castURL == nil ? nil : plan }
    var pipActive: Bool { player?.pipController?.isPictureInPictureActive == true }
    private var avItem: AVPlayerItem? { (surface as? KSAVPlayerView)?.player.currentItem }
    private var subtitle: (any SubtitleInfo)?
    var webPosition: Double { filtered ? plan?.serverTime(position) ?? position : position }
    var webDuration: Double { filtered ? duration + (plan?.removed ?? 0) : duration }
    private(set) lazy var rate = PlaybackRate { [weak self] target in
        self?.applyRate(target)
    }
    var effectiveSpeed: Float { rate.effective }

    private var player: (any MediaPlayerProtocol)?
    private var plan: PlaybackPlan?
    private var attempts = [PlaybackPlan.Attempt]()
    private var timeout: Task<Void, Never>?
    private var seeking = UUID()
    private var resumeAt = 0.0
    private(set) var ended = false
    private var filtered = false

    private func applyRate(_ target: Float) {
        guard let player, player.isReadyToPlay, player.playbackRate != target else { return }
        player.playbackRate = target
    }

    func open(_ plan: PlaybackPlan, at start: Double) {
        self.plan = plan
        resumeAt = start
        playing = true
        attempts = plan.attempts
        launchNext()
    }

    private func launchNext() {
        guard let plan else { return }
        guard !attempts.isEmpty else {
            stop()
            loading = false
            failure = "播放失败，请重试或切换视频源。"
            return
        }
        let attempt = attempts.removeFirst()
        releasePlayer()
        filtered = attempt.filtered
        position = 0
        duration = 0
        loading = true
        ended = false
        // Use the display refresh rate. Matching the source fps caps 2× video at 1×.
        KSOptions.preferredFrame = false
        let options = PlaybackOptions()
        options.canStartPictureInPictureAutomaticallyFromInline = autoPicture
        KSOptions.logLevel = .panic
        // KSPlayer's userAgent applies only to FFmpeg. AVFoundation reads avOptions.
        options.userAgent = PlaybackURL.userAgent
        options.avOptions[AVURLAssetHTTPUserAgentKey] = PlaybackURL.userAgent
        options.isAccurateSeek = true
        options.preferredForwardBufferDuration = 6
        options.formatContextOptions["rw_timeout"] = 12_000_000
        options.formatContextOptions["protocol_whitelist"] = "http,https,tcp,tls,crypto,data,httpproxy"
        if let cookie = plan.cookie {
            options.avOptions[AVURLAssetHTTPCookiesKey] = [cookie]
        }
        let url = filtered ? plan.filtered ?? plan.original : plan.original
        let engine: any MediaPlayerProtocol
        if attempt.native { engine = KSAVPlayer(url: url, options: options) }
        else { engine = KSMEPlayer(url: url, options: options) }
        player = engine
        surface = engine.view
        engine.contentMode = contentMode
        engine.delegate = self
        (surface as? KSAVPlayerView)?.player.audiovisualBackgroundPlaybackPolicy = autoPicture ? .automatic : .continuesIfPossible
        configurePicture()
        engine.prepareToPlay()
        timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            if !Task.isCancelled, self?.loading == true { self?.recover() }
        }
    }

    private func recover() {
        guard player != nil, plan != nil else { return }
        if position > 0 { resumeAt = webPosition }
        launchNext()
    }

    private func releasePlayer() {
        seeking = UUID()
        timeout?.cancel()
        if pipActive { player?.pipController?.stopPictureInPicture() }
        configuredPicture?.delegate = nil
        configuredPicture?.canStartPictureInPictureAutomaticallyFromInline = false
        configuredPicture = nil
        canPicture = false
        subtitle = nil
        audioIndex = -1
        subtitleIndex = -1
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
        rate.hold(false)
        plan = nil
        attempts.removeAll()
        playing = false
        position = 0
        duration = 0
        failure = nil
        ended = false
        loading = true
    }

    func tick(showProgress: Bool = false) {
        guard let player, player.isReadyToPlay else { return }
        // KSPlayer replaces the controller when a stream changes display format.
        if player.pipController !== configuredPicture { configurePicture() }
        if let pip = configuredPicture {
            let available = pip.isPictureInPicturePossible || pip.isPictureInPictureActive
            if canPicture != available { canPicture = available }
        }
        let length = player.duration
        if length.isFinite, length > 0, length != duration { duration = length }
        let time = player.currentPlaybackTime
        let loaded = player.playableTime
        let nextPosition = player.playbackState != .seeking && time.isFinite ? max(0, time) : position
        let nextBuffered = loaded.isFinite ? max(0, loaded) : buffered
        // Keep the clock accurate for history and remote controls without redrawing hidden controls.
        if showProgress && (nextPosition != position || nextBuffered != buffered) {
            objectWillChange.send()
        }
        position = nextPosition
        buffered = nextBuffered
        if let subtitle {
            let parts = subtitle.search(for: position)
            let text = parts.compactMap { $0.text?.string }.joined(separator: "\n")
            let image = parts.compactMap { $0.image }.first
            if text != subtitleText { subtitleText = text }
            if image !== subtitleImage { subtitleImage = image }
        }
        if pipActive { syncPicturePlayback() }
        let waiting = playing && player.loadState != .playable
        if waiting != loading { loading = waiting }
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
        playing = false
        player?.pause()
        rate.hold(false)
    }

    func seekFromOriginal(_ seconds: Double) {
        seek(filtered ? plan?.localTime(seconds) ?? seconds : seconds)
    }

    func seek(_ seconds: Double) {
        guard let player, player.isReadyToPlay, duration > 0, seconds.isFinite else { return }
        let target = max(0, min(seconds, duration - 0.1))
        ended = false
        objectWillChange.send()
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
        applyRate(effectiveSpeed)
        tick()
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
        guard AVPictureInPictureController.isPictureInPictureSupported(), let pip = player?.pipController else {
            configuredPicture = nil
            if canPicture { canPicture = false }
            return
        }
        configuredPicture = pip
        pip.delegate = self
        pip.canStartPictureInPictureAutomaticallyFromInline = autoPicture
        if player is KSMEPlayer { pip.invalidatePlaybackState() }
        canPicture = pip.isPictureInPicturePossible || pip.isPictureInPictureActive
    }

    private func syncPicturePlayback() {
        guard let player, !ended, player.playbackState != .seeking else { return }
        // The system PiP controls can pause AVPlayer without updating KSPlayer's playbackState.
        if let native = (surface as? KSAVPlayerView)?.player {
            guard native.timeControlStatus != .waitingToPlayAtSpecifiedRate else { return }
            let active = native.timeControlStatus == .playing
            if active != playing { playing = active }
        } else if playing != player.isPlaying {
            playing = player.isPlaying
        }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === configuredPicture else { return }
        syncPicturePlayback()
        if !playing, player?.playbackState == .playing { player?.pause() }
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }

    private func group(_ type: AVMediaType) -> AVMediaSelectionGroup? {
        avItem?.asset.mediaSelectionGroup(forMediaCharacteristic: type == .audio ? .audible : .legible)
    }

    private func loadTracks() {
        func current(_ type: AVMediaType) -> Int {
            if let group = group(type), !group.options.isEmpty {
                guard let option = avItem?.currentMediaSelection.selectedMediaOption(in: group) else { return -1 }
                return group.options.firstIndex(of: option) ?? -1
            }
            return player?.tracks(mediaType: type).firstIndex(where: { $0.isEnabled }) ?? -1
        }
        func names(_ type: AVMediaType) -> [String] {
            if let options = group(type)?.options, !options.isEmpty { return options.map(\.displayName) }
            return player?.tracks(mediaType: type).enumerated().map { index, track in
                track.name.isEmpty ? (track.languageCode ?? "轨道 \(index + 1)") : track.name
            } ?? []
        }
        audioNames = names(.audio)
        subtitleNames = names(.subtitle)
        audioIndex = current(.audio)
        subtitleIndex = current(.subtitle)
        subtitle = player?.subtitleDataSouce?.infos.first { $0.isEnabled }
    }

    func select(_ type: AVMediaType, index: Int) {
        if type == .audio { audioIndex = index } else { subtitleIndex = index }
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
        guard player === self.player else { return }
        if player is KSMEPlayer { configuredPicture?.invalidatePlaybackState() }
        tick()
    }
    func changeBuffering(player: some MediaPlayerProtocol, progress: Int) {}
    func playBack(player: some MediaPlayerProtocol, loopCount: Int) {}

    func finish(player: some MediaPlayerProtocol, error: Error?) {
        guard player === self.player else { return }
        if error != nil || !player.isReadyToPlay { recover(); return }
        ended = true
        rate.hold(false)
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
