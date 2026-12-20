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
            VStack(alignment: .leading, spacing: 32) {
                if let hero = resume.first ?? latest.first {
                    NavigationLink(value: hero) { HeroView(movie: hero) }
                        .buttonStyle(.plain)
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
                            NavigationLink(value: movie) { PosterCell(movie: movie).frame(width: 150) }.buttonStyle(.plain)
                        }
                    }
                }
                if loaded, resume.isEmpty, latest.isEmpty, error == nil {
                    ContentUnavailableView("Nessun film", systemImage: "film",
                                           description: Text("La libreria film di Jellyfin è vuota."))
                }
                if let error {
                    ErrorBox(message: error) { Task { await load() } }
                }
            }
            .padding(.bottom, 32)
        }
        .background(Theme.background)
        .navigationTitle("Home")
        .toolbarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task(id: model.libraryVersion) { await load() }
        .overlay { if !loaded { ProgressView() } }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold)).padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 16) { content() }
                    .padding(.horizontal, 24)
            }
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
            return
        } catch {
            self.error = model.message(for: error)
        }
        loaded = true
    }
}

struct HeroView: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        BackdropImage(url: model.backdropURL(movie), title: movie.title)
            .frame(height: 380)
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(movie.canResume ? "Riprendi" : "Nuovo nella libreria")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                    Text(movie.title).font(.largeTitle.weight(.bold))
                    if movie.canResume {
                        HStack(spacing: 10) {
                            ProgressBar(value: movie.progress).frame(width: 160)
                            Text(Format.remaining(movie)).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                    }
                }
                .padding(24)
            }
    }
}

struct ResumeCard: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            BackdropImage(url: model.backdropURL(movie, width: 640) ?? model.posterURL(movie), title: movie.title)
                .frame(width: 280, height: 158)
                .clipShape(.rect(cornerRadius: 8))
                .overlay(alignment: .bottom) { ProgressBar(value: movie.progress).padding(8) }
            Text(movie.title).font(.subheadline).lineLimit(1)
            Text(Format.remaining(movie)).font(.caption).foregroundStyle(Theme.secondaryText)
        }
        .frame(width: 280, alignment: .leading)
    }
}
