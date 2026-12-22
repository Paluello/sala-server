import Foundation

/// Turns what a person types in the "server address" field into base URLs to try.
public struct ServerAddress: Sendable, Hashable {
    /// Base URLs to try, in order. Without a scheme, `https` is tried before `http`.
    /// The result never ends with a slash; path prefix (reverse proxy) and port are kept.
    public static func candidates(from input: String) throws -> [URL] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { throw SalaError.invalidAddress }

        let lower = trimmed.lowercased()
        let hasScheme = lower.hasPrefix("http://") || lower.hasPrefix("https://")
        let raw = hasScheme ? [trimmed] : ["https://" + trimmed, "http://" + trimmed]

        return try raw.map { string in
            // Addresses pasted from the browser carry `/web/...`, a query or a fragment.
            guard var components = URLComponents(string: string), let host = components.host, !host.isEmpty else {
                throw SalaError.invalidAddress
            }
            components.query = nil
            components.fragment = nil
            var parts = components.path.split(separator: "/", omittingEmptySubsequences: true)
            if let web = parts.firstIndex(where: { $0.lowercased() == "web" }) { parts = Array(parts[..<web]) }
            components.path = parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
            guard let url = components.url else { throw SalaError.invalidAddress }
            return url
        }
    }
}

extension URL {
    /// An address of Tailscale (100.64.0.0/10 or a .ts.net name): it answers only while Tailscale is on.
    public var isTailscale: Bool {
        guard let host = host() else { return false }
        if host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        return parts.count == 4 && parts[0] == 100 && (64...127).contains(parts[1])
    }
}
