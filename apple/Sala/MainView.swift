import SalaKit
import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case home, all, series, discover, requests, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .all: "Film"
        case .series: "Serie"
        case .discover: "Aggiungi"
        case .requests: "In arrivo"
        case .settings: "Impostazioni"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .all: "film.stack"
        case .series: "tv"
        case .discover: "plus"
        case .requests: "arrow.down.circle"
        case .settings: "gearshape"
        }
    }
}

#if os(iOS)
/// Tabs at the top on iPad (they turn into a sidebar on request), like the Apple TV and Music apps.
/// Settings are a tab of their own, never a button on Home.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var homePath = NavigationPath()
    @State private var allPath = NavigationPath()
    @State private var seriesPath = NavigationPath()

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.tab) {
            Tab(SidebarItem.home.title, systemImage: SidebarItem.home.icon, value: .home) {
                NavigationStack(path: $homePath) {
                    HomeView().movieDestination()
                }
                .task {
                    if Demo.isOn, Demo.route == "movie", homePath.isEmpty, let client = model.client,
                       !AppModel.hasHall, let movie = try? await client.movie(userId: "demo", id: Demo.value(after: "-SalaDemoMovie") ?? "f01") {
                        homePath.append(movie)
                    }
                }
            }
            Tab(SidebarItem.all.title, systemImage: SidebarItem.all.icon, value: .all) {
                NavigationStack(path: $allPath) {
                    AllMoviesView().movieDestination()
                }
            }
            Tab(SidebarItem.series.title, systemImage: SidebarItem.series.icon, value: .series) {
                NavigationStack(path: $seriesPath) {
                    AllSeriesView().movieDestination()
                }
                .task {
                    // Screenshots: `-SalaDemoRoute show` opens a series' page.
                    if Demo.isOn, Demo.value(after: "-SalaDemoShow") != nil || Demo.route == "show", seriesPath.isEmpty {
                        seriesPath.append(Movie(id: Demo.value(after: "-SalaDemoShow") ?? "s01", name: "Il porto di vetro", type: "Series"))
                    }
                }
            }
            Tab(SidebarItem.requests.title, systemImage: SidebarItem.requests.icon, value: .requests) {
                NavigationStack { RequestsView() }
            }
            .badge(model.activeRequests)
            Tab(SidebarItem.settings.title, systemImage: SidebarItem.settings.icon, value: .settings) {
                NavigationStack { SettingsView() }
            }
            // "Aggiungi" is for titles you do not have: it sits apart at the end of the bar with a plus.
            // The magnifying glass is only in Film and Serie, where you look among your own.
            // iPhone shows five tabs at most: there "Aggiungi" is the + at the top of Film and Serie.
            if !AppModel.isPhone {
                Tab(SidebarItem.discover.title, systemImage: SidebarItem.discover.icon, value: .discover, role: .search) {
                    NavigationStack { DiscoverView().movieDestination() }
                }
            }
        }
        .sheet(isPresented: $model.adding) {
            NavigationStack {
                DiscoverView().movieDestination()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fine") { model.adding = false } } }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // An open sidebar would cover a side of the hall.
        .defaultAdaptableTabBarPlacement(.tabBar)
        .fullScreenCover(item: $model.playing) { request in
            if let client = model.client {
                // A new request (the next episode) is a new screen: nothing of the closed player may stay behind.
                PlayerScreen(request: request, client: client).id(request.id)
            }
        }
        .task { await model.countRequests() }
        .task { await Downloads.shared.sync(model) }
        .task {
            guard Demo.plays, let film = try? await model.client?.movie(userId: "demo", id: Demo.value(after: "-SalaDemoItem") ?? "f01") else { return }
            model.present(try? await model.playback(of: film, fromStart: false), animated: false)
        }
    }
}
#endif

extension View {
    /// A film opens its page; a series, a season or an episode opens the series' page.
    func movieDestination() -> some View {
        navigationDestination(for: Movie.self) { item in
            if item.isSeries || item.isEpisode || item.isSeason {
                SeriesDetailView(seriesId: item.isSeries ? item.id : (item.seriesId ?? item.id), opened: item)
            } else {
                MovieDetailView(movie: item)
            }
        }
    }
}

/// iPhone: the + at the top of Film and Serie that opens "Aggiungi".
struct AddButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.add() } label: { Label("Aggiungi", systemImage: "plus") }
    }
}
