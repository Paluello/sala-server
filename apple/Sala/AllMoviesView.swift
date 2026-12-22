import SalaKit
import SwiftUI

struct AllMoviesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width

    enum Filter: Hashable {
        case all, unfinished, saved, fourK, genre(String)

        var title: String {
            switch self {
            case .all: "Tutti"
            case .unfinished: "Da finire"
            case .saved: "Scaricati"
            case .fourK: "4K"
            case .genre(let name): name
            }
        }
    }

    @State private var movies: [Movie] = []
    @State private var genres: [String] = []
    @State private var filter: Filter = .all
    @State private var total = 0
    @State private var search = ""
    @State private var sort: MovieSort = .name
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    /// Bumped by every new search, choice or sort: answers to an older request are dropped.
    @State private var generation = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach([.all, .unfinished] + (Downloads.shared.ready.isEmpty && filter != .saved ? [] : [.saved]) + [.fourK] + genres.map(Filter.genre), id: \.self) { choice in
                            Chip(title: choice.title, on: choice == filter) { filter = choice }
                        }
                    }
                    .padding(.horizontal, margin)
                }
                .scrollClipDisabled()
                LazyVGrid(columns: PosterGrid.columns(width), spacing: PosterGrid.gap(width)) {
                    if movies.isEmpty, !loaded, error == nil {
                        ForEach(0..<18, id: \.self) { _ in SkeletonPoster() }
                    }
                    ForEach(movies) { movie in
                        NavigationLink(value: movie) { PosterCell(movie: movie) }
                            .buttonStyle(.plain)
                            .onAppear { if movie.id == movies.last?.id { Task { await loadMore() } } }
                    }
                }
                .padding(.horizontal, margin)
                footer.frame(maxWidth: .infinity)
            }
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle("Film")
        .searchable(text: $search, prompt: "Cerca nei tuoi film")
        .toolbar {
            if AppModel.isPhone { AddButton() }
            Menu {
                Picker("Ordina per", selection: $sort) {
                    Text("Titolo").tag(MovieSort.name)
                    Text("Aggiunti di recente").tag(MovieSort.added)
                    Text("Anno").tag(MovieSort.year)
                    Text("Voto").tag(MovieSort.rating)
                }
            } label: {
                Label("Ordina", systemImage: "arrow.up.arrow.down")
            }
        }
        .task {
            guard genres.isEmpty, let client = model.client, let session = model.session else { return }
            genres = (try? await client.genres(userId: session.userId)) ?? []
        }
        .task(id: "\(search)|\(sort.rawValue)|\(filter.title)|\(model.libraryVersion)") {
            if !search.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            await reload()
        }
        .refreshable { await reload() }
    }

    private var margin: CGFloat { PosterGrid.margin(width) }

    @ViewBuilder private var footer: some View {
        if let error {
            ErrorBox(message: error) { Task { await reload() } }
        } else if loaded, movies.isEmpty {
            if !search.isEmpty {
                ContentUnavailableView {
                    Label("Non è tra i tuoi film", systemImage: "magnifyingglass")
                } description: {
                    Text("Nella tua libreria non c'è niente con \"\(search)\".")
                } actions: {
                    Button { model.add(search) } label: { Label("Cercalo tra i film nuovi", systemImage: "plus") }
                        .buttonStyle(.main)
                }
            } else if filter == .saved {
                ContentUnavailableView("Nessun film scaricato", systemImage: "arrow.down.to.line", description: Text("Apri un film e tocca Scarica: lo guardi anche senza rete."))
            } else if filter == .unfinished {
                ContentUnavailableView("Niente da finire", systemImage: "checkmark", description: Text("I film che lasci a metà compaiono qui."))
            } else {
                ContentUnavailableView("Nessun film", systemImage: "film",
                                       description: Text(filter == .all ? "La libreria film di Jellyfin è vuota." : "Non hai film di questo tipo."))
            }
        } else if loading, !movies.isEmpty {
            ProgressView()
        } else if total > 0 {
            Text("\(total) film").foregroundStyle(.secondary)
        }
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
        if filter == .saved {
            movies = Downloads.shared.ready.map(\.movieNow).filter { search.isEmpty || $0.title.localizedStandardContains(search) }
            total = movies.count
            loaded = true
            error = nil
            return
        }
        guard let client = model.client, let session = model.session else { return }
        loading = true
        var genre: String?
        if case .genre(let name) = filter { genre = name }
        do {
            let page = try await client.movies(userId: session.userId, sort: sort, descending: descending, search: search, genre: genre,
                                               onlyResumable: filter == .unfinished, only4K: filter == .fourK,
                                               startIndex: movies.count, limit: 120)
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
            if movies.isEmpty, !Downloads.shared.ready.isEmpty { filter = .saved; return }   // no network: the films kept here
            self.error = model.message(for: error)
        }
        if current == generation { loading = false }
    }
}

/// The wall of posters: three to a row in the hand, as many as fit on iPad.
enum PosterGrid {
    static func columns(_ width: UserInterfaceSizeClass?) -> [GridItem] {
        width == .regular ? [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)]
                          : Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3)
    }
    static func gap(_ width: UserInterfaceSizeClass?) -> CGFloat { width == .regular ? 18 : 10 }
    static func margin(_ width: UserInterfaceSizeClass?) -> CGFloat { width == .regular ? 20 : 16 }
}
