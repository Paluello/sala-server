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
    private(set) var session: JellyfinSession?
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
        aroundHall = defaults.bool(forKey: "aroundHall")
        hallFollows = defaults.object(forKey: "hallFollows") as? Bool ?? true
        identity = ClientIdentity(deviceName: UIDevice.current.model, deviceId: deviceId, appVersion: Self.appVersion)
        if Demo.isOn {
            if Demo.route == "discover", Self.isPhone { tab = .all; adding = true }
            if Demo.route != "login" {
                session = Demo.session
                client = JellyfinClient(session: Demo.session, identity: identity, transport: DemoTransport())
                salaServer = Demo.serverSession
                serverClient = SalaServerClient(session: Demo.serverSession, transport: DemoTransport())
            }
        } else if let saved = store.load() {
            use(saved)
            if let server = serverStore.load() { useServer(server) }
        }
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

    func logout() {
        try? store.clear()
        session = nil
        client = nil
        disconnectServer()
    }

    // MARK: - Sala-server (optional): search and ask for new films.

    /// Where Sala-server probably is: the Jellyfin host on port 8585.
    var suggestedServerAddress: String {
        guard let url = session?.baseURL, let host = url.host else { return "" }
        return "\(url.scheme ?? "http")://\(host):8585"
    }

    func connectServer(address: String) async throws {
        guard let session else { return }
        let server = try await SalaServerClient.connect(input: address, jellyfinToken: session.accessToken, transport: RetryingTransport(URLSessionTransport()))
        try? serverStore.save(server)
        useServer(server)
    }

    func disconnectServer() {
        try? serverStore.clear()
        salaServer = nil
        serverClient = nil
    }

    private func useServer(_ server: SalaServerSession) {
        salaServer = server
        serverClient = SalaServerClient(session: server, transport: RetryingTransport(URLSessionTransport()))
    }

    private func use(_ session: JellyfinSession) {
        self.session = session
        self.client = JellyfinClient(session: session, identity: identity, transport: RetryingTransport(URLSessionTransport()))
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
        return PlaybackRequest(movie: full, source: source, session: session, deviceId: identity.deviceId,
                               startSeconds: full.canResume && !fromStart ? full.resumeSeconds : 0, quality: quality)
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
            if session?.baseURL.isTailscale == true {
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
