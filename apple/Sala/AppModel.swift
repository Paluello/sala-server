import Foundation
import Observation
import SalaKit
import UIKit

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
    var tab: SidebarItem = Demo.isOn ? (SidebarItem(rawValue: Demo.route) ?? .home) : .home
    /// Bumped after a new request, so "In arrivo" reloads at once.
    var requestsVersion = 0
    /// Films on their way, for the badge on "In arrivo".
    var activeRequests = 0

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
        identity = ClientIdentity(deviceName: UIDevice.current.model, deviceId: deviceId, appVersion: Self.appVersion)
        if Demo.isOn {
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
            (client, _) = try await JellyfinClient.connect(input: address, identity: identity, transport: URLSessionTransport())
        } catch SalaError.serverUnreachable {
            // The first request on a LAN address makes iOS ask for "Rete locale" and fails meanwhile: try again once.
            try await Task.sleep(for: .seconds(2))
            (client, _) = try await JellyfinClient.connect(input: address, identity: identity, transport: URLSessionTransport())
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
        let server = try await SalaServerClient.connect(input: address, jellyfinToken: session.accessToken, transport: URLSessionTransport())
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
        serverClient = SalaServerClient(session: server, transport: URLSessionTransport())
    }

    private func use(_ session: JellyfinSession) {
        self.session = session
        self.client = JellyfinClient(session: session, identity: identity, transport: URLSessionTransport())
    }

    var isDemo: Bool { Demo.isOn }

    func posterURL(_ movie: Movie, width: Int = 400) -> URL? {
        session.flatMap { JellyfinURLs.poster(session: $0, movie: movie, maxWidth: width) }
    }

    func backdropURL(_ movie: Movie, width: Int = 1600) -> URL? {
        session.flatMap { JellyfinURLs.backdrop(session: $0, movie: movie, maxWidth: width) }
    }

    func message(for error: Error) -> String {
        if case .serverUnreachable? = error as? SalaError {
            return "Non riesco a raggiungere il server. Controlla che l'iPad sia sul Wi-Fi di casa e che Sala sia attiva in Impostazioni › Privacy e sicurezza › Rete locale."
        }
        return (error as? SalaError)?.message ?? error.localizedDescription
    }
}
