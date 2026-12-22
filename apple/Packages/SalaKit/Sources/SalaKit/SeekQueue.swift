import Foundation

/// Jumps in the film, one at a time. VLC loses a jump that arrives while it is still busy with the one before
/// (five quick taps on +30 could end 26 seconds ahead instead of 150), so quick taps become a single jump and
/// a new one leaves only when the last has landed.
public struct SeekQueue: Sendable {
    /// How long to wait for another tap before leaving.
    static let quiet = 0.35
    /// A jump lands on the nearest key frame, a few seconds off at most.
    static let near = 8.0
    /// After this long the player says where it is, whatever was asked.
    static let patience = 20.0

    static let pausedWait = 1.0

    private var asked: (target: Double, leaves: Double)?
    private var flying: (target: Double, since: Double, retried: Bool)?
    private var lastClock: Double?
    private var nearSteps = 0
    private var farSteps = 0

    public init() {}

    /// Where the film is going; nil when it is simply playing.
    public var destination: Double? { asked?.target ?? flying?.target }

    /// Someone asked to go to `target`. A finger lifted from the timeline is `final`: no other tap is coming.
    public mutating func ask(_ target: Double, at now: Double, final: Bool = false) {
        asked = (target, final ? now : now + Self.quiet)
    }

    public mutating func reset() { self = SeekQueue() }

    /// Called often with the player's clock, in seconds. Returns the jump to make now, if any.
    public mutating func next(clock: Double, paused: Bool, now: Double) -> Double? {
        if let flight = flying {
            if let last = lastClock, clock != last {
                if abs(clock - flight.target) < Self.near { nearSteps += 1 } else { farSteps += 1 }
            }
            lastClock = clock
            // VLC answers with the asked time at once, before the picture is there: only a clock that goes on counts.
            // In pause it does not go on, so there the time is all there is to go by.
            let there = nearSteps >= 2 || (paused && now - flight.since > Self.pausedWait)
            if there || now - flight.since > Self.patience {
                flying = nil
            } else if farSteps >= 4, nearSteps == 0 || abs(clock - flight.target) >= Self.near {
                // It is playing from somewhere else: the jump was lost. Ask once more, then accept.
                flying = nil
                if !flight.retried, asked == nil { return leave(for: flight.target, at: now, retried: true) }
            }
        }
        guard flying == nil, let asked, now >= asked.leaves else { return nil }
        self.asked = nil
        return leave(for: asked.target, at: now, retried: false)
    }

    private mutating func leave(for target: Double, at now: Double, retried: Bool) -> Double {
        flying = (target, now, retried)
        lastClock = nil
        nearSteps = 0
        farSteps = 0
        return target
    }
}
