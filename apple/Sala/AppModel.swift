import Foundation
import Observation
import SalaKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@MainActor
@Observable
final class AppModel {
    /// The person signed in, with Jellyfin's address at home. Saved like this.
    private(set) var homeSession: JellyfinSession?
    /// The same one at the address that answers now: away from home, this device's end of the bridge.
    var session: JellyfinSession? {
        guard let home = homeSession, let away = link.jellyfin else { return homeSession }
        return home.with(baseURL: away)
    }
    /// The way home: direct, or through Sala-server's iroh bridge.
    let link = HomeLink()
    private(set) var client: JellyfinClient?
    let identity: ClientIdentity
    private let store = SessionStore(secrets: KeychainSecretStore())
    private let serverStore = SalaServerStore(secrets: KeychainSecretStore())
    private(set) var salaServer: SalaServerSession?
    private(set) var serverClient: SalaServerClient?

    /// The quality a film starts at; the player can change it while you watch.
    var quality: StreamQuality {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "quality") }
    }

    /// "Qualità automatica fuori casa": the speed is measured before each film.
    var autoQualityAway: Bool { didSet { UserDefaults.standard.set(autoQualityAway, forKey: "autoQualityAway") } }

    /// A sala://pair link opened from the Camera, waiting for its sheet.
    var invite: SalaBridge.PairInvite?
    /// First sign-in from outside: where Jellyfin and Sala-server answer through the bridge just paired.
    private(set) var awaySignIn: (jellyfin: URL, server: URL)?

    /// Bumped after playback stops, so lists reload their "continua a guardare" state.
    var libraryVersion = 0
    var tab: SidebarItem = Demo.isOn ? (Demo.route == "show" ? .series : SidebarItem(rawValue: Demo.route) ?? .home) : .home
    /// A title looked for in vain in the library, to look for among the new films.
    var titleToAdd: String?
    /// iPhone: "Aggiungi" is a + at the top of Film and Serie and opens as a sheet (the bar holds five tabs).
    var adding = false
    static var isPhone: Bool { UIDevice.current.userInterfaceIdiom == .phone }

    /// Opens "Aggiungi", with a title already typed when there is one.
    func add(_ title: String? = nil) {
        titleToAdd = title
        if Self.isPhone { adding = true } else { tab = .discover }
    }
    /// Bumped after a new request, so "In arrivo" reloads at once.
    var requestsVersion = 0
    /// Films on their way, for the badge on "In arrivo".
    var activeRequests = 0

    // MARK: - The hall

    /// The light of the film on show: buttons, bars and choices take this colour.
    var light = Theme.warm
    /// The film being watched, over everything else.
    var playing: PlaybackRequest?
    /// Where the hall's camera was when the film was closed, so the page behind takes over from there.
    @ObservationIgnored var leftFrom: Hall.Place = .full
    /// "Guarda con la sala intorno": films start with walls and seats around, on iPad.
    var aroundHall: Bool { didSet { UserDefaults.standard.set(aroundHall, forKey: "aroundHall") } }
    /// "La sala si muove con te": the view follows the iPad when it tilts.
    var hallFollows: Bool { didSet { UserDefaults.standard.set(hallFollows, forKey: "hallFollows") } }
    /// Bumped by "Rivedi il sipario" in Impostazioni.
    var curtainAgain = 0
    /// Films already asked to Sala-server, by TMDB number.
    var requested: Set<Int> = []
    /// Series with a season on its way, by TMDB number.
    var requestedSeries: Set<Int> = []

    /// Only iPad (and Mac) has the 3D hall; it stays the same one for the whole life of the app.
    @ObservationIgnored private(set) lazy var homeHall: Hall? = Self.hasHall ? Hall(curtainClosed: true) : nil
    static var hasHall: Bool { UIDevice.current.userInterfaceIdiom == .pad && HallEngine.shared != nil }

    /// The Mac's title bar floats over the hall and the film: what stands at the top starts below it.
    #if os(macOS)
    static let titleBar: CGFloat = 32
    #else
    static let titleBar: CGFloat = 0
    #endif

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    init() {
        let defaults = UserDefaults.standard
        let deviceId: String
        if let saved = defaults.string(forKey: "deviceId") {
            deviceId = saved
        } else {
            deviceId = UUID().uuidString
            defaults.set(deviceId, forKey: "deviceId")
        }
        quality = StreamQuality(rawValue: defaults.string(forKey: "quality") ?? "") ?? .original
        autoQualityAway = defaults.object(forKey: "autoQualityAway") as? Bool ?? true
        aroundHall = defaults.bool(forKey: "aroundHall")
        hallFollows = defaults.object(forKey: "hallFollows") as? Bool ?? true
        identity = ClientIdentity(deviceName: UIDevice.current.model, deviceId: deviceId, appVersion: Self.appVersion)
        if Demo.isOn {
            if Demo.route == "discover", Self.isPhone { tab = .all; adding = true }
            if Demo.route != "login" {
                homeSession = Demo.session
                client = JellyfinClient(session: Demo.session, identity: identity, transport: DemoTransport())
                salaServer = Demo.serverSession
                serverClient = SalaServerClient(session: Demo.serverSession, transport: DemoTransport())
            }
            return
        }
        link.identity = identity
        link.isBusy = { [weak self] in self?.playing?.isAway == true || Downloads.shared.usesBridge }
        link.onChange = { [weak self] in
            guard let self else { return }
            libraryVersion += 1
            requestsVersion += 1
            Downloads.shared.goOn(away: link.isAway)
        }
        if let saved = store.load() {
            let server = serverStore.load()
            if let server { useServer(server) }
            use(saved)
        }
    }

    /// Back in front after a while: the network may be another one, and iOS closes the bridge of a sleeping app.
    func cameBack() {
        link.check()
        Task {
            // Meanwhile the connections cut by iOS have said so.
            try? await Task.sleep(for: .seconds(3))
            Downloads.shared.goOn(away: link.isAway)
        }
    }

    /// The servers' answers, whichever way they come. A request that finds nobody makes Sala look for another way.
    private var transport: HTTPTransport {
        RetryingTransport(RoutedTransport(URLSessionTransport(), table: link.routes) { [weak link = self.link] in
            Task { @MainActor in link?.trouble() }
        })
    }

    func login(address: String, username: String, password: String) async throws {
        let client: JellyfinClient
        do {
            (client, _) = try await JellyfinClient.connect(input: address, identity: identity, transport: RetryingTransport(URLSessionTransport()))
        } catch SalaError.serverUnreachable {
            // The first request on a LAN address makes iOS ask for "Rete locale" and fails meanwhile: try again once.
            try await Task.sleep(for: .seconds(2))
            (client, _) = try await JellyfinClient.connect(input: address, identity: identity, transport: RetryingTransport(URLSessionTransport()))
        }
        let session = try await client.authenticate(username: username, password: password)
        try? store.save(session)
        use(session)
    }

    /// Signs in through the bridge opened by `pair`, when Jellyfin's address at home is not known.
    func loginAway(username: String, password: String) async throws {
        guard let away = awaySignIn else { throw SalaError.serverUnreachable }
        let transport = RetryingTransport(URLSessionTransport())
        let (client, _) = try await JellyfinClient.connect(input: away.jellyfin.absoluteString, identity: identity, transport: transport)
        let signedIn = try await client.authenticate(username: username, password: password)
        let server = try? await SalaServerClient.connect(input: away.server.absoluteString, jellyfinToken: signedIn.accessToken, transport: transport)
        // The bridge's local addresses mean nothing tomorrow: stand-ins are saved.
        let session = signedIn.with(baseURL: .jellyfinStandIn)
        try? store.save(session)
        if let server {
            let kept = server.with(baseURL: .serverStandIn)
            try? serverStore.save(kept)
            useServer(kept)
        }
        awaySignIn = nil
        use(session)
    }

    /// The QR or the code of Sala-server's /pair page: works from any network.
    func pair(_ invite: SalaBridge.PairInvite) async throws {
        let away = try await link.pair(invite)
        guard let homeSession else {
            awaySignIn = away
            return
        }
        if salaServer == nil {
            let server = try await SalaServerClient.connect(input: away.server.absoluteString, jellyfinToken: homeSession.accessToken,
                                                            transport: RetryingTransport(URLSessionTransport()))
            let kept = server.with(baseURL: .serverStandIn)
            try? serverStore.save(kept)
            useServer(kept)
        }
        link.follow(home: homeSession, server: salaServer)
    }

    /// Back to the sign-in with an address.
    func leaveAwaySignIn() {
        awaySignIn = nil
        Task { await link.forget() }
    }

    struct OtherServer: LocalizedError { var errorDescription: String? { "A questo indirizzo risponde un altro Jellyfin, non il tuo." } }

    /// Impostazioni › Connessione: Jellyfin's address at home, when it is missing or has changed.
    func setHomeAddress(_ input: String) async throws {
        guard let homeSession else { return }
        let (client, info) = try await JellyfinClient.connect(input: input, identity: identity, transport: RetryingTransport(URLSessionTransport()))
        guard info.id == homeSession.serverId else { throw OtherServer() }
        let moved = homeSession.with(baseURL: client.baseURL)
        try? store.save(moved)
        use(moved)
    }

    func logout() {
        try? store.clear()
        homeSession = nil
        client = nil
        awaySignIn = nil
        disconnectServer()
        link.follow(home: nil, server: nil)
        Task { await link.forget() }
    }

    // MARK: - Sala-server (optional): search and ask for new films.

    /// Where Sala-server probably is: the Jellyfin host on port 8585.
    var suggestedServerAddress: String {
        guard let url = homeSession?.baseURL, !url.isStandIn, let host = url.host else { return "" }
        return "\(url.scheme ?? "http")://\(host):8585"
    }

    func connectServer(address: String) async throws {
        guard let session else { return }
        let server = try await SalaServerClient.connect(input: address, jellyfinToken: session.accessToken, transport: RetryingTransport(URLSessionTransport()))
        try? serverStore.save(server)
        useServer(server)
        link.follow(home: homeSession, server: server)
    }

    func disconnectServer() {
        try? serverStore.clear()
        salaServer = nil
        serverClient = nil
        guard let homeSession else { return }
        link.follow(home: homeSession, server: nil)
        // Without a home address the bridge is the only way to Jellyfin: it stays.
        if !homeSession.baseURL.isStandIn { Task { await link.forget() } }
    }

    private func useServer(_ server: SalaServerSession) {
        salaServer = server
        serverClient = SalaServerClient(session: server, transport: transport)
    }

    private func use(_ session: JellyfinSession) {
        homeSession = session
        client = JellyfinClient(session: session, identity: identity, transport: transport)
        link.follow(home: session, server: salaServer)
    }

    var isDemo: Bool { Demo.isOn }

    /// An episode shows its series' poster: on a shelf you recognise the series, not the frame.
    func posterURL(_ movie: Movie, width: Int = 400) -> URL? {
        session.flatMap { JellyfinURLs.seriesPoster(session: $0, item: movie, maxWidth: width) }
    }

    func backdropURL(_ movie: Movie, width: Int = 1600) -> URL? {
        session.flatMap { JellyfinURLs.wide(session: $0, item: movie, maxWidth: width) }
    }

    func stillURL(_ episode: Movie, width: Int = 480) -> URL? {
        session.flatMap { JellyfinURLs.still(session: $0, episode: episode, maxWidth: width) }
    }

    /// The wide picture of a film, or its poster when it has none.
    func picture(of movie: Movie) async -> UIImage? {
        if Demo.isOn { return Demo.picture(movie.shelfTitle, wide: true) }
        if let kept = Downloads.shared.picture(movie.id, wide: true) { return kept }
        if let url = backdropURL(movie), let image = await ImageStore.shared.image(for: url) { return image }
        guard let url = posterURL(movie, width: 800) else { return nil }
        return await ImageStore.shared.image(for: url)
    }

    func poster(of movie: Movie) async -> UIImage? {
        if Demo.isOn { return Demo.picture(movie.shelfTitle, wide: false) }
        if let kept = Downloads.shared.picture(movie.id, wide: false) { return kept }
        guard let url = posterURL(movie) else { return nil }
        return await ImageStore.shared.image(for: url)
    }

    /// The number on "In arrivo", before that tab is ever opened.
    func countRequests() async {
        guard let list = try? await serverClient?.requests() else { return }
        noteRequests(list)
    }

    func noteRequests(_ list: [DownloadRequest]) {
        activeRequests = list.filter(\.isAlive).count
        requested = Set(list.filter { $0.isAlive && !$0.isSeason }.map(\.tmdbId))
        requestedSeries = Set(list.filter { $0.isAlive && $0.isSeason }.map(\.tmdbId))
    }

    // MARK: - Watching

    struct NoFile: LocalizedError { var errorDescription: String? { "Non c'è un file da riprodurre." } }

    /// Marks a film or an episode seen or not seen on Jellyfin, and refreshes the lists.
    func setWatched(_ item: Movie, _ watched: Bool) async throws -> Movie {
        guard let client, let session else { throw CancellationError() }
        let data = try await client.setWatched(userId: session.userId, itemId: item.id, watched)
        libraryVersion += 1
        return item.with(userData: data)
    }

    /// Everything the player needs. Lists carry no files, so the whole film is asked for when it is missing.
    func playback(of movie: Movie, fromStart: Bool) async throws -> PlaybackRequest {
        guard let client, let session else { throw CancellationError() }
        if let saved = Downloads.shared.film(movie.id), saved.finished {
            let now = saved.movieNow
            return PlaybackRequest(movie: now, source: saved.source, session: session, deviceId: identity.deviceId,
                                   startSeconds: now.canResume && !fromStart ? now.resumeSeconds : 0, quality: .original,
                                   folder: Downloads.shared.folder(movie.id), fileName: saved.fileName)
        }
        let full = movie.mediaSources?.isEmpty == false ? movie : try await client.movie(userId: session.userId, id: movie.id)
        guard let source = full.mediaSources?.first else { throw NoFile() }
        let start = full.canResume && !fromStart ? full.resumeSeconds : 0
        let quality = source.sensibleQuality(self.quality, seconds: full.durationSeconds)
        // The way may have changed while Jellyfin answered.
        let current = self.session ?? session
        guard link.isAway else {
            return PlaybackRequest(movie: full, source: source, session: current, deviceId: identity.deviceId, startSeconds: start, quality: quality)
        }
        let relay = link.path?.isRelay == true
        guard autoQualityAway else {
            return PlaybackRequest(movie: full, source: source, session: current, deviceId: identity.deviceId, startSeconds: start,
                                   quality: quality, isAway: true)
        }
        let speed = await link.speed()
        try Task.checkCancellation()
        let choice = AwayQuality.choose(speed: speed, film: source.averageBitrate(seconds: full.durationSeconds), relay: relay, preferred: quality,
                                        offered: source.offeredQualities(seconds: full.durationSeconds))
        return PlaybackRequest(movie: full, source: source, session: current, deviceId: identity.deviceId, startSeconds: start,
                               quality: choice.quality, isAway: true, notice: Self.notice(choice, relay: relay, preferred: quality))
    }

    /// What the player says for a moment when it starts lighter than asked.
    static func notice(_ choice: AwayQuality, relay: Bool, preferred: StreamQuality) -> String? {
        if choice.isTight { return "La connessione con casa è molto lenta: se il film si ferma, scaricalo prima di guardarlo." }
        guard choice.quality != preferred else { return nil }
        return relay
            ? "Qualità \(choice.quality.label): il collegamento con casa passa da un relay."
            : "Qualità \(choice.quality.label), adatta alla connessione di adesso."
    }

    /// Opens the player. Coming from the hall there is no slide-up: the camera has already walked to the screen.
    func present(_ request: PlaybackRequest?, animated: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        withTransaction(transaction) { playing = request }
    }

    func playerClosed() {
        // Give Jellyfin a moment to save the position before reading it back.
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            await Downloads.shared.sync(self)
            libraryVersion += 1
        }
    }

    func message(for error: Error) -> String {
        if case .serverUnreachable? = error as? SalaError {
            if link.info != nil {
                return "Non riesco a raggiungere casa. Controlla la rete di questo dispositivo e che il NAS sia acceso."
            }
            if homeSession?.baseURL.isTailscale == true {
                return "Non riesco a raggiungere il server. Controlla che Tailscale sia attivo su questo dispositivo e sul NAS."
            }
            #if os(macOS)
            return "Non riesco a raggiungere il server. Controlla di essere nella rete di casa e che Sala sia attiva in Impostazioni di Sistema › Privacy e sicurezza › Rete locale."
            #else
            return "Non riesco a raggiungere il server. Controlla di essere sul Wi-Fi di casa e che Sala sia attiva in Impostazioni › Privacy e sicurezza › Rete locale."
            #endif
        }
        return (error as? SalaError)?.message ?? error.localizedDescription
    }
}
