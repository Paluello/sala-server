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
        case .discover: "plus.magnifyingglass"
        case .requests: "arrow.down.circle"
        case .settings: "gearshape"
        }
    }
}

/// Tabs at the top on iPad (they turn into a sidebar on request), like the Apple TV and Music apps.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: SidebarItem = Demo.isOn ? (SidebarItem(rawValue: Demo.route) ?? .home) : .home
    @State private var homePath = NavigationPath()
    @State private var allPath = NavigationPath()

    var body: some View {
        TabView(selection: $tab) {
            Tab(SidebarItem.home.title, systemImage: SidebarItem.home.icon, value: .home) {
                NavigationStack(path: $homePath) {
                    HomeView().movieDestination()
                }
                .task {
                    if Demo.isOn, Demo.route == "movie", homePath.isEmpty, let client = model.client,
                       let movie = try? await client.movie(userId: "demo", id: Demo.value(after: "-SalaDemoMovie") ?? "f01") {
                        homePath.append(movie)
                    }
                }
            }
            Tab(SidebarItem.all.title, systemImage: SidebarItem.all.icon, value: .all) {
                NavigationStack(path: $allPath) {
                    AllMoviesView().movieDestination()
                }
            }
            Tab(SidebarItem.discover.title, systemImage: SidebarItem.discover.icon, value: .discover) {
                NavigationStack { DiscoverView() }
            }
            Tab(SidebarItem.requests.title, systemImage: SidebarItem.requests.icon, value: .requests) {
                NavigationStack { RequestsView() }
            }
            .badge(model.activeRequests)
            Tab(SidebarItem.settings.title, systemImage: SidebarItem.settings.icon, value: .settings) {
                NavigationStack { SettingsView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }
}

extension View {
    func movieDestination() -> some View {
        navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
    }
}
