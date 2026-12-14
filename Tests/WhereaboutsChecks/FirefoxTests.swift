@testable import WhereaboutsCore
import Foundation

@MainActor func firefoxTests(_ check: (Bool, String) -> Void) async {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let location = Location(ip: "192.0.2.1", countryCode: "AT", timeZone: "Europe/Vienna", lat: 48.2, lon: 16.37)
    var options = FirefoxOptions(edition: .developer)
    let m = Monitor(testing: true)
    let refused = await m.launchTemporaryFirefox(options, protected: true)
    check(!refused.passed, "a temporary browser launch cannot bypass missing filter authorization")
    do {
        let profile = try FirefoxProfile(options: options, exit: location, root: root)
        let file = profile.directory.appending(path: "user.js")
        let prefs = try String(contentsOf: file, encoding: .utf8)
        let attrs = try FileManager.default.attributesOfItem(atPath: profile.directory.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: file.path)
        check(attrs[.posixPermissions] as? Int == 0o700 && fileAttrs[.posixPermissions] as? Int == 0o600, "temporary profile files are private")
        check(profile.arguments == ["-no-remote", "-profile", profile.directory.path, "-private-window", "about:blank"],
              "the session opens its own profile in a private window")
        check(prefs.contains(#""media.peerconnection.enabled", false"#) && prefs.contains(#""network.trr.mode", 3"#)
              && prefs.contains(FirefoxDNS.quad9.url) && prefs.contains(FirefoxDNS.quad9.bootstrap),
              "temporary Firefox requests encrypted DNS and disables WebRTC")
        check(prefs.contains(#""geo.enabled", false"#) && !prefs.contains("data:application") && !prefs.contains("192.0.2.1"),
              "the default session includes neither IP nor coordinates")
        options.dns = .cloudflare
        options.offerLocation = true
        let second = try FirefoxProfile(options: options, exit: location, root: root)
        let shared = try String(contentsOf: second.directory.appending(path: "user.js"), encoding: .utf8)
        let payload = shared.components(separatedBy: "data:application/json;base64,").last?.split(separator: "\"").first
        let data = payload.flatMap { Data(base64Encoded: String($0)) } ?? Data()
        let decoded = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let point = decoded?["location"] as? [String: Double]
        check(point?["lat"] == location.lat && point?["lng"] == location.lon && shared.contains(#""permissions.default.geo", 0"#)
              && shared.contains(#""geo.provider.use_corelocation", false"#) && shared.contains(#""geo.provider.network.scan", false"#),
              "sharing uses a fixed local answer and still requires site permission")
        check(shared.contains(FirefoxDNS.cloudflare.url) && !shared.contains(FirefoxDNS.quad9.url),
              "encrypted DNS selection applies only to the new profile")
        var invalid = location
        invalid.lat = -101
        check((try? options.preferences(for: invalid)) == nil && (try? options.preferences(for: nil)) == nil,
              "sharing requires usable exit coordinates")
        m.geo = GeoStatus(kind: .safe, location: location)
        m.firefoxSessions[42] = FirefoxSession(profile: second, sharedExit: location)
        check(!m.firefoxLocationOutdated, "the shared location starts current")
        m.markChecking()
        check(m.firefoxLocationOutdated, "a network change warns about a stale browser location")
        m.geo = GeoStatus(kind: .safe, location: location)
        check(!m.firefoxLocationOutdated, "a fresh check of the same exit clears the warning")
        m.geo.location?.ip = "192.0.2.2"
        check(m.firefoxLocationOutdated, "a different exit requires a fresh session")
        try second.remove()
        check(FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: second.directory.path),
              "deleting one temporary profile leaves the other intact")
        let unrelated = root.appending(path: "other")
        try Data("unrelated".utf8).write(to: unrelated)
        let unmarked = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: unmarked, withIntermediateDirectories: false)
        try FirefoxProfile.removeAbandoned(in: root)
        check(FileManager.default.fileExists(atPath: unmarked.path), "cleanup preserves unmarked folders even if their names match")
        check(FileManager.default.fileExists(atPath: unrelated.path) && !FileManager.default.fileExists(atPath: profile.directory.path),
              "restart cleanup removes abandoned profiles only")
    } catch {
        check(false, "temporary Firefox profile test failed: \(error)")
    }
}
