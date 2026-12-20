import SalaKit
import UIKit

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let movie: Movie
    let source: MediaSource
    let url: URL
    let startSeconds: Double
    /// Subtitles kept by Jellyfin in separate files: VLC loads them next to the video.
    let externalSubtitles: [URL]
}

/// Tells Jellyfin where the person is, so "continua a guardare" matches on every device.
final class PlaybackReporter: @unchecked Sendable {
    private let client: JellyfinClient
    private let itemId: String
    private let sourceId: String
    private let playSessionId = UUID().uuidString

    init(client: JellyfinClient, request: PlaybackRequest) {
        self.client = client
        self.itemId = request.movie.id
        self.sourceId = request.source.id
    }

    func start(seconds: Double) {
        let (client, itemId, sourceId, sessionId) = (client, itemId, sourceId, playSessionId)
        Task { try? await client.reportStart(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: seconds, method: "DirectPlay") }
    }

    func progress(seconds: Double, paused: Bool) {
        guard seconds.isFinite else { return }
        let (client, itemId, sourceId, sessionId) = (client, itemId, sourceId, playSessionId)
        Task { try? await client.reportProgress(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: seconds, isPaused: paused, method: "DirectPlay") }
    }

    func stop(seconds: Double) {
        let position = seconds.isFinite ? seconds : 0
        let (client, itemId, sourceId, sessionId) = (client, itemId, sourceId, playSessionId)
        Task { try? await client.reportStopped(itemId: itemId, mediaSourceId: sourceId, playSessionId: sessionId, seconds: position) }
    }
}
