import SalaKit
import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var resume: [Movie] = []
    @State private var latest: [Movie] = []
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                if let hero = resume.first ?? latest.first {
                    HeroView(movie: hero)
                } else if !loaded {
                    HomeSkeleton()
                }
                if !resume.isEmpty {
                    row("Continua a guardare") {
                        ForEach(resume) { movie in
                            NavigationLink(value: movie) { ResumeCard(movie: movie) }.buttonStyle(.plain)
                        }
                    }
                }
                if !latest.isEmpty {
                    row("Aggiunti di recente") {
                        ForEach(latest) { movie in
                            NavigationLink(value: movie) { PosterCell(movie: movie).frame(width: 156) }.buttonStyle(.plain)
                        }
                    }
                }
                if loaded, resume.isEmpty, latest.isEmpty, error == nil {
                    ContentUnavailableView("Nessun film", systemImage: "film",
                                           description: Text("La libreria film di Jellyfin è vuota."))
                        .padding(.top, 120)
                }
                if let error {
                    ErrorBox(message: error) { Task { await load() } }
                        .padding(.top, 120)
                }
            }
            .padding(.bottom, 40)
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await load() }
        .task(id: model.libraryVersion) { await load() }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.bold)).padding(.horizontal, Theme.margin)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) { content() }
                    .padding(.horizontal, Theme.margin)
            }
            .scrollClipDisabled()
        }
    }

    private func load() async {
        guard let client = model.client, let session = model.session else { return }
        do {
            async let r = client.resumeMovies(userId: session.userId)
            async let l = client.latestMovies(userId: session.userId)
            (resume, latest) = try await (r, l)
            error = nil
        } catch is CancellationError {
            // The tab was left halfway: the .task runs again when it comes back.
            return
        } catch {
            self.error = model.message(for: error)
        }
        loaded = true
    }
}

/// The film at the top of Home: the backdrop edge to edge, with the title and the play button on it.
struct HeroView: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        NavigationLink(value: movie) {
            StretchyHeader(height: 520) {
                BackdropImage(url: model.backdropURL(movie), title: movie.title, fallback: model.posterURL(movie, width: 800))
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0),
                                               .init(color: .clear, location: 0.25),
                                               .init(color: .clear, location: 0.45),
                                               .init(color: .black, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
            }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(movie.canResume ? "CONTINUA A GUARDARE" : "NUOVO NELLA LIBRERIA")
                            .font(.caption.weight(.semibold))
                            .tracking(1.2)
                            .foregroundStyle(Theme.accent)
                        Text(movie.title)
                            .font(.system(size: 46, weight: .bold))
                            .lineLimit(2)
                        Text(MovieFacts.line(movie))
                            .foregroundStyle(Theme.secondaryText)
                        if movie.canResume {
                            HStack(spacing: 12) {
                                ProgressBar(value: movie.progress).frame(width: 220)
                                Text(Format.remaining(movie)).font(.callout).foregroundStyle(Theme.secondaryText)
                            }
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, Theme.margin)
                    .padding(.bottom, 28)
                }
        }
        .buttonStyle(.plain)
    }
}

struct ResumeCard: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BackdropImage(url: model.backdropURL(movie, width: 640) ?? model.posterURL(movie), title: movie.title)
                .frame(width: 300, height: 169)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(alignment: .bottom) { ProgressBar(value: movie.progress).padding(10) }
            Text(movie.title).font(.headline).lineLimit(1)
            Text(Format.remaining(movie)).font(.subheadline).foregroundStyle(Theme.secondaryText)
        }
        .frame(width: 300, alignment: .leading)
    }
}

enum MovieFacts {
    static func line(_ movie: Movie) -> String {
        var parts: [String] = []
        if let year = movie.productionYear { parts.append(String(year)) }
        if movie.durationSeconds > 0 { parts.append(Format.duration(movie.durationSeconds)) }
        if let genres = movie.genres, !genres.isEmpty { parts.append(genres.prefix(2).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

/// The shape of Home while it loads: a dark hero and two rows of grey cards.
struct HomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            Rectangle().fill(Theme.panel.opacity(0.5)).frame(height: 520)
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 14) {
                    RoundedRectangle(cornerRadius: 4).fill(Theme.panel).frame(width: 220, height: 22)
                    HStack(spacing: 18) {
                        ForEach(0..<6, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 8).fill(Theme.panel).frame(width: 156, height: 234)
                        }
                    }
                }
                .padding(.horizontal, Theme.margin)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .modifier(Pulse())
        .accessibilityLabel("Caricamento")
    }
}
