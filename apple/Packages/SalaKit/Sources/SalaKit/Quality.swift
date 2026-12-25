import Foundation

/// How the film reaches the iPad. Original sends the file as it is (best picture, the NAS only reads it);
/// the others ask Jellyfin to convert it while you watch, lighter for a slow or distant connection.
public enum StreamQuality: String, Sendable, CaseIterable, Codable {
    case original, high, medium, low

    public var label: String {
        switch self {
        case .original: "Originale"
        case .high: "Alta"
        case .medium: "Media"
        case .low: "Bassa"
        }
    }

    public var detail: String {
        switch self {
        case .original: "Il file così com'è, senza conversioni"
        case .high: "1080p, circa 20 Mbps"
        case .medium: "1080p, circa 8 Mbps"
        case .low: "720p, circa 3 Mbps"
        }
    }

    public var isConverted: Bool { self != .original }

    var videoBitrate: Int {
        switch self {
        case .original: 0
        case .high: 20_000_000
        case .medium: 8_000_000
        case .low: 3_000_000
        }
    }

    static let audioBitrate = 384_000

    var maxWidth: Int { self == .low ? 1280 : 1920 }
}

extension MediaSource {
    /// The qualities worth offering for this film: the original, and only the conversions that weigh clearly less.
    /// An 8 Mbps file "in Alta" would be heavier than itself, look no better and keep the NAS busy.
    public func offeredQualities(seconds: Double) -> [StreamQuality] {
        let film = averageBitrate(seconds: seconds) ?? .infinity
        return StreamQuality.allCases.filter {
            !$0.isConverted || Double($0.videoBitrate + StreamQuality.audioBitrate) < film * 0.9
        }
    }

    /// The quality asked, or the original when converting this film would only make it heavier.
    public func sensibleQuality(_ asked: StreamQuality, seconds: Double) -> StreamQuality {
        offeredQualities(seconds: seconds).contains(asked) ? asked : .original
    }

    /// The next one down that is really lighter, nil when there is none.
    public func lighterQuality(than quality: StreamQuality, seconds: Double) -> StreamQuality? {
        let lower = StreamQuality.allCases.drop { $0 != quality }.dropFirst()
        let offered = offeredQualities(seconds: seconds)
        // From the original straight to a conversion that makes a difference: Alta is still 20 Mbps.
        return lower.first { $0 != .high && offered.contains($0) }
    }
}

extension JellyfinURLs {
    /// A stream Jellyfin converts on the fly (HLS), at the quality asked, with one audio track.
    ///
    /// The pieces are MPEG-TS, never MP4: Jellyfin converts from the point asked, and only in TS do the pieces keep
    /// their place in the film. In MP4 every conversion counts from zero, so a resumed film showed (and told Jellyfin)
    /// minute 0, and VLC closed after a jump.
    public static func converted(session: JellyfinSession, deviceId: String, itemId: String, mediaSourceId: String,
                                 playSessionId: String, quality: StreamQuality, audioStreamIndex: Int?) -> URL {
        var query: [(String, String)] = [
            ("DeviceId", deviceId), ("MediaSourceId", mediaSourceId), ("PlaySessionId", playSessionId),
            ("api_key", session.accessToken),
            ("VideoCodec", "h264,hevc"), ("AudioCodec", "aac,ac3,eac3"),
            ("VideoBitrate", String(quality.videoBitrate)), ("AudioBitrate", "384000"),
            ("MaxWidth", String(quality.maxWidth)), ("TranscodingMaxAudioChannels", "6"),
            ("SegmentContainer", "ts"), ("MinSegments", "1"), ("BreakOnNonKeyFrames", "true"),
        ]
        if let audioStreamIndex { query.append(("AudioStreamIndex", String(audioStreamIndex))) }
        return build(session, "Videos/\(itemId)/master.m3u8", query)
    }
}

extension JellyfinClient {
    /// Ends a conversion on the NAS, so it stops working for a stream nobody watches.
    public func stopConversion(deviceId: String, playSessionId: String) async throws {
        try await send(request("DELETE", "Videos/ActiveEncodings", query: [
            URLQueryItem(name: "DeviceId", value: deviceId),
            URLQueryItem(name: "PlaySessionId", value: playSessionId),
        ]))
    }
}
