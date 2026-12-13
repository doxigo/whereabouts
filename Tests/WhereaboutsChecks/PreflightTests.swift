@testable import WhereaboutsCore
import Foundation

@MainActor func preflightTests(_ check: (Bool, String) -> Void) async {
    var settings = AppSettings()
    settings.sensitiveAppIP = "192.0.2.10"
    settings.sensitiveAppIDs = ["test.app"]
    let location = Location(ip: "192.0.2.10", countryCode: "NO", asn: 64500, timeZone: "Europe/Oslo")
    var geo = GeoStatus(kind: .safe, location: location)
    var leak = LeakStatus(ipv6: ExitCheck(state: .none, message: ""), udp: ExitCheck(state: .ok, message: ""),
                          dns: DnsCheck(state: .ok, message: ""))
    var firewall = KillSwitchStatus()

    func passes(geoCurrent: Bool = true, leakCurrent: Bool = true, zone: String = "Europe/Oslo", error: String? = nil) -> Bool {
        PreflightReport(settings: settings, geo: geo, leak: leak, zone: zone, locationCurrent: geoCurrent,
                        diagnosticsCurrent: leakCurrent, firewall: firewall, settingsError: error).passed
    }
    check(passes(), "preflight permits a matching pin, known network, matching clock and verified diagnostics")
    check(!passes(geoCurrent: false) && !passes(leakCurrent: false), "preflight waits for fresh location and diagnostics")
    check(!passes(zone: "Europe/London") && !passes(error: "Unreadable settings"), "time zone mismatch and broken settings fail preflight")
    geo.kind = .violation
    check(!passes(), "a location rule violation overrides an exact IPv4 pin")
    geo.kind = .safe
    geo.location?.asn = nil
    check(!passes(), "an unknown ASN cannot pass preflight")
    geo.location = location
    settings.sensitiveAppIP = "192.0.2.11"
    check(!passes(), "a changed public IP fails preflight")
    settings.sensitiveAppIP = ""
    check(!passes(), "preflight requires at least one configured connection rule")
    let profile = ConnectionProfile(name: "Network", locations: [SiteLocation(countryCode: "NO", country: "Norway")], asns: [64501])
    settings.connectionProfiles = [profile]
    settings.activeProfileID = profile.id
    settings.connectionProfilesEnabled = true
    check(!passes(), "the active profile must contain the observed ASN")
    settings.connectionProfiles[0].asns = [64500]
    check(passes(), "a matching profile can replace a pin")
    firewall.degraded = true
    check(!passes(), "an unverified firewall cannot pass preflight")
    firewall = KillSwitchStatus(active: true)
    check(!passes(), "an active firewall cannot pass preflight")
    firewall = KillSwitchStatus()
    leak.dns.state = .inconclusive
    check(!passes(), "inconclusive DNS blocks protected launch")
    leak.dns.reason = "DNS path unknown"
    let unresolved = PreflightReport(settings: settings, geo: geo, leak: leak, zone: "Europe/Oslo",
                                     locationCurrent: true, diagnosticsCurrent: true, firewall: firewall)
    check(unresolved.failed?.state == .waiting && unresolved.failed?.detail == leak.dns.reason,
          "unverified DNS explains why preflight is waiting without reporting a confirmed leak")
    settings.dnsCheck = false
    check(passes(), "disabled DNS does not require evidence")
    leak.udp.state = .differs
    check(!passes(), "a second public UDP address fails preflight")
    settings.udpCheck = false
    leak.ipv6.state = .unknown
    check(!passes(), "unknown IPv6 is different from no IPv6 route")
    settings.ipv6Check = false
    check(passes(leakCurrent: false), "disabled diagnostics do not require a leak timestamp")
    settings.matchTimeZone = true
    settings.homeTimeZone = "Europe/London"
    settings.homeTimeApps = settings.sensitiveAppIDs
    check(!passes(), "a selected app held to a different home time cannot pass")
    settings.sensitiveAppIDs = ["test.second", "test.app"]
    check(!passes(), "every app on the shared filter waits while one app's home time conflicts")
    settings.homeTimeApps = ["test.unrelated"]
    check(passes(), "a non-selected home time app cannot block the shared filter")
    settings.matchTimeZone = false

    let now = DispatchTime.now()
    var receipt = FilterReceipt(sequence: 4, checkedAt: now, deadline: now + 15, applied: true, allowed: true)
    check(receipt.confirms(now, since: 4, now: now + 1), "fresh confirmation matches the current observation")
    check(!receipt.confirms(now, since: 5, now: now + 1) && !receipt.confirms(now + 1, since: 4, now: now + 1),
          "earlier requests and checks cannot authorize launch")
    check(!receipt.confirms(now, since: 4, now: now + 15), "expired filter confirmation cannot authorize launch")
    receipt = FilterReceipt(sequence: 5, checkedAt: now, deadline: now + 15, applied: false, allowed: true)
    check(!receipt.confirms(now, since: 5, now: now + 1), "a different filter selection cannot grant launch")
    receipt = FilterReceipt(sequence: 6, checkedAt: now, deadline: now + 15, applied: true, allowed: false)
    check(!receipt.confirms(now, since: 6, now: now + 1), "an explicit filter denial cannot grant launch")

    let monitor = Monitor(settings: settings, history: [], testing: true)
    monitor.systemTimeZone = "Europe/Oslo"
    monitor.lookup = { (location, .ipWho) }
    let diagnostics = leak
    monitor.leakProbe = { _ in diagnostics }
    let result = await monitor.runPreflight()
    check(result.passed, "one-off preflight works with simulated diagnostics and no filter")
    let launch = await monitor.launchProtectedApp("test.app")
    check(!launch.passed, "one-off preflight never replaces the filter for protected launch")
    monitor.leakProbe = { [weak monitor] _ in
        monitor?.update { $0.sensitiveAppIDs = ["test.app"] }
        return diagnostics
    }
    let edited = await monitor.runPreflight()
    check(!edited.passed, "changing the app selection during diagnostics invalidates a preflight")
    monitor.leakProbe = { _ in diagnostics }
    monitor.lookup = { [weak monitor] in
        monitor?.markChecking()
        return (location, .ipWho)
    }
    let changed = await monitor.runPreflight()
    check(!changed.passed, "a route change during a location probe invalidates a preflight")
    monitor.markChecking()
    check(!monitor.preflightReport.passed && monitor.preflightDeadline == nil, "route changes revoke previous preflight evidence")
}
