import Foundation

struct PlaybackURL {
    // The web server opts "MoonTVPlus APP" into server-side ad filtering.
    static let userAgent = "MoonTVPlus-iOS/1.0"
    let server: URL

    static func serverURL(_ input: String) throws -> URL {
        let address = input.trimmed
        let value = address.contains("://") ? address : "https://" + address
        guard let parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw AppError.message("请输入有效的 HTTPS 服务器地址")
        }
        return url
    }

    func episode(_ video: Video, at index: Int) throws -> URL {
        guard video.episodes.indices.contains(index) else {
            throw AppError.message("此剧集没有可用的播放地址")
        }
        return try resolve(video.episodes[index])
    }

    func resolve(_ value: String) throws -> URL {
        guard !value.trimmed.isEmpty,
              let url = URL(string: value.trimmed, relativeTo: server.appendingPathComponent(""))?.absoluteURL else {
            throw AppError.message("此播放地址无效，请切换视频源")
        }
        return try resolve(url, depth: 0)
    }

    func isSite(_ url: URL) -> Bool {
        url.scheme?.lowercased() == server.scheme?.lowercased() &&
            url.host?.lowercased() == server.host?.lowercased() &&
            (url.port ?? 443) == (server.port ?? 443)
    }

    private func resolve(_ url: URL, depth: Int) throws -> URL {
        guard depth <= 4,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw AppError.message("此播放地址无效，请切换视频源")
        }

        let wrappers = ["api/proxy-m3u8", "api/proxy/vod/m3u8"]
        guard isSite(url), wrappers.contains(where: {
            url.path == "/" + $0 || url.path == server.appendingPathComponent($0).path
        }) else { return url }

        // Remove exactly one layer of encoding to keep CDN signatures intact.
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        guard let raw = items?.first(where: { $0.name == "url" })?.value,
              let original = URL(string: raw), original.scheme != nil else {
            throw AppError.message("服务器未返回原始视频源地址，请切换视频源")
        }
        return try resolve(original, depth: depth + 1)
    }
}

extension URLComponents {
    func requestURL() throws -> URL {
        var components = self
        // Next.js reads query parameters using form semantics, where + means space.
        components.percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw AppError.message("无法生成请求地址") }
        return url
    }
}
