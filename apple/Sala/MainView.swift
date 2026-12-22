import SalaKit
import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case home, all, discover, requests, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .all: "Film"
        case .discover: "Aggiungi"
        case .requests: "In arrivo"
        case .settings: "Impostazioni"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .all: "film.stack"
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
            Tab(SidebarItem.requests.title, systemImage: SidebarItem.requests.icon, value: .requests) {
                NavigationStack { RequestsView() }
            }
            .badge(model.activeRequests)
            Tab(SidebarItem.settings.title, systemImage: SidebarItem.settings.icon, value: .settings) {
                NavigationStack { SettingsView() }
            }
            // "Aggiungi" is for films you do not have: it sits apart at the end of the bar with a plus.
            // The magnifying glass is only in Film, where you look among your own.
            Tab(SidebarItem.discover.title, systemImage: SidebarItem.discover.icon, value: .discover, role: .search) {
                NavigationStack { DiscoverView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // An open sidebar would cover a side of the hall.
        .defaultAdaptableTabBarPlacement(.tabBar)
        .fullScreenCover(item: $model.playing) { request in
            if let client = model.client { PlayerScreen(request: request, client: client) }
        }
        .task { await model.countRequests() }
        .task { await Downloads.shared.sync(model) }
        .task {
            guard Demo.plays, let film = try? await model.client?.movie(userId: "demo", id: "f01") else { return }
            model.present(try? await model.playback(of: film, fromStart: false), animated: false)
        }
    }
}
#endif

extension View {
    func movieDestination() -> some View {
        navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
    }
}
