import Foundation
@testable import WhereaboutsCore

let testedURL = URL(fileURLWithPath: "build/Whereabouts.app").standardizedFileURL
let testedApp: Bundle = {
    if let app = Bundle(url: testedURL) { return app }
    print("Build Whereabouts.app first.")
    exit(1)
}()
let testMode = CommandLine.arguments.dropFirst().first ?? "--selftest"
// As with a mouse: scroll bars that take room of their own, so nothing may move when one comes.
UserDefaults.standard.setVolatileDomain(["AppleShowScrollBars": "Always"], forName: UserDefaults.argumentDomain)
/// Before the rest, because these run the run loop themselves.
let onMainThread = testMode == "--selftest" ? menuRowTests() + drawingTests() : []
Task { @MainActor in
    switch testMode {
    case "--selftest": await selfTest()
    case "--storage-benchmark":
        do { try timelineBenchmark(); exit(0) }
        catch { print("Benchmark failed: \(error)"); exit(1) }
    case "--update-selftest": await updateIntegrationTest()
    case "--network-selftest": await networkSmokeTest()
    case "--firewall-selftest": await liveFirewallTest()
    case "--sleep-selftest": await liveSleepTest()
    default: print("Unknown test mode"); exit(2)
    }
}
// Not dispatchMain(), which gives the main thread away: on macOS 26 SwiftUI waits for it forever to update a window from above.
while true { RunLoop.main.run(mode: .default, before: .distantFuture) }
