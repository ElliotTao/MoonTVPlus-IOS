import XCTest
@testable import MoonTVPlus

final class DLNATests: XCTestCase {
    private let host = "192.168.1.26"
    private let descriptionURL = URL(string: "http://192.168.1.26:8000/tv/device.xml")!
    private let service = "urn:schemas-upnp-org:service:AVTransport:2"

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

    func testTVReceivesOnlyTheOriginalPublicStream() throws {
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
