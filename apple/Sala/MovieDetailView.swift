import SalaKit
import SwiftUI

struct MovieDetailView: View {
    @Environment(AppModel.self) private var model
    @State var movie: Movie
    @State private var error: String?
    @State private var playing: PlaybackRequest?
    /// True until the full film (files, tracks) has arrived from Jellyfin.
    @State private var loadingDetails = true

    init(movie: Movie) {
        _movie = State(initialValue: movie)
    }

    private var source: MediaSource? { movie.mediaSources?.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                StretchyHeader(height: 560) {
                    BackdropImage(url: model.backdropURL(movie), title: movie.title, fallback: model.posterURL(movie, width: 800))
                        .overlay {
                            LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0),
                                                   .init(color: .clear, location: 0.2),
                                                   .init(color: .clear, location: 0.4),
                                                   .init(color: .black, location: 1)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                }
                .overlay(alignment: .bottomLeading) { header }

                VStack(alignment: .leading, spacing: 28) {
                    if let overview = movie.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.title3)
                            .lineSpacing(3)
                            .frame(maxWidth: 680, alignment: .leading)
                    }
                    if let source { FileInfo(source: source) }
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
                HStack(spacing: 12) {
                    Label(error, systemImage: "wifi.exclamationmark").foregroundStyle(.orange)
                    Button("Riprova") { Task { await reload() } }
                        .buttonStyle(.bordered)
                        .tint(.white)
                }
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
                Group {
                    if source == nil, loadingDetails {
                        HStack(spacing: 10) {
                            ProgressView().tint(.black)
                            Text(movie.canResume ? "Riprendi" : "Guarda")
                        }
                    } else {
                        Label(movie.canResume ? "Riprendi" : "Guarda", systemImage: "play.fill")
                    }
                }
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
        }
        .disabled(source == nil && !loadingDetails)
    }

    private func play(from seconds: Double) {
        if source == nil, loadingDetails { return }
        guard let source, let session = model.session else {
            error = "Questo film non ha un file da riprodurre."
            return
        }
        playing = PlaybackRequest(movie: movie, source: source, session: session, deviceId: model.identity.deviceId,
                                  startSeconds: seconds, quality: model.quality)
    }

    private func playbackEnded() {
        // Give Jellyfin a moment to save the position before reading it back.
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            await reload()
            model.libraryVersion += 1
        }
    }

    /// Tries twice before showing an error: on a slow connection the first answer often just arrives late.
    private func reload() async {
        guard let client = model.client, let session = model.session else { return }
        loadingDetails = true
        error = nil
        defer { loadingDetails = false }
        for attempt in 0..<2 {
            do {
                movie = try await client.movie(userId: session.userId, id: movie.id)
                error = nil
                return
            } catch is CancellationError {
                return
            } catch {
                if attempt == 1 { self.error = model.message(for: error) }
                try? await Task.sleep(for: .seconds(1))
            }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Audio, sottotitoli e file").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                if let video = source.video {
                    row("Video", [resolution(video), video.codec?.uppercased(), video.videoRangeType].compactMap { $0 }.joined(separator: " · "))
                }
                row("Audio", source.audio.map { $0.displayTitle ?? $0.codec ?? "?" }.joined(separator: "\n"))
                if !source.subtitles.isEmpty {
                    row("Sottotitoli", source.subtitles.map { ($0.displayTitle ?? $0.language ?? "?") + ($0.isExternal == true ? " (file a parte)" : "") }.joined(separator: "\n"))
                }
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
