import XCTest
@testable import SalaKit

final class AuthTests: XCTestCase {
    func testAuthenticateSendsCredentialsAndParsesSession() async throws {
        let transport = MockTransport { _ in (200, json(#"{"AccessToken":"tok","ServerId":"srv","User":{"Id":"u1","Name":"mattia"}}"#)) }
        let client = JellyfinClient(baseURL: URL(string: "http://nas.local:8899")!, identity: testIdentity, transport: transport)
        let session = try await client.authenticate(username: "mattia", password: "segreto")

        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/Users/AuthenticateByName")
        XCTAssertTrue((request.value(forHTTPHeaderField: "Authorization") ?? "").contains(#"Client="Sala""#))
        XCTAssertEqual(session, testSession)
    }

    func testWrongPasswordThrowsInvalidCredentials() async {
        let transport = MockTransport { _ in (401, Data()) }
        let client = JellyfinClient(baseURL: URL(string: "http://nas.local")!, identity: testIdentity, transport: transport)
        do {
            _ = try await client.authenticate(username: "mattia", password: "no")
            XCTFail("expected invalidCredentials")
        } catch {
            XCTAssertEqual(error as? SalaError, .invalidCredentials)
        }
    }

    func testConnectRejectsOldServer() async {
        let transport = MockTransport { _ in (200, json(#"{"ServerName":"Casa","Version":"10.8.13","Id":"abc"}"#)) }
        do {
            _ = try await JellyfinClient.connect(input: "http://nas.local:8899", identity: testIdentity, transport: transport)
            XCTFail("expected unsupportedVersion")
        } catch {
            XCTAssertEqual(error as? SalaError, .unsupportedVersion("10.8.13"))
        }
    }

    func testVersionCheck() {
        XCTAssertTrue(JellyfinClient.isSupported(version: "10.10.7"))
        XCTAssertTrue(JellyfinClient.isSupported(version: "10.11.0"))
        XCTAssertFalse(JellyfinClient.isSupported(version: "10.9.11"))
        XCTAssertFalse(JellyfinClient.isSupported(version: "abc"))
    }

    func testSessionStoreRoundTrip() throws {
        let store = SessionStore(secrets: InMemorySecretStore())
        XCTAssertNil(store.load())
        try store.save(testSession)
        XCTAssertEqual(store.load(), testSession)
        try store.clear()
        XCTAssertNil(store.load())
    }
}
