import Foundation
import Combine

private struct SiteConfig: Decodable {
    let StorageType: String
    let LoginRequireTurnstile: Bool?
}

private struct LoginResponse: Decodable {
    let ok: Bool
    let token: String
}

private struct ServerError: Decodable {
    let error: String
}

private final class SiteRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let original = task.originalRequest?.url
        let sameSite = request.url?.scheme == "https" && request.url?.host == original?.host &&
            request.url?.port == original?.port
        completionHandler(sameSite ? request : nil)
    }
}

@MainActor
final class MoonAPI: ObservableObject {
    @Published private(set) var account: Account?
    @Published private(set) var douban: DoubanSettings
    @Published var notice: String?
    private let session: URLSession
    private let save: (Account?) throws -> Void
    private var refresh: Task<Account, Error>?
    private var generation = 0

    init(account: Account? = Keychain.load(), configuration: URLSessionConfiguration = .ephemeral,
         douban: DoubanSettings = .load(),
         save: @escaping (Account?) throws -> Void = Keychain.save) {
        self.account = account
        self.douban = douban
        self.save = save
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 40
        session = URLSession(configuration: configuration, delegate: SiteRedirects(), delegateQueue: nil)
    }

    func saveDoubanSettings(_ settings: DoubanSettings) {
        guard settings.isValid, settings != douban, let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: "doubanSettings")
        douban = settings
    }

    func doubanRequest<T: Decodable>(_ path: String, query: [String: String], target: URL,
                                     accept: (T) -> Bool = { _ in true }) async throws -> T {
        guard account != nil else { throw AppError.expired }
        let expected = generation
        let routes = douban.data
        for route in routes.ordered {
            try Task.checkCancellation()
            guard generation == expected, routes == douban.data else { throw CancellationError() }
            do {
                let value: T
                if route.kind == .server {
                    value = try await get("douban/" + path, query: query, as: T.self)
                } else {
                    guard let url = route.publicURL(target) else { continue }
                    // Never pass the site's Authorization header to a public data source.
                    var request = URLRequest(url: url, timeoutInterval: 10)
                    request.setValue(PlaybackURL.userAgent, forHTTPHeaderField: "User-Agent")
                    request.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    let (data, response) = try await session.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                    value = try JSONDecoder().decode(T.self, from: data)
                }
                try Task.checkCancellation()
                guard generation == expected, routes == douban.data else { throw CancellationError() }
                if accept(value) { return value }
            } catch AppError.expired { throw AppError.expired }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        throw AppError.message("豆瓣加载失败，请重试或在个人设置中切换豆瓣线路。")
    }

    private func request(_ path: String, server: URL, token: String? = nil,
                         query: [String: String] = [:], body: [String: String]? = nil) throws -> URLRequest {
        let endpoint = server.appendingPathComponent("api/" + path)
        var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: try parts.requestURL())
        request.setValue(PlaybackURL.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let path = request.url?.path ?? ""
        if (status == 401 && !path.hasSuffix("/api/login")) ||
            (status == 403 && path.hasSuffix("/api/auth/refresh")) {
            throw AppError.expired
        }
        guard (200..<300).contains(status) else {
            let reason = try? JSONDecoder().decode(ServerError.self, from: data)
            throw AppError.message(reason?.error ?? "服务器请求失败（\(status)）")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AppError.message("服务器响应格式不兼容，请检查站点地址和 MoonTVPlus 版本。")
        }
    }

    func login(address: String, username: String, password: String) async throws {
        let server = try PlaybackURL.serverURL(address)
        let config = try await send(request("server-config", server: server), as: SiteConfig.self)
        guard config.StorageType != "localstorage" else {
            throw AppError.message("此站点为单密码模式，请连接支持账号登录的站点。")
        }
        guard config.LoginRequireTurnstile != true else {
            throw AppError.message("此站点要求人机验证，当前版本仅支持普通账号密码登录。")
        }
        let body = ["username": username.trimmed, "password": password]
        let result = try await send(request("login", server: server, body: body), as: LoginResponse.self)
        guard result.ok, !result.token.isEmpty else { throw AppError.message("登录失败") }
        let signedIn = Account(server: server, username: username.trimmed, token: result.token, proxyToken: "")
        try save(signedIn)
        generation += 1
        account = signedIn
        notice = nil
    }

    func updateProxyToken(_ value: String) throws {
        guard var current = account else { throw AppError.expired }
        current.proxyToken = value.trimmed
        try save(current)
        account = current
    }

    func logout() throws {
        guard let current = account else { return }
        try clearAccount()
        if let logout = try? request("logout", server: current.server, token: current.token, body: [:]) {
            Task { _ = try? await session.data(for: logout) }
        }
    }

    private func clearAccount() throws {
        try save(nil)
        generation += 1
        refresh?.cancel()
        refresh = nil
        account = nil
    }

    private func renewedAccount(after old: Account, generation expected: Int) async throws -> Account {
        guard let current = account, generation == expected else { throw CancellationError() }
        if current.token != old.token { return current }
        if let refresh { return try await refresh.value }
        let task = Task<Account, Error> {
            defer { if self.generation == expected { self.refresh = nil } }
            let post = try request("auth/refresh", server: old.server, token: old.token, body: [:])
            let result = try await send(post, as: LoginResponse.self)
            guard var updated = account, generation == expected else { throw CancellationError() }
            guard result.ok, !result.token.isEmpty else { throw AppError.expired }
            updated.token = result.token
            try save(updated)
            account = updated
            return updated
        }
        refresh = task
        return try await task.value
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:], method: String = "GET",
                           data: Data? = nil, as type: T.Type) async throws -> T {
        guard let current = account else { throw AppError.expired }
        let expected = generation
        func perform(_ account: Account) async throws -> T {
            var req = try request(path, server: account.server, token: account.token, query: query)
            req.httpMethod = method
            if let data {
                req.httpBody = data
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            let result = try await send(req, as: type)
            guard generation == expected else { throw CancellationError() }
            return result
        }
        do {
            return try await perform(current)
        } catch AppError.expired {
            do {
                let updated = try await renewedAccount(after: current, generation: expected)
                try Task.checkCancellation()
                return try await perform(updated)
            } catch AppError.expired {
                if generation == expected {
                    try clearAccount()
                    notice = AppError.expired.localizedDescription
                }
                throw AppError.expired
            }
        }
    }

    func search(_ keyword: String) async throws -> [Video] {
        let response = try await get("search", query: ["q": keyword], as: SearchResponse.self)
        var seen = Set<String>()
        return response.results.filter {
            !$0.title.isEmpty && !$0.videoID.isEmpty && !$0.source.isEmpty && seen.insert($0.id).inserted
        }
    }

    func detail(_ video: Video) async throws -> Video {
        let query = ["source": video.source, "id": video.videoID, "title": video.title]
        let detail = try await get("source-detail", query: query, as: Video.self)
        guard !detail.episodes.isEmpty else { throw AppError.message("暂无可播放剧集，请切换视频源。") }
        return detail
    }
}
