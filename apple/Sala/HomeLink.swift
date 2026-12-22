import Foundation
import Network
import Observation
import SalaKit

/// The way home: straight to Jellyfin and Sala-server when they answer, otherwise through the iroh bridge.
/// Decided at launch, when the network changes, when the app comes back and when a request finds nobody.
@MainActor
@Observable
final class HomeLink {
    enum State: Equatable { case checking, home, away, silent, offline }

    private(set) var state = State.checking
    /// Direct or through a relay, while the bridge is open.
    private(set) var path: BridgePath?
    /// Where Jellyfin answers through the bridge, or nil when it is reached at its own address.
    private(set) var jellyfin: URL?
    private(set) var info: BridgeInfo?

    /// Every request passes from here, so a change of way changes them all.
    @ObservationIgnored let routes = RouteTable()
    @ObservationIgnored var identity: ClientIdentity?
    /// True while a film or a download goes through the bridge: then it is not closed, even back home.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    @ObservationIgnored var onChange: () -> Void = {}

    @ObservationIgnored private let store = BridgeStore(secrets: KeychainSecretStore())
    @ObservationIgnored private var home: JellyfinSession?
    @ObservationIgnored private var server: SalaServerSession?
    @ObservationIgnored private var tunnel: BridgeTunnel?
    @ObservationIgnored private var ports: [SalaBridge.Target: UInt16] = [:]
    @ObservationIgnored private var openedWith: BridgeInfo?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var checkAgain = false
    @ObservationIgnored private var lastCheck = Date.distantPast
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var pathWatch: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private var hasNetwork = true
    @ObservationIgnored private var measured: (at: Date, speed: Double)?

    var isAway: Bool { state == .away }

    init() {
        guard !Demo.isOn else {
            state = Demo.isAway ? .away : .home
            path = state == .away ? BridgePath(isRelay: false, rttMs: 34) : nil
            info = BridgeInfo(ticket: "demo", token: "demo")
            routes.decide([])
            return
        }
        info = store.load()
        monitor.pathUpdateHandler = { [weak self] path in
            let has = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                self.hasNetwork = has
                self.measured = nil
                self.check()
            }
        }
        monitor.start(queue: DispatchQueue(label: "sala.network"))
    }

    /// The servers to reach. Without them there is nothing to look for.
    func follow(home: JellyfinSession?, server: SalaServerSession?) {
        self.home = home
        self.server = server
        if home == nil {
            jellyfin = nil
            state = .checking
            routes.decide([])
        }
        check()
    }

    // MARK: - Choosing the way

    func check() {
        guard !Demo.isOn, home != nil else { return }
        guard task == nil else { checkAgain = true; return }
        retry?.cancel()
        lastCheck = Date()
        task = Task {
            repeat {
                checkAgain = false
                await choose()
            } while checkAgain
            task = nil
            guard state == .silent else { return }
            retry = Task {
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { check() }
            }
        }
    }

    /// A request found nobody. Many can fail together: one look every few seconds is enough.
    func trouble() {
        if Date().timeIntervalSince(lastCheck) > 5 { check() }
    }

    private func choose() async {
        guard let home else { return }
        guard hasNetwork else { return settle(.offline) }
        let known = !home.baseURL.isStandIn
        if known, await answers(home.baseURL, timeout: 2.5) { return await arriveHome() }
        if let info, info.isUsable, await open(info) { return settle(.away) }
        if known, await answers(home.baseURL, timeout: 8) { return await arriveHome() }
        settle(.silent)
    }

    private func arriveHome() async {
        // Paired with the QR and never told the server's address: that one keeps going through the bridge.
        if let server, server.baseURL.isStandIn {
            if let info, info.isUsable { _ = await open(info) }
        } else if tunnel != nil, !isBusy() {
            await close()
        }
        settle(.home)
        await learnBridge()
    }

    private func settle(_ new: State) {
        let old = (state, jellyfin)
        var detours: [(home: URL, now: URL)] = []
        if let port = ports[.jellyfin], let home, new == .away {
            jellyfin = SalaBridge.local(home.baseURL, port: port)
            detours.append((home.baseURL, jellyfin ?? home.baseURL))
        } else {
            jellyfin = nil
        }
        if let port = ports[.server], let server, new == .away || server.baseURL.isStandIn {
            detours.append((server.baseURL, SalaBridge.local(server.baseURL, port: port)))
        }
        state = new
        routes.decide(detours)
        // Lists that failed or were loaded another way read themselves again.
        if old.0 != .checking, old.0 != new || old.1 != jellyfin, new == .home || new == .away { onChange() }
    }

    /// The same Jellyfin, not another one that happens to have that address on this network.
    private func answers(_ url: URL, timeout: TimeInterval) async -> Bool {
        guard let identity, let home else { return false }
        let client = JellyfinClient(baseURL: url, identity: identity, transport: URLSessionTransport())
        guard let found = try? await client.publicInfo(timeout: timeout) else { return false }
        return found.id == home.serverId
    }

    /// At home Sala-server says how to come back from outside: nothing to do by hand.
    private func learnBridge() async {
        guard let server else { return }
        let client = SalaServerClient(session: server, transport: RoutedTransport(URLSessionTransport(), table: routes))
        guard let fresh = try? await client.bridge(), fresh.isUsable, fresh != info else { return }
        keep(fresh)
    }

    // MARK: - The bridge

    func keep(_ new: BridgeInfo) {
        info = new
        try? store.save(new)
    }

    func forget() async {
        info = nil
        try? store.clear()
        await close()
        if home != nil { check() }
    }

    /// Opens the bridge, or keeps the one that is open if Jellyfin still answers through it.
    private func open(_ info: BridgeInfo) async -> Bool {
        if openedWith == info, let port = ports[.jellyfin], let home,
           await answers(SalaBridge.local(home.baseURL, port: port), timeout: 8) { return true }
        do {
            try await dial(info)
        } catch {
            return false
        }
        guard let port = ports[.jellyfin], let home else { return false }
        if await answers(SalaBridge.local(home.baseURL, port: port), timeout: 15) { return true }
        await close()
        return false
    }

    private func dial(_ info: BridgeInfo) async throws {
        await close()
        let tunnel = BridgeTunnel(info: info)
        do {
            ports = try await tunnel.start()
        } catch {
            await tunnel.stop()
            throw error
        }
        self.tunnel = tunnel
        openedWith = info
        pathWatch = Task { [weak self] in
            while !Task.isCancelled {
                self?.path = await tunnel.path()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func close() async {
        pathWatch?.cancel()
        pathWatch = nil
        path = nil
        ports = [:]
        openedWith = nil
        measured = nil
        let old = tunnel
        tunnel = nil
        await old?.stop()
    }

    /// Pairs with the one-time code of the server's /pair page and opens the bridge, before any sign-in.
    /// Returns where Jellyfin and Sala-server answer through it.
    func pair(_ invite: SalaBridge.PairInvite) async throws -> (jellyfin: URL, server: URL) {
        let token = try await BridgeTunnel.pair(invite)
        await task?.value
        let new = BridgeInfo(ticket: invite.ticket, token: token)
        try await dial(new)
        keep(new)
        guard let jellyfin = ports[.jellyfin], let server = ports[.server] else { throw SalaError.serverUnreachable }
        return (SalaBridge.local(.jellyfinStandIn, port: jellyfin), SalaBridge.local(.serverStandIn, port: server))
    }

    /// Bits per second from home, measured now or a few minutes ago.
    func speed() async -> Double? {
        if let measured, Date().timeIntervalSince(measured.at) < 300 { return measured.speed }
        guard let speed = await tunnel?.speed() else { return nil }
        measured = (Date(), speed)
        return speed
    }

    // MARK: - In words

    var text: String {
        switch state {
        case .checking: "Mi collego…"
        case .home: home?.baseURL.isTailscale == true ? "Con Tailscale" : "A casa"
        case .away: "Da fuori" + (path.map { ", \($0.text)" } ?? "")
        case .silent: "Casa non risponde"
        case .offline: "Senza rete"
        }
    }
}
