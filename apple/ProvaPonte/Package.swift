// swift-tools-version: 5.9
import PackageDescription

// The app's end of the iroh bridge against the real Sala-server bridge, on a Mac (GitHub Actions).
// `server.py` starts the server's end; the file under test is the app's own, linked.
let package = Package(
    name: "ProvaPonte",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../Packages/SalaKit"),
        .package(url: "https://github.com/n0-computer/iroh-ffi", exact: "1.2.0"),
    ],
    targets: [
        .target(name: "Ponte", dependencies: ["SalaKit", .product(name: "IrohLib", package: "iroh-ffi")]),
        .testTarget(name: "PonteTests", dependencies: ["Ponte"]),
    ]
)
