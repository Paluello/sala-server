import SalaKit
import SwiftUI

struct AllMoviesView: View {
    @Environment(AppModel.self) private var model
    @State private var movies: [Movie] = []
    @State private var total = 0
    @State private var search = ""
    @State private var sort: MovieSort = .name
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    /// Bumped by every new search or sort: answers to an older request are dropped.
    @State private var generation = 0

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 22, alignment: .top)]

    var body: some View {
        ScrollView {
            if total > 0 {
                Text(total == 1 ? "1 film" : "\(total) film")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.margin)
            }
            LazyVGrid(columns: columns, spacing: 28) {
                if movies.isEmpty, !loaded, error == nil {
                    ForEach(0..<18, id: \.self) { _ in SkeletonPoster() }
                }
                ForEach(movies) { movie in
                    NavigationLink(value: movie) { PosterCell(movie: movie) }
                        .buttonStyle(.plain)
                        .onAppear { if movie.id == movies.last?.id { Task { await loadMore() } } }
                }
            }
            .padding(.horizontal, Theme.margin)
            .padding(.vertical, 16)
            if let error {
                ErrorBox(message: error) { Task { await reload() } }
            } else if loaded, movies.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("Nessun film", systemImage: "film",
                                           description: Text("La libreria film di Jellyfin è vuota."))
                } else {
                    ContentUnavailableView.search(text: search)
                }
            } else if loading, !movies.isEmpty {
                ProgressView().padding(.bottom, 24)
            }
        }
        .background(Theme.background)
        .navigationTitle("Film")
        .searchable(text: $search, prompt: "Cerca nei tuoi film")
        .toolbar {
            Menu {
                Picker("Ordina", selection: $sort) {
                    Text("Titolo").tag(MovieSort.name)
                    Text("Aggiunti di recente").tag(MovieSort.added)
                    Text("Anno").tag(MovieSort.year)
                    Text("Voto").tag(MovieSort.rating)
                }
            } label: {
                Label("Ordina", systemImage: "arrow.up.arrow.down")
            }
        }
        .task(id: "\(search)|\(sort.rawValue)|\(model.libraryVersion)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        .refreshable { await reload() }
    }

    private var descending: Bool { sort != .name }

    private func reload() async {
        generation += 1
        movies = []
        total = 0
        loaded = false
        loading = false
        await loadPage(generation)
    }

    private func loadMore() async {
        guard !loading, loaded, movies.count < total else { return }
        await loadPage(generation)
    }

    private func loadPage(_ current: Int) async {
        guard let client = model.client, let session = model.session else { return }
        loading = true
        do {
            let page = try await client.movies(userId: session.userId, sort: sort, descending: descending,
                                               search: search, startIndex: movies.count, limit: 120)
            guard current == generation else { return }
            let known = Set(movies.map(\.id))
            movies += page.items.filter { !known.contains($0.id) }
            total = page.totalRecordCount ?? movies.count
            error = nil
            loaded = true
        } catch is CancellationError {
            // The view went away or a new search started: the next .task starts over.
        } catch {
            guard current == generation else { return }
            self.error = model.message(for: error)
        }
        if current == generation { loading = false }
    }
}
