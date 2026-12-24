@testable import WhereaboutsCore
import Foundation
import AppFilterPolicy

@MainActor func protectionFeatureTests(_ check: (Bool, String) -> Void) async {
    check(customIntervalSeconds(" 10 ") == 10 && customIntervalSeconds("86400") == 86_400,
          "custom check intervals accept both limits and pasted whitespace")
    check(["", "9", "86401", "1.5", "99999999999999999999"].allSatisfy { customIntervalSeconds($0) == nil },
          "incomplete or out-of-range check intervals cannot overwrite the saved value")
    check(runtimeReportFailed("PASS: baseline\rFAIL: engage\n"), "live test failures survive AppleScript carriage-return output")
    check(!runtimeReportFailed("PASS: blocked\nSKIP: no baseline"), "live test skips are separate from failures")
    let defaults = (try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))) ?? AppSettings()
    check(!defaults.strictProtection && !defaults.protectionTimeline && !defaults.connectionProfilesEnabled, "new protection features default off for existing settings")
    let exit = Location(ip: "192.0.2.1", countryCode: "NO", city: "Sandefjord", asn: 64500, timeZone: "Europe/Oslo")
    let follow = followsConnectionZone(location: exit, vpnName: nil)
    check(follow && timeZoneTarget(wish: nil, exitZone: exit.timeZone, onVpn: follow, connectionKnown: true, home: "Asia/Tehran") == "Europe/Oslo",
          "an unknown VPN flag never restores Tehran over an Oslo exit")
    check(!followsConnectionZone(location: nil, vpnName: nil), "an absent location is not a VPN verdict")
    check(!followsConnectionZone(location: Location(isVpn: false), vpnName: nil), "an explicitly direct connection can restore home")
    check(followsConnectionZone(location: Location(isVpn: false), vpnName: "Tunnel"), "local VPN evidence overrides a provider flag")

    do {
        let host = testedApp
        let provider = AppFilter.embeddedProvider(in: host)
        check(provider != nil, "the app carries an executable copy of its own network filter")
        let versions = ["CFBundleVersion", "CFBundleShortVersionString"]
        check(versions.allSatisfy { key in
            guard let value = host.object(forInfoDictionaryKey: key) as? String else { return false }
            return provider?.object(forInfoDictionaryKey: key) as? String == value
        }, "the bundled filter has the host release and build versions")
        let config = provider?.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any]
        let classes = config?["NEProviderClasses"] as? [String: String]
        check(classes?["com.apple.networkextension.filter-data"] == "WAFilterDataProvider",
              "the standalone bundle registers its socket filter provider")
        let hostProfile = host.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        let filterProfile = provider?.bundleURL.appending(path: "Contents/embedded.provisionprofile")
        let provisioned = FileManager.default.fileExists(atPath: hostProfile.path)
        check(provisioned == (filterProfile.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)
              && provisioned == (config?["NEMachServiceName"] as? String != nil),
              "activation requires a provisioned build with a matching signed Mach service")
    }

    let profile = ConnectionProfile(name: "Norway", locations: [SiteLocation(countryCode: "NO", country: "Norway", city: "Sandefjord")], asns: [64500])
    let savedApps = Monitor(settings: defaults, history: [], testing: true)
    await savedApps.setSensitiveApps(["test.B", AppFilter.hostID, "test.A", "", "test.B"], enabled: false)
    check(savedApps.selectedSensitiveApps == ["test.A", "test.B"], "app selection works before filter setup and excludes the monitoring app")
    await savedApps.setSensitiveApps(["test.B"], enabled: false)
    let savedList = try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(savedApps.settings))
    check(defaults.sensitiveAppIDs.isEmpty && savedList?.sensitiveAppIDs == ["test.B"], "app selection removal and persistence work with legacy settings")
    check(normalizedAppIP(" 192.0.2.1 ") == "192.0.2.1" && normalizedAppIP(" ") == "", "the app IP field accepts a pasted address or clearing the rule")
    check(["192.0.2", "256.0.0.1", "::1", "192.0.2.1%en0", "192.0.2.1\0extra"].allSatisfy { normalizedAppIP($0) == nil },
          "incomplete, out-of-range and non-IPv4 entries cannot replace the saved rule")
    var appRules = AppSettings()
    check(!permitsSensitiveApps(.safe, location: exit, settings: appRules), "sensitive apps wait for at least one configured rule")
    appRules.sensitiveAppIP = "192.0.2.1"
    check(permitsSensitiveApps(.safe, location: exit, settings: appRules), "the required public IPv4 can be the only app rule")
    for kind in [GeoKind.violation, .checking, .unknown, .offline] {
        check(!permitsSensitiveApps(kind, location: exit, settings: appRules), "a matching IP cannot override \(kind)")
    }
    appRules.sensitiveAppIP = "192.0.2.10"
    check(!permitsSensitiveApps(.safe, location: exit, settings: appRules), "a similar public IP cannot pass an exact pin")
    appRules.sensitiveAppIP = ""
    appRules.ispMode = .allowlist
    appRules.expectedIsps = ["Expected provider"]
    check(!permitsSensitiveApps(evaluateLocation(exit, appRules).kind, location: exit, settings: appRules),
          "missing provider evidence cannot grant selected apps access")
    appRules.ispMode = .off
    appRules.countries = ["IR"]
    check(permitsSensitiveApps(evaluateLocation(exit, appRules).kind, location: exit, settings: appRules),
          "app-only mode permits an allowed connection with the Mac-wide switch off")
    appRules.countries = ["NO"]
    check(!permitsSensitiveApps(evaluateLocation(exit, appRules).kind, location: exit, settings: appRules),
          "a banned country blocks sensitive apps with the Mac-wide switch off")

    appRules.countries = ["IR"]
    let appMonitor = Monitor(settings: appRules, history: [], testing: true)
    appMonitor.lookup = { (exit, .ipWho) }
    await appMonitor.checkGeo()
    check(appMonitor.sensitiveApps.checkedAt != nil, "a safe lookup grants app access without a PF helper")
    appMonitor.lookup = { nil }
    await appMonitor.checkGeo()
    check(appMonitor.geo.kind == .safe && appMonitor.sensitiveApps.checkedAt == nil,
          "one missed lookup revokes app access even while the menu retains the previous location")
    appMonitor.lookup = { (exit, .ipWho) }
    await appMonitor.checkGeo()
    appMonitor.markChecking()
    check(appMonitor.sensitiveApps.checkedAt == nil, "a route change immediately withdraws the app approval")
    await appMonitor.checkGeo()
    appMonitor.update { $0.sensitiveAppIP = "192.0.2.2" }
    check(appMonitor.sensitiveApps.checkedAt == nil, "editing the IP pin invalidates the last approval")
    await appMonitor.checkGeo()
    check(appMonitor.sensitiveApps.checkedAt == nil && !appMonitor.kill.active, "a wrong IP leaves only app protection closed")

    var lease = AppFilterLease()
    let now = DispatchTime.now()
    check(!lease.permits(at: now), "a new filter starts closed")
    lease.verify(checkedUptime: now.uptimeNanoseconds, expiresUptime: (now + 60).uptimeNanoseconds, now: now)
    check(lease.deadline == now + 15 && lease.permits(at: now) && !lease.permits(at: now + 15),
          "the provider owns the monotonic deadline even if the host asks for a longer lease")
    let routeChange = now + 1
    lease.invalidate(at: routeChange)
    lease.verify(checkedUptime: now.uptimeNanoseconds, expiresUptime: (now + 60).uptimeNanoseconds, now: routeChange)
    check(!lease.permits(at: routeChange), "a delayed pre-transition approval cannot reopen a socket")
    let fresh = now + 2
    lease.verify(checkedUptime: fresh.uptimeNanoseconds, expiresUptime: (fresh + 3).uptimeNanoseconds, now: fresh)
    check(lease.deadline == fresh + 3 && lease.permits(at: fresh) && !lease.permits(at: fresh + 3),
          "fresh evidence recovers only until its deadline")
    lease.revoke()
    check(!lease.permits(at: fresh), "monitor disconnect revokes a live approval")
    lease.verify(checkedUptime: (fresh + 1).uptimeNanoseconds, expiresUptime: (fresh + 3).uptimeNanoseconds, now: fresh)
    check(lease.deadline == nil, "a future observation cannot arm the filter")
    lease.verify(checkedUptime: fresh.uptimeNanoseconds, expiresUptime: (fresh + 3).uptimeNanoseconds, now: fresh + 4)
    check(lease.deadline == nil, "a delayed heartbeat cannot renew an already expired approval")
    if let id = Bundle.main.bundleIdentifier, Bundle.main.bundleURL.pathExtension == "app" {
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        let data = withUnsafeBytes(of: token) { Data($0) }
        let identity = AppFilterIdentity()
        check(result == KERN_SUCCESS && identity.bundleIDs(for: data, owner: getuid()).contains(id), "a real process audit token identifies its app")
        check(!identity.bundleIDs(for: data, owner: getuid()).contains(id + ".unlisted")
              && !identity.bundleIDs(for: data, owner: getuid() + 1).contains(id), "an unlisted app and another user's process bypass the filter")
        let nested = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
        check(AppFilterIdentity.enclosingApps(nested).contains(id), "nested helper executables inherit their containing app")
        let repeated = URL(fileURLWithPath: nested.path.replacingOccurrences(of: "/Contents/", with: "//Contents//"))
        check(AppFilterIdentity.enclosingApps(repeated).contains(id), "repeated path separators terminate and preserve the parent app")
        check(AppFilterIdentity.enclosingApps(URL(fileURLWithPath: "/")).isEmpty, "root has no enclosing app")
    } else {
        check(false, "run the test bundle through Scripts/check.sh to verify audit-token attribution")
    }

    var settings = AppSettings()
    settings.connectionProfiles = [profile]
    settings.activeProfileID = profile.id
    settings.connectionProfilesEnabled = true
    check(evaluateLocation(exit, settings).kind == .safe, "a profile requires matching city and exact ASN")
    var other = exit
    other.asn = 64501
    check(evaluateLocation(other, settings).kind == .violation, "a different ASN fails even inside the same city")
    other.asn = nil
    check(evaluateLocation(other, settings).kind == .unknown, "a missing ASN cannot pass a profile")
    other = exit; other.city = "Oslo"
    check(evaluateLocation(other, settings).kind == .violation, "a city profile rejects another city")
    other.city = nil
    check(evaluateLocation(other, settings).kind == .unknown, "a missing required city stays unknown")
    settings.connectionProfiles[0].locations[0].city = nil
    check(evaluateLocation(other, settings).kind == .safe, "a whole-country profile does not require city metadata")
    settings.countries = ["NO"]
    check(evaluateLocation(exit, settings).kind == .violation, "a profile cannot override a blocked country")
    settings.countries = []
    settings.activeProfileID = UUID()
    check(evaluateLocation(exit, settings).kind == .unknown, "deleting the active profile does not silently allow everything")
    settings.connectionProfilesEnabled = false
    check(evaluateLocation(exit, settings).kind == .safe && settings.connectionProfiles.count == 1, "disabling profiles retains their data and stops enforcing them")
    check(parseASNs("AS64500, 64501 as64500") == [64500, 64501], "ASNs parse and deduplicate exactly")
    for invalid in ["", "AS", "-1", "0", "64500oops", "4294967296", "1.2"] {
        check(parseASNs(invalid) == nil, "invalid ASN rejected: \(invalid)")
    }
    settings.activeProfileID = profile.id
    settings.connectionProfilesEnabled = true
    settings.strictProtection = true
    settings.protectionTimeline = true
    check((try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))) == settings, "all new settings round-trip without losing profiles")

    settings.killSwitch = true
    settings.confirmViolations = false
    let monitor = Monitor(settings: settings, history: [], testing: true)
    var commands: [String] = []
    var addresses: [[String]] = []
    monitor.verificationFirewall = { addresses.append($0) }
    monitor.verificationAddresses = { $0 ? ["dns:1.1.1.1"] : ["dns:1.1.1.1", "192.0.2.20", "vpn:198.51.100.1"] }
    monitor.firewall = { commands.append($0); return "inactive" }
    await monitor.reconcileProtection()
    check(monitor.kill.active && monitor.kill.verifying && addresses.count == 3 && addresses.first == [], "strict startup blocks before resolving verification endpoints")
    monitor.lookup = { nil }
    await monitor.checkGeo()
    check(monitor.kill.verifying && !commands.contains("release"), "provider outages cannot release strict protection")
    monitor.lookup = { (exit, .ipWho) }
    await monitor.checkGeo()
    check(!monitor.kill.active && commands.last == "release", "an allowed profile releases the verification hold")
    check(addresses.count == 6, "a failed lookup refreshes verification addresses before retrying")
    monitor.lookup = { nil }
    let missed = await monitor.checkGeo()
    check(missed.kind == .unknown && missed.location == nil && monitor.kill.verifying && addresses.count == 9,
          "the first missed strict check on an unchanged route replaces Allowed and restricts traffic")
    monitor.lookup = { (exit, .ipWho) }
    await monitor.checkGeo()
    check(!monitor.kill.active, "verification after a missed check releases on the next allowed result")
    monitor.markChecking()
    await monitor.reconcileProtection()
    check(monitor.kill.verifying && addresses.count == 12, "route changes reapply strict protection")
    await monitor.restoreConnection()
    await monitor.reconcileProtection()
    check(!monitor.kill.active && monitor.kill.suppressed && addresses.count == 12, "manual unblock overrides strict mode during its recovery window")
    monitor.rearmKillSwitch()
    await monitor.reconcileProtection()
    check(monitor.kill.verifying, "explicit re-arm restores strict mode while location is unknown")
    monitor.lookup = { (Location(countryCode: "IR", city: "Tehran", asn: 64501), .ipWho) }
    await monitor.checkGeo()
    check(monitor.kill.active && !monitor.kill.held && commands.last == "engage", "a confirmed profile mismatch upgrades strict restrictions to a full block")
    check(monitor.timeline.contains { $0.category == "Location check" } && monitor.timeline.contains { $0.category == "Firewall" }
          && monitor.timeline.contains { $0.category == "Connection" }, "the timeline records checks, firewall actions and route changes")
    let eventCount = monitor.timeline.count
    monitor.update { $0.protectionTimeline = false }
    monitor.recordProtection("Fixture", "Not recorded")
    check(monitor.timeline.count == eventCount, "disabling the timeline stops writes and retains existing events")
    monitor.update { $0.protectionTimeline = true }
    for index in 0...Store.maxTimeline { monitor.recordProtection("Fixture", "\(index)") }
    check(monitor.timeline.count == Store.maxTimeline && monitor.timeline.first?.detail == "500", "timeline storage is bounded and newest first")
    check((try? JSONDecoder().decode([ProtectionEvent].self, from: JSONEncoder().encode(monitor.timeline))) == monitor.timeline, "timeline events survive serialization")
    let oldJSON = Data(#"{"id":"00000000-0000-0000-0000-000000000001","date":1,"category":"Recording","detail":"Protection timeline enabled."}"#.utf8)
    check((try? JSONDecoder().decode(ProtectionEvent.self, from: oldJSON))?.location == nil, "existing timeline files decode without structured location fields")
    let oldDetail = "ipwho.is metadata: 192.0.2.1 | Sandefjord, Norway | AS56655 | Example Co. Ltd.. Your IP is in Norway, not blocked."
    let oldEvent = ProtectionEvent(category: "Location check", detail: oldDetail)
    check(oldEvent.locationDetails?.place == "Sandefjord, Norway" && oldEvent.locationDetails?.isp == "Example Co. Ltd."
          && oldEvent.locationDetails?.message == "Your IP is in Norway, not blocked.", "legacy timeline rows preserve provider names and verdicts while separating metadata")
    check(ProtectionEvent(category: "Location check", detail: "Location services did not answer.").locationDetails == nil, "unstructured timeline details remain intact")
    check(oldEvent.matches(query: "sandefjord", category: "Location check") && oldEvent.matches(query: "56655", category: ""), "timeline search matches places and ASN identifiers")
    check(!oldEvent.matches(query: "", category: "Firewall") && !oldEvent.matches(query: "absent", category: ""), "timeline category and text filters exclude nonmatching events")
    let structured = ProtectionEvent(category: "Location check", detail: "original", location: TimelineLocation(place: "Lisbon, Portugal", source: "ipwho.is", message: "Allowed."))
    check((try? JSONDecoder().decode(ProtectionEvent.self, from: JSONEncoder().encode(structured))) == structured, "structured timeline metadata round-trips with missing optional network fields")
    monitor.clearTimeline()
    check(monitor.timeline.isEmpty, "clearing the timeline removes recorded events")

    var persisted: [[String]] = []
    var ranOnMainThread = false
    let firstWrite = DispatchSemaphore(value: 0)
    let writer = TimelineWriter {
        ranOnMainThread = ranOnMainThread || Thread.isMainThread
        persisted.append($0.map(\.detail))
        firstWrite.signal()
    }
    let recording = Monitor(settings: settings, history: [], testing: true, timelineWriter: writer)
    recording.recordProtection("Fixture", "first")
    recording.recordProtection("Fixture", "second")
    let wroteInBackground = await withCheckedContinuation { result in
        DispatchQueue.global().async { result.resume(returning: firstWrite.wait(timeout: .now() + 5) == .success) }
    }
    check(wroteInBackground, "timeline persists without waiting for quit")
    writer.flush()
    check(persisted == [["second", "first"]] && !ranOnMainThread, "a burst of timeline events persists as one background write")
    recording.recordProtection("Fixture", "pending")
    recording.clearTimeline()
    recording.recordProtection("Fixture", "after clear")
    writer.flush()
    check(persisted.suffix(2) == [[], ["after clear"]], "quit flushes the newest timeline and a pending write cannot undo a clear")
    recording.recordProtection("Fixture", "pending at clear")
    recording.clearTimeline()
    writer.flush()
    check(persisted.last == [], "clearing immediately before quit persists the empty timeline")

    // Recent places: noon today, and what the list says in hours. "Lisbon 9-now", "Lisbon 21-?" when nobody knows until when.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let noon = Date(timeIntervalSince1970: 20_000.5 * 86_400)
    func seen(_ hoursAgo: Double, _ city: String, _ code: String = "PT", _ status: HistoryStatus = .safe, ip: String = "192.0.2.1", isp: String = "Example") -> HistoryEntry {
        HistoryEntry(ts: (noon.timeIntervalSince1970 - hoursAgo * 3_600) * 1_000, ip: ip, countryCode: code, city: city, isp: isp, status: status)
    }
    func told(_ history: [HistoryEntry], now: HistoryEntry? = nil) -> [String] {
        func hour(_ date: Date?) -> String { date.map { "\(calendar.component(.hour, from: $0))" } ?? "?" }
        return stays(history, now: now, today: noon, calendar: calendar).map { "\($0.entries[0].city ?? "-") \(hour($0.start))-\($0.isNow ? "now" : hour($0.end))" }
    }
    let lisbon = seen(0, "Lisbon")
    check(told([seen(3, "Lisbon"), seen(4, "Toronto", "CA", .violation), seen(6, "Lisbon")], now: lisbon) == ["Lisbon 9-now", "Toronto 8-9", "Lisbon 6-8"],
          "lookups are told as stays, each until the next one began")
    let breaks = [seen(1, "Lisbon"), seen(2, "Lisbon", ip: "192.0.2.2", isp: "Another"), seen(3, "Lisbon")]
    check(told(breaks) == ["Lisbon 9-?"] && told(breaks, now: lisbon) == ["Lisbon 9-now"], "the same place after a break is the same stay, whatever the address or provider")
    check(stays(breaks, today: noon, calendar: calendar)[0].id == stays(Array(breaks.dropFirst()), now: lisbon, today: noon, calendar: calendar)[0].id,
          "a stay that goes on keeps its place in the list")
    check(told([seen(2, "Lisbon"), seen(15, "Lisbon"), seen(40, "Lisbon"), seen(64, "Lisbon")], now: lisbon) == ["Lisbon 10-now", "Lisbon 20-?"],
          "today is told on its own, and days on end in one place are one stay")
    check(told([seen(15, "Lisbon")], now: lisbon) == ["Lisbon ?-now", "Lisbon 21-?"], "nobody is said to have been somewhere all night")
    check(told([seen(2, "Toronto", "CA"), seen(15, "Lisbon")]) == ["Toronto 10-?", "Lisbon 21-?"], "an end on another day isn't claimed")
    check(told([seen(5, "Toronto", "CA"), seen(4, "Lisbon")]) == ["Toronto 7-?", "Lisbon 8-?"], "a clock that was set back gives no end")
    check(told([seen(1, "Lisbon", "PT", .violation), seen(2, "Lisbon"), seen(3, "Lisbon", "PT", .unknown)]).count == 3, "a stay is all right, not allowed or unclear, never two of them")
    check(told([seen(1, "Amsterdam", "NL"), seen(2, "Haarlem", "NL")]) == ["Amsterdam 10-?"], "one address that two lookups name differently is one place")
    check(told([seen(1, "Amsterdam", "NL"), seen(2, "Haarlem", "NL", ip: "192.0.2.2"), seen(3, "Haarlem", "BE", ip: "192.0.2.2")]).count == 3, "another city or country is another stay")
    check(told([]).isEmpty, "no history, no stays")
    let words = [[], [seen(2, "Lisbon")]].map { stays($0, now: lisbon, today: noon, calendar: calendar)[0].times(calendar.timeZone) }
        + [stays([seen(2, "Lisbon")], today: noon, calendar: calendar)[0].times(calendar.timeZone)]
    check(words[0] == "Now" && words[1].hasSuffix(" – now") && words[2].hasPrefix("From "), "times say no more than what's known")
    check(HistoryEntry(ts: 0, countryCode: "SG", city: Countries.name("SG"), status: .safe).place == Countries.name("SG") && HistoryEntry(ts: 0, status: .unknown).place == "Unknown place",
          "a city that is its country is named once, and no place is called unknown")
    check(abs((lisbon.spot?.at.lat ?? 0) - 38.7) < 0.2 && seen(0, "sao paulo", "BR").spot?.isCity == true, "the Mac knows where many cities are")
    check(seen(0, "Lisbon", "US").spot?.isCity != true && seen(0, "Montreal", "CA").spot?.isCity != true, "a city it doesn't know is never put in another city's place")

    let leaks = Monitor(settings: AppSettings(), history: [], testing: true)
    var probes = 0
    leaks.leakProbe = { baseline in
        probes += 1
        if probes == 1 { leaks.geo.location = exit }
        return LeakStatus(udp: ExitCheck(state: baseline == nil ? .unknown : .ok, message: "probe \(probes)"))
    }
    await leaks.checkLeaks()
    check(probes == 2 && leaks.leak.udp.state == .ok, "leak checks retry instead of publishing an obsolete IPv4 baseline")
    probes = 0
    leaks.leakProbe = { _ in
        probes += 1
        if probes == 1 { await leaks.checkLeaks(); await leaks.checkLeaks() }
        return LeakStatus(udp: ExitCheck(state: .ok, message: "probe \(probes)"))
    }
    await leaks.checkLeaks()
    check(probes == 2 && leaks.leak.udp.message == "probe 2", "overlapping leak checks coalesce into one fresh probe")
    probes = 0
    leaks.leakProbe = { _ in
        probes += 1
        if probes == 1 { leaks.markChecking() }
        return LeakStatus(udp: ExitCheck(state: .ok, message: "probe \(probes)"))
    }
    await leaks.checkLeaks()
    check(probes == 1 && !leaks.leakInFlight && leaks.leakCheckedAt == nil,
          "a stale probe releases its slot without probing a new route before its IPv4 check")

    let failure = Monitor(settings: settings, history: [], testing: true)
    failure.verificationFirewall = { _ in throw ShellError(status: 1, output: "old helper") }
    failure.firewall = { commands.append($0); return "active" }
    await failure.reconcileProtection()
    check(failure.kill.active && !failure.kill.held && failure.kill.error != nil, "failed verification setup fails closed with a visible error")
    let sleeping = Monitor(settings: settings, history: [], testing: true)
    var strictSleep = false, permissiveSleep = false
    sleeping.strictSleepFirewall = { _ in strictSleep = true }
    sleeping.holdFirewall = { _ in permissiveSleep = true }
    sleeping.holdForSleep()
    check(strictSleep && !permissiveSleep && sleeping.kill.held, "strict sleep never uses the permissive VPN hold, even when the separate sleep toggle is off")
    var off = settings
    off.strictProtection = false
    check(ProtectionState.action(settings: off, geo: GeoStatus(), site: SiteWatchStatus(), kill: KillSwitchStatus(), paused: false) == .none,
          "strict mode disabled does not restrict an unknown connection")
    check(ProtectionState.action(settings: settings, geo: GeoStatus(), site: SiteWatchStatus(), kill: KillSwitchStatus(), paused: true) == .none,
          "paused monitoring suppresses strict mode")
    check(ProtectionState.action(settings: settings, geo: GeoStatus(kind: .safe, location: exit), site: SiteWatchStatus(),
                                 kill: KillSwitchStatus(active: true, held: true), paused: true) == .releaseHold,
          "a pause still lets an allowed check end a hold")
    check(ProtectionState.action(settings: settings, geo: GeoStatus(kind: .violation, location: exit, confirmed: true), site: SiteWatchStatus(),
                                 kill: KillSwitchStatus(active: true, held: true), paused: true) == .none,
          "a pause never turns a hold into a block")

    let changingMode = Monitor(settings: off, history: [], testing: true)
    changingMode.preparedHoldAddresses = ["198.51.100.88"]
    changingMode.update { $0.strictProtection = true }
    var strictSleepArgs: [String]?
    changingMode.strictSleepFirewall = { strictSleepArgs = $0 }
    changingMode.holdForSleep()
    check(strictSleepArgs == [], "a sleep while switching to strict mode cannot reuse ordinary direct-peer exceptions")

    let retry = Monitor(settings: settings, history: [], testing: true)
    retry.kill.active = true
    retry.firewall = { _ in throw ShellError(status: 3, output: "Rules remain") }
    await retry.restoreConnection()
    check(retry.kill.active && retry.kill.error != nil && !retry.kill.suppressed, "a failed manual release keeps the block visible and starts no recovery window")
    retry.firewall = { _ in "inactive" }
    await retry.restoreConnection()
    check(!retry.kill.active && retry.kill.error == nil && retry.kill.suppressed, "retrying a successful release starts the recovery window")
    retry.reblockTask?.cancel()

    let toggled = Monitor(settings: settings, history: [], testing: true)
    toggled.verificationFirewall = { _ in }
    toggled.firewall = { _ in "inactive" }
    var pending: CheckedContinuation<[String], Never>?
    toggled.verificationAddresses = { _ in await withCheckedContinuation { pending = $0 } }
    let setup = Task { await toggled.reconcileProtection() }
    while pending == nil { await Task.yield() }
    toggled.update { $0.strictProtection = false }
    await toggled.reconcileStrictSetting()
    check(!toggled.kill.active, "disabling strict protection releases it without waiting for slow DNS discovery")
    pending?.resume(returning: ["192.0.2.10"])
    await setup.value
    check(!toggled.kill.active, "cancelled discovery cannot restore a disabled verification hold")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "Whereabouts-firewall-test-\(UUID().uuidString)")
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let rules = root.appending(path: "rules")
        let stub = root.appending(path: "pfctl")
        // pf is on only once it has been asked to be, as after a boot.
        let enabled = root.appending(path: "enabled")
        let token = root.appending(path: "token")
        let fault = root.appending(path: "fault")
        let script = """
        #!/bin/bash
        fault=$(cat \(Privileged.q(fault.path)) 2>/dev/null)
        case "$*" in
          '-s rules') echo 'anchor "com.apple/*"' ;;
          '-s info') if [ -f \(Privileged.q(enabled.path)) ]; then echo 'Status: Enabled'; else echo 'Status: Disabled'; fi ;;
          '-E') touch \(Privileged.q(enabled.path)); echo 'Token : fixture' ;;
          *'-f -') cat > \(Privileged.q(rules.path)) ;;
          *'-F all') [ "$fault" != flush ] || exit 1
                     if [ "$fault" != residual ]; then : > \(Privileged.q(rules.path)); fi ;;
          *'-s rules') [ "$fault" != read ] || exit 1; cat \(Privileged.q(rules.path)) ;;
          '-X retry') [ "$fault" != token ] || exit 1 ;;
          '-X stale') echo 'pf: token invalid' >&2; exit 1 ;;
        esac
        exit 0
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let helper = root.appending(path: "helper.sh")
        let content = KillSwitch.helperScript.replacingOccurrences(of: "PFCTL=/sbin/pfctl", with: "PFCTL=\(Privileged.q(stub.path))")
            .replacingOccurrences(of: Privileged.q(KillSwitch.tokenFile), with: Privileged.q(token.path))
        try content.write(to: helper, atomically: true, encoding: .utf8)
        let services: [String: [String: Any]] = [
            "Setup:/Network/Service/active/IPSec": ["RemoteAddress": "198.51.100.1"],
            "Setup:/Network/Service/dialing/PPP": ["CommRemoteAddress": "2001:db8::2"],
            "Setup:/Network/Service/stopped/VPN": ["RemoteAddress": "198.51.100.2"],
            "Setup:/Network/Service/thirdparty/VPN": ["RemoteAddress": "vpn.example"],
            "Setup:/Network/Service/active/IPv4": ["RemoteAddress": "198.51.100.88"],
        ]
        let vpnPeers = KillSwitch.configuredVPNPeers(in: services) { $0 != "stopped" }
        check(vpnPeers == ["198.51.100.1", "2001:db8::2"], "only active VPN services with configured numeric servers grant peer exceptions")
        var resolved: [String] = []
        func arguments(strict: Bool, includeLookups: Bool = true) -> [String] {
            KillSwitch.holdAddresses(strict: strict, includeLookups: includeLookups, resolve: { host in
                resolved.append(host)
                switch host {
                case "api.ipify.org": return ["192.0.2.20", "fe80::1%en0"]
                case "ipv4.icanhazip.com": return ["192.0.2.21"]
                default: return ["2001:db8::1", "192.0.2.20"]
                }
            }, dns: { ["dns:1.1.1.1"] }, vpnPeers: { vpnPeers },
               sleepPeers: { _ in ["198.51.100.1", "198.51.100.88"] })
        }
        let bootstrap = arguments(strict: true, includeLookups: false)
        check(bootstrap == ["dns:1.1.1.1", "vpn:198.51.100.1", "vpn:2001:db8::2"] && resolved.isEmpty, "strict bootstrap permits configured peers and DNS before hostname resolution")
        let strict = arguments(strict: true)
        check(resolved == ["api.ipify.org", "ipv4.icanhazip.com"] + Provider.builtIns.map(\.rawValue),
              "both public IP echoes and every metadata host pass through the resolver")
        _ = try await run("/bin/bash", [helper.path, "verify"] + strict)
        let emitted = try String(contentsOf: rules, encoding: .utf8)
        _ = try await run("/sbin/pfctl", ["-n", "-f", rules.path])
        check(true, "macOS accepts the full strict ruleset in no-action mode")
        check(!emitted.contains("pass quick on {") && emitted.contains("to 192.0.2.20 port 443") && emitted.contains("to 1.1.1.1 port 53"),
              "strict firewall permits verification ports without a blanket tunnel bypass")
        check(emitted.contains("from any to 198.51.100.1 flags any") && emitted.contains("block drop quick all"), "strict firewall allows known VPN peers and drops other internet traffic")
        check(emitted.contains("to 192.0.2.21 port 443") && !emitted.contains("198.51.100.88"), "strict rules admit both echo services and omit the unrelated split-tunnel peer")
        let state = try await run("/bin/bash", [helper.path, "status"])
        check(state.trimmingCharacters(in: .whitespacesAndNewlines) == "verifying", "the helper identifies a verification hold after an app restart")
        _ = try await run("/bin/bash", [helper.path, "hold"] + arguments(strict: false))
        check(try String(contentsOf: rules, encoding: .utf8).contains("from any to 198.51.100.88 flags any"), "ordinary sleep holds still use their own direct-peer exceptions")
        check(try String(contentsOf: rules, encoding: .utf8).contains("pass quick on {"), "ordinary sleep holds retain their existing tunnel behavior")
        check((try? String(contentsOf: token, encoding: .utf8)) == "fixture\n", "pf is asked for one reference while it stays on")
        // A reboot or power loss while blocked: pf is off again, and the token file is still there.
        try fm.removeItem(at: enabled)
        let blockedAgain = (try? await run("/bin/bash", [helper.path, "engage"])) != nil
        check(blockedAgain && fm.fileExists(atPath: enabled.path), "a token left by an earlier boot doesn't stop the next block")
        for problem in ["flush", "residual", "read"] {
            try "block drop quick all".write(to: rules, atomically: true, encoding: .utf8)
            try problem.write(to: fault, atomically: true, encoding: .utf8)
            let result = try? await run("/bin/bash", [helper.path, "release"])
            check(result == nil && fm.fileExists(atPath: token.path), "release reports \(problem) and preserves the PF references")
        }
        let unavailable = try? await run("/bin/bash", [helper.path, "status"])
        check(unavailable == nil, "unreadable firewall rules are never reported inactive")
        try "stale\nfixture\nretry\n".write(to: token, atomically: true, encoding: .utf8)
        try "token".write(to: fault, atomically: true, encoding: .utf8)
        let partial = try? await run("/bin/bash", [helper.path, "release"])
        check(partial == nil && (try? String(contentsOf: token, encoding: .utf8)) == "retry\n", "partial release retains exactly the failed reference")
        try fm.removeItem(at: fault)
        _ = try await run("/bin/bash", [helper.path, "release"])
        check(!fm.fileExists(atPath: token.path), "release drops every reference it took")
    } catch { check(false, "firewall rule fixture failed: \(error)") }
}
