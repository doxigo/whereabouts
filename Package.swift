// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Whereabouts",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AppFilterPolicy", linkerSettings: [.linkedLibrary("bsm")]),
        .executableTarget(name: "WhereaboutsFilter", dependencies: ["AppFilterPolicy"]),
        .executableTarget(
            name: "Whereabouts",
            dependencies: ["AppFilterPolicy"],
            swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]
        )
    ],
    swiftLanguageModes: [.v5]
)
