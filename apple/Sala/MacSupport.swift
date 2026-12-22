#if os(macOS)
import AppKit
import SwiftUI

// The app is written for iPad. Here the few iPad names it uses find their Mac counterpart,
// so the pages stay the same file on every device.

typealias UIImage = NSImage
typealias UIColor = NSColor
typealias UIFont = NSFont

extension NSImage {
    var cgImage: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    func preparingForDisplay() -> NSImage? { self }
}

extension Image {
    init(uiImage: NSImage) { self.init(nsImage: uiImage) }
}

extension NSColor {
    /// The greys of iOS in the dark, for panels and pages.
    static let systemGroupedBackground = NSColor(white: 0.07, alpha: 1)
    static let secondarySystemGroupedBackground = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1)
}

extension NSView.AutoresizingMask {
    static let flexibleWidth = NSView.AutoresizingMask.width
    static let flexibleHeight = NSView.AutoresizingMask.height
}

/// A plain view with the origin at the top, that can let clicks through.
class UIView: NSView {
    var isUserInteractionEnabled = true

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { isUserInteractionEnabled ? super.hitTest(point) : nil }

    var alpha: CGFloat {
        get { alphaValue }
        set { alphaValue = newValue }
    }

    var backgroundColor: NSColor? {
        get { layer?.backgroundColor.flatMap { NSColor(cgColor: $0) } }
        set { layer?.backgroundColor = newValue?.cgColor }
    }

    func setNeedsLayout() { needsLayout = true }

    static func animate(withDuration seconds: TimeInterval, _ changes: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.allowsImplicitAnimation = true
            changes()
        }
    }
}

/// The Mac counts as an iPad: wide pages and the 3D hall.
@MainActor
struct UIDevice {
    enum Idiom { case phone, pad }
    static let current = UIDevice()
    let userInterfaceIdiom = Idiom.pad
    let model = "Mac"
}

/// Only what the player asks for: no screen saver while a film plays.
@MainActor
final class UIApplication {
    static let shared = UIApplication()
    private var awake: NSObjectProtocol?

    var isIdleTimerDisabled: Bool {
        get { awake != nil }
        set {
            if newValue, awake == nil {
                awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Un film è in riproduzione")
            } else if !newValue, let activity = awake {
                ProcessInfo.processInfo.endActivity(activity)
                awake = nil
            }
        }
    }
}

final class SalaDelegate: NSObject, NSApplicationDelegate {
    @MainActor static func turnPhone(watching: Bool) {}

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// Choices that only exist on a touch keyboard or on an iPhone's bars: nothing to do on a Mac.
enum TouchKeyboard { case URL }
enum TouchCapitals { case never }
enum TouchTitle { case inline }

extension View {
    func keyboardType(_ type: TouchKeyboard) -> some View { self }
    func textInputAutocapitalization(_ style: TouchCapitals) -> some View { self }
    func navigationBarTitleDisplayMode(_ mode: TouchTitle) -> some View { self }
    func statusBarHidden(_ hidden: Bool) -> some View { self }
}
#endif
