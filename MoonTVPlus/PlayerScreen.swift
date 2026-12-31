import AVFoundation
import SwiftUI
import Combine

struct PlayerScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var api: MoonAPI
    @EnvironmentObject private var library: Library
    @AppStorage("theme") private var theme = Theme.system
    @AppStorage("filterMode") private var mode = FilterMode.enhanced
    @AppStorage("autoplay") private var autoplay = true
    @AppStorage("speed") private var speed = 1.0
    @AppStorage("background") private var background = BackgroundMode.picture
    @AppStorage("landscapeDirection") private var landscapeDirection = LandscapeDirection.left
    @StateObject private var engine = PlaybackEngine()
    @StateObject private var systemVolume = SystemVolume()
    @StateObject private var remote = PlaybackRemote()
    @StateObject private var cast = CastSession()
    @State private var video: Video
    @State private var index: Int
    @State private var target: Video
    @State private var choices: [Video]
    @State private var choicesID = UUID()
    @State private var loadingChoices = false
    @State private var refreshError: String?
    @State private var revision = UUID()
    @State private var resume: Double
    @State private var controls = true
    @State private var hideAt = Date.distantFuture
    // Keep a stable reference here. Only PlaybackFeedback observes text updates.
    @State private var hints = PlaybackHints()
    @State private var preview: Double?
    @GestureState private var scrubTime: Double? = nil
    @State private var origin = 0.0
    @State private var draggingVolume = false
    @State private var brightness: CGFloat?
    @State private var wasPortrait: Bool?
    @State private var locked = false
    @State private var unlockVisible = false
    @State private var interrupted = false
    @State private var panel: Panel?
    @State private var stopAt: Date?
    @State private var stopMinutes = 0
    @State private var stopAfter = false
    @State private var finished = false
    @State private var lastSaved = Date()
    @State private var lastRemote = Date.distantPast
    @State private var backwards = false
    @State private var closing = false
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    enum Panel: String, Identifiable {
        case sources = "换源", episodes = "选集", skip = "片头片尾"
        case speed = "播放倍速", more = "更多设置", cast = "投屏", timer = "定时关闭"
        case audio = "音轨", subtitles = "字幕", filtering = "本机去广告"
        var id: String { rawValue }

        var hasParent: Bool {
            switch self {
            case .timer, .audio, .subtitles, .filtering: return true
            default: return false
            }
        }

        func drawerWidth(in size: CGSize) -> CGFloat? {
            guard self != .skip, size.width > size.height else { return nil }
            return size.width * 0.4
        }

        // Landscape iPhones report symmetric insets even when the cutout is on the left.
        static func contentInset(trailing: CGFloat, orientation: UIInterfaceOrientation) -> CGFloat {
            orientation == .landscapeLeft ? max(0, trailing - 12) : 0
        }
    }

    init(request: PlaybackRequest) {
        _video = State(initialValue: request.video)
        _target = State(initialValue: request.video)
        _choices = State(initialValue: request.choices)
        _index = State(initialValue: request.index)
        _resume = State(initialValue: request.seconds)
    }

    var body: some View {
        playerWithPanels
            .preferredColorScheme(theme.scheme)
            .statusBarHidden().persistentSystemOverlays(controls ? .automatic : .hidden)
            .task(id: revision) { await play() }
            .task(id: phase == .active ? cast.device?.id : nil) {
                if phase == .active { await cast.observePosition() }
            }
            .task {
                if choices.count <= 1 { await refreshSources() }
            }
            .onReceive(timer, perform: tick)
            .onReceive(engine.rate.$boosting.dropFirst()) { hints.hold($0) }
            .onReceive(systemVolume.changes) { value in
                guard phase == .active, !closing, cast.device == nil, !draggingVolume else { return }
                show(SystemVolume.hint(for: value))
            }
            .onChange(of: phase) { value in
                if value != .active { engine.rate.hold(false) }
                if value == .inactive { engine.configurePicture() }
                if value == .background {
                    save()
                    if background == .pause && !engine.pipActive { engine.pause(); reveal(true) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    interrupted = engine.playing
                    engine.pause()
                    save()
                } else {
                    let raw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    if interrupted && cast.device == nil && AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume) && !engine.playing {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        engine.toggle()
                    }
                    interrupted = false
                }
            }
            .onAppear {
                brightness = UIScreen.main.brightness
                wasPortrait = scene?.interfaceOrientation.isPortrait
                startRemote()
                reveal(true)
            }
            .onDisappear {
                if !closing { save() }
                remote.stop()
                cast.disconnect(stop: true)
                engine.stop()
                UIApplication.shared.isIdleTimerDisabled = false
                if let brightness { UIScreen.main.brightness = brightness }
                if let wasPortrait, scene?.interfaceOrientation.isPortrait != wasPortrait {
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations: wasPortrait ? .portrait : .landscape))
                }
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            .onChange(of: panel) { value in
                if value == nil { refreshError = nil; reveal(true) }
            }
            .onChange(of: cast.notice) { notice in
                if let notice, panel != .cast, !closing { show(notice) }
            }
            .onChange(of: cast.paused) { paused in
                if paused, !closing { save() }
            }
            .onChange(of: cast.device?.id) { device in
                guard !closing else { return }
                engine.autoPicture = background == .picture && device == nil
                if device != nil {
                    locked = false
                    save()
                    remote.stop()
                    interrupted = false
                } else {
                    if panel == .cast { panel = nil }
                    save()
                    startRemote()
                }
                reveal(true)
            }
    }

    private func startRemote() {
        remote.start(engine: engine, move: { changeEpisode(index + $0) }, save: save)
    }

    private var playerWithPanels: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let size = CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                              height: geometry.size.height + safe.top + safe.bottom)
            let width = panel?.drawerWidth(in: size)
            // Keep one selection across rotation, with only one presentation active.
            let sheet = Binding<Bool>(
                get: { panel != nil && panel?.drawerWidth(in: size) == nil },
                set: { if !$0 && panel?.drawerWidth(in: size) == nil { panel = nil } }
            )
            screen
                .foregroundStyle(.white).buttonStyle(.plain)
                .environment(\.colorScheme, .dark)
                .allowsHitTesting(width == nil)
                .accessibilityHidden(width != nil)
                .overlay {
                    ZStack(alignment: .trailing) {
                        if let panel, let width {
                            Color.black.opacity(0.32)
                                .onTapGesture { self.panel = nil }
                                .accessibilityHidden(true)
                                .transition(.opacity)
                            panelView(panel, contentInset: Panel.contentInset(
                                trailing: safe.trailing, orientation: scene?.interfaceOrientation ?? .unknown
                            ))
                                .padding(.top, safe.top)
                                .padding(.bottom, min(12, safe.bottom))
                                .frame(width: width)
                                .background(Color.canvas)
                                .accessibilityAction(.escape) { self.panel = nil }
                                .transition(.move(edge: .trailing))
                                .zIndex(1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .ignoresSafeArea(.container)
                    .allowsHitTesting(width != nil)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: width != nil)
                }
                .sheet(isPresented: sheet) {
                    if let panel {
                        panelView(panel)
                            .presentationDetents([.medium, .large])
                            .preferredColorScheme(theme.scheme)
                    }
                }
        }
    }

    private var screen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            surface.ignoresSafeArea()
            if let device = cast.device {
                Color.black.opacity(0.75).ignoresSafeArea()
                Button { panel = .cast } label: {
                    VStack(spacing: 12) {
                        Image(systemName: "airplayvideo").font(.largeTitle).foregroundStyle(Color.moon)
                        Text("已投屏至 \(device.name)").font(.headline).lineLimit(1)
                        if let mode = cast.mode {
                            Text(mode.label).font(.subheadline)
                                .foregroundStyle(mode == .fallback ? Color.orange : Color.secondary)
                        }
                        Text("点击控制播放").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            } else if locked {
                Color.clear.contentShape(Rectangle()).onTapGesture { unlockVisible.toggle() }
            } else {
                PlaybackGestures(systemVolume: systemVolume, pinch: { engine.aspect = $0 ? .fill : .original },
                                 tap: { reveal(!controls) }, doubleTap: doubleTap, hold: pressing, drag: drag)
                    .padding(.top, controls || engine.failure != nil ? 58 : 0)
                    .padding(.bottom, controls ? 110 : 0)
                    .onDisappear { engine.rate.hold(false) }
            }
            if !locked && (controls || engine.failure != nil) {
                VStack(spacing: 0) {
                    top
                    Spacer()
                    if cast.device != nil {
                        HStack(spacing: 32) {
                            Button { cast.control() } label: { icon(cast.paused ? "play.fill" : "pause.fill") }
                                .accessibilityLabel(cast.paused ? "继续投屏" : "暂停投屏")
                            Button { cast.control(stop: true) } label: { icon("stop.fill") }
                                .accessibilityLabel("结束投屏")
                        }
                        .disabled(cast.busy)
                        .padding(.bottom, 10)
                    } else if let message = engine.failure {
                        RetryView(message: message) { switchTo(target, at: resume) }
                        Button { panel = .sources } label: { Label("换源", systemImage: "arrow.triangle.2.circlepath") }
                        Spacer()
                    } else { bottom }
                }.zIndex(1)
            }
            if cast.device == nil && ((locked && unlockVisible) || (!locked && controls && engine.failure == nil)) {
                HStack {
                    Button {
                        locked.toggle()
                        unlockVisible = false
                        reveal(!locked)
                    } label: { icon(locked ? "lock" : "lock.open").background(.black.opacity(0.38), in: Circle()) }
                        .accessibilityLabel(locked ? "解锁" : "锁定")
                    Spacer()
                }.padding(.leading, 10).zIndex(2)
            }
            PlaybackFeedback(hints: hints, loading: cast.device == nil && engine.loading && engine.failure == nil)
                .allowsHitTesting(false)
        }
    }

    private var surface: some View {
        let ratio = engine.aspect.ratio
        return ZStack(alignment: .bottom) {
            if let ratio { VideoSurface(surface: engine.surface).aspectRatio(ratio, contentMode: .fit) }
            else { VideoSurface(surface: engine.surface) }
            VStack {
                if let image = engine.subtitleImage { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 120) }
                if !engine.subtitleText.isEmpty {
                    Text(engine.subtitleText).font(.title3.weight(.medium)).multilineTextAlignment(.center)
                        .padding(6).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
                }
            }.padding(.bottom, controls ? 112 : 32)
        }.allowsHitTesting(false)
    }

    private var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    }

    private var top: some View {
        HStack(spacing: 2) {
            Button {
                closing = true
                save()
                cast.disconnect(stop: true)
                engine.pause()
                dismiss()
            } label: {
                Image(systemName: "chevron.left").font(.title2).frame(width: 52, height: 52).contentShape(Rectangle())
            }.accessibilityLabel("返回")
            VStack(alignment: .leading, spacing: 3) {
                Text(video.title).font(.headline)
                Text(video.sourceName + " · " + video.episodeName(index)).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1)
            Spacer(minLength: 0)
            TimelineView(.everyMinute) { context in
                Text(context.date, style: .time)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("系统时间")
                    .accessibilityValue(Text(context.date, style: .time))
            }
            Button { panel = .cast } label: {
                icon("airplayvideo").foregroundStyle(cast.device == nil ? Color.white : Color.moon)
            }.accessibilityLabel("DLNA 投屏")
            if cast.device == nil {
                if engine.canPicture {
                    Button { engine.togglePicture() } label: { icon("pip.enter") }.accessibilityLabel("画中画")
                }
                Button { panel = .more } label: { icon("ellipsis.circle") }.accessibilityLabel("更多")
            }
        }
        .padding(.horizontal, 8).padding(.bottom, 12)
        .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    private var options: some View {
        ScrollView {
            VStack(spacing: 0) {
                Toggle("自动连播", isOn: $autoplay).tint(.moon).frame(minHeight: 48)
                option(.skip)
                option(.timer, value: timerLabel(timerSelection))
                if engine.audioNames.count > 1 {
                    option(.audio, value: trackLabel(.audio))
                }
                if !engine.subtitleNames.isEmpty {
                    option(.subtitles, value: trackLabel(.subtitle))
                }
                option(.filtering, value: mode.rawValue)
            }
            .padding(.horizontal, 16)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 12)
        }
    }

    private func option(_ destination: Panel, value: String = "") -> some View {
        VStack(spacing: 0) {
            Divider()
            Button { panel = destination } label: {
                HStack {
                    Text(destination.rawValue).fixedSize()
                    Spacer()
                    Text(value).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
        }
    }

    private var timerSelection: Int { stopAfter ? -1 : (stopAt == nil ? 0 : stopMinutes) }

    private func timerLabel(_ minutes: Int) -> String {
        switch minutes {
        case -1: return "本集结束"
        case 0: return "关闭定时"
        default: return "\(minutes) 分钟"
        }
    }

    private func setTimer(_ minutes: Int) {
        stopMinutes = minutes
        stopAfter = minutes == -1
        stopAt = minutes > 0 ? Date().addingTimeInterval(Double(minutes * 60)) : nil
        panel = nil
        if minutes != 0 { show(timerLabel(minutes) + "后暂停") }
    }

    private func trackLabel(_ type: AVMediaType) -> String {
        let names = type == .audio ? engine.audioNames : engine.subtitleNames
        let current = type == .audio ? engine.audioIndex : engine.subtitleIndex
        return names.indices.contains(current) ? names[current] : (type == .audio ? "默认" : "关闭字幕")
    }

    private var bottom: some View {
        VStack(spacing: 0) {
            HStack {
                Text(playbackClock(scrubTime ?? preview ?? engine.position))
                progressBar
                Text(playbackClock(engine.duration))
            }.font(.caption.monospacedDigit())
            HStack(spacing: 0) {
                Button { toggle() } label: { icon(engine.playing ? "pause" : "play") }
                    .accessibilityLabel(engine.playing ? "暂停" : "播放")
                Button { changeEpisode(index + 1) } label: { icon("forward.end") }
                    .disabled(index + 1 >= video.episodes.count).opacity(index + 1 < video.episodes.count ? 1 : 0.35).accessibilityLabel("下一集")
                Spacer(minLength: 0)
                Button { panel = .speed } label: { icon("speedometer") }
                    .modifier(SpeedAccessibility(rate: engine.rate))
                Button { panel = .episodes } label: { icon("list.bullet.rectangle") }.accessibilityLabel("选集")
                Button { panel = .sources } label: { icon("arrow.triangle.2.circlepath") }.accessibilityLabel("换源")
                Button {
                    engine.aspect = engine.aspect.next
                    show(engine.aspect.rawValue)
                } label: { icon("aspectratio") }
                    .accessibilityLabel("切换画面比例").accessibilityValue(engine.aspect.rawValue)
                Button {
                    guard let scene else { return }
                    let mask: UIInterfaceOrientationMask = scene.interfaceOrientation.isPortrait ? landscapeDirection.mask : .portrait
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in
                        show("请旋转设备或退出分屏")
                    }
                } label: { icon(rotationIcon) }.accessibilityLabel("切换横竖屏")
            }.font(.subheadline)
        }
        .padding(.horizontal, 6).padding(.top, 12)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    private var progressBar: some View {
        let duration = engine.duration
        let time = scrubTime ?? preview ?? engine.position
        return GeometryReader { geometry in
            let width = max(0, geometry.size.width - 16)
            let played = width * CGFloat(min(1, max(0, time / max(1, duration))))
            let buffered = width * CGFloat(min(1, engine.buffered / max(1, duration)))
            let diameter: CGFloat = scrubTime == nil ? 12 : 16
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25)).frame(width: width, height: 4)
                Capsule().fill(.white.opacity(0.45)).frame(width: buffered, height: 4)
                Capsule().fill(Color.moon).frame(width: played, height: 4)
                Circle().fill(.white).frame(width: diameter, height: diameter)
                    .offset(x: played - diameter / 2)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .updating($scrubTime) { value, state, _ in
                    state = Self.scrubPosition(x: value.location.x, width: width, duration: duration)
                }
                .onEnded { value in
                    preview = Self.scrubPosition(x: value.location.x, width: width, duration: duration)
                    commit()
                })
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("播放进度")
        .accessibilityValue(playbackClock(time) + " / " + playbackClock(duration))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: preview = min(duration, time + 10)
            case .decrement: preview = max(0, time - 10)
            @unknown default: return
            }
            commit()
        }
        .disabled(duration <= 0)
    }

    static func scrubPosition(x: CGFloat, width: CGFloat, duration: Double) -> Double {
        guard width > 0, duration > 0 else { return 0 }
        return Double(min(1, max(0, (x - 8) / width))) * duration
    }

    private var rotationIcon: String {
        switch scene?.interfaceOrientation {
        case .landscapeLeft: return "rotate.left"
        case .landscapeRight: return "rotate.right"
        default: return landscapeDirection == .left ? "rotate.left" : "rotate.right"
        }
    }

    @ViewBuilder private func panelView(_ current: Panel, contentInset: CGFloat = 0) -> some View {
        if current == .skip {
            SkipEditor(settings: library.skip(video), position: engine.webPosition, duration: engine.webDuration) {
                library.saveSkip(video, settings: $0)
            }
        } else {
            ChoicePanel(title: current.rawValue, close: { panel = nil },
                        back: current.hasParent ? { panel = .more } : nil,
                        reversed: current == .episodes ? $backwards : nil) {
                panelContent(current)
                    .padding(.trailing, contentInset)
            }
        }
    }

    @ViewBuilder private func panelContent(_ current: Panel) -> some View {
        switch current {
        case .sources:
            ChoiceGrid(options: choices, selected: choices.first { $0.id == video.id },
                       label: \.sourceName, message: refreshError, loading: loadingChoices) { choice in
                panel = nil
                switchTo(choice, at: engine.webPosition)
            }
            .refreshable { await refreshSources(reportErrors: true) }
        case .episodes:
            let numbers = Array(video.episodes.indices)
            ChoiceGrid(options: backwards ? Array(numbers.reversed()) : numbers, selected: index,
                       label: video.episodeName, message: refreshError) { number in
                panel = nil
                changeEpisode(number)
            }
            .refreshable { await refreshEpisodes() }
        case .speed:
            ChoiceGrid(options: PlaybackSpeed.options, selected: speed, label: PlaybackSpeed.label) { rate in
                speed = rate
                engine.rate.select(Float(rate))
                panel = nil
            }
        case .more:
            options
        case .cast:
            CastPanel(cast: cast, engine: engine)
        case .timer:
            ChoiceGrid(options: [0, 15, 30, 60, 90, -1], selected: timerSelection, label: timerLabel, select: setTimer)
        case .audio, .subtitles:
            let audio = current == .audio
            let names = audio ? engine.audioNames : engine.subtitleNames
            let tracks = (audio ? [] : [-1]) + Array(names.indices)
            ChoiceGrid(options: tracks, selected: audio ? engine.audioIndex : engine.subtitleIndex,
                       label: { $0 < 0 ? "关闭字幕" : names[$0] }) { track in
                engine.select(audio ? .audio : .subtitle, index: track)
                panel = nil
            }
        case .filtering:
            ChoiceGrid(options: FilterMode.allCases, selected: mode, label: \.rawValue) { option in
                panel = nil
                guard mode != option else { return }
                mode = option
                switchTo(video, at: engine.duration > 0 ? engine.webPosition : resume)
            }
        case .skip:
            EmptyView()
        }
    }

    private func refreshSources(reportErrors: Bool = false) async {
        let id = UUID()
        choicesID = id
        loadingChoices = true
        defer { if choicesID == id { loadingChoices = false } }
        let current = video
        refreshError = nil
        do {
            let found = try await api.refreshedSources(for: Film(current), keeping: current)
            guard !Task.isCancelled, choicesID == id, video.id == current.id else { return }
            choices = found
        } catch {
            if reportErrors, !Task.isCancelled, choicesID == id, panel == .sources {
                refreshError = error.localizedDescription
            }
        }
    }

    private func refreshEpisodes() async {
        let id = revision
        refreshError = nil
        do {
            let detail = try await api.detail(video)
            guard !Task.isCancelled, revision == id, panel == .episodes, video.id == detail.id else { return }
            guard let matched = video.matchingEpisode(in: detail, at: index) else {
                refreshError = "当前剧集已不在新列表中，暂时保留原列表。"
                return
            }
            // Only update the list and current position. Keep the playing stream open.
            video = detail
            index = matched
        } catch {
            if !Task.isCancelled, revision == id, panel == .episodes { refreshError = error.localizedDescription }
        }
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.title3.weight(.medium)).frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private func reveal(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.18)) { controls = visible }
        hideAt = Date().addingTimeInterval(3)
    }

    private func show(_ text: String) {
        hints.show(text)
        hideAt = Date().addingTimeInterval(3)
    }

    private func doubleTap(_ x: CGFloat) {
        if x > 0.4 && x < 0.6 { toggle(); return }
        guard engine.duration > 0 else { return }
        engine.seek(engine.position + (x < 0.5 ? -10 : 10))
        save()
        show((x < 0.5 ? "−10 秒   " : "+10 秒   ") + playbackClock(engine.position))
    }

    private func pressing(_ down: Bool) {
        engine.rate.hold(down && engine.playing && phase == .active && !closing)
    }

    private func commit() {
        if let preview { engine.seek(preview); save() }
        preview = nil
        reveal(true)
    }

    private func drag(_ action: PlaybackGestures.Action, _ delta: CGFloat, _ state: UIGestureRecognizer.State) {
        if action == .volume { draggingVolume = state == .began || state == .changed }
        if state == .cancelled || state == .failed { preview = nil; return }
        switch action {
        case .seek:
            guard engine.duration > 0 else { return }
            if state == .began { origin = engine.position }
            let value = min(engine.duration, max(0, origin + Double(min(1, max(-1, delta))) * min(engine.duration, 180)))
            preview = value
            show(playbackClock(value) + " / " + playbackClock(engine.duration))
            if state == .ended { commit() }
        case .brightness:
            if state == .began { origin = Double(UIScreen.main.brightness) }
            let value = min(1, max(0.02, CGFloat(origin) + delta))
            UIScreen.main.brightness = value
            show("亮度   \(Int(value * 100))%")
        case .volume:
            if state == .began { origin = Double(systemVolume.current); return }
            let value = SystemVolume.target(from: Float(origin), delta: delta)
            if systemVolume.set(value) {
                show(SystemVolume.hint(for: value))
            } else {
                show("当前设备无法调节系统音量")
            }
        }
    }

    private func toggle() {
        engine.toggle()
        finished = false
        reveal(true)
        save()
    }

    private func save() {
        guard engine.duration > 0, video.episodes.indices.contains(index) else { return }
        library.save(video, index: index, time: cast.position ?? engine.webPosition, duration: engine.webDuration)
        lastSaved = Date()
    }

    private func tick(_ now: Date) {
        guard !closing else { return }
        engine.tick(showProgress: controls && panel == nil)
        if UIApplication.shared.isIdleTimerDisabled != engine.playing {
            UIApplication.shared.isIdleTimerDisabled = engine.playing
        }
        hints.expire(at: now)
        if engine.playing && controls && !engine.loading && preview == nil && scrubTime == nil && panel == nil && now >= hideAt {
            reveal(false)
        }
        if engine.failure != nil { locked = false }
        if cast.device == nil && now.timeIntervalSince(lastRemote) >= 1 {
            remote.update(video, index: index, engine: engine, account: api.account)
            lastRemote = now
        }
        if let stopAt, now >= stopAt {
            guard !cast.busy else { return }
            self.stopAt = nil
            if cast.device != nil && !cast.paused { cast.control() }
            engine.pause()
            save()
            reveal(true)
            return
        }
        if cast.device != nil {
            if cast.position != nil && !cast.paused && now.timeIntervalSince(lastSaved) >= 15 { save() }
            return
        }
        if engine.playing && now.timeIntervalSince(lastSaved) >= 15 { save() }
        let skip = library.skip(video)
        let remaining = engine.webDuration - engine.webPosition
        let inOutro = skip.enable && skip.outro_time < 0 && engine.playing && engine.duration > 0 &&
            engine.webDuration > abs(skip.outro_time) && remaining <= abs(skip.outro_time)
        if !finished && (engine.ended || inOutro) {
            finished = true
            let next = index + 1
            if !stopAfter && autoplay && video.episodes.indices.contains(next) {
                changeEpisode(next)
            } else {
                stopAfter = false
                engine.pause()
                save()
                reveal(true)
            }
        }
    }

    private func changeEpisode(_ number: Int) {
        guard video.episodes.indices.contains(number) else { return }
        switchTo(video, episode: number)
    }

    private func switchTo(_ source: Video, at start: Double = 0, episode: Int? = nil) {
        save()
        cast.disconnect(stop: true)
        engine.stop()
        if let episode { index = episode }
        finished = false
        resume = start
        target = source
        preview = nil
        hints.clear()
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

            }
            guard let account = api.account else { throw AppError.expired }
            let stream = try PlaybackURL(server: account.server).episode(video, at: index)
            let plan = await PlaybackPlan.make(url: stream, account: account, mode: mode)
            guard id == revision, !Task.isCancelled else { return }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            engine.autoPicture = background == .picture
            engine.rate.select(Float(speed))
            let skip = library.skip(video)
            let start = skip.enable ? max(skip.intro_time, resume) : resume
            engine.open(plan, at: start)
            if background == .pause && phase == .background { engine.pause() }
            reveal(true)
        } catch {
            guard id == revision, !Task.isCancelled else { return }
            engine.failure = error.localizedDescription
        }
    }
}

@MainActor
final class PlaybackHints: ObservableObject {
    static let boostText = "2× 倍速播放"
    @Published private(set) var text = ""
    private var clearAt = Date.distantPast
    private var showingBoost = false

    func show(_ message: String, now: Date = Date()) {
        showingBoost = false
        clearAt = now.addingTimeInterval(0.95)
        if text != message { text = message }
    }

    func hold(_ down: Bool, now: Date = Date()) {
        if down {
            showingBoost = true
            clearAt = now.addingTimeInterval(1.5)
            text = Self.boostText
        } else if showingBoost {
            clear()
        }
    }

    func expire(at now: Date) {
        if !text.isEmpty && now >= clearAt { clear() }
    }

    func clear() {
        showingBoost = false
        if !text.isEmpty { text = "" }
    }
}

private struct PlaybackFeedback: View {
    @ObservedObject var hints: PlaybackHints
    let loading: Bool

    var body: some View {
        ZStack {
            HintLabel(text: hints.text).fixedSize()
            if hints.text.isEmpty && loading { ProgressView().controlSize(.large) }
        }
    }
}

// Measure the boost label when the player appears. The first press only unhides it.
private struct HintLabel: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.textAlignment = .center
        label.backgroundColor = .black.withAlphaComponent(0.76)
        label.clipsToBounds = true
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let message = text.isEmpty ? PlaybackHints.boostText : text
        if label.text != message { label.text = message }
        label.isHidden = text.isEmpty
        label.layer.cornerRadius = label.intrinsicContentSize.height / 2 + 14
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: size.width + 44, height: size.height + 28)
    }
}

private struct SpeedAccessibility: ViewModifier {
    @ObservedObject var rate: PlaybackRate

    func body(content: Content) -> some View {
        content.accessibilityLabel("播放倍速")
            .accessibilityValue(PlaybackSpeed.label(Double(rate.effective)))
    }
}
