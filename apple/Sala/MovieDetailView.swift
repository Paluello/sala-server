import SalaKit
import SwiftUI

/// A film of the library, opened from a list.
struct MovieDetailView: View {
    @Environment(AppModel.self) private var model
    @State var movie: Movie
    @State private var projection = Projection(seat: .film)
    @State private var error: String?
    @State private var alike: [Movie] = []

    init(movie: Movie) {
        _movie = State(initialValue: movie)
    }

    var body: some View {
        FilmPage(id: movie.id, picture: { await model.picture(of: movie) }, projection: projection) {
            MovieInfo(movie: movie, projection: projection)
            if let error {
                Problem(text: error)
                Button("Riprova") { Task { await reload() } }.buttonStyle(.alt)
            }
        } more: {
            if !alike.isEmpty { PosterRow(title: "Dello stesso genere", movies: alike) }
        }
        .task(id: model.libraryVersion) { await reload() }
        .task {
            guard let genre = movie.genres?.first, let client = model.client, let session = model.session else { return }
            let page = try? await client.movies(userId: session.userId, sort: .rating, descending: true, genre: genre, limit: 13)
            alike = (page?.items ?? []).filter { $0.id != movie.id }
        }
    }

    /// Tries twice before showing an error: on a slow connection the first answer often just arrives late.
    private func reload() async {
        guard let client = model.client, let session = model.session else { return }
        error = nil
        let saved = Downloads.shared.film(movie.id)
        if let saved, saved.finished { movie = saved.movieNow }   // complete even without the network
        for attempt in 0..<2 {
            do {
                movie = try await client.movie(userId: session.userId, id: movie.id)
                return
            } catch is CancellationError {
                return
            } catch {
                if attempt == 1, saved?.finished != true { self.error = model.message(for: error) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// The card of a film: what it is, how to watch it, what the file holds.
struct MovieInfo: View {
    @Environment(AppModel.self) private var model
    let movie: Movie
    let projection: Projection

    var body: some View {
        Text(movie.shelfTitle)
            .font(.title(58))
            .lineLimit(3)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
        EpisodeLine(movie: movie, centered: false)
        FilmFacts(movie: movie, centered: false)
        Remaining(movie: movie)
        FlowRow(line: 12) {
            Button { projection.start(movie, fromStart: false, model: model) } label: {
                Label(movie.canResume ? "Riprendi" : "Guarda", systemImage: "play.fill")
            }
            .buttonStyle(.main)
            if movie.canResume {
                Button { projection.start(movie, fromStart: true, model: model) } label: {
                    Label("Dall'inizio", systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.alt)
            }
            DownloadButton(movie: movie)
        }
        if let problem = Downloads.shared.problems[movie.id] { Problem(text: problem) }
        if let error = projection.error { Problem(text: error) }
        if let overview = movie.overview, !overview.isEmpty {
            Text(overview).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
        if let source = movie.mediaSources?.first { FileInfo(source: source) }
    }
}

/// Under a series' name: "S2 E5 · Il titolo dell'episodio". Nothing for a film.
struct EpisodeLine: View {
    let movie: Movie
    var centered = true

    var body: some View {
        if let code = movie.episodeCode {
            Text([code, movie.name].compactMap { $0 }.joined(separator: " · "))
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(2)
        }
    }
}

/// Something went wrong, said beside what you were doing.
struct Problem: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Badge: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 1.5))
    }
}

struct FileInfo: View {
    let source: MediaSource

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 18, verticalSpacing: 9) {
            if let picture = source.picture { row("Immagine", picture) }
            row("Audio", source.audio.isEmpty ? "Nessuno" : MediaStream.names(source.audio).joined(separator: "\n"))
            row("Sottotitoli", source.subtitles.isEmpty ? "Nessuno" : MediaStream.names(source.subtitles).joined(separator: ", "))
        }
        .font(.callout)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
