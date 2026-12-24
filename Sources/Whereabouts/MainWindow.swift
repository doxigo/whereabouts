import SwiftUI

// The main window answers one question in plain words: where do you appear to be, and is that all right?
// `Monitor.answer` picks the one thing to say and what to do about it. The view only draws it.

struct Answer: Equatable {
    /// A button. The first one is the one to press.
    enum Step: Hashable {
        /// `goOnline`: for two minutes, or for as long as a pause lasts. `stop` ends that, which stops the internet only
        /// `now` if you're known to be in the wrong place.
        case reconnect(String), goOnline(paused: Bool), stop(now: Bool), setClock(String), dateAndTime, settings(SettingsPage, title: String), website(String), setUp, check

        var title: String {
            switch self {
            case .reconnect(let vpn): "Reconnect \(vpn)"
            case .goOnline(let paused): paused ? "Go Online Anyway" : "Go Online Anyway for 2 Minutes"
            case .stop(let now): now ? "Stop the Internet Now" : "Turn Protection Back On"
            case .setClock(let city): "Set Clock to \(city)"
            case .dateAndTime: "Open Date & Time"
            case .settings(_, let title): title
            case .website: "Change This Rule…"
            case .setUp: "Choose Your Countries…"
            case .check: "Check Again"
            }
        }
    }

    /// In the order they're shown.
    enum Row: CaseIterable { case checks, site, slip, apps, unsaved }

    var title: String
    var detail: String
    var scene = MapScene()
    var steps: [Step] = []
    /// What a button costs, or when something ends by itself.
    var caption: String?
    var rows: Set<Row> = []
    /// The check the title is already about.
    var about: Clue.ID?
}

/// One thing a website or a network can compare with your connection.
struct Clue: Equatable, Identifiable {
    enum ID: CaseIterable { case connection, lookups, calls, clock, region, name }
    /// `unsure`: no answer, or nothing to compare it with. `off`: nobody asked.
    enum Verdict { case agrees, differs, unsure, off, checking }
    var id: ID
    var value: String
    var verdict: Verdict
    /// Who gets to see it, what's wrong with it, or why it wasn't checked.
    var note: String
    /// What puts it right, or turns the check on.
    var fix: Answer.Step?

    static func title(_ all: [Clue], about: ID?) -> (text: String, count: String) {
        let rest = all.filter { $0.id != about }
        func count(_ verdict: Verdict) -> Int { rest.count { $0.verdict == verdict } }
        let wrong = rest.filter { $0.verdict == .differs }, checked = count(.agrees) + wrong.count
        let text = wrong.count == 1 ? wrong[0].id.givesAway
            : !wrong.isEmpty ? "\(wrong.count) \(about == nil ? "" : "other ")things give you away"
            : count(.checking) > 0 ? "Still checking"
            : checked == 0 ? "Nothing \(about == nil ? "" : "else ")is checked"
            : checked < rest.count ? (about == nil ? "No giveaways so far" : "Nothing else so far")
            : about == nil ? "Nothing gives you away" : "Everything else agrees"
        return (text, checked < rest.count ? "\(checked) of \(rest.count) checked" : "\(rest.count) checks")
    }
}

extension Clue.ID {
    var label: String {
        switch self {
        case .connection: "Your connection"
        case .lookups: "Website lookups"
        case .calls: "Video calls"
        case .clock: "This Mac’s clock"
        case .region: "Dates and currency"
        case .name: "This Mac’s name"
        }
    }

    var givesAway: String {
        switch self {
        case .connection: "Your connection gives you away"
        case .lookups: "Website lookups give you away"
        case .calls: "Video calls give you away"
        case .clock: "Your clock gives you away"
        case .region: "Your region setting gives you away"
        case .name: "This Mac’s name gives you away"
        }
    }

    /// Who gets to see it.
    var audience: String {
        switch self {
        case .connection: "Where websites see you come from."
        case .lookups: "Where your Mac looks up a website’s address."
        case .calls: "What calls and video chats show the other side."
        case .clock: "Websites can read its time zone."
        case .region: "Websites can read how you write them."
        case .name: "Others on the same Wi-Fi can see it."
        }
    }
}

// MARK: - What to say

/// "America/Argentina/Buenos_Aires" → "Buenos Aires".
func zoneCity(_ zone: String) -> String { zoneName(zone.split(separator: "/").last.map(String.init) ?? zone) }

extension Monitor {
    var vpnName: String? { known.vpnName.flatMap { isTunnelInterface($0) ? nil : $0 } }
    /// How to appear somewhere else. A VPN without a name may be off, or on your router.
    var otherPlace: String { vpnName.map { "pick another location in \($0)" } ?? "turn your VPN on, or pick another location in it" }
    /// The usual VPN, if none is up now.
    private var droppedVPN: String? { known.vpnName == nil ? vpn.name : nil }
    private var leakedLookup: String? {
        let here = geo.location?.countryCode
        return leak.dns.resolvers.compactMap(\.countryCode).first { $0 != here }
    }

    /// The countries on your list. Empty with a block list, or with no list.
    var listedCountries: [String] {
        let s = effectiveSettings
        if let profile = s.activeProfile { return profile.locations.map(\.countryCode) }
        return s.ruleMode == .allowlist ? s.countries : []
    }

    /// Where you should be: the last place you were allowed, or the first on your list.
    private var homeCountry: String? {
        let listed = listedCountries, s = effectiveSettings
        let last = history.first { $0.status == .safe }?.countryCode
        let stillFine = last.map { listed.isEmpty ? s.ruleMode == .allowlist || !s.countries.contains($0) : listed.contains($0) } ?? false
        return stillFine ? last : listed.first
    }

    var clues: [Clue] {
        guard let loc = geo.location, let code = loc.countryCode else {
            return Clue.ID.allCases.map { Clue(id: $0, value: "Not checked", verdict: .unsure, note: $0.audience) }
        }
        let here = Countries.name(code) ?? loc.place, there = Countries.phrase(code), tunnel = vpnName ?? "your VPN"
        func elsewhere(_ other: String?) -> String? { other == code ? nil : other }
        let warned = Set(consistency.map(\.kind)), onVPN = followsConnectionZone(location: loc, vpnName: geo.vpnName)
        let mac = zoneCity(systemTimeZone), exit = zoneCity(loc.timeZone ?? "")

        return Clue.ID.allCases.map { id in
            func clue(_ value: String, _ verdict: Clue.Verdict, _ note: String? = nil, fix: Answer.Step? = nil) -> Clue {
                Clue(id: id, value: value, verdict: verdict, note: note ?? id.audience, fix: fix)
            }
            let turnOn = Answer.Step.settings(.checks, title: "Turn On in Settings…"), off = clue("Check is off", .off, fix: turnOn)
            /// Not the same as your connection, but not judged either: without a VPN that's how it should be.
            func apart(_ value: String, watched: Bool) -> Clue {
                clue(value, onVPN && !watched ? .off : .unsure, !onVPN ? "Not where you appear, but that’s fine without a VPN."
                     : watched ? "There’s nothing to compare it with right now." : "The warning for this is off.",
                     fix: onVPN && !watched ? turnOn : nil)
            }
            switch id {
            case .connection:
                switch leak.ipv6.state {
                case .ok, .none: return clue(here, .agrees)
                case .checking: return clue("Checking…", .checking)
                case .leak:
                    guard let other = elsewhere(leak.ipv6.countryCode) else {
                        return clue("Two ways out", .differs, "Some of it skips \(tunnel) and goes out through \(leak.ipv6.isp ?? "another provider").")
                    }
                    return clue("Also \(Countries.name(other) ?? other)", .differs, "Some of it goes out in \(Countries.phrase(other)) instead of \(there). Websites can see both.")
                case .off:
                    return clue("Partly checked", .off, "A Mac can have two addresses, and the check of the second is off.", fix: turnOn)
                case .unknown, .differs:
                    return clue("Partly checked", .unsure, leak.ipv6.ip == nil ? "A Mac can have two addresses. The second gave no answer, as when a VPN blocks it."
                                : "This Mac has a second address, and Whereabouts couldn’t find out where it is.")
                }
            case .lookups:
                switch leak.dns.state {
                case .ok: return clue(here, .agrees)
                case .checking: return clue("Checking…", .checking)
                case .off: return off
                case .leak:
                    return leakedLookup.map { clue(Countries.name($0) ?? $0, .differs, "They’re answered in \(Countries.phrase($0)), but your connection says \(there).") }
                        ?? clue("Outside your VPN", .differs, "They skip \(tunnel), so the network you’re on can see which websites you open.")
                case .inconclusive:
                    return clue("Couldn’t tell", .unsure, leak.dns.reason == DnsCheck.differentExit ? "They seem to leave from another address than the rest of your connection."
                                : "Many lookup services don’t say where they see you, so this can’t be confirmed. That alone is no leak.")
                case .unknown: return clue("Couldn’t tell", .unsure, "Whereabouts couldn’t ask yet. It keeps trying.")
                }
            case .calls:
                switch leak.udp.state {
                case .ok, .none: return clue(here, .agrees)
                case .checking: return clue("Checking…", .checking)
                case .off: return off
                case .differs: return clue("Another address", .differs, "They show a second address here, which can give away that you use a VPN.")
                case .leak:
                    guard let other = elsewhere(leak.udp.countryCode) else {
                        return clue("Another provider", .differs, "They skip \(tunnel) and go out through \(leak.udp.isp ?? "another provider").")
                    }
                    return clue(Countries.name(other) ?? other, .differs, "They show \(Countries.phrase(other)), but your connection says \(there). Websites can see both.")
                case .unknown:
                    return clue("Couldn’t tell", .unsure, leak.udp.ip == nil ? "The test got no answer. Some VPNs and networks block it."
                                : "They show another address, and Whereabouts couldn’t find out where it is.")
                }
            case .clock:
                if warned.contains(.timeZone) {
                    let automatic = warned.contains(.automaticZone)
                    return clue("\(mac) time", .differs, "It shows \(mac) time, \(exit.isEmpty ? "which doesn’t match your connection" : "but your connection says \(exit)"). "
                                + (automatic ? "macOS sets it from where you really are, so turn that off first." : "Websites can see both."),
                                fix: automatic ? .dateAndTime : settings.matchTimeZone || exit.isEmpty ? .settings(.blendIn, title: "Review in Settings…") : .setClock(exit))
                }
                if warned.contains(.automaticZone) {
                    return clue("Follows your real location", .differs, "macOS sets it from where you really are, so it can change at any time. Turn that off in Date & Time.", fix: .dateAndTime)
                }
                return loc.timeZone.map { sameTimeZone($0, systemTimeZone) } == true ? clue("\(mac) time", .agrees) : apart("\(mac) time", watched: settings.warnTimeZone)
            case .region:
                let region = systemRegion.map { Countries.name($0) ?? $0 } ?? "Not set"
                if warned.contains(.region) {
                    return clue(region, .differs, "Dates and prices are written as in \(Countries.phrase(systemRegion ?? "")), but your connection says \(there). Websites can compare the two.",
                                fix: .settings(.blendIn, title: "Match in Settings…"))
                }
                return systemRegion?.uppercased() == code.uppercased() ? clue(region, .agrees) : apart(region, watched: settings.warnRegion)
            case .name:
                if !settings.warnComputerName { return off }
                return !warned.contains(.computerName) ? clue("Doesn’t name you", .agrees)
                    : clue("Names you", .differs, "Your name is in it. Others on the same Wi-Fi can see it.", fix: .settings(.blendIn, title: "Rename in Settings…"))
            }
        }
    }

    func answer(at now: Date = Date()) -> Answer {
        var answer = mainAnswer(at: now)
        // Never let these pass unseen, whatever else is going on.
        if pausedUntil != nil || kill.needsSetup { answer.rows.insert(.slip) }
        if sensitiveApps.enabled { answer.rows.insert(.apps) }
        if settingsError != nil, !settingsNeedRecovery { answer.rows.insert(.unsaved) }
        return answer
    }

    private func mainAnswer(at now: Date) -> Answer {
        // No check gets out while it's stopped, so after a rule change the last one still counts.
        let geo = kill.active ? known : geo, inForce = kill.active ? effective(settings, at: geo) : effectiveSettings
        let loc = geo.location, code = loc?.countryCode
        let country = code.flatMap(Countries.name) ?? loc?.place ?? "Unknown"
        let there = code.map(Countries.phrase) ?? loc?.place ?? "an unknown country"
        let city = loc?.city ?? country
        let listed = listedCountries, home = homeCountry
        let allowed = Set(listed.isEmpty ? [geo.kind == .safe ? code : home].compactMap { $0 } : listed)
        let goal = Countries.back(listed)
        let blockList = inForce.ruleMode == .blocklist
        let still = "Printers and your home network still work.", paused = pausedUntil != nil
        let online = Answer.Step.goOnline(paused: paused)

        /// The map with the mark where you are, next to where you should be.
        func here(_ mark: MapMark, _ label: MapLabel?, away: MapPlace? = nil) -> MapScene {
            MapScene(mark: mark, place: loc == nil ? MapPlace(country: home) : MapPlace(country: code, spot: loc?.spot, label: label),
                     other: loc == nil ? nil : away, mine: allowed)
        }
        func slipped(_ mark: MapMark, _ caption: String) -> MapScene {
            here(mark, MapLabel(title: country, detail: caption), away: home == nil || home == code ? nil
                : MapPlace(country: home, label: MapLabel(title: Countries.name(home) ?? home!, detail: blockList ? "Where you were" : "Where you should be")))
        }
        func wanted(by site: SiteWatchStatus) -> MapPlace? {
            site.rule?.locations.first.flatMap { $0.countryCode == code ? nil : MapPlace(country: $0.countryCode, label: MapLabel(title: $0.label, detail: "Where it should see you")) }
        }
        let calm = MapScene(place: MapPlace(country: home), mine: allowed)
        let reconnect: [Answer.Step] = vpn.canStart ? droppedVPN.map { [.reconnect($0)] } ?? [] : []

        // Where the rule that doesn't fit is changed.
        let change: Answer.Step = switch loc.flatMap({ evaluateLocation($0, inForce).reason }) {
        case .isp: .settings(.providers, title: "Change Providers…")
        case .profile: .settings(.profiles, title: "Change Profiles…")
        default: .settings(.rule, title: "Change Countries…")
        }
        func changeRule(of site: SiteWatchStatus) -> Answer.Step { .website(site.rule?.domain ?? site.host ?? "") }

        // Why this place isn't all right. `see` is how it ends: "would see you", "can see you".
        func why(_ see: String) -> String {
            let reason = loc.flatMap { evaluateLocation($0, inForce).reason } ?? .country
            if reason == .profile { return geo.message }
            if reason == .isp { return "You’re connected through \(loc?.isp ?? "a provider"), which isn’t a provider you expect." }
            if let droppedVPN { return "\(droppedVPN) turned off, so websites \(see) you in \(there)." }
            let rule = blockList ? "one of the countries you avoid" : "which isn’t on your list"
            if let vpnName, loc?.isVpn != false { return "\(vpnName) puts you in \(there), \(rule)." }
            return "Websites \(see) you in \(there), \(rule)."
        }

        if settingsNeedRecovery {
            return Answer(title: "Your settings can’t be read",
                          detail: kill.active ? "Your internet was stopped before that happened, and it may still be. Nothing is checked until you choose what to do with them."
                              : "Until you choose what to do with them, nothing is checked or stopped.",
                          scene: calm, steps: [.settings(.general, title: "Review Settings")] + (kill.active ? [online] : []))
        }
        let stopSite = geo.isSlip ? nil : stopSite
        // You're back while a stop is on: that one doesn't end by itself. Unless your new rules end it, and then it's about to.
        if kill.active, kill.degraded || !kill.held && self.geo.location != nil, geo.kind == .safe, stopSite == nil {
            return Answer(title: "Your internet may still be stopped", detail: "You’re back where you should be, but Whereabouts can’t confirm that you’re online again.",
                          scene: here(.warning, MapLabel(title: city)), steps: [.goOnline(paused: true)])
        }
        if kill.degraded {
            let needed = kill.active || geo.kind == .violation || stopSite != nil
            return Answer(title: needed ? "Your internet may not be stopped" : "Your internet might not stop if you slip",
                          detail: needed ? "Whereabouts tried to stop it but can’t confirm that it worked. Turn off Wi-Fi to be safe."
                              : "Whereabouts can’t confirm that it’s able to. Setting it up again usually helps.",
                          scene: slipped(.warning, "Where you may appear"),
                          steps: [.settings(.rule, title: "Set Up Again in Settings…")] + (kill.active ? [online] : []))
        }
        // Only strict protection keeps the VPN shut as well. Otherwise everything can use it before the check is done.
        let onlyVPN = "your internet only works through \((vpn.starting ? vpn.name : vpnName) ?? "your VPN")", vpnWorks = kill.held && !kill.verifying
        // Another check won't settle this.
        if kill.active, kill.held || settings.strictProtection, geo.kind == .unknown, loc != nil, !vpn.starting {
            return Answer(title: vpnWorks ? "Can’t tell if this place is allowed" : "Your internet is stopped",
                          detail: "\(geo.message) Until that’s settled, \(vpnWorks ? onlyVPN : "strict mode keeps it stopped").", scene: calm,
                          steps: [online, change], caption: still)
        }
        if kill.active, kill.held {
            let detail = vpnWorks ? "Until you appear \(goal), \(onlyVPN)." : "Your internet stays stopped until you appear \(goal)."
            return Answer(title: vpn.starting ? "Reconnecting \(vpn.name ?? "your VPN")…" : "Checking before you go online",
                          detail: detail, scene: calm, steps: [online], caption: still)
        }
        if kill.active {
            let slip = geo.kind == .violation && stopSite == nil && loc != nil
            return Answer(title: "Your internet is stopped",
                          detail: vpn.error ?? stopSite.map { "\($0.host ?? "This website") should only see you in \($0.rule?.requirement ?? "one place"), but you’re in \(there)." }
                              ?? (slip ? why("would see") : "It was stopped earlier. Whereabouts can’t check where you are until it’s back on."),
                          scene: stopSite.map { here(.stopped, MapLabel(title: country, detail: "Where you’d appear"), away: wanted(by: $0)) } ?? slipped(.stopped, "Where you’d appear"),
                          // Without a way back, the list may be what's wrong. Allowing this place ends the stop as well.
                          steps: reconnect + [online] + (!reconnect.isEmpty ? [] : slip ? [change] : stopSite.map { [changeRule(of: $0)] } ?? []),
                          caption: reconnect.isEmpty && !paused ? "Two minutes are enough to \(otherPlace)." : still)
        }

        // Going online anyway never looks fine: it says so, and when it ends. A pause keeps it from ending.
        let stops = ProtectionState.action(settings: settings, geo: geo, site: site, kill: KillSwitchStatus(), paused: false) != .none
        let again: [Answer.Step] = kill.suppressed && settings.killSwitch && !paused ? [.stop(now: stops)] : []
        let soon = kill.minutesLeft(at: now).map { $0 > 1 ? "\($0) minutes" : "a minute" } ?? ""
        let ends = again.isEmpty ? nil : stops ? "It stops by itself in \(soon) unless you’re back." : "Protection comes back on by itself in \(soon)."

        switch geo.kind {
        case .checking:
            return Answer(title: "Checking where you appear…", detail: "This takes a few seconds.", scene: calm, caption: ends)
        case .offline:
            return Answer(title: "You’re offline", detail: "Whereabouts checks where you appear as soon as you’re back.", scene: calm, steps: [.check])
        case .unknown where code != nil:
            return Answer(title: "Can’t tell if this place is allowed", detail: geo.message, scene: here(.here, MapLabel(title: city)), steps: [.check] + again, caption: ends)
        case .unknown:
            return Answer(title: "Can’t tell where you appear", detail: geo.message, scene: calm, steps: [.check] + again, caption: ends)
        case .violation where geo.confirmed == false:
            return Answer(title: slipTitle(loc, sure: false), detail: "One lookup says so, but a second one hasn’t agreed yet.",
                          scene: slipped(.warning, "Where you may appear"), steps: [.check] + again, caption: ends)
        case .violation:
            let went = "You went online \(droppedVPN.map { "without \($0)" } ?? "anyway"), so websites can see you there."
            return Answer(title: "You appear to be in \(there)", detail: vpn.error ?? (again.isEmpty ? why("can see") : went),
                          scene: slipped(.warning, "Where you appear"),
                          steps: reconnect + (again.isEmpty ? [change] : again),
                          caption: ends, rows: again.isEmpty ? [.slip] : [])
        case .safe: break
        }

        if site.state == .mismatch {
            return Answer(title: "\(site.host ?? "A website") sees the wrong place",
                          detail: "It should see you in \(site.rule?.requirement ?? "another place"), but you appear to be in \(loc?.city ?? there).",
                          scene: here(.warning, MapLabel(title: city, detail: "Where you appear"), away: wanted(by: site)),
                          steps: [changeRule(of: site)] + again, caption: ends, rows: [.checks, .slip])
        }

        // Something says one place and your connection another. The check itself knows what's wrong and what helps.
        let warned = Set(consistency.map(\.kind)), found = clues
        func givesAway(_ id: Clue.ID, _ other: String? = nil, leaks: Bool = false, caption: String? = nil) -> Answer {
            let clue = found.first { $0.id == id }!, split = id == .connection
            let connection = MapPlace(country: code, spot: loc?.spot, label: MapLabel(title: city, detail: split ? "The rest of it" : "Your connection"))
            let scene = other.flatMap { $0 == code ? nil : $0 }.map {
                MapScene(mark: .warning, place: MapPlace(country: $0, label: MapLabel(title: Countries.name($0) ?? $0, detail: split ? "Part of your connection" : id.label)), other: connection, mine: allowed)
            }
            return Answer(title: id.givesAway, detail: clue.note, scene: scene ?? here(.warning, MapLabel(title: city)),
                          steps: (clue.fix.map { [$0] } ?? [.check]) + again,
                          caption: leaks ? "Look for a leak protection setting in \(vpnName ?? "your VPN"), then check again." : caption, rows: [.checks], about: id)
        }
        if leak.ipv6.state == .leak { return givesAway(.connection, leak.ipv6.countryCode, leaks: true) }
        if leak.udp.state == .leak { return givesAway(.calls, leak.udp.countryCode, leaks: true) }
        if leak.dns.state == .leak { return givesAway(.lookups, leakedLookup, leaks: true) }

        if warned.contains(.timeZone) {
            var answer = givesAway(.clock)
            answer.caption = timeZoneError
            if case .setClock = answer.steps[0], timeZoneError == nil { answer.caption = "Asks for your password once, then keeps them matched." }
            func time(_ zone: String?, _ whose: String) -> MapLabel? {
                zone.flatMap(TimeZone.init(identifier:)).map {
                    MapLabel(title: now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: $0)), detail: whose, isTime: true)
                }
            }
            if let clock = ZoneDirectory.system.place(of: systemTimeZone) {
                answer.scene = MapScene(mark: .warning, place: MapPlace(country: clock.country, spot: clock.spot, label: time(systemTimeZone, "Your clock")),
                                        other: MapPlace(country: code, spot: loc?.spot, label: time(loc?.timeZone, "Your connection")), mine: allowed)
            }
            return answer
        }
        if warned.contains(.automaticZone) {
            var answer = givesAway(.clock)
            answer.title = "Your clock could give you away"
            return answer
        }
        if warned.contains(.region) { return givesAway(.region, systemRegion, caption: regionError) }

        let through = vpnName.map { "through \($0)" } ?? (geo.vpnName != nil || loc?.isVpn == true ? "through a VPN" : loc?.isVpn == false ? "without a VPN" : nil)
        let place = [loc?.city, through].compactMap { $0 }.joined(separator: ", ")
        let age = geo.checkedAt.map { now.timeIntervalSince($0) < 60 ? "Checked just now." : "Checked \($0.formatted(.relative(presentation: .named)))." }
        let detail = [place.isEmpty ? nil : place.prefix(1).uppercased() + place.dropFirst() + ".", age].compactMap { $0 }.joined(separator: " ")
        let rules = settings.hasLocationRules
        return Answer(title: "You appear to be in \(there)", detail: detail, scene: here(rules ? .fine : .here, loc?.city.map { MapLabel(title: $0) }),
                      steps: (rules ? [] : [.setUp]) + again,
                      caption: ends ?? (rules ? nil : "Whereabouts then tells you when you appear anywhere else."), rows: rules ? [.checks, .site, .slip] : [.checks])
    }
}

// MARK: - The window

/// The answer, what to do about it, and everything behind it: the rows at the bottom open in place.
struct MainWindow: View {
    static let size = CGSize(width: 460, height: 520)
    /// From the edge of the box to its words. The words above it line up with them.
    static let inset: CGFloat = 18
    private static let buttons: CGFloat = 52
    /// What opens in place. One at a time, so the window stays short.
    enum Fold { case checks, places, details }

    @Environment(Monitor.self) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var wordsHeight: CGFloat = 268
    @State private var places = PlacesShown()

    private var app: AppDelegate? { NSApp.delegate as? AppDelegate }

    var body: some View {
        // The map takes the room the words leave, and gives some back when the screen is too short for both.
        let room = app?.mainWindowRoom ?? 800, setup = m.showsSetup ? m.setup : nil
        // The setup's pages are all as tall as the tallest, so its buttons stay under the pointer.
        let map = min(max(232, (setup == nil ? Self.size.height : 660) - wordsHeight), max(176, room - wordsHeight)), height = map + wordsHeight
        ScrollViewReader { page in
            ScrollView {
                // On the quarter minute, so clocks on the map turn over with the Mac's.
                TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 15)) { _ in
                    let answer = m.answer()
                    VStack(spacing: 0) {
                        if let setup { SetupMap(setup: setup).frame(height: map) } else {
                            PlainMap(scene: m.openFold == .places ? m.recentPlaces(places, answer).map : answer.scene).equatable().frame(height: map)
                        }
                        Group { if let setup { SetupWords(setup: setup) } else { words(answer) } }
                            .onGeometryChange(for: CGFloat.self, of: \.size.height) { wordsHeight = $0 }
                    }
                }
                .padding(.top, -Self.buttons)
            }
            // The map runs up behind the window's buttons, but a row that's scrolled to stops below them.
            .safeAreaPadding(.top, Self.buttons)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: m.openFold) { _, fold in
                places = PlacesShown()
                // Recent places show on the map, so that stays in sight.
                guard let fold, fold != .places else { return }
                Task {
                    // Once the window has grown as far as it can.
                    try? await Task.sleep(for: .milliseconds(260))
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { page.scrollTo(fold, anchor: .top) }
                }
            }
        }
        .overlay(alignment: .top) {
            // Words that scroll up fade out below the window's buttons.
            if height > room { LinearGradient(colors: [.window, .window.opacity(0)], startPoint: .center, endPoint: .bottom).frame(height: 60).allowsHitTesting(false) }
        }
        .frame(width: Self.size.width)
        .background(Color.window)
        .onChange(of: height, initial: true) { app?.fitMainWindow(to: height) }
        .toolbar {
            // With the title hidden, macOS would put these beside the close button.
            if #available(macOS 26, *) { ToolbarSpacer(.flexible) } else { ToolbarItem { Spacer() } }
            if setup == nil { ToolbarItemGroup {
                Button { Task { await m.checkAll() } } label: {
                    if m.isCheckingAll { ProgressView().controlSize(.small).accessibilityLabel("Checking") } else { Label("Check Again", systemImage: "arrow.clockwise") }
                }
                .disabled(m.isCheckingAll).help("Check again")
                Button { app?.openSettings() } label: { Label("Settings", systemImage: "gearshape") }.help("Settings")
            } }
        }
    }

    private func words(_ answer: Answer) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Headline(title: answer.title, detail: answer.detail)
                if let error = m.kill.error {
                    Text(error).font(.system(size: 13)).foregroundStyle(Tone.error.textColor).textSelection(.enabled).padding(.top, 4)
                }
            }
            .padding(.horizontal, Self.inset)

            if !answer.steps.isEmpty {
                VStack(spacing: 10) {
                    ForEach(answer.steps, id: \.self) { StepButton(step: $0, primary: $0 == answer.steps[0]) }
                }
                .padding(.top, 2)
            }
            if let caption = answer.caption {
                Text(caption).font(.system(size: 13)).foregroundStyle(Color.quiet).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.top, answer.steps.isEmpty ? 0 : -4)
            }
            VStack(spacing: 14) {
                now(answer)
                Card {
                    fold(.places, "Recent places") { RecentPlaces(shown: $places) }
                    Hairline()
                    // Everything is out of reach while your internet is stopped, which says nothing about these.
                    let silent = m.kill.active ? 0 : m.reach.count { $0.status == .blocked }
                    fold(.details, "Technical details", value: silent == 0 ? "" : silent == 1 ? "1 website didn’t answer" : "\(silent) websites didn’t answer") { TechnicalDetails() }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    /// How things stand: only what matters beside this answer.
    @ViewBuilder private func now(_ answer: Answer) -> some View {
        let site = siteRow, rows = Answer.Row.allCases.filter { answer.rows.contains($0) && ($0 != .site || site != nil) }
        if !rows.isEmpty {
            Card {
                ForEach(rows, id: \.self) { row in
                    if row != rows[0] { Hairline() }
                    switch row {
                    case .checks: checks(about: answer.about)
                    case .site:
                        if let site { link(site.title, site.value, alarm: site.alarm) { app?.showSettings(m.site.rule == nil ? .websites : .website, site: m.site.rule?.domain) } }
                    case .slip: slip
                    case .apps:
                        let (tone, status) = m.filterStatus
                        link("App protection", status, alarm: tone == .error || tone == .warning) { app?.showSettings(.apps) }
                    case .unsaved: link("Something couldn’t be saved", "Review", alarm: true) { app?.showSettings(.general) }
                    }
                }
            }
        }
    }

    // MARK: Rows

    private func link(_ title: String, _ value: String, alarm: Bool = false, _ open: @escaping () -> Void) -> some View {
        Button(action: open) { RowLabel(title: title, value: value, alarm: alarm, chevron: "chevron.right") }.buttonStyle(RowStyle())
    }

    /// A row that opens in place.
    private func fold<Content: View>(_ fold: Fold, _ title: String, value: String = "", alarm: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        let open = m.openFold == fold
        return VStack(alignment: .leading, spacing: 0) {
            Button { m.openFold = open ? nil : fold } label: {
                RowLabel(title: title, value: value, alarm: alarm, chevron: "chevron.down", flipped: open)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: open)
            }
            .buttonStyle(RowStyle())
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open { VStack(alignment: .leading, spacing: 0, content: content).padding(.top, 2).padding(.bottom, 18) }
        }
        .id(fold)
    }

    private func checks(about: Clue.ID?) -> some View {
        let all = m.clues, title = Clue.title(all, about: about), rest = all.filter { $0.id != about }
        return fold(.checks, title.text, value: title.count, alarm: rest.contains { $0.verdict == .differs }) {
            ForEach(rest) { clue in
                EntryLine(verdict: clue.verdict, title: clue.id.label, value: clue.value, note: clue.note, fix: clue.fix)
            }
        }
    }

    /// The website in front, if you have a rule for it, or why its address can't be read.
    private var siteRow: (title: String, value: String, alarm: Bool)? {
        guard m.settings.browserWatch else { return nil }
        let name = m.site.host ?? m.site.browser ?? "Your browser"
        return switch m.site.state {
        case .match: (name, "Sees \(m.geo.location?.city ?? m.geo.location?.place ?? "you")", false)
        case .blocked: (name, "Needs permission", true)
        case .unsupported: (name, "Can’t be checked", true)
        case .disabled, .idle, .mismatch, .noLocation: nil
        }
    }

    @ViewBuilder private var slip: some View {
        let title = "If you slip"
        if let until = m.pausedUntil {
            HStack(spacing: 8) {
                RowLabel(title: title, value: "Paused until \(until.formatted(date: .omitted, time: .shortened))", alarm: true)
                Button("Resume") { m.resume() }
            }
            .accessibilityElement(children: .contain)
        } else {
            let on = m.settings.killSwitch, setup = on && m.kill.needsSetup, left = on ? m.kill.minutesLeft(at: Date()) : nil
            // You'd count on a notification, so say it when it won't come.
            let muted = m.settings.alerts.notifications && m.muted
            link(title, setup ? "Needs setting up" : left.map { "Internet stops again in \($0) min" } ?? (on ? muted ? "Internet stops without a notification" : "Internet stops"
                 : muted ? "Notifications are off" : m.settings.alerts.notifications ? "You get a notification" : "Only the menu bar shows it"),
                 alarm: setup || left != nil || muted) { app?.showSettings(.rule) }
        }
    }
}

/// What it's all about, and the line under it.
struct Headline: View {
    let title: String
    var detail: String?

    var body: some View {
        Text(title).font(.system(size: 22, weight: .bold)).tracking(-0.3).frame(minHeight: 28).accessibilityAddTraits(.isHeader)
        if let detail { Text(detail).font(.system(size: 14)).lineSpacing(2).foregroundStyle(Color.quiet).frame(minHeight: 20) }
    }
}

/// The box around the rows.
struct Card<Rows: View>: View {
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(spacing: 0) { rows }
            .padding(.horizontal, MainWindow.inset)
            .background(Color(light: 0xF5F5F7, dark: 0x2A2A2D), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Between two rows.
struct Hairline: View {
    var body: some View { Color.primary.opacity(0.1).frame(height: 1) }
}

/// A row in the grouped box: what it is, what it says, and an arrow if it leads somewhere.
private struct RowLabel: View {
    let title: String
    let value: String
    var alarm = false
    var chevron: String?
    var flipped = false

    var body: some View {
        HStack(spacing: 6) {
            // Whichever is shorter is never cut off.
            Text(title).fixedSize(horizontal: title.count < value.count, vertical: false).frame(maxWidth: .infinity, alignment: .leading)
            // Not by color alone: the sign says it too.
            if alarm { Image(systemName: "exclamationmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color.warn).accessibilityLabel("Needs attention") }
            Text(value).foregroundStyle(Color.quiet).layoutPriority(1)
            if let chevron {
                Image(systemName: chevron).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.quiet)
                    .rotationEffect(.degrees(flipped ? 180 : 0)).frame(width: 12).accessibilityHidden(true)
            }
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }
}

struct RowStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.09 : hovering ? 0.05 : 0))
                    .padding(.horizontal, -9).padding(.vertical, 3)
            }
            .onHover { hovering = $0 }
    }
}

/// A line in an opened row: how it stands, what it is, what it says, and a sentence about it.
struct EntryLine: View {
    var verdict: Clue.Verdict?
    let title: String
    var value = ""
    var note: String?
    var fix: Answer.Step?
    @Environment(Monitor.self) private var m

    var body: some View {
        // The shorter one keeps to one line, and the other takes the room that's left.
        let short = title.count < value.count
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let verdict { VerdictSign(verdict: verdict).frame(width: 16) }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(title).fontWeight(.medium)
                        .fixedSize(horizontal: short, vertical: false).frame(maxWidth: short ? nil : .infinity, alignment: .leading)
                    Text(value).foregroundStyle(verdict == .differs ? Color.warn : .quiet).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: !short, vertical: false).frame(maxWidth: short ? .infinity : nil, alignment: .trailing)
                }
                .font(.system(size: 13)).monospacedDigit()
                if let note, !note.isEmpty { Text(note).font(.system(size: 12)).lineSpacing(2).foregroundStyle(Color.quiet) }
                if let fix { Button(fix.busy(m) ?? fix.title) { fix.run(m) }.disabled(fix.busy(m) != nil).controlSize(.small).padding(.top, 4).padding(.bottom, 2) }
            }
        }
        .padding(.vertical, (note ?? "").isEmpty ? 7 : 10)
        .accessibilityElement(children: fix == nil ? .combine : .contain)
    }
}

/// A heading between groups of lines.
struct EntryHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.quiet).padding(.top, 14).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
    }
}

/// Calm is an outline, an alarm is solid, as on the map.
struct VerdictSign: View {
    let verdict: Clue.Verdict

    var body: some View {
        let (symbol, color, words): (String, Color, String) = switch verdict {
        case .agrees: ("checkmark.circle", .fine, "All right")
        case .differs: ("exclamationmark.circle.fill", .warn, "Needs attention")
        case .unsure: ("questionmark.circle", .quiet, "Not confirmed")
        case .off: ("minus.circle", .quiet, "Not checked")
        case .checking: ("ellipsis.circle", .quiet, "Checking")
        }
        Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(color).accessibilityLabel(words)
    }
}

// MARK: - What the buttons do

extension Answer.Step {
    /// Beside its name in the menu.
    var symbol: String {
        switch self {
        case .reconnect, .check: "arrow.clockwise"
        case .goOnline: "wifi"
        case .stop(let now): now ? "wifi.slash" : "arrow.uturn.backward"
        case .setClock, .dateAndTime: "clock"
        case .settings, .website: "gearshape"
        case .setUp: "map"
        }
    }

    /// What it says while it's at it.
    @MainActor func busy(_ m: Monitor) -> String? {
        switch self {
        case .reconnect where m.vpn.starting: "Reconnecting…"
        case .setClock where m.changingMatching: "Setting Clock…"
        case .check where m.isCheckingAll: "Checking…"
        default: nil
        }
    }

    @MainActor func run(_ m: Monitor) {
        // A double-click counts once. Stop the Internet Now comes up right where Go Online Anyway was.
        if let last = NSApp?.currentEvent, last.type == .leftMouseUp, last.clickCount > 1,
           ProcessInfo.processInfo.systemUptime - last.timestamp < NSEvent.doubleClickInterval { return }
        switch self {
        case .reconnect: Task { await m.reconnectVPN() }
        case .goOnline: Task { await m.restoreConnection() }
        case .stop: Task { await m.stopInternetNow() }
        case .setClock: Task { await m.setMatching(.timeZone, enabled: true) }
        case .dateAndTime: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
        case .settings(let page, _): (NSApp.delegate as? AppDelegate)?.showSettings(page)
        case .website(let domain): (NSApp.delegate as? AppDelegate)?.showSettings(.website, site: domain)
        case .setUp:
            let app = NSApp.delegate as? AppDelegate
            // It stays closed while something can't be saved.
            guard m.settingsError == nil else { app?.showSettings(.rule); return }
            // Whoever has settings already starts from those.
            if m.setup == nil { m.setup = m.settings == AppSettings() ? FirstSetup() : FirstSetup(stops: m.settings.killSwitch, opensAtLogin: m.settings.launchAtLogin) }
            app?.showStatus()
        case .check: Task { await m.checkAll() }
        }
    }
}

extension View {
    @ViewBuilder func bigButton(filled: Bool) -> some View {
        let button = controlSize(.extraLarge).buttonBorderShape(.capsule)
        if filled { button.buttonStyle(.borderedProminent).tint(.home) } else { button.buttonStyle(.bordered) }
    }
}

private struct StepButton: View {
    let step: Answer.Step
    let primary: Bool
    @Environment(Monitor.self) private var m

    var body: some View {
        let busy = step.busy(m)
        Button { step.run(m) } label: {
            HStack(spacing: 7) {
                if busy != nil { ProgressView().controlSize(.small) }
                Text(busy ?? step.title).font(.system(size: 14, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(busy != nil)
        .bigButton(filled: prominent)
    }

    /// Filled only if it puts things right. Going online anyway is there, but it isn't the advice.
    private var prominent: Bool {
        switch step {
        case .goOnline, .stop(now: true), .check: false
        default: primary
        }
    }
}
