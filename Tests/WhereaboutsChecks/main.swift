import Foundation
@testable import WhereaboutsCore

let testedURL = URL(fileURLWithPath: "build/Whereabouts.app").standardizedFileURL
let testedApp: Bundle = {
    if let app = Bundle(url: testedURL) { return app }
    print("Build Whereabouts.app first.")
    exit(1)
}()
let testMode = CommandLine.arguments.dropFirst().first ?? "--selftest"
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
dispatchMain()
