import Foundation

enum Channel: String, CaseIterable, Identifiable {
    case home = "首页", movie = "电影", tv = "剧集", anime = "动漫", show = "综艺"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "house"
        case .movie: return "film"
        case .tv: return "tv"
        case .anime: return "face.smiling"
        case .show: return "music.mic"
        }
    }
    var heading: String { self == .anime ? "新番放送" : "热门" + rawValue }
    var sections: [String] { self == .anime ? ["每日放送", "番剧", "动画电影"] : ["热门", "全部"] }
}

struct BrowseFilter: Hashable {
    let channel: Channel
    var section = 0
    var day = (Calendar.current.component(.weekday, from: Date()) + 5) % 7 + 1
    var values: [String: String] = [:]
    var calendar: Bool { channel == .anime && section == 0 }
    var movie: Bool { channel == .movie || (channel == .anime && section == 2) }
    var filters: [(String, String, [String])] {
        let current = Calendar.current.component(.year, from: Date())
        let years = (0...10).map { String(current - $0) } + stride(from: current / 10 * 10, through: 1960, by: -10).map { "\($0)年代" } + ["更早"]
        let genre: String
        switch channel {
        case .show: genre = "真人秀 脱口秀 音乐 歌舞"
        case .tv: genre = "喜剧 爱情 悬疑 武侠 古装 家庭 犯罪 科幻 恐怖 历史 战争 动作 冒险 传记 剧情 奇幻 惊悚 灾难 歌舞 音乐"
        default: genre = "喜剧 爱情 动作 科幻 悬疑 犯罪 惊悚 冒险 音乐 历史 奇幻 恐怖 战争 传记 歌舞 武侠 情色 灾难 西部 纪录片 短片"
        }
        var result = [(String, String, [String])]()
        if channel != .anime { result.append(("category", "类型", genre.components(separatedBy: " "))) }
        result.append(("region", "地区", "华语 欧美 国外 中国大陆 中国香港 中国台湾 韩国 日本 美国 英国 法国 德国 意大利 西班牙 印度 泰国 俄罗斯 加拿大 澳大利亚 爱尔兰 瑞典 巴西 丹麦".components(separatedBy: " ")))
        result.append(("year", "年份", years))
        if !movie { result.append(("platform", "平台", "腾讯视频 爱奇艺 优酷 湖南卫视 Netflix HBO BBC NHK CBS NBC tvN".components(separatedBy: " "))) }
        result.append(("label", "标签", "经典 青春 治愈 励志 国漫 恋爱 魔幻 科幻 悬疑 热血 冒险 校园 运动 历史 黑色幽默 恶搞 亲情 成长".components(separatedBy: " ")))
        result.append(("sort", "排序", ["综合排序","近期热度","最新上映","高分优先"]))
        return result
    }

    func query(start: Int) -> [String: String] {
        var query = ["kind": movie ? "movie" : "tv", "limit": "25", "start": String(start)]
        if section == 0 {
            let group = channel == .show ? "show" : "tv"
            query["category"] = movie ? "热门" : group
            query["type"] = movie ? "全部" : group
        } else {
            query.merge(values) { _, new in new }
            query["sort"] = ["综合排序":"T", "近期热度":"U", "最新上映":"R", "高分优先":"S"][values["sort"] ?? ""]
            if channel == .anime { query["category"] = "动画" }
            if !movie { query["format"] = channel == .show ? "综艺" : "电视剧" }
        }
        return query
    }

    func doubanURL(start: Int) throws -> URL {
        let q = query(start: start)
        let kind = movie ? "movie" : "tv"
        if section == 0 {
            return try doubanEndpoint("subject/recent_hot/" + kind, q.filter { $0.key != "kind" })
        }
        let selected = ["类型": q["category"], "形式": q["format"], "地区": q["region"]].compactMapValues { $0 }
        let tags = [q["category"] ?? q["format"], q["label"], q["region"], q["year"], q["platform"]]
        var params = ["refresh": "0", "start": String(start), "count": q["limit"] ?? "25",
                      "selected_categories": String(decoding: try JSONEncoder().encode(selected), as: UTF8.self),
                      "uncollect": "false", "score_range": "0,10",
                      "tags": tags.compactMap { $0 }.joined(separator: ",")]
        if let sort = q["sort"], sort != "T" { params["sort"] = sort }
        return try doubanEndpoint(kind + "/recommend", params)
    }
}

private func doubanEndpoint(_ path: String, _ query: [String: String] = [:]) throws -> URL {
    var parts = URLComponents()
    parts.scheme = "https"
    parts.host = "m.douban.com"
    parts.path = "/rexxar/api/v2/" + path
    if !query.isEmpty {
        parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
    return try parts.requestURL()
}

private struct CatalogItem: Decodable {
    let id: String
    let title: String
    let year: String
    let poster: String
    let rate: String
    let type: String
    enum CodingKeys: String, CodingKey { case id, title, year, poster, rate, type, pic, rating, card_subtitle }
    struct Picture: Decodable { let normal: String?; let large: String? }
    struct Rating: Decodable { let value: Double? }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func field(_ key: CodingKeys) -> String {
            if let text = try? box.decode(String.self, forKey: key) { return text.trimmed }
            if let number = try? box.decode(Int.self, forKey: key) { return String(number) }
            return ""
        }
        id = field(.id)
        title = field(.title)
        type = field(.type)
        let subtitle = field(.card_subtitle)
        let range = subtitle.range(of: #"\d{4}"#, options: .regularExpression)
        year = field(.year).isEmpty ? (range.map { String(subtitle[$0]) } ?? "") : field(.year)
        let pic = try? box.decode(Picture.self, forKey: .pic)
        poster = [field(.poster), pic?.normal ?? "", pic?.large ?? ""].first { !$0.isEmpty } ?? ""
        let rating = try? box.decode(Rating.self, forKey: .rating)
        rate = rating?.value.map { String(format: "%.1f", $0) } ?? field(.rate)
    }
}

struct CatalogResult: Decodable {
    let films: [Film]
    private let received: Int?

    init(schedule: [Film]) {
        films = schedule
        received = nil
    }

    // The first recommendation page can report total=8 even when start=8 has more.
    // Count all entries in the offset, including non-film cards and duplicates.
    func nextStart(after start: Int, added: Int) -> Int? {
        guard let received, added > 0 else { return nil }
        return start + received
    }

    enum CodingKeys: String, CodingKey { case list, items }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let items = try box.decode([CatalogItem].self, forKey: box.contains(.list) ? .list : .items)
        received = items.count
        var seen = Set<String>()
        films = items.compactMap { item in
            guard !item.id.isEmpty, !item.title.isEmpty, ["", "movie", "tv"].contains(item.type),
                  seen.insert(item.id).inserted else { return nil }
            return Film(id: item.id, title: item.title, poster: item.poster, year: item.year, rate: item.rate)
        }
    }
}
private struct Suggestions: Decodable {
    let data: [CatalogItem]
    enum CodingKeys: String, CodingKey { case data }
    init(from decoder: Decoder) throws {
        if let items = try? decoder.singleValueContainer().decode([CatalogItem].self) { data = items }
        else { data = try decoder.container(keyedBy: CodingKeys.self).decode([CatalogItem].self, forKey: .data) }
    }
}

// Keep only the first, unfiltered hot page for each channel and account.
private struct HotPage: Codable {
    struct Entry: Codable {
        let id, title, poster, year, rate: String
    }
    let saved: Date
    let entries: [Entry]
    init(films: [Film]) {
        saved = Date()
        entries = films.prefix(25).map {
            Entry(id: $0.douban, title: $0.title, poster: $0.poster, year: $0.year, rate: $0.rate)
        }
    }
    var films: [Film] {
        guard Date().timeIntervalSince(saved) < 7 * 86400 else { return [] }
        return entries.map { Film(id: $0.id, title: $0.title, poster: $0.poster, year: $0.year, rate: $0.rate) }
    }
}
private struct Schedule: Decodable {
    struct Day: Decodable { let id: Int }
    struct Series: Decodable {
        struct Rating: Decodable { let score: Double? }
        let id: Int
        let name: String
        let name_cn: String?
        let images: [String: String]?
        let air_date: String?
        let rating: Rating?
    }
    let weekday: Day
    let items: [Series]
}

struct Credits {
    var director = ""
    var cast = ""
    var intro = ""
    var empty: Bool { director.isEmpty && cast.isEmpty && intro.isEmpty }
    init(_ video: Video? = nil) {
        director = video?.directors ?? ""
        cast = video?.actors ?? ""
        intro = video?.synopsis ?? ""
    }
}

private struct Subject: Decodable {
    struct Person: Decodable { let name: String? }
    let intro: String?
    let summary: String?
    let directors: [Person]?
    let actors: [Person]?
}

extension MoonAPI {
    private func hotKey(_ filter: BrowseFilter) -> String? {
        guard let account, filter.section == 0, !filter.calendar else { return nil }
        return "hot." + account.scope + "." + filter.channel.id
    }

    func cachedHotPage(_ filter: BrowseFilter) -> [Film] {
        guard let key = hotKey(filter), let data = UserDefaults.standard.data(forKey: key),
              let page = try? JSONDecoder().decode(HotPage.self, from: data) else { return [] }
        return page.films
    }

    func browse(_ filter: BrowseFilter, start: Int = 0) async throws -> [Film] {
        try await browsePage(filter, start: start).films
    }

    func browsePage(_ filter: BrowseFilter, start: Int) async throws -> CatalogResult {
        if filter.calendar {
            let schedule = try await get("bangumi/calendar", as: [Schedule].self)
            let items = schedule.first { $0.weekday.id == filter.day }?.items ?? []
            return CatalogResult(schedule: items.map { series in
                let title = (series.name_cn ?? "").isEmpty ? series.name : (series.name_cn ?? series.name)
                let poster = series.images?["large"] ?? series.images?["common"] ?? series.images?["medium"] ?? ""
                let rate = series.rating?.score.map { String(format: "%.1f", $0) } ?? ""
                return Film(id: String(series.id), title: title, poster: poster,
                            year: String((series.air_date ?? "").prefix(4)), rate: rate, anime: true)
            })
        }
        let query = filter.query(start: start)
        let path = filter.section == 0 ? "categories" : "recommends"
        let target = try filter.doubanURL(start: start)
        let result: CatalogResult = try await doubanRequest(path, query: query, target: target) { page in
            !page.films.isEmpty || start > 0 || filter.section != 0
        }
        if start == 0, let key = hotKey(filter), !result.films.isEmpty,
           let data = try? JSONEncoder().encode(HotPage(films: result.films)) {
            UserDefaults.standard.set(data, forKey: key)
        }
        return result
    }

    func sources(for film: Film) async throws -> [Video] {
        if film.sources.count > 1 { return film.sources }
        return try await refreshedSources(for: film, keeping: nil)
    }

    private func sourceSearch(_ query: String) async throws -> Result<[Video], Error> {
        do { return .success(try await search(query)) }
        catch AppError.expired { throw AppError.expired }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return .failure(error)
        }
    }

    private func sourceCandidates(for film: Film, title: FilmTitle) async throws -> [Video] {
        let original = film.title.trimmed
        guard !original.isEmpty else { return [] }
        guard film.sources.isEmpty, !film.douban.isEmpty else { return try await search(original) }
        let alternative = title.searchAlternative
        guard !alternative.isEmpty, alternative != original.lowercased() else { return try await search(original) }

        async let primary = sourceSearch(original)
        async let secondary = sourceSearch(alternative)
        switch try await (primary, secondary) {
        case let (.success(first), .success(second)): return first + second
        case let (.success(videos), _), let (_, .success(videos)): return videos
        case let (.failure(error), .failure): throw error
        }
    }

    func refreshedSources(for film: Film, keeping current: Video?) async throws -> [Video] {
        let title = FilmTitle(film.title)
        let found = try await sourceCandidates(for: film, title: title)
        try Task.checkCancellation()
        var groups = [FilmTitle.Match: [Video]]()
        for video in found {
            let sameDouban = !film.douban.isEmpty && film.douban != "0" && video.douban == film.douban
            if let match = FilmTitle(video.title).match(title, sameDouban: sameDouban) {
                groups[match, default: []].append(video)
            }
        }
        let matches = FilmTitle.Match.allCases.flatMap { groups[$0] ?? [] }
        let undated = matches.filter { $0.year.isEmpty }
        var result: [Video]
        if film.year.isEmpty {
            result = Set(matches.map(\.year)).count == 1 ? matches : undated
        } else {
            result = matches.filter { $0.year == film.year } + undated
        }
        var seen = Set<String>()
        result = result.filter { seen.insert($0.id).inserted }
        // A source can still be playable even if it drops out of the latest search.
        if let current, !result.contains(where: { $0.id == current.id }) {
            result.insert(current, at: 0)
        }
        return result
    }

    func credits(for film: Film) async -> Credits {
        var result = Credits(film.first)
        var id = film.douban == "0" ? "" : film.douban
        if id.isEmpty && film.bangumi.isEmpty {
            var parts = URLComponents(string: "https://movie.douban.com/j/subject_suggest")!
            parts.queryItems = [URLQueryItem(name: "q", value: film.title)]
            let suggestions: Suggestions? = try? await doubanRequest("search", query: ["q":film.title], target: parts.requestURL())
            let matches = suggestions?.data.filter { Film.normalized($0.title) == Film.normalized(film.title) } ?? []
            id = matches.first { $0.year == film.year }?.id ?? (matches.count == 1 && film.year.isEmpty ? matches[0].id : "")
        }
        guard !id.isEmpty || !film.bangumi.isEmpty else { return result }
        let subject: Subject?
        if film.bangumi.isEmpty {
            subject = try? await doubanRequest("detail", query: ["id":id], target: doubanEndpoint("subject/" + id)) { (item: Subject) in
                item.intro != nil || item.summary != nil || item.directors != nil || item.actors != nil
            }
        } else {
            subject = try? await get("bangumi/subject", query: ["id":film.bangumi], as: Subject.self)
        }
        if let names = subject?.directors?.compactMap(\.name), !names.isEmpty { result.director = names.joined(separator: "、") }
        if let names = subject?.actors?.compactMap(\.name), !names.isEmpty { result.cast = names.joined(separator: "、") }
        result.intro = subject?.intro ?? subject?.summary ?? result.intro
        return result
    }
}
