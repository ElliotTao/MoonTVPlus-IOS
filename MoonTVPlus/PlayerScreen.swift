import AVFoundation
import SwiftUI
import Combine

struct PlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @EnvironmentObject private var api: MoonAPI
    @AppStorage("filterMode") private var mode = FilterMode.enhanced
    @StateObject private var engine = PlaybackEngine()
    @State private var video: Video
    @State private var index: Int
    @State private var target: Video
    @State private var revision = UUID()
    @State private var resume = 0.0
    @State private var controls = true
    @State private var hideAt = Date.distantFuture
    @State private var hint = ""
    @State private var clearAt = Date.distantPast
    @State private var preview: Double?
    @State private var origin = 0.0
    @State private var brightness: CGFloat?
    @State private var hold = 0
    @State private var wasPortrait: Bool?
    private let choices: [Video]
    private let changed: (Video, Video) -> Void
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    init(video: Video, index: Int, choices: [Video], changed: @escaping (Video, Video) -> Void) {
        _video = State(initialValue: video)
        _target = State(initialValue: video)
        _index = State(initialValue: index)
        self.choices = choices
        self.changed = changed
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VideoSurface(surface: engine.surface).ignoresSafeArea()
            PlaybackGestures(tap: { reveal(!controls) }, doubleTap: doubleTap, hold: pressing, drag: drag)
                .ignoresSafeArea()
            if let message = engine.failure {
                RetryView(message: message) { switchTo(target) }
            } else if engine.loading && hint.isEmpty {
                ProgressView().controlSize(.large).allowsHitTesting(false)
            }
            if controls || engine.failure != nil {
                VStack(spacing: 0) {
                    top
                    Spacer()
                    if engine.failure == nil { bottom }
                }
                .transition(.opacity)
            }
            if !hint.isEmpty {
                Text(hint).font(.headline.monospacedDigit())
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .background(.black.opacity(0.76), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .statusBarHidden()
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .task(id: revision) { await play() }
        .onReceive(timer, perform: tick)
        .onChange(of: phase) { value in
            if value == .background { pressing(0); engine.pause(); reveal(true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                engine.pause()
                reveal(true)
            }
        }
        .onAppear {
            brightness = UIScreen.main.brightness
            wasPortrait = scene?.interfaceOrientation.isPortrait
            reveal(true)
        }
        .onDisappear {
            engine.stop()
            UIApplication.shared.isIdleTimerDisabled = false
            if let brightness { UIScreen.main.brightness = brightness }
            if let wasPortrait, scene?.interfaceOrientation.isPortrait != wasPortrait {
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: wasPortrait ? .portrait : .landscape))
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    }

    private var top: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: { icon("chevron.down") }.accessibilityLabel("返回详情")
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title).font(.headline)
                Text([video.sourceName, video.episodeName(index), engine.status].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).allowsHitTesting(false)
            Spacer(minLength: 0)
            Menu {
                ForEach(choices) { choice in
                    Button(choice.sourceName) { switchTo(choice, at: engine.position) }
                }
            } label: { Text("换源").frame(minWidth: 44, minHeight: 44) }
            Menu {
                ForEach(video.episodes.indices, id: \.self) { number in
                    Button(video.episodeName(number)) { index = number; switchTo(video) }
                }
            } label: { Text("选集").frame(minWidth: 44, minHeight: 44) }
            Menu {
                Section("本机去广告") {
                    ForEach(FilterMode.allCases, id: \.self) { option in
                        Button {
                            mode = option
                            switchTo(video, at: engine.position)
                        } label: {
                            if mode == option { Label(option.rawValue, systemImage: "checkmark") }
                            else { Text(option.rawValue) }
                        }
                    }
                }
                Section("手势") {
                    Text("左右双击跳转 10 秒，长按连续跳转")
                    Text("横滑定位，左侧调亮度，右侧调音量")
                }
            } label: { icon("ellipsis.circle") }.accessibilityLabel("去广告与手势")
        }
        .padding(.horizontal, 10).padding(.bottom, 20)
        .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    private var bottom: some View {
        VStack(spacing: 0) {
            HStack {
                Text(clock(preview ?? engine.position))
                Slider(value: Binding(get: { min(preview ?? engine.position, max(1, engine.duration)) },
                                      set: { preview = $0 }), in: 0...max(1, engine.duration)) { editing in
                    if !editing { commit() }
                }.disabled(engine.duration <= 0).accessibilityLabel("播放进度")
                Text(clock(engine.duration))
            }.font(.caption.monospacedDigit())
            HStack(spacing: 4) {
                Button { engine.toggle(); reveal(true) } label: { icon(engine.playing ? "pause.fill" : "play.fill") }
                    .accessibilityLabel(engine.playing ? "暂停" : "播放")
                Button { index += 1; switchTo(video) } label: { icon("forward.end.fill") }
                    .disabled(index + 1 >= video.episodes.count)
                    .opacity(index + 1 < video.episodes.count ? 1 : 0.35).accessibilityLabel("下一集")
                Spacer()
                Menu {
                    ForEach([0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3], id: \.self) { rate in
                        Button(String(format: "%g×", rate)) { engine.speed = Float(rate); reveal(true) }
                    }
                } label: { Text(String(format: "%g×", Double(engine.speed))).frame(minWidth: 44, minHeight: 44) }
                Button {
                    engine.fill.toggle()
                    show(engine.fill ? "铺满屏幕" : "完整画面")
                } label: { icon(engine.fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                .accessibilityLabel("切换铺满屏幕")
                Button {
                    guard let scene else { return }
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: scene.interfaceOrientation.isPortrait ? .landscape : .portrait)) { _ in
                        show("请旋转设备或退出分屏")
                    }
                    reveal(true)
                } label: { icon("rotate.right") }.accessibilityLabel("切换横竖屏")
            }
        }
        .padding(.horizontal, 18).padding(.top, 20)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3.weight(.medium)).frame(width: 44, height: 44)
    }

    private func clock(_ value: Double) -> String {
        let s = Int(max(0, min(value, 3599999)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func reveal(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.18)) { controls = visible }
        hideAt = Date().addingTimeInterval(3.5)
    }

    private func show(_ text: String) {
        hint = text
        clearAt = Date().addingTimeInterval(0.95)
        hideAt = Date().addingTimeInterval(3.5)
    }

    private func doubleTap(_ x: CGFloat) {
        if x > 0.4 && x < 0.6 { engine.toggle(); reveal(true); return }
        guard engine.duration > 0 else { return }
        engine.seek(engine.position + (x < 0.5 ? -10 : 10))
        show((x < 0.5 ? "−10 秒   " : "+10 秒   ") + clock(engine.position))
    }

    private func pressing(_ direction: Int) {
        if direction == 0 {
            if hold != 0 { hold = 0; commit() }
        } else if engine.duration > 0 {
            hold = direction
            preview = engine.position
            advance()
        }
    }

    private func advance() {
        let t = min(engine.duration, max(0, (preview ?? engine.position) + Double(hold) * 5))
        preview = t
        show((hold < 0 ? "快退   " : "快进   ") + clock(t))
    }

    private func commit() {
        if let preview { engine.seek(preview) }
        preview = nil
        reveal(true)
    }

    private func drag(_ action: PlaybackGestures.Action, _ delta: CGFloat, _ state: UIGestureRecognizer.State) {
        if state == .cancelled || state == .failed { preview = nil; return }
        switch action {
        case .seek:
            guard engine.duration > 0 else { return }
            if state == .began { origin = engine.position }
            let value = min(engine.duration, max(0, origin + Double(delta) * min(engine.duration, 180)))
            preview = value
            show(clock(value) + " / " + clock(engine.duration))
            if state == .ended { commit() }
        case .brightness:
            if state == .began { origin = Double(UIScreen.main.brightness) }
            let value = min(1, max(0.02, CGFloat(origin) + delta))
            UIScreen.main.brightness = value
            show("亮度   \(Int(value * 100))%")
        case .volume:
            if state == .began { origin = Double(engine.volume) }
            engine.volume = min(1, max(0, Float(origin) + Float(delta)))
            show("音量   \(Int(engine.volume * 100))%")
        }
    }

    private func tick(_ now: Date) {
        engine.tick()
        UIApplication.shared.isIdleTimerDisabled = engine.playing
        if hold != 0 { advance() }
        if !hint.isEmpty && now >= clearAt { hint = "" }
        if engine.playing && controls && !engine.loading && preview == nil && now >= hideAt { reveal(false) }
    }

    private func switchTo(_ source: Video, at start: Double = 0) {
        engine.stop()
        resume = start
        target = source
        hold = 0
        preview = nil
        hint = ""
        reveal(true)
        revision = UUID()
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
            guard let account = api.account, video.episodes.indices.contains(index) else { throw AppError.expired }
            let resolver = PlaybackURL(server: account.server, proxyToken: account.proxyToken)
            let url = try resolver.resolve(video.episodes[index], source: video.source, proxyMode: video.proxyMode)
            let plan = await PlaybackPlan.make(url: url, account: account, mode: mode)
            guard id == revision, !Task.isCancelled else { return }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            engine.open(plan, at: resume)
            reveal(true)
        } catch {
            guard id == revision, !Task.isCancelled else { return }
            engine.failure = error.localizedDescription
        }
    }
}
