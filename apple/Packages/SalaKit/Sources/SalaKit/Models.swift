import Foundation

/// Jellyfin counts time in ticks of 100 nanoseconds.
public enum Ticks {
    public static let perSecond: Int64 = 10_000_000

    public static func seconds(_ ticks: Int64?) -> Double {
        Double(ticks ?? 0) / Double(perSecond)
    }

    public static func from(seconds: Double) -> Int64 {
        Int64((seconds * Double(perSecond)).rounded())
    }
}

public struct UserData: Codable, Sendable, Equatable {
    public let playbackPositionTicks: Int64?
    public let played: Bool?
    public let playedPercentage: Double?
    public let isFavorite: Bool?
    public let lastPlayedDate: String?

    public init(playbackPositionTicks: Int64? = nil, played: Bool? = nil, playedPercentage: Double? = nil, isFavorite: Bool? = nil,
                lastPlayedDate: String? = nil) {
        self.lastPlayedDate = lastPlayedDate
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.playedPercentage = playedPercentage
        self.isFavorite = isFavorite
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks", played = "Played"
        case playedPercentage = "PlayedPercentage", isFavorite = "IsFavorite", lastPlayedDate = "LastPlayedDate"
    }
}

public struct MediaStream: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case video = "Video", audio = "Audio", subtitle = "Subtitle", other }

    public let index: Int
    public let type: String?
    public let codec: String?
    public let language: String?
    public let displayTitle: String?
    public let title: String?
    public let width: Int?
    public let height: Int?
    public let channels: Int?
    public let videoRange: String?
    public let videoRangeType: String?
    public let isDefault: Bool?
    public let isExternal: Bool?

    public var id: Int { index }
    public var kind: Kind { Kind(rawValue: type ?? "") ?? .other }

    public init(index: Int, type: String?, codec: String?, language: String? = nil, displayTitle: String? = nil, title: String? = nil,
                width: Int? = nil, height: Int? = nil, channels: Int? = nil, videoRange: String? = nil, videoRangeType: String? = nil,
                isDefault: Bool? = nil, isExternal: Bool? = nil) {
        self.index = index; self.type = type; self.codec = codec; self.language = language; self.displayTitle = displayTitle
        self.title = title; self.width = width; self.height = height; self.channels = channels; self.videoRange = videoRange
        self.videoRangeType = videoRangeType; self.isDefault = isDefault; self.isExternal = isExternal
    }

    enum CodingKeys: String, CodingKey {
        case index = "Index", type = "Type", codec = "Codec", language = "Language", displayTitle = "DisplayTitle"
        case title = "Title", width = "Width", height = "Height", channels = "Channels", videoRange = "VideoRange"
        case videoRangeType = "VideoRangeType", isDefault = "IsDefault", isExternal = "IsExternal"
    }

    /// A subtitle made of text, which Jellyfin can hand out as a separate file.
    public var isTextSubtitle: Bool { kind == .subtitle && !isGraphicSubtitle }

    /// A subtitle drawn as pictures (Blu-ray PGS, DVD): only some players can show it.
    public var isGraphicSubtitle: Bool {
        guard kind == .subtitle, let codec = codec?.lowercased() else { return false }
        return ["pgssub", "pgs", "hdmv_pgs_subtitle", "dvdsub", "dvd_subtitle", "dvbsub", "vobsub"].contains(codec)
    }
}

public struct MediaSource: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let container: String?
    public let size: Int64?
    public let bitrate: Int?
    public let mediaStreams: [MediaStream]?

    public init(id: String, container: String?, size: Int64? = nil, bitrate: Int? = nil, mediaStreams: [MediaStream]?) {
        self.id = id; self.container = container; self.size = size; self.bitrate = bitrate; self.mediaStreams = mediaStreams
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", container = "Container", size = "Size", bitrate = "Bitrate", mediaStreams = "MediaStreams"
    }

    public var streams: [MediaStream] { mediaStreams ?? [] }
    public var video: MediaStream? { streams.first { $0.kind == .video } }
    public var audio: [MediaStream] { streams.filter { $0.kind == .audio } }
    public var subtitles: [MediaStream] { streams.filter { $0.kind == .subtitle } }
    /// Subtitles inside the file, in the order the player lists them.
    public var embeddedSubtitles: [MediaStream] { subtitles.filter { $0.isExternal != true }.sorted { $0.index < $1.index } }
    /// Subtitles in separate files next to the film: the player has to load them on its own.
    public var externalSubtitles: [MediaStream] { subtitles.filter { $0.isExternal == true }.sorted { $0.index < $1.index } }
}

/// The subset of Jellyfin's `BaseItemDto` that Sala reads for a film.
public struct Movie: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let name: String?
    public let originalTitle: String?
    public let productionYear: Int?
    public let runTimeTicks: Int64?
    public let overview: String?
    public let genres: [String]?
    public let officialRating: String?
    public let communityRating: Double?
    public let imageTags: [String: String]?
    public let backdropImageTags: [String]?
    public let userData: UserData?
    public let mediaSources: [MediaSource]?

    public init(id: String, name: String?, originalTitle: String? = nil, productionYear: Int? = nil, runTimeTicks: Int64? = nil,
                overview: String? = nil, genres: [String]? = nil, officialRating: String? = nil, communityRating: Double? = nil,
                imageTags: [String: String]? = nil, backdropImageTags: [String]? = nil, userData: UserData? = nil,
                mediaSources: [MediaSource]? = nil) {
        self.id = id; self.name = name; self.originalTitle = originalTitle; self.productionYear = productionYear
        self.runTimeTicks = runTimeTicks; self.overview = overview; self.genres = genres; self.officialRating = officialRating
        self.communityRating = communityRating; self.imageTags = imageTags; self.backdropImageTags = backdropImageTags
        self.userData = userData; self.mediaSources = mediaSources
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", originalTitle = "OriginalTitle", productionYear = "ProductionYear"
        case runTimeTicks = "RunTimeTicks", overview = "Overview", genres = "Genres", officialRating = "OfficialRating"
        case communityRating = "CommunityRating", imageTags = "ImageTags", backdropImageTags = "BackdropImageTags"
        case userData = "UserData", mediaSources = "MediaSources"
    }

    public static func == (lhs: Movie, rhs: Movie) -> Bool { lhs.id == rhs.id && lhs.userData == rhs.userData }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public var title: String { name ?? "Senza titolo" }
    public var durationSeconds: Double { Ticks.seconds(runTimeTicks) }
    public var resumeSeconds: Double { Ticks.seconds(userData?.playbackPositionTicks) }
    public var canResume: Bool { resumeSeconds > 30 && !(userData?.played ?? false) }
    public var progress: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(1, resumeSeconds / durationSeconds)
    }
}

public struct MoviesPage: Codable, Sendable, Equatable {
    public let items: [Movie]
    public let totalRecordCount: Int?

    public init(items: [Movie], totalRecordCount: Int?) {
        self.items = items
        self.totalRecordCount = totalRecordCount
    }

    enum CodingKeys: String, CodingKey { case items = "Items", totalRecordCount = "TotalRecordCount" }
}
