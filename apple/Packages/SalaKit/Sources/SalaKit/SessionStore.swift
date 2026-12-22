import Foundation
#if canImport(Security)
import Security
#endif

/// Where secrets live. The app uses `KeychainSecretStore`; tests use `InMemorySecretStore`.
public protocol SecretStore: Sendable {
    func read(_ key: String) throws -> Data?
    func write(_ data: Data, for key: String) throws
    func delete(_ key: String) throws
}

public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func read(_ key: String) throws -> Data? { lock.withLock { values[key] } }
    public func write(_ data: Data, for key: String) throws { lock.withLock { values[key] = data } }
    public func delete(_ key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}

#if canImport(Security)
public struct KeychainError: LocalizedError, Equatable {
    public let status: OSStatus
    public var errorDescription: String? { "Portachiavi non disponibile (\(status))." }
}

public struct KeychainSecretStore: SecretStore {
    let service: String

    public init(service: String = "me.paluello.sala") {
        self.service = service
    }

    private func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    public func read(_ key: String) throws -> Data? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        return item as? Data
    }

    public func write(_ data: Data, for key: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        let status = SecItemUpdate(query(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let add = query(key).merging(attributes) { $1 }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}
#endif

/// Saves the current Jellyfin session as JSON in a `SecretStore`.
public struct SessionStore: Sendable {
    public static let key = "jellyfin.session"
    let secrets: SecretStore

    public init(secrets: SecretStore) {
        self.secrets = secrets
    }

    public func save(_ session: JellyfinSession) throws {
        try secrets.write(try JSONEncoder().encode(session), for: Self.key)
    }

    /// Unreadable data counts as "signed out": the person lands on the login screen.
    public func load() -> JellyfinSession? {
        guard let data = try? secrets.read(Self.key) else { return nil }
        return try? JSONDecoder().decode(JellyfinSession.self, from: data)
    }

    public func clear() throws {
        try secrets.delete(Self.key)
    }
}

/// Formatting helpers shared by the screens.
public enum Format {
    public static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60
        if h > 0 { return m > 0 ? "\(h) h \(m) min" : "\(h) h" }
        return "\(m) min"
    }

    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "17 gen 2025" from TMDB's "2025-01-17"; the text as it is when it is not a date.
    public static func day(_ iso: String) -> String {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return iso }
        let months = ["gen", "feb", "mar", "apr", "mag", "giu", "lug", "ago", "set", "ott", "nov", "dic"]
        return "\(parts[2]) \(months[parts[1] - 1]) \(parts[0])"
    }

    public static func remaining(_ movie: Movie) -> String {
        let minutes = max(1, Int(((movie.durationSeconds - movie.resumeSeconds) / 60).rounded()))
        // "Manca 1 h 5 min" but "Mancano 2 h" and "Mancano 40 min".
        let one = minutes == 1 || (60..<120).contains(minutes)
        return "\(one ? "Manca" : "Mancano") \(duration(Double(minutes * 60)))"
    }
}
