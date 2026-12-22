import XCTest
@testable import SalaKit

final class SeriesTests: XCTestCase {
    func episode(_ id: String, season: Int, number: Int, played: Bool = false) -> String {
        #"{"Id":"\#(id)","Name":"Ep \#(number)","Type":"Episode","SeriesId":"s1","SeriesName":"Scissione","SeasonId":"se\#(season)","#
            + #""ParentIndexNumber":\#(season),"IndexNumber":\#(number),"SeriesPrimaryImageTag":"pt","RunTimeTicks":30000000000,"#
            + #""UserData":{"Played":\#(played)},"MediaSources":[{"Id":"\#(id)","Container":"mkv","MediaStreams":[]}]}"#
    }

    func testEpisodeFieldsAndTitles() throws {
        let data = json(episode("e5", season: 2, number: 5))
        let ep = try JSONDecoder.jellyfin.decode(Movie.self, from: data)
        XCTAssertTrue(ep.isEpisode)
        XCTAssertEqual(ep.episodeCode, "S2 E5")
        XCTAssertEqual(ep.shelfTitle, "Scissione")
        XCTAssertEqual(ep.fullTitle, "Scissione · S2 E5 · Ep 5")
        let double = Movie(id: "x", name: nil, type: "Episode", parentIndexNumber: 1, indexNumber: 5, indexNumberEnd: 6)
        XCTAssertEqual(double.episodeCode, "S1 E5-6")
        XCTAssertNil(Movie(id: "m", name: "Film", type: "Movie").episodeCode)
        XCTAssertEqual(Movie(id: "m", name: "Film").fullTitle, "Film")
        // Saved films from 0.6 have none of the new fields and still decode.
        let old = try JSONDecoder.jellyfin.decode(Movie.self, from: json(#"{"Id":"m1","Name":"Il sorpasso"}"#))
        XCTAssertFalse(old.isEpisode)
        XCTAssertEqual(old.with(userData: UserData(played: true)).isWatched, true)
    }

    func testSeasonsQueryAndOrder() async throws {
        let body = #"{"Items":[{"Id":"sp","Name":"Speciali","Type":"Season","IndexNumber":0,"ChildCount":2},"#
            + #"{"Id":"se2","Name":"Stagione 2","Type":"Season","IndexNumber":2,"ChildCount":9},"#
            + #"{"Id":"se1","Name":"Stagione 1","Type":"Season","IndexNumber":1,"ChildCount":9},"#
            + #"{"Id":"se3","Name":"Stagione 3","Type":"Season","IndexNumber":3,"ChildCount":0}],"TotalRecordCount":4}"#
        let transport = MockTransport { _ in (200, json(body)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        let seasons = try await client.seasons(userId: "u1", seriesId: "s1")
        XCTAssertEqual(seasons.map(\.id), ["se1", "se2", "sp"])
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/Shows/s1/Seasons")
        XCTAssertEqual(query(request, "userId"), "u1")
        XCTAssertEqual(query(request, "IsMissing"), "false")
    }

    func testEpisodesNextUpAndEpisodeAfter() async throws {
        let items = [episode("sp1", season: 0, number: 1), episode("e1", season: 1, number: 1, played: true),
                     episode("e2", season: 1, number: 2), episode("e3", season: 2, number: 1)]
        let body = #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":4}"#
        let transport = MockTransport { _ in (200, json(body)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)

        let season = try await client.episodes(userId: "u1", seriesId: "s1", seasonId: "se1")
        XCTAssertEqual(season.count, 4)
        XCTAssertEqual(query(transport.requests[0], "seasonId"), "se1")
        XCTAssertEqual(transport.requests[0].url?.path, "/Shows/s1/Episodes")

        let next = try await client.episodeAfter(season[2], userId: "u1")
        XCTAssertEqual(next?.id, "e3", "the next season follows the last episode of this one")
        let last = try await client.episodeAfter(season[3], userId: "u1")
        XCTAssertNil(last)
        XCTAssertNil(JellyfinClient.next(after: season[0], in: season), "specials do not chain")
        XCTAssertEqual(JellyfinClient.previous(before: season[3], in: season)?.id, "e2", "back across the season")
        XCTAssertNil(JellyfinClient.previous(before: season[1], in: season), "nothing before the first, specials skipped")

        _ = try await client.nextUp(userId: "u1", seriesId: "s1")
        let up = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(up.url?.path, "/Shows/NextUp")
        XCTAssertEqual(query(up, "seriesId"), "s1")
    }

    func testDay() {
        XCTAssertEqual(Format.day("2025-01-17"), "17 gen 2025")
        XCTAssertEqual(Format.day("presto"), "presto")
    }

    func testUpNext() throws {
        func ep(_ id: String, _ season: Int, _ n: Int, played: Bool = false, at: Int64 = 0, date: String? = nil) -> Movie {
            Movie(id: id, name: id, runTimeTicks: 30_000_000_000,
                  userData: UserData(playbackPositionTicks: at, played: played, lastPlayedDate: date),
                  type: "Episode", parentIndexNumber: season, indexNumber: n)
        }
        let fresh = [ep("sp", 0, 1), ep("a", 1, 1), ep("b", 1, 2)]
        XCTAssertEqual(JellyfinClient.upNext(in: fresh)?.id, "a")
        let going = [ep("a", 1, 1, played: true), ep("b", 1, 2, played: true), ep("c", 2, 1), ep("d", 2, 2)]
        XCTAssertEqual(JellyfinClient.upNext(in: going)?.id, "c")
        let halfway = [ep("a", 1, 1, played: true), ep("b", 1, 2, at: 600_000_000, date: "2026-12-01"),
                       ep("c", 1, 3, at: 900_000_000, date: "2026-12-20")]
        XCTAssertEqual(JellyfinClient.upNext(in: halfway)?.id, "c")
        let skipped = [ep("a", 1, 1), ep("b", 1, 2, played: true), ep("c", 1, 3, played: true)]
        XCTAssertEqual(JellyfinClient.upNext(in: skipped)?.id, "a", "after the last seen, back to the first not seen")
        XCTAssertNil(JellyfinClient.upNext(in: []))
    }

    func testSeriesListAndResume() async throws {
        let transport = MockTransport { _ in (200, json(#"{"Items":[],"TotalRecordCount":0}"#)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        _ = try await client.series(userId: "u1", sort: .added, descending: true, search: "sci", filter: .toWatch)
        let list = transport.requests[0]
        XCTAssertEqual(query(list, "IncludeItemTypes"), "Series")
        XCTAssertEqual(query(list, "SortBy"), "DateLastContentAdded,SortName")
        XCTAssertEqual(query(list, "IsPlayed"), "false")
        XCTAssertEqual(query(list, "SearchTerm"), "sci")
        _ = try await client.resumeItems(userId: "u1")
        XCTAssertEqual(query(transport.requests[1], "IncludeItemTypes"), "Movie,Episode")
    }

    func testSetWatched() async throws {
        let transport = MockTransport { _ in (200, json(#"{"Played":true,"PlaybackPositionTicks":0}"#)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        let data = try await client.setWatched(userId: "u1", itemId: "e1", true)
        XCTAssertEqual(data.played, true)
        XCTAssertEqual(transport.requests[0].httpMethod, "POST")
        XCTAssertEqual(transport.requests[0].url?.path, "/Users/u1/PlayedItems/e1")
        _ = try await client.setWatched(userId: "u1", itemId: "e1", false)
        XCTAssertEqual(transport.requests[1].httpMethod, "DELETE")
    }

    func testImages() throws {
        let ep = Movie(id: "e1", name: "Ep", imageTags: ["Primary": "still"], type: "Episode", seriesId: "s1",
                       seriesPrimaryImageTag: "pt", parentBackdropItemId: "s1", parentBackdropImageTags: ["bd"])
        let poster = try XCTUnwrap(JellyfinURLs.seriesPoster(session: testSession, item: ep, maxWidth: 400))
        XCTAssertEqual(poster.path, "/Items/s1/Images/Primary")
        let wide = try XCTUnwrap(JellyfinURLs.wide(session: testSession, item: ep, maxWidth: 1600))
        XCTAssertEqual(wide.path, "/Items/s1/Images/Backdrop/0")
        XCTAssertEqual(JellyfinURLs.still(session: testSession, episode: ep, maxWidth: 400)?.path, "/Items/e1/Images/Primary")
    }

    // MARK: - Sala-server

    let server = URL(string: "http://nas.local:8585")!

    func testSearchAllKeepsFilmsAndSeriesApart() async throws {
        let transport = MockTransport { _ in
            (200, json(#"{"results":[{"kind":"movie","tmdbId":95396,"title":"Un film","inLibrary":false},"#
                       + #"{"kind":"tv","tmdbId":95396,"title":"Scissione","year":2022}]}"#))
        }
        let client = SalaServerClient(baseURL: server, token: "t", transport: transport)
        let results = try await client.searchAll("sci")
        XCTAssertEqual(results.map(\.isSeries), [false, true])
        XCTAssertNotEqual(results[0].id, results[1].id)
        XCTAssertEqual(query(transport.requests[0], "kind"), "all")
        // Older servers send no kind: a film.
        let old = try JSONDecoder().decode(CatalogMovie.self, from: json(#"{"tmdbId":1,"title":"Matrix"}"#))
        XCTAssertFalse(old.isSeries)
    }

    func testSeriesPageAndSeasonStates() async throws {
        let body = #"{"kind":"tv","tmdbId":95396,"title":"Scissione","originalTitle":"Severance","year":2022,"overview":"","#
            + #""posterUrl":null,"backdropUrl":null,"genres":["Dramma"],"inProduction":true,"seriesEnabled":true,"#
            + #""inLibrary":{"jellyfinId":"s1","name":"Scissione","year":2022},"seasons":["#
            + #"{"season":0,"name":"Speciali","episodeCount":2,"airDate":"2022-01-01","posterUrl":null,"inLibrary":0,"aired":true,"request":null},"#
            + #"{"season":1,"name":"Stagione 1","episodeCount":9,"airDate":"2022-02-18","posterUrl":null,"inLibrary":9,"aired":true,"request":null},"#
            + #"{"season":2,"name":"Stagione 2","episodeCount":10,"airDate":"2025-01-17","posterUrl":null,"inLibrary":7,"aired":true,"request":null},"#
            + #"{"season":3,"name":"Stagione 3","episodeCount":10,"airDate":"2026-03-01","posterUrl":null,"inLibrary":0,"aired":true,"request":{"id":4,"state":"downloading","progress":0.4}},"#
            + #"{"season":4,"name":"Stagione 4","episodeCount":0,"airDate":null,"posterUrl":null,"inLibrary":0,"aired":false,"request":null}]}"#
        let transport = MockTransport { _ in (200, json(body)) }
        let client = SalaServerClient(baseURL: server, token: "t", transport: transport)
        let show = try await client.series(tmdbId: 95396)
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/series/95396")
        XCTAssertEqual(show.orderedSeasons.map(\.season), [1, 2, 3, 4, 0])
        XCTAssertEqual(show.orderedSeasons.map(\.stateText),
                       ["Ce l'hai", "Ti mancano 3 episodi", "In arrivo", "Non ancora uscita", "2 episodi"])
        XCTAssertEqual(show.orderedSeasons.map(\.canAsk), [false, true, false, false, true])
        XCTAssertEqual(show.inLibrary?.jellyfinId, "s1")
    }

    func testSeasonPage() async throws {
        let body = #"{"tmdbId":95396,"title":"Scissione","season":2,"request":null,"episodes":["#
            + #"{"episode":1,"title":"A","airDate":"2025-01-17","overview":"","stillUrl":null,"runtimeMinutes":50,"state":"inLibrary"},"#
            + #"{"episode":2,"title":"B","airDate":"2025-01-24","overview":"","stillUrl":null,"runtimeMinutes":50,"state":"missing"},"#
            + #"{"episode":3,"title":"C","airDate":null,"overview":"","stillUrl":null,"runtimeMinutes":null,"state":"notAired"}]}"#
        let transport = MockTransport { _ in (200, json(body)) }
        let client = SalaServerClient(baseURL: server, token: "t", transport: transport)
        let season = try await client.season(tmdbId: 95396, season: 2)
        XCTAssertEqual(transport.requests[0].url?.path, "/api/v1/series/95396/seasons/2")
        XCTAssertEqual(season.missing, [2])
        XCTAssertEqual(season.episodes.map(\.stateText), ["Ce l'hai", "Da aggiungere", "Non ancora uscito"])
    }

    func testRequestSeasonAndItsWords() async throws {
        let request = #"{"id":7,"tmdbId":95396,"title":"Scissione","year":2022,"posterUrl":null,"state":"downloading","group":"coming","#
            + #""message":null,"progress":0.5,"kind":"season","season":2,"label":"Stagione 2","episodeCount":10,"episodesReady":4,"#
            + #""episodesMissing":0,"canRetry":false}"#
        let body = #"{"created":true,"request":\#(request),"requests":[\#(request)]}"#
        let transport = MockTransport { _ in (200, json(body)) }
        let client = SalaServerClient(baseURL: server, token: "t", transport: transport)
        let made = try await client.requestSeries(tmdbId: 95396, season: 2, episodes: [5, 6])
        XCTAssertEqual(made.count, 1)
        let sent = try XCTUnwrap(transport.requests[0].httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(sent["kind"] as? String, "tv")
        XCTAssertEqual(sent["season"] as? Int, 2)
        XCTAssertEqual(sent["episodes"] as? [Int], [5, 6])
        let r = made[0]
        XCTAssertTrue(r.isSeason)
        XCTAssertEqual(r.name, "Scissione · Stagione 2")
        XCTAssertEqual(r.episodesText, "4 di 10 episodi pronti")

        let over = try JSONDecoder().decode(DownloadRequest.self, from: json(request
            .replacingOccurrences(of: #""state":"downloading""#, with: #""state":"ready""#)
            .replacingOccurrences(of: #""episodesMissing":0"#, with: #""episodesMissing":2"#)))
        XCTAssertEqual(over.episodesText, "Mancano 2 episodi: nessuno li condivide adesso")
        // A film from an older server.
        let film = try JSONDecoder().decode(DownloadRequest.self, from: json(
            #"{"id":1,"tmdbId":603,"title":"Matrix","state":"queued","group":"coming","progress":0}"#))
        XCTAssertFalse(film.isSeason)
        XCTAssertEqual(film.name, "Matrix")
        XCTAssertNil(film.episodesText)
    }
}
