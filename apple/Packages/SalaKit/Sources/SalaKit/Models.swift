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
    /// Series and seasons: episodes not watched yet.
    public let unplayedItemCount: Int?

    public init(playbackPositionTicks: Int64? = nil, played: Bool? = nil, playedPercentage: Double? = nil, isFavorite: Bool? = nil,
                lastPlayedDate: String? = nil, unplayedItemCount: Int? = nil) {
        self.lastPlayedDate = lastPlayedDate
        self.unplayedItemCount = unplayedItemCount
        self.playbackPositionTicks = playbackPositionTicks
        self.played = played
        self.playedPercentage = playedPercentage
        self.isFavorite = isFavorite
    }

    enum CodingKeys: String, CodingKey {
        case playbackPositionTicks = "PlaybackPositionTicks", played = "Played"
        case playedPercentage = "PlayedPercentage", isFavorite = "IsFavorite", lastPlayedDate = "LastPlayedDate"
        case unplayedItemCount = "UnplayedItemCount"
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

    /// An MPEG-TS file, like the lighter copies Jellyfin makes for a download. VLC's own TS reader runs through such a
    /// file in a few seconds as soon as a subtitle file is added beside it, so the player opens it with FFmpeg's.
    public var isTransportStream: Bool {
        ["ts", "mpegts", "m2ts", "mts"].contains(container?.split(separator: ",").first?.lowercased() ?? "")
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

/// The subset of Jellyfin's `BaseItemDto` that Sala reads for a film. Series, seasons and episodes use it too:
/// an episode plays exactly like a film, and the fields below say where it sits in its series.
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
    /// "Movie", "Series", "Season" or "Episode".
    public let type: String?
    public let seriesId: String?
    public let seriesName: String?
    public let seasonId: String?
    /// Episode: its season. Season: nil.
    public let parentIndexNumber: Int?
    /// Episode: its number. Season: the season number.
    public let indexNumber: Int?
    /// A file holding two episodes (E05-E06) ends here.
    public let indexNumberEnd: Int?
    public let seriesPrimaryImageTag: String?
    public let parentBackdropItemId: String?
    public let parentBackdropImageTags: [String]?
    public let premiereDate: String?
    /// Series: "Continuing" or "Ended".
    public let status: String?
    public let childCount: Int?
    /// The film's numbers in the catalogs: ["Tmdb": "9479", "Imdb": "tt0107688"].
    public let providerIds: [String: String]?

    public init(id: String, name: String?, originalTitle: String? = nil, productionYear: Int? = nil, runTimeTicks: Int64? = nil,
                overview: String? = nil, genres: [String]? = nil, officialRating: String? = nil, communityRating: Double? = nil,
                imageTags: [String: String]? = nil, backdropImageTags: [String]? = nil, userData: UserData? = nil,
                mediaSources: [MediaSource]? = nil, type: String? = nil, seriesId: String? = nil, seriesName: String? = nil,
                seasonId: String? = nil, parentIndexNumber: Int? = nil, indexNumber: Int? = nil, indexNumberEnd: Int? = nil,
                seriesPrimaryImageTag: String? = nil, parentBackdropItemId: String? = nil, parentBackdropImageTags: [String]? = nil,
                premiereDate: String? = nil, status: String? = nil, childCount: Int? = nil,
                providerIds: [String: String]? = nil) {
        self.id = id; self.name = name; self.originalTitle = originalTitle; self.productionYear = productionYear
        self.runTimeTicks = runTimeTicks; self.overview = overview; self.genres = genres; self.officialRating = officialRating
        self.communityRating = communityRating; self.imageTags = imageTags; self.backdropImageTags = backdropImageTags
        self.userData = userData; self.mediaSources = mediaSources; self.type = type; self.seriesId = seriesId
        self.seriesName = seriesName; self.seasonId = seasonId; self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber; self.indexNumberEnd = indexNumberEnd; self.seriesPrimaryImageTag = seriesPrimaryImageTag
        self.parentBackdropItemId = parentBackdropItemId; self.parentBackdropImageTags = parentBackdropImageTags
        self.premiereDate = premiereDate; self.status = status; self.childCount = childCount
        self.providerIds = providerIds
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", originalTitle = "OriginalTitle", productionYear = "ProductionYear"
        case runTimeTicks = "RunTimeTicks", overview = "Overview", genres = "Genres", officialRating = "OfficialRating"
        case communityRating = "CommunityRating", imageTags = "ImageTags", backdropImageTags = "BackdropImageTags"
        case userData = "UserData", mediaSources = "MediaSources", type = "Type", seriesId = "SeriesId"
        case seriesName = "SeriesName", seasonId = "SeasonId", parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber", indexNumberEnd = "IndexNumberEnd", seriesPrimaryImageTag = "SeriesPrimaryImageTag"
        case parentBackdropItemId = "ParentBackdropItemId", parentBackdropImageTags = "ParentBackdropImageTags"
        case premiereDate = "PremiereDate", status = "Status", childCount = "ChildCount"
        case providerIds = "ProviderIds"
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

    /// The number Sala-server knows the film by.
    public var tmdbId: Int? { providerIds?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) } }

    public var isEpisode: Bool { type == "Episode" }
    public var isSeries: Bool { type == "Series" }
    public var isSeason: Bool { type == "Season" }
    public var isWatched: Bool { userData?.played ?? false }

    /// "S2 E5", "S2 E5-6", or "E5" when the season is unknown; nil for anything but an episode.
    public var episodeCode: String? {
        guard isEpisode, let number = indexNumber else { return nil }
        var code = "E\(number)"
        if let end = indexNumberEnd, end > number { code += "-\(end)" }
        if let season = parentIndexNumber { code = "S\(season) " + code }
        return code
    }

    /// What a shelf shows under the poster: the series name for an episode, the title otherwise.
    public var shelfTitle: String { isEpisode ? (seriesName ?? title) : title }

    /// "S2 E5 · Il titolo" for an episode, the plain title for anything else: the player's heading.
    public var fullTitle: String {
        guard let code = episodeCode else { return title }
        let series = seriesName.map { "\($0) · " } ?? ""
        return series + code + (name.map { " · \($0)" } ?? "")
    }

    /// Series and seasons: episodes still to see.
    public var unwatched: Int { userData?.unplayedItemCount ?? 0 }
}

extension Movie {
    /// The same item with its user data changed, after marking it seen or not seen; `mediaSources` too, when given.
    public func with(userData: UserData?, mediaSources: [MediaSource]? = nil) -> Movie {
        Movie(id: id, name: name, originalTitle: originalTitle, productionYear: productionYear, runTimeTicks: runTimeTicks,
              overview: overview, genres: genres, officialRating: officialRating, communityRating: communityRating,
              imageTags: imageTags, backdropImageTags: backdropImageTags, userData: userData, mediaSources: mediaSources ?? self.mediaSources,
              type: type, seriesId: seriesId, seriesName: seriesName, seasonId: seasonId, parentIndexNumber: parentIndexNumber,
              indexNumber: indexNumber, indexNumberEnd: indexNumberEnd, seriesPrimaryImageTag: seriesPrimaryImageTag,
              parentBackdropItemId: parentBackdropItemId, parentBackdropImageTags: parentBackdropImageTags,
              premiereDate: premiereDate, status: status, childCount: childCount, providerIds: providerIds)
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
