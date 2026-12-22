import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum MovieSort: String, Sendable, CaseIterable {
    case name = "SortName"
    case added = "DateCreated"
    case year = "ProductionYear,SortName"
    case rating = "CommunityRating,SortName"
}

extension JellyfinClient {
    static let listFields = "Overview,Genres,OriginalTitle"

    /// Films the user started and did not finish, most recent first.
    public func resumeMovies(userId: String, limit: Int = 20) async throws -> [Movie] {
        let page: MoviesPage = try await get("Users/\(userId)/Items/Resume", query: [
            URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: Self.listFields),
            URLQueryItem(name: "EnableUserData", value: "true"),
        ])
        return page.items
    }

    /// Films added most recently. Jellyfin answers with a plain array here.
    public func latestMovies(userId: String, limit: Int = 24) async throws -> [Movie] {
        try await get("Users/\(userId)/Items/Latest", query: [
            URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: Self.listFields),
            URLQueryItem(name: "GroupItems", value: "false"),
        ])
    }

    public func movies(userId: String, sort: MovieSort = .name, descending: Bool = false, search: String? = nil,
                       genre: String? = nil, onlyResumable: Bool = false, only4K: Bool = false, startIndex: Int = 0, limit: Int = 100) async throws -> MoviesPage {
        var query = [
            URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: sort.rawValue),
            URLQueryItem(name: "SortOrder", value: descending ? "Descending" : "Ascending"),
            URLQueryItem(name: "StartIndex", value: String(startIndex)),
            URLQueryItem(name: "Limit", value: String(limit)),
            URLQueryItem(name: "Fields", value: Self.listFields),
            URLQueryItem(name: "EnableUserData", value: "true"),
        ]
        if let search, !search.trimmingCharacters(in: .whitespaces).isEmpty {
            query.append(URLQueryItem(name: "SearchTerm", value: search))
        }
        if let genre { query.append(URLQueryItem(name: "Genres", value: genre)) }
        if onlyResumable { query.append(URLQueryItem(name: "Filters", value: "IsResumable")) }
        if only4K { query.append(URLQueryItem(name: "Is4K", value: "true")) }
        return try await get("Users/\(userId)/Items", query: query)
    }

    /// The genres the film library really has, in alphabetical order.
    public func genres(userId: String) async throws -> [String] {
        struct Page: Decodable {
            struct Genre: Decodable { let Name: String }
            let Items: [Genre]
        }
        let page: Page = try await get("Genres", query: [
            URLQueryItem(name: "UserId", value: userId),
            URLQueryItem(name: "IncludeItemTypes", value: "Movie"),
            URLQueryItem(name: "Recursive", value: "true"),
            URLQueryItem(name: "SortBy", value: "SortName"),
        ])
        return page.Items.map(\.Name)
    }

    /// One film with its files and their audio and subtitle tracks.
    public func movie(userId: String, id: String) async throws -> Movie {
        try await get("Users/\(userId)/Items/\(id)", query: [
            URLQueryItem(name: "Fields", value: "Overview,Genres,OriginalTitle,MediaSources,MediaStreams"),
        ])
    }

    // MARK: - Playback reporting, so "continua a guardare" works on every client.

    public func reportStart(itemId: String, mediaSourceId: String, playSessionId: String, seconds: Double, method: String) async throws {
        try await post("Sessions/Playing", json: [
            "ItemId": itemId, "MediaSourceId": mediaSourceId, "PlaySessionId": playSessionId,
            "PositionTicks": Ticks.from(seconds: seconds), "PlayMethod": method, "CanSeek": true,
        ])
    }

    public func reportProgress(itemId: String, mediaSourceId: String, playSessionId: String, seconds: Double, isPaused: Bool, method: String) async throws {
        try await post("Sessions/Playing/Progress", json: [
            "ItemId": itemId, "MediaSourceId": mediaSourceId, "PlaySessionId": playSessionId,
            "PositionTicks": Ticks.from(seconds: seconds), "IsPaused": isPaused, "PlayMethod": method, "CanSeek": true,
        ])
    }

    public func reportStopped(itemId: String, mediaSourceId: String, playSessionId: String, seconds: Double) async throws {
        try await post("Sessions/Playing/Stopped", json: [
            "ItemId": itemId, "MediaSourceId": mediaSourceId, "PlaySessionId": playSessionId,
            "PositionTicks": Ticks.from(seconds: seconds),
        ])
    }
}

/// URLs that the image loader and the players open directly.
public enum JellyfinURLs {
    public static func poster(session: JellyfinSession, movie: Movie, maxWidth: Int) -> URL? {
        guard let tag = movie.imageTags?["Primary"] else { return nil }
        return build(session, "Items/\(movie.id)/Images/Primary", [("maxWidth", String(maxWidth)), ("tag", tag), ("quality", "90")])
    }

    public static func backdrop(session: JellyfinSession, movie: Movie, maxWidth: Int) -> URL? {
        guard let tag = movie.backdropImageTags?.first else { return nil }
        return build(session, "Items/\(movie.id)/Images/Backdrop/0", [("maxWidth", String(maxWidth)), ("tag", tag), ("quality", "85")])
    }

    /// The file as it is on the server: no conversion, the NAS only reads it.
    public static func directStream(session: JellyfinSession, deviceId: String, itemId: String, mediaSourceId: String, container: String?) -> URL {
        let path = container.map { "Videos/\(itemId)/stream.\($0.split(separator: ",").first ?? "mkv")" } ?? "Videos/\(itemId)/stream"
        return build(session, path, [
            ("static", "true"), ("mediaSourceId", mediaSourceId), ("deviceId", deviceId), ("api_key", session.accessToken),
        ])
    }

    static func subtitleFormat(_ stream: MediaStream) -> String {
        let codec = stream.codec?.lowercased() ?? ""
        return ["ass", "ssa", "vtt"].contains(codec) ? codec : "srt"
    }

    /// A text subtitle served by Jellyfin as its own file: one kept next to the film (.srt, .ass…),
    /// or one inside the file that Jellyfin extracts. VLC loads it beside the video.
    public static func externalSubtitle(session: JellyfinSession, itemId: String, mediaSourceId: String, stream: MediaStream) -> URL {
        return build(session, "Videos/\(itemId)/\(mediaSourceId)/Subtitles/\(stream.index)/0/Stream.\(subtitleFormat(stream))",
                     [("api_key", session.accessToken)])
    }

    static func build(_ session: JellyfinSession, _ path: String, _ query: [(String, String)]) -> URL {
        var components = URLComponents(url: session.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components.url!
    }
}
