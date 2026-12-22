import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import SalaKit

final class BridgeTests: XCTestCase {
    private let home = URL(string: "http://192.168.1.5:8899")!
    private let local = URL(string: "http://127.0.0.1:5050")!

    func testBridgeInfoIsReadFromTheServer() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"status":"online","ticket":"endpointabc","token":"t0k","alpn":"sala/bridge/1","endpointId":"e1","connections":0}"#))
        }
        let info = try await SalaServerClient(baseURL: URL(string: "http://nas:8585")!, token: "x", transport: transport).bridge()
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/v1/bridge")
        XCTAssertEqual(info, BridgeInfo(ticket: "endpointabc", token: "t0k"))
        XCTAssertTrue(info.isUsable)
        XCTAssertFalse(BridgeInfo(status: "off", ticket: nil, token: "t").isUsable)
    }

    func testHeadersAreLengthPrefixedJSON() throws {
        func body(_ data: Data) throws -> NSDictionary {
            XCTAssertEqual(data.prefix(4).reduce(0) { $0 << 8 | Int($1) }, data.count - 4)
            return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(data.dropFirst(4))) as? NSDictionary)
        }
        XCTAssertEqual(try body(SalaBridge.header(token: "abc", target: .jellyfin)), ["token": "abc", "target": "jellyfin"])
        XCTAssertEqual(try body(SalaBridge.pairHeader(code: "C")), ["token": "C", "target": "pair"])
        XCTAssertEqual(try body(SalaBridge.speedHeader(token: "abc", bytes: 4)), ["token": "abc", "target": "speed", "bytes": 4])
    }

    func testReplyKeepsTheBytesAfterIt() throws {
        var buffer = SalaBridge.frame(Data(#"{"ok":true,"token":"secret"}"#.utf8))
        XCTAssertNil(try SalaBridge.reply(in: buffer.prefix(5)))
        buffer.append(Data("HTTP/1.1".utf8))
        let (reply, rest) = try XCTUnwrap(try SalaBridge.reply(in: buffer))
        XCTAssertTrue(reply.ok)
        XCTAssertEqual(reply.token, "secret")
        XCTAssertEqual(String(decoding: rest, as: UTF8.self), "HTTP/1.1")
        XCTAssertThrowsError(try SalaBridge.reply(in: Data("HTTP/1.1 400".utf8)))
    }

    func testPairInviteFromQROrPaste() throws {
        let invite = try XCTUnwrap(SalaBridge.PairInvite("  sala://pair?t=endpointabc&c=ABCD-EFGH&n=Casa+NAS \n"))
        XCTAssertEqual(invite.ticket, "endpointabc")
        XCTAssertEqual(invite.code, "ABCD-EFGH")
        XCTAssertNil(SalaBridge.PairInvite("jade://pair?t=x&c=y"))
        XCTAssertNil(SalaBridge.PairInvite("sala://pair?t=x"))
    }

    func testRequestsTakeTheWayOfTheMoment() async throws {
        let table = RouteTable()
        let transport = MockTransport { _ in (200, Data()) }
        let routed = RoutedTransport(transport, table: table)
        let request = URLRequest(url: URL(string: "http://192.168.1.5:8899/jellyfin/Items?a=1%2B2")!)
        async let waiting = routed.send(request)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(transport.requests.isEmpty, "nothing leaves before the first decision")
        table.decide([(home: home, now: local)])
        _ = try await waiting
        table.decide([])
        _ = try await routed.send(request)
        XCTAssertEqual(transport.requests.map { $0.url!.absoluteString },
                       ["http://127.0.0.1:5050/jellyfin/Items?a=1%2B2", "http://192.168.1.5:8899/jellyfin/Items?a=1%2B2"])
    }

    func testOnlyTheHomeServersAreTurned() {
        let table = RouteTable()
        table.decide([(home: home, now: local), (home: .serverStandIn, now: URL(string: "http://127.0.0.1:6060")!)])
        XCTAssertEqual(table.now(URL(string: "http://192.168.1.5:8585/api")!).absoluteString, "http://192.168.1.5:8585/api")
        XCTAssertEqual(table.now(URL(string: "http://sala-server.iroh/api/v1/health")!).absoluteString, "http://127.0.0.1:6060/api/v1/health")
    }

    func testTroubleIsToldAndTheRetryTakesTheNewWay() async throws {
        let table = RouteTable()
        table.decide([])
        let transport = MockTransport { request in
            if request.url?.host() == "192.168.1.5" { throw URLError(.cannotConnectToHost) }
            return (200, Data())
        }
        let (home, local) = (home, local)
        let routed = RetryingTransport(RoutedTransport(transport, table: table) { table.decide([(home: home, now: local)]) },
                                       pauses: [.milliseconds(1)])
        _ = try await routed.send(URLRequest(url: home, timeoutInterval: 15))
        XCTAssertEqual(transport.requests.map { $0.url!.host() }, ["192.168.1.5", "127.0.0.1"])
    }

    func testLocalAddressKeepsThePath() {
        XCTAssertEqual(SalaBridge.local(URL(string: "https://film.casa.it:8920/jellyfin")!, port: 5050).absoluteString, "http://127.0.0.1:5050/jellyfin")
        XCTAssertEqual(SalaBridge.local(home, port: 80).absoluteString, "http://127.0.0.1:80")
        XCTAssertTrue(URL.jellyfinStandIn.isStandIn)
        XCTAssertFalse(home.isStandIn)
    }

    func testAwayQualityFollowsTheMeasuredSpeed() {
        func pick(_ mbps: Double?, film: Double? = 10, relay: Bool = false, preferred: StreamQuality = .original) -> AwayQuality {
            .choose(speed: mbps.map { $0 * 1e6 }, film: film.map { $0 * 1e6 }, relay: relay, preferred: preferred)
        }
        XCTAssertEqual(pick(35, film: 25).quality, .high)
        XCTAssertEqual(pick(40).quality, .original)
        XCTAssertEqual(pick(14).quality, .medium)
        XCTAssertEqual(pick(6), AwayQuality(quality: .low, isTight: false))
        XCTAssertEqual(pick(2), AwayQuality(quality: .low, isTight: true))
        XCTAssertEqual(pick(100, preferred: .medium).quality, .medium, "never more than what was chosen")
        XCTAssertEqual(pick(100, relay: true).quality, .medium, "a relay is shared")
        XCTAssertEqual(pick(100, film: 5, relay: true).quality, .original, "light enough to go as it is")
        XCTAssertEqual(pick(nil).quality, .medium)
        XCTAssertEqual(pick(nil, preferred: .low).quality, .low)
        XCTAssertEqual(pick(40, film: nil).quality, .high, "unknown file: not the original")
    }

    func testAverageBitrateIsSizeOverLength() {
        XCTAssertEqual(MediaSource(id: "a", container: "mkv", size: 9_000_000_000, mediaStreams: nil).averageBitrate(seconds: 7200), 10_000_000)
        XCTAssertEqual(MediaSource(id: "a", container: "mkv", bitrate: 5, mediaStreams: nil).averageBitrate(seconds: 7200), 5)
    }
}
