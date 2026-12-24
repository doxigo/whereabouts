import Foundation

/// `--demo [safe|blocked|stopped|online|clock|setup]`: made-up state for README screenshots. Nothing is looked up,
/// saved, announced or blocked, so it can run beside the real app without touching it. Only the practice in `setup`
/// sends its notification, because you asked for it.
/// Addresses come from the documentation ranges (RFC 5737 / RFC 3849).
/// With it, `--settings "Your Rule"` opens that page of Settings, and `-theme light|dark`
/// (read by UserDefaults from the arguments) fixes the appearance.
enum Demo {
    static let scenario: String? = {
        guard CommandLine.arguments.contains("--demo") else { return nil }
        return value(after: "--demo") ?? "safe"
    }()
    static var enabled: Bool { scenario != nil }
    static var settingsPage: SettingsPage? { enabled ? value(after: "--settings").flatMap(SettingsPage.init) : nil }
    private static var blocked: Bool { scenario == "blocked" }
    private static var stopped: Bool { scenario == "stopped" }

    private static func value(after flag: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: flag), args.indices.contains(i + 1), !args[i + 1].hasPrefix("-") else { return nil }
        return args[i + 1]
    }

    static var settings: AppSettings {
        var s = AppSettings()
        if scenario == "setup" { return s }
        s.ruleMode = .allowlist
        s.countries = ["PT", "NL", "DE"]
        s.domains = ["github.com", "wikipedia.org", "example.com"]
        s.browserWatch = true
        s.siteRules = [SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "PT", country: "Portugal", city: "Lisbon")])]
        s.killSwitch = true
        s.homeTimeZone = "Europe/Lisbon"
        s.homeRegion = "PT"
        return s
    }

    static var history: [HistoryEntry] {
        let now = Date().timeIntervalSince1970 * 1000, day = 1_440.0
        func entry(_ minutesAgo: Double, _ code: String, _ country: String, _ city: String) -> HistoryEntry {
            // The same providers and addresses as in `apply`.
            let (ip, isp) = switch code {
            case "CA": ("198.51.100.24", "Example Telecom")
            case "US": ("198.51.100.7", "Example Cloud")
            default: ("203.0.113.42", "Example Transit")
            }
            return HistoryEntry(ts: now - minutesAgo * 60_000, ip: ip, countryCode: code, country: country, city: city, isp: isp,
                                isVpn: code != "CA", status: settings.countries.contains(code) ? .safe : .violation)
        }
        var list = [entry(34, "PT", "Portugal", "Lisbon"), entry(38, "CA", "Canada", "Toronto"), entry(125, "PT", "Portugal", "Lisbon"),
                    entry(day + 240, "NL", "Netherlands", "Amsterdam"), entry(3 * day + 95, "DE", "Germany", "Berlin")]
        if stopped || scenario == "online" { list.insert(entry(1, "CA", "Canada", "Toronto"), at: 0) }
        if blocked { list.insert(entry(1, "US", "United States", "Ashburn"), at: 0) }
        if scenario == "activity" {
            // The same place again after a break, an answer that said nothing, and more than the list shows at first.
            list.insert(entry(8, "PT", "Portugal", "Lisbon"), at: 0)
            list.insert(HistoryEntry(ts: now - 36 * 60_000, status: .unknown), at: 2)
            list += [entry(4 * day, "GB", "United Kingdom", "Newcastle upon Tyne"), entry(5 * day, "US", "United States", "Ashburn"),
                     entry(9 * day, "JP", "Japan", "Tokyo"), entry(12 * day, "PT", "Portugal", "Porto")]
            list[list.count - 4].isp = "A deliberately long international telecommunications provider name"
        }
        return list
    }

    @MainActor static func apply(to m: Monitor) {
        if scenario == "setup" { m.setup = FirstSetup() }
        if scenario == "timeline" {
            m.timeline = timeline
            m.update { $0.protectionTimeline = true }
        }
        let checked = Date().addingTimeInterval(-40)
        // What the warnings compare with, so nothing of this Mac shows.
        m.systemTimeZone = scenario == "clock" ? "America/Toronto" : "Europe/Lisbon"
        m.systemRegion = "PT"
        m.systemAccess.automatic = { false }
        // The real name would show in screenshots, and warn if it has the owner's in it.
        m.computerName = ComputerName.Names(name: "MacBook Pro", host: "MacBook-Pro")
        m.settingsSite = settings.siteRules.first?.domain ?? ""
        if blocked {
            let loc = Location(ip: "198.51.100.7", country: "United States", countryCode: "US", city: "Ashburn",
                               isp: "Example Cloud", isVpn: true, timeZone: "America/New_York", lat: 39.04, lon: -77.49)
            let reason = "You appear in the United States, which isn’t one of your countries."
            m.geo = GeoStatus(kind: .violation, location: loc, checkedAt: checked, message: reason, vpnName: "WireGuard")
            m.kill = KillSwitchStatus(active: true, reason: reason)
        } else if stopped || scenario == "online" {
            let loc = Location(ip: "198.51.100.24", country: "Canada", countryCode: "CA", city: "Toronto",
                               isp: "Example Telecom", isVpn: false, timeZone: "America/Toronto", lat: 43.65, lon: -79.38)
            let reason = "You appear in Canada, which isn’t one of your countries."
            m.geo = GeoStatus(kind: .violation, location: loc, checkedAt: checked, message: reason)
            m.vpn = UsualVPN(name: "WireGuard", canStart: true)
            m.kill = stopped ? KillSwitchStatus(active: true, reason: reason)
                : KillSwitchStatus(reblockAt: Date().addingTimeInterval(Monitor.reblockDelay))
        } else {
            let loc = Location(ip: "203.0.113.42", country: "Portugal", countryCode: "PT", city: "Lisbon",
                               isp: "Example Transit", isVpn: true, timeZone: "Europe/Lisbon", lat: 38.72, lon: -9.14)
            m.geo = GeoStatus(kind: .safe, location: loc, checkedAt: checked,
                              message: "You appear in Portugal, one of your countries.", vpnName: "WireGuard")
        }
        let place = m.geo.location?.cityPlace ?? "", home = m.geo.kind == .safe
        m.site = SiteWatchStatus(state: home ? .match : .mismatch, browser: "Safari", host: "bank.example", rule: settings.siteRules.first,
                                 message: !home ? "bank.example should see you in Lisbon, Portugal, but it sees you in \(place)."
                                     : "bank.example sees you in \(place), as it should.")
        m.leak = LeakStatus(
            ipv6: ExitCheck(state: .ok, ip: "2001:db8:4a::17", isp: "Example Transit",
                            message: "Your IPv6 exit is in Portugal too."),
            udp: ExitCheck(state: .ok, ip: "203.0.113.42", isp: "Example Transit",
                           message: "UDP leaves from your IP address too, so WebRTC shows sites nothing new."),
            dns: DnsCheck(state: .ok, resolvers: [DnsResolver(address: "10.64.0.1", iface: "utun4", isPrivate: true)],
                          message: "DNS goes through the VPN tunnel."))
        // With the kill switch engaged nothing past the local network answers.
        m.reach = [("github.com", 38), ("wikipedia.org", 52), ("example.com", 61)].map {
            ReachResult(host: $0.0, status: blocked || stopped ? .blocked : .reachable, latencyMs: blocked || stopped ? nil : $0.1)
        }
    }

    /// Nothing is looked up, so a rule you choose is held against the made-up place.
    @MainActor static func judge(_ m: Monitor) {
        guard ["setup", "safe"].contains(scenario), let location = m.geo.location else { return }
        let verdict = evaluateLocation(location, m.settings)
        m.geo.kind = verdict.kind
        m.geo.message = verdict.message
        m.kill.active = verdict.kind == .violation && m.settings.killSwitch
    }

    static var timeline: [ProtectionEvent] {
        let now = Date()
        return [
            ProtectionEvent(date: now, category: "Location check",
                            detail: "",
                            location: TimelineLocation(place: "Lisbon, Portugal", ip: "203.0.113.42", asn: 64500, isp: "Example Transit",
                                                       source: "ipwho.is", message: "You appear in Portugal, one of your countries.")),
            ProtectionEvent(date: now.addingTimeInterval(-65), category: "Connection", detail: "Network route changed."),
            ProtectionEvent(date: now.addingTimeInterval(-90), category: "Firewall error",
                            detail: "Strict mode could not be set up. Go online anyway, then set it up again under Settings › Your Rule."),
            ProtectionEvent(date: now.addingTimeInterval(-120), category: "Firewall", detail: "Restricted internet while verifying the connection."),
            ProtectionEvent(date: now.addingTimeInterval(-180), category: "Location check", detail: "Location services did not answer while the firewall was active."),
            ProtectionEvent(date: now.addingTimeInterval(-86400), category: "Recording", detail: "Event log turned on."),
        ]
    }
}
