import XCTest
@testable import MoonTVPlus

private final class MockSite: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let auth = request.value(forHTTPHeaderField: "Authorization")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "MoonTVPlus APP/1.0 (iOS)")
        var status = 200
        let body: String
        switch url.path {
        case "/api/server-config":
            body = #"{"StorageType":"redis","LoginRequireTurnstile":false}"#
        case "/api/login":
            XCTAssertEqual(request.httpMethod, "POST")
            body = #"{"ok":true,"token":"old"}"#
        case "/api/auth/refresh" where auth == "Bearer old":
            XCTAssertEqual(request.httpMethod, "POST")
            body = #"{"ok":true,"token":"new"}"#
        case "/api/search" where auth == "Bearer new":
            XCTAssertTrue(url.absoluteString.contains("q=A%2BB"))
            body = #"{"results":[{"id":7,"title":"Film","source":"s","year":2025,"source_name":"片源"}]}"#
        case "/api/search" where auth == "Bearer sources":
            XCTAssertEqual(url.query, "q=Film")
            body = #"{"results":[{"id":7,"title":"Film","source":"s","year":2025},{"id":8,"title":"Film","source":"other","year":1999}]}"#
        case "/api/source-detail" where auth == "Bearer new":
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(fields?.first { $0.name == "source" }?.value, "s")
            XCTAssertEqual(fields?.first { $0.name == "id" }?.value, "7")
            body = #"{"id":"7","title":"Film","source":"s","episodes":["/api/proxy-m3u8?url=https%3A%2F%2Fcdn.example%2Fa.m3u8"],"episodes_titles":["首集"]}"#
        default:
            status = 401
            body = "Unauthorized"
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MoonAPITests: XCTestCase {
    private var config: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockSite.self]
        return configuration
    }

    @MainActor
    func testSignInRefreshAndResolveEpisode() async throws {
        var saved: Account?
        let api = MoonAPI(account: nil, configuration: config) { saved = $0 }
        try await api.login(address: "https://tv.example.org", username: "guest", password: "example")
        XCTAssertEqual(saved?.token, "old")
        try api.updateProxyToken("filter")
        let results = try await api.search("A+B")
        XCTAssertEqual(saved?.token, "new")
        let movie = try XCTUnwrap(results.first)
        XCTAssertEqual(movie.year, "2025")
        let detail = try await api.detail(movie)
        XCTAssertEqual(detail.episodeName(0), "首集")
        let account = try XCTUnwrap(saved)
        let resolver = PlaybackURL(server: account.server, proxyToken: account.proxyToken)
        let url = try resolver.resolve(detail.episodes[0], source: detail.source, proxyMode: false)
        XCTAssertEqual(url.host, "tv.example.org")
        XCTAssertTrue(url.absoluteString.hasSuffix("&source=s&token=filter"))
    }

    @MainActor
    func testSourceRefreshReplacesCachedChoicesAndKeepsCurrentSource() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: "guest", token: "sources", proxyToken: "")
        let api = MoonAPI(account: account, configuration: config) { _ in }
        let json = """
        [{"title":"Film","source":"playing","id":"1","year":"2025"},
         {"title":"Film","source":"old","id":"2","year":"2025"}]
        """
        let cached = try JSONDecoder().decode([Video].self, from: Data(json.utf8))
        let film = try XCTUnwrap(Film.grouped(cached).first)
        let refreshed = try await api.refreshedSources(for: film, keeping: cached[0])
        XCTAssertEqual(refreshed.map(\.key), ["playing+1", "s+7"])
        let again = try await api.refreshedSources(for: film, keeping: refreshed.last)
        XCTAssertEqual(again.map(\.key), ["s+7"])
    }

    @MainActor
    func testRejectedRefreshClearsAccount() async throws {
        var saved: Account? = Account(server: URL(string: "https://tv.example.org")!,
                                      username: "guest", token: "expired", proxyToken: "")
        let api = MoonAPI(account: saved, configuration: config) { saved = $0 }
        do {
            _ = try await api.search("test")
            XCTFail("Expired refresh was accepted")
        } catch AppError.expired {
            XCTAssertNil(saved)
            XCTAssertNil(api.account)
            XCTAssertNotNil(api.notice)
        }
    }
}
