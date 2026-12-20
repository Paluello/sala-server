import SalaKit
import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case home, all, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .all: "Film"
        case .settings: "Impostazioni"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .all: "film.stack"
        case .settings: "gearshape"
        }
    }
}

/// Tabs at the top on iPad (they turn into a sidebar on request), like the Apple TV and Music apps.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var tab: SidebarItem = Demo.isOn ? (Demo.route == "all" ? .all : Demo.route == "settings" ? .settings : .home) : .home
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
