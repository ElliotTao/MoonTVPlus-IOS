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
    @StateObject private var engine = PlaybackEngine()
    @StateObject private var remote = PlaybackRemote()
    @State private var video: Video
    @State private var index: Int
    @State private var target: Video
    @State private var choices: [Video]
    @State private var choicesID = UUID()
    @State private var refreshError: String?
    @State private var revision = UUID()
    @State private var resume: Double
    @State private var controls = true
    @State private var hideAt = Date.distantFuture
    @State private var hint = ""
    @State private var clearAt = Date.distantPast
    @State private var preview: Double?
    @State private var origin = 0.0
    @State private var brightness: CGFloat?
    @State private var wasPortrait: Bool?
    @State private var locked = false
    @State private var unlockVisible = false
    @State private var interrupted = false
    @State private var panel: Panel?
    @State private var stopAt: Date?
    @State private var stopAfter = false
    @State private var finished = false
    @State private var lastSaved = Date()
    @State private var lastRemote = Date.distantPast
    @State private var backwards = false
    @State private var closing = false
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    enum Panel: String, Identifiable {
        case sources = "换源", episodes = "选集", skip = "片头片尾"
        var id: String { rawValue }

        func drawerWidth(in size: CGSize) -> CGFloat? {
            guard self != .skip, size.width > size.height else { return nil }
            return size.width * 0.4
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
            .task {
                if choices.count <= 1 { await refreshSources() }
            }
            .onReceive(timer, perform: tick)
            .onChange(of: phase) { value in
                if value != .active { engine.boosting = false }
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
                    if interrupted && AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume) && !engine.playing {
                        try? AVAudioSession.sharedInstance().setActive(true)
                        engine.toggle()
                    }
                    interrupted = false
                }
            }
            .onAppear {
                brightness = UIScreen.main.brightness
                wasPortrait = scene?.interfaceOrientation.isPortrait
                remote.start(engine: engine, move: { changeEpisode(index + $0) }, save: save)
                reveal(true)
            }
            .onDisappear {
                save()
                remote.stop()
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
    }

    private var playerWithPanels: some View {
        GeometryReader { geometry in
            let safe = geometry.safeAreaInsets
            let size = CGSize(width: geometry.size.width + safe.leading + safe.trailing,
                              height: geometry.size.height + safe.top + safe.bottom)
            let width = panel?.drawerWidth(in: size)
            // Keep one selection across rotation, with only one presentation active.
            let sheet = Binding<Panel?>(
                get: { panel?.drawerWidth(in: size) == nil ? panel : nil },
                set: { if panel?.drawerWidth(in: size) == nil { panel = $0 } }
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
                            panelView(panel)
                                .padding(.trailing, safe.trailing)
                                .padding(.top, safe.top).padding(.bottom, safe.bottom)
                                .frame(width: width)
                                .background(Color.canvas)
                                .accessibilityAction(.escape) { self.panel = nil }
                                .transition(.move(edge: .trailing))
                                .zIndex(1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(width != nil)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: width != nil)
                }
                .sheet(item: sheet) { item in
                    panelView(item)
                        .presentationDetents([.medium, .large])
                        .preferredColorScheme(theme.scheme)
                }
        }
    }

    private var screen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            surface.ignoresSafeArea()
            if locked {
                Color.clear.contentShape(Rectangle()).onTapGesture { unlockVisible.toggle() }
            } else {
                PlaybackGestures(pinch: { engine.aspect = $0 ? "铺满屏幕" : "原始比例" },
                                 tap: { reveal(!controls) }, doubleTap: doubleTap, hold: pressing, drag: drag)
                    .padding(.top, controls || engine.failure != nil ? 58 : 0)
                    .padding(.bottom, controls ? 104 : 0)
            }
            if engine.loading && hint.isEmpty && engine.failure == nil {
                ProgressView().controlSize(.large).allowsHitTesting(false)
            }
            if !locked && (controls || engine.failure != nil) {
                VStack(spacing: 0) {
                    top
                    Spacer()
                    if let message = engine.failure {
                        RetryView(message: message) { switchTo(target, at: resume) }
                        HStack(spacing: 30) {
                            Button("换源") { panel = .sources }
                            Button(engine.compatible ? "默认播放" : "兼容播放") { changeMode() }
                        }
                        Spacer()
                    } else { bottom }
                }.zIndex(1)
            }
            if (locked && unlockVisible) || (!locked && controls && engine.failure == nil) {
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
            if engine.boosting || !hint.isEmpty {
                Text(engine.boosting ? "2× 倍速播放" : hint).font(.headline.monospacedDigit())
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .background(.black.opacity(0.76), in: Capsule()).allowsHitTesting(false)
            }
        }
    }

    private var surface: some View {
        let ratio: CGFloat? = engine.aspect == "16:9" ? 16.0/9 : engine.aspect == "4:3" ? 4.0/3 : nil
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
        HStack(spacing: 6) {
            Button { closing = true; save(); engine.pause(); dismiss() } label: {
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
            if engine.canPicture {
                Button { engine.togglePicture() } label: { icon("pip.enter") }.accessibilityLabel("画中画")
            }
            Menu { options } label: { icon("ellipsis.circle") }.accessibilityLabel("更多")
        }
        .padding(.horizontal, 8).padding(.bottom, 12)
        .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    @ViewBuilder private var options: some View {
        Toggle("自动连播", isOn: $autoplay)
        Button("片头片尾") { panel = .skip }
        Picker("画面比例", selection: $engine.aspect) {
            ForEach(["原始比例","铺满屏幕","16:9","4:3"], id: \.self) { Text($0).tag($0) }
        }.pickerStyle(.menu)
        Menu("定时关闭") {
            Button("关闭定时") { stopAfter = false; stopAt = nil }
            ForEach([15,30,60,90], id: \.self) { minutes in
                Button("\(minutes) 分钟") {
                    stopAt = Date().addingTimeInterval(Double(minutes * 60))
                    stopAfter = false
                    show("\(minutes) 分钟后暂停")
                }
            }
            Button("本集结束") { stopAfter = true; stopAt = nil; show("本集结束后暂停") }
        }
        if engine.audioNames.count > 1 {
            Menu("音轨") {
                ForEach(engine.audioNames.indices, id: \.self) { i in
                    Button(engine.audioNames[i]) { engine.select(.audio, index: i) }
                }
            }
        }
        if !engine.subtitleNames.isEmpty {
            Menu("字幕") {
                Button("关闭字幕") { engine.select(.subtitle, index: -1) }
                ForEach(engine.subtitleNames.indices, id: \.self) { i in
                    Button(engine.subtitleNames[i]) { engine.select(.subtitle, index: i) }
                }
            }
        }
        Menu("本机去广告") {
            ForEach(FilterMode.allCases, id: \.self) { option in
                Button { mode = option; switchTo(video, at: engine.webPosition) } label: {
                    if mode == option { Label(option.rawValue, systemImage: "checkmark") }
                    else { Text(option.rawValue) }
                }
            }
        }
        Button(engine.compatible ? "切换默认播放" : "切换兼容播放") { changeMode() }
    }

    private var bottom: some View {
        VStack(spacing: 0) {
            HStack {
                Text(clock(preview ?? engine.position))
                ZStack {
                    ProgressView(value: min(1, engine.buffered / max(1, engine.duration))).tint(.white.opacity(0.45))
                    Slider(value: Binding(get: { min(preview ?? engine.position, max(1, engine.duration)) },
                                          set: { preview = $0 }), in: 0...max(1, engine.duration)) { editing in
                        if !editing { commit() }
                    }.disabled(engine.duration <= 0).accessibilityLabel("播放进度")
                }
                Text(clock(engine.duration))
            }.font(.caption.monospacedDigit())
            HStack(spacing: 0) {
                Button { changeEpisode(index - 1) } label: { icon("backward.end") }
                    .disabled(index == 0).opacity(index == 0 ? 0.35 : 1).accessibilityLabel("上一集")
                Button { toggle() } label: { icon(engine.playing ? "pause" : "play") }
                    .accessibilityLabel(engine.playing ? "暂停" : "播放")
                Button { changeEpisode(index + 1) } label: { icon("forward.end") }
                    .disabled(index + 1 >= video.episodes.count).opacity(index + 1 < video.episodes.count ? 1 : 0.35).accessibilityLabel("下一集")
                Spacer(minLength: 0)
                Menu {
                    ForEach([0.5,0.75,1,1.25,1.5,1.75,2,2.5,3], id: \.self) { rate in
                        Button(String(format: "%g×", rate)) { speed = rate; engine.speed = Float(rate); reveal(true) }
                    }
                } label: { Text(String(format: "%g×", Double(engine.effectiveSpeed))).frame(minWidth: 44, minHeight: 44) }
                Button("选集") { panel = .episodes }.frame(minWidth: 44, minHeight: 44)
                Button("换源") { panel = .sources }.frame(minWidth: 44, minHeight: 44)
                Button {
                    guard let scene else { return }
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: scene.interfaceOrientation.isPortrait ? .landscape : .portrait)) { _ in
                        show("请旋转设备或退出分屏")
                    }
                } label: { icon("rotate.right") }.accessibilityLabel("切换横竖屏")
            }.font(.subheadline)
        }
        .padding(.horizontal, 10).padding(.top, 12)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false))
    }

    @ViewBuilder private func panelView(_ panel: Panel) -> some View {
        if panel == .skip {
            SkipEditor(settings: library.skip(video), position: engine.webPosition, duration: engine.webDuration) {
                library.saveSkip(video, settings: $0)
            }
        } else {
            NavigationStack {
                ScrollViewReader { proxy in
                    ScrollView {
                        if let refreshError { Text(refreshError).font(.footnote).foregroundStyle(.secondary).padding() }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                            if panel == .sources {
                                ForEach(choices) { choice in
                                    Button { self.panel = nil; switchTo(choice, at: engine.webPosition) } label: {
                                        panelLabel(choice.sourceName, selected: choice.id == video.id)
                                    }
                                }
                            } else {
                                ForEach(video.episodes.indices, id: \.self) { offset in
                                    let number = backwards ? video.episodes.count - offset - 1 : offset
                                    Button { self.panel = nil; changeEpisode(number) } label: {
                                        panelLabel(video.episodeName(number), selected: index == number)
                                    }.id(number)
                                }
                            }
                        }.buttonStyle(.plain).padding(12)
                    }
                    .refreshable {
                        if panel == .sources { await refreshSources(reportErrors: true) }
                        else { await refreshEpisodes() }
                    }
                    .onAppear { if panel == .episodes { proxy.scrollTo(index, anchor: .center) } }
                }
                .background(Color.canvas.ignoresSafeArea())
                .navigationTitle(panel.rawValue).navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { self.panel = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        if panel == .episodes { Button(backwards ? "倒序" : "正序") { backwards.toggle() } }
                    }
                }
            }
            .tint(.moon)
        }
    }

    private func panelLabel(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.center)
            .foregroundStyle(selected ? Color.onMoon : Color.primary)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? Color.moon : Color.panel, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func refreshSources(reportErrors: Bool = false) async {
        let id = UUID()
        choicesID = id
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
    }

    private func clock(_ value: Double) -> String {
        let s = Int(max(0, min(value, 3599999)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func reveal(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.18)) { controls = visible }
        hideAt = Date().addingTimeInterval(3)
    }

    private func show(_ text: String) {
        hint = text
        clearAt = Date().addingTimeInterval(0.95)
        hideAt = Date().addingTimeInterval(3)
    }

    private func doubleTap(_ x: CGFloat) {
        if x > 0.4 && x < 0.6 { toggle(); return }
        guard engine.duration > 0 else { return }
        engine.seek(engine.position + (x < 0.5 ? -10 : 10))
        save()
        show((x < 0.5 ? "−10 秒   " : "+10 秒   ") + clock(engine.position))
    }

    private func pressing(_ down: Bool) {
        hint = ""
        engine.boosting = down && engine.playing
    }

    private func commit() {
        if let preview { engine.seek(preview); save() }
        preview = nil
        reveal(true)
    }

    private func drag(_ action: PlaybackGestures.Action, _ delta: CGFloat, _ state: UIGestureRecognizer.State) {
        if state == .cancelled || state == .failed { preview = nil; return }
        switch action {
        case .seek:
            guard engine.duration > 0 else { return }
            if state == .began { origin = engine.position }
            let value = min(engine.duration, max(0, origin + Double(min(1, max(-1, delta))) * min(engine.duration, 180)))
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

    private func toggle() {
        engine.toggle()
        finished = false
        reveal(true)
        save()
    }

    private func save() {
        guard engine.duration > 0, video.episodes.indices.contains(index) else { return }
        library.save(video, index: index, time: engine.webPosition, duration: engine.webDuration)
        lastSaved = Date()
    }

    private func tick(_ now: Date) {
        guard !closing else { return }
        engine.tick()
        UIApplication.shared.isIdleTimerDisabled = engine.playing
        if !hint.isEmpty && now >= clearAt { hint = "" }
        if engine.playing && controls && !engine.loading && preview == nil && panel == nil && now >= hideAt { reveal(false) }
        if engine.failure != nil { locked = false }
        if now.timeIntervalSince(lastRemote) >= 1 {
            remote.update(video, index: index, engine: engine, account: api.account)
            lastRemote = now
        }
        if let stopAt, now >= stopAt {
            self.stopAt = nil
            engine.pause()
            save()
            reveal(true)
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

    private func changeMode() {
        engine.compatible.toggle()
        switchTo(target, at: engine.duration > 0 ? engine.webPosition : resume)
    }

    private func changeEpisode(_ number: Int) {
        guard video.episodes.indices.contains(number) else { return }
        switchTo(video, episode: number)
    }

    private func switchTo(_ source: Video, at start: Double = 0, episode: Int? = nil) {
        save()
        engine.stop()
        if let episode { index = episode }
        finished = false
        resume = start
        target = source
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

            }
            guard let account = api.account, video.episodes.indices.contains(index) else { throw AppError.expired }
            let resolver = PlaybackURL(server: account.server, proxyToken: account.proxyToken)
            let url = try resolver.resolve(video.episodes[index], source: video.source, proxyMode: video.proxyMode)
            let plan = await PlaybackPlan.make(url: url, account: account, mode: mode)
            guard id == revision, !Task.isCancelled else { return }
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playback, mode: .moviePlayback)
            try audio.setActive(true)
            engine.autoPicture = background == .picture
            engine.speed = Float(speed)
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
