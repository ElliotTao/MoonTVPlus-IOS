import XCTest
@testable import MoonTVPlus

final class PlaybackURLTests: XCTestCase {
    let site = URL(string: "https://tv.example.org")!
    var resolver: PlaybackURL { PlaybackURL(server: site) }
    var account: Account { Account(server: site, username: "guest", token: "site") }

    func testOriginAndScheme() throws {
        XCTAssertEqual(try PlaybackURL.serverURL("  tv.example.org "), site)
        XCTAssertThrowsError(try PlaybackURL.serverURL("http://tv.example.org"))
        XCTAssertThrowsError(try PlaybackURL.serverURL("https://user@tv.example.org"))
        XCTAssertThrowsError(try resolver.resolve("file:///tmp/test"))
        XCTAssertThrowsError(try resolver.resolve("   "))
    }

    func testLocalFilteringUsesSignedOriginalWithoutSiteParameters() throws {
        let path = "/api/proxy-m3u8?url=https%3A%2F%2Fcdn.example%2Fmaster.m3u8%3Fa%3D1%26b%3D%252B%2B&token=site"
        var nested = URLComponents(url: site.appendingPathComponent("api/proxy/vod/m3u8"), resolvingAgainstBaseURL: false)!
        nested.queryItems = [URLQueryItem(name: "url", value: site.absoluteString + path)]
        let wrapped = try nested.requestURL()
        for raw in [path, wrapped.absoluteString] {
            let url = try resolver.resolve(raw)
            XCTAssertEqual(url.absoluteString, "https://cdn.example/master.m3u8?a=1&b=%2B+")
            XCTAssertNil(PlaybackPlan(url: url, account: account).cookie)
        }
    }

    func testExtensionlessPlaylistAndMissingOriginal() throws {
        let signed = try resolver.resolve("/api/proxy-m3u8?url=https://cdn.example/play%3Fkey%3Dabc")
        XCTAssertEqual(signed.absoluteString, "https://cdn.example/play?key=abc")
        XCTAssertTrue(PlaybackPlan(url: signed, account: account).mayBePlaylist)
        for raw in ["file:///tmp/test", "https://user@cdn.example/a.m3u8", "relative.m3u8", ""] {
            XCTAssertThrowsError(try resolver.resolve("/api/proxy-m3u8?url=" + raw))
        }
        XCTAssertThrowsError(try resolver.resolve("/api/proxy/vod/m3u8?id=7"))
    }

    func testForeignProxyIsUntouched() throws {
        for origin in ["https://elsewhere.example", "https://tv.example.org:1234", "http://tv.example.org"] {
            let raw = "\(origin)/api/proxy-m3u8?url=https://cdn.example/movie.m3u8"
            XCTAssertEqual(try resolver.resolve(raw).absoluteString, raw)
        }
    }

    func testMP4AndLegacyVODProxy() throws {
        let mp4 = "https://cdn.example/movie.MP4?key=1"
        for raw in [mp4, "/api/proxy-m3u8?url=" + mp4] {
            let target = try resolver.resolve(raw)
            XCTAssertEqual(target.absoluteString, mp4)
            XCTAssertFalse(PlaybackPlan(url: target, account: account).mayBePlaylist)
        }
        let direct = "https://cdn.example/movie.m3u8?key=2"
        let mounted = PlaybackURL(server: site.appendingPathComponent("moon"))
        for raw in [direct, "/api/proxy/vod/m3u8?url=" + direct, "/moon/api/proxy-m3u8?url=" + direct] {
            XCTAssertEqual(try mounted.resolve(raw).absoluteString, direct)
        }
    }

    func testPrivateLibraryKeepsItsAuthenticatedPlaybackEndpoint() throws {
        let url = try resolver.resolve("/api/openlist/play?folder=Media&fileName=Film.mp4")
        XCTAssertEqual(url.host, site.host)
        let plan = PlaybackPlan(url: url, account: account)
        XCTAssertEqual(plan.cookie?.path, "/api/openlist/play")
        XCTAssertFalse(plan.mayBePlaylist)
        XCTAssertEqual(plan.attempts(autoPicture: true), [.init(native: true, filtered: false)])
        XCTAssertEqual(plan.attempts(autoPicture: false), [.init(native: true, filtered: false)])
    }

    func testAutomaticPictureTriesBothPlayersBeforeRemovingFiltering() throws {
        let playlist = try resolver.resolve("https://cdn.example/show.m3u8")
        var plan = PlaybackPlan(url: playlist, account: account)
        plan.filtered = try XCTUnwrap(URL(string: "http://127.0.0.1:1234/show.m3u8"))
        plan.cuts = [10..<12, 21..<25]
        XCTAssertEqual(plan.attempts(autoPicture: true), [
            .init(native: true, filtered: true), .init(native: false, filtered: true),
            .init(native: true, filtered: false), .init(native: false, filtered: false)
        ])
        XCTAssertEqual(plan.attempts(autoPicture: false).map(\.native), [false, true, false, true])
        let position = plan.serverTime(30)
        XCTAssertEqual(position, 36)
        XCTAssertEqual(plan.localTime(position), 30)
        let mp4 = PlaybackPlan(url: try resolver.resolve("https://cdn.example/movie.mp4"), account: account)
        XCTAssertEqual(mp4.attempts(autoPicture: true).map(\.native), [true, false])
        let mkv = PlaybackPlan(url: try resolver.resolve("https://cdn.example/movie.mkv"), account: account)
        XCTAssertEqual(mkv.attempts(autoPicture: true).map(\.native), [false, true])
    }

    func testExistingKeychainAccountStillDecodes() throws {
        let json = #"{"server":"https://tv.example.org","username":"guest","token":"site","proxyToken":"legacy"}"#
        let saved = try JSONDecoder().decode(Account.self, from: Data(json.utf8))
        XCTAssertEqual(saved.token, account.token)
        XCTAssertEqual(saved.scope, account.scope)
    }
}
