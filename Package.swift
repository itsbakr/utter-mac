// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Yapnip",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Yapnip", targets: ["UtterApp"]),
        .executable(name: "yapnip-cli", targets: ["utter-cli"]),
        .executable(name: "yapnip-render", targets: ["utter-render"]),
    ],
    targets: [
        .target(
            name: "UtterCore",
            resources: [.copy("Resources/Prompts"), .copy("Resources/Seeds")],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The Hub's views, theme and components, driven by plain values so yapnip-render can draw them.
        .target(name: "UtterUI", dependencies: ["UtterCore"]),
        .executableTarget(
            name: "UtterApp",
            dependencies: ["UtterCore", "UtterUI"],
            // Menu bar template images, rendered from Assets/Brand by scripts/make-icons.sh.
            resources: [
                .copy("Resources/MenuBarIcon.png"), .copy("Resources/MenuBarIcon@2x.png"),
                .copy("Resources/MenuBarIconListening.png"), .copy("Resources/MenuBarIconListening@2x.png"),
            ]
        ),
        .executableTarget(name: "utter-cli", dependencies: ["UtterCore"]),
        // Draws every Hub page from a synthetic fixture to PNG, light and dark, without launching the app.
        .executableTarget(name: "utter-render", dependencies: ["UtterCore", "UtterUI"], path: "Tools/utter-render"),
        .testTarget(
            name: "UtterCoreTests",
            dependencies: ["UtterCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "UtterUITests", dependencies: ["UtterUI", "UtterCore"]),
    ]
)
