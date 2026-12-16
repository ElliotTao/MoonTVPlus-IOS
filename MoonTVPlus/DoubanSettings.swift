import SwiftUI

struct DoubanRoute: Codable, Hashable {
    enum Kind: String, Codable {
        case server = "站点服务器"
        case direct = "本机直连豆瓣"
        case tencent = "腾讯云 CDN（CMLiussss）"
        case ali = "阿里云 CDN（CMLiussss）"
        case zwei = "Cors Proxy By Zwei"
        case img3 = "豆瓣官方 img3"
        case custom = "自定义代理"
        case off = "不使用备用"
    }

    var kind: Kind
    var prefix = ""

    var isValid: Bool {
        guard kind == .custom else { return true }
        guard let parts = URLComponents(string: prefix.trimmed),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return false }
        return !parts.path.isEmpty || parts.query != nil
    }

    // Only public Douban URLs are rewritten. The site uses its own authenticated API.
    func publicURL(_ target: URL) -> URL? {
        guard let host = target.host?.lowercased(),
              var parts = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return nil }
        let image = host.hasSuffix(".doubanio.com")
        guard image || host == "m.douban.com" || host == "movie.douban.com" else { return nil }
        parts.scheme = "https"
        switch kind {
        case .server, .off: return nil
        case .direct: break
        case .img3: parts.host = "img3.doubanio.com"
        case .tencent, .ali:
            let base = image ? "img.doubanio" : (host == "m.douban.com" ? "m.douban" : "movie.douban")
            parts.host = base + (kind == .tencent ? ".cmliussss.net" : ".cmliussss.com")
        case .zwei, .custom:
            let base = kind == .zwei ? "https://ciao-cors.is-an.org/" : prefix.trimmed
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            guard isValid, let encoded = target.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            return URL(string: base + encoded)
        }
        return parts.url
    }
}

struct DoubanRoutes: Codable, Hashable {
    var primary = DoubanRoute(kind: .direct)
    var backup = DoubanRoute(kind: .server)

    var ordered: [DoubanRoute] {
        let same = primary.kind == backup.kind && (primary.kind != .custom || primary.prefix.trimmed == backup.prefix.trimmed)
        return same || backup.kind == .off ? [primary] : [primary, backup]
    }

    func imageURLs(_ target: URL, server: URL) -> [URL] {
        var proxy = URLComponents(url: server.appendingPathComponent("api/image-proxy"), resolvingAgainstBaseURL: false)
        proxy?.queryItems = [URLQueryItem(name: "url", value: target.absoluteString)]
        let siteURL: URL? = try? proxy?.requestURL()
        guard target.host?.lowercased().hasSuffix(".doubanio.com") == true else {
            guard target.host != server.host, let siteURL else { return [target] }
            return target.scheme == "http" ? [siteURL, target] : [target, siteURL]
        }
        var seen = Set<URL>()
        return ordered.compactMap { route in
            route.kind == .server ? siteURL : route.publicURL(target)
        }.filter { seen.insert($0).inserted }
    }
}

struct DoubanSettings: Codable, Equatable {
    var data = DoubanRoutes()
    var images = DoubanRoutes()
    var isValid: Bool { (data.ordered + images.ordered).allSatisfy(\.isValid) }

    static func load() -> Self {
        guard let data = UserDefaults.standard.data(forKey: "doubanSettings"),
              let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return Self() }
        return value
    }
}

struct DoubanSettingsView: View {
    @Binding var settings: DoubanSettings

    var body: some View {
        SettingsList {
            SettingsCard(title: "豆瓣数据", footer: "用于首页、分类和影片资料。主线路失败时自动尝试备用线路。") {
                picker("主线路", $settings.data.primary, extra: .zwei)
                Divider().padding(.leading, 34)
                picker("备用线路", $settings.data.backup, extra: .zwei, backup: true)
            }
            SettingsCard(title: "豆瓣图片", footer: "仅影响豆瓣海报。选择第三方线路后，该服务会收到对应的豆瓣请求。") {
                picker("主线路", $settings.images.primary, extra: .img3)
                Divider().padding(.leading, 34)
                picker("备用线路", $settings.images.backup, extra: .img3, backup: true)
            }
            SettingsCard {
                Button { settings = DoubanSettings() } label: {
                    Label("恢复默认线路", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
                }
            }
        }
        .navigationTitle("豆瓣数据与图片").navigationBarTitleDisplayMode(.inline)
        .background(MoonBackButtonStyle(tint: .deepMoon))
    }

    @ViewBuilder private func picker(_ title: String, _ route: Binding<DoubanRoute>,
                                     extra: DoubanRoute.Kind, backup: Bool = false) -> some View {
        let options: [DoubanRoute.Kind] = [.direct, .server, .tencent, .ali, extra, .custom]
        SettingChoice(title: title, icon: backup ? "arrow.triangle.branch" : "network",
                      selection: route.kind, options: backup ? options + [.off] : options, label: \.rawValue)
        if route.wrappedValue.kind == .custom {
            TextField("https://example.com/proxy?url=", text: route.prefix)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(12).background(Color.canvas, in: RoundedRectangle(cornerRadius: 10))
            Text(route.wrappedValue.isValid ? "会在地址末尾追加编码后的豆瓣网址。" : "请填写含路径或查询参数的 HTTPS 代理前缀。")
                .font(.caption).foregroundStyle(route.wrappedValue.isValid ? Color.secondary : Color.orange)
                .padding(.top, 6).padding(.bottom, 12)
        }
    }
}
