import SwiftUI
import MediaPlayer

@MainActor
final class PlaybackRemote: ObservableObject {
    private var handlers: [(MPRemoteCommand, Any)] = []
    private var artwork: MPMediaItemArtwork?
    private var key = ""
    private var imageTask: Task<Void, Never>?

    func start(engine: PlaybackEngine, move: @escaping (Int) -> Void, save: @escaping () -> Void) {
        stop()
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, perform: @escaping (MPRemoteCommandEvent) -> Void) {
            command.isEnabled = true
            let token = command.addTarget { event in
                Task { @MainActor in perform(event) }
                return .success
            }
            handlers.append((command, token))
        }
        add(center.togglePlayPauseCommand) { _ in engine.toggle(); save() }
        add(center.playCommand) { _ in if !engine.playing { engine.toggle() } }
        add(center.pauseCommand) { _ in engine.pause(); save() }
        add(center.previousTrackCommand) { _ in move(-1) }
        add(center.nextTrackCommand) { _ in move(1) }
        add(center.changePlaybackPositionCommand) { event in
            if let position = event as? MPChangePlaybackPositionCommandEvent {
                engine.seek(position.positionTime)
                save()
            }
        }
    }

    func update(_ video: Video, index: Int, engine: PlaybackEngine, account: Account?) {
        if key != video.key, let account {
            key = video.key
            artwork = nil
            imageTask?.cancel()
            imageTask = Task { [weak self] in
                if let image = await ArtworkCache.shared.image(video.poster, account: account), !Task.isCancelled {
                    self?.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                }
            }
        }
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = index + 1 < video.episodes.count
        MPRemoteCommandCenter.shared().previousTrackCommand.isEnabled = index > 0
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: video.title,
            MPMediaItemPropertyArtist: video.episodeName(index),
            MPMediaItemPropertyPlaybackDuration: engine.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: engine.position,
            MPNowPlayingInfoPropertyPlaybackRate: engine.playing ? engine.effectiveSpeed : 0
        ]
        info[MPMediaItemPropertyArtwork] = artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func stop() {
        for (command, token) in handlers { command.removeTarget(token) }
        handlers.removeAll()
        imageTask?.cancel()
        key = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}

struct SkipEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var settings: SkipSettings
    let position: Double
    let duration: Double
    let save: (SkipSettings) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Toggle("跳过片头片尾", isOn: $settings.enable)
                Section("片头（秒）") {
                    TextField("片头时长", value: $settings.intro_time, format: .number).keyboardType(.decimalPad)
                    Button("使用当前位置") { settings.intro_time = position.rounded(); settings.enable = true }
                }
                Section("片尾（秒）") {
                    TextField("片尾时长", value: Binding(get: { abs(settings.outro_time) }, set: { settings.outro_time = -abs($0) }), format: .number).keyboardType(.decimalPad)
                    Button("使用剩余时长") { settings.outro_time = -max(0, duration - position).rounded(); settings.enable = true }
                }
            }
            .navigationTitle("片头片尾").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save(settings); dismiss() }
                        .disabled(settings.intro_time < 0 || (settings.enable && settings.intro_time + abs(settings.outro_time) >= duration))
                }
            }
        }
    }
}
