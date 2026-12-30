import XCTest
import Combine
@testable import MoonTVPlus

private final class MockSite: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let auth = request.value(forHTTPHeaderField: "Authorization")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), PlaybackURL.userAgent)
        var status = 200
        let body: String
        switch url.path {
        case "/api/playrecords" where auth == "Bearer history":
            if request.httpMethod == "DELETE" {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                let key = query?.first(where: { $0.name == "key" })?.value
                XCTAssertTrue(key == "s+1" || key == "s+2")
                body = key == "s+1" ? #"{"success":true}"# : #"{"success":false}"#
            } else {
                XCTAssertEqual(request.httpMethod, "GET")
                body = """
                {"s+1":{"title":"First","source_name":"A","save_time":2},
                 "s+2":{"title":"Second","source_name":"B","save_time":1}}
                """
            }
        case "/api/favorites", "/api/skipconfigs":
            XCTAssertEqual(auth, "Bearer history")
            body = "{}"
        case "/api/douban/categories":
            XCTAssertEqual(url.host, "tv.example.org")
            XCTAssertEqual(auth, "Bearer catalog")
            status = 500
            body = #"{"error":"获取豆瓣数据失败"}"#
        case "/rexxar/api/v2/subject/recent_hot/movie":
            XCTAssertNil(auth)
            XCTAssertEqual(url.host, "m.douban.cmliussss.net")
            body = """
            {"items":[{"type":"ad"},{"type":"playlist","id":"3","title":"List"},
              {"type":"movie","id":42,"title":"Film","card_subtitle":"2026 / 中国大陆",
               "pic":{"normal":"https://img2.doubanio.com/a.jpg"},"rating":{"value":8.3}}]}
            """
        case "/rexxar/api/v2/subject/recent_hot/tv":
            XCTAssertNil(auth)
            XCTAssertEqual(url.host, "m.douban.com")
            body = #"{"items":[]}"#
        case "/api/douban/recommends":
            XCTAssertEqual(auth, "Bearer catalog")
            body = #"{"list":[{"id":"12","title":"Series","year":"2024","poster":"image","rate":"7.3"}]}"#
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
        case "/api/search" where auth == "Bearer variants":
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
            switch query {
            case "黑镜 第四季":
                body = #"{"results":[{"id":1,"title":"黑镜第4季","source":"one","year":2017}]}"#
            case "黑镜":
                body = """
                {"results":[
                    {"id":1,"title":"黑镜第四季","source":"one","year":2017},
                    {"id":1,"title":"黑镜 S04","source":"two","year":2017},
                    {"id":2,"title":"Black Mirror Season 4","source":"three","year":2017,"douban_id":42},
                    {"id":3,"title":"黑镜第三季","source":"one","year":2017,"douban_id":42},
                    {"id":4,"title":"黑镜 第五季","source":"one","year":2017},
                    {"id":5,"title":"黑镜","source":"one","year":2017},
                    {"id":6,"title":"黑镜第四季 特别篇","source":"one","year":2017},
                    {"id":7,"title":"黑镜第四季","source":"one","year":2016,"douban_id":42}
                ]}
                """
            case "哈利·波特与魔法石":
                body = #"{"results":[]}"#
            case "哈利波特与魔法石":
                body = """
                {"results":[
                    {"id":3,"title":"哈利·波特与魔法石2026","source":"one","year":2001},
                    {"id":4,"title":"哈利·波特与魔法石2026","source":"two","year":2026},
                    {"id":5,"title":"哈利波特与魔法石2026","source":"three"}
                ]}
                """
            case "孤岛 第十季":
                body = #"{"results":[{"id":6,"title":"孤岛第10季","source":"one","year":2026}]}"#
            case "孤岛 第九季", "孤岛":
                status = 503
                body = #"{"error":"搜索暂时不可用"}"#
            case "魔法石":
                body = """
                {"results":[
                    {"id":1,"title":"别名","source":"a","year":2001,"douban_id":43},
                    {"id":2,"title":"魔法石2026","source":"b","year":2001},
                    {"id":3,"title":"魔法石","source":"c"},
                    {"id":4,"title":"魔法石","source":"d","year":2001}
                ]}
                """
            default:
                XCTFail("Unexpected query: \(query ?? "")")
                status = 400
                body = #"{"error":"unexpected query"}"#
            }
        case "/api/source-detail" where auth == "Bearer unavailable":
            status = 503
            body = #"{"error":"片源不可用"}"#
        case "/api/source-detail" where auth == "Bearer new":
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(fields?.first { $0.name == "source" }?.value, "s")
            XCTAssertEqual(fields?.first { $0.name == "id" }?.value, "7")
            let agent = request.value(forHTTPHeaderField: "User-Agent")?.lowercased() ?? ""
            XCTAssertFalse(agent.isEmpty || agent.contains("moontvplus app") || agent.contains("oriontv"))
            body = #"{"id":"7","title":"Film","source":"s","proxyMode":true,"episodes":["https://cdn.example/a.m3u8?sig=a%2Bb&v=1","https://cdn.example/b.m3u8"],"episodes_titles":["首集","次集"]}"#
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
    func testHistoryDeletionPersistsOnlyWhenAccepted() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: UUID().uuidString, token: "history")
        defer { UserDefaults.standard.removeObject(forKey: "library." + account.scope) }
        let api = MoonAPI(account: account, configuration: config) { _ in }
        let library = Library(api: api, scope: account.scope)
        XCTAssertEqual(library.historyState, .loading)
        XCTAssertEqual(library.favoriteState, .loading)
        await library.refresh()
        XCTAssertEqual(library.historyState, .content)
        XCTAssertEqual(library.favoriteState, .empty)
        XCTAssertEqual(library.records.map(\.id), ["s+1", "s+2"])
        try await library.remove("s+1")
        XCTAssertEqual(library.records.map(\.id), ["s+2"])
        do {
            try await library.remove("s+2")
            XCTFail("The site rejected this deletion")
        } catch AppError.message(_) {}
        XCTAssertEqual(library.records.map(\.id), ["s+2"])
        let restored = Library(api: api, scope: account.scope)
        XCTAssertEqual(restored.historyState, .content)
        XCTAssertEqual(restored.records.map(\.id), ["s+2"])
    }

    @MainActor
    func testPlaybackPreparationEndsOnSuccessFailureAndCancellation() async throws {
        let json = #"{"title":"Film","source":"s","id":"7"}"#
        let film = Film(try JSONDecoder().decode(Video.self, from: Data(json.utf8)))
        for token in ["new", "unavailable", "cancel"] {
            let account = Account(server: URL(string: "https://tv.example.org")!,
                                  username: UUID().uuidString, token: token)
            let api = MoonAPI(account: account, configuration: config) { _ in }
            let library = Library(api: api, scope: account.scope)
            let router = Router()
            router.play(film, library: library)
            XCTAssertTrue(router.preparing)
            let finished = expectation(description: "Preparation ended for \(token)")
            let observation = router.$preparing.first(where: { !$0 }).sink { _ in finished.fulfill() }
            defer { observation.cancel() }
            if token == "cancel" { router.cancel() }
            await fulfillment(of: [finished], timeout: 3)
            XCTAssertFalse(router.preparing)
            XCTAssertEqual(router.playback?.video.key, token == "new" ? "s+7" : nil)
            XCTAssertEqual(router.pages, token == "unavailable" ? [.detail(film)] : [])
        }
    }

    @MainActor
    func testDoubanServerFailureFallsBackToCDNAndCachesPosters() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: UUID().uuidString, token: "catalog")
        var settings = DoubanSettings()
        settings.data.primary.kind = .server
        settings.data.backup.kind = .tencent
        let api = MoonAPI(account: account, configuration: config, douban: settings) { _ in }
        let filter = BrowseFilter(channel: .movie)
        defer { UserDefaults.standard.removeObject(forKey: "hot." + account.scope + "." + filter.channel.id) }
        let films = try await api.browse(filter)
        XCTAssertEqual(films.map(\.douban), ["42"])
        XCTAssertEqual(films.first?.year, "2026")
        XCTAssertEqual(films.first?.rate, "8.3")
        XCTAssertEqual(films.first?.poster, "https://img2.doubanio.com/a.jpg")
        XCTAssertEqual(api.cachedHotPage(filter), films)
        XCTAssertTrue(api.cachedHotPage(BrowseFilter(channel: .tv)).isEmpty)
        var filtered = filter
        filtered.section = 1
        XCTAssertTrue(api.cachedHotPage(filtered).isEmpty)
        let recommendations = try await api.browse(filtered)
        XCTAssertEqual(recommendations.first?.douban, "12")
    }

    @MainActor
    func testEmptyHotPageIsNotASuccessfulRefresh() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: "guest", token: "catalog")
        var settings = DoubanSettings()
        settings.data.backup.kind = .off
        let api = MoonAPI(account: account, configuration: config, douban: settings) { _ in }
        do {
            _ = try await api.browse(BrowseFilter(channel: .tv))
            XCTFail("Empty hot page should be retried")
        } catch AppError.message(let reason) {
            XCTAssertTrue(reason.contains("豆瓣"))
        }
        let next = try await api.browse(BrowseFilter(channel: .tv), start: 25)
        XCTAssertTrue(next.isEmpty)
    }

    func testRetiredDoubanRoutesOnlyResetAffectedSlots() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = """
        {
          "data": {
            "primary": {"kind":"自定义代理","prefix":"https://proxy.example.org/"},
            "backup": {"kind":"不使用备用","prefix":""}
          },
          "images": {
            "primary": {"kind":"豆瓣官方 img3","prefix":""},
            "backup": {"kind":"自定义代理","prefix":"https://proxy.example.org/"}
          }
        }
        """
        defaults.set(Data(old.utf8), forKey: "doubanSettings")
        let settings = DoubanSettings.load(defaults: defaults)
        XCTAssertEqual(settings.data.primary.kind, .direct)
        XCTAssertEqual(settings.data.backup.kind, .off)
        XCTAssertEqual(settings.images.primary.kind, .img3)
        XCTAssertEqual(settings.images.backup.kind, .server)
        let migrated = try XCTUnwrap(defaults.data(forKey: "doubanSettings"))
        XCTAssertFalse(String(decoding: migrated, as: UTF8.self).contains("prefix"))
        XCTAssertEqual(DoubanSettings.load(defaults: defaults), settings)
    }

    func testDoubanImageRoutesAndBuiltInProxy() throws {
        let site = try XCTUnwrap(URL(string: "https://tv.example.org"))
        let poster = try XCTUnwrap(URL(string: "https://img2.doubanio.com/a.jpg?a=1&b=2"))
        var routes = DoubanRoutes()
        routes.primary.kind = .ali
        routes.backup.kind = .img3
        XCTAssertEqual(routes.imageURLs(poster, server: site).map(\.host), ["img.doubanio.cmliussss.com", "img3.doubanio.com"])
        let unrelated = try XCTUnwrap(URL(string: "https://img.doubanio.com.example.org/a.jpg"))
        XCTAssertEqual(routes.imageURLs(unrelated, server: site).first, unrelated)
        routes.backup = routes.primary
        XCTAssertEqual(routes.ordered.count, 1)
        routes.primary = DoubanRoute(kind: .zwei)
        let proxy = try XCTUnwrap(routes.primary.publicURL(poster))
        XCTAssertEqual(proxy.host, "ciao-cors.is-an.org")
        XCTAssertTrue(proxy.absoluteString.hasSuffix("a.jpg%3Fa%3D1%26b%3D2"))
        XCTAssertNil(routes.primary.publicURL(unrelated))
    }

    func testDoubanRecommendationParameters() throws {
        var filter = BrowseFilter(channel: .show)
        filter.section = 1
        filter.values = ["category":"真人秀", "region":"日本", "sort":"最新上映"]
        let url = try filter.doubanURL(start: 25)
        XCTAssertEqual(url.path, "/rexxar/api/v2/tv/recommend")
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func field(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(field("start"), "25")
        XCTAssertEqual(field("tags"), "真人秀,日本")
        XCTAssertEqual(field("sort"), "R")
        let data = Data(try XCTUnwrap(field("selected_categories")).utf8)
        let selected = try JSONDecoder().decode([String:String].self, from: data)
        XCTAssertEqual(selected, ["类型":"真人秀","地区":"日本","形式":"综艺"])
    }

    @MainActor
    func testSignInRefreshAndResolveEpisode() async throws {
        var saved: Account?
        let api = MoonAPI(account: nil, configuration: config) { saved = $0 }
        try await api.login(address: "https://tv.example.org", username: "guest", password: "example")
        XCTAssertEqual(saved?.token, "old")
        let results = try await api.search("A+B")
        XCTAssertEqual(saved?.token, "new")
        let movie = try XCTUnwrap(results.first)
        XCTAssertEqual(movie.year, "2025")
        let detail = try await api.detail(movie)
        XCTAssertEqual(detail.episodeName(0), "首集")
        let account = try XCTUnwrap(saved)
        let resolver = PlaybackURL(server: account.server)
        XCTAssertEqual(try resolver.episode(detail, at: 0).absoluteString, "https://cdn.example/a.m3u8?sig=a%2Bb&v=1")
        XCTAssertEqual(try resolver.episode(detail, at: 1).absoluteString, "https://cdn.example/b.m3u8")
        XCTAssertThrowsError(try resolver.episode(detail, at: 2))
    }

    @MainActor
    func testSourceRefreshReplacesCachedChoicesAndKeepsCurrentSource() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: "guest", token: "sources")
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
    func testSourceRefreshSearchesTitleVariantsAndValidatesAppendedYear() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!,
                              username: "guest", token: "variants")
        let api = MoonAPI(account: account, configuration: config) { _ in }

        let season = Film(id: "42", title: "黑镜 第四季", poster: "", year: "2017", rate: "")
        let seasonSources = try await api.sources(for: season)
        XCTAssertEqual(seasonSources.map(\.key), ["one+1", "two+1", "three+2"])
        XCTAssertEqual(seasonSources.first?.title, "黑镜第4季")

        let movie = Film(id: "43", title: "哈利·波特与魔法石", poster: "", year: "2001", rate: "")
        let manual = try await api.search(movie.title)
        XCTAssertTrue(manual.isEmpty)
        let movieSources = try await api.refreshedSources(for: movie, keeping: nil)
        XCTAssertEqual(movieSources.map(\.key), ["one+3", "three+5"])
    }

    @MainActor
    func testSourceSelectionPrefersSameYearThenExactTitle() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!, username: "guest", token: "variants")
        let api = MoonAPI(account: account, configuration: config) { _ in }
        let movie = Film(id: "43", title: "魔法石", poster: "", year: "2001", rate: "")
        let sources = try await api.sources(for: movie)
        XCTAssertEqual(sources.map(\.key), ["d+4", "b+2", "a+1", "c+3"])
    }

    @MainActor
    func testSourceRefreshToleratesOneFailedQueryAndReportsTotalFailure() async throws {
        let account = Account(server: URL(string: "https://tv.example.org")!, username: "guest", token: "variants")
        let api = MoonAPI(account: account, configuration: config) { _ in }
        let available = Film(id: "44", title: "孤岛 第十季", poster: "", year: "2026", rate: "")
        let matches = try await api.sources(for: available)
        XCTAssertEqual(matches.map(\.key), ["one+6"])

        let unavailable = Film(id: "45", title: "孤岛 第九季", poster: "", year: "2026", rate: "")
        do {
            _ = try await api.sources(for: unavailable)
            XCTFail("Both queries failed")
        } catch AppError.message(let reason) {
            XCTAssertEqual(reason, "搜索暂时不可用")
        }
    }

    @MainActor
    func testRejectedRefreshClearsAccount() async throws {
        var saved: Account? = Account(server: URL(string: "https://tv.example.org")!,
                                      username: "guest", token: "expired")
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
