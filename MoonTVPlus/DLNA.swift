import Foundation

// SSDP replies are unicast to the same socket that sent M-SEARCH.
enum DLNADiscovery {
    static func isLocal(_ host: String) -> Bool {
        let fields = host.components(separatedBy: ".")
        let bytes = fields.compactMap { UInt8($0) }
        guard bytes.count == 4, bytes.map({ String($0) }) == fields else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
    }

    static func validEndpoint(_ url: URL, host: String) -> Bool {
        isLocal(host) && url.host == host && url.user == nil && url.password == nil &&
            ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    static func location(_ reply: String, sender: String) -> URL? {
        let lines = reply.split(whereSeparator: \.isNewline)
        guard lines.first?.hasPrefix("HTTP/1.1 200") == true else { return nil }
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].lowercased() == "location",
                  let url = URL(string: String(parts[1]).trimmed), validEndpoint(url, host: sender) else { continue }
            return url
        }
        return nil
    }
}

private final class LocalRequests: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.allowsCellularAccess = false
        config.timeoutIntervalForResource = min(6, request.timeoutInterval)
        let session = URLSession(configuration: config, delegate: LocalRequests(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppError.message("电视拒绝了请求，请确认设备支持 DLNA 和当前视频格式。")
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 512 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}

private final class RendererDescription: NSObject, XMLParserDelegate {
    var name = ""
    var base = ""
    var service: (type: String, path: String)?
    private var type = ""
    private var path = ""
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "service" { type = ""; path = "" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "friendlyName" where name.isEmpty: name = text.trimmed
        case "URLBase": base = text.trimmed
        case "serviceType": type = text.trimmed
        case "controlURL": path = text.trimmed
        case "service" where service == nil && !path.isEmpty:
            if ["1", "2", "3"].contains(where: { type == "urn:schemas-upnp-org:service:AVTransport:" + $0 }) {
                service = (type, path)
            }
        default: break
        }
    }
}

private final class TransportReply: NSObject, XMLParserDelegate {
    var time = ""
    var state = ""
    var status = ""
    var fault = false
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        text = ""
        if elementName == "Fault" { fault = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        switch elementName {
        case "RelTime": time = text.trimmed
        case "CurrentTransportState": state = text.trimmed.uppercased()
        case "CurrentTransportStatus": status = text.trimmed.uppercased()
        default: break
        }
    }
}

struct DLNARenderer: Identifiable {
    let name: String
    let descriptionURL: URL
    let endpoint: URL
    let service: String
    var id: URL { endpoint }

    static func load(_ url: URL) async throws -> Self {
        guard let host = url.host, DLNADiscovery.validEndpoint(url, host: host) else { throw URLError(.badURL) }
        let data = try await LocalRequests.send(URLRequest(url: url, timeoutInterval: 3))
        return try parse(data, at: url)
    }

    static func parse(_ data: Data, at url: URL) throws -> Self {
        let description = RendererDescription()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = description
        guard parser.parse(), let service = description.service, let host = url.host else {
            throw AppError.message("此设备不支持 DLNA 视频播放。")
        }
        let base = description.base.isEmpty ? url : (URL(string: description.base) ?? url)
        guard let endpoint = URL(string: service.path, relativeTo: base)?.absoluteURL,
              DLNADiscovery.validEndpoint(endpoint, host: host) else { throw URLError(.badURL) }
        return Self(name: description.name.isEmpty ? host : description.name, descriptionURL: url,
                    endpoint: endpoint, service: service.type)
    }

    enum Command {
        case set(URL), play, pause, stop, seek(Double), position, transport

        var action: String {
            switch self {
            case .set: return "SetAVTransportURI"
            case .play: return "Play"
            case .pause: return "Pause"
            case .stop: return "Stop"
            case .seek: return "Seek"
            case .position: return "GetPositionInfo"
            case .transport: return "GetTransportInfo"
            }
        }

        var arguments: String {
            switch self {
            case .set(let url):
                let escaped = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                return "<CurrentURI>\(escaped)</CurrentURI><CurrentURIMetaData></CurrentURIMetaData>"
            case .play: return "<Speed>1</Speed>"
            case .pause, .stop, .position, .transport: return ""
            case .seek(let seconds):
                let s = Int(max(0, min(seconds, 3599999)))
                let position = String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                return "<Unit>REL_TIME</Unit><Target>\(position)</Target>"
            }
        }
    }

    func request(_ command: Command) -> URLRequest {
        let action = command.action
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:\(action) xmlns:u="\(service)"><InstanceID>0</InstanceID>\(command.arguments)</u:\(action)></s:Body>
        </s:Envelope>
        """
        var request = URLRequest(url: endpoint)
        switch command {
        case .position, .transport: request.timeoutInterval = 2
        default: break
        }
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(service)#\(action)\"", forHTTPHeaderField: "SOAPACTION")
        request.httpBody = Data(xml.utf8)
        return request
    }

    private static func decode(_ data: Data) throws -> TransportReply {
        // Some renderers acknowledge transport commands with an empty HTTP 200.
        let reply = TransportReply()
        guard !data.isEmpty else { return reply }
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reply
        guard parser.parse(), !reply.fault else {
            throw AppError.message("电视未能执行播放指令，请检查片源格式和设备支持情况。")
        }
        return reply
    }

    enum State { case playing, paused, stopped, loading, failed, unknown, unreachable }

    static func parseState(_ data: Data) throws -> State {
        let reply = try decode(data)
        if reply.status == "ERROR_OCCURRED" { return .failed }
        switch reply.state {
        case "PLAYING": return .playing
        case "PAUSED_PLAYBACK": return .paused
        case "TRANSITIONING": return .loading
        case "STOPPED", "NO_MEDIA_PRESENT": return .stopped
        default: return .unknown
        }
    }

    func transportState() async throws -> State {
        try Task.checkCancellation()
        let data = try await LocalRequests.send(request(.transport))
        try Task.checkCancellation()
        return try Self.parseState(data)
    }

    static func parseReply(_ data: Data) throws -> Double? {
        let fields = try decode(data).time.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, let hours = Int(fields[0]), (0...999).contains(hours),
              let minutes = Int(fields[1]), (0..<60).contains(minutes),
              let seconds = Double(fields[2]), seconds >= 0, seconds < 60 else { return nil }
        return Double(hours * 3600 + minutes * 60) + seconds
    }

    @discardableResult
    func send(_ command: Command) async throws -> Double? {
        try Task.checkCancellation()
        let data = try await LocalRequests.send(request(command))
        try Task.checkCancellation()
        return try Self.parseReply(data)
    }
}
