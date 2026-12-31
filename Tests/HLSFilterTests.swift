import Combine
import XCTest
@testable import MoonTVPlus

final class HLSFilterTests: XCTestCase {
    func testOnlySkipsFramesAlreadyBehindTheAudioClock() {
        XCTAssertFalse(PlaybackOptions.shouldSkipNextFrame(diff: 0.01, fps: 60, frameCount: 3))
        XCTAssertFalse(PlaybackOptions.shouldSkipNextFrame(diff: -0.03, fps: 30, frameCount: 3))
        XCTAssertTrue(PlaybackOptions.shouldSkipNextFrame(diff: -0.03, fps: 60, frameCount: 3))
        XCTAssertFalse(PlaybackOptions.shouldSkipNextFrame(diff: -0.03, fps: 60, frameCount: 1))
        XCTAssertFalse(PlaybackOptions.shouldSkipNextFrame(diff: -0.03, fps: 0, frameCount: 3))
    }

    @MainActor
    func testHoldRestoresSelectedRate() {
        let engine = PlaybackEngine()
        engine.rate.select(1.25)
        engine.rate.hold(true)
        XCTAssertEqual(engine.effectiveSpeed, 2)
        engine.rate.hold(false)
        XCTAssertEqual(engine.effectiveSpeed, 1.25)
        engine.rate.hold(true)
        engine.pause()
        XCTAssertEqual(engine.effectiveSpeed, 1.25)
        engine.rate.hold(true)
        engine.stop()
        XCTAssertEqual(engine.effectiveSpeed, 1.25)
    }

    @MainActor
    func testHoldOnlyWritesEffectiveRateChanges() {
        for speed in PlaybackSpeed.options.map({ Float($0) }) {
            var writes = [Float]()
            let rate = PlaybackRate { writes.append($0) }
            rate.select(speed)
            writes.removeAll()
            for _ in 0..<10 {
                rate.hold(true)
                rate.hold(true)
                rate.select(speed)
                XCTAssertEqual(rate.effective, 2)
                rate.hold(false)
                rate.hold(false)
                XCTAssertEqual(rate.effective, speed)
            }
            let expected = speed == 2 ? [] : Array(repeating: [Float(2), speed], count: 10).flatMap { $0 }
            XCTAssertEqual(writes, expected)
        }
    }

    @MainActor
    func testChangingSelectionWhileHoldingOnlyAppliesOnRelease() {
        var writes = [Float]()
        let rate = PlaybackRate { writes.append($0) }
        rate.hold(true)
        rate.select(1.25)
        rate.select(1.5)
        XCTAssertEqual(writes, [2])
        rate.hold(false)
        XCTAssertEqual(writes, [2, 1.5])
    }

    @MainActor
    func testHoldDoesNotPublishEngineChanges() {
        let engine = PlaybackEngine()
        var redraws = 0
        let token = engine.objectWillChange.sink { redraws += 1 }
        engine.rate.hold(true)
        engine.rate.hold(false)
        token.cancel()
        XCTAssertEqual(redraws, 0)
    }

    @MainActor
    func testBoostHintExpiresOnceAndReleasePreservesVolumeHint() {
        let hints = PlaybackHints()
        let now = Date()
        hints.hold(true, now: now)
        hints.expire(at: now.addingTimeInterval(1.49))
        XCTAssertEqual(hints.text, "2× 倍速播放")
        hints.expire(at: now.addingTimeInterval(1.5))
        XCTAssertTrue(hints.text.isEmpty)
        hints.hold(false)
        hints.hold(true, now: now)
        hints.hold(false)
        XCTAssertTrue(hints.text.isEmpty)
        hints.hold(true, now: now)
        let volume = SystemVolume.hint(for: 0.5)
        hints.show(volume, now: now)
        hints.hold(false)
        XCTAssertEqual(hints.text, volume)
        hints.expire(at: now.addingTimeInterval(1))
        XCTAssertTrue(hints.text.isEmpty)
    }

    let base = URL(string: "https://cdn.example/a/video.m3u8")!

    func list(_ ds: [Double]) -> [String] {
        var lines = ["#EXTM3U", "#EXT-X-TARGETDURATION:8"]
        for (i, d) in ds.enumerated() {
            if i % 5 == 0 { lines.append("#EXT-X-DISCONTINUITY") }
            lines += ["#EXTINF:\(d),", "\(i).ts?sig=x%2By"]
        }
        return lines + ["#EXT-X-ENDLIST"]
    }

    func testCadenceAndMinuteBreaks() throws {
        let normal = Array(repeating: [3.16, 4.28, 4.0, 4.0, 4.56], count: 126).flatMap { $0 }
        var first = normal
        first.insert(contentsOf: [4.866667, 3.333333, 5.6, 2.866667, 2.966667], at: 89)
        first.insert(contentsOf: [6.033333, 3.333333, 5.766667, 2.233333], at: 424)
        let a = try XCTUnwrap(HLSFilter(list(first), base: base))
        XCTAssertEqual(a.candidates(deep: false), [89..<94, 424..<428])
        let out = try XCTUnwrap(a.render(removing: a.candidates(deep: false)))
        XCTAssertEqual(out.seconds, 37, accuracy: 0.001)
        XCTAssertTrue(out.text.contains("https://cdn.example/a/94.ts?sig=x%2By"))
        XCTAssertFalse(out.text.contains("a/91.ts"))
        var second = normal
        second.replaceSubrange(145..<150, with: [5.24, 4, 5.64, 3.44, 1.68])
        second.insert(contentsOf: [4, 4, 4, 4, 3.88], at: 150)
        let b = try XCTUnwrap(HLSFilter(list(second), base: base))
        XCTAssertEqual(b.candidates(deep: false), [150..<155])
        XCTAssertEqual(try XCTUnwrap(b.render(removing: [150..<155])).seconds, 19.88, accuracy: 0.001)
        let clean = try XCTUnwrap(HLSFilter(list(normal), base: base))
        XCTAssertNil(clean.render(removing: clean.candidates(deep: false)))
    }

    func testPPVODMarkersRemoveOnlyCompleteAdBreaks() throws {
        var ad = ["# ppvod-ad-injected v1", "#EXT-X-DISCONTINUITY"]
        for (index, duration) in [6.0, 3, 3, 3, 3, 6, 1.76].enumerated() {
            ad += ["#EXTINF:\(duration),", "/other/hls/\(index).ts"]
        }
        ad.append("#EXT-X-DISCONTINUITY")
        var lines = ["#EXTM3U", "#EXTINF:3.24,", "74.ts"]
        lines += ad + ["#EXTINF:3.6,", "75.ts", "#EXT-X-DISCONTINUITY", "#EXTINF:4.2,", "494.ts"]
        lines += ad + ["#EXTINF:4.16,", "495.ts", "#EXT-X-ENDLIST"]
        let filter = try XCTUnwrap(HLSFilter(lines, base: base))
        let result = try XCTUnwrap(filter.render(removing: []))
        XCTAssertEqual(result.seconds, 51.52, accuracy: 0.001)
        XCTAssertEqual(result.cuts.count, 14)
        XCTAssertEqual(filter.clips.filter { !$0.ad }.map { $0.url.lastPathComponent },
                       ["74.ts", "75.ts", "494.ts", "495.ts"])

        let incomplete = ["#EXTM3U", "#EXTINF:4,", "first.ts", "# ppvod-ad-injected v1",
                          "#EXT-X-DISCONTINUITY", "#EXTINF:4,", "last.ts", "#EXT-X-ENDLIST"]
        let unclosed = try XCTUnwrap(HLSFilter(incomplete, base: base))
        XCTAssertNil(unclosed.render(removing: []))
    }

    private func playlistWithFiveMatchesAndOnePTSCandidate() -> [String] {
        var durations = Array(repeating: [3.16, 4.28, 4.0, 4.0, 4.56], count: 126).flatMap { $0 }
        // Only this extra candidate needs PTS confirmation in enhanced mode.
        durations.insert(contentsOf: [4, 4, 4, 4, 4, 1], at: 600)
        let cadence = [6.033333, 3.333333, 5.766667, 2.233333]
        for index in [500, 400, 300, 200] {
            durations.insert(contentsOf: cadence, at: index)
        }
        durations.replaceSubrange(145..<150, with: [5.24, 4, 5.64, 3.44, 1.68])
        durations.insert(contentsOf: [4, 4, 4, 4, 3.88], at: 150)
        return list(durations)
    }

    func testPTSOnlyAddsToPlaylistMatches() async throws {
        let filter = try XCTUnwrap(HLSFilter(playlistWithFiveMatchesAndOnePTSCandidate(), base: base))
        let matches = filter.candidates(deep: false)
        XCTAssertEqual(matches.count, 5)
        for mode in [FilterMode.enhanced, .deep] {
            let cuts = await filter.removalRanges(mode: mode) { range in
                range == (621..<626) ? .advertisement(621..<627) : .continuous
            }
            XCTAssertEqual(Set(cuts), Set(matches + [621..<627]))
        }
    }

    func testPlaybackKeepsAllPlaylistMatchesWhenPTSIsUnavailable() async throws {
        // The local server serves the playlist but cannot satisfy segment range requests.
        let source = try PlaylistServer(playlistWithFiveMatchesAndOnePTSCandidate().joined(separator: "\n"))
        defer { source.stop() }
        let url = try await source.start()
        let account = Account(server: base, username: "", token: "")
        for mode in [FilterMode.enhanced, .deep] {
            let plan = await PlaybackPlan.make(url: url, account: account, mode: mode)
            XCTAssertEqual(plan.removed, 89.346664, accuracy: 0.001)
            let playlist = try XCTUnwrap(plan.server?.playlist)
            XCTAssertFalse(playlist.contains("/150.ts?"))
            XCTAssertFalse(playlist.contains("/517.ts?"))
            XCTAssertTrue(playlist.contains("/621.ts?"))
        }
    }

    func testPTSConfirmationIncludesAdvertisementTail() throws {
        let normal = Array(repeating: [3.16, 4.28, 4.0, 4.0, 4.56], count: 126).flatMap { $0 }
        var durations = normal
        durations.insert(contentsOf: [4, 4, 4, 4, 4, 1], at: 150)
        durations[149] = 5.28
        let filter = try XCTUnwrap(HLSFilter(list(durations), base: base))
        let candidates = filter.candidates(deep: true)
        XCTAssertTrue(candidates.contains(150..<155))
        XCTAssertTrue(Array(candidates.prefix(4)).contains(150..<155))
        let candidate = try XCTUnwrap(candidates.first { $0 == (150..<155) })

        let confirmed = filter.classify(candidate, beforePTS: 597.72, firstPTS: 1.48,
                                        followingPTS: [21.48, 603.0])
        XCTAssertEqual(confirmed, .advertisement(150..<156))
        let rendered = try XCTUnwrap(filter.render(removing: [150..<156]))
        XCTAssertEqual(rendered.seconds, 21, accuracy: 0.001)
        XCTAssertTrue(rendered.text.contains("https://cdn.example/a/156.ts?sig=x%2By"))
        XCTAssertFalse(rendered.text.contains("a/150.ts"))
        XCTAssertFalse(rendered.text.contains("a/155.ts"))
    }

    func testPTSConfirmationKeepsContinuousOrUncertainSegments() throws {
        let filter = try XCTUnwrap(HLSFilter(list(Array(repeating: 4.0, count: 80)), base: base))
        let range = 20..<24
        XCTAssertEqual(filter.classify(range, beforePTS: 80, firstPTS: 84, followingPTS: [100]), .continuous)
        XCTAssertEqual(filter.classify(range, beforePTS: 80, firstPTS: 1.5,
                                       followingPTS: [21.5, nil, 50]), .uncertain)
        XCTAssertEqual(filter.classify(range, beforePTS: nil, firstPTS: 1.5,
                                       followingPTS: [84]), .uncertain)
    }

    func testMasterAndExclusions() {
        let master = ["#EXTM3U", "#EXT-X-STREAM-INF:BANDWIDTH=50", "lo.m3u8",
                      "#EXT-X-STREAM-INF:BANDWIDTH=120", "hi.m3u8"]
        XCTAssertEqual(HLSFilter.variant(master, base: base)?.path, "/a/hi.m3u8")
        XCTAssertNil(HLSFilter(master, base: base))
        XCTAssertNil(HLSFilter(Array(list([4]).dropLast()), base: base))
        for tag in ["#EXT-X-KEY:METHOD=AES-128", "#EXT-X-BYTERANGE:16", "#EXT-X-MAP:URI=\"init.mp4\""] {
            var lines = list([4, 4])
            lines.insert(tag, at: 1)
            XCTAssertNil(HLSFilter(lines, base: base))
        }
    }

    func testVideoPTS() throws {
        var packet = [UInt8](repeating: 0, count: 188)
        packet.replaceSubrange(0..<18, with: [0x47,0x40,0,0x10, 0,0,1,0xe0,0,0,0x80,0x80,5,0x21,0,5,0xbf,0x21])
        XCTAssertEqual(try XCTUnwrap(HLSFilter.videoPTS(packet)), 1, accuracy: 0.0001)
        packet[7] = 0xc0
        XCTAssertNil(HLSFilter.videoPTS(packet))
        XCTAssertNil(HLSFilter.videoPTS([]))
    }

    func testFilteredPlaybackPlan() async throws {
        let source = try PlaylistServer("""
        #EXTM3U
        #EXT-X-TARGETDURATION:5
        #EXTINF:4,
        first.ts
        #EXT-X-CUE-OUT:5
        #EXTINF:5,
        break.ts
        #EXT-X-CUE-IN
        #EXTINF:4,
        last.ts?sig=a%2Bb
        #EXT-X-ENDLIST
        """)
        defer { withExtendedLifetime(source) {} }
        let playlistURL = try await source.start()
        var legacy = URLComponents(string: "https://tv.example/api/proxy-m3u8")!
        legacy.queryItems = [URLQueryItem(name: "url", value: playlistURL.absoluteString)]
        let site = URL(string: "https://tv.example")!
        let url = try PlaybackURL(server: site).resolve(legacy.requestURL().absoluteString)
        XCTAssertEqual(url, playlistURL)
        let port = try XCTUnwrap(url.port)
        let account = Account(server: site, username: "", token: "demo")
        let standard = await PlaybackPlan.make(url: url, account: account, mode: .standard)
        XCTAssertNil(standard.filtered)
        XCTAssertEqual(standard.original, url)
        for mode in [FilterMode.enhanced, .deep] {
            let plan = await PlaybackPlan.make(url: url, account: account, mode: mode)
            defer { withExtendedLifetime(plan) {} }
            XCTAssertEqual(plan.original, playlistURL)
            XCTAssertNil(plan.cookie)
            XCTAssertEqual(plan.removed, 5)
            let local = try XCTUnwrap(plan.filtered)
            let (data, _) = try await URLSession.shared.data(from: local)
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("tv.example"))
            XCTAssertTrue(text.contains("http://127.0.0.1:\(port)/first.ts"))
            XCTAssertTrue(text.contains("/last.ts?sig=a%2Bb"))
            XCTAssertTrue(text.contains("#EXT-X-DISCONTINUITY"))
            XCTAssertFalse(text.contains("break.ts"))
        }
    }

    func testLoopbackAndAuthScope() async throws {
        let text = "#EXTM3U\n#EXT-X-ENDLIST\n"
        let server = try PlaylistServer(text)
        let url = try await server.start()
        XCTAssertEqual(url.host, "127.0.0.1")
        XCTAssertGreaterThan(try XCTUnwrap(url.port), 0)
        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "HEAD"
        let (empty, headers) = try await URLSession.shared.data(for: request)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(server.fetched)
        XCTAssertEqual(CastStartup.decision(state: .playing, fetched: server.fetched, seconds: 3, elapsed: 11), .failed)
        XCTAssertEqual(headers.expectedContentLength, Int64(text.utf8.count))
        let (data, response) = try await URLSession.shared.data(from: url)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(response.mimeType, "application/vnd.apple.mpegurl")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), text)
        for _ in 0..<20 where !server.fetched { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(server.fetched)
        XCTAssertEqual(CastStartup.decision(state: .playing, fetched: server.fetched, seconds: 3, elapsed: 3), .ready)
        withExtendedLifetime(server) {}
        let account = Account(server: URL(string: "https://tv.example")!, username: "", token: "demo")
        XCTAssertNil(PlaybackPlan(url: base, account: account).cookie)
        let library = account.server.appendingPathComponent("api/openlist/play")
        XCTAssertEqual(PlaybackPlan(url: library, account: account).cookie?.path, "/api/openlist/play")
    }
}
