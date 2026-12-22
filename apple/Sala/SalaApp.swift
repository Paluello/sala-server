import AVFoundation
import SalaKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

@main
struct SalaApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(SalaDelegate.self) private var delegate
    #else
    @UIApplicationDelegateAdaptor(SalaDelegate.self) private var delegate
    #endif
    @State private var model = AppModel()

    init() {
        // Posters and backdrops come back often: keep them on disk.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
    }

    var body: some Scene {
        #if os(macOS)
        Window("Sala", id: "sala") {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .formStyle(.grouped)
                .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1360, height: 850)
        .windowStyle(.hiddenTitleBar)
        .commands { MacCommands(model: model) }
        #else
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
        }
        #endif
    }
}

#if os(iOS)
/// The iPhone is held upright, except while a film plays: then the picture turns to fill it.
final class SalaDelegate: NSObject, UIApplicationDelegate {
    @MainActor static var watching = false

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Downloads.shared.wakeDone = completionHandler
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .all }
        return Self.watching ? .landscape : .portrait
    }

    @MainActor static func turnPhone(watching: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone, self.watching != watching else { return }
        self.watching = watching
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            scene.windows.forEach { window in
                var top = window.rootViewController
                while let controller = top {
                    controller.setNeedsUpdateOfSupportedInterfaceOrientations()
                    top = controller.presentedViewController
                }
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: watching ? .landscape : .portrait)) { _ in }
        }
    }
}
#endif

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var model = model
        Group {
            if Demo.isOn, Demo.route == "connection" {
                NavigationStack { ConnectionView() }
            } else if Demo.isOn, Demo.route == "pair" {
                NavigationStack { PairView() }
            } else if model.homeSession == nil {
                LoginView()
            } else {
                MainView()
            }
        }
        .sheet(item: $model.invite) { invite in
            NavigationStack { PairView(invite: invite) }
        }
        // The QR of Sala-server's /pair page, read with the Camera.
        .onOpenURL { url in
            if let invite = SalaBridge.PairInvite(url.absoluteString) { model.invite = invite }
        }
        .onChange(of: phase) { old, new in
            if new == .active, !Demo.isOn { model.cameBack() }
        }
    }
}
