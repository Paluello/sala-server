import SalaKit
import SwiftUI
import UIKit

/// A poster with a fixed 2:3 shape, so the grid never jumps while images load.
struct PosterImage: View {
    let url: URL?
    var title: String = ""

    var body: some View {
        Rectangle()
            .fill(Theme.panel)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if Demo.isOn { DemoArt(title: title) } else { image }
            }
            .clipShape(.rect(cornerRadius: 8))
    }

    private var image: some View {
        RemoteImage(url: url) {
            Text(title)
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.secondaryText)
                .padding(8)
        }
    }
}

struct BackdropImage: View {
    let url: URL?
    var title: String = ""
    /// Used blurred when the film has no backdrop, so the page is never an empty grey block.
    var fallback: URL? = nil

    var body: some View {
        Rectangle()
            .fill(Theme.panel)
            .overlay {
                if Demo.isOn {
                    DemoArt(title: title, showsTitle: false)
                } else if url == nil, let fallback {
                    RemoteImage(url: fallback) { EmptyView() }
                        .blur(radius: 30)
                        .overlay(Color.black.opacity(0.25))
                } else {
                    RemoteImage(url: url) { EmptyView() }
                }
            }
            .clipped()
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

struct PosterCell: View {
    @Environment(AppModel.self) private var model
    let movie: Movie

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            PosterImage(url: model.posterURL(movie), title: movie.title)
                .overlay(alignment: .bottom) {
                    if movie.canResume { ProgressBar(value: movie.progress).padding(6) }
                }
            Text(movie.title)
                .font(.subheadline)
                .lineLimit(1)
            if let year = movie.productionYear {
                Text(String(year))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .contentShape(.rect)
    }
}

struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(Theme.accent).frame(width: geo.size.width * value)
            }
        }
        .frame(height: 4)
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
            Button("Riprova", action: retry)
        }
    }
}

/// Grey shapes in place of the posters while the list arrives, like the big streaming apps.
struct SkeletonPoster: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 8).fill(Theme.panel).aspectRatio(2.0 / 3.0, contentMode: .fit)
            RoundedRectangle(cornerRadius: 3).fill(Theme.panel).frame(width: 110, height: 12)
            RoundedRectangle(cornerRadius: 3).fill(Theme.panel).frame(width: 40, height: 10)
        }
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

/// Pulled down, the picture grows and stays pinned to the top instead of sliding with the page.
struct StretchyHeader<Content: View>: View {
    let height: CGFloat
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { geo in
            let pull = max(0, geo.frame(in: .scrollView).minY)
            content()
                .frame(width: geo.size.width, height: height + pull)
                .clipped()
                .offset(y: -pull)
        }
        .frame(height: height)
    }
}
