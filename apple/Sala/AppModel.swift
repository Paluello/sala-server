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

    var playerPreference: PlayerPreference {
        didSet { UserDefaults.standard.set(playerPreference.rawValue, forKey: "playerPreference") }
    }

    /// Bumped after playback stops, so lists reload their "continua a guardare" state.
    var libraryVersion = 0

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
        identity = ClientIdentity(deviceName: UIDevice.current.model, deviceId: deviceId, appVersion: Self.appVersion)
        playerPreference = PlayerPreference(rawValue: defaults.string(forKey: "playerPreference") ?? "") ?? .automatic
        if Demo.isOn {
            if Demo.route != "login" {
                session = Demo.session
                client = JellyfinClient(session: Demo.session, identity: identity, transport: DemoTransport())
            }
        } else if let saved = store.load() {
            use(saved)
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
