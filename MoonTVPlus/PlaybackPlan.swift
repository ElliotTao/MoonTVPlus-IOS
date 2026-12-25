import Foundation
import Network

// Local playback and casting use separate listeners, each serving one immutable
// playlist. Neither listener fetches segments or forwards arbitrary requests.
final class PlaylistServer {
    enum Audience {
        case phone
        case television(WiFiLAN, String)

        func accepts(_ peer: NWEndpoint) -> Bool {
            guard case .television(_, let tv) = self else { return true }
            guard case .hostPort(let host, _) = peer, let expected = IPv4Address(tv) else { return false }
            switch host {
            case .ipv4(let ip): return ip.rawValue == expected.rawValue
            case .ipv6(let ip): return ip.asIPv4?.rawValue == expected.rawValue
            default: return false
            }
        }
    }

    let playlist: String
    private let host: String
    private let listener: NWListener
    private let route = "/\(UUID().uuidString).m3u8"
    private let queue = DispatchQueue(label: "MoonTVPlus.playlist")

    private var delivered = false
    var fetched: Bool { queue.sync { delivered } }

    init(_ playlist: String, audience: Audience = .phone) throws {
        self.playlist = playlist
        let params = NWParameters.tcp
        switch audience {
        case .phone:
            host = "127.0.0.1"
            params.requiredInterfaceType = .loopback
        case .television(let lan, let tv):
            guard lan.contains(tv) else { throw DiscoveryIssue.unavailable }
            host = lan.host
            params.requiredInterfaceType = .wifi
            params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(lan.host), port: .any)
        }
        listener = try NWListener(using: params, on: .any)
        let queue = self.queue
        let content = Data(playlist.utf8)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, audience.accepts(connection.endpoint) else { connection.cancel(); return }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { connection.cancel() }
            self.receive(connection, content: content, pending: Data())
        }
    }

    private func receive(_ connection: NWConnection, content: Data, pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, let data, error == nil, pending.count + data.count <= 16384 else {
                connection.cancel()
                return
            }
            let buffer = pending + data
            let request = String(decoding: buffer, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if done { connection.cancel() }
                else { self.receive(connection, content: content, pending: buffer) }
                return
            }
            let head = request.hasPrefix("HEAD \(self.route) HTTP/")
            guard head || request.hasPrefix("GET \(self.route) HTTP/") else { connection.cancel(); return }
            var response = Data(("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\n" +
                "Cache-Control: no-store\r\nConnection: close\r\nContent-Length: \(content.count)\r\n\r\n").utf8)
            if !head { response.append(content) }
            connection.send(content: response, completion: .contentProcessed { [weak self] error in
                if !head && error == nil { self?.delivered = true }
                connection.cancel()
            })
        }
    }

    func start() async throws -> URL {
        // A port can be present but still zero while the listener is starting.
        let ports = AsyncThrowingStream<UInt16, Error> { [listener, queue] stream in
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    guard let port = listener?.port?.rawValue, port > 0 else {
                        stream.finish(throwing: URLError(.cannotConnectToHost))
                        return
                    }
                    stream.yield(port)
                    stream.finish()
                case .failed(let error): stream.finish(throwing: error)
                case .cancelled: stream.finish(throwing: CancellationError())
                default: break
                }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { stream.finish(throwing: URLError(.timedOut)) }
        }
        for try await port in ports {
            try Task.checkCancellation()
            return URL(string: "http://\(host):\(port)\(route)")!
        }
        throw CancellationError()
    }

    func stop() { listener.cancel() }
    deinit { stop() }
}

struct PlaybackPlan {
    let original: URL
    let cookie: HTTPCookie?
    var filtered: URL?
    var server: PlaylistServer?
    var removed = 0.0
    var cuts: [Range<Double>] = []

    struct Attempt: Equatable {
        let native: Bool
        let filtered: Bool
    }

    func attempts(autoPicture: Bool) -> [Attempt] {
        // Prefer an AVPlayerLayer for automatic PiP, but keep the filtered timeline on fallback.
        let formats = ["m3u8", "m3u", "mp4", "m4v", "mov"]
        let nativeSource = original.scheme?.lowercased() == "https" &&
            (formats.contains(original.pathExtension.lowercased()) || mayBePlaylist)
        var result = [Attempt]()
        for useFilter in filtered == nil ? [false] : [true, false] {
            let nativeFirst = autoPicture && (useFilter || nativeSource)
            let order = cookie != nil ? [true] : [nativeFirst, !nativeFirst]
            result += order.map { Attempt(native: $0, filtered: useFilter) }
        }
        return result
    }

    var castURL: URL? {
        guard cookie == nil, Self.shareable(original) else { return nil }
        return original
    }

    private static func shareable(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !host.isEmpty,
              !host.hasPrefix("127."), !["localhost", "::1", "[::1]", "0.0.0.0"].contains(host),
              url.user == nil, url.password == nil else { return false }
        return true
    }

    // Validate each segment off the main actor before sharing the list with a TV.
    func playlistForCasting() async -> String? {
        guard castURL != nil, let playlist = server?.playlist, !cuts.isEmpty else { return nil }
        var hasSegment = false
        for line in playlist.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            guard !Task.isCancelled, let url = URL(string: String(line)), Self.shareable(url) else { return nil }
            hasSegment = true
        }
        return hasSegment ? playlist : nil
    }

    func localTime(_ original: Double) -> Double {
        max(0, original - cuts.reduce(0) { $0 + max(0, min(original, $1.upperBound) - $1.lowerBound) })
    }

    func serverTime(_ local: Double) -> Double {
        guard local > 0 else { return 0 }
        return cuts.reduce(local) { value, cut in
            value >= cut.lowerBound - 0.0001 ? value + cut.upperBound - cut.lowerBound : value
        }
    }

    init(url: URL, account: Account) {
        original = url
        let api = account.server.appendingPathComponent("api").path + "/"
        // Private libraries can return a site-relative playback API instead of a CDN URL.
        if url.scheme == "https", PlaybackURL(server: account.server).isSite(url),
           url.path.hasPrefix(api) || url.path.hasPrefix("/api/") {
            cookie = HTTPCookie(properties: [.name: "auth", .value: account.token, .originURL: account.server,
                                             .path: url.path, .secure: "TRUE"])
        } else { cookie = nil }
    }

    var mayBePlaylist: Bool {
        let path = original.path.lowercased()
        if path.hasSuffix(".m3u8") || path.hasSuffix(".m3u") || path.hasSuffix("/m3u8") || path.contains("/m3u8/") {
            return true
        }
        // Direct HLS URLs can be signed endpoints with no filename. Avoid probing
        // private library redirects or known progressive downloads.
        let files = ["mp4", "m4v", "mov", "flv", "webm", "mkv", "avi", "ts", "m2ts", "mpg", "mpeg", "wmv"]
        return cookie == nil && !files.contains(original.pathExtension.lowercased())
    }

    static func make(url: URL, account: Account, mode: FilterMode) async -> PlaybackPlan {
        var result = PlaybackPlan(url: url, account: account)
        guard mode != .standard, result.mayBePlaylist else { return result }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": PlaybackURL.userAgent]
        config.timeoutIntervalForResource = 6
        config.urlCache = nil
        if let cookie = result.cookie { config.httpCookieStorage?.setCookie(cookie) }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            var next = url
            var seen = Set<URL>()
            for _ in 0..<4 {
                guard seen.insert(next).inserted else { break }
                let (bytes, response) = try await session.bytes(from: next)
                guard let base = response.url, (response as? HTTPURLResponse)?.statusCode == 200 else { break }
                var data = Data()
                for try await byte in bytes {
                    if data.count >= 2_097_152 { return result }
                    data.append(byte)
                    if data.count == 64 {
                        let prefix = String(decoding: data, as: UTF8.self).trimmed
                        guard prefix.hasPrefix("#EXTM3U") else { return result }
                    }
                }
                let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                    .map { String($0).trimmed }.filter { !$0.isEmpty }
                if let child = HLSFilter.variant(lines, base: base) { next = child; continue }
                guard let list = HLSFilter(lines, base: base) else { break }
                let cuts = await list.removalRanges(mode: mode) { range in
                    await list.confirm(range, session: session)
                }
                guard let filtered = list.render(removing: cuts) else { break }
                let server = try PlaylistServer(filtered.text)
                result.filtered = try await server.start()
                result.server = server
                result.removed = filtered.seconds
                result.cuts = filtered.cuts
                break
            }
        } catch { return result }
        return result
    }
}

extension HLSFilter {
    enum PTSConfirmation: Equatable {
        case advertisement(Range<Int>)
        case continuous
        case uncertain
    }

    func removalRanges(mode: FilterMode,
                       confirm: @escaping @Sendable (Range<Int>) async -> PTSConfirmation) async -> [Range<Int>] {
        guard mode != .standard else { return [] }
        // The probe budget limits network requests, never the number of playlist matches.
        let matches = candidates(deep: false)
        var cuts = Set(matches)
        let extra = candidates(deep: true).filter { !cuts.contains($0) }
        let checks = mode == .deep ? matches + extra : extra
        await withTaskGroup(of: (Range<Int>, PTSConfirmation).self) { group in
            for range in checks.prefix(4) {
                group.addTask { (range, await confirm(range)) }
            }
            for await (range, result) in group {
                switch result {
                case .advertisement(let confirmed):
                    cuts.remove(range)
                    cuts.insert(confirmed)
                case .continuous:
                    cuts.remove(range)
                case .uncertain:
                    break
                }
            }
        }
        return cuts.sorted { $0.lowerBound < $1.lowerBound }
    }

    // Video PES header in a TS payload-unit-start packet. The 33-bit clock
    // uses 90 kHz ticks, split by three marker bits.
    static func videoPTS(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 188 else { return nil }
        for i in stride(from: 0, through: bytes.count - 188, by: 188) {
            guard bytes[i] == 0x47, bytes[i+1] & 0x40 != 0, bytes[i+3] & 0x10 != 0 else { continue }
            let p = i + 4 + (bytes[i+3] & 0x20 == 0 ? 0 : Int(bytes[i+4]) + 1)
            guard p + 14 <= i + 188, bytes[p] == 0, bytes[p+1] == 0, bytes[p+2] == 1,
                  bytes[p+3] & 0xf0 == 0xe0, bytes[p+7] & 0x80 != 0, bytes[p+8] >= 5 else { continue }
            let high = Int(bytes[p+9] & 14) << 29
            let mid = (Int(bytes[p+10]) << 22) | (Int(bytes[p+11] & 254) << 14)
            let low = (Int(bytes[p+12]) << 7) | Int(bytes[p+13] >> 1)
            return Double(high | mid | low) / 90000
        }
        return nil
    }

    func confirm(_ range: Range<Int>, session: URLSession) async -> PTSConfirmation {
        let probe: @Sendable (Clip) async -> Double? = { clip in
            var request = URLRequest(url: clip.url, timeoutInterval: 3)
            request.setValue("bytes=0-16383", forHTTPHeaderField: "Range")
            guard let (stream, response) = try? await session.bytes(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 206 else { return nil }
            var buffer = [UInt8]()
            do {
                for try await byte in stream {
                    buffer.append(byte)
                    if buffer.count >= 16384 { break }
                }
            } catch { return nil }
            return Self.videoPTS(buffer)
        }
        guard range.lowerBound > 0, range.upperBound < clips.count else { return .uncertain }
        let previous = clips[range.lowerBound - 1]
        async let before = probe(previous)
        async let first = probe(clips[range.lowerBound])
        let (beforePTS, firstPTS) = await (before, first)
        guard let beforePTS, let firstPTS else { return .uncertain }
        let expected = beforePTS + previous.duration
        if abs(firstPTS - expected) <= 0.5 {
            let afterPTS = await probe(clips[range.upperBound])
            return classify(range, beforePTS: beforePTS, firstPTS: firstPTS,
                            followingPTS: [afterPTS])
        }
        guard abs(firstPTS - expected) > 2 else { return .uncertain }

        let lastIndex = min(clips.count - 1, range.upperBound + 6)
        var followingPTS = [Double?]()
        for index in range.upperBound...lastIndex {
            followingPTS.append(await probe(clips[index]))
            let confirmation = classify(range, beforePTS: beforePTS, firstPTS: firstPTS,
                                        followingPTS: followingPTS)
            if case .advertisement = confirmation { return confirmation }
        }
        return .uncertain
    }

    func classify(_ range: Range<Int>, beforePTS: Double?, firstPTS: Double?,
                  followingPTS: [Double?]) -> PTSConfirmation {
        guard range.lowerBound > 0, range.upperBound < clips.count,
              let beforePTS, let firstPTS else { return .uncertain }
        let expected = beforePTS + clips[range.lowerBound - 1].duration
        if abs(firstPTS - expected) <= 0.5 {
            guard let firstFollowing = followingPTS.first, let afterPTS = firstFollowing else { return .uncertain }
            let duration = clips[range].reduce(0.0) { $0 + $1.duration }
            return abs(afterPTS - expected - duration) <= 0.5 ? .continuous : .uncertain
        }
        guard abs(firstPTS - expected) > 2 else { return .uncertain }

        for (offset, pts) in followingPTS.enumerated() {
            guard let pts else { continue }
            if abs(pts - expected) <= 0.5 {
                return .advertisement(range.lowerBound..<(range.upperBound + offset))
            }
        }
        return .uncertain
    }
}
