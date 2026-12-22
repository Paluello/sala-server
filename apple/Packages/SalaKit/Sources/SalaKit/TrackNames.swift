import Foundation

extension MediaStream {
    /// The track as a person would say it: "Italiano 5.1", "Inglese". No codec names.
    public var friendlyName: String? {
        guard let language, language != "und",
              let name = Locale(identifier: "it").localizedString(forLanguageCode: language) else { return nil }
        let word = name.prefix(1).uppercased() + name.dropFirst()
        guard kind == .audio, let channels else { return word }
        switch channels {
        case 1: return word + " mono"
        case 2: return word + " stereo"
        case 6: return word + " 5.1"
        case 8: return word + " 7.1"
        default: return word
        }
    }

    /// One name for each track, in order. Tracks that would read the same keep the longer name Jellyfin gives them.
    public static func names(_ streams: [MediaStream]) -> [String] {
        let short = streams.map(\.friendlyName)
        return streams.enumerated().map { i, stream in
            if let name = short[i], short.filter({ $0 == name }).count == 1 { return name }
            if let title = stream.displayTitle, !title.isEmpty { return title }
            return short[i] ?? stream.codec?.uppercased() ?? "Traccia \(stream.index)"
        }
    }
}

extension MediaSource {
    /// "4K, HDR" or "1080p": what the picture is, in the words printed on the box.
    public var picture: String? {
        guard let video, let width = video.width else { return nil }
        let size = width >= 3200 ? "4K" : width >= 1800 ? "1080p" : width >= 1200 ? "720p" : "\(width)×\(video.height ?? 0)"
        let range = video.videoRangeType?.uppercased() ?? "SDR"
        if range.hasPrefix("DOVI") { return size + ", Dolby Vision" }
        return range == "SDR" || range.isEmpty || range == "UNKNOWN" ? size : size + ", HDR"
    }
}
