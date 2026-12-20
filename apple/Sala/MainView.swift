import SalaKit
import SwiftUI

enum SidebarItem: String, Hashable, CaseIterable, Identifiable {
    case home, all, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .all: "Tutti i film"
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

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var section: SidebarItem? = Demo.isOn ? (Demo.route == "all" ? .all : Demo.route == "settings" ? .settings : .home) : .home
    @State private var homePath = NavigationPath()
    @State private var allPath = NavigationPath()

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $section) { item in
                Label(item.title, systemImage: item.icon).tag(item)
            }
            .navigationTitle("Sala")
        } detail: {
            switch section ?? .home {
            case .home:
                NavigationStack(path: $homePath) {
                    HomeView().movieDestination()
                }
                .task {
                    if Demo.isOn, Demo.route == "movie", homePath.isEmpty, let client = model.client,
                       let movie = try? await client.movie(userId: "demo", id: Demo.value(after: "-SalaDemoMovie") ?? "f01") {
                        homePath.append(movie)
                    }
                }
            case .all:
                NavigationStack(path: $allPath) {
                    AllMoviesView().movieDestination()
                }
            case .settings:
                NavigationStack { SettingsView() }
            }
        }
    }
}

extension View {
    func movieDestination() -> some View {
        navigationDestination(for: Movie.self) { MovieDetailView(movie: $0) }
    }
}
