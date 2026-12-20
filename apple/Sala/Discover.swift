import SalaKit
import SwiftUI

/// The "Aggiungi" tab: find a film that is not in Jellyfin yet and ask Sala-server for it.
struct DiscoverView: View {
    @Environment(AppModel.self) private var model
    @State private var query = Demo.isOn ? (Demo.value(after: "-SalaDemoSearch") ?? "") : ""
    @State private var results: [CatalogMovie] = []
    @State private var searching = false
    @State private var error: String?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 22, alignment: .top)]

    var body: some View {
        Group {
            if model.serverClient == nil {
                ServerConnectView()
            } else {
                ScrollView {
                    if query.trimmingCharacters(in: .whitespaces).isEmpty {
                        ContentUnavailableView {
                            Label("Cerca un film nuovo", systemImage: "sparkle.magnifyingglass")
                        } description: {
                            Text("Scrivi un titolo: Sala-server cerca chi lo condivide e lo sistema nella tua libreria. Quelli che hai già sono segnati.")
                        }
                        .padding(.top, 120)
                    } else if let error {
                        ErrorBox(message: error) { Task { await search() } }.padding(.top, 120)
                    } else if !searching, results.isEmpty {
                        ContentUnavailableView.search(text: query).padding(.top, 120)
                    } else {
                        LazyVGrid(columns: columns, spacing: 28) {
                            ForEach(results) { movie in
                                NavigationLink(value: movie) { CatalogCell(movie: movie) }.buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, Theme.margin)
                        .padding(.vertical, 16)
                    }
                }
                .overlay { if searching && results.isEmpty { ProgressView() } }
                .searchable(text: $query, prompt: "Titolo del film")
                .task(id: query) {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    await search()
                }
                .navigationDestination(for: CatalogMovie.self) { CatalogDetailView(movie: $0) }
            }
        }
        .background(Theme.background)
        .navigationTitle("Aggiungi")
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard let client = model.serverClient, term.count >= 2 else { results = []; return }
        searching = true
        defer { searching = false }
        do {
            results = try await client.search(term)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct CatalogCell: View {
    let movie: CatalogMovie

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RemotePoster(url: movie.posterUrl, title: movie.title)
                .overlay(alignment: .topLeading) {
                    if movie.inLibrary == true {
                        Label("Ce l'hai già", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: .capsule)
                            .padding(8)
                    }
                }
                .opacity(movie.inLibrary == true ? 0.6 : 1)
            Text(movie.title).font(.subheadline).lineLimit(1)
            if let year = movie.year {
                Text(String(year)).font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

/// A poster from a full URL (TMDB), with the same shape as the library ones.
struct RemotePoster: View {
    let url: URL?
    let title: String

    var body: some View {
        Rectangle()
            .fill(Theme.panel)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if Demo.isOn {
                    DemoArt(title: title)
                } else {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() } else {
                            Text(title).font(.caption).multilineTextAlignment(.center)
                                .foregroundStyle(Theme.secondaryText).padding(8)
                        }
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 8))
    }
}

struct CatalogDetailView: View {
    @Environment(AppModel.self) private var model
    let movie: CatalogMovie
    @State private var detail: CatalogMovieDetail?
    @State private var asked: DownloadRequest?
    @State private var working = false
    @State private var error: String?
    @State private var confirmReplace = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Rectangle().fill(Theme.panel)
                    .frame(height: 480)
                    .overlay {
                        if Demo.isOn { DemoArt(title: movie.title, showsTitle: false) } else {
                            AsyncImage(url: movie.backdropUrl ?? movie.posterUrl) { phase in
                                if let image = phase.image { image.resizable().scaledToFill() }
                            }
                        }
                    }
                    .clipped()
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.5), location: 0), .init(color: .clear, location: 0.25),
                                               .init(color: .clear, location: 0.4), .init(color: .black, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .overlay(alignment: .bottomLeading) { header }

                if let overview = detail?.overview ?? movie.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.title3)
                        .lineSpacing(3)
                        .frame(maxWidth: 680, alignment: .leading)
                        .padding(.horizontal, Theme.margin)
                        .padding(.vertical, 8)
                }
            }
            .padding(.bottom, 40)
        }
        .background(Theme.background)
        .ignoresSafeArea(edges: .top)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task { await load() }
        .confirmationDialog("Cercare una copia migliore?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Cerca una copia migliore") { Task { await ask(replace: true) } }
        } message: {
            Text("Se Sala-server ne trova una migliore, quella che hai finisce nel cestino del server per 30 giorni.")
        }
    }

    private var inLibrary: Bool { detail.map { $0.inLibrary != nil } ?? (movie.inLibrary == true) }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(movie.title).font(.system(size: 46, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
            Text(facts).foregroundStyle(Theme.secondaryText)
            if let asked {
                Label("Chiesto a Sala-server: \(asked.stateText.lowercased()). Lo segui in In arrivo.", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.accent)
            } else if inLibrary {
                HStack(spacing: 12) {
                    Label("Ce l'hai già", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                        .background(.white.opacity(0.12), in: .capsule)
                    Button("Cerca una copia migliore") { confirmReplace = true }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).tint(.white)
                        .disabled(working)
                }
            } else {
                Button { Task { await ask(replace: false) } } label: {
                    HStack {
                        if working { ProgressView().tint(.black) } else { Image(systemName: "arrow.down.circle.fill") }
                        Text("Aggiungi alla libreria")
                    }
                    .font(.headline).padding(.horizontal, 22).padding(.vertical, 12).fixedSize()
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).foregroundStyle(.black)
                .disabled(working)
            }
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
        if let year = detail?.year ?? movie.year { parts.append(String(year)) }
        if let minutes = detail?.runtimeMinutes, minutes > 0 { parts.append(Format.duration(Double(minutes * 60))) }
        if let genres = detail?.genres, !genres.isEmpty { parts.append(genres.prefix(3).joined(separator: ", ")) }
        if let original = movie.originalTitle, !original.isEmpty, original != movie.title { parts.append(original) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let client = model.serverClient else { return }
        detail = try? await client.movie(tmdbId: movie.tmdbId)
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
        VStack(alignment: .leading, spacing: 22) {
            Image(systemName: "server.rack").font(.system(size: 40)).foregroundStyle(Theme.accent)
            Text("Collega Sala-server").font(.largeTitle.weight(.bold))
            Text("Sala-server è il programma sul tuo NAS che trova i film, li scarica da chi li condivide e li sistema in Jellyfin. Si usa lo stesso account di Jellyfin, senza nuove password.")
                .foregroundStyle(Theme.secondaryText)
            VStack(alignment: .leading, spacing: 6) {
                Text("Indirizzo di Sala-server").font(.subheadline.weight(.medium)).foregroundStyle(Theme.secondaryText)
                TextField("Indirizzo", text: $address, prompt: Text("http://192.168.1.10:8585"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(14)
                    .background(Theme.panel, in: .rect(cornerRadius: 12))
                    .onSubmit(connect)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
            }
            Button(action: connect) {
                HStack {
                    if working { ProgressView().tint(.black) }
                    Text(working ? "Mi collego…" : "Collega").fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).foregroundStyle(.black)
            .disabled(working || address.isEmpty)
        }
        .frame(maxWidth: 460)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
