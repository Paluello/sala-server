import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SeriesFilter: String, Sendable, CaseIterable {
    case all, toWatch

    public var title: String {
        switch self {
        case .all: "Tutte"
        case .toWatch: "Con episodi da vedere"
        }
    }
}

/// Series, seasons and episodes from Jellyfin. Episodes are `Movie` values: they play the same way.
extension JellyfinClient {
    static let episodeFields = "Overview,MediaSources,MediaStreams"
    static let seriesFields = "Overview,Genres,OriginalTitle,ChildCount"

    public func series(userId: String, sort: MovieSort = .name, descending: Bool = false, search: String? = nil,
                       filter: SeriesFilter = .all, startIndex: Int = 0, limit: Int = 100) async throws -> MoviesPage {
        var query = [
            URLQueryItem(name: "IncludeItemTypes", value: "Series"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: sort == .added ? "DateLastContentAdded,SortName" : sort.rawValue),
            URLQueryItem(name: "SortOrder", value: descending ? "Descending" : "Ascending"),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: Self.seriesFields),
            URLQueryItem(name: "EnableUserData", value: "true"),
        ]
        if let search, !search.trimmingCharacters(in: .whitespaces).isEmpty {
            query.append(URLQueryItem(name: "SearchTerm", value: search))
        }
        // A series counts as played once every episode is: "not played" means at least one left to see.
        if filter == .toWatch { query.append(URLQueryItem(name: "IsPlayed", value: "false")) }
        return try await get("Users/\(userId)/Items", query: query)
    }

    /// One series, with its overview and images.
    public func show(userId: String, id: String) async throws -> Movie {
        try await get("Users/\(userId)/Items/\(id)", query: [URLQueryItem(name: "Fields", value: Self.seriesFields)])
    }

    /// The seasons Jellyfin has files for, in order. "Speciali" (season 0) comes last, as in the Apple TV app.
    public func seasons(userId: String, seriesId: String) async throws -> [Movie] {
        let page: MoviesPage = try await get("Shows/\(seriesId)/Seasons", query: [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "Fields", value: "Overview,ChildCount"),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "IsMissing", value: "false"),
        ])
        return Self.seasonsInOrder(page.items)
    }

    static func seasonsInOrder(_ seasons: [Movie]) -> [Movie] {
        seasons.filter { ($0.childCount ?? 1) > 0 }.sorted {
            let a = $0.indexNumber ?? 0, b = $1.indexNumber ?? 0
            if (a == 0) != (b == 0) { return b == 0 }
            return a < b
        }
    }

    /// The episodes of one season (or of the whole series), only those with a file, with their files and tracks.
    public func episodes(userId: String, seriesId: String, seasonId: String? = nil) async throws -> [Movie] {
        var query = [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "Fields", value: Self.episodeFields),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "IsMissing", value: "false"),
        ]
        if let seasonId { query.append(URLQueryItem(name: "seasonId", value: seasonId)) }
        let page: MoviesPage = try await get("Shows/\(seriesId)/Episodes", query: query)
        return page.items.filter { $0.mediaSources?.isEmpty != true }
    }

    /// The episode to watch next in every series being followed (or in one), newest activity first.
    public func nextUp(userId: String, seriesId: String? = nil, limit: Int = 20) async throws -> [Movie] {
        var query = [
            URLQueryItem(name: "userId", value: userId),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: "Overview"),
            URLQueryItem(name: "EnableUserData", value: "true"),
            URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
            URLQueryItem(name: "DisableFirstEpisode", value: "false"),
            URLQueryItem(name: "EnableResumable", value: "false"),
        ]
        if let seriesId { query.append(URLQueryItem(name: "seriesId", value: seriesId)) }
        let page: MoviesPage = try await get("Shows/NextUp", query: query)
        return page.items
    }

    /// Films and episodes started and not finished, most recent first: "Continua a guardare".
    public func resumeItems(userId: String, limit: Int = 20) async throws -> [Movie] {
        let page: MoviesPage = try await get("Users/\(userId)/Items/Resume", query: [
            URLQueryItem(name: "IncludeItemTypes", value: "Movie,Episode"),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: Self.listFields),
            URLQueryItem(name: "EnableUserData", value: "true"),
        ])
        return page.items
    }

    /// The episode after this one in its series, if Jellyfin has its file: what plays at the end of an episode.
    public func episodeAfter(_ episode: Movie, userId: String) async throws -> Movie? {
        guard let seriesId = episode.seriesId else { return nil }
        let all = try await episodes(userId: userId, seriesId: seriesId)
        return Self.next(after: episode, in: all)
    }

    public static func next(after episode: Movie, in all: [Movie]) -> Movie? {
        let ordered = all.filter { ($0.parentIndexNumber ?? 0) > 0 }   // specials never play on their own
        guard let index = ordered.firstIndex(where: { $0.id == episode.id }), index + 1 < ordered.count else { return nil }
        return ordered[index + 1]
    }

    public static func previous(before episode: Movie, in all: [Movie]) -> Movie? {
        let ordered = all.filter { ($0.parentIndexNumber ?? 0) > 0 }
        guard let index = ordered.firstIndex(where: { $0.id == episode.id }), index > 0 else { return nil }
        return ordered[index - 1]
    }

    /// The episode the series' page offers first: one left halfway (the latest), else the first not seen after the
    /// last one seen, else the first. Specials only when there is nothing else.
    public static func upNext(in all: [Movie]) -> Movie? {
        let ordered = all.filter { ($0.parentIndexNumber ?? 0) > 0 }
        let pool = ordered.isEmpty ? all : ordered
        if let halfway = pool.filter(\.canResume).max(by: { ($0.userData?.lastPlayedDate ?? "") < ($1.userData?.lastPlayedDate ?? "") }) {
            return halfway
        }
        if let last = pool.lastIndex(where: \.isWatched) {
            return pool[(last + 1)...].first { !$0.isWatched } ?? pool.first { !$0.isWatched }
        }
        return pool.first
    }

    /// Seen or not seen, the same on every client.
    public func setWatched(userId: String, itemId: String, _ watched: Bool) async throws -> UserData {
        try decode(try await send(request(watched ? "POST" : "DELETE", "Users/\(userId)/PlayedItems/\(itemId)")))
    }
}

extension JellyfinURLs {
    /// The series' poster for an episode or a season, the item's own otherwise.
    public static func seriesPoster(session: JellyfinSession, item: Movie, maxWidth: Int) -> URL? {
        if let seriesId = item.seriesId, let tag = item.seriesPrimaryImageTag, item.isEpisode || item.isSeason {
            return build(session, "Items/\(seriesId)/Images/Primary", [("maxWidth", String(maxWidth)), ("tag", tag), ("quality", "90")])
        }
        return poster(session: session, movie: item, maxWidth: maxWidth)
    }

    /// The wide picture of an episode: its series' backdrop when it has none of its own.
    public static func wide(session: JellyfinSession, item: Movie, maxWidth: Int) -> URL? {
        if let url = backdrop(session: session, movie: item, maxWidth: maxWidth) { return url }
        guard let parent = item.parentBackdropItemId, let tag = item.parentBackdropImageTags?.first else { return nil }
        return build(session, "Items/\(parent)/Images/Backdrop/0", [("maxWidth", String(maxWidth)), ("tag", tag), ("quality", "85")])
    }

    /// An episode's still (Jellyfin keeps it as the episode's Primary image).
    public static func still(session: JellyfinSession, episode: Movie, maxWidth: Int) -> URL? {
        poster(session: session, movie: episode, maxWidth: maxWidth)
    }
}
