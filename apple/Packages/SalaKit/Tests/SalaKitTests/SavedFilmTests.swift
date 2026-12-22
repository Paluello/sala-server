import XCTest
@testable import SalaKit

final class SavedFilmTests: XCTestCase {
    let source = MediaSource(id: "s1", container: "mkv", size: 20_000_000_000, bitrate: 25_000_000, mediaStreams: [
        MediaStream(index: 0, type: "Video", codec: "hevc", width: 3840),
        MediaStream(index: 1, type: "Audio", codec: "eac3", language: "ita", channels: 6),
        MediaStream(index: 2, type: "Audio", codec: "eac3", language: "eng", channels: 6),
        MediaStream(index: 3, type: "Subtitle", codec: "subrip", language: "ita"),
        MediaStream(index: 4, type: "Subtitle", codec: "PGSSUB", language: "eng"),
    ])
    func film(_ quality: StreamQuality = .original) -> SavedFilm {
        SavedFilm(movie: Movie(id: "m1", name: "X", runTimeTicks: 6000 * Ticks.perSecond), source: source, quality: quality)
    }

    func testOriginalKeepsTheFileAndConversionBecomesTs() {
        XCTAssertEqual(film().fileName, "film.mkv")
        XCTAssertEqual(film(.low).fileName, "film.ts")
        let url = JellyfinURLs.download(session: testSession, deviceId: "d", itemId: "m1", source: source, quality: .low, playSessionId: "p", audioStreamIndex: 1)
        XCTAssertEqual(url.path, "/Videos/m1/stream.ts")
        XCTAssertTrue(url.query!.contains("VideoBitrate=3000000"))
        let original = JellyfinURLs.download(session: testSession, deviceId: "d", itemId: "m1", source: source, quality: .original, playSessionId: "p", audioStreamIndex: 1)
        XCTAssertEqual(original.path, "/Videos/m1/stream.mkv")
        XCTAssertTrue(original.query!.contains("static=true"))
    }

    func testRoomNeeded() {
        XCTAssertEqual(source.expectedBytes(quality: .original, seconds: 6000), 20_000_000_000)
        XCTAssertEqual(source.expectedBytes(quality: .low, seconds: 6000), Int64(3_384_000 / 8 * 6000))
    }

    func testConvertedCopyHasOneAudioAndTextSubtitlesBeside() {
        let copy = source.converted(audio: 1)
        XCTAssertEqual(copy.audio.map(\.index), [1])
        XCTAssertEqual(copy.externalSubtitles.map(\.index), [3])
        XCTAssertTrue(copy.embeddedSubtitles.isEmpty)
    }

    func testTheLighterCopyIsReadAsATransportStream() {
        XCTAssertTrue(source.converted(audio: 1).isTransportStream)
        XCTAssertTrue(MediaSource(id: "s", container: "mpegts", mediaStreams: nil).isTransportStream)
        XCTAssertFalse(source.isTransportStream)
        XCTAssertFalse(MediaSource(id: "s", container: nil, mediaStreams: nil).isTransportStream)
    }

    func testASavedEpisodeStaysInItsSeries() {
        let episode = Movie(id: "e1", name: "Uno", runTimeTicks: 3000 * Ticks.perSecond, type: "Episode", seriesId: "s1",
                            seriesName: "Serie", seasonId: "t1", parentIndexNumber: 1, indexNumber: 4)
        let now = SavedFilm(movie: episode, source: source, quality: .low).movieNow
        XCTAssertTrue(now.isEpisode)
        XCTAssertEqual(now.seriesId, "s1")
        XCTAssertEqual(now.episodeCode, "S1 E4")
        XCTAssertEqual(now.mediaSources?.count, 1)
    }

    func testPositionSurvivesTheDiskAndMarksTheEnd() throws {
        var saved = film()
        saved.position = 1200
        saved.watchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let back = try JSONDecoder().decode(SavedFilm.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back.movieNow.resumeSeconds, 1200)
        XCTAssertTrue(back.movieNow.canResume)
        saved.position = 5900
        XCTAssertEqual(saved.movieNow.userData?.played, true)
        XCTAssertFalse(saved.movieNow.canResume)
    }

    func testTheLatestPlaceWins() {
        var saved = film()
        saved.watchedAt = JellyfinDate.parse("2026-12-20T10:00:00Z")
        XCTAssertTrue(saved.serverIsNewer(UserData(lastPlayedDate: "2026-12-21T10:00:00.1234567Z")))
        XCTAssertFalse(saved.serverIsNewer(UserData(lastPlayedDate: "2026-12-19T10:00:00Z")))
        XCTAssertFalse(saved.serverIsNewer(nil))
    }
}
