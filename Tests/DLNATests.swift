import Network
import XCTest
@testable import MoonTVPlus

final class DLNATests: XCTestCase {
    private let host = "192.168.1.26"
    private let descriptionURL = URL(string: "http://192.168.1.26:8000/tv/device.xml")!
    private let service = "urn:schemas-upnp-org:service:AVTransport:2"
    private let lan = WiFiLAN(address: 0xc0a80110, mask: 0xffffff00, interface: 1)

    func testDiscoveryIsRestrictedToTheLocalWiFi() {
        XCTAssertEqual(lan.host, "192.168.1.16")
        XCTAssertTrue(lan.contains(host))
        XCTAssertEqual(lan.nearby.count, 253)
        for invalid in [lan.host, "192.168.1.0", "192.168.1.255", "192.168.2.26", "10.1.1.1", "1.1.1.1"] {
            XCTAssertFalse(lan.contains(invalid))
            XCTAssertFalse(lan.nearby.contains(invalid))
        }
        let small = WiFiLAN(address: 0xc0a80110, mask: 0xffffffc0, interface: 1)
        XCTAssertEqual(small.nearby.count, 61)
        XCTAssertFalse(small.contains("192.168.1.63"))
        let large = WiFiLAN(address: 0xc0a80110, mask: 0xffff0000, interface: 1)
        XCTAssertEqual(large.nearby.count, 253)
        XCTAssertTrue(large.contains("192.168.20.26"))
    }

    func testUnicastAndMulticastDiscoveryHeaders() {
        let direct = DLNADiscovery.query(for: host)
        XCTAssertTrue(direct.contains("HOST: \(host):1900\r\n"))
        XCTAssertFalse(direct.contains("MX:"))
        let group = DLNADiscovery.query(for: DLNADiscovery.multicast)
        XCTAssertTrue(group.contains("HOST: 239.255.255.250:1900\r\n"))
        XCTAssertTrue(group.contains("MX: 2\r\n"))
        for request in [direct, group] {
            XCTAssertTrue(request.contains("ST: urn:schemas-upnp-org:device:MediaRenderer:1\r\n"))
            XCTAssertTrue(request.hasSuffix("\r\n\r\n"))
        }
    }

    func testSSDPResponseMustPointAtTheRespondingDevice() {
        let reply = "HTTP/1.1 200 OK\r\nLoCaTiOn: \(descriptionURL.absoluteString)\r\n\r\n"
        XCTAssertEqual(DLNADiscovery.location(reply, sender: host), descriptionURL)
        XCTAssertNil(DLNADiscovery.location(reply, sender: "192.168.1.27"))
        XCTAssertNil(DLNADiscovery.location(reply.replacingOccurrences(of: "200", with: "404"), sender: host))
        for invalid in ["8.8.8.8", "0.0.0.0", "127.0.0.1", "172.32.0.1", "192.168.256.1", "10.0.0.1.example.org"] {
            XCTAssertFalse(DLNADiscovery.isLocal(invalid))
        }
        XCTAssertTrue(DLNADiscovery.isLocal("172.16.0.1"))
        XCTAssertTrue(DLNADiscovery.isLocal("172.31.255.254"))
        XCTAssertTrue(DLNADiscovery.isLocal("10.1.2.3"))
    }

    private func renderer(path: String = "control", base: String = "", type: String? = nil) throws -> DLNARenderer {
        let xml = """
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <URLBase>\(base)</URLBase><device><friendlyName>TV &amp; Sound</friendlyName>
          <serviceList>
            <service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
              <controlURL>/other</controlURL></service>
            <service><serviceType>\(type ?? service)</serviceType><controlURL>\(path)</controlURL></service>
          </serviceList></device>
        </root>
        """
        return try DLNARenderer.parse(Data(xml.utf8), at: descriptionURL)
    }

    func testAVTransportResolution() throws {
        let tv = try renderer()
        XCTAssertEqual(tv.name, "TV & Sound")
        XCTAssertEqual(tv.service, service)
        XCTAssertEqual(tv.endpoint.absoluteString, "http://192.168.1.26:8000/tv/control")
        let withBase = try renderer(base: "http://192.168.1.26:4000/upnp/")
        XCTAssertEqual(withBase.endpoint.absoluteString, "http://192.168.1.26:4000/upnp/control")
        XCTAssertThrowsError(try renderer(type: "urn:schemas-upnp-org:service:ConnectionManager:1"))
        XCTAssertThrowsError(try renderer(path: "http://192.168.1.27/control"))
        XCTAssertThrowsError(try renderer(base: "http://example.org/"))
    }

    func testTVHistoryRevalidatesDescriptionNotControlOrPlaybackURLs() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = TVHistory(defaults: defaults)
        let tv = try renderer()
        history.remember(tv)
        history.remember(tv)
        XCTAssertEqual(TVHistory(defaults: defaults).locations(on: lan), [descriptionURL])
        let other = WiFiLAN(address: 0xc0a80210, mask: 0xffffff00, interface: 1)
        XCTAssertTrue(history.locations(on: other).isEmpty)
        for i in 1...6 {
            let url = descriptionURL.appendingPathComponent(String(i))
            history.remember(DLNARenderer(name: tv.name, descriptionURL: url, endpoint: tv.endpoint, service: tv.service))
        }
        XCTAssertEqual(history.locations(on: lan).map(\.lastPathComponent), ["6", "5", "4", "3", "2"])
    }

    func testOnlyTheSelectedTVCanFetchThePlaylist() {
        let audience = PlaylistServer.Audience.television(lan, host)
        XCTAssertTrue(audience.accepts(.hostPort(host: NWEndpoint.Host(host), port: 5555)))
        XCTAssertTrue(audience.accepts(.hostPort(host: "::ffff:192.168.1.26", port: 5555)))
        XCTAssertFalse(audience.accepts(.hostPort(host: "192.168.1.27", port: 5555)))
        XCTAssertFalse(audience.accepts(.hostPort(host: "::1", port: 5555)))
        XCTAssertThrowsError(try PlaylistServer("sample", audience: .television(lan, "192.168.2.26")))
    }

    func testDirectCastURLExcludesLoopbackAndPrivateLibraries() throws {
        let server = try XCTUnwrap(URL(string: "https://tv.example.org"))
        let account = Account(server: server, username: "viewer", token: "fixture")
        let original = try XCTUnwrap(URL(string: "https://video.example.org/play.m3u8?part=2"))
        let local = try XCTUnwrap(URL(string: "http://127.0.0.1:1234/filtered.m3u8"))
        var plan = PlaybackPlan(url: original, account: account)
        plan.filtered = local
        XCTAssertEqual(plan.castURL, original)
        XCTAssertNil(PlaybackPlan(url: local, account: account).castURL)
        XCTAssertNil(PlaybackPlan(url: server.appendingPathComponent("api/private"), account: account).castURL)
    }

    func testFilteredCastSharesOnlyCleanManifestAndMapsBothTimelines() async throws {
        let site = try XCTUnwrap(URL(string: "https://tv.example.org"))
        let account = Account(server: site, username: "viewer", token: "fixture")
        let source = try XCTUnwrap(URL(string: "https://video.example.org/play.m3u8"))
        var plan = PlaybackPlan(url: source, account: account)
        let unfiltered = await plan.playlistForCasting()
        XCTAssertNil(unfiltered)
        let list = try XCTUnwrap(HLSFilter(["#EXTM3U", "#EXTINF:8,", "first.ts", "#EXTINF:5,", "ads/ad.ts",
                                            "#EXTINF:8,", "last.ts?sig=a%2Bb", "#EXT-X-ENDLIST"], base: source))
        let filtered = try XCTUnwrap(list.render(removing: []))
        plan.server = try PlaylistServer(filtered.text)
        plan.cuts = filtered.cuts
        let manifest = await plan.playlistForCasting()
        let text = try XCTUnwrap(manifest)
        XCTAssertTrue(text.contains("https://video.example.org/last.ts?sig=a%2Bb"))
        XCTAssertFalse(text.contains("ads/ad.ts"))
        XCTAssertFalse(text.contains(account.token))
        XCTAssertEqual(CastMode.filtered.televisionTime(15, plan: plan), 10)
        XCTAssertEqual(CastMode.filtered.historyTime(10, plan: plan), 15)
        XCTAssertEqual(CastMode.filtered.televisionTime(10, plan: plan), 8)
        XCTAssertEqual(CastMode.filtered.historyTime(8, plan: plan), 13)
        for mode in [CastMode.original, .fallback] {
            XCTAssertEqual(mode.televisionTime(15, plan: plan), 15)
            XCTAssertEqual(mode.historyTime(10, plan: plan), 10)
        }
        plan.server = try PlaylistServer(text.replacingOccurrences(of: "video.example.org", with: "127.0.0.1"))
        let loopback = await plan.playlistForCasting()
        XCTAssertNil(loopback)
        var restricted = PlaybackPlan(url: site.appendingPathComponent("api/private"), account: account)
        restricted.server = try PlaylistServer(text)
        restricted.cuts = filtered.cuts
        let authenticated = await restricted.playlistForCasting()
        XCTAssertNil(authenticated)
    }

    func testStartupChecksPlaybackAndRetriesOriginalOnlyOnce() throws {
        XCTAssertEqual(CastMode.attempts(filtered: true), [.filtered, .fallback])
        XCTAssertEqual(CastMode.attempts(filtered: false), [.original])
        let status = try renderer().request(.transport)
        XCTAssertEqual(status.value(forHTTPHeaderField: "SOAPACTION"), "\"\(service)#GetTransportInfo\"")
        func state(_ value: String, _ status: String = "OK") throws -> DLNARenderer.State {
            try DLNARenderer.parseState(Data("""
            <GetTransportInfoResponse><CurrentTransportState>\(value)</CurrentTransportState>
            <CurrentTransportStatus>\(status)</CurrentTransportStatus></GetTransportInfoResponse>
            """.utf8))
        }
        XCTAssertEqual(try state("PLAYING"), .playing)
        XCTAssertEqual(try state("STOPPED"), .stopped)
        XCTAssertEqual(try state("TRANSITIONING"), .loading)
        XCTAssertEqual(try state("PLAYING", "ERROR_OCCURRED"), .failed)
        XCTAssertEqual(CastStartup.decision(state: .playing, fetched: false, seconds: 2, elapsed: 1), .wait)
        XCTAssertEqual(CastStartup.decision(state: .playing, fetched: true, seconds: 2, elapsed: 2), .ready)
        XCTAssertEqual(CastStartup.decision(state: .failed, fetched: true, seconds: nil, elapsed: 1), .failed)
        XCTAssertEqual(CastStartup.decision(state: .stopped, fetched: true, seconds: nil, elapsed: 5), .failed)
        XCTAssertEqual(CastStartup.decision(state: .unknown, fetched: true, seconds: nil, elapsed: 4), .ready)
        XCTAssertEqual(CastStartup.decision(state: .unreachable, fetched: true, seconds: nil, elapsed: 4), .wait)
        XCTAssertEqual(CastStartup.decision(state: .unreachable, fetched: true, seconds: nil, elapsed: 11), .failed)
        XCTAssertEqual(CastStartup.decision(state: .loading, fetched: true, seconds: nil, elapsed: 11), .failed)
        XCTAssertEqual(CastStartup.decision(state: .playing, fetched: false, seconds: 2, elapsed: 11), .failed)
    }

    func testPositionAndDeviceFaults() throws {
        func reply(_ value: String) -> Data {
            Data("""
            <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>
            <u:GetPositionInfoResponse xmlns:u="\(service)"><RelTime>\(value)</RelTime></u:GetPositionInfoResponse>
            </s:Body></s:Envelope>
            """.utf8)
        }
        XCTAssertEqual(try DLNARenderer.parseReply(reply("01:02:03.5")), 3723.5)
        XCTAssertNil(try DLNARenderer.parseReply(reply("NOT_IMPLEMENTED")))
        XCTAssertNil(try DLNARenderer.parseReply(reply("00:99:59")))
        XCTAssertNil(try DLNARenderer.parseReply(Data()))
        let fault = Data(#"<s:Fault xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"/>"#.utf8)
        XCTAssertThrowsError(try DLNARenderer.parseReply(fault))
    }

    func testSOAPCommandsPreserveSignedURLsAndSeekTime() throws {
        let tv = try renderer()
        let video = try XCTUnwrap(URL(string: "https://video.example.org/play.m3u8?key=a%2Bb&part=2"))
        let request = tv.request(.set(video))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "SOAPACTION"), "\"\(service)#SetAVTransportURI\"")
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertTrue(body.contains("<CurrentURI>https://video.example.org/play.m3u8?key=a%2Bb&amp;part=2</CurrentURI>"))
        XCTAssertTrue(DLNARenderer.Command.seek(3723.9).arguments.contains("<Target>01:02:03</Target>"))
        XCTAssertTrue(DLNARenderer.Command.seek(-1).arguments.contains("<Target>00:00:00</Target>"))
        for command in [DLNARenderer.Command.play, .pause, .stop] {
            let xml = String(decoding: try XCTUnwrap(tv.request(command).httpBody), as: UTF8.self)
            XCTAssertTrue(xml.contains("<InstanceID>0</InstanceID>"))
            XCTAssertTrue(xml.contains("</u:\(command.action)>"))
        }
    }
}
