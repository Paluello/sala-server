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
                    .frame(height: 340)
                    .overlay { LinearGradient(colors: [.clear, .black], startPoint: .center, endPoint: .bottom) }

                HStack(alignment: .top, spacing: 28) {
                    PosterImage(url: model.posterURL(movie, width: 500), title: movie.title)
                        .frame(width: 180)
                        .offset(y: -90)
                        .padding(.bottom, -90)
                        .shadow(radius: 20)

                    VStack(alignment: .leading, spacing: 14) {
                        Text(movie.title).font(.largeTitle.weight(.bold))
                        Text(facts).foregroundStyle(Theme.secondaryText)
                        actions
                        if let error {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.horizontal, 28)

                VStack(alignment: .leading, spacing: 24) {
                    if let overview = movie.overview, !overview.isEmpty {
                        Text(overview).font(.body).frame(maxWidth: 720, alignment: .leading)
                    }
                    if let source { FileInfo(source: source, preference: model.playerPreference) }
                }
                .padding(28)
            }
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbarTitleDisplayMode(.inline)
        .task { await reload() }
        .fullScreenCover(item: $playing, onDismiss: playbackEnded) { request in
            if let client = model.client { VLCPlayerScreen(request: request, client: client) }
        }
    }

    private var facts: String {
        var parts: [String] = []
        if let year = movie.productionYear { parts.append(String(year)) }
        if movie.durationSeconds > 0 { parts.append(Format.duration(movie.durationSeconds)) }
        if let rating = movie.officialRating { parts.append(rating) }
        if let genres = movie.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 12) {
            if movie.canResume {
                Button { play(from: movie.resumeSeconds) } label: {
                    Label("Riprendi da \(Format.clock(movie.resumeSeconds))", systemImage: "play.fill")
                        .fontWeight(.semibold).padding(.horizontal, 6).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
                Button { play(from: 0) } label: {
                    Label("Dall'inizio", systemImage: "backward.end.fill").padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
            } else {
                Button { play(from: 0) } label: {
                    Label("Guarda", systemImage: "play.fill")
                        .fontWeight(.semibold).padding(.horizontal, 12).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .foregroundStyle(.black)
            }
            Menu {
                ForEach(PlayerKind.allCases, id: \.self) { kind in
                    Button("Guarda con \(kind.label)") { play(from: movie.canResume ? movie.resumeSeconds : 0, force: kind) }
                }
            } label: {
                Image(systemName: "ellipsis").padding(.vertical, 10).padding(.horizontal, 4)
            }
            .buttonStyle(.bordered)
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

struct FileInfo: View {
    let source: MediaSource
    let preference: PlayerPreference

    var body: some View {
        let decision = PlayerChoice.decide(source, preference: preference)
        VStack(alignment: .leading, spacing: 10) {
            Text("File").font(.headline)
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
