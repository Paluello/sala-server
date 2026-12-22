import Foundation
import IrohLib
import Network
import SalaKit

/// Away from home: two tiny listeners on this device (127.0.0.1 only), one for Jellyfin and one for Sala-server.
/// Every connection the app or the player opens to them travels inside an iroh stream to Sala-server at home, which
/// passes it on (protocol `sala/bridge/1`). Nothing at home is open to the internet.
final class BridgeTunnel: @unchecked Sendable {
    /// Tried first, so an address stays the same when the tunnel is opened again: a film goes on, pictures stay in the cache.
    private static let usualPorts: [SalaBridge.Target: UInt16] = [.jellyfin: 47899, .server: 47585]

    private let info: BridgeInfo
    private let link: BridgeLink
    private let queue = DispatchQueue(label: "sala.bridge")
    private var listeners: [NWListener] = []

    init(info: BridgeInfo) {
        self.info = info
        link = BridgeLink(ticket: info.ticket ?? "")
    }

    /// Dials Sala-server, then opens the two listeners. Returns their ports.
    func start() async throws -> [SalaBridge.Target: UInt16] {
        let link = link
        try await limited(to: 20) { _ = try await link.connection() }
        var ports: [SalaBridge.Target: UInt16] = [:]
        for target in SalaBridge.Target.allCases {
            do {
                ports[target] = try await listen(for: target, on: Self.usualPorts[target].flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
            } catch {
                ports[target] = try await listen(for: target, on: .any)
            }
        }
        return ports
    }

    func stop() async {
        queue.sync {
            listeners.forEach { $0.cancel() }
            listeners = []
        }
        await link.close()
    }

    /// Direct or through a relay, with the round trip.
    func path() async -> BridgePath? { await link.path() }

    /// Bits per second from home, timed on up to 4 MB and for 4 seconds at most.
    func speed(bytes: Int = 4_000_000, seconds: Double = 4) async -> Double? {
        let (link, token) = (link, info.token)
        return try? await limited(to: seconds + 4) { () async throws -> Double in
            let stream = try await link.openStream()
            try await stream.send().writeAll(buf: SalaBridge.speedHeader(token: token, bytes: bytes))
            let recv = stream.recv()
            var received = try await Self.answer(recv).count
            let start = ContinuousClock.now
            var spent = 0.0
            while received < bytes, spent < seconds {
                let data = try await recv.read(sizeLimit: 256 * 1024)
                if data.isEmpty { break }
                received += data.count
                spent = Double((ContinuousClock.now - start) / .milliseconds(1)) / 1000
            }
            if received < bytes { try? await recv.stop(errorCode: 0) }
            guard received > 100_000, spent > 0 else { throw SalaError.timedOut }
            return Double(received) * 8 / spent
        }
    }

    /// Pairs this device with a code from the server's /pair page: returns the bridge token.
    static func pair(_ invite: SalaBridge.PairInvite) async throws -> String {
        let link = BridgeLink(ticket: invite.ticket)
        do {
            let token = try await limited(to: 25) { () async throws -> String in
                let stream = try await link.openStream()
                try await stream.send().writeAll(buf: SalaBridge.pairHeader(code: invite.code))
                let recv = stream.recv()
                var buffer = Data()
                while true {
                    let data = try await recv.read(sizeLimit: 64 * 1024)
                    if data.isEmpty { throw SalaError.serverUnreachable }
                    buffer.append(data)
                    guard let (reply, _) = try SalaBridge.reply(in: buffer) else { continue }
                    guard reply.ok, let token = reply.token else {
                        throw SalaError.server(code: "pair_refused",
                                               message: "Il codice è scaduto o è già stato usato. Ricarica la pagina di Sala-server e usa quello nuovo.")
                    }
                    return token
                }
            }
            await link.close()
            return token
        } catch {
            await link.close()
            throw error
        }
    }

    /// Reads the server's yes, and returns the bytes that came with it.
    private static func answer(_ recv: RecvStream) async throws -> Data {
        var buffer = Data()
        while true {
            let data = try await recv.read(sizeLimit: 64 * 1024)
            if data.isEmpty { throw SalaError.serverUnreachable }
            buffer.append(data)
            guard let (reply, rest) = try SalaBridge.reply(in: buffer) else { continue }
            guard reply.ok else { throw SalaError.server(code: "bridge_refused", message: reply.message ?? "") }
            return rest
        }
    }

    private func listen(for target: SalaBridge.Target, on port: NWEndpoint.Port) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] client in
            guard let self else { client.cancel(); return }
            client.start(queue: self.queue)
            Task { await self.carry(client, to: target) }
        }
        let number: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    listener.cancel()
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        queue.sync { listeners.append(listener) }
        return number
    }

    /// One local connection, carried both ways through one iroh stream until either side closes.
    private func carry(_ client: NWConnection, to target: SalaBridge.Target) async {
        defer { client.cancel() }
        guard let stream = try? await link.openStream() else { return }
        let send = stream.send()
        let recv = stream.recv()
        do {
            try await send.writeAll(buf: SalaBridge.header(token: info.token, target: target))
            let rest = try await Self.answer(recv)
            if !rest.isEmpty { _ = await Self.write(rest, to: client) }
        } catch {
            return
        }
        await withTaskGroup(of: Void.self) { group in
            // This device → home.
            group.addTask {
                while let data = await Self.read(client) {
                    if data.isEmpty { continue }
                    do { try await send.writeAll(buf: data) } catch { break }
                }
                try? await send.finish()
            }
            // Home → this device. When the player drops the connection (every jump does) the server must stop reading the film.
            group.addTask {
                while let data = try? await recv.read(sizeLimit: 256 * 1024), !data.isEmpty {
                    guard await Self.write(data, to: client) else { break }
                }
                try? await recv.stop(errorCode: 0)
                client.cancel()
            }
            await group.waitForAll()
        }
    }

    /// The next bytes from the app, or nil when it closed the connection.
    private static func read(_ client: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            client.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(returning: complete || error != nil ? nil : Data())
                }
            }
        }
    }

    private static func write(_ data: Data, to client: NWConnection) async -> Bool {
        await withCheckedContinuation { continuation in
            client.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
    }
}

/// How this device reaches Sala-server right now.
struct BridgePath: Equatable, Sendable {
    let isRelay: Bool
    let rttMs: Int

    var text: String { (isRelay ? "tramite relay" : "diretto") + ", \(rttMs) ms" }
}

/// The iroh connection to Sala-server, dialled again when it drops (a new network, the device asleep).
private actor BridgeLink {
    private let ticket: String
    private var endpoint: Endpoint?
    private var current: Connection?
    private var dialling: Task<Connection, Error>?

    init(ticket: String) { self.ticket = ticket }

    func connection() async throws -> Connection {
        if let current { return current }
        // The player opens several connections at once: they all wait for the same call.
        if let dialling { return try await dialling.value }
        let task = Task { try await self.dial() }
        dialling = task
        defer { dialling = nil }
        let connection = try await task.value
        current = connection
        return connection
    }

    private func dial() async throws -> Connection {
        let address = try EndpointTicket.fromString(str: ticket).endpointAddr()
        let endpoint: Endpoint
        if let existing = self.endpoint {
            endpoint = existing
        } else {
            endpoint = try await Endpoint.bind(options: EndpointOptions(preset: presetN0(), alpns: nil, relayMode: nil))
            self.endpoint = endpoint
        }
        return try await endpoint.connect(addr: address, alpn: SalaBridge.alpn)
    }

    /// A new stream; if the connection died, dials once more and tries again.
    func openStream() async throws -> BiStream {
        let used = try await connection()
        do {
            return try await used.openBi()
        } catch {
            if current === used { current = nil }
            return try await connection().openBi()
        }
    }

    func path() -> BridgePath? {
        guard let paths = current?.paths(), let path = paths.first(where: \.isSelected) ?? paths.first else { return nil }
        return BridgePath(isRelay: path.isRelay, rttMs: Int(path.rttMs))
    }

    func close() async {
        dialling?.cancel()
        try? current?.close(errorCode: 0, reason: Data("bye".utf8))
        current = nil
        if let endpoint { try? await endpoint.close() }
        endpoint = nil
    }
}

/// Lets only the first of several callers through.
final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

/// Gives up waiting after some seconds. iroh's calls cannot be interrupted: a late one ends by itself, unheard.
func limited<T: Sendable>(to seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        let once = Once()
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            if once.claim() { continuation.resume(throwing: SalaError.timedOut) }
        }
        Task {
            do {
                let value = try await work()
                if once.claim() { continuation.resume(returning: value) }
            } catch {
                if once.claim() { continuation.resume(throwing: error) }
            }
            timer.cancel()
        }
    }
}
