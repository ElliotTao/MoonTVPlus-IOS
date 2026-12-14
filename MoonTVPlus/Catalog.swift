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
}

private struct CatalogItem: Decodable {
    let id: String
    let title: String
    let year: String
    let poster: String
    let rate: String
    enum CodingKeys: String, CodingKey { case id, title, year, poster, rate }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func field(_ key: CodingKeys) -> String {
            if let text = try? box.decode(String.self, forKey: key) { return text.trimmed }
            if let number = try? box.decode(Int.self, forKey: key) { return String(number) }
            return ""
        }
        id = field(.id)
        title = field(.title)
        year = field(.year)
        poster = field(.poster)
        rate = field(.rate)
    }
}
private struct CatalogResult: Decodable { let list: [CatalogItem] }
private struct Suggestions: Decodable { let data: [CatalogItem] }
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
    func browse(_ filter: BrowseFilter, start: Int = 0) async throws -> [Film] {
        if filter.calendar {
            let schedule = try await get("bangumi/calendar", as: [Schedule].self)
            let items = schedule.first { $0.weekday.id == filter.day }?.items ?? []
            return items.map { series in
                let title = (series.name_cn ?? "").isEmpty ? series.name : (series.name_cn ?? series.name)
                let poster = series.images?["large"] ?? series.images?["common"] ?? series.images?["medium"] ?? ""
                let rate = series.rating?.score.map { String(format: "%.1f", $0) } ?? ""
                return Film(id: String(series.id), title: title, poster: poster,
                            year: String((series.air_date ?? "").prefix(4)), rate: rate, anime: true)
            }
        }
        let path = filter.section == 0 ? "douban/categories" : "douban/recommends"
        let result = try await get(path, query: filter.query(start: start), as: CatalogResult.self)
        return result.list.filter { !$0.id.isEmpty && !$0.title.isEmpty }.map {
            Film(id: $0.id, title: $0.title, poster: $0.poster, year: $0.year, rate: $0.rate)
        }
    }

    func sources(for film: Film) async throws -> [Video] {
        if film.sources.count > 1 { return film.sources }
        return try await refreshedSources(for: film, keeping: nil)
    }

    func refreshedSources(for film: Film, keeping current: Video?) async throws -> [Video] {
        let found = try await search(film.title)
        let matches = found.filter { Film.normalized($0.title) == Film.normalized(film.title) }
        var result = matches.filter { $0.year == film.year }
        if result.isEmpty {
            result = film.year.isEmpty && Set(matches.map(\.year)).count == 1
                ? matches : matches.filter { $0.year.isEmpty }
        }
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
            let suggestions = try? await get("douban/search", query: ["q":film.title], as: Suggestions.self)
            let matches = suggestions?.data.filter { Film.normalized($0.title) == Film.normalized(film.title) } ?? []
            id = matches.first { $0.year == film.year }?.id ?? (matches.count == 1 && film.year.isEmpty ? matches[0].id : "")
        }
        guard !id.isEmpty || !film.bangumi.isEmpty else { return result }
        let path = film.bangumi.isEmpty ? "douban/detail" : "bangumi/subject"
        let subject = try? await get(path, query: ["id":film.bangumi.isEmpty ? id : film.bangumi], as: Subject.self)
        if let names = subject?.directors?.compactMap(\.name), !names.isEmpty { result.director = names.joined(separator: "、") }
        if let names = subject?.actors?.compactMap(\.name), !names.isEmpty { result.cast = names.joined(separator: "、") }
        result.intro = subject?.intro ?? subject?.summary ?? result.intro
        return result
    }
}
