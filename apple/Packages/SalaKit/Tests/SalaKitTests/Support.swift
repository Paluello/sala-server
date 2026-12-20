import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SalaKit

/// Scripted HTTP transport: `handler` answers every request and records it.
final class MockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    let handler: @Sendable (URLRequest) throws -> (Int, Data)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        let (status, data) = try handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }
}

let testIdentity = ClientIdentity(deviceName: "Test iPad", deviceId: "dev-1", appVersion: "0.1.0")
let testSession = JellyfinSession(baseURL: URL(string: "http://nas.local:8899")!, serverId: "srv", userId: "u1", userName: "mattia", accessToken: "tok")

func json(_ s: String) -> Data { Data(s.utf8) }

func query(_ request: URLRequest, _ name: String) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}
