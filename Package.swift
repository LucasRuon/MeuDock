// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MeuDock",
    platforms: [.macOS(.v14)],
    dependencies: [
        // The dock's terminal (F4.3). MIT.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(
            name: "MeuDock",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/MeuDock",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // `swift test` (F11.5): only logic without UI, without touching the settings, the Dock or the network.
        .testTarget(
            name: "MeuDockTests",
            dependencies: ["MeuDock"],
            path: "Tests/MeuDockTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
