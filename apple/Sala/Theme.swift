import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// The app speaks Apple's language: system font, colours and controls. Only the cinema has a look of its own:
/// the hall, the titles of the films on screen, and the light they throw (`AppModel.light`).
enum Theme {
    static let background = Color.black
    static let panel = Color(.secondarySystemGroupedBackground)
    static let warm = Color(red: 1, green: 0.85, blue: 0.54)
    static let titleFont = "BigShouldersDisplay-ExtraBold"
}

extension Font {
    /// Big Shoulders, the letters of cinema signs: only for the title of the film on screen.
    static func title(_ size: CGFloat) -> Font { .custom(Theme.titleFont, size: size, relativeTo: .largeTitle) }
}

/// The one action of a page: white like the beam of the projector.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .padding(.horizontal, 24)
            .frame(minHeight: 50)
            .foregroundStyle(.black)
            .background(.white, in: .capsule)
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(.capsule)
    }
}

/// Everything else you can do: the system's glass.
struct AltButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .foregroundStyle(.white)
            .contentShape(.capsule)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

extension ButtonStyle where Self == MainButton { static var main: MainButton { .init() } }
extension ButtonStyle where Self == AltButton { static var alt: AltButton { .init() } }

/// A choice among many, like the filters in Apple's own apps.
struct Chip: View {
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundStyle(on ? Color.black : Color.white)
                .background(on ? Color.white : Color(.tertiarySystemFill), in: .capsule)
                .frame(height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
