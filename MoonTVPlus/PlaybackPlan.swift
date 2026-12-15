import Foundation
import Network

// Serve only a single immutable playlist on a random loopback port. All media
// still comes from its original URL. Never forward arbitrary requests.
final class PlaylistServer {
    private let listener: NWListener
    private let route = "/\(UUID().uuidString).m3u8"
    private let queue = DispatchQueue(label: "MoonTVPlus.playlist")

    init(_ playlist: String) throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        listener = try NWListener(using: params, on: .any)
        let route = self.route
        let queue = self.queue
        let content = Data(playlist.utf8)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { connection.cancel() }
            Self.receive(connection, route: route, content: content, pending: Data())
        }
    }

    private static func receive(_ connection: NWConnection, route: String, content: Data, pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, done, error in
            guard let data, error == nil, pending.count + data.count <= 16384 else {
                connection.cancel()
                return
            }
            let buffer = pending + data
            let request = String(decoding: buffer, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                if done { connection.cancel() }
                else { receive(connection, route: route, content: content, pending: buffer) }
                return
            }
            let head = request.hasPrefix("HEAD \(route) HTTP/")
            guard head || request.hasPrefix("GET \(route) HTTP/") else { connection.cancel(); return }
            var response = Data(("HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\n" +
                "Cache-Control: no-store\r\nConnection: close\r\nContent-Length: \(content.count)\r\n\r\n").utf8)
            if !head { response.append(content) }
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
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
            return URL(string: "http://127.0.0.1:\(port)\(route)")!
        }
        throw CancellationError()
    }

    deinit { listener.cancel() }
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
        guard cookie == nil, let host = original.host?.lowercased(),
              !host.hasPrefix("127."), !["localhost", "::1", "[::1]", "0.0.0.0"].contains(host),
              original.user == nil, original.password == nil else { return nil }
        return original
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
                var cuts = list.candidates(deep: false)
                if mode == .deep {
                    let extra = list.candidates(deep: true).filter { !cuts.contains($0) }
                    // A maximum of four additional triplets; do not scan every segment.
                    let checks = Array((cuts + extra).prefix(4))
                    typealias ClipCheck = (Range<Int>, Bool?)
                    await withTaskGroup(of: ClipCheck.self) { group in
                        for range in checks {
                            group.addTask { (range, await list.confirm(range, session: session)) }
                        }
                        for await (range, confirmed) in group {
                            if confirmed == false { cuts.removeAll { $0 == range } }
                            if confirmed == true && !cuts.contains(range) { cuts.append(range) }
                        }
                    }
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

    func confirm(_ range: Range<Int>, session: URLSession) async -> Bool? {
        func probe(_ clip: Clip) async -> Double? {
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
        let previous = clips[range.lowerBound - 1]
        async let before = probe(previous)
        async let first = probe(clips[range.lowerBound])
        async let after = probe(clips[range.upperBound])
        guard case let (a?, b?, c?) = await (before, first, after) else { return nil }
        let expected = a + previous.duration
        if abs(c - expected) < 0.5 && abs(b - expected) > 2 { return true }
        if abs(b - expected) < 0.5 && abs(c - expected - clips[range].reduce(0.0, { $0 + $1.duration })) < 0.5 {
            return false
        }
        return nil
    }
}
