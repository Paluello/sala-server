import SalaKit
import SwiftUI

/// What Home shows: films started and films just added.
@MainActor
@Observable
final class HomeShelf {
    private(set) var resume: [Movie] = []
    private(set) var latest: [Movie] = []
    private(set) var loaded = false
    private(set) var error: String?
    /// Jellyfin cannot be reached: Home shows the films kept on the device.
    private(set) var offline = false
    var latestTitle: String { offline ? "Scaricati" : "Aggiunti di recente" }

    var isEmpty: Bool { resume.isEmpty && latest.isEmpty }

    /// The films that take turns on the iPhone's screen.
    var featured: [Movie] {
        var ids = Set<String>()
        return (resume.prefix(2) + latest).filter { ids.insert($0.id).inserted }.prefix(6).map { $0 }
    }

    /// Films and episodes left halfway, then the next episode of each series being followed: one card per series,
    /// the one started first. Like "Prossimi" in the Apple TV app.
    static func continuing(started: [Movie], upNext: [Movie]) -> [Movie] {
        var series = Set<String>()
        var out: [Movie] = []
        for item in started + upNext {
            if let id = item.seriesId, item.isEpisode {
                guard series.insert(id).inserted else { continue }
            }
            if !out.contains(where: { $0.id == item.id }) { out.append(item) }
        }
        return out
    }

    func load(_ model: AppModel) async {
        guard let client = model.client, let session = model.session else { return }
        do {
            async let r = client.resumeItems(userId: session.userId)
            async let l = client.latestMovies(userId: session.userId)
            let (started, added) = try await (r, l)
            // Without the series' next episodes Home still works: they are a bonus.
            let upNext = (try? await client.nextUp(userId: session.userId, limit: 12)) ?? []
            resume = Self.continuing(started: started, upNext: upNext)
            latest = added
            error = nil
            offline = false
        } catch is CancellationError {
            return   // The tab was left halfway: the .task runs again when it comes back.
        } catch {
            let kept = Downloads.shared.ready.map(\.movieNow)
            if kept.isEmpty {
                self.error = model.message(for: error)
            } else {
                offline = true
                resume = kept.filter(\.canResume)
                latest = kept
                self.error = nil
            }
        }
        loaded = true
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    @State private var shelf = HomeShelf()

    var body: some View {
        Group {
            if width == .regular, let hall = model.homeHall {
                HallHome(shelf: shelf, hall: hall)
            } else {
                FlatHome(shelf: shelf)
            }
        }
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .task(id: model.libraryVersion) {
            await shelf.load(model)
            // Away from the server, Home keeps trying: it fills by itself when the network comes back.
            while !Task.isCancelled, shelf.offline || shelf.error != nil {
                try? await Task.sleep(for: .seconds(15))
                await shelf.load(model)
            }
        }
    }
}

// MARK: - iPad: the hall

struct HallHome: View {
    @Environment(AppModel.self) private var model
    let shelf: HomeShelf
    let hall: Hall
    @State private var projection = Projection(seat: .home)
    @State private var film: Movie?
    @State private var place: Hall.Place = .home
    /// The film with everything Jellyfin knows about it, for its card.
    @State private var details: Movie?

    var body: some View {
        ZStack {
            Color.black
            HallView(hall: hall)
                .modifier(RunsHall(hall: hall))
                .accessibilityRepresentation { posterButtons }
            if !projection.leaving { overlay.transition(.opacity) }
            SlowOpening(projection: projection)
        }
        .ignoresSafeArea()
        #if os(iOS)
        .toolbarVisibility(projection.leaving ? .hidden : .automatic, for: .tabBar)
        #endif
        .onAppear {
            hall.onPoster = { id in putOnScreen(id) }
            hall.onScreen = { place == .home ? go(.film) : go(.home) }
            hall.onTurn = { go($0) }
            projection.hall = hall
            if hall.place != place, !projection.leaving { hall.go(place) }   // left on a wall, found again on the screen
            if let film { light(film) }
        }
        .onChange(of: shelf.resume, initial: true) { shelfChanged() }
        .onChange(of: shelf.latest) { shelfChanged() }
        .onChange(of: model.playing == nil) { _, closed in
            guard closed, projection.leaving else { return }
            place = .home
            projection.closed(model: model)
        }
        .onChange(of: model.curtainAgain) {
            go(.home)
            hall.closeCurtain()
            Task { try? await Task.sleep(for: .seconds(0.9)); hall.openCurtain() }
        }
        .task(id: "\(film?.id ?? "")\(place == .film)\(model.libraryVersion)") {
            guard place == .film, let film, let client = model.client, let session = model.session else { return }
            details = try? await client.movie(userId: session.userId, id: film.id)
        }
        .onExitCommandIfPossible { if place != .home { go(.home) } }
    }

    // MARK: Texts over the hall

    @ViewBuilder private var overlay: some View {
        if let error = shelf.error, shelf.isEmpty {
            ErrorBox(message: error) { Task { await shelf.load(model) } }
        } else if shelf.loaded, shelf.isEmpty {
            ContentUnavailableView("Nessun film", systemImage: "film",
                                   description: Text("La libreria film di Jellyfin è vuota. Da Aggiungi ne trovi uno."))
        } else if let film {
            switch place {
            case .left, .right: wallTexts
            case .film:
                FilmPanel { MovieInfo(movie: details?.id == film.id ? details! : film, projection: projection) }
                Button { go(.home) } label: {
                    Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44)
                        .contentShape(.circle).glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Torna alla sala")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(24)
                .padding(.top, AppModel.titleBar)
            default: homeTexts(film)
            }
        }
    }

    private func homeTexts(_ film: Movie) -> some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            ZStack(alignment: .bottom) {
                EllipticalGradient(stops: [.init(color: .black.opacity(0.86), location: 0), .init(color: .black.opacity(0.5), location: 0.55), .init(color: .clear, location: 1)],
                                   center: .bottom, startRadiusFraction: 0, endRadiusFraction: 1)
                    .frame(width: geo.size.width * 1.5, height: geo.size.height * 0.46)
                    .frame(width: geo.size.width)
                    .allowsHitTesting(false)
                VStack(spacing: 12) {
                    Text(film.shelfTitle)
                        .font(.title(wide ? 62 : 76))
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    EpisodeLine(movie: film)
                    FilmFacts(movie: film)
                    Remaining(movie: film)
                    HStack(spacing: 12) {
                        Button { projection.start(film, fromStart: false, model: model) } label: {
                            Label(film.canResume ? "Riprendi" : "Guarda", systemImage: "play.fill")
                        }
                        .buttonStyle(.main)
                        Button("Scheda") { go(.film) }.buttonStyle(.alt)
                    }
                    .padding(.top, 8)
                    if let error = projection.error { Problem(text: error) }
                }
                .id(film.id)
                .transition(.opacity)
                .frame(width: min(640, geo.size.width * 0.86))
                .padding(.bottom, wide ? 44 : 150)
                HStack {
                    if !shelf.resume.isEmpty {
                        side("Continua a guardare", "chevron.left", leading: true) { go(.left) }
                    }
                    Spacer()
                    if !shelf.latest.isEmpty {
                        side(shelf.latestTitle, "chevron.right", leading: false) { go(.right) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, wide ? 44 : 52)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .bottom)
        }
    }

    private func side(_ title: String, _ icon: String, leading: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if leading { Image(systemName: icon) }
                Text(title)
                if !leading { Image(systemName: icon) }
            }
            .font(.body.weight(.semibold))
            .frame(minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    #if os(macOS)
    private static let wallHint = "Fai clic su una locandina: va sullo schermo."
    #else
    private static let wallHint = "Tocca una locandina: va sullo schermo."
    #endif

    private var wallTexts: some View {
        VStack(spacing: 10) {
            Text(Self.wallHint).foregroundStyle(.secondary)
            Button { go(.home) } label: {
                HStack(spacing: 8) {
                    if place == .right { Image(systemName: "chevron.left") }
                    Text("Torna allo schermo")
                    if place == .left { Image(systemName: "chevron.right") }
                }
            }
            .buttonStyle(.alt)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 44)
    }

    /// The posters on the walls, for whoever listens to the page instead of looking at it.
    private var posterButtons: some View {
        VStack {
            ForEach(shelf.resume.prefix(Hall.wallLimit)) { movie in
                Button("\(movie.fullTitle), \(Format.remaining(movie))") { putOnScreen(movie.id) }
            }
            ForEach(shelf.latest.prefix(Hall.wallLimit)) { movie in
                Button("\(movie.title), \(shelf.latestTitle.lowercased())") { putOnScreen(movie.id) }
            }
        }
    }

    // MARK: What happens

    private func go(_ next: Hall.Place) {
        guard !projection.leaving, film != nil else { return }
        projection.error = nil
        hall.go(next)
        withAnimation(.easeOut(duration: 0.35)) { place = next }
    }

    private func putOnScreen(_ id: String) {
        guard let movie = (shelf.resume + shelf.latest).first(where: { $0.id == id }) else { return }
        withAnimation(.easeOut(duration: 0.35)) { film = movie }
        light(movie)
        go(.home)
    }

    private func shelfChanged() {
        let all = shelf.resume + shelf.latest
        film = all.first { $0.id == film?.id } ?? all.first
        guard let film else { return }
        light(film)
        hall.hang(shelf.resume.map { .init(id: $0.id, progress: $0.progress) }, title: "Continua a guardare", on: .left)
        hall.hang(shelf.latest.map { .init(id: $0.id, progress: $0.canResume ? $0.progress : 0) }, title: shelf.latestTitle, on: .right)
        for movie in all where hall.needsArt(movie.id) {
            Task { if let art = await model.poster(of: movie) { hall.setArt(art, for: movie.id) } }
        }
        demoPlace()
    }

    private func light(_ movie: Movie) {
        Task {
            let image = await model.picture(of: movie)
            guard film?.id == movie.id else { return }
            hall.show(image, id: movie.id)
            if let image { withAnimation(.easeOut(duration: 0.5)) { model.light = PictureLight(image).tint } }
            // The film is on the screen: now the curtain may open.
            try? await Task.sleep(for: .seconds(0.35))
            hall.openCurtain()
        }
    }

    /// Screenshots: go straight to a wall or to a film's card.
    private func demoPlace() {
        guard Demo.isOn, place == .home else { return }
        if Demo.route == "movie" {
            if let id = Demo.value(after: "-SalaDemoMovie") { putOnScreen(id) }
            go(.film)
        }
        if let wall = Demo.value(after: "-SalaDemoWall") { go(wall == "left" ? .left : .right) }
    }
}

private extension View {
    /// Esc on a keyboard goes back to the screen.
    func onExitCommandIfPossible(_ action: @escaping () -> Void) -> some View {
        background { Button("", action: action).keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
}

// MARK: - iPhone: the screen in your hand

struct FlatHome: View {
    @Environment(AppModel.self) private var model
    let shelf: HomeShelf
    @State private var projection = Projection(seat: .home)
    @State private var shown: String?
    @State private var pictures: [String: UIImage] = [:]

    private var film: Movie? { shelf.featured.first { $0.id == shown } ?? shelf.featured.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let film {
                    hero(film)
                    if !shelf.resume.isEmpty { PosterRow(title: "Continua a guardare", movies: shelf.resume) }
                    if !shelf.latest.isEmpty { PosterRow(title: shelf.latestTitle, movies: shelf.latest) }
                } else if let error = shelf.error {
                    ErrorBox(message: error) { Task { await shelf.load(model) } }.padding(.top, 160)
                } else if shelf.loaded {
                    ContentUnavailableView("Nessun film", systemImage: "film",
                                           description: Text("La libreria film di Jellyfin è vuota. Con il + in basso ne aggiungi uno."))
                        .padding(.top, 160)
                } else {
                    HomeSkeleton()
                }
            }
            .padding(.bottom, 30)
        }
        .background(Color.black)
        .overlay { SlowOpening(projection: projection) }
        .refreshable { await shelf.load(model) }
        .onChange(of: model.playing == nil) { _, closed in if closed { projection.closed(model: model) } }
        .task(id: shelf.featured.map(\.id)) {
            for movie in shelf.featured where pictures[movie.id] == nil {
                pictures[movie.id] = await model.picture(of: movie)
                light()
            }
        }
        .onChange(of: shown) { light() }
        .onAppear { light() }
        .sensoryFeedback(.selection, trigger: shown)
    }

    private func light() {
        guard let film, let image = pictures[film.id] else { return }
        withAnimation(.easeOut(duration: 0.4)) { model.light = PictureLight(image).tint }
    }

    private func hero(_ film: Movie) -> some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(shelf.featured) { movie in
                        NavigationLink(value: movie) { FlatScreen(image: pictures[movie.id]) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(movie.title)
                            .containerRelativeFrame(.horizontal)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shown)
            .frame(maxWidth: 700)

            VStack(spacing: 9) {
                Text(film.shelfTitle)
                    .font(.title(46))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                EpisodeLine(movie: film)
                FilmFacts(movie: film)
                Remaining(movie: film)
                HStack(spacing: 12) {
                    Button { projection.start(film, fromStart: false, model: model) } label: {
                        Label(film.canResume ? "Riprendi" : "Guarda", systemImage: "play.fill")
                    }
                    .buttonStyle(.main)
                    NavigationLink("Scheda", value: film).buttonStyle(.alt)
                }
                .padding(.top, 7)
                if let error = projection.error { Problem(text: error) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .id(film.id)
            .transition(.opacity)

            if shelf.featured.count > 1 { dots(film).padding(.top, 6) }
            SeatRows().frame(height: 84).padding(.top, 2)
        }
        .animation(.easeOut(duration: 0.25), value: film.id)
        .padding(.top, 12)
        .background(alignment: .top) { LightSpill(image: pictures[film.id]) }
    }

    private func dots(_ film: Movie) -> some View {
        HStack(spacing: 0) {
            ForEach(shelf.featured) { movie in
                let on = movie.id == film.id
                Button { withAnimation { shown = movie.id } } label: {
                    Circle()
                        .fill(.white.opacity(on ? 1 : 0.3))
                        .frame(width: 8, height: 8)
                        .frame(width: 18, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(movie.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// The rows of seats in front of the screen, lit by the film.
struct SeatRows: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let light = model.light
        Canvas { context, size in
            for (row, bottom, seat, opacity) in [(0, 0.74, 40.0, 0.55), (1, 1.0, 54.0, 1.0)] {
                let y = size.height * bottom
                var path = Path()
                var x = -seat * (row == 1 ? 0.4 : 0.1)
                while x < size.width + seat {
                    path.addPath(Path(roundedRect: CGRect(x: x + 2, y: y - seat * 0.92, width: seat - 4, height: seat * 1.4),
                                      cornerSize: CGSize(width: seat * 0.27, height: seat * 0.25)))
                    x += seat
                }
                var layer = context
                layer.opacity = opacity
                layer.clip(to: Path(CGRect(x: 0, y: 0, width: size.width, height: y)))
                let rim = Color(red: 0.55, green: 0.09, blue: 0.15).mix(with: light, by: 0.55)
                layer.fill(path, with: .linearGradient(
                    Gradient(stops: [.init(color: rim, location: 0), .init(color: Color(red: 0.48, green: 0.08, blue: 0.13), location: 0.07),
                                     .init(color: Color(red: 0.21, green: 0.03, blue: 0.06), location: 0.45), .init(color: Color(red: 0.05, green: 0.01, blue: 0.01), location: 1)]),
                    startPoint: CGPoint(x: 0, y: y - seat * 0.92), endPoint: CGPoint(x: 0, y: y)))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct PosterRow: View {
    let title: String
    let movies: [Movie]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal, 16).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(movies) { movie in
                        NavigationLink(value: movie) { PosterCell(movie: movie).frame(width: 136) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollClipDisabled()
        }
    }
}

/// The shape of Home while it loads.
struct HomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            RoundedRectangle(cornerRadius: 5).fill(Theme.panel).aspectRatio(16 / 9, contentMode: .fit).padding(.horizontal, 10)
            RoundedRectangle(cornerRadius: 6).fill(Theme.panel).frame(width: 240, height: 40).frame(maxWidth: .infinity)
            HStack(spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 7).fill(Theme.panel).frame(width: 136, height: 204)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 16)
            .padding(.top, 80)
        }
        .padding(.top, 12)
        .clipped()
        .modifier(Pulse())
        .accessibilityLabel("Caricamento")
    }
}
