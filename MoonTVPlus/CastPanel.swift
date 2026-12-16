import OSLog
import SwiftUI

enum CastMode: Equatable {
    case filtered, original, fallback

    var label: String {
        switch self {
        case .filtered: return "已应用本机去广告"
        case .original: return "原始片源播放"
        case .fallback: return "已切换原始片源，本次投屏未去广告"
        }
    }

    static func attempts(filtered: Bool) -> [Self] {
        filtered ? [.filtered, .fallback] : [.original]
    }

    func televisionTime(_ original: Double, plan: PlaybackPlan) -> Double {
        self == .filtered ? plan.localTime(original) : original
    }

    func historyTime(_ television: Double, plan: PlaybackPlan) -> Double {
        self == .filtered ? plan.serverTime(television) : television
    }
}

struct CastStartup {
    enum Decision { case wait, ready, failed }

    static func decision(state: DLNARenderer.State, fetched: Bool, seconds: Double?,
                         elapsed: TimeInterval) -> Decision {
        if state == .failed { return .failed }
        if fetched && (state == .playing || state == .unknown) {
            if let seconds, seconds > 0 { return .ready }
            // Some renderers accept playback but do not implement position reporting.
            if seconds == nil && (state == .playing || elapsed >= 3) { return .ready }
        }
        if state == .stopped && elapsed >= 4 { return .failed }
        return elapsed >= 10 ? .failed : .wait
    }

    static func confirm(_ tv: DLNARenderer, server: PlaylistServer?) async throws {
        let started = ProcessInfo.processInfo.systemUptime
        while true {
            try await Task.sleep(nanoseconds: 650_000_000)
            var state: DLNARenderer.State
            do { state = try await tv.transportState() }
            catch is URLError { state = .unreachable }
            catch { state = .unknown }
            try Task.checkCancellation()
            var seconds: Double?
            if state == .playing || state == .unknown || state == .unreachable {
                do {
                    seconds = try await tv.send(.position)
                    if state == .unreachable { state = .unknown }
                } catch is URLError {
                    state = .unreachable
                } catch {
                    castLog.debug("Renderer does not report its position")
                }
            }
            try Task.checkCancellation()
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let fetched = server?.fetched ?? true
            switch decision(state: state, fetched: fetched, seconds: seconds, elapsed: elapsed) {
            case .ready: return
            case .wait: continue
            case .failed:
                castLog.error("Playback did not start: \(String(describing: state), privacy: .public), fetched=\(fetched)")
                throw AppError.message("电视未能开始播放，请检查片源格式或更换片源。")
            }
        }
    }
}

@MainActor
final class CastSession: ObservableObject {
    @Published private(set) var device: DLNARenderer?
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var mode: CastMode?
    // History is always stored in the original source's timeline.
    @Published private(set) var position: Double?
    var televisionPosition: Double? {
        guard let position, let plan = player?.castPlan, let mode else { return nil }
        return mode.televisionTime(position, plan: plan)
    }

    private var command: Task<Void, Never>?
    private var starting: DLNARenderer?
    private var server: PlaylistServer?
    private weak var player: PlaybackEngine?

    func start(on tv: DLNARenderer, engine: PlaybackEngine) {
        guard !busy, device == nil, let plan = engine.castPlan, let original = plan.castURL,
              let host = tv.endpoint.host else { return }
        busy = true
        notice = nil
        command = Task {
            defer { if !Task.isCancelled { busy = false } }
            let lan: WiFiLAN
            do {
                lan = try await WiFiLAN.current()
                guard lan.contains(host) else { throw DiscoveryIssue.unavailable }
            } catch {
                if !Task.isCancelled { notice = error.localizedDescription }
                return
            }
            guard !Task.isCancelled, engine.castURL == original else { return }
            let playlist = await plan.playlistForCasting()
            guard !Task.isCancelled, engine.castURL == original else { return }
            let resumeOnFailure = engine.playing
            let seconds = engine.webPosition
            engine.pause()
            if engine.pipActive { engine.togglePicture() }
            for attempt in CastMode.attempts(filtered: playlist != nil) {
                do {
                    try Task.checkCancellation()
                    let url: URL
                    if attempt == .filtered, let playlist {
                        let service = try PlaylistServer(playlist, audience: .television(lan, host))
                        server = service
                        url = try await service.start()
                    } else { url = original }
                    try Task.checkCancellation()
                    try await tv.send(.set(url))
                    try Task.checkCancellation()
                    starting = tv
                    try await tv.send(.play)
                    try await CastStartup.confirm(tv, server: server)
                    guard !Task.isCancelled else { return }
                    guard engine.castURL == original else { disconnect(stop: true); return }
                    starting = nil
                    if engine.playing { engine.pause() }
                    player = engine
                    mode = attempt
                    position = seconds
                    paused = false
                    device = tv
                    TVHistory().remember(tv)
                    let seek = attempt.televisionTime(seconds, plan: plan)
                    if seek > 2 {
                        do { try await tv.send(.seek(seek)) }
                        catch {
                            if !Task.isCancelled { notice = "电视未接受进度定位，可能从头开始播放。" }
                        }
                    }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    castLog.error("Cast \(String(describing: attempt), privacy: .public) failed: \((error as NSError).code)")
                    server?.stop()
                    server = nil
                    if let starting { _ = try? await starting.send(.stop) }
                    guard !Task.isCancelled else { return }
                    starting = nil
                    guard engine.castURL == original else { return }
                    if attempt == .filtered { continue }
                    notice = error.localizedDescription
                    if resumeOnFailure && !engine.playing { engine.toggle() }
                    return
                }
            }
        }
    }

    func observePosition() async {
        guard let tv = device else { return }
        while !Task.isCancelled && device?.id == tv.id {
            if !busy, !paused { await readPosition(from: tv) }
            do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
        }
    }

    private func readPosition(from tv: DLNARenderer) async {
        guard let value = try? await tv.send(.position), !Task.isCancelled, device?.id == tv.id,
              let player, let plan = player.castPlan, let mode else { return }
        let original = mode.historyTime(value, plan: plan)
        guard original > 0, original <= player.webDuration + 1 else { return }
        position = min(original, player.webDuration)
    }

    func control(stop: Bool = false) {
        guard !busy, let tv = device else { return }
        busy = true
        notice = nil
        command = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                let action: DLNARenderer.Command = stop ? .stop : (paused ? .play : .pause)
                if stop { await readPosition(from: tv) }
                try await tv.send(action)
                guard !Task.isCancelled else { return }
                if stop {
                    disconnect(stop: false)
                } else {
                    if !paused { await readPosition(from: tv) }
                    guard !Task.isCancelled else { return }
                    paused.toggle()
                }
            } catch {
                if !Task.isCancelled { notice = "电视未响应，请重试或断开连接。" }
            }
        }
    }

    func disconnect(stop: Bool) {
        command?.cancel()
        command = nil
        server?.stop()
        server = nil
        if stop, let tv = device ?? starting { Task { _ = try? await tv.send(.stop) } }
        if !stop, let position { player?.seekFromOriginal(position) }
        player = nil
        position = nil
        mode = nil
        starting = nil
        device = nil
        paused = false
        notice = nil
        busy = false
    }
}

struct CastPanel: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @ObservedObject var cast: CastSession
    @ObservedObject var engine: PlaybackEngine
    @State private var search = UUID()
    @State private var searching = false
    @State private var devices = [DLNARenderer]()
    @State private var verified = Set<URL>()
    @State private var issue: DiscoveryIssue?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let tv = cast.device {
                    Label(tv.name, systemImage: "tv").font(.headline)
                    if let mode = cast.mode {
                        Text(mode.label).font(.subheadline)
                            .foregroundStyle(mode == .fallback ? Color.orange : Color.secondary)
                    }
                    if let position = cast.televisionPosition {
                        Text("电视播放进度  \(playbackClock(position))").font(.subheadline.monospacedDigit())
                    }
                    HStack {
                        Button { cast.control() } label: {
                            Label(cast.paused ? "继续" : "暂停", systemImage: cast.paused ? "play.fill" : "pause.fill")
                                .pill(true)
                        }
                        Button { cast.control(stop: true) } label: {
                            Label("结束投屏", systemImage: "stop.fill").pill(false)
                        }
                    }.disabled(cast.busy)
                    if cast.notice != nil {
                        Button("仅断开连接") { cast.disconnect(stop: false) }.foregroundStyle(Color.moonText)
                    }
                } else if engine.castURL == nil {
                    Text(engine.loading ? "正在准备视频地址…" : "当前视频没有可供电视直接播放的地址。")
                        .foregroundStyle(.secondary)
                } else {
                    discovery.disabled(cast.busy)
                }
                if cast.busy { ProgressView(cast.device == nil ? "正在连接电视…" : "正在发送指令…") }
                if let notice = cast.notice { Text(notice).font(.footnote).foregroundStyle(.orange) }
                if cast.device == nil {
                    Text("请仅选择可信电视。检测到广告时会优先发送过滤后的播放列表，视频由电视直接加载。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if cast.mode == .filtered {
                    Text("如果锁屏后电视无法重新加载播放列表，请将手机上的播放器切回前台。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
    }

    private var discovery: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("同一 Wi-Fi 下的 DLNA 设备").font(.subheadline.weight(.medium))
                Spacer()
                if searching && !cast.busy && !devices.isEmpty { ProgressView() }
                Button { search = UUID() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                }.accessibilityLabel("重新搜索电视")
            }
            if searching && !cast.busy && devices.isEmpty {
                ForEach(0..<3, id: \.self) { _ in
                    HStack(spacing: 12) {
                        SkeletonView().frame(width: 26, height: 20)
                        VStack(alignment: .leading, spacing: 6) {
                            SkeletonView().frame(height: 16).padding(.trailing, 36)
                            SkeletonView().frame(height: 12).padding(.trailing, 86)
                        }
                    }.padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            ForEach(devices) { tv in
                Button { cast.start(on: tv, engine: engine) } label: {
                    HStack {
                        Image(systemName: "tv").foregroundStyle(Color.moonText)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(tv.name).font(.headline).lineLimit(2)
                            Text(tv.endpoint.host ?? "").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                    }.padding(12).background(Color.panel, in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(!verified.contains(tv.id))
            }
            if let issue {
                Text(issue.localizedDescription).font(.footnote).foregroundStyle(.secondary)
                if issue == .denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Button("前往设置") { openURL(settings) }.foregroundStyle(Color.moonText)
                }
            }
        }
        .task(id: phase == .active && !cast.busy ? search : nil) {
            guard phase == .active, !cast.busy else { return }
            await discover()
        }
    }

    private func discover() async {
        let id = search
        // Keep the previous rows in place but only allow devices confirmed on this network.
        verified.removeAll()
        searching = true
        issue = nil
        defer {
            if search == id && !Task.isCancelled {
                devices.removeAll { !verified.contains($0.id) }
                searching = false
            }
        }
        do {
            try await DLNADiscovery.search { tv in
                guard !Task.isCancelled, search == id else { return }
                if let index = devices.firstIndex(where: { $0.id == tv.id }) {
                    devices[index] = tv
                } else { devices.append(tv) }
                verified.insert(tv.id)
            }
        } catch {
            guard !Task.isCancelled, search == id, verified.isEmpty else { return }
            castLog.error("Discovery failed: \(String(describing: error), privacy: .private)")
            issue = error as? DiscoveryIssue ?? .unavailable
        }
    }
}
