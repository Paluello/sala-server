import SalaKit
import SwiftUI

// MARK: - The "Serie" tab

/// Every series in Jellyfin, as a wall of posters like Film.
struct AllSeriesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var shows: [Movie] = []
    @State private var filter: SeriesFilter = .all
    @State private var total = 0
    @State private var search = ""
    @State private var sort: MovieSort = .name
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var generation = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 8) {
                    ForEach(SeriesFilter.allCases, id: \.self) { choice in
                        Chip(title: choice.title, on: choice == filter) { filter = choice }
                    }
                }
                .padding(.horizontal, margin)
                LazyVGrid(columns: PosterGrid.columns(width), spacing: PosterGrid.gap(width)) {
                    if shows.isEmpty, !loaded, error == nil {
                        ForEach(0..<18, id: \.self) { _ in SkeletonPoster() }
                    }
                    ForEach(shows) { show in
                        NavigationLink(value: show) { SeriesCell(show: show) }
                            .buttonStyle(.plain)
                            .onAppear { if show.id == shows.last?.id { Task { await loadMore() } } }
                    }
                }
                .padding(.horizontal, margin)
                footer.frame(maxWidth: .infinity)
            }
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle("Serie")
        .searchable(text: $search, prompt: "Cerca nelle tue serie")
        .toolbar {
            if AppModel.isPhone { AddButton() }
            Menu {
                Picker("Ordina per", selection: $sort) {
                    Text("Titolo").tag(MovieSort.name)
                    Text("Episodi aggiunti di recente").tag(MovieSort.added)
                    Text("Anno").tag(MovieSort.year)
                    Text("Voto").tag(MovieSort.rating)
                }
            } label: {
                Label("Ordina", systemImage: "arrow.up.arrow.down")
            }
        }
        .task(id: "\(search)|\(sort.rawValue)|\(filter.rawValue)|\(model.libraryVersion)") {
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
        } else if loaded, shows.isEmpty {
            if !search.isEmpty {
                ContentUnavailableView {
                    Label("Non è tra le tue serie", systemImage: "magnifyingglass")
                } description: {
                    Text("Nella tua libreria non c'è niente con \"\(search)\".")
                } actions: {
                    Button { model.add(search) } label: { Label("Cercala tra le serie nuove", systemImage: "plus") }
                        .buttonStyle(.main)
                }
            } else if filter == .toWatch {
                ContentUnavailableView("Hai visto tutto", systemImage: "checkmark", description: Text("Le serie con episodi che non hai visto compaiono qui."))
            } else {
                ContentUnavailableView("Nessuna serie", systemImage: "tv",
                                       description: Text("La libreria serie di Jellyfin è vuota. Con il + ne aggiungi una."))
            }
        } else if loading, !shows.isEmpty {
            ProgressView()
        } else if total > 0 {
            Text(total == 1 ? "1 serie" : "\(total) serie").foregroundStyle(.secondary)
        }
    }

    private func reload() async {
        generation += 1
        shows = []
        total = 0
        loaded = false
        loading = false
        await loadPage(generation)
    }

    private func loadMore() async {
        guard !loading, loaded, shows.count < total else { return }
        await loadPage(generation)
    }

    private func loadPage(_ current: Int) async {
        guard let client = model.client, let session = model.session else { return }
        loading = true
        do {
            let page = try await client.series(userId: session.userId, sort: sort, descending: sort != .name, search: search,
                                               filter: filter, startIndex: shows.count, limit: 120)
            guard current == generation else { return }
            let known = Set(shows.map(\.id))
            shows += page.items.filter { !known.contains($0.id) }
            total = page.totalRecordCount ?? shows.count
            error = nil
            loaded = true
        } catch is CancellationError {
        } catch {
            guard current == generation else { return }
            self.error = model.message(for: error)
        }
        if current == generation { loading = false }
    }
}

/// A series' poster with how many episodes are left to see, like the badge in the Apple TV app.
struct SeriesCell: View {
    @Environment(AppModel.self) private var model
    let show: Movie

    var body: some View {
        PosterImage(url: model.posterURL(show), title: show.title)
            .overlay(alignment: .topTrailing) {
                if show.unwatched > 0 {
                    Text(String(show.unwatched))
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(.white, in: .capsule)
                        .padding(6)
                }
            }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel(show.unwatched > 0 ? "\(show.title), \(show.unwatched) episodi da vedere" : show.title)
            .accessibilityAddTraits(.isButton)
    }
}

// MARK: - A series of the library

/// A series: the episode to watch next, the seasons in a system menu, the episodes of the chosen one.
struct SeriesDetailView: View {
    @Environment(AppModel.self) private var model
    let seriesId: String
    /// What was tapped: the series, a season or an episode. Its season opens first.
    let opened: Movie
    @State private var show: Movie?
    @State private var seasons: [Movie] = []
    @State private var episodes: [Movie] = []
    @State private var seasonId: String?
    @State private var projection = Projection(seat: .film)
    @State private var error: String?

    private var shown: [Movie] { episodes.filter { $0.seasonId == seasonId } }
    private var next: Movie? { JellyfinClient.upNext(in: episodes) }
    private var title: String { show?.title ?? opened.seriesName ?? opened.title }

    var body: some View {
        // The page's picture is fetched again once the series itself has arrived: what was tapped may have none.
        FilmPage(id: show == nil ? seriesId : "\(seriesId)-loaded", picture: { await model.picture(of: show ?? opened) }, projection: projection) {
            Text(title)
                .font(.title(58))
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let show { SeriesFacts(show: show, seasons: seasons.filter { ($0.indexNumber ?? 0) > 0 }.count) }
            if let next {
                VStack(alignment: .leading, spacing: 10) {
                    Button { projection.start(next, fromStart: false, model: model) } label: {
                        Label("\(next.canResume ? "Riprendi" : "Guarda") \(next.episodeCode ?? "")", systemImage: "play.fill")
                    }
                    .buttonStyle(.main)
                    if next.canResume { Remaining(movie: next) }
                }
            }
            if let error = projection.error ?? error { Problem(text: error) }
            if let overview = show?.overview, !overview.isEmpty {
                Text(overview).lineSpacing(4).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            if !seasons.isEmpty {
                seasonMenu.padding(.top, 6)
                VStack(spacing: 0) {
                    ForEach(shown) { episode in
                        EpisodeRow(episode: episode, playing: episode.id == next?.id) {
                            projection.start(episode, fromStart: false, model: model)
                        } changed: { updated in
                            if let i = episodes.firstIndex(where: { $0.id == updated.id }) { episodes[i] = updated }
                        }
                        if episode.id != shown.last?.id { Divider().padding(.leading, 4) }
                    }
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        } more: {
            EmptyView()
        }
        .task(id: model.libraryVersion) { await load() }
    }

    /// The season picker of the Apple TV app: a system menu with the season's name.
    private var seasonMenu: some View {
        Menu {
            Picker("Stagione", selection: $seasonId) {
                ForEach(seasons) { season in
                    Text(season.title).tag(Optional(season.id))
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(seasons.first { $0.id == seasonId }?.title ?? "Stagione")
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold))
            }
            .font(.title3.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("Scegli la stagione")
    }

    private func load() async {
        guard let client = model.client, let session = model.session else { return }
        do {
            async let s = client.show(userId: session.userId, id: seriesId)
            async let list = client.seasons(userId: session.userId, seriesId: seriesId)
            async let all = client.episodes(userId: session.userId, seriesId: seriesId)
            (show, seasons, episodes) = try await (s, list, all)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            // Offline: the episodes kept on the device.
            let kept = Downloads.shared.ready.map(\.movieNow).filter { $0.seriesId == seriesId }
            if kept.isEmpty { self.error = model.message(for: error) } else { episodes = kept }
        }
        if seasonId == nil || !seasons.contains(where: { $0.id == seasonId }) {
            let wanted = opened.isSeason ? opened.id : (opened.isEpisode ? opened.seasonId : next?.seasonId)
            seasonId = seasons.first { $0.id == wanted }?.id ?? seasons.first?.id
        }
    }
}

struct SeriesFacts: View {
    let show: Movie
    let seasons: Int

    var body: some View {
        FlowRow(spacing: 18, centered: false) {
            if let year = show.productionYear { Text(String(year)) }
            if seasons > 0 { Text(seasons == 1 ? "1 stagione" : "\(seasons) stagioni") }
            if let genres = show.genres, !genres.isEmpty { Text(genres.prefix(2).joined(separator: ", ")) }
            if show.status == "Continuing" { Text("In corso") }
        }
        .foregroundStyle(.secondary)
    }
}

/// One episode: its frame, number and title, how long, how far you are, what happens.
struct EpisodeRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    let episode: Movie
    /// The one the big button plays.
    var playing = false
    let play: () -> Void
    let changed: (Movie) -> Void

    var body: some View {
        Button(action: play) {
            HStack(alignment: .top, spacing: 14) {
                still
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(episode.indexNumber.map { "\($0). " } ?? "")\(episode.title)")
                        .font(.body.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        if episode.durationSeconds > 0 { Text(Format.duration(episode.durationSeconds)) }
                        if episode.isWatched { Label("Visto", systemImage: "checkmark").labelStyle(.titleAndIcon) }
                        if Downloads.shared.film(episode.id)?.finished == true { Image(systemName: "arrow.down.circle.fill").accessibilityLabel("Scaricato") }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    if let overview = episode.overview, !overview.isEmpty {
                        Text(overview).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { mark(!episode.isWatched) } label: {
                episode.isWatched ? Label("Segna come non visto", systemImage: "eye.slash") : Label("Segna come visto", systemImage: "checkmark.circle")
            }
            if Downloads.shared.film(episode.id) == nil {
                Button { Task { await Downloads.shared.start(episode, quality: .original, model: model) } } label: {
                    Label("Scarica", systemImage: "arrow.down.to.line")
                }
            }
        }
        .accessibilityHint(episode.canResume ? "Riprende da dove eri" : "Lo fa partire")
    }

    private var still: some View {
        Rectangle()
            .fill(Theme.panel)
            .aspectRatio(16 / 9, contentMode: .fit)
            .frame(width: width == .regular ? 150 : 128)
            .overlay {
                if Demo.isOn, let art = Demo.picture(episode.seriesName ?? "", wide: true) { Image(uiImage: art).resizable().scaledToFill() } else { RemoteImage(url: model.stillURL(episode)) { Color.clear } }
            }
            .overlay(alignment: .bottom) {
                if episode.canResume { ProgressBar(value: episode.progress).padding(6) }
            }
            .overlay {
                if playing { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white).shadow(radius: 6) }
            }
            .clipShape(.rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }

    private func mark(_ watched: Bool) {
        Task { if let updated = try? await model.setWatched(episode, watched) { changed(updated) } }
    }
}

// MARK: - A series to ask for (Sala-server)

/// A series from the catalog: its seasons, what you have of each, and a button to ask for what is missing.
struct CatalogSeriesView: View {
    @Environment(AppModel.self) private var model
    let show: CatalogMovie
    @State private var detail: CatalogSeries?
    @State private var projection = Projection(seat: .film)
    @State private var working: Int?
    @State private var error: String?

    var body: some View {
        FilmPage(id: "tmdb-tv-\(show.tmdbId)", picture: picture, projection: projection) {
            Text(show.title)
                .font(.title(58))
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            FlowRow(spacing: 18, centered: false) {
                Text("Serie")
                if let year = show.year { Text(String(year)) }
                if let genres = detail?.genres, !genres.isEmpty { Text(genres.prefix(2).joined(separator: ", ")) }
                if detail?.inProduction == true { Text("In corso") }
            }
            .foregroundStyle(.secondary)
            if let error { Problem(text: error) }
            if let owned = detail?.inLibrary {
                NavigationLink(value: Movie(id: owned.jellyfinId, name: owned.name, productionYear: owned.year, type: "Series")) {
                    Label("Apri nelle tue serie", systemImage: "tv")
                }
                .buttonStyle(.alt)
            }
            if let overview = show.overview, !overview.isEmpty {
                Text(overview).lineSpacing(4).lineLimit(5).fixedSize(horizontal: false, vertical: true)
            }
            if let detail {
                if !detail.seriesEnabled {
                    Problem(text: "Sala-server non ha ancora una cartella per le serie: aggiungila dalla sua pagina web.")
                }
                let askable = detail.orderedSeasons.filter(\.canAsk)
                if detail.seriesEnabled, askable.count > 1 {
                    Button { Task { await ask(nil) } } label: {
                        Label("Scarica tutto quello che manca", systemImage: "plus")
                    }
                    .buttonStyle(.main)
                    .disabled(working != nil)
                }
                VStack(spacing: 0) {
                    ForEach(detail.orderedSeasons) { season in
                        seasonRow(season, enabled: detail.seriesEnabled)
                        if season.id != detail.orderedSeasons.last?.id { Divider() }
                    }
                }
                .padding(.top, 6)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        } more: {
            EmptyView()
        }
        .navigationDestination(for: CatalogSeasonRoute.self) { CatalogSeasonView(route: $0) }
        .task(id: model.requestsVersion) { await load() }
    }

    private func seasonRow(_ season: CatalogSeries.Season, enabled: Bool) -> some View {
        HStack(spacing: 12) {
            NavigationLink(value: CatalogSeasonRoute(tmdbId: show.tmdbId, title: show.title, season: season.season, name: season.name)) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(season.name).font(.body.weight(.semibold))
                    Text(season.stateText).font(.footnote).foregroundStyle(season.request != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if enabled, season.canAsk {
                Button { Task { await ask(season.season) } } label: {
                    if working == season.season { ProgressView() } else { Text("Scarica") }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(working != nil)
                .accessibilityLabel("Scarica \(season.name)")
            }
        }
        .frame(minHeight: 56)
    }

    private func picture() async -> UIImage? {
        if Demo.isOn { return Demo.picture(show.title, wide: true) }
        guard let url = show.backdropUrl ?? show.posterUrl else { return nil }
        return await ImageStore.shared.image(for: url)
    }

    private func load() async {
        do {
            detail = try await model.serverClient?.series(tmdbId: show.tmdbId)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }

    /// One season, or every season with something missing when `season` is nil.
    private func ask(_ season: Int?) async {
        guard let client = model.serverClient else { return }
        working = season ?? -1
        defer { working = nil }
        do {
            _ = try await client.requestSeries(tmdbId: show.tmdbId, season: season)
            error = nil
            model.requestsVersion += 1
        } catch {
            self.error = model.message(for: error)
        }
    }
}

struct CatalogSeasonRoute: Hashable {
    let tmdbId: Int
    let title: String
    let season: Int
    let name: String
}

/// The episodes of one season on Sala-server, in a system list: which you have, which are coming, which are missing.
struct CatalogSeasonView: View {
    @Environment(AppModel.self) private var model
    let route: CatalogSeasonRoute
    @State private var season: CatalogSeason?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        List {
            if let season {
                if !season.missing.isEmpty {
                    Section {
                        Button {
                            Task { await ask(season.missing) }
                        } label: {
                            Label(season.missing.count == 1 ? "Scarica l'episodio che manca" : "Scarica i \(season.missing.count) episodi che mancano",
                                  systemImage: "plus")
                        }
                        .disabled(working)
                    } footer: {
                        if let error { Text(error).foregroundStyle(.orange) }
                    }
                }
                Section {
                    ForEach(season.episodes) { episode in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(String(episode.episode)).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(episode.title.isEmpty ? "Episodio \(episode.episode)" : episode.title)
                                if let date = episode.airDate { Text(Format.day(date)).font(.footnote).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Text(episode.stateText)
                                .font(.footnote)
                                .foregroundStyle(episode.state == "coming" ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        }
                        .swipeActions {
                            if episode.state == "missing" {
                                Button("Scarica") { Task { await ask([episode.episode]) } }.tint(.accentColor)
                            }
                        }
                    }
                }
            } else if let error {
                ErrorBox(message: error) { Task { await load() } }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("\(route.title) · \(route.name)")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.requestsVersion) { await load() }
    }

    private func load() async {
        do {
            season = try await model.serverClient?.season(tmdbId: route.tmdbId, season: route.season)
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = model.message(for: error)
        }
    }

    private func ask(_ episodes: [Int]) async {
        guard let client = model.serverClient else { return }
        working = true
        defer { working = false }
        do {
            _ = try await client.requestSeries(tmdbId: route.tmdbId, season: route.season, episodes: episodes)
            error = nil
            model.requestsVersion += 1
        } catch {
            self.error = model.message(for: error)
        }
    }
}
