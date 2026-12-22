import XCTest
@testable import SalaKit

final class SeekQueueTests: XCTestCase {
    func testQuickTapsBecomeOneJump() {
        var queue = SeekQueue(), sent: [Double] = []
        for tap in 1...5 {
            let now = Double(tap) * 0.3
            queue.ask(100 + Double(tap) * 30, at: now)
            if let jump = queue.next(clock: 100, paused: false, now: now + 0.1) { sent.append(jump) }
        }
        XCTAssertEqual(queue.destination, 250)
        if let jump = queue.next(clock: 100, paused: false, now: 2) { sent.append(jump) }
        XCTAssertEqual(sent, [250])
    }

    func testTheNextJumpWaitsForTheFirstToLand() {
        var queue = SeekQueue()
        queue.ask(130, at: 0, final: true)
        XCTAssertEqual(queue.next(clock: 100, paused: false, now: 0), 130)
        queue.ask(160, at: 1, final: true)
        // VLC says 130 at once, but the film has not moved yet.
        XCTAssertNil(queue.next(clock: 100, paused: false, now: 1))
        XCTAssertNil(queue.next(clock: 130, paused: false, now: 1.5))
        XCTAssertNil(queue.next(clock: 130, paused: false, now: 2))
        XCTAssertEqual(queue.destination, 160)
        XCTAssertEqual(queue.next(clock: 130.5, paused: false, now: 2.5), 160)
    }

    func testLandingFreesTheClock() {
        var queue = SeekQueue()
        queue.ask(130, at: 0, final: true)
        _ = queue.next(clock: 100, paused: false, now: 0)
        for (now, clock) in [(0.5, 130.0), (1, 127), (1.5, 127.5)] { XCTAssertNil(queue.next(clock: clock, paused: false, now: now)) }
        XCTAssertNil(queue.destination)
    }

    func testALostJumpIsAskedOnceMore() {
        var queue = SeekQueue(), sent: [Double] = []
        queue.ask(250, at: 0, final: true)
        for step in 0..<20 {
            if let jump = queue.next(clock: 126 + Double(step) * 0.5, paused: false, now: Double(step) * 0.5) { sent.append(jump) }
        }
        XCTAssertEqual(sent, [250, 250])
        XCTAssertNil(queue.destination)
    }

    func testInPauseTheClockStandsStill() {
        var queue = SeekQueue()
        queue.ask(130, at: 0, final: true)
        _ = queue.next(clock: 100, paused: true, now: 0)
        XCTAssertNil(queue.next(clock: 100, paused: true, now: 0.5))
        XCTAssertEqual(queue.destination, 130)
        XCTAssertNil(queue.next(clock: 100, paused: true, now: 1.5))
        XCTAssertNil(queue.destination)
    }

    func testAStuckJumpGivesUp() {
        var queue = SeekQueue()
        queue.ask(130, at: 0, final: true)
        _ = queue.next(clock: 100, paused: false, now: 0)
        XCTAssertNil(queue.next(clock: 100, paused: false, now: 21))
        XCTAssertNil(queue.destination)
    }
}
