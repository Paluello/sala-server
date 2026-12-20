import SalaKit
import SwiftUI

struct MovieDetailView: View {
    @Environment(AppModel.self) private var model
    @State var movie: Movie
    @State private var error: String?
    @State private var playing: PlaybackRequest?

    init(movie: Movie) {
        _movie = State(initialValue: movie)
    }

    private var source: MediaSource? { movie.mediaSources?.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                BackdropImage(url: model.backdropURL(movie), title: movie.title)
                    .frame(height: 560)
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                               .init(color: .clear, location: 0.2),
                                               .init(color: .clear, location: 0.4),
                                               .init(color: .black, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .overlay(alignment: .bottomLeading) { header }

                VStack(alignment: .leading, spacing: 28) {
                    if let overview = movie.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.title3)
                            .lineSpacing(3)
                            .frame(maxWidth: 680, alignment: .leading)
                    }
                    if let source { FileInfo(source: source, preference: model.playerPreference) }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle("")
        .task { await reload() }
        .fullScreenCover(item: $playing, onDismiss: playbackEnded) { request in
            if let client = model.client { VLCPlayerScreen(request: request, client: client) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(movie.title)
                .font(.system(size: 50, weight: .bold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            HStack(spacing: 10) {
                Text(facts).foregroundStyle(Theme.secondaryText)
                if let rating = movie.officialRating { Badge(text: rating) }
                if let video = source?.video, let width = video.width, width >= 3200 { Badge(text: "4K") }
                if let range = source?.video?.videoRangeType, range != "SDR" { Badge(text: range) }
            }
            .font(.callout)
            if movie.canResume {
                HStack(spacing: 12) {
                    ProgressBar(value: movie.progress).frame(width: 220)
                    Text(Format.remaining(movie)).font(.callout).foregroundStyle(Theme.secondaryText)
                }
            }
            actions.padding(.top, 6)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(.horizontal, Theme.margin)
        .padding(.bottom, 24)
    }

    private var facts: String {
        var parts: [String] = []
        if let year = movie.productionYear { parts.append(String(year)) }
        if movie.durationSeconds > 0 { parts.append(Format.duration(movie.durationSeconds)) }
        if let genres = movie.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 12) {
            Button { play(from: movie.canResume ? movie.resumeSeconds : 0) } label: {
                Label(movie.canResume ? "Riprendi" : "Guarda", systemImage: "play.fill")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .foregroundStyle(.black)
            if movie.canResume {
                Button { play(from: 0) } label: {
                    Label("Dall'inizio", systemImage: "arrow.counterclockwise")
                        .font(.headline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .fixedSize()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(.white)
            }
            Menu {
                ForEach(PlayerKind.allCases, id: \.self) { kind in
                    Button("Guarda con \(kind.label)") { play(from: movie.canResume ? movie.resumeSeconds : 0, force: kind) }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .frame(width: 22, height: 22)
                    .padding(12)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .tint(.white)
            .accessibilityLabel("Scegli il player")
        }
        .disabled(source == nil)
    }

    private func play(from seconds: Double, force: PlayerKind? = nil) {
        guard let source, let session = model.session else {
            error = "Questo film non ha un file da riprodurre."
            return
        }
        let kind = force ?? PlayerChoice.decide(source, preference: model.playerPreference).kind
        let url = JellyfinURLs.directStream(session: session, deviceId: model.identity.deviceId, itemId: movie.id,
                                            mediaSourceId: source.id, container: source.container)
        let request = PlaybackRequest(movie: movie, source: source, url: url, kind: kind, startSeconds: seconds)
        switch kind {
        case .vlc:
            playing = request
        case .system:
            guard let client = model.client else { return }
            SystemPlayer.present(request, client: client, onClose: playbackEnded)
        }
    }

    private func playbackEnded() {
        // Give Jellyfin a moment to save the position before reading it back.
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            await reload()
            model.libraryVersion += 1
        }
    }

    private func reload() async {
        guard let client = model.client, let session = model.session else { return }
        do {
            movie = try await client.movie(userId: session.userId, id: movie.id)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.5), lineWidth: 1))
            .foregroundStyle(.white.opacity(0.85))
    }
}

struct FileInfo: View {
    let source: MediaSource
    let preference: PlayerPreference

    var body: some View {
        let decision = PlayerChoice.decide(source, preference: preference)
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio, sottotitoli e file").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                if let video = source.video {
                    row("Video", [resolution(video), video.codec?.uppercased(), video.videoRangeType].compactMap { $0 }.joined(separator: " · "))
                }
                row("Audio", source.audio.map { $0.displayTitle ?? $0.codec ?? "?" }.joined(separator: "\n"))
                if !source.subtitles.isEmpty {
                    row("Sottotitoli", source.subtitles.map { $0.displayTitle ?? $0.language ?? "?" }.joined(separator: "\n"))
                }
                row("Player", decision.kind.label + (decision.reasons.isEmpty ? "" : " (\(decision.reasons.joined(separator: ", ")))"))
            }
            .font(.callout)
        }
        .padding(18)
        .frame(maxWidth: 720, alignment: .leading)
        .background(Theme.panel, in: .rect(cornerRadius: 12))
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(title).foregroundStyle(Theme.secondaryText)
            Text(value.isEmpty ? "-" : value)
        }
    }

    private func resolution(_ video: MediaStream) -> String? {
        guard let width = video.width else { return nil }
        switch width {
        case 3200...: return "4K"
        case 1800...: return "1080p"
        case 1200...: return "720p"
        default: return "\(width)×\(video.height ?? 0)"
        }
    }
}
