#if os(macOS)
import SalaKit
import SwiftUI

/// The Mac window: the pages under a row of names in the title bar, and the film over everything.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var allPath = NavigationPath()
    @State private var seriesPath = NavigationPath()

    var body: some View {
        @Bindable var model = model
        ZStack {
            page
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("Sezione", selection: $model.tab) {
                            ForEach(SidebarItem.onMac) { item in
                                Text(item == .requests && model.activeRequests > 0 ? "\(item.title) (\(model.activeRequests))" : item.title).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
                .toolbarBackgroundVisibility(model.tab == .home ? .hidden : .automatic, for: .windowToolbar)
                .toolbarVisibility(model.playing == nil ? .automatic : .hidden, for: .windowToolbar)
                .disabled(model.playing != nil)
                .accessibilityHidden(model.playing != nil)
            if let request = model.playing, let client = model.client {
                PlayerScreen(request: request, client: client)
                    .id(request.id)
                    .transition(.opacity)
            }
        }
        .task { await model.countRequests() }
        .task { await Downloads.shared.sync(model) }
        .task {
            guard Demo.plays, let film = try? await model.client?.movie(userId: "demo", id: Demo.value(after: "-SalaDemoItem") ?? "f01") else { return }
            model.present(try? await model.playback(of: film, fromStart: Demo.file != nil), animated: false)
        }
    }

    @ViewBuilder private var page: some View {
        switch model.tab {
        case .home: NavigationStack { HomeView().movieDestination().navigationTitle("") }
        case .all: NavigationStack(path: $allPath) { AllMoviesView().movieDestination() }
        case .series:
            NavigationStack(path: $seriesPath) { AllSeriesView().movieDestination() }
                .task {
                    // Screenshots: `-SalaDemoRoute show` opens a series' page.
                    if Demo.isOn, Demo.route == "show", seriesPath.isEmpty {
                        seriesPath.append(Movie(id: "s01", name: "Il porto di vetro", type: "Series"))
                    }
                }
        case .discover: NavigationStack { DiscoverView().movieDestination() }
        case .requests: NavigationStack { RequestsView() }
        case .settings: NavigationStack { SettingsView() }
        }
    }
}

extension SidebarItem {
    static let onMac: [SidebarItem] = [.home, .all, .series, .discover, .requests, .settings]
}

/// The menu bar: the pages with ⌘1, ⌘2…, and Impostazioni with ⌘, as in every Mac app.
struct MacCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Impostazioni…") { model.tab = .settings }
                .keyboardShortcut(",")
                .disabled(blocked)
        }
        CommandGroup(replacing: .newItem) {}
        CommandMenu("Vai") {
            ForEach(Array(SidebarItem.onMac.enumerated()), id: \.element) { index, item in
                Button(item.title) { model.tab = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            .disabled(blocked)
        }
    }

    private var blocked: Bool { model.playing != nil || model.session == nil }
}

/// What the keyboard and the mouse do while a film plays.
struct PlayerKeys: ViewModifier {
    let playPause: () -> Void
    let skip: (Double) -> Void
    let escape: () -> Void
    let moved: () -> Void
    @State private var monitor: Any?
    @State private var last = CGPoint.zero

    func body(content: Content) -> some View {
        content
            .onContinuousHover(coordinateSpace: .global) { phase in
                guard case .active(let point) = phase, abs(point.x - last.x) + abs(point.y - last.y) > 2 else { return }
                last = point
                moved()
            }
            .onAppear {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return event }
                    return MainActor.assumeIsolated { handle(event.keyCode) } ? nil : event
                }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
                NSCursor.setHiddenUntilMouseMoves(false)
            }
    }

    private func handle(_ key: UInt16) -> Bool {
        switch key {
        case 49: playPause()
        case 123: skip(-10)
        case 124: skip(30)
        case 3: Self.toggleFullScreen()
        case 53: escape()
        default: return false
        }
        return true
    }

    @MainActor static var isFullScreen: Bool { NSApp.keyWindow?.styleMask.contains(.fullScreen) == true }
    @MainActor static func toggleFullScreen() { NSApp.keyWindow?.toggleFullScreen(nil) }
}
#endif
