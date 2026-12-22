import SalaKit
import SwiftUI

/// Starts and stops a hall with the page that shows it: never drawn behind the player, another tab or a closed app.
struct RunsHall: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let hall: Hall
    @State private var visible = false

    func body(content: Content) -> some View {
        content
            .onAppear { visible = true; update() }
            .onDisappear { visible = false; update() }
            .onChange(of: phase) { update() }
            .onChange(of: model.playing?.id) { update() }
            .onChange(of: reduceMotion) { update() }
            .onChange(of: model.hallFollows) { update() }
    }

    private func update() {
        hall.still = reduceMotion
        hall.follows = model.hallFollows
        hall.isRunning = visible && phase != .background && model.playing == nil
    }
}

/// Walks the camera to the screen, opens the player, and walks back when the film is closed.
@MainActor
@Observable
final class Projection {
    /// True from the tap on "Guarda" until the camera is back: the page's texts step aside.
    private(set) var leaving = false
    var error: String?
    /// The server is taking its time to say where the film is: the page offers a way back.
    private(set) var isSlow = false
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// The hall of this page; nil where the page is flat.
    var hall: Hall?
    /// Where the camera stands on this page.
    let seat: Hall.Place

    init(seat: Hall.Place) { self.seat = seat }

    func start(_ movie: Movie, fromStart: Bool, model: AppModel) {
        guard !leaving, model.playing == nil else { return }
        error = nil
        withAnimation(.easeOut(duration: 0.3)) { leaving = true }
        hall?.go(.full, pace: 2.7)
        opening = Task {
            let slow = Task { try await Task.sleep(for: .seconds(2.5)); withAnimation { isSlow = true } }
            defer { slow.cancel(); isSlow = false; opening = nil }
            do {
                async let request = model.playback(of: movie, fromStart: fromStart)
                if hall != nil { try await Task.sleep(for: .seconds(1.3)) }
                let ready = try await request
                try Task.checkCancellation()
                model.present(ready, animated: hall == nil)
            } catch {
                if !(error is CancellationError) { self.error = model.message(for: error) }
                hall?.go(seat)
                withAnimation(.easeOut(duration: 0.3)) { leaving = false }
            }
        }
    }

    func cancel() { opening?.cancel() }

    func closed(model: AppModel) {
        guard leaving else { return }
        hall?.go(model.leftFrom, cut: true)
        hall?.go(seat, pace: 3)
        withAnimation(.easeOut(duration: 0.5).delay(hall == nil ? 0 : 0.5)) { leaving = false }
    }
}

/// While a film is slow to open: what is happening, and a way back.
struct SlowOpening: View {
    let projection: Projection

    var body: some View {
        if projection.isSlow {
            VStack(spacing: 14) {
                ProgressView().controlSize(.large).tint(.white)
                Text("Il server ci mette un po' a rispondere.")
                Button("Annulla") { projection.cancel() }.buttonStyle(.alt)
            }
            .padding(24)
            .background(.regularMaterial, in: .rect(cornerRadius: 26))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }
}

/// Title, facts and what is left to watch: the same block on Home and on a film's page.
struct FilmFacts: View {
    let movie: Movie
    var centered = true

    var body: some View {
        FlowRow(spacing: 18, centered: centered) {
            if let year = movie.productionYear { Text(String(year)) }
            if movie.durationSeconds > 0 { Text(Format.duration(movie.durationSeconds)) }
            if let genres = movie.genres, !genres.isEmpty { Text(genres.prefix(2).joined(separator: ", ")) }
            if !centered, let rating = movie.officialRating { Badge(text: rating) }
        }
        .foregroundStyle(.secondary)
    }
}

struct Remaining: View {
    let movie: Movie

    var body: some View {
        if movie.canResume {
            HStack(spacing: 12) {
                ProgressBar(value: movie.progress).frame(width: 150)
                Text(Format.remaining(movie)).font(.callout)
            }
        }
    }
}

/// Words side by side that go to a new line when there is no room.
struct FlowRow: Layout {
    var spacing: CGFloat = 12
    var line: CGFloat = 4
    var centered = false

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [[(Int, CGSize)]] {
        var rows: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for (i, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append((i, size))
            x += size.width + spacing
        }
        return rows
    }

    private func width(_ row: [(Int, CGSize)]) -> CGFloat { row.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(max(0, row.count - 1)) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(proposal.width ?? .infinity, subviews)
        let height = rows.reduce(0) { $0 + ($1.map(\.1.height).max() ?? 0) } + line * CGFloat(max(0, rows.count - 1))
        return CGSize(width: rows.map(width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            let height = row.map(\.1.height).max() ?? 0
            var x = bounds.minX + (centered ? (bounds.width - width(row)) / 2 : 0)
            for (i, size) in row {
                subviews[i].place(at: CGPoint(x: x, y: y + (height - size.height) / 2), proposal: .init(size))
                x += size.width + spacing
            }
            y += height + line
        }
    }
}

/// The page of one film. On iPad it is a seat further to the side in the hall, with the film's card beside the screen;
/// on iPhone the screen lies at the top and its light falls on the page.
struct FilmPage<Info: View, More: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var width
    let id: String
    let picture: () async -> UIImage?
    let projection: Projection
    @ViewBuilder var info: () -> Info
    @ViewBuilder var more: () -> More
    @State private var image: UIImage?

    var body: some View {
        Group {
            if width == .regular, AppModel.hasHall {
                ZStack {
                    Color.black
                    if let hall = projection.hall {
                        HallView(hall: hall).accessibilityHidden(true).modifier(RunsHall(hall: hall))
                    }
                    FilmPanel(info: info)
                        .opacity(projection.leaving ? 0 : 1)
                }
                .ignoresSafeArea()
                .onAppear {
                    guard projection.hall == nil, let new = Hall() else { return }
                    new.go(.film, cut: true)
                    if let image { new.show(image, id: id, cut: true) }
                    projection.hall = new
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        FlatScreen(image: image).padding(.top, 8)
                        VStack(alignment: .leading, spacing: 14) { info() }
                            .padding(.horizontal, 16)
                            .padding(.top, 22)
                            .padding(.bottom, 32)
                        more()
                    }
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 30)
                    .background(alignment: .top) { LightSpill(image: image) }
                }
                .background(Color.black)
                .onAppear { projection.hall = nil }
            }
        }
        .overlay { SlowOpening(projection: projection) }
        .onChange(of: model.playing == nil) { _, closed in if closed { projection.closed(model: model) } }
        #if os(iOS)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarVisibility(projection.leaving ? .hidden : .automatic, for: .navigationBar)
        .toolbarVisibility(projection.leaving && projection.hall != nil ? .hidden : .automatic, for: .tabBar)
        #endif
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: id) {
            let loaded = await picture()
            image = loaded
            projection.hall?.show(loaded, id: id, cut: true)
            if let loaded { withAnimation(.easeOut(duration: 0.4)) { model.light = PictureLight(loaded).tint } }
        }
    }
}

/// The film's card in the hall: beside the screen, or under it when the iPad stands upright.
struct FilmPanel<Info: View>: View {
    @ViewBuilder var info: () -> Info

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            ZStack(alignment: wide ? .trailing : .bottom) {
                LinearGradient(stops: wide ? [.init(color: .clear, location: 0.48), .init(color: .black.opacity(0.82), location: 0.66)]
                                           : [.init(color: .clear, location: 0.42), .init(color: .black.opacity(0.78), location: 0.56)],
                               startPoint: wide ? .leading : .top, endPoint: wide ? .trailing : .bottom)
                    .allowsHitTesting(false)
                ViewThatFits(in: .vertical) {
                    content
                    ScrollView { content.padding(.vertical, 24) }.scrollIndicators(.hidden)
                }
                .frame(width: wide ? min(400, geo.size.width * 0.34) : geo.size.width - 104)
                .padding(.trailing, wide ? 48 : 0)
                .padding(.top, wide ? 84 : 0)
                .padding(.bottom, wide ? 24 : 40)
                .frame(maxHeight: wide ? .infinity : geo.size.height * 0.5, alignment: wide ? .center : .top)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) { info() }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The screen on iPhone: the picture in 16:9, as it will play.
struct FlatScreen: View {
    let image: UIImage?

    var body: some View {
        Color.black
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) }
            }
            .clipShape(.rect(cornerRadius: 5))
            .padding(.horizontal, 10)
            .animation(.easeOut(duration: 0.3), value: image)
            .accessibilityHidden(true)
    }
}

/// The light the screen throws on the page around it.
struct LightSpill: View {
    let image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 560, height: 680)
                    .blur(radius: 60, opaque: true)
                    .mask(RadialGradient(colors: [.black, .clear], center: UnitPoint(x: 0.5, y: 0.47), startRadius: 40, endRadius: 280))
                    .opacity(0.62)
                    .id(ObjectIdentifier(image))
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 680)
        .animation(.easeInOut(duration: 0.5), value: image)
        .offset(y: -210)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
