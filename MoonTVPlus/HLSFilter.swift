import Foundation

enum FilterMode: String, CaseIterable {
    case standard = "标准"
    case enhanced = "增强"
    case deep = "深度"
}

// Only process simple, complete VOD playlists. Sequence-dependent encryption,
// byte ranges, external audio and live updates remain with the original player.
struct HLSFilter {
    struct Clip: Sendable {
        let url: URL
        let duration: Double
        let start: Double
        let boundary: Bool
        let ad: Bool
    }
    let clips: [Clip]
    let header: [String]

    static func resolve(_ path: String, base: URL) -> URL? {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL,
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func variant(_ lines: [String], base: URL) -> URL? {
        guard lines.first == "#EXTM3U", !lines.contains(where: { $0.hasPrefix("#EXT-X-MEDIA:") }) else { return nil }
        var best = -1
        var result: URL?
        for i in lines.indices where lines[i].hasPrefix("#EXT-X-STREAM-INF:") {
            guard lines.indices.contains(i + 1), !lines[i+1].hasPrefix("#"),
                  let url = resolve(lines[i+1], base: base) else { return nil }
            let fields = lines[i].dropFirst(18).split(separator: ",")
            let value = fields.first { $0.hasPrefix("BANDWIDTH=") }
            let bandwidth = value.flatMap { Int($0.dropFirst(10)) } ?? 0
            if bandwidth > best {
                best = bandwidth
                result = url
            }
        }
        return result
    }

    init?(_ lines: [String], base: URL) {
        guard lines.first == "#EXTM3U", lines.last == "#EXT-X-ENDLIST" else { return nil }
        var items = [Clip]()
        var head = ["#EXTM3U"]
        var boundary = false, cue = false
        var injectedEnd = 0
        var time = 0.0
        var i = 1
        let ad = try? NSRegularExpression(pattern: #"(?i)(?:^|[/.])(?:ads?|adjump|advert(?:isement|ising)?|sponsor(?:ed)?|redtraffic)(?:[./_-]|$)"#)
        while i < lines.count - 1 {
            let line = lines[i]
            i += 1
            if line == "# ppvod-ad-injected v1", lines[i] == "#EXT-X-DISCONTINUITY" {
                // PPVOD brackets each insertion with two discontinuities. Ignore an unclosed block.
                injectedEnd = lines[(i + 1)...].firstIndex(of: "#EXT-X-DISCONTINUITY") ?? 0
            } else if line == "#EXT-X-DISCONTINUITY" { boundary = true }
            else if line == "#EXT-X-CUE-OUT" || line.hasPrefix("#EXT-X-CUE-OUT:") {
                guard !cue else { return nil }
                cue = true
            } else if line == "#EXT-X-CUE-IN" {
                guard cue else { return nil }
                cue = false
            } else if line.hasPrefix("#EXTINF:") {
                guard let field = line.dropFirst(8).split(separator: ",").first,
                      let d = Double(field), d.isFinite, d > 0, d <= 3600,
                      !lines[i].hasPrefix("#"), let url = Self.resolve(lines[i], base: base) else { return nil }
                let path = url.path
                let match = ad?.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil
                let isAd = match || cue || i < injectedEnd
                items.append(Clip(url: url, duration: d, start: time, boundary: boundary, ad: isAd))
                boundary = false
                time += d
                i += 1
            } else if ["#EXT-X-VERSION:", "#EXT-X-TARGETDURATION:", "#EXT-X-MEDIA-SEQUENCE:",
                       "#EXT-X-PLAYLIST-TYPE:", "#EXT-X-INDEPENDENT-SEGMENTS",
                       "#EXT-X-DISCONTINUITY-SEQUENCE:"].contains(where: { line.hasPrefix($0) }) {
                head.append(line)
            } else if !line.hasPrefix("#") || line.hasPrefix("#EXT") { return nil }
        }
        guard !cue, !items.isEmpty else { return nil }
        clips = items
        header = head
    }

    // A different frame cadence sustained across a short run is stronger
    // evidence than a discontinuity (some sources mark every five clips).
    func candidates(deep: Bool) -> [Range<Int>] {
        let n = clips.count
        guard n >= 60 else { return [] }
        let ds = clips.map(\.duration)
        let typical = ds.sorted()[n / 2]
        let rates: [Double] = [25, 30, 24, 30000.0 / 1001, 24000.0 / 1001]
        func fits(_ d: Double, _ fps: Double) -> Bool { abs(d - (d * fps).rounded() / fps) <= 0.00055 }
        let scores = rates.map { fps in ds.filter { fits($0, fps) }.count }
        var ranges = [Range<Int>]()
        if let best = scores.max(), best * 100 >= n * 96,
           scores.filter({ (best - $0) * 20 <= n }).count == 1,
           let index = scores.firstIndex(of: best) {
            let odd = ds.indices.filter { !fits(ds[$0], rates[index]) }
            var a = 0
            while a < odd.count {
                var b = a + 1
                while b < odd.count && odd[b] - odd[b-1] <= 2 { b += 1 }
                let range = odd[a]..<(odd[b-1] + 1)
                if range.lowerBound >= 6, range.upperBound <= n - 6,
                   b - a >= (deep ? 3 : 4), range.count <= b - a + 1,
                   (10...45).contains(ds[range].reduce(0, +)),
                   rates.contains(where: { fps in ds[range].allSatisfy { fits($0, fps) } }) {
                    ranges.append(range)
                }
                a = b
            }
        }
        func regular(_ d: Double) -> Bool { abs(d - typical) <= 0.001 }
        func varied(_ start: Int) -> Bool { ds[start..<(start + 8)].filter { !regular($0) }.count >= 4 }
        for i in 8..<(n - 10) where regular(ds[i]) && !regular(ds[i-1]) {
            let t = clips[i].start
            guard deep || (t >= 59.99 && abs(t - (t / 60).rounded() * 60) <= 0.01 && ds[i-1] < typical * 0.6) else { continue }
            var end = i
            while end < n && regular(ds[end]) { end += 1 }
            guard end - i >= (deep ? 3 : 4), end + 8 < n, varied(i - 8) else { continue }
            if ds[end] >= typical * 0.85, ds[end] < typical - 0.02, !regular(ds[end+1]),
               varied(end + 1), [15.0, 20.0, 30.0].contains(where: { abs(clips[end+1].start - t - $0) <= 0.25 }) {
                ranges.append(i..<(end+1))
            } else if deep, varied(end), (10...45).contains(clips[end].start - t) {
                ranges.append(i..<end)
            }
        }
        return ranges
    }

    func render(removing ranges: [Range<Int>]) -> (text: String, seconds: Double, cuts: [Range<Double>])? {
        var removed = Set(clips.indices.filter { clips[$0].ad })
        for range in ranges { removed.formUnion(range) }
        guard !removed.isEmpty, removed.count < clips.count else { return nil }
        var lines = header
        var seconds = 0.0
        var cuts = [Range<Double>]()
        var skipped = false, started = false
        for (i, clip) in clips.enumerated() {
            if removed.contains(i) {
                cuts.append(clip.start..<(clip.start + clip.duration))
                seconds += clip.duration
                skipped = true
                continue
            }
            if started && (skipped || clip.boundary) { lines.append("#EXT-X-DISCONTINUITY") }
            lines.append("#EXTINF:\(clip.duration),")
            lines.append(clip.url.absoluteString)
            skipped = false
            started = true
        }
        lines.append("#EXT-X-ENDLIST")
        return (lines.joined(separator: "\n") + "\n", seconds, cuts)
    }
}
