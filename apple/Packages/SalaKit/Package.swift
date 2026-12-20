// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SalaKit",
    platforms: [.iOS("26.0"), .macOS("15.0")],
    products: [
        .library(name: "SalaKit", targets: ["SalaKit"]),
    ],
    targets: [
        .target(name: "SalaKit"),
        .testTarget(name: "SalaKitTests", dependencies: ["SalaKit"]),
    ],
    swiftLanguageModes: [.v5]
)
