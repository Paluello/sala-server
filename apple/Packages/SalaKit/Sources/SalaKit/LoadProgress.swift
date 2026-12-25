import Foundation

/// What the player tells while it waits: how much has arrived, how fast, and about how long is left.
public struct LoadProgress: Sendable, Equatable {
    /// Bytes the player wants before it shows the picture.
    public var target: Double
    public private(set) var loaded: Double = 0
    /// Bytes per second, smoothed so the number does not jump at every look.
    public private(set) var rate: Double = 0
    public private(set) var waited: Double = 0

    public init(target: Double = 0) { self.target = target }

    public mutating func add(bytes: Double, seconds: Double) {
        guard seconds > 0 else { return }
        loaded += bytes
        waited += seconds
        let now = bytes / seconds
        rate = waited <= seconds ? now : rate * 0.7 + now * 0.3
    }

    /// 0...0.99: it is never full until the picture is really there.
    public var fraction: Double { target > 0 ? min(loaded / target, 0.99) : 0 }

    /// Ten seconds of waiting, with data on its way but not even enough to start: only this is a slow connection.
    /// When the data is here, or none is coming at all, the wait has another cause and a lighter film would not help.
    public var isTooSlow: Bool { waited >= 10 && loaded > 0 && loaded < target }

    public var secondsLeft: Double? {
        guard rate >= 10_000, loaded < target else { return nil }
        return (target - loaded) / rate
    }

    /// One line under the spinner, nil in the first second (most starts never need it).
    public var line: String? {
        guard waited >= 1 else { return nil }
        if loaded == 0 { return waited >= 3 ? "Aspetto il server…" : nil }
        if loaded >= target { return "Quasi pronto…" }
        let left = secondsLeft.map { $0 < 1.5 ? "manca un attimo" : "mancano circa \(Int($0.rounded())) s" }
        return [Self.percent(fraction), left].compactMap { $0 }.joined(separator: " · ")
    }

    /// "12,4 MB · 3,1 MB/s"
    public var detail: String? {
        guard loaded > 0 else { return nil }
        return "\(Self.megabytes(loaded)) MB · \(Self.megabytes(rate)) MB/s"
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded(.down)))%" }

    static func megabytes(_ bytes: Double) -> String {
        let mb = bytes / 1_000_000
        return mb.formatted(.number.precision(.fractionLength(mb < 10 ? 1 : 0)).locale(Locale(identifier: "it_IT")))
    }
}

extension StreamQuality {
    /// Bits per second of the stream, when Sala knows it: the file's own for the original, the asked one for a conversion.
    public func bitsPerSecond(original: Int?) -> Int? {
        isConverted ? videoBitrate + Self.audioBitrate : original
    }
}
