import Foundation
@testable import Ponte
import SalaKit
import XCTest

final class PonteTests: XCTestCase {
    private struct Given: Decodable { let ticket: String; let token: String; let code: String }

    private static let given = try! JSONDecoder().decode(Given.self, from: Data(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["PONTE"]!)))
    private var info: BridgeInfo { BridgeInfo(ticket: Self.given.ticket, token: Self.given.token) }

    private func get(_ path: String, port: UInt16, range: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        if let range { request.setValue("bytes=\(range)", forHTTPHeaderField: "Range") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, response as! HTTPURLResponse)
    }

    private func isFilm(_ data: Data, from start: Int) -> Bool {
        data.enumerated().allSatisfy { Int($1) == (start + $0) % 256 }
    }

    func testFilmPiecesArriveWholeEvenTogether() async throws {
        let tunnel = BridgeTunnel(info: info)
        let ports = try await tunnel.start()
        let port = try XCTUnwrap(ports[.jellyfin])
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for start in [0, 1_000_003, 30_000_001, 59_000_000] {
                group.addTask {
                    let (data, response) = try await self.get("film", port: port, range: "\(start)-\(start + 999_999)")
                    return response.statusCode == 206 && data.count == 1_000_000 && self.isFilm(data, from: start)
                }
            }
            for try await good in group { XCTAssertTrue(good) }
        }
        let (_, server) = try await get("serving", port: try XCTUnwrap(ports[.server]))
        XCTAssertEqual(server.statusCode, 200)
        let path = await tunnel.path()
        print("Ponte: \(path?.text ?? "nessuna strada")")
        XCTAssertNotNil(path)
        await tunnel.stop()
    }

    func testAJumpStopsTheServerFromReading() async throws {
        let tunnel = BridgeTunnel(info: info)
        let port = try await tunnel.start()[.jellyfin]!
        let (bytes, _) = try await URLSession.shared.bytes(from: URL(string: "http://127.0.0.1:\(port)/film")!)
        var seen = 0
        for try await _ in bytes { seen += 1; if seen == 200_000 { break } }
        bytes.task.cancel()
        var serving = ""
        for _ in 0..<30 {
            serving = String(decoding: try await get("serving", port: port).0, as: UTF8.self)
            if serving == "0" { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertEqual(serving, "0")
        await tunnel.stop()
    }

    /// On this one machine the network is not the limit: a slow film would be the bridge's own fault.
    func testAWholeFilmIsNotHeldBack() async throws {
        let tunnel = BridgeTunnel(info: info)
        let port = try await tunnel.start()[.jellyfin]!
        let start = Date()
        let (data, _) = try await get("film", port: port)
        let speed = Double(data.count) * 8 / Date().timeIntervalSince(start)
        print("Ponte: film a \(Int(speed / 1e6)) Mbps")
        XCTAssertEqual(data.count, 60_000_000)
        XCTAssertGreaterThan(speed, 100e6)
        await tunnel.stop()
    }

    func testSpeedIsMeasured() async throws {
        let tunnel = BridgeTunnel(info: info)
        _ = try await tunnel.start()
        let speed = await tunnel.speed()
        print("Ponte: \(Int((speed ?? 0) / 1e6)) Mbps")
        XCTAssertGreaterThan(try XCTUnwrap(speed), 1e6)
        await tunnel.stop()
    }

    func testOpeningAgainKeepsTheSamePorts() async throws {
        let first = BridgeTunnel(info: info)
        let before = try await first.start()
        _ = try await get("film", port: before[.jellyfin]!, range: "0-9")
        await first.stop()
        let second = BridgeTunnel(info: info)
        let after = try await second.start()
        XCTAssertEqual(before, after)
        let (data, _) = try await get("film", port: after[.jellyfin]!, range: "5-9")
        XCTAssertEqual([UInt8](data), [5, 6, 7, 8, 9])
        await second.stop()
    }

    func testPairingWorksOnceAndGivesTheToken() async throws {
        let invite = try XCTUnwrap(SalaBridge.PairInvite("sala://pair?t=\(Self.given.ticket)&c=\(Self.given.code)"))
        let token = try await BridgeTunnel.pair(invite)
        XCTAssertEqual(token, Self.given.token)
        do {
            _ = try await BridgeTunnel.pair(invite)
            XCTFail("a code works only once")
        } catch SalaError.server(let code, _) {
            XCTAssertEqual(code, "pair_refused")
        }
    }

    func testAWrongTokenOpensNothing() async throws {
        let tunnel = BridgeTunnel(info: BridgeInfo(ticket: Self.given.ticket, token: "sbagliato"))
        let port = try await tunnel.start()[.jellyfin]!
        do {
            _ = try await get("film", port: port, range: "0-9")
            XCTFail("the server must refuse")
        } catch is URLError {}
        await tunnel.stop()
    }
}
