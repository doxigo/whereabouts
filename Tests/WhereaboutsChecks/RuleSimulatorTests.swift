@testable import WhereaboutsCore
import AppKit

@MainActor func ruleSimulatorTests(_ check: (Bool, String) -> Void) async {
    var input = SimulatedConnection(country: "NO", city: "Oslo", asn: 64500, isp: "Example", vpn: "Test VPN", site: "bank.example")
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
    rules.connectionProfilesEnabled = true
    rules.automaticProfiles = true
    rules.connectionProfiles = [
        ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "NO", country: "Norway")],
                          asns: [64500], vpnService: "Test VPN", trustedIPv4: "192.0.2.1")
    ]
    check(input.simulate(settings: rules)?.profile == "Work", "simulation matches the supplied VPN service and IPv4")
    input.vpn = ""
    check(input.simulate(settings: rules)?.geo.kind == .unknown, "a missing VPN service prevents an automatic profile match")
    trialTests(check)
}

/// "Try your rules" may only promise what would really happen, and nothing it says may move the map.
@MainActor private func trialTests(_ check: (Bool, String) -> Void) {
    let m = Monitor(settings: AppSettings(), history: [], testing: true), another = SimulatedConnection.another
    var tried = SimulatedConnection(country: "NL")
    func title(_ answer: String, _ start: String = "If you appeared in the Netherlands") -> Bool { m.trial(tried)?.title == "\(start),\n\(answer)." }
    func fact(_ name: String) -> String? { m.trial(tried)?.facts.first { $0.name == name }?.value }

    check(m.trial(SimulatedConnection()) == nil, "nothing is answered before you choose a country")
    check(title("nothing would happen") && m.trial(tried)?.why == "You have no rule yet." && m.trial(tried)?.mark == .here, "without a rule no place looks approved")
    m.update { $0.ruleMode = .allowlist; $0.countries = ["PT"]; $0.killSwitch = true; $0.alerts.notifications = true; $0.confirmViolations = true }
    check(title("your internet would stop and you’d be told") && m.trial(tried)?.why == "The Netherlands isn’t one of your countries." && m.trial(tried)?.mark == .stopped, "a stop is said with its reason")
    check(fact("Your internet") == "Stops once a second check agrees" && fact("You get") == "A notification", "and when it comes, and how you hear of it")
    m.update { $0.strictProtection = true }
    check(fact("Your internet") == "Stops right away", "strict mode doesn't wait for a second check")
    tried.lookup = .failure
    check(title("your internet would stop until a check is fine", "If no check got an answer") && m.trial(tried)?.mark == .stopped, "nor for an answer")
    m.update { $0.strictProtection = false }
    check(title("you’d stay online", "If no check got an answer") && m.trial(tried)?.mark == .here, "without it you stay online")
    tried.lookup = .offline
    check(title("nothing would happen", "If you were offline"), "being offline is no slip")
    tried.lookup = .location

    m.kill.needsSetup = true
    check(title("you’d be told, but stay online") && m.trial(tried)?.cannotStop == true && m.trial(tried)?.mark == .warning && fact("Your internet") == nil, "a stop that isn't set up is no stop")
    m.kill.needsSetup = false
    m.muted = true
    check(title("your internet would stop") && m.trial(tried)?.mute == true && fact("You get") == nil, "a notification that macOS holds back isn't promised")
    m.update { $0.killSwitch = false }
    check(title("only the menu bar would show it") && fact("Your internet") == "Stays on, stopping it is turned off", "nor anything else that's off")
    m.update { $0.alerts.sound = true; $0.alerts.edgeLine = true }
    check(title("you’d be told, but stay online") && fact("You get") == "A sound and a red line on every display", "what's on is named")
    m.muted = false

    m.update { $0.killSwitch = true; $0.browserWatch = true; $0.siteRules = [SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "PT", country: "Portugal", city: "Lisbon")], killSwitch: true)] }
    check(m.trial(tried)?.websites.isEmpty == true, "with the internet stopped no website sees anything")
    (tried.country, tried.city) = ("PT", "Lisbon")
    check(title("nothing would happen", "If you appeared in Lisbon") && m.trial(tried)?.mark == .fine && m.trial(tried)?.facts.isEmpty == true, "the right place is fine")
    tried.city = another
    check(title("it would be fine, except for bank.example", "If you appeared elsewhere in Portugal") && m.trial(tried)?.mark == .warning
          && m.trial(tried)?.websites.first?.what == "Only in Lisbon. Opening it would stop your internet.", "but not while a website of yours would see the wrong one")
    tried.city = ""
    check(m.trial(tried)?.websites.first?.what == "Only in Lisbon. Without a city, Whereabouts couldn’t tell.", "a place without a city proves nothing")

    m.update { $0.ispMode = .allowlist; $0.expectedIsps = ["One"]; $0.browserWatch = false }
    tried.isp = another
    check(m.trial(tried)?.why == "That provider isn’t one you allow." && m.trial(tried)?.mark == .stopped, "another provider is never taken for one of yours")

    let work = ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "NL", country: "Netherlands")], asns: [64500])
    m.update { $0.ispMode = .off; $0.countries = []; $0.connectionProfiles = [work]; $0.activeProfileID = work.id; $0.connectionProfilesEnabled = true }
    (tried.country, tried.asn) = ("NL", 64500)
    check(title("nothing would happen") && m.trial(tried)?.why == "That matches your profile “Work”.", "a profile's own place and network are fine")
    tried.asn = 64496
    check(m.trial(tried)?.why == "That doesn’t match your profile “Work”.", "and another network isn't")

    let bold: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .kern: -0.3], small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13)]
    var wide: [String] = []
    for mode in [RuleMode.allowlist, .blocklist] {
        m.update { $0 = AppSettings(); $0.countries = ["PT"]; $0.ruleMode = mode; $0.killSwitch = true }
        for country in Countries.all {
            for city in ["", another] {
                let trial = m.trial(SimulatedConnection(country: country.code, city: city))!, lines = trial.title.split(separator: "\n").map(String.init)
                if lines.count != 2 || lines.contains(where: { ($0 as NSString).size(withAttributes: bold).width > 492 }) || (trial.why as NSString).size(withAttributes: small).width > 492 { wide.append(country.code) }
            }
        }
    }
    check(wide.isEmpty, "every country's answer takes the same three lines: \(wide)")
}
