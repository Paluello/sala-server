import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The one seam between `JellyfinClient` and the network, so tests can script responses.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SalaError.serverUnreachable }
        return (data, http)
    }
}

/// Asks a second and a third time when the network drops a question or the server is starting up.
/// Only questions (GET) are repeated: sending a command twice could do it twice. Quick checks (8 seconds
/// or less) are not repeated either: they are used to try several addresses.
public struct RetryingTransport: HTTPTransport {
    private let base: HTTPTransport
    private let pauses: [Duration]

    public init(_ base: HTTPTransport, pauses: [Duration] = [.seconds(1), .seconds(3)]) {
        self.base = base
        self.pauses = pauses
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.httpMethod == "GET", request.timeoutInterval > 8 else { return try await base.send(request) }
        for pause in pauses {
            do {
                let answer = try await base.send(request)
                guard [502, 503, 504].contains(answer.1.statusCode) else { return answer }
            } catch let error as URLError where Self.passing.contains(error.code) {
            }
            try await Task.sleep(for: pause)
        }
        return try await base.send(request)
    }

    private static let passing: Set<URLError.Code> = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet]
}
