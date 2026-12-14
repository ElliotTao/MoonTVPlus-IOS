import Foundation

struct PlaybackURL {
    static let userAgent = "MoonTVPlus APP/1.0 (iOS)"
    let server: URL
    let proxyToken: String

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

    func resolve(_ value: String, source: String, proxyMode: Bool) throws -> URL {
        guard !value.trimmed.isEmpty,
              let url = URL(string: value.trimmed, relativeTo: server.appendingPathComponent(""))?.absoluteURL,
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host != nil, url.user == nil, url.password == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw AppError.message("此播放地址无效，请切换视频源")
        }

        let isSite = scheme == server.scheme?.lowercased() &&
            url.host?.lowercased() == server.host?.lowercased() &&
            (url.port ?? 443) == (server.port ?? 443)
        let adProxy = server.appendingPathComponent("api/proxy-m3u8")
        let vodProxy = server.appendingPathComponent("api/proxy/vod/m3u8")
        if url.path.hasSuffix("/api/proxy-m3u8") || url.path.hasSuffix("/api/proxy/vod/m3u8") {
            guard isSite, url.path == adProxy.path || url.path == vodProxy.path else { return url }
            var items = parts.queryItems ?? []
            // The server also wraps MP4 files when client filtering is enabled for a source.
            if url.path == adProxy.path, let raw = items.first(where: { $0.name == "url" })?.value,
               let original = URL(string: raw), original.pathExtension.lowercased() == "mp4",
               ["http", "https"].contains(original.scheme?.lowercased() ?? ""), original.host != nil,
               original.user == nil, original.password == nil {
                return original
            }
            func supply(_ name: String, _ value: String) {
                guard !value.isEmpty, !items.contains(where: { $0.name == name && !($0.value ?? "").isEmpty }) else { return }
                items.removeAll { $0.name == name }
                items.append(URLQueryItem(name: name, value: value))
            }
            supply("source", source)
            if url.path == adProxy.path { supply("token", proxyToken) }
            parts.queryItems = items
        } else if proxyMode && (url.pathExtension.lowercased() == "m3u8" || url.path.lowercased().contains("/m3u8/")) {
            parts = URLComponents(url: vodProxy, resolvingAgainstBaseURL: false)!
            parts.queryItems = [
                URLQueryItem(name: "url", value: url.absoluteString),
                URLQueryItem(name: "source", value: source)
            ]
        } else {
            return url
        }
        return try parts.requestURL()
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
