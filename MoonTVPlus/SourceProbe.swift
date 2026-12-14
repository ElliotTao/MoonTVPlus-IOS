import Foundation
import AVFoundation

struct SourceProbe {
    var quality: String?
    var speed: String?
    var latency: String?
    var bitrate: String?
    var summary: String {
        let values = [quality, speed, latency].compactMap { $0 }
        return values.isEmpty ? "暂无测速数据" : values.joined(separator: "  ·  ")
    }

    private static func resolution(_ width: Int) -> String? {
        switch width {
        case 3840...: return "4K"
        case 2560...: return "2K"
        case 1920...: return "1080p"
        case 1280...: return "720p"
        case 854...: return "480p"
        case 1...: return "SD"
        default: return nil
        }
    }

    static func run(_ video: Video, index: Int, account: Account, timeout: Int) async -> SourceProbe {
        let resolver = PlaybackURL(server: account.server, proxyToken: account.proxyToken)
        guard video.episodes.indices.contains(index),
              let target = try? resolver.resolve(video.episodes[index], source: video.source, proxyMode: video.proxyMode) else { return SourceProbe() }
        let config = URLSessionConfiguration.ephemeral
        config.httpAdditionalHeaders = ["User-Agent": PlaybackURL.userAgent]
        config.urlCache = nil
        config.timeoutIntervalForResource = TimeInterval(timeout)
        let plan = PlaybackPlan(url: target, account: account)
        if let cookie = plan.cookie { config.httpCookieStorage?.setCookie(cookie) }
        let session = URLSession(configuration: config)
        let cutoff = Task {
            do { try await Task.sleep(nanoseconds: UInt64(max(1, timeout)) * 1_000_000_000) }
            catch { return }
            session.invalidateAndCancel()
        }
        defer { cutoff.cancel(); session.invalidateAndCancel() }
        var probe = SourceProbe()
        var url = target
        var duration: Double?
        for _ in 0..<5 {
            do {
                try Task.checkCancellation()
                var request = URLRequest(url: url)
                if url.host == account.server.host {
                    request.setValue(account.server.absoluteString, forHTTPHeaderField: "Referer")
                }
                let start = ProcessInfo.processInfo.systemUptime
                let (stream, response) = try await session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let base = response.url else { break }
                if probe.latency == nil {
                    probe.latency = "\(Int((ProcessInfo.processInfo.systemUptime - start) * 1000)) ms"
                }
                var data = Data()
                for try await byte in stream {
                    data.append(byte)
                    if data.count >= 2_097_152 { break }
                }
                if duration == nil, data.starts(with: Data("#EXTM3U".utf8)) {
                    let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map { String($0).trimmed }
                    if let variant = HLSFilter.variant(lines.filter { !$0.hasPrefix("#EXT-X-MEDIA:") }, base: base) {
                        for i in lines.indices.dropFirst() where HLSFilter.resolve(lines[i], base: base) == variant {
                            let info = lines[i-1].components(separatedBy: "RESOLUTION=")
                            if info.count > 1, let width = Int(info[1].prefix(while: { $0.isNumber })) {
                                probe.quality = resolution(width)
                            }
                        }
                        url = variant
                        continue
                    }
                    guard let i = lines.firstIndex(where: { $0.hasPrefix("#EXTINF:") }),
                          let path = lines.dropFirst(i+1).first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
                          let fragment = HLSFilter.resolve(path, base: base) else { break }
                    duration = Double(lines[i].dropFirst(8).prefix(while: { $0 != "," }))
                    url = fragment
                    continue
                }
                let bytes = Double(data.count)
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                if elapsed > 0 && bytes > 0 {
                    let speed = bytes / elapsed / 1024
                    probe.speed = speed > 1024 ? String(format: "%.1f MB/s", speed / 1024) : String(format: "%.0f KB/s", speed)
                }
                if let duration, duration > 0, data.count < 2_097_152 || response.expectedContentLength >= Int64(data.count) {
                    let size = max(bytes, Double(response.expectedContentLength))
                    probe.bitrate = String(format: "%.1f Mbps", size * 8 / duration / 1_000_000)
                }
                if probe.quality == nil, !data.isEmpty {
                    let ext = data.first == 0x47 ? "ts" : "mp4"
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
                    defer { try? FileManager.default.removeItem(at: file) }
                    try data.write(to: file)
                    let asset = AVURLAsset(url: file)
                    if let track = try await asset.loadTracks(withMediaType: .video).first {
                        let size = try await track.load(.naturalSize)
                        probe.quality = resolution(Int(size.width))
                    }
                }
                break
            } catch { break }
        }
        return probe
    }
}
