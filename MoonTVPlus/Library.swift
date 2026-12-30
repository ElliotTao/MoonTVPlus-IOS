import SwiftUI
import CryptoKit

extension Account {
    var scope: String {
        SHA256.hash(data: Data((server.absoluteString + "\n" + username).utf8))
            .map { String(format: "%02x", $0) }.joined()
    }
}

struct WatchEntry: Codable {
    var title: String
    var source_name: String
    var cover: String?
    var year: String?
    var total_episodes: Int?
    var search_title: String?
    var vod_remarks: String?
    var origin: String? = "vod"
    var index: Int?
    var play_time: Double?
    var total_time: Double?
    var save_time: Double
    var episode: Int { max(0, (index ?? 1) - 1) }
    var progress: Double { min(1, max(0, (play_time ?? 0) / max(1, total_time ?? 0))) }

    init(_ video: Video) {
        title = video.title
        source_name = video.sourceName
        year = video.year
        cover = video.poster
        total_episodes = video.episodes.count
        search_title = video.title
        vod_remarks = video.remarks
        save_time = floor(Date().timeIntervalSince1970 * 1000)
    }
}

struct SkipSettings: Codable, Equatable {
    var enable = false
    var intro_time = 0.0
    var outro_time = 0.0
}

struct Film: Hashable, Identifiable {
    var id: String
    var title: String
    var poster: String
    var year: String
    var rate = ""
    var douban = ""
    var bangumi = ""
    var sources: [Video] = []
    var first: Video? { sources.first }

    init(_ video: Video, choices: [Video]? = nil) {
        id = video.key
        title = video.title
        poster = video.poster
        year = video.year
        douban = video.douban
        sources = choices ?? [video]
    }

    init(id: String, title: String, poster: String, year: String, rate: String, anime: Bool = false) {
        self.id = (anime ? "anime:" : "douban:") + id
        self.title = title
        self.year = year
        self.poster = poster
        self.rate = rate
        if anime { bangumi = id } else { douban = id }
    }

    static func normalized(_ title: String) -> String {
        FilmTitle(title).normalized
    }

    static func grouped(_ results: [Video]) -> [Film] {
        struct Key: Hashable {
            let title: String
            let year: String
        }
        let titles = results.map { FilmTitle($0.title) }
        let keys = zip(titles, results).map { Key(title: $0.normalized, year: $1.year) }
        let originals = Dictionary(zip(keys, results), uniquingKeysWith: { first, _ in first })
        var indices = [Key: Int]()
        var films = [Film]()
        for (index, video) in results.enumerated() {
            var key = keys[index]
            // Only a real, same-year result can anchor a suffix variant.
            if let base = titles[index].withoutYearSuffix {
                let candidate = Key(title: base, year: video.year)
                if originals[candidate] != nil { key = candidate }
            }
            if let group = indices[key] {
                films[group].sources.append(video)
            } else {
                indices[key] = films.count
                var film = Film(video)
                film.title = originals[key]?.title ?? video.title
                films.append(film)
            }
        }
        return films
    }

    func matches(_ entry: WatchEntry) -> Bool {
        (entry.year ?? "") == year && FilmTitle(entry.title).match(FilmTitle(title)) != nil
    }
}

struct SavedFilm: Identifiable {
    let id: String
    let entry: WatchEntry
    var film: Film { Film(Video(key: id, entry: entry)) }
}

enum LibraryContentState: Equatable {
    case loading, content, empty, failed

    init(hasContent: Bool, synced: Bool?) {
        if hasContent { self = .content }
        else if let synced { self = synced ? .empty : .failed }
        else { self = .loading }
    }
}

private struct Snapshot: Codable {
    var history = [String: WatchEntry]()
    var favorites = [String: WatchEntry]()
    var skips = [String: SkipSettings]()
    var pending = Set<String>()
    var dirtySkips = Set<String>()
}

private struct RecordRequest: Encodable { let key: String; let record: WatchEntry }
private struct FavoriteRequest: Encodable { let key: String; let favorite: WatchEntry }
private struct SkipRequest: Encodable { let key: String; let config: SkipSettings }
private struct ResultStatus: Decodable { let success: Bool }
private struct OptionalItem<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

@MainActor
final class Library: ObservableObject {
    let api: MoonAPI
    let scope: String
    private var storageKey: String { "library." + scope }
    @Published private var state = Snapshot()
    @Published private var historySynced: Bool?
    @Published private var favoritesSynced: Bool?
    @Published var notice: String?
    private var uploading = Set<String>()
    private var removing = Set<String>()
    private var revision = 0
    private var refreshing = false
    private var needsMerge = Set<String>()

    init(api: MoonAPI, scope: String) {
        self.api = api
        self.scope = scope
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let stored = try? JSONDecoder().decode(Snapshot.self, from: data) {
            state = stored
            needsMerge = state.pending
        }
    }

    private func persist() {
        revision += 1
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: storageKey) }
    }

    private func list(_ entries: [String: WatchEntry]) -> [SavedFilm] {
        entries.compactMap { key, value in
            guard key.contains("+"), value.origin != "live" else { return nil }
            return SavedFilm(id: key, entry: value)
        }.sorted { $0.entry.save_time > $1.entry.save_time }
    }

    var records: [SavedFilm] { list(state.history) }
    var favorites: [SavedFilm] { list(state.favorites) }
    var historyState: LibraryContentState {
        LibraryContentState(hasContent: hasItems(state.history), synced: historySynced)
    }
    var favoriteState: LibraryContentState {
        LibraryContentState(hasContent: hasItems(state.favorites), synced: favoritesSynced)
    }
    private func hasItems(_ entries: [String: WatchEntry]) -> Bool {
        entries.contains { $0.key.contains("+") && $0.value.origin != "live" }
    }

    private func match(_ film: Film, in entries: [String: WatchEntry]) -> SavedFilm? {
        if let key = film.first?.key, let entry = entries[key] { return SavedFilm(id: key, entry: entry) }
        return list(entries).first { film.matches($0.entry) }
    }

    func history(_ film: Film) -> SavedFilm? { match(film, in: state.history) }
    func favorite(_ film: Film) -> SavedFilm? { match(film, in: state.favorites) }
    func skip(_ video: Video) -> SkipSettings { state.skips[video.key] ?? SkipSettings() }

    func refresh() async {
        guard !refreshing, api.account?.scope == scope else { return }
        refreshing = true
        defer { refreshing = false }
        if historySynced == false { historySynced = nil }
        if favoritesSynced == false { favoritesSynced = nil }
        let start = revision
        async let history = try? api.get("playrecords", as: [String: OptionalItem<WatchEntry>].self)
        async let favorites = try? api.get("favorites", as: [String: OptionalItem<WatchEntry>].self)
        async let skips = try? api.get("skipconfigs", as: [String: OptionalItem<SkipSettings>].self)
        let (h, f, s) = await (history, favorites, skips)
        guard api.account?.scope == scope else { return }
        guard !Task.isCancelled else {
            if historySynced == nil { historySynced = false }
            if favoritesSynced == nil { favoritesSynced = false }
            return
        }
        historySynced = h != nil
        favoritesSynced = f != nil
        if start == revision {
            if let h {
                var remote = h.compactMapValues(\.value)
                for key in state.pending {
                    if let entry = state.history[key], entry.save_time > (remote[key]?.save_time ?? 0) {
                        remote[key] = entry
                    } else { state.pending.remove(key) }
                }
                needsMerge.removeAll()
                state.history = remote
            }
            if let f { state.favorites = f.compactMapValues(\.value) }
            if let s {
                var merged = s.compactMapValues(\.value)
                for key in state.dirtySkips { merged[key] = state.skips[key] }
                state.skips = merged
            }
            persist()
        }
        if h != nil { for key in state.pending { flush(key) } }
        for key in state.dirtySkips { flush(key) }
    }

    private func send<T: Encodable>(_ path: String, _ body: T) async throws {
        guard api.account?.scope == scope else { throw CancellationError() }
        let response = try await api.get(path, method: "POST", data: JSONEncoder().encode(body), as: ResultStatus.self)
        if !response.success { throw AppError.message("同步失败，请稍后重试") }
    }

    func toggleFavorite(_ film: Film) async throws {
        if let item = favorite(film) {
            try await delete("favorites", key: item.id)
            state.favorites[item.id] = nil
        } else {
            let source: Video
            if let choice = film.first ?? history(film)?.film.first {
                source = choice
            } else {
                guard let choice = try await api.sources(for: film).first else { throw AppError.message("暂无匹配片源") }
                source = choice
            }
            let video = source.episodes.isEmpty ? try await api.detail(source) : source
            var entry = WatchEntry(video)
            if video.poster.isEmpty { entry.cover = film.poster }
            try await send("favorites", FavoriteRequest(key: source.key, favorite: entry))
            state.favorites[source.key] = entry
        }
        persist()
    }

    private func delete(_ path: String, key: String) async throws {
        guard api.account?.scope == scope, key.contains("+"), !key.isEmpty else { throw CancellationError() }
        let response = try await api.get(path, query: ["key": key], method: "DELETE", as: ResultStatus.self)
        if !response.success { throw AppError.message("删除失败，请稍后重试") }
    }

    func remove(_ key: String) async throws {
        guard removing.insert(key).inserted else { return }
        defer { removing.remove(key) }
        while uploading.contains(key) { try await Task.sleep(nanoseconds: 50_000_000) }
        try await delete("playrecords", key: key)
        state.history[key] = nil
        state.pending.remove(key)
        needsMerge.remove(key)
        persist()
    }

    func save(_ video: Video, index: Int, time: Double, duration: Double) {
        guard time.isFinite, duration.isFinite, duration > 0, time >= 0,
              !removing.contains(video.key), api.account?.scope == scope else { return }
        var entry = WatchEntry(video)
        entry.index = index + 1
        entry.play_time = time
        entry.total_time = duration
        state.history[video.key] = entry
        state.pending.insert(video.key)
        persist()
        flush(video.key)
    }

    func saveSkip(_ video: Video, settings: SkipSettings) {
        state.skips[video.key] = settings
        state.dirtySkips.insert(video.key)
        persist()
        flush(video.key)
    }

    // Serialize writes per source. A later seek must win over a slow periodic upload.
    private func flush(_ key: String) {
        guard !removing.contains(key), uploading.insert(key).inserted else { return }
        Task {
            defer { uploading.remove(key) }
            do {
                if needsMerge.contains(key) {
                    let all = try await api.get("playrecords", as: [String: OptionalItem<WatchEntry>].self)
                    if let remote = all[key]?.value, remote.save_time > (state.history[key]?.save_time ?? 0) {
                        state.history[key] = remote
                        state.pending.remove(key)
                        persist()
                    }
                    needsMerge.remove(key)
                }
                while !removing.contains(key), api.account?.scope == scope {
                    if state.pending.contains(key), let entry = state.history[key] {
                        try await send("playrecords", RecordRequest(key: key, record: entry))
                        if state.history[key]?.save_time == entry.save_time { state.pending.remove(key) }
                    } else if state.dirtySkips.contains(key), let settings = state.skips[key] {
                        try await send("skipconfigs", SkipRequest(key: key, config: settings))
                        if state.skips[key] == settings { state.dirtySkips.remove(key) }
                    } else { break }
                    persist()
                }
            } catch {
                if state.pending.contains(key) { needsMerge.insert(key) }
            }
        }
    }
}
