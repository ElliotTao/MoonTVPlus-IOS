import Foundation

enum AppError: LocalizedError {
    case message(String)
    case expired

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        case .expired: return "登录已过期，请重新登录"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

func playbackClock(_ value: Double) -> String {
    let s = Int(max(0, min(value, 3599999)))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
        : String(format: "%02d:%02d", s / 60, s % 60)
}

struct SearchResponse: Decodable {
    let results: [Video]
}

struct Video: Decodable, Identifiable, Hashable {
    let videoID: String
    let source: String
    let sourceName: String
    let title: String
    let year: String
    let poster: String
    let synopsis: String
    let remarks: String
    let episodes: [String]
    let episodeTitles: [String]
    var douban = ""
    var directors = ""
    var actors = ""
    var key: String { source + "+" + videoID }

    init(key: String, entry: WatchEntry) {
        let parts = key.split(separator: "+", maxSplits: 1)
        source = String(parts.first ?? "")
        videoID = String(parts.last ?? "")
        sourceName = entry.source_name
        title = entry.title
        year = entry.year ?? ""
        poster = entry.cover ?? ""
        remarks = entry.vod_remarks ?? ""
        synopsis = ""
        episodes = []
        episodeTitles = []
    }

    var id: String { "\(source):\(videoID)" }

    enum CodingKeys: String, CodingKey {
        case id, source, title, poster, year, desc, episodes
        case douban_id, director, actor, vod_director, vod_actor
        case sourceName = "source_name"
        case remarks = "vod_remarks"
        case episodeTitles = "episodes_titles"
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) -> String {
            if let value = try? fields.decode(String.self, forKey: key) { return value.trimmed }
            if let value = try? fields.decode(Int.self, forKey: key) { return String(value) }
            return ""
        }
        douban = text(.douban_id)
        directors = text(.director).isEmpty ? text(.vod_director) : text(.director)
        actors = text(.actor).isEmpty ? text(.vod_actor) : text(.actor)
        videoID = text(.id)
        source = text(.source)
        sourceName = text(.sourceName).isEmpty ? source : text(.sourceName)
        title = text(.title)
        year = text(.year) == "unknown" ? "" : text(.year)
        poster = text(.poster)
        synopsis = text(.desc)
        remarks = text(.remarks)
        episodes = (try? fields.decode([String].self, forKey: .episodes)) ?? []
        episodeTitles = (try? fields.decode([String].self, forKey: .episodeTitles)) ?? []
    }

    func episodeName(_ index: Int) -> String {
        if episodeTitles.indices.contains(index), !episodeTitles[index].trimmed.isEmpty {
            return episodeTitles[index]
        }
        return episodes.count == 1 ? "正片" : "第 \(index + 1) 集"
    }

    func matchingEpisode(in updated: Video, at index: Int) -> Int? {
        guard episodes.indices.contains(index) else { return nil }
        if let sameURL = updated.episodes.firstIndex(of: episodes[index]) { return sameURL }
        let label = episodeName(index)
        if let sameTitle = updated.episodeTitles.firstIndex(of: label),
           updated.episodes.indices.contains(sameTitle) { return sameTitle }
        guard updated.episodes.indices.contains(index),
              !episodeTitles.indices.contains(index) || !updated.episodeTitles.indices.contains(index)
                || episodeTitles[index].isEmpty || updated.episodeTitles[index].isEmpty else { return nil }
        return index
    }

    func alternatives(in videos: [Video]) -> [Video] {
        videos.filter {
            $0.title == title && ($0.year == year || $0.year.isEmpty || year.isEmpty)
        }
    }
}
