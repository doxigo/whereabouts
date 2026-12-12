import AppKit

@MainActor public func startWhereabouts() {
    // A terminal launched by a home-time app may export its own zone.
    unsetenv("TZ")
    let argument = CommandLine.arguments.dropFirst().first
    if let argument, argument.hasSuffix("selftest") {
        print("Use Scripts/check.sh to run the test suite.")
        return
    }
    if argument == AlibiHost.origin {
        AlibiHost.serve()
    }
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    NSApplication.shared.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { NSApplication.shared.run() }
}
