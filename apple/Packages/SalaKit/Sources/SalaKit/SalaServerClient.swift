import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Signed in to a Sala-server with the Jellyfin account. Stored in the Keychain by the app.
public struct SalaServerSession: Codable, Sendable, Equatable {
    public let baseURL: URL
    public let token: String
    public let userName: String
    public let isAdmin: Bool

    public init(baseURL: URL, token: String, userName: String, isAdmin: Bool) {
        self.baseURL = baseURL
        self.token = token
        self.userName = userName
        self.isAdmin = isAdmin
    }
}

public struct ServerHealth: Decodable, Sendable, Equatable {
    public let name: String
    public let version: String
    public let apiVersion: Int
    public let jellyfin: String
    public let catalog: String
    public let sources: Int
    public let setupNeeded: Bool
    public let vpn: String

    /// What still stops searches, in words, or nil when the server is ready.
    public var problem: String? {
        if setupNeeded { return "Sala-server va ancora configurato: apri la sua pagina web dal computer." }
        if catalog != "ok" { return "Sala-server non ha ancora la chiave di TMDB: aggiungila dalla sua pagina web." }
        if sources == 0 { return "Sala-server non ha ancora fonti dove cercare: aggiungile dalla sua pagina web." }
        if jellyfin != "ok" { return "Sala-server non riesce a raggiungere Jellyfin." }
        return nil
    }
}

/// A film or a series from the catalog (TMDB), as search shows it.
public struct CatalogMovie: Codable, Sendable, Equatable, Identifiable, Hashable {
    /// "movie" or "tv"; older servers send none, and only films.
    public let kind: String?
    public let tmdbId: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterUrl: URL?
    public let backdropUrl: URL?
    /// Search: true when Jellyfin already has it.
    public let inLibrary: Bool?

    /// A film and a series can share the same TMDB number.
    public var id: String { "\(kind ?? "movie")-\(tmdbId)" }
    public var isSeries: Bool { kind == "tv" }

    public init(kind: String? = "movie", tmdbId: Int, title: String, originalTitle: String? = nil, year: Int? = nil, overview: String? = nil,
                posterUrl: URL? = nil, backdropUrl: URL? = nil, inLibrary: Bool? = nil) {
        self.kind = kind; self.tmdbId = tmdbId; self.title = title; self.originalTitle = originalTitle; self.year = year
        self.overview = overview; self.posterUrl = posterUrl; self.backdropUrl = backdropUrl; self.inLibrary = inLibrary
    }
}

/// A film's page on Sala-server: the catalog card plus the copy already in Jellyfin, if any.
public struct CatalogMovieDetail: Decodable, Sendable, Equatable {
    public struct LibraryCopy: Decodable, Sendable, Equatable {
        public let jellyfinId: String
        public let name: String
        public let year: Int?
        public let width: Int?
    }

    public let tmdbId: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterUrl: URL?
    public let backdropUrl: URL?
    public let runtimeMinutes: Int?
    public let genres: [String]?
    public let inLibrary: LibraryCopy?
}

public struct RequestCopy: Decodable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let title: String
    public let sizeBytes: Int64?
    public let seeders: Int?
    public let score: Double?
    public let autoOk: Bool?
    public let status: String?
    public let failure: String?
    public let chosen: Bool?
    /// 2160, 1080…
    public let resolution: Int?
    public let codec: String?
    public let hdr: Bool?
    public let audioName: String?
    public let reasons: [String]?
    public let problems: [String]?

    public var picture: String? { resolution.map { $0 >= 2160 ? "4K" : "\($0)p" } }
}

/// A series' page on Sala-server: its seasons, what Jellyfin has of each and what is on its way. Needs Sala-server 1.3.
public struct CatalogSeries: Decodable, Sendable, Equatable {
    public struct LibraryCopy: Decodable, Sendable, Equatable {
        public let jellyfinId: String
        public let name: String
        public let year: Int?
    }

    public struct RequestBrief: Decodable, Sendable, Equatable {
        public let id: Int
        public let state: String
        public let progress: Double
    }

    public struct Season: Decodable, Sendable, Equatable, Identifiable, Hashable {
        public let season: Int
        public let name: String
        public let episodeCount: Int
        public let airDate: String?
        public let posterUrl: URL?
        /// Episodes Jellyfin already has.
        public let inLibrary: Int
        public let aired: Bool
        public let request: RequestBrief?

        public var id: Int { season }

        public static func == (a: Season, b: Season) -> Bool {
            a.season == b.season && a.inLibrary == b.inLibrary && a.request == b.request
        }
        public func hash(into hasher: inout Hasher) { hasher.combine(season) }

        /// The state on the right of the row, in words.
        public var stateText: String {
            if let request { return request.state == "needs_pick" ? "Scegli tu la copia" : "In arrivo" }
            if !aired { return "Non ancora uscita" }
            if inLibrary >= episodeCount, episodeCount > 0 { return "Ce l'hai" }
            if inLibrary == 0 { return "\(episodeCount) episodi" }
            let missing = episodeCount - inLibrary
            return missing == 1 ? "Ti manca 1 episodio" : "Ti mancano \(missing) episodi"
        }

        /// Something to ask for: out, not all in Jellyfin, not already on its way.
        public var canAsk: Bool { aired && request == nil && inLibrary < episodeCount }
    }

    public let tmdbId: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterUrl: URL?
    public let backdropUrl: URL?
    public let genres: [String]?
    public let inProduction: Bool?
    public let seasons: [Season]
    public let inLibrary: LibraryCopy?
    /// False when Sala-server has no folder for series: it can show them, not fetch them.
    public let seriesEnabled: Bool

    /// Specials (season 0) last, like the Apple TV app.
    public var orderedSeasons: [Season] {
        seasons.filter { $0.season > 0 } + seasons.filter { $0.season == 0 }
    }
}

/// One season's episodes on Sala-server, each with where it stands.
public struct CatalogSeason: Decodable, Sendable, Equatable {
    public struct Episode: Decodable, Sendable, Equatable, Identifiable {
        public let episode: Int
        public let title: String
        public let airDate: String?
        public let overview: String?
        public let stillUrl: URL?
        public let runtimeMinutes: Int?
        /// inLibrary, coming, ready, missing (out, not in Jellyfin), notAired.
        public let state: String

        public var id: Int { episode }

        public var stateText: String {
            switch state {
            case "inLibrary", "ready": "Ce l'hai"
            case "coming", "wanted": "In arrivo"
            case "notAired": "Non ancora uscito"
            default: "Da aggiungere"
            }
        }
    }

    public let tmdbId: Int
    public let title: String
    public let season: Int
    public let episodes: [Episode]
    public let request: CatalogSeries.RequestBrief?

    public var missing: [Int] { episodes.filter { $0.state == "missing" }.map(\.episode) }
}

/// A film or a season asked to Sala-server, with where it is on its way to Jellyfin.
public struct DownloadRequest: Decodable, Sendable, Equatable, Identifiable {
    public let id: Int
    public let tmdbId: Int
    public let title: String
    public let year: Int?
    public let posterUrl: URL?
    public let state: String
    public let group: String
    public let message: String?
    public let progress: Double
    public let downloadRate: Int?
    public let peers: Int?
    public let sizeBytes: Int64?
    public let replaces: Bool?
    public let copies: [RequestCopy]?
    /// "movie" or "season" (Sala-server 1.3); nil from older servers, which only know films.
    public let kind: String?
    public let season: Int?
    /// "Stagione 2".
    public let label: String?
    public let episodeCount: Int?
    public let episodesReady: Int?
    public let episodesMissing: Int?
    public let canRetry: Bool?

    public var isSeason: Bool { kind == "season" }

    /// "Scissione · Stagione 2" for a season, the title for a film.
    public var name: String { isSeason ? "\(title) · \(label ?? "Stagione \(season ?? 0)")" : title }

    /// "5 di 10 episodi pronti", or what is missing once it is over.
    public var episodesText: String? {
        guard isSeason, let total = episodeCount, total > 0 else { return nil }
        let ready = episodesReady ?? 0, missing = episodesMissing ?? 0
        if !isAlive, missing > 0 { return missing == 1 ? "Manca 1 episodio: nessuno lo condivide adesso" : "Mancano \(missing) episodi: nessuno li condivide adesso" }
        if ready == total { return total == 1 ? "1 episodio pronto" : "\(total) episodi pronti" }
        return "\(ready) di \(total) episodi pronti"
    }

    public var isAlive: Bool { !["ready", "failed", "cancelled"].contains(state) }

    /// Seconds left at the speed of this moment, when there is enough to tell.
    public var secondsLeft: Double? {
        guard state == "downloading", let rate = downloadRate, rate > 0, let size = sizeBytes, size > 0 else { return nil }
        return Double(size) * (1 - progress) / Double(rate)
    }

    /// The state in words, for the list.
    public var stateText: String {
        switch state {
        case "queued": "In coda"
        case "searching": "Cerca chi lo condivide…"
        case "needs_pick": "Scegli tu la copia"
        case "downloading": "In arrivo · \(Int((progress * 100).rounded()))%"
        case "importing": "Lo sistemo nella libreria…"
        case "refreshing": "Aggiorno Jellyfin…"
        case "ready": "Pronto da guardare"
        case "failed": "Non riuscito"
        case "cancelled": "Annullato"
        default: state
        }
    }
}

private struct ErrorBody: Decodable {
    struct Detail: Decodable { let code: String; let message: String }
    let error: Detail
}

public actor SalaServerClient {
    public let baseURL: URL
    let token: String?
    let transport: HTTPTransport

    public init(baseURL: URL, token: String? = nil, transport: HTTPTransport) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport
    }

    public init(session: SalaServerSession, transport: HTTPTransport) {
        self.init(baseURL: session.baseURL, token: session.token, transport: transport)
    }

    /// Finds Sala-server at `input` and signs in with the Jellyfin session the app already has.
    public static func connect(input: String, jellyfinToken: String, transport: HTTPTransport) async throws -> SalaServerSession {
        var lastError: SalaError = .serverUnreachable
        for candidate in try ServerAddress.candidates(from: input) {
            let client = SalaServerClient(baseURL: candidate, transport: transport)
            do {
                let health = try await client.health(timeout: 8)
                guard health.name == "Sala-server" else { throw SalaError.notSalaServer }
            } catch let error as SalaError {
                if error == .notSalaServer || error == .decoding { lastError = .notSalaServer }
                continue
            }
            struct Login: Decodable {
                struct User: Decodable { let name: String; let isAdmin: Bool }
                let token: String
                let user: User
            }
            let login: Login = try await client.send("POST", "auth/jellyfin", json: ["token": jellyfinToken])
            return SalaServerSession(baseURL: candidate, token: login.token, userName: login.user.name, isAdmin: login.user.isAdmin)
        }
        throw lastError
    }

    public func health(timeout: TimeInterval = 15) async throws -> ServerHealth {
        try await send("GET", "health", timeout: timeout)
    }

    public func search(_ query: String) async throws -> [CatalogMovie] {
        struct Results: Decodable { let results: [CatalogMovie] }
        let results: Results = try await send("GET", "catalog/search", query: [URLQueryItem(name: "q", value: query)])
        return results.results
    }

    /// What people are watching this week, to browse before typing. Needs Sala-server 1.1.
    public func trending() async throws -> [CatalogMovie] {
        struct Results: Decodable { let results: [CatalogMovie] }
        let results: Results = try await send("GET", "catalog/trending")
        return results.results
    }

    /// Films and series that match (Sala-server 1.3); an older server just answers with films.
    public func searchAll(_ query: String) async throws -> [CatalogMovie] {
        struct Results: Decodable { let results: [CatalogMovie] }
        let results: Results = try await send("GET", "catalog/search", query: [URLQueryItem(name: "q", value: query),
                                                                               URLQueryItem(name: "kind", value: "all")])
        return results.results
    }

    /// The series people are watching this week.
    public func trendingSeries() async throws -> [CatalogMovie] {
        struct Results: Decodable { let results: [CatalogMovie] }
        let results: Results = try await send("GET", "catalog/trending", query: [URLQueryItem(name: "kind", value: "tv")])
        return results.results.filter(\.isSeries)
    }

    public func series(tmdbId: Int) async throws -> CatalogSeries {
        try await send("GET", "series/\(tmdbId)")
    }

    public func season(tmdbId: Int, season: Int) async throws -> CatalogSeason {
        try await send("GET", "series/\(tmdbId)/seasons/\(season)")
    }

    /// Asks for a season (only the episodes that are out and not in Jellyfin), or for some of its episodes.
    /// Without a season, every season with missing episodes. One request per season comes back.
    public func requestSeries(tmdbId: Int, season: Int? = nil, episodes: [Int]? = nil) async throws -> [DownloadRequest] {
        struct Created: Decodable { let request: DownloadRequest; let requests: [DownloadRequest]? }
        var body: [String: Any] = ["tmdbId": tmdbId, "kind": "tv"]
        if let season { body["season"] = season }
        if let episodes { body["episodes"] = episodes }
        let created: Created = try await send("POST", "requests", json: body)
        return created.requests ?? [created.request]
    }

    public func movie(tmdbId: Int) async throws -> CatalogMovieDetail {
        try await send("GET", "movies/\(tmdbId)")
    }

    /// Asks for a film. `replace` asks again for one Jellyfin has, for a better copy.
    public func request(tmdbId: Int, replace: Bool = false) async throws -> DownloadRequest {
        struct Created: Decodable { let request: DownloadRequest }
        let created: Created = try await send("POST", "requests", json: ["tmdbId": tmdbId, "replace": replace])
        return created.request
    }

    /// Looks for a copy with another audio language of a film Jellyfin has. Needs Sala-server 1.5: an older one does not
    /// know the language and answers that the film is already there, so nothing is replaced by mistake.
    public func request(tmdbId: Int, language: AudioLanguage) async throws -> DownloadRequest {
        struct Created: Decodable { let request: DownloadRequest }
        do {
            let created: Created = try await send("POST", "requests", json: ["tmdbId": tmdbId, "language": language.code])
            return created.request
        } catch SalaError.server(code: "already_in_library", _) {
            throw SalaError.server(code: "old_server", message: "Per cercare un'altra lingua aggiorna Sala-server alla versione 1.5.0.")
        }
    }

    public func requests() async throws -> [DownloadRequest] {
        struct List: Decodable { let requests: [DownloadRequest] }
        let list: List = try await send("GET", "requests")
        return list.requests
    }

    public func request(id: Int) async throws -> DownloadRequest {
        try await send("GET", "requests/\(id)")
    }

    public func pick(requestId: Int, copyId: Int) async throws -> DownloadRequest {
        try await send("POST", "requests/\(requestId)/pick", json: ["copyId": copyId])
    }

    public func cancel(requestId: Int) async throws -> DownloadRequest {
        try await send("POST", "requests/\(requestId)/cancel")
    }

    public func retry(requestId: Int) async throws -> DownloadRequest {
        try await send("POST", "requests/\(requestId)/retry")
    }

    // MARK: - Plumbing

    func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], json: [String: Any]? = nil,
                            timeout: TimeInterval = 20) async throws -> T {
        var url = baseURL.appendingPathComponent("api/v1").appendingPathComponent(path)
        if !query.isEmpty {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = query
            url = components.url!
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw SalaError.timedOut
            default: throw SalaError.serverUnreachable
            }
        } catch {
            throw SalaError.serverUnreachable
        }
        guard (200..<300).contains(response.statusCode) else {
            if let body = try? JSONDecoder().decode(ErrorBody.self, from: data) {
                throw SalaError.server(code: body.error.code, message: body.error.message)
            }
            throw response.statusCode == 401 ? SalaError.invalidCredentials : SalaError.http(response.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SalaError.decoding
        }
    }
}

/// Saves the Sala-server session next to the Jellyfin one.
public struct SalaServerStore: Sendable {
    public static let key = "salaserver.session"
    let secrets: SecretStore

    public init(secrets: SecretStore) { self.secrets = secrets }

    public func save(_ session: SalaServerSession) throws {
        try secrets.write(try JSONEncoder().encode(session), for: Self.key)
    }

    public func load() -> SalaServerSession? {
        guard let data = try? secrets.read(Self.key) else { return nil }
        return try? JSONDecoder().decode(SalaServerSession.self, from: data)
    }

    public func clear() throws { try secrets.delete(Self.key) }
}
