import SwiftUI
import CryptoKit
import ImageIO

actor ArtworkCache {
    static let shared = ArtworkCache()
    private let memory = NSCache<NSString, UIImage>()
    private let root: URL
    private let manager = FileManager.default
    private let session: URLSession
    private var jobs: [String: Task<UIImage?, Never>] = [:]
    private var epoch = 0
    private let maxBytes = 500 * 1024 * 1024
    private let lifetime: TimeInterval = 30 * 86400
    private var diskSize: Int?

    init() {
        root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MoonArtwork", isDirectory: true)
        memory.totalCostLimit = 80 * 1024 * 1024
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 15
        session = URLSession(configuration: config)
    }

    private func files() -> [(url: URL, bytes: Int, used: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey]
        let files = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { url in
            guard let info = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, info.fileSize ?? 0, info.contentAccessDate ?? info.contentModificationDate ?? .distantPast)
        }
    }

    func size() -> Int {
        let count = files().reduce(0) { $0 + $1.bytes }
        diskSize = count
        return count
    }

    func clear() throws {
        epoch += 1
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        memory.removeAllObjects()
        if manager.fileExists(atPath: root.path) { try manager.removeItem(at: root) }
        diskSize = 0
    }

    private func store(_ data: Data, at url: URL) {
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let old = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            try data.write(to: url, options: .atomic)
            var count = diskSize.map { $0 + data.count - old } ?? size()
            if count > maxBytes {
                for file in files().sorted(by: { $0.used < $1.used }) where count > maxBytes {
                    try manager.removeItem(at: file.url)
                    count -= file.bytes
                }
            }
            diskSize = count
        } catch { diskSize = nil }
    }

    private func decode(_ data: Data, key: NSString) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 1100]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        memory.setObject(image, forKey: key, cost: cg.bytesPerRow * cg.height)
        return image
    }

    func image(_ path: String, account: Account, routes: DoubanRoutes = DoubanSettings.load().images) async -> UIImage? {
        guard !path.isEmpty, let target = URL(string: path, relativeTo: account.server)?.absoluteURL,
              ["https","http"].contains(target.scheme ?? "") else { return nil }
        let hash = SHA256.hash(data: Data((account.scope + target.absoluteString).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let key = hash as NSString
        let file = root.appendingPathComponent(hash)
        let cached = memory.object(forKey: key) ?? (try? Data(contentsOf: file)).flatMap { decode($0, key: key) }
        if cached != nil, let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
            var metadata = URLResourceValues()
            metadata.contentAccessDate = Date()
            var location = file
            try? location.setResourceValues(metadata)
            if Date().timeIntervalSince(date) < lifetime { return cached }
        }
        let urls = routes.imageURLs(target, server: account.server)
        let jobKey = hash + urls.map(\.absoluteString).joined(separator: "\n")
        if let existing = jobs[jobKey] {
            if let cached { return cached }
            return await existing.value
        }
        let revision = epoch
        let task = Task<UIImage?, Never> {
            defer { if revision == epoch { jobs[jobKey] = nil } }
            for url in urls {
                guard revision == epoch else { break }
                var request = URLRequest(url: url)
                if url.host?.hasSuffix(".doubanio.com") == true {
                    request.setValue("https://movie.douban.com/", forHTTPHeaderField: "Referer")
                }
                if url.scheme == "https", url.host == account.server.host, url.port == account.server.port,
                   url.path.hasPrefix(account.server.appendingPathComponent("api").path + "/") {
                    request.setValue("Bearer " + account.token, forHTTPHeaderField: "Authorization")
                }
                guard let (data, response) = try? await session.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200, revision == epoch,
                      let image = decode(data, key: key) else { continue }
                store(data, at: file)
                return image
            }
            return nil
        }
        jobs[jobKey] = task
        if let cached { return cached }
        return await task.value
    }
}

struct Artwork: View {
    private struct Request: Hashable {
        let path: String
        let routes: DoubanRoutes
    }
    let path: String
    var fit = false
    @EnvironmentObject private var api: MoonAPI
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { box in
            ZStack {
                Color.panel
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
                } else {
                    Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: box.size.width, height: box.size.height).clipped()
        }
        .accessibilityHidden(true)
        .task(id: Request(path: path, routes: api.douban.images)) {
            image = nil
            guard let account = api.account else { return }
            let result = await ArtworkCache.shared.image(path, account: account, routes: api.douban.images)
            if !Task.isCancelled { image = result }
        }
    }
}

struct Poster: View {
    let film: Film
    var body: some View {
        Color.panel.aspectRatio(2 / 3, contentMode: .fit)
            .overlay { Artwork(path: film.poster) }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay { CoverBorder() }
    }
}

struct CacheSettings: View {
    @State private var bytes = 0
    @State private var confirm = false
    @State private var message: String?
    private var size: String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    var body: some View {
        Section("存储管理") {
            LabeledContent("图片缓存", value: size)
            Button { confirm = true } label: { Label("清除缓存", systemImage: "trash") }
                .disabled(bytes == 0)
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .task { bytes = await ArtworkCache.shared.size() }
        .confirmationDialog("清除约 \(size) 图片缓存？", isPresented: $confirm, titleVisibility: .visible) {
            Button("清除", role: .destructive) {
                Task {
                    do {
                        let previous = size
                        try await ArtworkCache.shared.clear()
                        message = "已清除 \(previous) 图片缓存"
                    } catch { message = error.localizedDescription }
                    bytes = await ArtworkCache.shared.size()
                }
            }
        } message: { Text("保留登录状态、播放记录和收藏。") }
    }
}
