import Darwin
import Foundation
import Network
import OSLog

let castLog = Logger(subsystem: "com.elliottao.MoonTVPlus", category: "DLNA")

enum DiscoveryIssue: LocalizedError {
    case noWiFi, noIPv4, denied, empty, unavailable

    var errorDescription: String? {
        switch self {
        case .noWiFi: return "请先连接与电视相同的 Wi-Fi。"
        case .noIPv4: return "当前 Wi-Fi 没有可用于 DLNA 的局域网 IPv4 地址。"
        case .denied: return "本地网络访问受限。请在系统设置中允许本地网络访问。通过 LiveContainer 运行时，请检查 LiveContainer 的授权。"
        case .empty: return "未找到可投屏设备。请确认电视与手机连接同一网络，并已开启 DLNA。"
        case .unavailable: return "当前网络无法搜索电视，请检查 Wi-Fi 连接后重试。"
        }
    }
}

struct WiFiLAN {
    let address: UInt32
    let mask: UInt32
    let interface: UInt32
    var host: String { Self.string(address) }

    static func string(_ ip: UInt32) -> String {
        "\(ip >> 24).\((ip >> 16) & 255).\((ip >> 8) & 255).\(ip & 255)"
    }

    func contains(_ host: String) -> Bool {
        guard DLNADiscovery.isLocal(host) else { return false }
        let ip = UInt32(bigEndian: inet_addr(host))
        return ip != address && (ip & mask) == (address & mask) &&
            (ip & ~mask) != 0 && (ip & ~mask) != ~mask
    }

    // Bound automatic discovery to at most the phone's /24, even on large Wi-Fi networks.
    var nearby: [String] {
        let prefix = address & 0xffffff00
        return (1...254).compactMap { byte in
            let ip = Self.string(prefix | UInt32(byte))
            return contains(ip) ? ip : nil
        }
    }

    static func current() async throws -> WiFiLAN {
        let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
        defer { monitor.cancel() }
        let paths = AsyncStream<NWPath> { stream in
            monitor.pathUpdateHandler = { path in stream.yield(path); stream.finish() }
            monitor.start(queue: DispatchQueue(label: "MoonTVPlus.wifi"))
        }
        for await path in paths {
            try Task.checkCancellation()
            guard path.status == .satisfied else {
                if path.unsatisfiedReason == .localNetworkDenied { throw DiscoveryIssue.denied }
                throw DiscoveryIssue.noWiFi
            }
            let names = path.availableInterfaces.filter { $0.type == .wifi }.map(\.name)
            var first: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&first) == 0, let first else { throw DiscoveryIssue.noIPv4 }
            defer { freeifaddrs(first) }
            for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
                let entry = ptr.pointee
                guard names.contains(String(cString: entry.ifa_name)),
                      let addr = entry.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET),
                      let mask = entry.ifa_netmask else { continue }
                func number(_ ptr: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                    ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
                    }
                }
                let lan = WiFiLAN(address: number(addr), mask: number(mask), interface: if_nametoindex(entry.ifa_name))
                if lan.interface != 0, lan.mask != 0, DLNADiscovery.isLocal(lan.host) { return lan }
            }
            throw DiscoveryIssue.noIPv4
        }
        throw CancellationError()
    }
}

// Bonjour advertisements are hints only. Resolve the addresses, then require
// a MediaRenderer SSDP reply and a valid AVTransport service before listing a TV.
@MainActor
private final class BonjourTVs: NSObject, NetServiceDelegate {
    private var browsers = [NWBrowser]()
    private var services = [NWEndpoint: NetService]()
    private(set) var hosts = Set<String>()
    private(set) var denied = false

    func start() {
        for type in ["_airplay._tcp", "_googlecast._tcp", "_roku-rcp._tcp"] {
            let params = NWParameters()
            params.requiredInterfaceType = .wifi
            let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: params)
            browser.stateUpdateHandler = { [weak self] state in
                switch state {
                case .waiting(let error), .failed(let error):
                    castLog.debug("Bonjour failed: \(String(describing: error), privacy: .public)")
                    if case .dns(-65570) = error { // kDNSServiceErr_PolicyDenied
                        Task { @MainActor in self?.denied = true }
                    }
                default: break
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                Task { @MainActor in
                    guard let self, !self.browsers.isEmpty else { return }
                    for result in results where self.services.count < 24 {
                        let endpoint = result.endpoint
                        guard self.services[endpoint] == nil,
                              case let .service(name, serviceType, domain, _) = endpoint else { continue }
                        let type = serviceType.hasSuffix(".") ? serviceType : serviceType + "."
                        let service = NetService(domain: domain, type: type, name: name)
                        self.services[endpoint] = service
                        service.delegate = self
                        service.resolve(withTimeout: 2)
                    }
                }
            }
            browsers.append(browser)
            browser.start(queue: .main)
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let ips = (sender.addresses ?? []).compactMap { data -> String? in
            guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
            let addr = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard addr.sin_family == sa_family_t(AF_INET) else { return nil }
            return WiFiLAN.string(UInt32(bigEndian: addr.sin_addr.s_addr))
        }
        Task { @MainActor in self.hosts.formUnion(ips) }
    }

    func stop() {
        browsers.forEach { $0.cancel() }
        browsers.removeAll()
        services.values.forEach { $0.stop() }
        services.removeAll()
    }
}

struct TVHistory {
    private let defaults: UserDefaults
    private let key = "dlna.recentDescriptions"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func locations(on lan: WiFiLAN) -> [URL] {
        (defaults.stringArray(forKey: key) ?? []).prefix(5).compactMap { value in
            guard let url = URL(string: value), let host = url.host, lan.contains(host),
                  DLNADiscovery.validEndpoint(url, host: host) else { return nil }
            return url
        }
    }

    func remember(_ tv: DLNARenderer) {
        let url = tv.descriptionURL
        guard url.query == nil, url.fragment == nil, let host = url.host,
              DLNADiscovery.validEndpoint(url, host: host) else { return }
        let previous = (defaults.stringArray(forKey: key) ?? []).filter { $0 != url.absoluteString }
        defaults.set([url.absoluteString] + Array(previous.prefix(4)), forKey: key)
    }
}

extension DLNADiscovery {
    static let multicast = "239.255.255.250"

    static func query(for host: String) -> String {
        var headers = ["M-SEARCH * HTTP/1.1", "HOST: \(host):1900", "MAN: \"ssdp:discover\""]
        if host == multicast { headers.append("MX: 2") }
        headers += ["ST: urn:schemas-upnp-org:device:MediaRenderer:1",
                    "USER-AGENT: iOS/16 UPnP/1.1 MoonTV/1.0", "", ""]
        return headers.joined(separator: "\r\n")
    }

    // Bind both kinds of SSDP requests to the same Wi-Fi interface. Replies
    // return by unicast to the ephemeral source port, even for multicast.
    private static func locations(on lan: WiFiLAN, targets: [String]) async throws -> Set<URL> {
        guard !targets.isEmpty else { return [] }
        let fd = socket(AF_INET, SOCK_DGRAM, Int32(IPPROTO_UDP))
        guard fd >= 0 else { throw DiscoveryIssue.unavailable }
        defer { Darwin.close(fd) }
        var index = lan.interface
        guard setsockopt(fd, Int32(IPPROTO_IP), Int32(IP_BOUND_IF), &index, socklen_t(MemoryLayout<UInt32>.size)) == 0 else {
            castLog.error("Wi-Fi binding failed, errno \(errno)")
            throw DiscoveryIssue.unavailable
        }
        var pending = targets[...]
        var sent = 0
        var lastError: Int32 = 0
        var found = Set<URL>()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let group = targets.first == multicast
        var until = ProcessInfo.processInfo.systemUptime + (group ? 2.4 : 1.3)
        while ProcessInfo.processInfo.systemUptime < until && found.count < 24 {
            try Task.checkCancellation()
            // Spread out requests and drain replies between small batches.
            if !pending.isEmpty {
                for host in pending.prefix(8) where host == multicast || lan.contains(host) {
                    var destination = sockaddr_in()
                    destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                    destination.sin_family = sa_family_t(AF_INET)
                    destination.sin_port = UInt16(1900).bigEndian
                    destination.sin_addr.s_addr = inet_addr(host)
                    let message = query(for: host)
                    let bytes = withUnsafePointer(to: &destination) { pointer in
                        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { endpoint in
                            message.withCString {
                                sendto(fd, $0, message.utf8.count, Int32(MSG_DONTWAIT), endpoint,
                                       socklen_t(MemoryLayout<sockaddr_in>.size))
                            }
                        }
                    }
                    if bytes > 0 { sent += 1 } else { lastError = errno }
                }
                pending = pending.dropFirst(8)
                if !group { until = ProcessInfo.processInfo.systemUptime + 1.3 }
                if sent == 0 && (group || lastError == EPERM || lastError == EACCES) { break }
            }
            for _ in 0..<32 {
                var peer = sockaddr_in()
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &peer) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { endpoint in
                        buffer.withUnsafeMutableBytes { data in
                            recvfrom(fd, data.baseAddress, data.count, Int32(MSG_DONTWAIT), endpoint, &length)
                        }
                    }
                }
                guard count >= 0 else {
                    if errno != EAGAIN && errno != EINTR { castLog.debug("SSDP receive errno \(errno)") }
                    break
                }
                let sender = WiFiLAN.string(UInt32(bigEndian: peer.sin_addr.s_addr))
                guard lan.contains(sender), group || targets.contains(sender) else { continue }
                let reply = String(decoding: buffer.prefix(count), as: UTF8.self)
                if let url = location(reply, sender: sender) { found.insert(url) }
            }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        castLog.debug("SSDP multicast=\(group) sent=\(sent) replies=\(found.count) errno=\(lastError)")
        if sent == 0 && !group {
            if lastError == EPERM || lastError == EACCES { throw DiscoveryIssue.denied }
            throw DiscoveryIssue.unavailable
        }
        return found
    }

    @MainActor
    static func search(found: @escaping @MainActor (DLNARenderer) -> Void) async throws {
        let lan = try await WiFiLAN.current()
        let bonjour = BonjourTVs()
        bonjour.start()
        defer { bonjour.stop() }
        var seen = Set<URL>()
        var listed = Set<URL>()
        @MainActor func verify(_ urls: [URL]) async {
            await withTaskGroup(of: DLNARenderer?.self) { group in
                for url in urls where !seen.contains(url) {
                    group.addTask {
                        do { return try await DLNARenderer.load(url) }
                        catch {
                            castLog.debug("Renderer description unavailable: \((error as NSError).code)")
                            return nil
                        }
                    }
                }
                for await tv in group {
                    if Task.isCancelled { group.cancelAll(); return }
                    guard let tv else { continue }
                    seen.insert(tv.descriptionURL)
                    if listed.insert(tv.id).inserted { found(tv) }
                }
            }
        }

        async let standard = locations(on: lan, targets: [multicast])
        await verify(TVHistory().locations(on: lan))
        let replies = (try? await standard) ?? []
        try Task.checkCancellation()
        await verify(Array(replies))
        let useFallback = !replies.contains(where: seen.contains)
        if useFallback && bonjour.hosts.isEmpty {
            // A failed multicast send can return before the system shows its access alert.
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        try Task.checkCancellation()
        let candidates = bonjour.hosts.filter(lan.contains)
        let nearby = useFallback ? lan.nearby.filter { !candidates.contains($0) } : []
        do {
            let direct = try await locations(on: lan, targets: Array(candidates) + nearby)
            await verify(Array(direct))
            let late = bonjour.hosts.filter { lan.contains($0) && !candidates.contains($0) && !nearby.contains($0) }
            if !late.isEmpty {
                let extra = try await locations(on: lan, targets: Array(late))
                await verify(Array(extra))
            }
        } catch {
            try Task.checkCancellation()
            if listed.isEmpty {
                if bonjour.denied { throw DiscoveryIssue.denied }
                throw error
            }
        }
        try Task.checkCancellation()
        if listed.isEmpty { throw bonjour.denied ? DiscoveryIssue.denied : DiscoveryIssue.empty }
    }
}
