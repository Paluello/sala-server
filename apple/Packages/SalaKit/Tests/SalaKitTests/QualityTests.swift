import XCTest
@testable import SalaKit

final class QualityTests: XCTestCase {
    /// "Adaline": 6.86 GB in 113 minutes, about 8.1 Mbps, and Jellyfin's own number is higher.
    private let light = MediaSource(id: "a", container: "mkv", size: 6_860_000_000, bitrate: 9_380_000, mediaStreams: nil)
    private let heavy = MediaSource(id: "b", container: "mkv", size: 30_000_000_000, mediaStreams: nil)
    private let seconds = 6765.0

    func testNoConversionHeavierThanTheFilm() {
        XCTAssertEqual(light.offeredQualities(seconds: seconds), [.original, .low])
        XCTAssertEqual(heavy.offeredQualities(seconds: seconds), StreamQuality.allCases)
        for quality in light.offeredQualities(seconds: seconds) where quality.isConverted {
            XCTAssertLessThan(light.expectedBytes(quality: quality, seconds: seconds)!, 6_860_000_000)
        }
        // Nothing known about the file: every choice stays.
        XCTAssertEqual(MediaSource(id: "c", container: nil, mediaStreams: nil).offeredQualities(seconds: 0), StreamQuality.allCases)
    }

    func testAHeavierPreferenceBecomesTheOriginal() {
        XCTAssertEqual(light.sensibleQuality(.high, seconds: seconds), .original)
        XCTAssertEqual(light.sensibleQuality(.low, seconds: seconds), .low)
        XCTAssertEqual(heavy.sensibleQuality(.high, seconds: seconds), .high)
    }

    func testTheNextOneDownIsReallyLighter() {
        XCTAssertEqual(light.lighterQuality(than: .original, seconds: seconds), .low)
        XCTAssertEqual(heavy.lighterQuality(than: .original, seconds: seconds), .medium)
        XCTAssertEqual(heavy.lighterQuality(than: .medium, seconds: seconds), .low)
        XCTAssertNil(heavy.lighterQuality(than: .low, seconds: seconds))
    }

    func testAwayWithoutAMeasureStaysOnALightOriginal() {
        let offered = light.offeredQualities(seconds: seconds)
        XCTAssertEqual(AwayQuality.choose(speed: nil, film: 8_100_000, relay: false, preferred: .original, offered: offered).quality, .original)
        XCTAssertEqual(AwayQuality.choose(speed: 6_000_000, film: 8_100_000, relay: false, preferred: .original, offered: offered).quality, .low)
    }

    func testSlowOnlyWhenTheDataIsLate() {
        func wait(_ seconds: Double, bytesPerSecond: Double) -> LoadProgress {
            var progress = LoadProgress(target: 3_000_000)
            for _ in 0..<Int(seconds * 2) { progress.add(bytes: bytesPerSecond / 2, seconds: 0.5) }
            return progress
        }
        XCTAssertTrue(wait(10, bytesPerSecond: 200_000).isTooSlow)
        XCTAssertFalse(wait(9, bytesPerSecond: 200_000).isTooSlow)
        XCTAssertFalse(wait(20, bytesPerSecond: 5_000_000).isTooSlow)   // it is all here: something else is late
        XCTAssertFalse(wait(20, bytesPerSecond: 0).isTooSlow)           // nobody answers: a lighter film would not help
    }
}
