import UIKit
import XCTest
@testable import MoonTVPlus

final class MoonUpgradeTests: XCTestCase {
    func testLongDescriptionMustReachTopBeforeANewPullCanCollapse() {
        let down = CGSize(width: 5, height: 480)
        for start: CGFloat in [1, 80, 420] {
            var scrolling = PanelDrag(distanceFromTop: start)
            scrolling.scrolled(to: 0)
            scrolling.scrolled(to: -25) // Rubber-band past the top in the same swipe.
            XCTAssertNil(scrolling.action(for: down, expanded: true))
        }

        let nextPull = PanelDrag(distanceFromTop: 0)
        XCTAssertEqual(nextPull.action(for: down, expanded: true), .collapse)
    }

    func testReversingDirectionWhileReadingDoesNotCollapsePanel() {
        var drag = PanelDrag(distanceFromTop: 0)
        drag.scrolled(to: 100)
        drag.scrolled(to: 0)
        XCTAssertNil(drag.action(for: CGSize(width: 0, height: 80), expanded: true))
    }

    func testPanelDragKeepsCompactActionsAndIgnoresSmallOrSidewaysPulls() {
        let drag = PanelDrag(distanceFromTop: 0)
        XCTAssertEqual(drag.action(for: CGSize(width: 4, height: -60), expanded: false), .expand)
        XCTAssertEqual(drag.action(for: CGSize(width: 4, height: 60), expanded: false), .close)
        XCTAssertNil(drag.action(for: CGSize(width: 0, height: 42), expanded: true))
        XCTAssertNil(drag.action(for: CGSize(width: 90, height: 60), expanded: true))
        XCTAssertNil(drag.action(for: CGSize(width: 0, height: -60), expanded: true))
    }

    func testPlaybackSpeedMigrationKeepsSupportedRates() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(PlaybackSpeed.options, [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2])
        PlaybackSpeed.migrateSavedRate(defaults: defaults)
        XCTAssertNil(defaults.object(forKey: "speed"))
        for rate in PlaybackSpeed.options + [2.5, 3] {
            defaults.set(rate, forKey: "speed")
            PlaybackSpeed.migrateSavedRate(defaults: defaults)
            XCTAssertEqual(defaults.double(forKey: "speed"), min(rate, 2))
        }
    }

    @MainActor
    func testLandscapeDirectionAndScrubbing() {
        XCTAssertEqual(LandscapeDirection.left.mask, .landscapeRight)
        XCTAssertEqual(LandscapeDirection.right.mask, .landscapeLeft)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: -10, width: 200, duration: 300), 0)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 8, width: 200, duration: 300), 0)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 108, width: 200, duration: 300), 150)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 208, width: 200, duration: 300), 300)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 220, width: 200, duration: 300), 300)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 20, width: 0, duration: 300), 0)
        XCTAssertEqual(PlayerScreen.scrubPosition(x: 20, width: 200, duration: 0), 0)
    }

    @MainActor
    func testSearchUsesNativeInteractivePopOnlyWhileVisible() throws {
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.loadViewIfNeeded()
        let page = UIViewController()
        let search = SearchInteractivePop.Controller()
        page.addChild(search)
        page.view.addSubview(search.view)
        search.didMove(toParent: page)
        navigation.pushViewController(page, animated: false)
        let pop = try XCTUnwrap(navigation.interactivePopGestureRecognizer)
        let original = pop.delegate
        pop.isEnabled = false
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        XCTAssertTrue(pop.isEnabled)
        XCTAssertTrue(pop.delegate === search)
        XCTAssertTrue(search.gestureRecognizerShouldBegin(pop))

        page.beginAppearanceTransition(false, animated: false)
        page.endAppearanceTransition()
        XCTAssertTrue(pop.delegate === original)
        XCTAssertFalse(pop.isEnabled)
    }

    func testSearchHistoryIsBoundedPersistentAndScoped() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = SearchHistory(scope: "alice", defaults: defaults)
        let other = SearchHistory(scope: "bob", defaults: defaults)
        other.record("private")
        for index in 0...20 { history.record("Film \(index)") }
        XCTAssertEqual(history.terms.count, 20)
        XCTAssertEqual(history.terms.last, "Film 1")
        history.record("  film 7\n")
        history.record("    ")
        XCTAssertEqual(history.terms.count, 20)
        XCTAssertEqual(history.terms.first, "film 7")
        XCTAssertFalse(history.terms.contains("Film 7"))
        XCTAssertEqual(SearchHistory(scope: "alice", defaults: defaults).terms, history.terms)
        history.remove("film 7")
        XCTAssertEqual(history.terms.first, "Film 20")
        history.clear()
        XCTAssertTrue(history.terms.isEmpty)
        XCTAssertEqual(other.terms, ["private"])
    }

    func testVideoAspectCycle() throws {
        let first = VideoAspect.original
        XCTAssertNil(first.ratio)
        XCTAssertEqual(first.next, .fill)
        XCTAssertNil(first.next.ratio)
        XCTAssertEqual(first.next.next, .wide)
        XCTAssertEqual(try XCTUnwrap(first.next.next.ratio), 16.0 / 9, accuracy: 0.001)
        XCTAssertEqual(first.next.next.next, .classic)
        XCTAssertEqual(try XCTUnwrap(first.next.next.next.ratio), 4.0 / 3, accuracy: 0.001)
        XCTAssertEqual(first.next.next.next.next, first)
    }

    @MainActor
    func testFeaturedCarouselOnlyTakesClearlyHorizontalPans() {
        XCTAssertFalse(FeaturedCarousel.horizontal(.zero))
        XCTAssertFalse(FeaturedCarousel.horizontal(CGPoint(x: 0, y: -20)))
        XCTAssertFalse(FeaturedCarousel.horizontal(CGPoint(x: -11, y: 10)))
        XCTAssertFalse(FeaturedCarousel.horizontal(CGPoint(x: 12, y: -10)))
        XCTAssertTrue(FeaturedCarousel.horizontal(CGPoint(x: 13, y: 10)))
        XCTAssertTrue(FeaturedCarousel.horizontal(CGPoint(x: -13, y: -10)))
        XCTAssertTrue(FeaturedCarousel.horizontal(CGPoint(x: -1, y: 0)))
    }

    @MainActor
    func testFeaturedCarouselOnlyHostsCurrentAndImmediateNeighbors() {
        XCTAssertEqual(FeaturedCarousel.slots(around: 0, count: 0), [])
        XCTAssertEqual(FeaturedCarousel.slots(around: 0, count: 1), [0])
        XCTAssertEqual(FeaturedCarousel.slots(around: 0, count: 2), [1, 0, 1])
        XCTAssertEqual(FeaturedCarousel.slots(around: 1, count: 2), [0, 1, 0])
        XCTAssertEqual(FeaturedCarousel.slots(around: 4, count: 5), [3, 4, 0])
        for count in 2...5 {
            for index in -10...10 {
                let slots = FeaturedCarousel.slots(around: index, count: count)
                let next = FeaturedCarousel.slots(around: slots[2], count: count)
                let previous = FeaturedCarousel.slots(around: slots[0], count: count)
                XCTAssertEqual(next[0], slots[1])
                XCTAssertEqual(previous[2], slots[1])
                XCTAssertEqual(next[1], slots[2])
                XCTAssertEqual(previous[1], slots[0])
            }
        }
    }

    func testLibrarySkeletonOnlyReplacesMissingContent() {
        XCTAssertEqual(LibraryContentState(hasContent: false, synced: nil), .loading)
        XCTAssertEqual(LibraryContentState(hasContent: false, synced: true), .empty)
        XCTAssertEqual(LibraryContentState(hasContent: false, synced: false), .failed)
        XCTAssertEqual(LibraryContentState(hasContent: true, synced: nil), .content)
        XCTAssertEqual(LibraryContentState(hasContent: true, synced: true), .content)
        XCTAssertEqual(LibraryContentState(hasContent: true, synced: false), .content)
    }

    @MainActor
    func testFeaturedCarouselWrapsInBothDirections() {
        XCTAssertEqual(FeaturedCarousel.index(-2, count: 5), 3)
        XCTAssertEqual(FeaturedCarousel.index(-1, count: 5), 4)
        XCTAssertEqual(FeaturedCarousel.index(4, count: 5), 4)
        XCTAssertEqual(FeaturedCarousel.index(5, count: 5), 0)
        XCTAssertEqual(FeaturedCarousel.index(6, count: 5), 1)
        XCTAssertEqual(FeaturedCarousel.index(-2, count: 2), 0)
        XCTAssertEqual(FeaturedCarousel.index(0, count: 1), 0)
    }

    @MainActor
    func testFeaturedPostersStayAdjacentWhileWrapping() {
        XCTAssertEqual(FeaturedCarousel.distance(0.5, count: 1), 0)
        for count in 2...5 {
            for cycle in -2...2 {
                let first = cycle * count
                for step in 1..<20 {
                    let progress = CGFloat(step) / 20
                    let page = CGFloat(first - 1) + progress
                    let outgoing = FeaturedCarousel.distance(CGFloat(count - 1) - page, count: count)
                    let incoming = FeaturedCarousel.distance(-page, count: count)
                    XCTAssertEqual(outgoing, -progress, accuracy: 0.0001)
                    XCTAssertEqual(incoming, 1 - progress, accuracy: 0.0001)
                }
                XCTAssertEqual(FeaturedCarousel.distance(-CGFloat(first), count: count), 0)
            }
        }
    }

    @MainActor
    func testPlayerPanelsAdaptToRotation() throws {
        let phone = CGSize(width: 844, height: 390)
        let tablet = CGSize(width: 1194, height: 834)
        for panel in [PlayerScreen.Panel.episodes, .sources, .speed, .more, .cast, .timer, .audio, .subtitles, .filtering] {
            XCTAssertEqual(try XCTUnwrap(panel.drawerWidth(in: phone)), 337.6, accuracy: 0.01)
            XCTAssertEqual(try XCTUnwrap(panel.drawerWidth(in: tablet)), 477.6, accuracy: 0.01)
            XCTAssertNil(panel.drawerWidth(in: CGSize(width: phone.height, height: phone.width)))
        }
        XCTAssertNil(PlayerScreen.Panel.skip.drawerWidth(in: phone))
        let pro = CGSize(width: 852, height: 393)
        XCTAssertEqual(try XCTUnwrap(PlayerScreen.Panel.more.drawerWidth(in: pro)), 340.8, accuracy: 0.01)
        XCTAssertEqual(PlayerScreen.Panel.contentInset(trailing: 59, orientation: .landscapeRight), 0)
        XCTAssertEqual(PlayerScreen.Panel.contentInset(trailing: 59, orientation: .landscapeLeft), 47)
        XCTAssertEqual(PlayerScreen.Panel.contentInset(trailing: 0, orientation: .landscapeLeft), 0)
    }

    func testEpisodePaginationTracksRotationAndOrdering() {
        let full = EpisodePagination(width: 350, total: 15, current: 14, reversed: false)
        XCTAssertEqual(full.pages, 1)
        XCTAssertEqual(full.currentPage, 0)
        let portrait = EpisodePagination(width: 350, total: 31, current: 30, reversed: false)
        XCTAssertEqual(portrait.pages, 3)
        XCTAssertEqual(portrait.currentPage, 2)
        let landscape = EpisodePagination(width: 704, total: 31, current: 30, reversed: false)
        XCTAssertEqual(landscape.pages, 1)
        XCTAssertEqual(landscape.currentPage, 0)
        let reversed = EpisodePagination(width: 350, total: 31, current: 0, reversed: true)
        XCTAssertEqual(reversed.currentPage, 2)
        XCTAssertEqual(EpisodePagination(width: 0, total: 0, current: 0, reversed: true).pages, 0)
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

    @MainActor
    func testVolumeHintRoundsSystemStepsToWholePercentages() {
        XCTAssertEqual(SystemVolume.hint(for: 0), "音量   0%")
        XCTAssertEqual(SystemVolume.hint(for: 0.0625), "音量   6%")
        XCTAssertEqual(SystemVolume.hint(for: 0.125), "音量   13%")
        XCTAssertEqual(SystemVolume.hint(for: 1), "音量   100%")
    }

    @MainActor
    func testVolumeDragUsesCurrentOutputAndClampsAtBothEnds() {
        XCTAssertEqual(SystemVolume.target(from: 0.25, delta: 0.125), 0.375)
        XCTAssertEqual(SystemVolume.target(from: 0.75, delta: -0.125), 0.625)
        XCTAssertEqual(SystemVolume.target(from: 0.25, delta: -0.5), 0)
        XCTAssertEqual(SystemVolume.target(from: 0.75, delta: 0.5), 1)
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

    func testFilmTitleNormalizationHandlesSeasonFormatsAndPunctuation() {
        let titles = ["黑镜 第四季", "黑镜第4季", "黑镜第四季", "黑镜Ｓ０４", "黑镜 Season 4", "黑镜 4季"]
        XCTAssertEqual(Set(titles.map(Film.normalized)).count, 1)
        XCTAssertEqual(Film.normalized("黑镜 第十二季"), Film.normalized("黑镜 S12"))
        XCTAssertEqual(Film.normalized("黑镜 第二十一季"), Film.normalized("黑镜 Season 21"))
        XCTAssertEqual(Film.normalized("哈利·波特与魔法石"), Film.normalized("哈利 波特与魔法石"))
        XCTAssertEqual(Film.normalized("Ａ：Ｂ－Ｃ"), Film.normalized("abc"))
        XCTAssertNotEqual(Film.normalized("A+B"), Film.normalized("AB"))
        XCTAssertNotEqual(Film.normalized("Cars 4"), Film.normalized("Car S04"))
        XCTAssertEqual(FilmTitle("黑镜 第四季").searchAlternative, "黑镜")
        XCTAssertEqual(FilmTitle("哈利·波特与魔法石").searchAlternative, "哈利波特与魔法石")
    }

    func testYearSuffixRequiresAnExactBaseTitle() {
        let movie = FilmTitle("哈利·波特与魔法石")
        XCTAssertEqual(FilmTitle("哈利·波特与魔法石2026").match(movie), .yearSuffix)
        XCTAssertNil(FilmTitle("哈利·波特与魔法石外传2026").match(movie))
        XCTAssertNil(FilmTitle("哈利·波特与魔法石2026").match(FilmTitle("哈利·波特与魔法石2025")))
        XCTAssertEqual(FilmTitle("19172026").match(FilmTitle("1917")), .yearSuffix)
        XCTAssertEqual(FilmTitle("黑镜 S042026").match(FilmTitle("黑镜 第四季")), .yearSuffix)
        XCTAssertEqual(Film.normalized("１９１７"), "1917")
        XCTAssertEqual(Film.normalized("1984"), "1984")
        XCTAssertNil(FilmTitle("1984").withoutYearSuffix)
        XCTAssertNotEqual(Film.normalized("1917"), Film.normalized("19172026"))
    }

    func testGroupingRequiresAnUnsuffixedTitleInTheSameYear() throws {
        let json = """
        [{"title":"哈利·波特与魔法石2026","source":"one","id":"7","year":"2001"},
         {"title":"哈利波特与魔法石","source":"two","id":"8","year":"2001"},
         {"title":"哈利波特与魔法石2026","source":"one","id":"9","year":"2024"},
         {"title":"哈利波特与魔法石2025","source":"two","id":"10","year":"2024"}]
        """
        let result = Film.grouped(try JSONDecoder().decode([Video].self, from: Data(json.utf8)))
        XCTAssertEqual(result.map { $0.sources.count }, [2, 1, 1])
        XCTAssertEqual(result.first?.sources.map(\.key), ["one+7", "two+8"])
        XCTAssertEqual(result.first?.title, "哈利波特与魔法石")
    }

    func testGroupingAndHistoryKeepSeasonsAndYearsSeparate() throws {
        let json = """
        [{"title":"黑镜 第四季","source":"one","id":"1","year":2017},
         {"title":"黑镜 S04","source":"two","id":"2","year":2017},
         {"title":"黑镜第三季","source":"three","id":"3","year":2017},
         {"title":"黑镜第4季","source":"four","id":"4","year":2020}]
        """
        let videos = try JSONDecoder().decode([Video].self, from: Data(json.utf8))
        let films = Film.grouped(videos)
        XCTAssertEqual(films.map { $0.sources.count }, [2, 1, 1])
        let film = try XCTUnwrap(films.first)
        var entry = WatchEntry(videos[1])
        XCTAssertTrue(film.matches(entry))
        entry.title = "黑镜第四季2026"
        XCTAssertTrue(film.matches(entry))
        XCTAssertFalse(film.matches(WatchEntry(videos[2])))
        XCTAssertFalse(film.matches(WatchEntry(videos[3])))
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

    private func catalogPage(_ ids: Int...) throws -> CatalogResult {
        let entries = ids.map { ["id": String($0), "title": "Film \($0)"] }
        let data = try JSONSerialization.data(withJSONObject: ["items": entries])
        return try JSONDecoder().decode(CatalogResult.self, from: data)
    }

    func testReturningToBrowseKeepsFivePagesAndResumesAtNextOffset() throws {
        let request = BrowsePages.Request(filter: BrowseFilter(channel: .movie), routes: DoubanRoutes())
        var pages = BrowsePages()
        let first = try XCTUnwrap(pages.firstPage(for: request, cached: []))
        pages.finish(first, page: try catalogPage(1, 2))
        for start in [2, 4, 6, 8] {
            let load = try XCTUnwrap(pages.nextPage(for: request, start: start))
            pages.finish(load, page: try catalogPage(start + 1, start + 2))
        }
        for _ in 0..<3 {
            XCTAssertNil(pages.firstPage(for: request, cached: []))
            XCTAssertEqual(pages.films.map(\.douban), (1...10).map(String.init))
            XCTAssertEqual(pages.nextStart, 10)
        }
        let sixth = try XCTUnwrap(pages.nextPage(for: request, start: 10))
        pages.finish(sixth, page: try catalogPage(10, 11))
        XCTAssertEqual(pages.films.count, 11)
        XCTAssertEqual(pages.nextStart, 12)
    }

    func testBrowseRestartsCancelledPageAndIgnoresLateCompletion() throws {
        let request = BrowsePages.Request(filter: BrowseFilter(channel: .tv), routes: DoubanRoutes())
        var pages = BrowsePages()
        let cached = try catalogPage(9).films
        let initial = try XCTUnwrap(pages.firstPage(for: request, cached: cached))
        pages.finish(initial)
        XCTAssertEqual(pages.films, cached)
        let resumed = try XCTUnwrap(pages.firstPage(for: request, cached: cached))
        pages.finish(resumed, page: try catalogPage(1))

        let interrupted = try XCTUnwrap(pages.nextPage(for: request, start: 1))
        XCTAssertNil(pages.firstPage(for: request, cached: cached))
        let retry = try XCTUnwrap(pages.nextPage(for: request, start: 1))
        pages.finish(interrupted, page: try catalogPage(99))
        XCTAssertEqual(pages.pending, retry)
        pages.finish(retry, error: "offline")
        XCTAssertEqual(pages.failure?.start, 1)
        XCTAssertEqual(pages.nextStart, 1)
        let next = try XCTUnwrap(pages.nextPage(for: request, start: 1))
        pages.finish(next, page: try catalogPage(2))
        XCTAssertEqual(pages.films.map(\.douban), ["1", "2"])
        XCTAssertNil(pages.failure)
    }

    func testBrowseRefreshAndFilterOrRouteChanges() throws {
        var filter = BrowseFilter(channel: .show)
        let request = BrowsePages.Request(filter: filter, routes: DoubanRoutes())
        var pages = BrowsePages()
        let first = try XCTUnwrap(pages.firstPage(for: request, cached: []))
        pages.finish(first, page: try catalogPage(1, 2))
        let refresh = try XCTUnwrap(pages.firstPage(for: request, refresh: true, cached: []))
        XCTAssertNil(pages.nextStart)
        pages.finish(refresh)
        XCTAssertEqual(pages.nextStart, 2)
        let retry = try XCTUnwrap(pages.firstPage(for: request, refresh: true, cached: []))
        pages.finish(retry, page: try catalogPage(3))
        XCTAssertEqual(pages.films.map(\.douban), ["3"])

        var routes = DoubanRoutes()
        routes.primary.kind = .server
        let rerouted = BrowsePages.Request(filter: filter, routes: routes)
        let old = try XCTUnwrap(pages.firstPage(for: rerouted, cached: []))
        XCTAssertNil(pages.nextStart)
        filter.section = 1
        let filtered = BrowsePages.Request(filter: filter, routes: routes)
        let current = try XCTUnwrap(pages.firstPage(for: filtered, cached: []))
        pages.finish(current, page: try catalogPage())
        pages.finish(old, error: "stale")
        XCTAssertNil(pages.failure)
        XCTAssertTrue(pages.films.isEmpty)
        XCTAssertNil(pages.firstPage(for: filtered, cached: []))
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
