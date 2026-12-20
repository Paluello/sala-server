import SalaKit
import SwiftUI

struct AllMoviesView: View {
    @Environment(AppModel.self) private var model
    @State private var movies: [Movie] = []
    @State private var total = 0
    @State private var search = ""
    @State private var sort: MovieSort = .name
    @State private var loading = false
    @State private var error: String?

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
            } else if !loading, movies.isEmpty {
                ContentUnavailableView.search(text: search)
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
        movies = []
        total = 0
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, let client = model.client, let session = model.session else { return }
        guard movies.isEmpty || movies.count < total else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.movies(userId: session.userId, sort: sort, descending: descending,
                                               search: search, startIndex: movies.count, limit: 120)
            let known = Set(movies.map(\.id))
            movies += page.items.filter { !known.contains($0.id) }
            total = page.totalRecordCount ?? movies.count
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }
}
