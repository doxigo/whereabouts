// swift-tools-version: 6.0
import PackageDescription

let strict: [SwiftSetting] = [
    .enableUpcomingFeature("BareSlashRegexLiterals"),
    .enableExperimentalFeature("StrictConcurrency")
]

let package = Package(
    name: "Whereabouts",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "AppFilterPolicy", linkerSettings: [.linkedLibrary("bsm")]),
        .executableTarget(name: "WhereaboutsFilter", dependencies: ["AppFilterPolicy"], swiftSettings: strict),
        .target(name: "WhereaboutsCore", dependencies: ["AppFilterPolicy"], path: "Sources/Whereabouts", swiftSettings: strict),
        .executableTarget(name: "Whereabouts", dependencies: ["WhereaboutsCore"], path: "Sources/Launcher")
    ],
    swiftLanguageModes: [.v5]
)

// The command-line tools include SwiftPM but not XCTest. Keep test entry points out of shipped binaries.
if Context.environment["WHEREABOUTS_CHECKS"] == "1" {
    package.targets.append(.executableTarget(
        name: "WhereaboutsChecks", dependencies: ["WhereaboutsCore", "AppFilterPolicy"],
        path: "Tests/WhereaboutsChecks", swiftSettings: strict
    ))
}
