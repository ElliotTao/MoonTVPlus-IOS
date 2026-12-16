import SwiftUI

@MainActor
final class CastSession: ObservableObject {
    @Published private(set) var device: DLNARenderer?
    @Published private(set) var paused = false
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    @Published private(set) var position: Double?
    private var command: Task<Void, Never>?
    private var starting: DLNARenderer?
    private weak var player: PlaybackEngine?

    func start(on tv: DLNARenderer, engine: PlaybackEngine) {
        guard !busy, device == nil, let url = engine.castURL else { return }
        busy = true
        notice = nil
        command = Task {
            defer { if !Task.isCancelled { busy = false } }
            do {
                try await tv.send(.set(url))
                guard !Task.isCancelled, engine.castURL == url else { return }
                starting = tv
                try await tv.send(.play)
                guard !Task.isCancelled else { return }
                guard engine.castURL == url else { disconnect(stop: true); return }
                starting = nil
                let seconds = engine.webPosition
                engine.pause()
                if engine.pipActive { engine.togglePicture() }
                player = engine
                device = tv
                paused = false
                if seconds > 2 {
                    do { try await tv.send(.seek(seconds)) }
                    catch {
                        if !Task.isCancelled { notice = "电视未接受进度定位，可能从头开始播放。" }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let starting { _ = try? await starting.send(.stop) }
                guard !Task.isCancelled else { return }
                starting = nil
                notice = error.localizedDescription
            }
        }
    }

    func observePosition() async {
        guard let tv = device else { return }
        while !Task.isCancelled && device?.id == tv.id {
            do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
            if !busy, !paused { await readPosition(from: tv) }
        }
    }

    private func readPosition(from tv: DLNARenderer) async {
        guard let value = try? await tv.send(.position), !Task.isCancelled, device?.id == tv.id,
              value > 0, let player, value <= player.webDuration else { return }
        position = value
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
                    paused.toggle()
                    if paused { await readPosition(from: tv) }
                }
            } catch {
                if !Task.isCancelled { notice = "电视未响应，请重试或断开连接。" }
            }
        }
    }

    func disconnect(stop: Bool) {
        command?.cancel()
        command = nil
        if stop, let tv = device ?? starting { Task { _ = try? await tv.send(.stop) } }
        if !stop, let position { player?.seekFromOriginal(position) }
        player = nil
        position = nil
        starting = nil
        device = nil
        paused = false
        notice = nil
        busy = false
    }
}

struct CastPanel: View {
    @ObservedObject var cast: CastSession
    @ObservedObject var engine: PlaybackEngine
    @State private var search = UUID()
    @State private var searching = false
    @State private var devices = [DLNARenderer]()
    @State private var verified = Set<URL>()
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let tv = cast.device {
                    Label(tv.name, systemImage: "tv").font(.headline)
                    if let position = cast.position {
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
                Text("电视将直接播放原始片源，不应用本机去广告。请仅选择可信设备。")
                    .font(.footnote).foregroundStyle(.secondary)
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
            if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
        }
        .task(id: search) { await discover() }
    }

    private func discover() async {
        let id = search
        // Keep the previous rows in place but only allow devices confirmed on this network.
        verified.removeAll()
        searching = true
        error = nil
        defer {
            if search == id && !Task.isCancelled {
                devices.removeAll { !verified.contains($0.id) }
                searching = false
            }
        }
        do {
            let locations = try await DLNADiscovery.locations()
            try Task.checkCancellation()
            await withTaskGroup(of: DLNARenderer?.self) { group in
                for location in locations {
                    group.addTask { try? await DLNARenderer.load(location) }
                }
                for await item in group {
                    guard !Task.isCancelled, search == id else { group.cancelAll(); return }
                    guard let item else { continue }
                    if let index = devices.firstIndex(where: { $0.id == item.id }) {
                        devices[index] = item
                    } else { devices.append(item) }
                    verified.insert(item.id)
                }
            }
            guard !Task.isCancelled, search == id, verified.isEmpty else { return }
            error = "未找到可投屏设备。请确认已允许本地网络访问、电视和手机连接同一网络，并已开启 DLNA。"
        } catch {
            if !Task.isCancelled, search == id { self.error = error.localizedDescription }
        }
    }
}
