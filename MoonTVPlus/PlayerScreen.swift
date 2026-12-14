import AVKit
import SwiftUI
import Combine

struct PlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var api: MoonAPI
    @State private var video: Video
    @State private var index: Int
    @State private var target: Video
    @State private var player = AVPlayer()
    @State private var failure: String?
    @State private var loading = true
    @State private var revision = UUID()
    @State private var observation: AnyCancellable?
    private let choices: [Video]
    private let changed: (Video, Video) -> Void

    init(video: Video, index: Int, choices: [Video], changed: @escaping (Video, Video) -> Void) {
        _video = State(initialValue: video)
        _target = State(initialValue: video)
        _index = State(initialValue: index)
        self.choices = choices
        self.changed = changed
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }.accessibilityLabel("返回详情")
                Text(video.title).font(.headline).lineLimit(1)
                Spacer()
                sourceMenu
                Menu {
                    ForEach(video.episodes.indices, id: \.self) { number in
                        Button(video.episodeName(number)) {
                            index = number
                            switchTo(video)
                        }
                    }
                } label: {
                    Text(video.episodeName(index)).lineLimit(1)
                        .frame(maxWidth: 110, minHeight: 44)
                }
            }.padding(.horizontal, 8)
            ZStack {
                VideoPlayer(player: player)
                if loading { ProgressView().controlSize(.large) }
                if let failure {
                    Color.black
                    VStack {
                        RetryView(message: failure) { switchTo(target) }
                        sourceMenu
                    }
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .task(id: revision) { await play() }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime)) { note in
            guard let item = note.object as? AVPlayerItem, item === player.currentItem else { return }
            fail()
        }
        .onDisappear {
            observation = nil
            player.pause()
            player.replaceCurrentItem(with: nil)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var sourceMenu: some View {
        Menu {
            ForEach(choices) { choice in Button(choice.sourceName) { switchTo(choice) } }
            if choices.count < 2 { Button("返回详情") { dismiss() } }
        } label: {
            Label("换源", systemImage: "arrow.triangle.2.circlepath").fixedSize()
        }
    }

    private func switchTo(_ source: Video) {
        observation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        target = source
        failure = nil
        loading = true
        revision = UUID()
    }

    private func fail() {
        loading = false
        failure = "播放失败，请检查片源或代理 Token。"
    }

    private func play() async {
        let id = revision
        do {
            if target.id != video.id {
                let next = try await api.detail(target)
                guard id == revision, !Task.isCancelled else { return }
                let label = video.episodeName(index)
                index = next.episodeTitles.firstIndex(of: label).flatMap { next.episodes.indices.contains($0) ? $0 : nil }
                    ?? (next.episodes.indices.contains(index) ? index : 0)
                video = next
                changed(target, next)
            }
            guard let account = api.account else { return }
            let resolver = PlaybackURL(server: account.server, proxyToken: account.proxyToken)
            let url = try resolver.resolve(video.episodes[index], source: video.source, proxyMode: video.proxyMode)
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            var options: [String: Any] = [AVURLAssetHTTPUserAgentKey: "MoonTVPlus APP/1.0 (iOS)"]
            let vodPath = account.server.appendingPathComponent("api/proxy/vod").path + "/"
            let cookiePath = url.path.hasPrefix(vodPath) ? vodPath : url.path
            if url.host == account.server.host && url.scheme == "https" && url.port == account.server.port,
               url.path.contains("/api/"), !url.path.hasSuffix("/api/proxy-m3u8"),
               let cookie = HTTPCookie(properties: [.name: "auth", .value: account.token,
                                                     .originURL: account.server, .path: cookiePath, .secure: "TRUE"]) {
                options[AVURLAssetHTTPCookiesKey] = [cookie]
            }
            let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
            observation = item.publisher(for: \.status)
                .receive(on: DispatchQueue.main)
                .sink { status in
                    guard revision == id else { return }
                    if status == .failed { fail() }
                    if status == .readyToPlay { loading = false }
                }
            player.replaceCurrentItem(with: item)
            player.play()
        } catch {
            guard id == revision, !Task.isCancelled else { return }
            loading = false
            failure = error.localizedDescription
        }
    }
}
