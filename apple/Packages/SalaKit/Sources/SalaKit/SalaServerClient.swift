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

/// A film from the catalog (TMDB), as search shows it.
public struct CatalogMovie: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let tmdbId: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterUrl: URL?
    public let backdropUrl: URL?
    /// Search: true when Jellyfin already has it.
    public let inLibrary: Bool?

    public var id: Int { tmdbId }

    public init(tmdbId: Int, title: String, originalTitle: String? = nil, year: Int? = nil, overview: String? = nil,
                posterUrl: URL? = nil, backdropUrl: URL? = nil, inLibrary: Bool? = nil) {
        self.tmdbId = tmdbId; self.title = title; self.originalTitle = originalTitle; self.year = year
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
    public let resolution: String?
    public let codec: String?
    public let hdr: Bool?
    public let audioName: String?
    public let reasons: [String]?
    public let problems: [String]?
}

/// A film asked to Sala-server, with where it is on its way to Jellyfin.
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

    public func movie(tmdbId: Int) async throws -> CatalogMovieDetail {
        try await send("GET", "movies/\(tmdbId)")
    }

    /// Asks for a film. `replace` asks again for one Jellyfin has, for a better copy.
    public func request(tmdbId: Int, replace: Bool = false) async throws -> DownloadRequest {
        struct Created: Decodable { let request: DownloadRequest }
        let created: Created = try await send("POST", "requests", json: ["tmdbId": tmdbId, "replace": replace])
        return created.request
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
