import Foundation

/// Which player opens a file. The system player is smoother and uses less battery,
/// but it only reads MP4/MOV with codecs Apple supports; VLC reads everything else.
public enum PlayerKind: String, Sendable, CaseIterable, Codable {
    case system
    case vlc

    public var label: String {
        switch self {
        case .system: "Player di sistema"
        case .vlc: "VLC"
        }
    }
}

public enum PlayerPreference: String, Sendable, CaseIterable, Codable {
    case automatic, system, vlc

    public var label: String {
        switch self {
        case .automatic: "Automatico"
        case .system: "Sistema"
        case .vlc: "VLC"
        }
    }
}

public struct PlayerDecision: Sendable, Equatable {
    public let kind: PlayerKind
    /// Why the automatic choice went to VLC, in words for the person. Empty for the system player.
    public let reasons: [String]
}

public enum PlayerChoice {
    static let systemContainers: Set<String> = ["mp4", "m4v", "mov"]
    static let systemVideoCodecs: Set<String> = ["h264", "avc", "hevc", "h265", "mpeg4"]
    static let systemAudioCodecs: Set<String> = ["aac", "ac3", "eac3", "mp3", "alac", "flac", "opus"]

    public static func decide(_ source: MediaSource, preference: PlayerPreference = .automatic) -> PlayerDecision {
        switch preference {
        case .system: return PlayerDecision(kind: .system, reasons: [])
        case .vlc: return PlayerDecision(kind: .vlc, reasons: ["Scelto da te"])
        case .automatic: break
        }
        var reasons: [String] = []
        let containers = Set((source.container ?? "").lowercased().split(separator: ",").map(String.init))
        if containers.isDisjoint(with: systemContainers) {
            reasons.append("Il file è \((source.container ?? "sconosciuto").uppercased())")
        }
        if let codec = source.video?.codec?.lowercased(), !systemVideoCodecs.contains(codec) {
            reasons.append("Video \(codec.uppercased())")
        }
        let audio = source.audio
        if !audio.isEmpty, !audio.contains(where: { systemAudioCodecs.contains($0.codec?.lowercased() ?? "") }) {
            reasons.append("Audio \(audio.compactMap { $0.codec?.uppercased() }.first ?? "sconosciuto")")
        }
        if source.subtitles.contains(where: \.isGraphicSubtitle) {
            reasons.append("Sottotitoli in immagini")
        }
        return PlayerDecision(kind: reasons.isEmpty ? .system : .vlc, reasons: reasons)
    }
}
