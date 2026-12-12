@testable import WhereaboutsCore
import Foundation

@MainActor func ruleSimulatorTests(_ check: (Bool, String) -> Void) async {
    var input = SimulatedConnection(country: "NO", city: "Oslo", asn: "AS64500", isp: "Example", vpn: "Test VPN", site: "bank.example")
    var rules = AppSettings()
    rules.ruleMode = .allowlist
    rules.countries = ["NO"]
    rules.killSwitch = true
    let original = rules
    let allowed = input.simulate(settings: rules)
    check(allowed?.geo.kind == .safe && allowed?.permitsApps == true && allowed?.action == ProtectionAction.none,
          "simulation applies the same allowed country and app rules")
    input.country = "PT"
    let denied = input.simulate(settings: rules)
    check(denied?.geo.kind == .violation && denied?.action == .block(denied?.geo.message ?? "") && denied?.permitsApps == false,
          "simulation distinguishes Mac-wide blocking and denied app access")
    check(rules == original, "simulation never changes live settings")
    input.confirmed = false
    check(input.simulate(settings: rules)?.action == ProtectionAction.none, "simulation respects confirmation")
    rules.strictProtection = true
    check(input.simulate(settings: rules)?.action == .verify, "strict simulation holds a disputed violation")
    input.lookup = .failure
    check(input.simulate(settings: rules)?.geo.kind == .unknown, "failed lookup stays unknown")
    input.lookup = .offline
    check(input.simulate(settings: rules)?.geo.kind == .offline && input.simulate(settings: rules)?.action == .verify,
          "offline simulation respects strict mode")
    input.lookup = .location
    input.country = "NO"
    rules.browserWatch = true
    rules.siteRules = [SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "NO", country: "Norway", city: "Bergen")], killSwitch: true)]
    let site = input.simulate(settings: rules)
    check(site?.site.state == .mismatch && site?.action == .block(site?.site.message ?? ""), "simulated site rules can block a globally allowed location")
    input.city = ""
    check(input.simulate(settings: rules)?.site.state == .noLocation, "missing city cannot prove a site mismatch")
    input.asn = "wrong"
    check(input.simulate(settings: rules) == nil, "invalid simulator ASNs do not silently become missing evidence")
    input.asn = "64500"
    input.ip = "192.0.2.300"
    check(input.simulate(settings: rules) == nil, "invalid simulator IPv4 input produces no verdict")
    input.ip = "192.0.2.1"
    rules.connectionProfilesEnabled = true
    rules.automaticProfiles = true
    rules.connectionProfiles = [
        ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "NO", country: "Norway")],
                          asns: [64500], vpnService: "Test VPN", trustedIPv4: "192.0.2.1")
    ]
    check(input.simulate(settings: rules)?.profile == "Work", "simulation matches the supplied VPN service and IPv4")
    input.vpn = ""
    check(input.simulate(settings: rules)?.geo.kind == .unknown, "a missing VPN service prevents an automatic profile match")
}
