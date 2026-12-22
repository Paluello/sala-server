import XCTest
@testable import SalaKit

final class LibraryTests: XCTestCase {
    let movieJSON = #"""
    {"Id":"m1","Name":"Il sorpasso","ProductionYear":1962,"RunTimeTicks":63000000000,
     "ImageTags":{"Primary":"abc"},"BackdropImageTags":["def"],
     "UserData":{"PlaybackPositionTicks":12000000000,"Played":false},
     "DateCreated":"2026-12-09T10:20:30.1234567Z",
     "MediaSources":[{"Id":"src1","Container":"mkv","MediaStreams":[
        {"Index":0,"Type":"Video","Codec":"hevc","Width":3840,"Height":2160},
        {"Index":1,"Type":"Audio","Codec":"dts","Language":"ita"},
        {"Index":2,"Type":"Subtitle","Codec":"PGSSUB","Language":"eng"}]}]}
    """#

    func testResumeAndAllMoviesQueries() async throws {
        let body = "{\"Items\":[\(movieJSON)],\"TotalRecordCount\":1}"
        let transport = MockTransport { _ in (200, json(body)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)

        let resume = try await client.resumeMovies(userId: "u1")
        XCTAssertEqual(resume.first?.title, "Il sorpasso")
        XCTAssertEqual(transport.requests[0].url?.path, "/Users/u1/Items/Resume")

        let page = try await client.movies(userId: "u1", sort: .added, descending: true, search: "sorp")
        XCTAssertEqual(page.totalRecordCount, 1)
        let request = transport.requests[1]
        XCTAssertEqual(query(request, "SortBy"), "DateCreated")
        XCTAssertEqual(query(request, "SortOrder"), "Descending")
        XCTAssertEqual(query(request, "SearchTerm"), "sorp")
        XCTAssertEqual(query(request, "IncludeItemTypes"), "Movie")
    }

    func testLatestIsPlainArray() async throws {
        let body = "[\(movieJSON)]"
        let transport = MockTransport { _ in (200, json(body)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        let latest = try await client.latestMovies(userId: "u1")
        XCTAssertEqual(latest.count, 1)
    }

    func testMovieResumeAndStreams() async throws {
        let body = movieJSON
        let transport = MockTransport { _ in (200, json(body)) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        let movie = try await client.movie(userId: "u1", id: "m1")
        XCTAssertEqual(movie.durationSeconds, 6300)
        XCTAssertEqual(movie.resumeSeconds, 1200)
        XCTAssertTrue(movie.canResume)
        XCTAssertEqual(movie.progress, 1200.0 / 6300.0, accuracy: 0.0001)
        let source = try XCTUnwrap(movie.mediaSources?.first)
        XCTAssertEqual(source.audio.first?.language, "ita")
        XCTAssertTrue(source.subtitles.first?.isGraphicSubtitle ?? false)
    }

    func testFiltersAndGenres() async throws {
        let transport = MockTransport { request in
            (200, json(request.url!.path == "/Genres" ? #"{"Items":[{"Name":"Dramma","Id":"g1"},{"Name":"Thriller","Id":"g2"}]}"# : #"{"Items":[],"TotalRecordCount":0}"#))
        }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        _ = try await client.movies(userId: "u1", genre: "Dramma", onlyResumable: true, only4K: true)
        let request = transport.requests[0]
        XCTAssertEqual(query(request, "Genres"), "Dramma")
        XCTAssertEqual(query(request, "Filters"), "IsResumable")
        XCTAssertEqual(query(request, "Is4K"), "true")
        let genres = try await client.genres(userId: "u1")
        XCTAssertEqual(genres, ["Dramma", "Thriller"])
    }

    func testRemainingAgreesWithTheNumber() {
        func left(_ minutes: Int64) -> String {
            Format.remaining(Movie(id: "m", name: "X", runTimeTicks: (minutes + 10) * 60 * Ticks.perSecond,
                                   userData: UserData(playbackPositionTicks: 600 * Ticks.perSecond)))
        }
        XCTAssertEqual(left(1), "Manca 1 min")
        XCTAssertEqual(left(40), "Mancano 40 min")
        XCTAssertEqual(left(60), "Manca 1 h")
        XCTAssertEqual(left(65), "Manca 1 h 5 min")
        XCTAssertEqual(left(125), "Mancano 2 h 5 min")
    }

    func testTracksReadLikeWords() {
        let tracks = [
            MediaStream(index: 1, type: "Audio", codec: "eac3", language: "ita", displayTitle: "Italiano - EAC3 5.1", channels: 6),
            MediaStream(index: 2, type: "Audio", codec: "ac3", language: "eng", displayTitle: "English - AC3 - Stereo", channels: 2),
            MediaStream(index: 3, type: "Audio", codec: "aac", language: "eng", displayTitle: "Commento del regista", channels: 2),
            MediaStream(index: 4, type: "Audio", codec: "aac"),
        ]
        XCTAssertEqual(MediaStream.names(tracks), ["Italiano 5.1", "English - AC3 - Stereo", "Commento del regista", "AAC"])
        let source = MediaSource(id: "s", container: "mkv", mediaStreams: [MediaStream(index: 0, type: "Video", codec: "hevc", width: 3840, videoRangeType: "HDR10")])
        XCTAssertEqual(source.picture, "4K, HDR")
    }

    func testReportProgressBody() async throws {
        let transport = MockTransport { _ in (204, Data()) }
        let client = JellyfinClient(session: testSession, identity: testIdentity, transport: transport)
        try await client.reportProgress(itemId: "m1", mediaSourceId: "src1", playSessionId: "p", seconds: 61.5, isPaused: true, method: "DirectPlay")
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/Sessions/Playing/Progress")
        let body = try XCTUnwrap(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertEqual(body["PositionTicks"] as? Int64, 615_000_000)
        XCTAssertEqual(body["IsPaused"] as? Bool, true)
    }

    func testURLs() {
        let movie = Movie(id: "m1", name: "X", imageTags: ["Primary": "abc"], backdropImageTags: ["def"])
        let poster = JellyfinURLs.poster(session: testSession, movie: movie, maxWidth: 400)
        XCTAssertEqual(poster?.path, "/Items/m1/Images/Primary")
        let stream = JellyfinURLs.directStream(session: testSession, deviceId: "dev-1", itemId: "m1", mediaSourceId: "src1", container: "mkv")
        XCTAssertEqual(stream.path, "/Videos/m1/stream.mkv")
        XCTAssertEqual(URLComponents(url: stream, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "static" }?.value, "true")
        XCTAssertNil(JellyfinURLs.poster(session: testSession, movie: Movie(id: "m2", name: "Y"), maxWidth: 400))
    }

    func testExternalSubtitlesGetTheirOwnURL() {
        let source = MediaSource(id: "src1", container: "mkv", mediaStreams: [
            MediaStream(index: 0, type: "Video", codec: "hevc"),
            MediaStream(index: 1, type: "Audio", codec: "eac3"),
            MediaStream(index: 3, type: "Subtitle", codec: "subrip", language: "ita", isExternal: false),
            MediaStream(index: 2, type: "Subtitle", codec: "subrip", language: "eng", isExternal: false),
            MediaStream(index: 4, type: "Subtitle", codec: "ass", language: "ita", isExternal: true),
        ])
        XCTAssertEqual(source.embeddedSubtitles.map(\.index), [2, 3])
        XCTAssertEqual(source.externalSubtitles.map(\.index), [4])
        let url = JellyfinURLs.externalSubtitle(session: testSession, itemId: "m1", mediaSourceId: "src1", stream: source.externalSubtitles[0])
        XCTAssertEqual(url.path, "/Videos/m1/src1/Subtitles/4/0/Stream.ass")
        let srt = JellyfinURLs.externalSubtitle(session: testSession, itemId: "m1", mediaSourceId: "src1", stream: source.subtitles[0])
        XCTAssertTrue(srt.path.hasSuffix("Stream.srt"))
        XCTAssertNotNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "api_key" })
    }

    func testConvertedStreamAsksJellyfinForTheQuality() {
        let url = JellyfinURLs.converted(session: testSession, deviceId: "dev-1", itemId: "m1", mediaSourceId: "src1",
                                         playSessionId: "ps1", quality: .low, audioStreamIndex: 2)
        XCTAssertEqual(url.path, "/Videos/m1/master.m3u8")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        XCTAssertEqual(value("VideoBitrate"), "3000000")
        XCTAssertEqual(value("MaxWidth"), "1280")
        XCTAssertEqual(value("AudioStreamIndex"), "2")
        XCTAssertEqual(value("PlaySessionId"), "ps1")
        XCTAssertEqual(value("SegmentContainer"), "ts")   // in mp4 a resumed film counts from zero
        XCTAssertFalse(StreamQuality.original.isConverted)
        XCTAssertTrue(StreamQuality.medium.isConverted)
    }

    func testOnlyTextSubtitlesCanBeServedAsFiles() {
        XCTAssertTrue(MediaStream(index: 1, type: "Subtitle", codec: "subrip").isTextSubtitle)
        XCTAssertFalse(MediaStream(index: 2, type: "Subtitle", codec: "PGSSUB").isTextSubtitle)
        XCTAssertFalse(MediaStream(index: 3, type: "Audio", codec: "aac").isTextSubtitle)
    }
}
