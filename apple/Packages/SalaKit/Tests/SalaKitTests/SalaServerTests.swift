import XCTest
@testable import SalaKit

final class SalaServerTests: XCTestCase {
    let health = #"{"name":"Sala-server","version":"1.1.0","apiVersion":1,"jellyfin":"ok","catalog":"ok","sources":2,"setupNeeded":false,"vpn":"off"}"#

    func testConnectSignsInWithJellyfinToken() async throws {
        let health = health
        let transport = MockTransport { request in
            if request.url!.path.hasSuffix("/health") {
                return request.url!.scheme == "https" ? (0, Data()) : (200, json(health))
            }
            return (200, json(#"{"token":"srv-tok","user":{"id":"u1","name":"Mattia","isAdmin":true}}"#))
        }
        let session = try await SalaServerClient.connect(input: "http://nas.local:8585", jellyfinToken: "jf", transport: transport)
        XCTAssertEqual(session, SalaServerSession(baseURL: URL(string: "http://nas.local:8585")!, token: "srv-tok", userName: "Mattia", isAdmin: true))
        let login = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(login.url?.path, "/api/v1/auth/jellyfin")
        let body = try XCTUnwrap(login.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: String] })
        XCTAssertEqual(body["token"], "jf")
    }

    func testConnectToJellyfinIsNotSalaServer() async {
        let transport = MockTransport { _ in (404, Data()) }
        do {
            _ = try await SalaServerClient.connect(input: "http://nas.local:8899", jellyfinToken: "jf", transport: transport)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SalaError, .serverUnreachable)
        }
    }

    func testSearchMarksLibraryAndSendsToken() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"results":[{"tmdbId":603,"title":"Matrix","originalTitle":"The Matrix","year":1999,"overview":"","posterUrl":null,"backdropUrl":null,"inLibrary":true}]}"#))
        }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        let results = try await client.search("matrix")
        XCTAssertEqual(results.first?.inLibrary, true)
        XCTAssertEqual(transport.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer t")
        XCTAssertEqual(query(transport.requests.first!, "q"), "matrix")
    }

    func testTrending() async throws {
        let transport = MockTransport { _ in (200, json(#"{"results":[{"tmdbId":603,"title":"Matrix","inLibrary":false}]}"#)) }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        let results = try await client.trending()
        XCTAssertEqual(results.map(\.title), ["Matrix"])
        XCTAssertEqual(transport.requests.first?.url?.path, "/api/v1/catalog/trending")
    }

    func testServerErrorMessageIsKept() async {
        let transport = MockTransport { _ in (409, json(#"{"error":{"code":"already_in_library","message":"Questo film è già in Jellyfin"}}"#)) }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        do {
            _ = try await client.request(tmdbId: 603)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? SalaError)?.message, "Questo film è già in Jellyfin")
        }
    }

    func testAsksForAnotherLanguage() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"created":true,"request":{"id":3,"tmdbId":9479,"title":"Nightmare","state":"queued","group":"coming","progress":0}}"#))
        }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        let italian = AudioLanguage.all[0]
        _ = try await client.request(tmdbId: 9479, language: italian)
        let sent = try JSONSerialization.jsonObject(with: transport.requests.first!.httpBody!) as! [String: Any]
        XCTAssertEqual(sent["language"] as? String, "it")
        XCTAssertNil(sent["replace"])   // an older server would take any copy and throw the old one away
    }

    func testOlderServerAsksForAnUpdate() async {
        let transport = MockTransport { _ in (409, json(#"{"error":{"code":"already_in_library","message":"Questo film è già in Jellyfin"}}"#)) }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        do {
            _ = try await client.request(tmdbId: 9479, language: AudioLanguage.all[0])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual((error as? SalaError)?.message, "Per cercare un'altra lingua aggiorna Sala-server alla versione 1.5.0.")
        }
    }

    func testMissingLanguages() {
        func track(_ language: String?) -> MediaStream { MediaStream(index: 1, type: "Audio", codec: "ac3", language: language) }
        XCTAssertEqual(AudioLanguage.missing(from: [track("eng"), track("fre")]).map(\.code), ["it", "de", "es", "ja"])
        XCTAssertEqual(AudioLanguage.missing(from: [track("it-IT"), track(nil)]).first?.code, "en")
    }

    func testMovieKnowsItsCatalogNumber() throws {
        let movie = try JSONDecoder().decode(Movie.self, from: json(#"{"Id":"a","Name":"Nightmare","ProviderIds":{"Tmdb":"9479","Imdb":"tt0107688"}}"#))
        XCTAssertEqual(movie.tmdbId, 9479)
        XCTAssertEqual(movie.with(userData: nil).tmdbId, 9479)
        XCTAssertNil(Movie(id: "b", name: "X").tmdbId)
    }

    /// The copies as Sala-server really sends them: the resolution is a number.
    func testCopiesDecode() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"id":3,"tmdbId":603,"title":"Matrix","state":"needs_pick","group":"choose","progress":0,"copies":[{"id":7,"title":"Matrix.1999.ITA.1080p","sizeBytes":4000000000,"seeders":12,"score":60.5,"autoOk":true,"status":"new","failure":null,"chosen":false,"resolution":1080,"kind":"web","hdr":false,"dolbyVision":false,"audio":"it","audioName":"italiano","bothLanguages":false,"reasons":["1080p"],"problems":[]}]}"#))
        }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        let request = try await client.request(id: 3)
        XCTAssertEqual(request.copies?.first?.picture, "1080p")
    }

    func testRequestsDecode() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"requests":[{"id":3,"tmdbId":603,"title":"Matrix","year":1999,"posterUrl":null,"state":"downloading","group":"coming","message":null,"progress":0.4231,"downloadRate":1200000,"peers":12,"sizeBytes":4000000000,"replaces":false,"sharing":false,"userId":"u1","createdAt":"2026-12-20T10:00:00Z","finishedAt":null}]}"#))
        }
        let client = SalaServerClient(baseURL: URL(string: "http://nas.local:8585")!, token: "t", transport: transport)
        let list = try await client.requests()
        XCTAssertEqual(list.first?.stateText, "In arrivo · 42%")
        XCTAssertTrue(list.first?.isAlive ?? false)
        XCTAssertEqual(list.first?.secondsLeft ?? 0, 4e9 * (1 - 0.4231) / 1.2e6, accuracy: 1)
    }
}
