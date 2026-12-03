// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuietFacet",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "QuietFacet", targets: ["DisplayPanel"]),
        .executable(name: "QuietFacetDisplayProbe", targets: ["DisplayProbe"]),
        .executable(name: "QuietFacetFinderSync", targets: ["FinderExtension"]),
        .executable(name: "QuietFacetFinderSyncProbe", targets: ["FinderSyncProbe"]),
    ],
    targets: [
        .target(
            name: "DisplayControl",
            path: "Sources/App/Displays",
            resources: [.copy("DisplaySupport.json")]
        ),
        .target(name: "FinderGroupChannel", path: "Sources/Shared"),
        .target(name: "AudioTransport"),
        .target(name: "VirtualDisplayHost"),
        .executableTarget(name: "DisplayPanel", dependencies: ["DisplayControl", "FinderGroupChannel", "AudioTransport", "VirtualDisplayHost"]),
        .executableTarget(name: "DisplayProbe", dependencies: ["DisplayControl"]),
        .executableTarget(
            name: "FinderSyncProbe",
            dependencies: ["FinderGroupChannel"],
            path: "Probes/FinderSync/Extension",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .executableTarget(
            name: "FinderExtension",
            dependencies: ["FinderGroupChannel"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .testTarget(name: "DisplayControlTests", dependencies: ["DisplayControl"]),
        .testTarget(name: "QuietFacetTests", dependencies: ["DisplayPanel", "FinderGroupChannel", "AudioTransport"]),
    ],
    swiftLanguageModes: [.v6]
)
