import SalaKit
import UIKit

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let movie: Movie
    let source: MediaSource
    let session: JellyfinSession
    let deviceId: String
    let startSeconds: Double
    let quality: StreamQuality
    /// The folder of a downloaded film: everything is read from there.
    var folder: URL? = nil
    var fileName = ""
    var isLocal: Bool { folder != nil }
    /// One id for the whole viewing: Jellyfin ties the conversion and the "continua a guardare" reports to it.
    let playSessionId = UUID().uuidString

    func url(quality: StreamQuality, audioStreamIndex: Int?) -> URL {
        if let folder { return folder.appending(path: fileName) }
        if quality.isConverted {
            return JellyfinURLs.converted(session: session, deviceId: deviceId, itemId: movie.id, mediaSourceId: source.id,
                                          playSessionId: playSessionId, quality: quality, audioStreamIndex: audioStreamIndex)
        }
        return JellyfinURLs.directStream(session: session, deviceId: deviceId, itemId: movie.id,
                                         mediaSourceId: source.id, container: source.container)
    }

    /// Subtitle files VLC loads beside the video. With the original file VLC already reads the subtitles inside it,
    /// so only the separate ones are added; a converted stream carries none, so every text subtitle comes this way.
    func subtitleFiles(quality: StreamQuality) -> [MediaStream] {
        if let folder {
            return source.externalSubtitles.filter { FileManager.default.fileExists(atPath: folder.appending(path: SavedFilm.subtitleName($0)).path) }
        }
        return quality.isConverted ? (source.embeddedSubtitles + source.externalSubtitles).filter(\.isTextSubtitle) : source.externalSubtitles
    }

    func subtitleURL(_ stream: MediaStream) -> URL {
        if let folder { return folder.appending(path: SavedFilm.subtitleName(stream)) }
        return JellyfinURLs.externalSubtitle(session: session, itemId: movie.id, mediaSourceId: source.id, stream: stream)
    }
}

/// Tells Jellyfin where the person is, so "continua a guardare" matches on every device.
final class PlaybackReporter: @unchecked Sendable {
    private let client: JellyfinClient
    private let itemId: String
    private let sourceId: String
    private let playSessionId: String
    private let deviceId: String
    /// "DirectPlay" for the original file, "Transcode" while Jellyfin converts it.
    var method = "DirectPlay"

    init(client: JellyfinClient, request: PlaybackRequest) {
        self.client = client
        self.itemId = request.movie.id
        self.sourceId = request.source.id
        self.playSessionId = request.playSessionId
        self.deviceId = request.deviceId
    }

    /// Frees the NAS from a conversion nobody is watching any more.
    func stopConversion() {
        let (client, deviceId, sessionId) = (client, deviceId, playSessionId)
        Task { try? await client.stopConversion(deviceId: deviceId, playSessionId: sessionId) }
    }

    func start(seconds: Double) {
        let (client, itemId, sourceId, sessionId, method) = (client, itemId, sourceId, playSessionId, method)
        Task { try? await client.reportStart(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: seconds, method: method) }
    }

    func progress(seconds: Double, paused: Bool) {
        guard seconds.isFinite else { return }
        let id = itemId
        Task { @MainActor in Downloads.shared.watched(id, to: seconds) }
        let (client, itemId, sourceId, sessionId, method) = (client, itemId, sourceId, playSessionId, method)
        Task { try? await client.reportProgress(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: seconds, isPaused: paused, method: method) }
    }

    func stop(seconds: Double) {
        if seconds > 0 { let id = itemId; Task { @MainActor in Downloads.shared.watched(id, to: seconds) } }
        let position = seconds.isFinite ? seconds : 0
        let (client, itemId, sourceId, sessionId) = (client, itemId, sourceId, playSessionId)
        Task { try? await client.reportStopped(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: position) }
    }
}
