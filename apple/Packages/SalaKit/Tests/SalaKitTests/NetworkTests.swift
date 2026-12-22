import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SalaKit

final class NetworkTests: XCTestCase {
    private actor Script: HTTPTransport {
        private var steps: [Result<Int, URLError>]
        private(set) var calls = 0
        init(_ steps: [Result<Int, URLError>]) { self.steps = steps }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            calls += 1
            let code = try steps.removeFirst().get()
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func ask(_ script: Script, method: String = "GET", timeout: TimeInterval = 15) async throws -> Int {
        var request = URLRequest(url: URL(string: "http://nas.local:8899/Items")!)
        request.httpMethod = method
        request.timeoutInterval = timeout
        return try await RetryingTransport(script, pauses: [.zero, .zero]).send(request).1.statusCode
    }

    func testAsksAgainAfterADropAndWhileTheServerStarts() async throws {
        let script = Script([.failure(URLError(.networkConnectionLost)), .success(503), .success(200)])
        let status = try await ask(script), calls = await script.calls
        XCTAssertEqual(status, 200)
        XCTAssertEqual(calls, 3)
    }

    func testGivesUpAfterThreeTries() async {
        let script = Script(Array(repeating: .failure(URLError(.timedOut)), count: 5))
        do {
            _ = try await ask(script)
            XCTFail("It should fail")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        let calls = await script.calls
        XCTAssertEqual(calls, 3)
    }

    func testCommandsAndQuickChecksAreSentOnce() async {
        for (method, timeout) in [("POST", 15.0), ("GET", 8.0)] {
            let script = Script([.failure(URLError(.timedOut)), .success(200)])
            _ = try? await ask(script, method: method, timeout: timeout)
            let calls = await script.calls
            XCTAssertEqual(calls, 1)
        }
    }

    func testTailscaleAddresses() {
        XCTAssertTrue(URL(string: "http://100.84.1.2:8899")!.isTailscale)
        XCTAssertTrue(URL(string: "https://nas.tail1234.ts.net")!.isTailscale)
        XCTAssertFalse(URL(string: "http://100.200.1.2:8899")!.isTailscale)
        XCTAssertFalse(URL(string: "http://192.168.1.10:8899")!.isTailscale)
    }
}
