import XCTest
@testable import SalaKit

final class PlayerChoiceTests: XCTestCase {
    func source(_ container: String, video: String, audio: [String], subs: [String] = []) -> MediaSource {
        var streams = [MediaStream(index: 0, type: "Video", codec: video)]
        for (i, a) in audio.enumerated() { streams.append(MediaStream(index: 1 + i, type: "Audio", codec: a)) }
        for (i, s) in subs.enumerated() { streams.append(MediaStream(index: 10 + i, type: "Subtitle", codec: s)) }
        return MediaSource(id: "s", container: container, mediaStreams: streams)
    }

    func testMP4WithAACGoesToSystem() {
        XCTAssertEqual(PlayerChoice.decide(source("mov,mp4,m4a", video: "h264", audio: ["aac"])).kind, .system)
    }

    func testMKVGoesToVLC() {
        let decision = PlayerChoice.decide(source("mkv", video: "hevc", audio: ["eac3"]))
        XCTAssertEqual(decision.kind, .vlc)
        XCTAssertEqual(decision.reasons, ["Il file è MKV"])
    }

    func testDTSOnlyGoesToVLC() {
        XCTAssertEqual(PlayerChoice.decide(source("mp4", video: "hevc", audio: ["dts"])).kind, .vlc)
        XCTAssertEqual(PlayerChoice.decide(source("mp4", video: "hevc", audio: ["dts", "ac3"])).kind, .system)
    }

    func testGraphicSubtitlesGoToVLC() {
        XCTAssertEqual(PlayerChoice.decide(source("mp4", video: "h264", audio: ["aac"], subs: ["PGSSUB"])).kind, .vlc)
    }

    func testPreferenceWins() {
        XCTAssertEqual(PlayerChoice.decide(source("mkv", video: "h264", audio: ["aac"]), preference: .system).kind, .system)
        XCTAssertEqual(PlayerChoice.decide(source("mp4", video: "h264", audio: ["aac"]), preference: .vlc).kind, .vlc)
    }

    func testFormat() {
        XCTAssertEqual(Format.duration(6300), "1 h 45 min")
        XCTAssertEqual(Format.duration(600), "10 min")
        XCTAssertEqual(Format.clock(3725), "1:02:05")
        XCTAssertEqual(Format.clock(65), "1:05")
    }
}
