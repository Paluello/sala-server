import SalaKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// A poster with a fixed 2:3 shape, so the grid never jumps while images load.
struct PosterImage: View {
    let url: URL?
    var title: String = ""
    /// The copy kept with a downloaded film: it needs no network.
    var local: UIImage? = nil

    var body: some View {
        Rectangle()
            .fill(Theme.panel)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let local { Image(uiImage: local).resizable().scaledToFill() } else if Demo.isOn { DemoArt(title: title) } else {
                    RemoteImage(url: url) {
                        Text(title)
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 10))
    }
}

/// Keeps decoded images in memory and tries a second time when the network drops one,
/// so posters do not go blank after a slow moment as they did with AsyncImage.
actor ImageStore {
    static let shared = ImageStore()
    private var running: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 30_000_000, diskCapacity: 300_000_000)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    func image(for url: URL) async -> UIImage? {
        if let image = MainCache.images.object(forKey: url as NSURL) { return image }
        if let task = running[url] { return await task.value }
        let session = session
        let task = Task<UIImage?, Never> {
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(Double(attempt) * 1.5)) }
                if let (data, response) = try? await session.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                   let image = UIImage(data: data)?.preparingForDisplay() ?? UIImage(data: data) {
                    return image
                }
            }
            return nil
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image { MainCache.images.setObject(image, forKey: url as NSURL) }
        return image
    }
}

enum MainCache {
    nonisolated(unsafe) static let images: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 400
        return cache
    }()
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            if let hit = MainCache.images.object(forKey: url as NSURL) { image = hit; return }
            let loaded = await ImageStore.shared.image(for: url)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// The poster says the title already: under it there is only how far you are.
struct PosterCell: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        PosterImage(url: model.posterURL(movie), title: movie.shelfTitle, local: Downloads.shared.picture(movie.id, wide: false))
            .overlay(alignment: .bottom) {
                if movie.canResume { ProgressBar(value: movie.progress).padding(7) }
            }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel(movie.canResume ? "\(movie.fullTitle), \(Format.remaining(movie))" : movie.fullTitle)
            .accessibilityAddTraits(.isButton)
    }
}

struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.35))
                Capsule().fill(.white.opacity(0.35))
                Capsule().fill(.white).frame(width: max(4, geo.size.width * value))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct ErrorBox: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Qualcosa non va", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("Riprova", action: retry).buttonStyle(.alt)
        }
    }
}

/// Grey shapes in place of the posters while the list arrives, like the big streaming apps.
struct SkeletonPoster: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10).fill(Theme.panel).aspectRatio(2.0 / 3.0, contentMode: .fit)
        .modifier(Pulse())
        .accessibilityHidden(true)
    }
}

struct Pulse: ViewModifier {
    @State private var dim = false

    func body(content: Content) -> some View {
        content
            .opacity(dim ? 0.45 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
    }
}

/// The button that sends a form, as wide as its fields.
struct FormButton: View {
    let title: String
    let working: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if working { ProgressView() }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}
