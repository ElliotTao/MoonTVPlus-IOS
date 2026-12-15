import XCTest
@testable import MoonTVPlus

final class MoonUpgradeTests: XCTestCase {
    @MainActor
    func testPlayerPanelsAdaptToRotation() throws {
        let phone = CGSize(width: 844, height: 390)
        let tablet = CGSize(width: 1194, height: 834)
        for panel in [PlayerScreen.Panel.episodes, .sources, .speed, .more, .aspect, .timer, .audio, .subtitles, .filtering] {
            XCTAssertEqual(try XCTUnwrap(panel.drawerWidth(in: phone)), 337.6, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(panel.drawerWidth(in: tablet)), 477.6, accuracy: 0.01)
            XCTAssertNil(panel.drawerWidth(in: CGSize(width: phone.height, height: phone.width)))
        }
        XCTAssertNil(PlayerScreen.Panel.skip.drawerWidth(in: phone))
    }

    func testRefreshMatchesEpisodeAfterReorderingOrURLChange() throws {
        func video(_ json: String) throws -> Video {
            try JSONDecoder().decode(Video.self, from: Data(json.utf8))
        }
        let original = try video(#"{"episodes":["a","b"],"episodes_titles":["上","下"]}"#)
        let reordered = try video(#"{"episodes":["b","a","c"]}"#)
        let renewed = try video(#"{"episodes":["b2","a2"],"episodes_titles":["下","上"]}"#)
        let removed = try video(#"{"episodes":["a","c"],"episodes_titles":["上","番外"]}"#)
        XCTAssertEqual(original.matchingEpisode(in: reordered, at: 1), 0)
        XCTAssertEqual(original.matchingEpisode(in: renewed, at: 1), 0)
        XCTAssertNil(original.matchingEpisode(in: removed, at: 1))
        XCTAssertNil(original.matchingEpisode(in: reordered, at: 2))
    }

    @MainActor
    func testPanDirectionUsesDistanceAndDeadZone() {
        XCTAssertNil(PlaybackGestures.classify(CGPoint(x: 1, y: 6), left: false))
        XCTAssertNil(PlaybackGestures.classify(CGPoint(x: 20, y: -21), left: true))
        XCTAssertEqual(PlaybackGestures.classify(CGPoint(x: -22, y: 12), left: false), .seek)
        XCTAssertEqual(PlaybackGestures.classify(CGPoint(x: 10, y: -21), left: true), .brightness)
        XCTAssertEqual(PlaybackGestures.classify(CGPoint(x: 9, y: 21), left: false), .volume)
    }

    func testDeletedSegmentsMapToServerTimeline() throws {
        let server = try XCTUnwrap(URL(string: "https://tv.example.org"))
        let account = Account(server: server, username: "user", token: "")
        var plan = PlaybackPlan(url: server, account: account)
        plan.cuts = [10..<12, 12..<14, 30..<33]
        XCTAssertEqual(plan.localTime(13), 10)
        XCTAssertEqual(plan.serverTime(10), 14)
        XCTAssertEqual(plan.serverTime(26), 33)
        for position in [0.0, 5.2, 9, 14, 25, 35, 361.3] {
            XCTAssertEqual(plan.serverTime(plan.localTime(position)), position, accuracy: 0.001)
        }
    }

    func testGroupsOnlyMatchingTitleAndYear() throws {
        let json = """
        [{"title":"A Film","source":"one","id":"7","year":"2001"},
         {"title":"A Film","source":"two","id":"8","year":"2001"},
         {"title":"A Film","source":"two","id":"9","year":2026}]
        """
        let result = Film.grouped(try JSONDecoder().decode([Video].self, from: Data(json.utf8)))
        XCTAssertEqual(result.map { $0.sources.count }, [2,1])
        XCTAssertEqual(result.first?.first?.key, "one+7")
    }

    func testFilterQuery() {
        let show = BrowseFilter(channel: .show).query(start: 25)
        XCTAssertEqual(show["kind"], "tv")
        XCTAssertEqual(show["category"], "show")
        XCTAssertEqual(show["start"], "25")
        XCTAssertEqual(show["limit"], "25")
        var anime = BrowseFilter(channel: .anime)
        XCTAssertTrue(anime.calendar)
        anime.section = 2
        anime.values = ["sort":"高分优先","region":"日本"]
        let query = anime.query(start: 0)
        XCTAssertEqual(query["category"], "动画")
        XCTAssertEqual(query["kind"], "movie")
        XCTAssertEqual(query["sort"], "S")
        XCTAssertEqual(query["region"], "日本")
    }

    func testShortMoviePageUsesRawCountEvenWhenTotalIsStale() throws {
        let json = """
        {"total":8,"count":25,"start":0,"items":[
            {"type":"playlist"},{"type":"movie","id":1,"title":"A"},{"type":"movie","id":2,"title":"B"},
            {"type":"movie","id":3,"title":"C"},{"type":"ad"},{"type":"movie","id":4,"title":"D"},
            {"type":"playlist"},{"type":"movie","id":5,"title":"E"}]}
        """
        let page = try JSONDecoder().decode(CatalogResult.self, from: Data(json.utf8))
        XCTAssertEqual(page.films.map(\.title), ["A", "B", "C", "D", "E"])
        let start = try XCTUnwrap(page.nextStart(after: 0, added: page.films.count))
        XCTAssertEqual(start, 8)
        var filter = BrowseFilter(channel: .movie)
        filter.section = 1
        let url = try filter.doubanURL(start: start)
        XCTAssertEqual(url.path, "/rexxar/api/v2/movie/recommend")
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(fields?.first { $0.name == "start" }?.value, "8")
        XCTAssertNil(page.nextStart(after: start, added: 0))
        XCTAssertNil(CatalogResult(schedule: page.films).nextStart(after: 0, added: 5))
    }

    func testHistoryLabels() throws {
        let json = #"{"title":"Film","source_name":"Source","index":1,"total_episodes":1,"play_time":3710,"total_time":7250,"save_time":0}"#
        var entry = try JSONDecoder().decode(WatchEntry.self, from: Data(json.utf8))
        let film = SavedFilm(id: "site+1", entry: entry)
        XCTAssertEqual(film.episodeLabel, "正片")
        XCTAssertEqual(film.timeLabel, "1:01:50 / 2:00:50")
        entry.index = 3
        entry.total_episodes = 12
        entry.total_time = nil
        entry.play_time = 65
        let series = SavedFilm(id: "site+2", entry: entry)
        XCTAssertEqual(series.episodeLabel, "第 3 集 / 共 12 集")
        XCTAssertEqual(series.timeLabel, "已看 01:05")
    }

    func testRecordIndexAndAccountKeys() throws {
        let json = #"{"title":"Film","source_name":"source","index":2,"total_episodes":12,"play_time":90,"total_time":180,"save_time":1700000000000}"#
        let record = try JSONDecoder().decode(WatchEntry.self, from: Data(json.utf8))
        XCTAssertEqual(record.episode, 1)
        XCTAssertEqual(record.progress, 0.5)
        let url = try XCTUnwrap(URL(string: "https://tv.example.org"))
        var a = Account(server: url, username: "guest", token: "old")
        let b = Account(server: url, username: "other", token: "old")
        let scope = a.scope
        a.token = "new"
        XCTAssertEqual(scope, a.scope)
        XCTAssertNotEqual(scope, b.scope)
    }
}
