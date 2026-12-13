import Foundation
@testable import WhereaboutsCore

@MainActor func monitoringTests(_ check: (Bool, String) -> Void) async {
    let exit = Location(ip: "198.51.100.10", countryCode: "XB", city: "Exit", isp: "Tunnel", asn: 64500)
    let services = "* (Connected) ID VPN \"Work VPN\"\n* (Disconnected) ID VPN \"Old\""
    check(uniqueVPNService(in: services) == "Work VPN", "only a connected VPN service can select a profile")
    check(uniqueVPNService(in: services + "\n* (Connected) ID VPN \"Other\"") == nil, "multiple VPN services cannot select arbitrarily")
    let profile = ConnectionProfile(name: "Travel", locations: [SiteLocation(countryCode: "XB", country: "Exit")],
                                    asns: [64500], vpnService: "Work VPN", trustedIPv4: exit.ip)
    check(matchingProfile([profile], ip: exit.ip, vpn: "work vpn") == profile, "both connection conditions match")
    check(matchingProfile([profile], ip: exit.ip, vpn: "Work VPN 2") == nil, "VPN service requires a full name")
    check(matchingProfile([profile], ip: nil, vpn: "Work VPN") == nil, "unknown network never satisfies an address match")
    check(matchingProfile([profile, profile], ip: exit.ip, vpn: "Work VPN") == nil, "ambiguous automatic selection fails closed")
    var automatic = AppSettings()
    automatic.connectionProfiles = [profile]
    automatic.activeProfileID = profile.id
    automatic.connectionProfilesEnabled = true
    automatic.automaticProfiles = true
    let monitor = Monitor(settings: automatic, testing: true)
    monitor.lookup = { (exit, .ipWho) }
    await monitor.checkGeo()
    check(monitor.geo.kind == .unknown && monitor.effectiveSettings.activeProfile == nil, "automatic profiles ignore the previous manual selection")
    monitor.geo.vpnName = "Work VPN"
    await monitor.checkGeo()
    check(monitor.geo.kind == .safe && monitor.effectiveSettings.activeProfile == profile, "automatic selection enforces location and ASN")
    monitor.markChecking()
    check(monitor.effectiveSettings.activeProfile == nil, "a route change clears the automatic selection")

    let moving = Monitor(testing: true)
    moving.geo = GeoStatus(kind: .safe, location: exit, vpnName: "Work VPN")
    moving.leakCheckedAt = .now
    let newExit = Location(ip: "203.0.113.1", countryCode: "XA")
    var pending: CheckedContinuation<(Location, Provider)?, Never>?
    var probes = 0
    moving.lookup = {
        probes += 1
        if probes == 1 { return await withCheckedContinuation { pending = $0 } }
        return (newExit, .ipWho)
    }
    let oldLookup = Task { await moving.checkGeo() }
    while pending == nil { await Task.yield() }
    let queued = Task { await moving.checkGeo() }
    while !moving.geoRecheckQueued { await Task.yield() }
    moving.networkChanged()
    moving.networkChanged()
    let revoked = await queued.value
    check(revoked.kind == .checking && moving.geo.vpnName == nil && moving.leakCheckedAt == nil,
          "network notifications revoke the previous VPN, diagnostics and queued approval immediately")
    await moving.netDebounce?.value
    await moving.wakeTask?.value
    check(probes == 2 && moving.geo.location == newExit, "a VPN event burst triggers one fresh check without waiting for the old provider")
    pending?.resume(returning: (exit, .ipWho))
    _ = await oldLookup.value
    check(moving.geo.location == newExit && !moving.geoInFlight, "the previous route cannot overwrite a completed network refresh")

    var oldProbe: CheckedContinuation<LeakStatus, Never>?
    moving.leakProbe = { _ in await withCheckedContinuation { oldProbe = $0 } }
    let oldLeaks = Task { await moving.checkLeaks() }
    while oldProbe == nil { await Task.yield() }
    moving.sensitiveApps.preflighting = true
    moving.lookup = { (exit, .ipWho) }
    moving.leakProbe = { baseline in LeakStatus(dns: DnsCheck(state: baseline == exit ? .ok : .unknown, message: "current route")) }
    moving.networkChanged()
    await moving.netDebounce?.value
    await moving.wakeTask?.value
    check(moving.leak.dns.state == .ok, "an old preflight cannot delay automatic diagnostics for the new route")
    moving.sensitiveApps.preflighting = false
    oldProbe?.resume(returning: LeakStatus(dns: DnsCheck(state: .leak, message: "old route")))
    await oldLeaks.value
    check(moving.leak.dns.message == "current route" && !moving.leakInFlight, "an old DNS result cannot replace the new result")

    check(AlibiHost.isTabHint(Data(#"{"tabChanged":true}"#.utf8)), "accept a tab change hint")
    check(!AlibiHost.isTabHint(Data(#"{"tabChanged":true,"host":"fake.example"}"#.utf8)), "reject externally supplied tab data")
    let custom = "https://geo.example.test/lookup"
    let invalid = ["http://geo.example.test", "https://name:pass@geo.example.test", custom + "?query", custom + "#part",
                   "https://geo.example.test:8080/", "https:///"]
    check(invalid.allSatisfy { customEndpoint($0) == nil }, "custom provider rejects credentials, queries and insecure endpoints")
    check(customEndpoint(custom, ip: exit.ip)?.query == "ip=198.51.100.10", "address lookup uses a single IP argument")
    check(customEndpoint(custom, ip: "invalid") == nil, "invalid address cannot reach custom endpoint")
    let sample = Data(#"{"success":true,"ip":"198.51.100.10","country_code":"xb","connection":{"isp":"Tunnel","asn":64500}}"#.utf8)
    let parsed = try? parseCustomLocation(sample, ip: nil)
    check(parsed?.countryCode == "XB" && parsed?.asn == 64500 && parsed?.isp == "Tunnel", "custom provider reads required evidence")
    check((try? parseCustomLocation(sample, ip: "198.51.100.11")) == nil, "custom endpoint must identify the requested address")
    let ipv6 = Data(#"{"success":true,"ip":"2001:db8::1","country_code":"XB"}"#.utf8)
    check((try? parseCustomLocation(ipv6, ip: nil)) == nil && (try? parseCustomLocation(ipv6, ip: "2001:db8::1")) != nil,
          "only diagnostic metadata can use IPv6")
    var customSettings = AppSettings()
    customSettings.customLookupURL = custom
    customSettings.countries = ["XB"]
    customSettings.confirmViolations = true
    check(customSettings.lookupHosts == ["geo.example.test"], "custom strict holds resolve only the configured lookup service")
    let single = Monitor(settings: customSettings, testing: true)
    single.lookup = { (exit, .custom) }
    single.confirm = confirmLocationViolation
    await single.checkGeo()
    check(single.geo.confirmed == false, "custom violation waits on the first observation")
    await single.checkGeo()
    check(single.geo.confirmed == true, "custom violation can use a repeated observation")

    customSettings.killSwitch = true
    customSettings.strictProtection = true
    let strict = Monitor(settings: customSettings, testing: true)
    strict.geo = GeoStatus(kind: .safe, location: exit)
    strict.lookup = { (exit, .custom) }
    var order: [String] = []
    strict.verificationFirewall = { _ in order.append("hold") }
    strict.confirm = { _, _, _, _ in order.append("confirm"); return false }
    await strict.checkGeo()
    check(order.first == "hold" && order.contains("confirm") && strict.kill.verifying, "strict mode holds before confirming a formerly safe exit")

    let unavailable = Monitor(testing: true)
    await unavailable.checkGeo()
    check(unavailable.geo.kind == .offline, "unreachable network uses an injected probe")
    unavailable.reachability = { true }
    await unavailable.checkGeo()
    check(unavailable.geo.kind == .unknown, "unreachable provider on an otherwise working link is unknown")
    unavailable.settingsNeedRecovery = true
    unavailable.lookup = { (exit, .ipWho) }
    await unavailable.checkGeo()
    check(unavailable.geo.kind == .unknown && unavailable.geo.location == nil, "unreadable settings suspend checks")

    var domains = AppSettings()
    domains.domains = ["demo.example"]
    let reach = Monitor(settings: domains, testing: true)
    reach.reachProbe = { _, port, _ in port == 80 ? 17 : nil }
    await reach.checkReach()
    check(reach.reach.first?.latencyMs == 17, "a second port can establish reachability")
    reach.reachProbe = { _, _, _ in nil }
    await reach.checkReach()
    check(reach.reach.first?.status == .blocked, "both ports must fail before marking a host blocked")
}
