@testable import SalaKit
import XCTest

final class LoadProgressTests: XCTestCase {
    func testSilentInTheFirstSecond() {
        var load = LoadProgress(target: 6_000_000)
        load.add(bytes: 1_000_000, seconds: 0.5)
        XCTAssertNil(load.line)
    }

    func testPercentAndTimeLeft() {
        var load = LoadProgress(target: 6_000_000)
        load.add(bytes: 1_000_000, seconds: 0.5)
        load.add(bytes: 1_000_000, seconds: 0.5)
        XCTAssertEqual(load.fraction, 2.0 / 6, accuracy: 0.001)
        XCTAssertEqual(load.secondsLeft ?? 0, 2, accuracy: 0.01)
        XCTAssertEqual(load.line, "33% · mancano circa 2 s")
        XCTAssertEqual(load.detail, "2,0 MB · 2,0 MB/s")
    }

    func testWaitingForTheServer() {
        var load = LoadProgress(target: 6_000_000)
        for _ in 0..<4 { load.add(bytes: 0, seconds: 0.5) }
        XCTAssertNil(load.line)
        for _ in 0..<2 { load.add(bytes: 0, seconds: 0.5) }
        XCTAssertEqual(load.line, "Aspetto il server…")
        XCTAssertNil(load.secondsLeft)
    }

    func testNeverFullBeforeThePicture() {
        var load = LoadProgress(target: 1_000_000)
        load.add(bytes: 3_000_000, seconds: 1)
        XCTAssertEqual(load.fraction, 0.99)
        XCTAssertEqual(load.line, "Quasi pronto…")
    }

    func testBitrate() {
        XCTAssertEqual(StreamQuality.original.bitsPerSecond(original: 12_000_000), 12_000_000)
        XCTAssertEqual(StreamQuality.low.bitsPerSecond(original: 12_000_000), 3_384_000)
        XCTAssertNil(StreamQuality.original.bitsPerSecond(original: nil))
    }
}
