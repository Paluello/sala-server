import AVFoundation
import SwiftUI

@main
struct SalaApp: App {
    @State private var model = AppModel()

    init() {
        // Posters and backdrops come back often: keep them on disk.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task { AppModel.applyDemoOrientation() }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.session == nil {
            LoginView()
        } else {
            MainView()
        }
    }
}
