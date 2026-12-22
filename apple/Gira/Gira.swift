import XCTest

/// Not a test of the app: it lays the iPad simulator on its side before the screenshots.
final class Gira: XCTestCase {
    @MainActor
    func testGira() {
        XCUIApplication(bundleIdentifier: "me.paluello.sala").activate()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
    }
}
