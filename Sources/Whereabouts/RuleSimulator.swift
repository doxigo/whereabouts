import SwiftUI

// "Try your rules" in Settings: click a country and see what would happen there. It goes by the same rules as a real
// check, but nothing is looked up, kept or changed.

enum SimulatedLookup: String, CaseIterable {
    case location = "A check sees you there"
    case failure = "No check gets an answer"
    case offline = "You’re offline"
}

struct SimulatedConnection {
    /// A city or provider that's none of yours. It must not look like one: names count as the same if one is in the other.
    static let another = "?"

    var lookup = SimulatedLookup.location
    var country: String?
    var city = ""
    var asn: Int?
    var isp = ""
    var ip = "192.0.2.1"
    var vpn = ""
    var site = ""
    var confirmed = true

    /// nil until there's a country.
    func simulate(settings: AppSettings) -> SimulatedVerdict? {
        guard lookup != .location || country != nil else { return nil }
        func known(_ text: String) -> String? { text.isEmpty ? nil : text }
        var rules = settings, reason: ViolationReason?
        let geo: GeoStatus
        if lookup == .location {
            let location = Location(ip: ip, country: Countries.name(country), countryCode: country, city: known(city), isp: known(isp), asn: asn)
            if rules.connectionProfilesEnabled && rules.automaticProfiles {
                rules.activeProfileID = matchingProfile(rules.connectionProfiles, ip: ip, vpn: known(vpn))?.id
            }
            let verdict = evaluateLocation(location, rules)
            reason = verdict.reason
            let confirmation = verdict.kind == .violation && rules.confirmViolations ? confirmed : nil
            geo = GeoStatus(kind: verdict.kind, location: location, message: verdict.message, confirmed: confirmation)
        } else {
            geo = lookup == .offline ? GeoStatus(kind: .offline, message: "No internet connection.")
                : GeoStatus(kind: .unknown, message: "No location service answered.")
        }
        let siteStatus = simulateSite(rules, geo: geo)
        let action = ProtectionState.action(settings: rules, geo: geo, site: siteStatus, kill: KillSwitchStatus(), paused: false)
        return SimulatedVerdict(geo: geo, reason: reason, site: siteStatus, action: action,
                                permitsApps: permitsSensitiveApps(geo.kind, location: geo.location, settings: rules),
                                profile: geo.location == nil ? nil : rules.activeProfile?.name)
    }

    private func simulateSite(_ settings: AppSettings, geo: GeoStatus) -> SiteWatchStatus {
        guard settings.browserWatch else { return SiteWatchStatus() }
        guard let host = normalizeDomain(site), let rule = matchRule(host, settings.siteRules) else { return SiteWatchStatus(state: .idle) }
        guard let location = geo.location, canEvaluateSite(location, rule: rule) else { return SiteWatchStatus(state: .noLocation, host: host, rule: rule) }
        let matches = locationSatisfies(location, rule)
        return SiteWatchStatus(state: matches ? .match : .mismatch, host: host, rule: rule, message: matches ? "" : "Only from \(rule.requirement)")
    }
}

struct SimulatedVerdict {
    let geo: GeoStatus
    let reason: ViolationReason?
    let site: SiteWatchStatus
    let action: ProtectionAction
    let permitsApps: Bool
    let profile: String?
}

/// The answer in words.
struct Trial {
    /// "If you appeared in Spain," and what would happen, each on a line of its own, and below them why. Always three lines,
    /// so the map stays where it is while you click on it.
    let title: String
    let why: String
    let mark: MapMark
    /// What the title leaves out.
    var facts: [(name: String, value: String)] = []
    /// Websites that would see the wrong place.
    var websites: [(domain: String, what: String)] = []
    /// It counts on something that doesn't work.
    var mute = false, cannotStop = false
}

extension Monitor {
    func trial(_ tried: SimulatedConnection) -> Trial? {
        let s = settings
        guard let result = tried.simulate(settings: s) else { return nil }
        let geo = result.geo, slip = geo.kind == .violation, asks = result.action != .none
        let stops = asks && !kill.needsSetup, notified = s.alerts.notifications && !muted
        let ways = [notified ? "a notification" : nil, s.alerts.sound ? "a sound" : nil, s.alerts.edgeLine ? "a red line on every display" : nil].compactMap { $0 }

        // With the internet stopped, no website sees anything.
        let websites = stops || !s.browserWatch || geo.location == nil ? [] : s.siteRules.compactMap { rule -> (String, String)? in
            var open = tried
            open.site = rule.domain
            guard let site = open.simulate(settings: s)?.site, site.state == .mismatch || site.state == .noLocation else { return nil }
            return (rule.domain, "Only in \(rule.places.formatted(.list(type: .or))). "
                    + (site.state == .noLocation ? "Without a city, Whereabouts couldn’t tell."
                       : rule.killSwitch && s.killSwitch && !kill.needsSetup ? "Opening it would stop your internet."
                       : notified || s.alerts.sound || rule.edgeLine ? "You’d be told when you open it." : "You’d only see it in the menu bar."))
        }

        let country = tried.country.map(Countries.phrase) ?? "", it = country.prefix(1).uppercased() + country.dropFirst()
        let avoids = s.ruleMode == .blocklist, profile = "your profile “\(result.profile ?? "")”"
        let start: String, why: String
        switch tried.lookup {
        case .location:
            let elsewhere = tried.city == SimulatedConnection.another
            start = headline(elsewhere ? "If you appeared elsewhere in" : "If you appeared in", [elsewhere || tried.city.isEmpty ? country : tried.city],
                             .or, others: "", tooLong: "this country")
            why = switch (geo.kind, result.reason) {
            case (.violation, .isp): "That provider isn’t one you allow."
            case (.violation, .profile): "That doesn’t match \(profile)."
            case (.violation, _): avoids ? "\(it) is one of the countries you avoid." : "\(it) isn’t one of your countries."
            case (.safe, _) where !s.hasLocationRules: "You have no rule yet."
            case (.safe, _) where s.countries.isEmpty: s.connectionProfilesEnabled ? "That matches \(profile)." : "That provider is one you allow."
            case (.safe, _): avoids ? "\(it) isn’t one of the countries you avoid." : "\(it) is one of your countries."
            default: geo.message
            }
        case .failure: (start, why) = ("If no check got an answer", "Whereabouts keeps trying, but can’t tell where you appear.")
        case .offline: (start, why) = ("If you were offline", "Whereabouts checks where you appear as soon as you’re back.")
        }

        let answer = switch geo.kind {
        case .violation where stops: ways.isEmpty ? "your internet would stop" : "your internet would stop and you’d be told"
        case .violation: ways.isEmpty ? "only the menu bar would show it" : "you’d be told, but stay online"
        case _ where stops: "your internet would stop until \(geo.location == nil ? "a check is fine" : "that’s clear")"
        case .unknown where geo.location != nil: "Whereabouts couldn’t tell if that’s right"
        case .unknown: "you’d stay online"
        case _ where !websites.isEmpty:
            headline("it would be fine, except for", websites.map(\.0), .and, others: "websites", tooLong: websites.count == 1 ? "one website" : "\(websites.count) websites")
        default: "nothing would happen"
        }

        var trial = Trial(title: "\(start),\n\(answer).", why: why,
                          mark: stops ? .stopped : slip || !websites.isEmpty ? .warning : geo.kind == .safe && s.hasLocationRules ? .fine : .here, websites: websites)
        if slip {
            var unsure = tried
            unsure.confirmed = false
            let atOnce = unsure.simulate(settings: s)?.action != ProtectionAction.none
            if !asks || stops { trial.facts.append(("Your internet", !stops ? "Stays on, stopping it is turned off" : atOnce ? "Stops right away" : "Stops once a second check agrees")) }
            if !ways.isEmpty { trial.facts.append(("You get", "A" + ways.formatted(.list(type: .and)).dropFirst())) }
        }
        if !stops, geo.location != nil, sensitiveApps.enabled {
            trial.facts.append(("Protected apps", !result.permitsApps ? "Blocked" : s.sensitiveAppIP.isEmpty ? "Get online" : "Get online from \(s.sensitiveAppIP)"))
        }
        trial.mute = slip && s.alerts.notifications && muted
        trial.cannotStop = asks && (kill.needsSetup || kill.degraded)
        return trial
    }
}

/// The page behind Your Rule.
struct TryRules: View {
    @Environment(Monitor.self) private var m
    @State private var draft = SimulatedConnection()
    /// Whose network it's supposed to be. nil is none of yours.
    @State private var profile: UUID?

    var body: some View {
        let s = m.settings, place = m.knownPlace, trial = m.trial(draft), name = Countries.name(draft.country)
        SettingsForm(trial?.title ?? "What if you appeared somewhere else?\nClick a country to find out.", trial?.why ?? "This only tries it out. Your rule stays as it is.") {
            Section {
                CountryMap(here: place.map { MapPlace(country: $0.countryCode, spot: $0.spot) }, mark: .here, chosen: Set(s.countries), avoided: s.ruleMode == .blocklist,
                           tried: draft.lookup == .location ? draft.country.flatMap { code in trial.map { (code, $0.mark) } } : nil, top: 0, toggle: pick)
                    .frame(height: 220).background(Color.window).padding(-10)
                HStack {
                    Text(name ?? "No country chosen yet").foregroundStyle(name == nil ? Color.quiet : .primary)
                    Spacer()
                    CountryPicker(title: "Choose Country…", onPick: pick)
                }
                let cities = cities(in: draft.country)
                if !cities.isEmpty {
                    Picker("City", selection: $draft.city) { choices(cities) }
                }
                if s.ispMode == .allowlist, !s.expectedIsps.isEmpty {
                    Picker("Internet provider", selection: $draft.isp) { choices(s.expectedIsps) }
                }
                if s.connectionProfilesEnabled {
                    Picker("Connected as in", selection: Binding(get: { profile }, set: { id in connect(s.connectionProfiles.first { $0.id == id }) })) {
                        ForEach(s.connectionProfiles) { Text($0.name).tag(Optional($0.id)) }
                        Text("None of your profiles").tag(UUID?.none)
                    }
                }
                Picker("Suppose", selection: $draft.lookup) {
                    ForEach(SimulatedLookup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            } footer: {
                if m.pausedUntil != nil || m.kill.active || m.kill.suppressed { Footer("As if nothing were paused or stopped right now.") }
            }
            if !s.hasLocationRules {
                Section { LabeledContent("Choose where websites may see you first") { rule } }
            }
            if let trial, trial.mute || trial.cannotStop || !trial.facts.isEmpty || !trial.websites.isEmpty {
                Section("What would happen") {
                    if trial.cannotStop {
                        Notice("Your internet \(m.kill.needsSetup ? "wouldn’t" : "might not") stop", "The part that stops it has to be set up\(m.kill.needsSetup ? "" : " again").") { rule }
                    }
                    if trial.mute { Notice("Notifications are turned off", "macOS doesn’t show any from Whereabouts.") { TurnOnNotifications() } }
                    ForEach(trial.facts, id: \.name) { fact in LabeledContent(fact.name) { Text(fact.value).foregroundStyle(Color.quiet) } }
                    ForEach(trial.websites, id: \.domain) { site in LabeledContent {} label: { Setting(site.domain, site.what) } }
                }
            }
        }
        // So that only the place decides, until you choose something else.
        .onAppear {
            draft.isp = s.expectedIsps.first ?? ""
            connect(m.effectiveSettings.activeProfile ?? s.connectionProfiles.first)
        }
        .onChange(of: trial?.title) { if let trial { AccessibilityNotification.Announcement("\(trial.title) \(trial.why)").post() } }
    }

    private var rule: some View { Button("Open Your Rule") { m.settingsPage = .rule } }

    private func choices(_ yours: [String]) -> some View {
        Group {
            ForEach(yours, id: \.self) { Text($0).tag($0) }
            Divider()
            Text("Another one").tag(SimulatedConnection.another)
            Text("Not known").tag("")
        }
    }

    private func pick(_ code: String) {
        (draft.country, draft.lookup, draft.city) = (code, .location, cities(in: code).first ?? "")
    }

    /// The ones your rules tell apart.
    private func cities(in code: String?) -> [String] {
        let s = m.settings, places = (s.browserWatch ? s.siteRules.flatMap(\.locations) : []) + (s.connectionProfilesEnabled ? s.connectionProfiles.flatMap(\.locations) : [])
        return Set(places.filter { $0.countryCode == code }.compactMap(\.city)).sorted()
    }

    private func connect(_ to: ConnectionProfile?) {
        let pinned = m.settings.sensitiveAppIP
        profile = to?.id
        // 64496 is kept for examples, so it's nobody's network.
        (draft.asn, draft.vpn, draft.ip) = (to?.asns.first ?? 64496, to?.vpnService ?? "", to?.trustedIPv4 ?? (pinned.isEmpty ? SimulatedConnection().ip : pinned))
    }
}
