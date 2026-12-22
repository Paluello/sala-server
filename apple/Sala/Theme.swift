import SwiftUI
import UIKit

/// Black of the hall, velvet, and the warm light of the projector. The accent is never fixed:
/// it is the light of the film you are looking at (`AppModel.light`, set as the tint of the whole app).
enum Theme {
    static let background = Color.black
    static let ink = Color(red: 1, green: 0.965, blue: 0.925)
    static let secondaryText = Color(red: 0.79, green: 0.725, blue: 0.68)
    static let panel = Color(red: 0.13, green: 0.085, blue: 0.095)
    static let onLight = Color(red: 0.1, green: 0.04, blue: 0.05)
    static let warm = Color(red: 1, green: 0.85, blue: 0.54)
    static let margin: CGFloat = 20

    static let titleFont = "BigShouldersDisplay-ExtraBold"

    /// Titles in the navigation bar, in the same letters as the films' titles.
    static func styleBars() {
        let ink = UIColor(Theme.ink)
        if let large = UIFont(name: titleFont, size: 46), let small = UIFont(name: "InstrumentSans-SemiBold", size: 17) {
            UINavigationBar.appearance().largeTitleTextAttributes = [.font: large, .foregroundColor: ink]
            UINavigationBar.appearance().titleTextAttributes = [.font: small, .foregroundColor: ink]
        }
    }
}

extension Font {
    /// Instrument Sans in the size of a system text style, growing with the text size chosen in Settings.
    static func sala(_ style: TextStyle, _ weight: Weight = .regular) -> Font {
        let size: CGFloat = switch style {
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 14
        default: 13
        }
        let name = switch weight {
        case .medium: "InstrumentSans-Medium"
        case .semibold: "InstrumentSans-SemiBold"
        case .bold, .heavy, .black: "InstrumentSans-Bold"
        default: style == .headline ? "InstrumentSans-SemiBold" : "InstrumentSans-Regular"
        }
        return .custom(name, size: size, relativeTo: style)
    }

    /// Big Shoulders, the letters of cinema signs: only for titles.
    static func title(_ size: CGFloat) -> Font { .custom(Theme.titleFont, size: size, relativeTo: .largeTitle) }
}

/// The one action of a page: white like the beam of the projector.
struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sala(.body, .semibold))
            .lineLimit(1)
            .padding(.horizontal, 24)
            .frame(minHeight: 50)
            .foregroundStyle(Theme.onLight)
            .background(Theme.ink, in: .capsule)
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
            .contentShape(.capsule)
    }
}

/// Everything else you can do.
struct AltButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.sala(.body, .semibold))
            .lineLimit(1)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .foregroundStyle(Theme.ink)
            .background(.white.opacity(configuration.isPressed ? 0.24 : 0.15), in: .capsule)
            .contentShape(.capsule)
    }
}

extension ButtonStyle where Self == MainButton { static var main: MainButton { .init() } }
extension ButtonStyle where Self == AltButton { static var alt: AltButton { .init() } }

/// A choice among many, lit with the colour of the film when it is on.
struct Chip: View {
    let title: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.sala(.callout, .medium))
                .padding(.horizontal, 17)
                .frame(height: 44)
                .foregroundStyle(on ? Theme.onLight : Theme.ink)
                .background(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.white.opacity(0.1)), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
