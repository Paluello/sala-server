import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What Sala keeps to reach Jellyfin and Sala-server from outside home, through iroh (Sala-server 1.4 and later).
/// Read at home from `GET /api/v1/bridge`, or built from the QR of the server's /pair page. The token is a secret.
public struct BridgeInfo: Codable, Sendable, Equatable {
    public let status: String
    public let ticket: String?
    public let token: String

    public init(status: String = "online", ticket: String?, token: String) {
        self.status = status
        self.ticket = ticket
        self.token = token
    }

    /// Usable from outside: the server was online when it gave its ticket.
    public var isUsable: Bool { ticket?.isEmpty == false && !token.isEmpty }
}

/// The few rules of the bridge protocol `sala/bridge/1`, kept apart from iroh so they can be tested on Linux.
public enum SalaBridge {
    public static let alpn = Data("sala/bridge/1".utf8)

    /// What a stream leads to on the server's side.
    public enum Target: String, Sendable, CaseIterable {
        case jellyfin, server
    }

    struct Header: Codable {
        let token: String
        let target: String
        var bytes: Int?
    }

    /// The server's first answer. `token` comes only when a device is paired with a one-time code.
    public struct Reply: Codable, Sendable {
        public let ok: Bool
        public let message: String?
        public let token: String?
    }

    /// A pairing link from the server's /pair page: `sala://pair?t=<ticket>&c=<code>&n=<name>`.
    public struct PairInvite: Sendable, Equatable, Identifiable {
        public let ticket: String
        public let code: String
        public let name: String
        public var id: String { code }

        /// Reads the link from a QR or from pasted text (spaces and new lines around it are fine).
        public init?(_ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: trimmed), components.scheme == "sala", components.host == "pair" else { return nil }
            let items = components.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
            guard let ticket = value("t"), let code = value("c") else { return nil }
            self.ticket = ticket
            self.code = code
            self.name = value("n") ?? "Sala-server"
        }
    }

    /// The first frame of a stream: 4 bytes of length (big endian), then JSON.
    public static func header(token: String, target: Target) -> Data { header(Header(token: token, target: target.rawValue)) }

    /// The first frame of a pairing stream: the one-time code in place of the token.
    public static func pairHeader(code: String) -> Data { header(Header(token: code, target: "pair")) }

    /// Asks the server for some bytes, to time them.
    public static func speedHeader(token: String, bytes: Int) -> Data { header(Header(token: token, target: "speed", bytes: bytes)) }

    private static func header(_ header: Header) -> Data { frame((try? JSONEncoder().encode(header)) ?? Data()) }

    static func frame(_ body: Data) -> Data {
        let length = UInt32(body.count)
        var data = Data([UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        data.append(body)
        return data
    }

    /// The server's answer and any bytes that came after it in `buffer`; nil while it is incomplete.
    public static func reply(in buffer: Data) throws -> (Reply, Data)? {
        guard buffer.count >= 4 else { return nil }
        let length = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard length <= 64 * 1024 else { throw SalaError.decoding }
        guard buffer.count >= 4 + length else { return nil }
        let start = buffer.startIndex + 4
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(buffer[start..<(start + length)])) else { throw SalaError.decoding }
        return (reply, Data(buffer[(start + length)...]))
    }

    /// The same address as `url` (path included, e.g. a Jellyfin behind /jellyfin), on this device's end of the bridge.
    public static func local(_ url: URL, port: UInt16) -> URL {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = Int(port)
        components.path = url.path
        return components.url ?? url
    }
}

// MARK: - Addresses that exist only through the bridge

extension URL {
    /// Saved in place of a home address nobody has told Sala yet: only the bridge leads there.
    public static let jellyfinStandIn = URL(string: "http://jellyfin.iroh")!
    public static let serverStandIn = URL(string: "http://sala-server.iroh")!

    public var isStandIn: Bool { host()?.hasSuffix(".iroh") == true }
}

extension JellyfinSession {
    public func with(baseURL: URL) -> JellyfinSession {
        JellyfinSession(baseURL: baseURL, serverId: serverId, userId: userId, userName: userName, accessToken: accessToken)
    }
}

extension SalaServerSession {
    public func with(baseURL: URL) -> SalaServerSession {
        SalaServerSession(baseURL: baseURL, token: token, userName: userName, isAdmin: isAdmin)
    }
}

extension SalaServerClient {
    /// What it takes to come back here from outside home.
    public func bridge() async throws -> BridgeInfo { try await send("GET", "bridge") }
}

/// Saves the bridge next to the sessions.
public struct BridgeStore: Sendable {
    public static let key = "salaserver.bridge"
    let secrets: SecretStore

    public init(secrets: SecretStore) { self.secrets = secrets }

    public func save(_ info: BridgeInfo) throws { try secrets.write(try JSONEncoder().encode(info), for: Self.key) }

    public func load() -> BridgeInfo? {
        guard let data = try? secrets.read(Self.key) else { return nil }
        return try? JSONDecoder().decode(BridgeInfo.self, from: data)
    }

    public func clear() throws { try secrets.delete(Self.key) }
}

// MARK: - Which way to go

/// Where each server answers right now: at its own address, or at this device's end of the bridge.
/// The clients always speak to the home address; `RoutedTransport` turns the request to the right place.
public final class RouteTable: @unchecked Sendable {
    private let lock = NSLock()
    private var detours: [(home: URL, now: URL)] = []
    private var decided = false

    public init() {}

    /// Sets the way for every request from now on. The first call lets go the ones that were waiting.
    public func decide(_ detours: [(home: URL, now: URL)]) {
        lock.withLock {
            self.detours = detours
            decided = true
        }
    }

    public var isDecided: Bool { lock.withLock { decided } }

    /// `url` as it is reached now. Waits for the first decision, so nothing is asked to a home that is not there.
    public func resolve(_ url: URL) async throws -> URL {
        while !isDecided { try await Task.sleep(for: .milliseconds(50)) }
        return now(url)
    }

    public func now(_ url: URL) -> URL {
        let detours = lock.withLock { self.detours }
        guard let detour = detours.first(where: { $0.home.scheme == url.scheme && $0.home.host() == url.host() && $0.home.port == url.port }),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.scheme = detour.now.scheme
        components.host = detour.now.host()
        components.port = detour.now.port
        return components.url ?? url
    }
}

public struct RoutedTransport: HTTPTransport {
    private let base: HTTPTransport
    private let table: RouteTable
    private let onTrouble: @Sendable () -> Void

    /// `onTrouble` is called when nobody answers: perhaps the way has changed.
    public init(_ base: HTTPTransport, table: RouteTable, onTrouble: @escaping @Sendable () -> Void = {}) {
        self.base = base
        self.table = table
        self.onTrouble = onTrouble
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        if let url = request.url { request.url = try await table.resolve(url) }
        do {
            return try await base.send(request)
        } catch let error as URLError where error.code != .cancelled {
            onTrouble()
            throw error
        }
    }
}

// MARK: - Quality away from home

/// The quality a film starts at outside home, from the speed measured on the bridge just before.
public struct AwayQuality: Sendable, Equatable {
    public let quality: StreamQuality
    /// Even the lightest quality may stop: downloading the film first is better.
    public let isTight: Bool

    /// The connection must be this much faster than the film, because its bitrate goes up and down.
    static let margin = 1.5

    /// - Parameters:
    ///   - speed: bits per second, or nil when it could not be measured.
    ///   - film: the file's average bits per second.
    ///   - relay: the film goes through one of iroh's public relays, which are shared: never more than 8 Mbps.
    ///   - preferred: the quality chosen in Impostazioni, which is never exceeded.
    ///   - offered: the qualities that make sense for this film.
    public static func choose(speed: Double?, film: Double?, relay: Bool, preferred: StreamQuality,
                              offered: [StreamQuality] = StreamQuality.allCases) -> AwayQuality {
        let limit = relay ? Double(StreamQuality.medium.videoBitrate + StreamQuality.audioBitrate) : .infinity
        let allowed = offered.drop { $0 != preferred }
        guard let speed else { return AwayQuality(quality: allowed.first { $0 == .medium } ?? preferred, isTight: false) }
        for quality in allowed {
            let needed: Double
            if quality.isConverted {
                needed = Double(quality.videoBitrate + StreamQuality.audioBitrate)
            } else {
                guard let film, film > 0 else { continue }
                needed = film
            }
            if needed <= limit, speed >= needed * margin { return AwayQuality(quality: quality, isTight: false) }
        }
        return AwayQuality(quality: allowed.last ?? preferred, isTight: true)
    }
}

extension MediaSource {
    /// The file's average bits per second: its size over its length, or what Jellyfin says.
    public func averageBitrate(seconds: Double) -> Double? {
        if let size, size > 0, seconds > 0 { return Double(size) * 8 / seconds }
        return bitrate.map(Double.init)
    }
}
