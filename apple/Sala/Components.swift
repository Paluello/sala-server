import SalaKit
import SwiftUI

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
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        Text(title)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Theme.secondaryText)
                            .padding(8)
                    }
                }
    }
}

struct BackdropImage: View {
    let url: URL?
    var title: String = ""

    var body: some View {
        Rectangle()
            .fill(Theme.panel)
            .overlay {
                if Demo.isOn { DemoArt(title: title, showsTitle: false) } else {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.25))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() }
                }
                }
            }
            .clipped()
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
