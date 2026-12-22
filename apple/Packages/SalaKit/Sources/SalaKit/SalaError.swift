/// Errors surfaced by `JellyfinClient`. The app maps each case to an Italian message.
public enum SalaError: Error, Equatable, Sendable {
    case invalidAddress
    case serverUnreachable
    /// The server answered too slowly: it is there, so the app is not offline.
    case timedOut
    case unsupportedVersion(String)
    case invalidCredentials
    case http(Int)
    case decoding
    /// A Sala-server error with its own Italian message (`{"error": {"code", "message"}}`).
    case server(code: String, message: String)
    case notSalaServer

    public var message: String {
        switch self {
        case .invalidAddress: "L'indirizzo non è valido."
        case .serverUnreachable: "Non riesco a raggiungere il server."
        case .timedOut: "Il server risponde troppo lentamente."
        case .unsupportedVersion(let version): "Jellyfin \(version) è troppo vecchio: serve la 10.10 o più recente."
        case .invalidCredentials: "Nome utente o password sbagliati."
        case .http(503): "Il server si sta avviando. Riprova tra un minuto."
        case .http(let code): "Il server ha risposto con un errore (\(code))."
        case .decoding: "Il server ha risposto in un modo che non capisco."
        case .server(_, let message): message
        case .notSalaServer: "A questo indirizzo risponde qualcosa, ma non è Sala-server."
        }
    }
}
