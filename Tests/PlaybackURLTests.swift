import XCTest
@testable import MoonTVPlus

final class PlaybackURLTests: XCTestCase {
    let site = URL(string: "https://tv.example.org")!
    var resolver: PlaybackURL { PlaybackURL(server: site, proxyToken: "x+y&z") }

    func testOriginAndScheme() throws {
        XCTAssertEqual(try PlaybackURL.serverURL("  tv.example.org "), site)
        XCTAssertThrowsError(try PlaybackURL.serverURL("http://tv.example.org"))
        XCTAssertThrowsError(try PlaybackURL.serverURL("https://user@tv.example.org"))
        XCTAssertThrowsError(try resolver.resolve("file:///tmp/test", source: "a", proxyMode: false))
    }

    func testClientFilterPreservesNestedPlaylistAndAuthorization() throws {
        let path = "/api/proxy-m3u8?url=https%3A%2F%2Fcdn.example%2Fmaster.m3u8%3Fa%3D1%26b%3D%252B"
        let url = try resolver.resolve(path, source: "a+b", proxyMode: true)
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(fields.first?.value, "https://cdn.example/master.m3u8?a=1&b=%2B")
        XCTAssertEqual(fields.map(\.name), ["url", "source", "token"])
        XCTAssertTrue(url.absoluteString.hasSuffix("source=a%2Bb&token=x%2By%26z"))
        let again = try resolver.resolve(url.absoluteString, source: "other", proxyMode: true)
        XCTAssertEqual(again, url)
    }

    func testForeignProxyIsUntouched() throws {
        for origin in ["https://elsewhere.example", "https://tv.example.org:1234", "http://tv.example.org"] {
            let raw = "\(origin)/api/proxy-m3u8?url=movie.m3u8"
            XCTAssertEqual(try resolver.resolve(raw, source: "a", proxyMode: true).absoluteString, raw)
        }
    }

    func testMP4AndVODProxy() throws {
        let mp4 = "https://cdn.example/movie.MP4?key=1"
        for raw in [mp4, "/api/proxy-m3u8?url=" + mp4] {
            XCTAssertEqual(try resolver.resolve(raw, source: "a", proxyMode: true).absoluteString, mp4)
        }
        let direct = "https://cdn.example/movie.m3u8?key=2"
        XCTAssertEqual(try resolver.resolve(direct, source: "a", proxyMode: false).absoluteString, direct)
        let proxied = try resolver.resolve(direct, source: "a", proxyMode: true)
        XCTAssertEqual(proxied.path, "/api/proxy/vod/m3u8")
        XCTAssertFalse(proxied.absoluteString.contains("token"))
        XCTAssertEqual(try resolver.resolve(proxied.absoluteString, source: "a", proxyMode: true), proxied)
    }
}
