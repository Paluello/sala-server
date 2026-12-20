import AVFoundation
import AVKit
import SalaKit
import UIKit

struct PlaybackRequest: Identifiable {
    let id = UUID()
    let movie: Movie
    let source: MediaSource
    let url: URL
    let kind: PlayerKind
    let startSeconds: Double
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

/// The system player, presented by UIKit so it keeps its own close button, PiP and AirPlay.
@MainActor
enum SystemPlayer {
    static func present(_ request: PlaybackRequest, client: JellyfinClient, onClose: @escaping () -> Void) {
        guard let top = topViewController() else { return }
        let item = AVPlayerItem(url: request.url)
        let title = AVMutableMetadataItem()
        title.identifier = .commonIdentifierTitle
        title.value = request.movie.title as NSString
        title.extendedLanguageTag = "und"
        item.externalMetadata = [title]

        let player = AVPlayer(playerItem: item)
        let controller = SalaAVPlayerViewController()
        controller.player = player
        controller.modalPresentationStyle = .fullScreen

        let reporter = PlaybackReporter(client: client, request: request)
        let observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 10, preferredTimescale: 1), queue: .main) { [weak player] time in
            reporter.progress(seconds: time.seconds, paused: (player?.rate ?? 0) == 0)
        }
        controller.onClose = { [weak player] in
            guard let player else { onClose(); return }
            player.removeTimeObserver(observer)
            reporter.stop(seconds: player.currentTime().seconds)
            player.pause()
            onClose()
        }

        if request.startSeconds > 0 {
            player.seek(to: CMTime(seconds: request.startSeconds, preferredTimescale: 600))
        }
        top.present(controller, animated: true) {
            player.play()
            reporter.start(seconds: request.startSeconds)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

final class SalaAVPlayerViewController: AVPlayerViewController {
    var onClose: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed {
            onClose?()
            onClose = nil
        }
    }
}
