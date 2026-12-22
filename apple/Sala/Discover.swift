import SalaKit
import SwiftUI

/// The "Aggiungi" tab: find a film that is not in Jellyfin yet and ask Sala-server for it.
struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var query = Demo.isOn ? (Demo.value(after: "-SalaDemoSearch") ?? "") : ""
    @State private var results: [CatalogMovie] = []
    @State private var trending: [CatalogMovie] = []
    @State private var trendingSeries: [CatalogMovie] = []
    @State private var searching = false
    @State private var error: String?

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Group {
            if model.serverClient == nil {
                ServerConnectView()
            } else {
                ScrollView {
                    Text("Film e serie che non hai ancora. Scegline uno e Sala-server lo cerca e lo mette nella tua libreria.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 620, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, PosterGrid.margin(width))
                        .padding(.bottom, 14)
                    if term.isEmpty {
                        if trending.isEmpty {
                            ContentUnavailableView {
                                Label("Che cosa vuoi aggiungere?", systemImage: "plus")
                            } description: {
                                Text("Scrivi il titolo nel campo di ricerca.")
                            }
                            .padding(.top, 120)
                        } else {
                            grid("Film di tendenza questa settimana", trending)
                            if !trendingSeries.isEmpty { grid("Serie di tendenza questa settimana", trendingSeries) }
                        }
                    } else if let error {
                        ErrorBox(message: error) { Task { await search() } }.padding(.top, 120)
                    } else if !searching, results.isEmpty {
                        ContentUnavailableView("Niente con questo titolo", systemImage: "magnifyingglass",
                                               description: Text("Prova con una parola sola, o con il titolo originale."))
                            .padding(.top, 120)
                    } else {
                        let films = results.filter { !$0.isSeries }, shows = results.filter(\.isSeries)
                        let new = films.filter { $0.inLibrary != true }, owned = films.filter { $0.inLibrary == true }
                        if !new.isEmpty { grid("Film", new) }
                        if !shows.isEmpty { grid("Serie", shows) }
                        if !owned.isEmpty { grid("Film che hai già", owned) }
                    }
                }
                .overlay { if searching && results.isEmpty { ProgressView() } }
                .searchable(text: $query, prompt: "Titolo di un film o di una serie")
                .task(id: query) {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    await search()
                }
                .task(id: model.requestsVersion) {
                    await model.countRequests()
                    // An older Sala-server has no list of the week: the page just invites to type.
                    if trending.isEmpty { trending = (try? await model.serverClient?.trending()) ?? [] }
                    // Sala-server before 1.3 has no series: the row just stays away.
                    if trendingSeries.isEmpty { trendingSeries = (try? await model.serverClient?.trendingSeries()) ?? [] }
                }
                .onChange(of: model.titleToAdd, initial: true) { _, title in
                    guard let title else { return }
                    query = title
                    model.titleToAdd = nil
                }
                .navigationDestination(for: CatalogMovie.self) { item in
                    if item.isSeries { CatalogSeriesView(show: item) } else { CatalogDetailView(movie: item) }
                }
            }
        }
        .background(Theme.background)
        .navigationTitle("Aggiungi film e serie")
    }

    private func grid(_ title: String, _ movies: [CatalogMovie]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: PosterGrid.columns(width), spacing: PosterGrid.gap(width)) {
                ForEach(movies) { movie in
                    NavigationLink(value: movie) { CatalogCell(movie: movie, coming: movie.isSeries ? model.requestedSeries.contains(movie.tmdbId) : model.requested.contains(movie.tmdbId)) }.buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, PosterGrid.margin(width))
        .padding(.top, 8)
        .padding(.bottom, 30)
    }

    private func search() async {
        guard let client = model.serverClient, term.count >= 2 else { results = []; error = nil; return }
        searching = true
        defer { searching = false }
        do {
            results = try await client.searchAll(term)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct CatalogCell: View {
    @Environment(\.horizontalSizeClass) private var width
    let movie: CatalogMovie
    let coming: Bool

    private var mark: (text: String, icon: String)? {
        if movie.inLibrary == true { return ("Ce l'hai", "checkmark") }
        if coming { return ("In arrivo", "arrow.down") }
        return nil
    }

    var body: some View {
        RemotePoster(url: movie.posterUrl, title: movie.title)
            .overlay(alignment: .topLeading) {
                if let mark {
                    HStack(spacing: 5) {
                        Image(systemName: mark.icon).font(.footnote.weight(.bold))
                        if width == .regular { Text(mark.text).font(.footnote.weight(.semibold)) }
                    }
                    .padding(.horizontal, width == .regular ? 10 : 7)
                    .frame(height: 28)
                    .background(.black.opacity(0.78), in: .capsule)
                    .padding(width == .regular ? 8 : 5)
                }
            }
            // The plus tells these posters from the ones of your own films.
            .overlay(alignment: .bottomTrailing) {
                if mark == nil {
                    Image(systemName: "plus")
                        .font(.system(size: width == .regular ? 17 : 14, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: width == .regular ? 36 : 28, height: width == .regular ? 36 : 28)
                        .background(.white, in: .circle)
                        .padding(width == .regular ? 8 : 6)
                }
            }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel([movie.title, movie.year.map(String.init), mark?.text].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
    }
}

/// A poster from a full URL (TMDB), with the same shape as the library ones.
struct RemotePoster: View {
    let url: URL?
    let title: String

    var body: some View { PosterImage(url: url, title: title) }
}

/// A film that is not in the library: the same page as the others, with the button that asks for it.
struct CatalogDetailView: View {
    @Environment(AppModel.self) private var model
    let movie: CatalogMovie
    @State private var projection = Projection(seat: .film)
    @State private var detail: CatalogMovieDetail?
    @State private var asked: DownloadRequest?
    @State private var working = false
    @State private var error: String?
    @State private var confirmReplace = false

    var body: some View {
        FilmPage(id: "tmdb-\(movie.tmdbId)", picture: picture, projection: projection) {
            Text(movie.title)
                .font(.title(58))
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            FlowRow(spacing: 18) {
                if let year = detail?.year ?? movie.year { Text(String(year)) }
                if let minutes = detail?.runtimeMinutes, minutes > 0 { Text(Format.duration(Double(minutes * 60))) }
                if let genres = detail?.genres, !genres.isEmpty { Text(genres.prefix(2).joined(separator: ", ")) }
            }
            .foregroundStyle(.secondary)
            action
            if let error { Problem(text: error) }
            if let overview = detail?.overview ?? movie.overview, !overview.isEmpty {
                Text(overview).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            if let original = movie.originalTitle, !original.isEmpty, original != movie.title {
                Text("Titolo originale: \(original)").font(.callout).foregroundStyle(.secondary)
            }
        } more: {
            EmptyView()
        }
        .task { detail = try? await model.serverClient?.movie(tmdbId: movie.tmdbId) }
        .confirmationDialog("Cercare una copia migliore?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Cerca una copia migliore") { Task { await ask(replace: true) } }
        } message: {
            Text("Se Sala-server ne trova una migliore, quella che hai finisce nel cestino del server per 30 giorni.")
        }
    }

    private var inLibrary: Bool { detail.map { $0.inLibrary != nil } ?? (movie.inLibrary == true) }

    @ViewBuilder private var action: some View {
        if asked != nil || model.requested.contains(movie.tmdbId) {
            if asked != nil { Text("Chiesto a Sala-server.").foregroundStyle(.tint) }
            Button { model.adding = false; model.tab = .requests } label: { Label("Vedi in arrivo", systemImage: "arrow.down.circle") }.buttonStyle(.main)
        } else if inLibrary {
            Label("Ce l'hai già", systemImage: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.tint)
            Button("Cerca una copia migliore") { confirmReplace = true }.buttonStyle(.alt).disabled(working)
        } else {
            Button { Task { await ask(replace: false) } } label: {
                if working { ProgressView().tint(.black) } else { Label("Aggiungi alla libreria", systemImage: "plus") }
            }
            .buttonStyle(.main)
            .disabled(working)
        }
    }

    private func picture() async -> UIImage? {
        if Demo.isOn { return Demo.picture(movie.title, wide: true) }
        guard let url = movie.backdropUrl ?? movie.posterUrl else { return nil }
        return await ImageStore.shared.image(for: url)
    }

    private func ask(replace: Bool) async {
        guard let client = model.serverClient else { return }
        working = true
        defer { working = false }
        do {
            asked = try await client.request(tmdbId: movie.tmdbId, replace: replace)
            error = nil
            model.requestsVersion += 1
        } catch {
            self.error = model.message(for: error)
        }
    }
}

/// Connects the app to Sala-server with the Jellyfin account already signed in: no new password.
struct ServerConnectView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var working = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Indirizzo", text: $address, prompt: Text(verbatim: "http://192.168.1.10:8585"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit(connect)
            } header: {
                Text("Indirizzo di Sala-server")
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text("Sala-server è il programma sul tuo NAS che trova i film, li scarica da chi li condivide e li sistema in Jellyfin. Si usa lo stesso account di Jellyfin, senza nuove password.")
                }
            }
            Section {
                FormButton(title: working ? "Mi collego…" : "Collega", working: working, action: connect)
                    .disabled(working || address.isEmpty)
            }
            Section {
                NavigationLink {
                    PairView()
                } label: {
                    SettingsLabel("Collega con il \(PairView.codeName)", icon: "qrcode.viewfinder", color: .gray)
                }
            } footer: {
                Text("Funziona da qualunque rete, anche fuori casa.")
            }
        }
        .onAppear { if address.isEmpty { address = model.suggestedServerAddress } }
    }

    private func connect() {
        guard !working else { return }
        working = true
        error = nil
        Task {
            defer { working = false }
            do {
                try await model.connectServer(address: address)
            } catch {
                self.error = model.message(for: error)
            }
        }
    }
}
