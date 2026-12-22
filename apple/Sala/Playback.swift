import Foundation
import SalaKit
#if canImport(UIKit)
import UIKit
#endif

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
    /// The film comes through the bridge: its quality was chosen for the connection of the moment.
    var isAway = false
    /// Said by the player for a moment when the film starts.
    var notice: String? = nil

    func url(quality: StreamQuality, audioStreamIndex: Int?, playSessionId: String) -> URL {
        if let file = Demo.file { return file }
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

    private var subtitleFolder: URL { FileManager.default.temporaryDirectory.appending(path: "sottotitoli-\(id.uuidString)") }

    /// Brings one subtitle file here. Jellyfin reads the whole film to extract one the first time: it can take minutes.
    func fetchSubtitle(_ stream: MediaStream) async -> URL? {
        let remote = subtitleURL(stream)
        if isLocal { return remote }
        do {
            let (file, response) = try await URLSession.shared.download(for: URLRequest(url: remote, timeoutInterval: 300))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            let place = subtitleFolder.appending(path: "\(stream.index).\(remote.pathExtension)")
            try FileManager.default.createDirectory(at: subtitleFolder, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.moveItem(at: file, to: place)
            return place
        } catch {
            return nil
        }
    }

    func dropSubtitles() { try? FileManager.default.removeItem(at: subtitleFolder) }
}

/// Tells Jellyfin where the person is, so "continua a guardare" matches on every device.
final class PlaybackReporter: @unchecked Sendable {
    private let client: JellyfinClient
    private let itemId: String
    private let sourceId: String
    /// One id for each stream: Jellyfin ties the conversion and the "continua a guardare" reports to it.
    private(set) var playSessionId = UUID().uuidString
    private let deviceId: String
    /// "DirectPlay" for the original file, "Transcode" while Jellyfin converts it.
    var method = "DirectPlay"

    init(client: JellyfinClient, request: PlaybackRequest) {
        self.client = client
        self.itemId = request.movie.id
        self.sourceId = request.source.id
        self.deviceId = request.deviceId
    }

    func newSession() { playSessionId = UUID().uuidString }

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
