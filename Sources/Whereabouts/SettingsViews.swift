import SwiftUI
import UniformTypeIdentifiers

@MainActor func pickApplications() -> [String] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = "Add"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { $0 != Bundle.main.bundleIdentifier }
}

// MARK: - Your Rule

/// The rule in words: "Stay in Portugal or Spain." and below it "If you slip, stop the internet and tell me."
/// Always two lines, so the map below stays where it is while you click on it.
func ruleSentence(_ s: AppSettings) -> String {
    guard s.hasLocationRules else { return "You have no rule yet.\nChoose where websites may see you." }
    let count = s.countries.count, only = s.ruleMode == .allowlist
    let rule = count == 0 ? s.connectionProfilesEnabled ? "Keep to your connection profile" : "Keep to your internet providers"
        : headline(only ? "Stay in" : "Stay out of", s.countries.map(Countries.phrase), only ? .or : .and, others: "countries", tooLong: count == 1 ? "this country" : "these \(count) countries")
    return "\(rule).\nIf you slip, \(whatHappens(stops: s.killSwitch, tells: s.alerts.notifications || s.alerts.sound || s.alerts.edgeLine))."
}

/// A website's rule in words: its name, below it "Only in Lisbon." and then what happens anywhere else.
/// Each on a line of its own, for the same reason.
func siteSentence(_ rule: SiteRule, _ s: AppSettings) -> (title: String, detail: String) {
    let places = rule.places
    guard !places.isEmpty else { return ("\(rule.domain)\nWhere may it see you?", "Click a country on the map.") }
    let only = headline("Only in", places, .or, others: "places", tooLong: places.count == 1 ? "one place" : "\(places.count) places")
    // The first website turned it on, so it's off because you wanted that.
    return ("\(rule.domain)\n\(only).", !s.browserWatch ? "Watching is off, so nothing happens anywhere else."
            : "Anywhere else, \(whatHappens(stops: rule.killSwitch && s.killSwitch, tells: s.alerts.notifications || s.alerts.sound || rule.edgeLine)).")
}

private func whatHappens(stops: Bool, tells: Bool) -> String {
    stops ? tells ? "stop the internet and tell me" : "stop the internet" : tells ? "tell me" : "only the menu bar shows it"
}

/// As many names as fit on a line of a page's heading: "Stay in Portugal, Spain or 6 other countries".
func headline(_ start: String, _ names: [String], _ type: ListFormatStyle<StringStyle, [String]>.ListType, others: String, tooLong: String) -> String {
    let font: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 22, weight: .bold), .kern: -0.3]
    for count in [names.count, 2, 1] where count == names.count || count < names.count - 1 {
        let rest = count < names.count ? ["\(names.count - count) other \(others)"] : []
        let line = "\(start) \((names.prefix(count) + rest).formatted(.list(type: type)))"
        if (line + "." as NSString).size(withAttributes: font).width < 490 { return line }
    }
    return "\(start) \(tooLong)"
}

struct RuleSettings: View {
    @Environment(Monitor.self) private var m
    @State private var picked: RuleMode?

    var body: some View {
        let s = m.settings, place = m.knownPlace
        SettingsForm(ruleSentence(s)) {
            Section {
                Picker("You may appear", selection: Binding(get: { mode }, set: { new in picked = new; m.update { $0.ruleMode = new } })) {
                    Text("Only in these countries").tag(RuleMode.allowlist)
                    Text("Anywhere but these countries").tag(RuleMode.blocklist)
                }
                // Your mark only says where you are. How things stand is the main window's to tell.
                CountryMap(here: place.map { MapPlace(country: $0.countryCode, spot: $0.spot) }, mark: .here, chosen: Set(s.countries),
                           avoided: mode == .blocklist, top: 0, toggle: toggle)
                    .frame(height: 220).background(Color.window).padding(-10)
                HStack(alignment: s.countries.isEmpty ? .center : .top) {
                    if s.countries.isEmpty {
                        Text("No country chosen yet").foregroundStyle(Color.quiet)
                        Spacer()
                    } else {
                        Chips(items: s.countries.map { ($0, Countries.name($0) ?? $0) }, remove: toggle)
                    }
                    CountryPicker(exclude: Set(s.countries), onPick: toggle)
                }
                if mode == .allowlist, let code = place?.countryCode, !s.countries.contains(code) {
                    Button("Add \(Countries.name(code) ?? code), Where You Appear Now") { toggle(code) }
                }
                if s.connectionProfilesEnabled { NavigationLink(value: SettingsPage.profiles) { LabeledContent("Your connection profile applies too", value: s.activeProfile?.name ?? "") } }
                if s.ispMode == .allowlist, !s.expectedIsps.isEmpty { NavigationLink(value: SettingsPage.providers) { LabeledContent("Only certain internet providers", value: "\(s.expectedIsps.count)") } }
            } header: {
                Text("Where websites may see you")
            } footer: {
                let seen = m.kill.active || m.known.confirmed == false ? nil : place?.countryCode
                Footer((seen.map { "You appear in \(Countries.phrase($0)) right now. " } ?? "") + "Click a country on the map to add or remove it.")
            }
            Section(mode == .allowlist ? "If you slip and appear elsewhere" : "If you slip and appear in one of them") {
                Toggle(isOn: Binding(get: { s.killSwitch }, set: { on in Task { await m.setKillSwitch(on) } })) {
                    Setting("Stop the internet", "Until you turn it back on in Whereabouts." + (s.killSwitch ? "" : " Asks for your password once."))
                }
                working
                Toggle(isOn: m.binding(\.alerts.notifications)) { Setting("Send a notification", "On this Mac, as soon as it happens.") }
                if m.muted, s.alerts.notifications { Notice("Notifications are turned off", "macOS doesn’t show any from Whereabouts.") { TurnOnNotifications() } }
                Toggle(isOn: m.binding(\.alerts.sound)) { Setting("Play a sound", "Helpful if notifications are easy to miss.") }
                Toggle(isOn: m.binding(\.alerts.edgeLine)) { Setting("Mark the screen", "A red line along the top of every display.") }
            }
            Section {
                NavigationLink(value: SettingsPage.tryRules) { LabeledContent {} label: { Setting("Try your rules", "See what would happen in another country. Nothing is changed.") } }
            }
        }
        // Always in sight, and the map stays where it is when this comes or goes: the next click means what's under it.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if m.pausedUntil != nil || stopIsOn {
                Form { Section { now } }.formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: 500) // measured any narrower, its text would wrap and wrap, and make the window taller
                    .padding(.vertical, -8).background(Color.window).overlay(alignment: .top) { Divider() }
            }
        }
    }

    /// With nothing on the list the choice does nothing yet, so it starts at the one most people want.
    private var mode: RuleMode { m.settings.countries.isEmpty ? picked ?? .allowlist : m.settings.ruleMode }

    private func toggle(_ code: String) {
        let mode = mode
        picked = mode // also once the list is empty
        m.update {
            $0.ruleMode = mode
            if let i = $0.countries.firstIndex(of: code) { $0.countries.remove(at: i) } else { $0.countries.append(code) }
        }
    }

    private var stopIsOn: Bool { m.kill.active || m.settings.killSwitch && m.kill.reblockAt != nil }

    /// What stopping the internet is up to, in the main window's words and with its buttons.
    @ViewBuilder private var now: some View {
        let answer = m.answer(), s = m.settings
        if let until = m.pausedUntil {
            LabeledContent { Button("Resume") { m.resume() } } label: {
                Setting("Paused until \(until.formatted(date: .omitted, time: .shortened))", "Nothing is reported or stopped until then.")
            }
        }
        if m.kill.active {
            // Not the step that leads to this page.
            let ways = answer.steps.filter { if case .settings(.rule, _) = $0 { false } else { true } }
            if m.kill.degraded {
                Notice(answer.title, answer.detail) { VStack(alignment: .trailing) { steps(ways); setUp } }
            } else {
                LabeledContent { steps(ways) } label: { Setting(answer.title, answer.detail) }
            }
        } else if s.killSwitch, m.pausedUntil == nil, let end = m.kill.reblockAt {
            LabeledContent { steps(answer.steps.filter { if case .stop = $0 { true } else { false } }) } label: {
                Setting("You’re online anyway", "This ends by itself at \(end.formatted(date: .omitted, time: .shortened)).")
            }
        }
        if stopIsOn, let error = m.kill.error { Problem(error) }
    }

    /// Whether it would stop the internet when it has to.
    @ViewBuilder private var working: some View {
        if m.kill.needsSetup, !(m.kill.active && m.kill.degraded) {
            Notice("Not set up yet", "The part that stops your internet is missing or out of date.") { setUp }
        } else if !m.kill.active, m.kill.degraded || (m.settings.killSwitch && m.kill.error != nil) {
            Notice(m.kill.degraded ? "It may not work" : "Something went wrong", "Setting it up again usually helps. It asks for your password.") { setUp }
        }
        if !stopIsOn, let error = m.kill.error { Problem(error) }
    }

    private var setUp: some View {
        Button(m.kill.needsSetup ? "Set Up…" : "Set Up Again…") { Task { if await m.installKillSwitchHelper() { await m.refreshKillSwitchState() } } }
    }

    private func steps(_ all: [Answer.Step]) -> some View {
        VStack(alignment: .trailing) {
            ForEach(all, id: \.self) { step in Button(step.busy(m) ?? step.title) { step.run(m) }.disabled(step.busy(m) != nil) }
        }
    }
}

// MARK: - Websites

/// What's wrong with a website's address, if anything. "my bank" would never match one.
func addressProblem(_ text: String) -> String? {
    guard let host = normalizeDomain(text), host.contains("."), !host.contains(where: \.isWhitespace) else { return "Enter its address, like yourbank.com." }
    return nil
}

struct WebsiteSettings: View {
    @Environment(Monitor.self) private var m

    var body: some View {
        let s = m.settings
        SettingsForm("Websites", "Some websites, like your bank, should only see you in certain places. Hear about it when one sees you somewhere else.") {
            Section {
                ForEach(s.siteRules, content: row)
                AddField(label: "Add a website", placeholder: "e.g. yourbank.com", problem: addressProblem) { open(normalizeDomain($0) ?? $0) }
                if let host = m.lastSiteHost, matchRule(host, s.siteRules) == nil {
                    Button("Add \(host), Your Last Tab") { open(host) }
                }
            } footer: {
                if !s.siteRules.isEmpty, let place = m.appearsIn { Footer("You appear in \(place) right now.") }
            }
            if !s.siteRules.isEmpty {
                Section {
                    Toggle(isOn: m.binding(\.browserWatch)) {
                        Setting("Watch the website in front of you", s.browserWatch ? "Reads the address of the open tab, and nothing else. macOS asks once if Whereabouts may control your browser."
                                : "It’s off, so you won’t hear about any of these.")
                    }
                    RefusedBrowser()
                }
            }
        }
    }

    private func open(_ domain: String) {
        m.settingsSite = domain
        m.settingsPage = .website
    }

    private func row(_ rule: SiteRule) -> some View {
        Button { open(rule.domain) } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    if let right = m.isRightPlace(for: rule) {
                        // An outline: it only counts once you open it.
                        Image(systemName: right ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(right ? Color.fine : .warn).accessibilityHidden(true)
                        Text(right ? "Right place now" : "Wrong place now").foregroundStyle(Color.quiet)
                    }
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                }
            } label: {
                Setting(rule.domain, "Only in \(rule.places.formatted(.list(type: .or)))." + (rule.killSwitch && m.settings.killSwitch ? " Anywhere else your internet stops." : ""))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Says so if macOS doesn't let Whereabouts read the browser you used last.
struct RefusedBrowser: View {
    @Environment(Monitor.self) private var m

    var body: some View {
        if m.settings.browserWatch, let refused = m.unreadableTab?.status, refused.state == .blocked {
            let browser = refused.browser ?? "your browser"
            Notice("No permission for \(browser)", "So its websites aren’t checked. Allow it in System Settings, then open \(browser) again.") {
                Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation")!) }
            }
        }
    }
}

/// One website: where it may see you, and what happens if it sees you somewhere else. Each change counts at once.
struct WebsiteRule: View {
    let domain: String
    @Environment(Monitor.self) private var m
    /// While no place is chosen. That can't be saved, so what was saved before goes on counting.
    @State private var draft: SiteRule?
    /// The cities of a country you took off, for when you click it again.
    @State private var cities: [String: [String]] = [:]
    /// The country you're naming a city in.
    @State private var naming: String?

    private var saved: SiteRule? { m.settings.siteRules.first { $0.domain == domain } }
    private var rule: SiteRule { draft ?? saved ?? SiteRule(domain: domain, locations: []) }

    var body: some View {
        let s = m.settings, rule = rule, countries = rule.countries, place = m.knownPlace, sentence = siteSentence(rule, s)
        SettingsForm(sentence.title, sentence.detail) {
            Section {
                CountryMap(here: place.map { MapPlace(country: $0.countryCode, spot: $0.spot) }, mark: .here, chosen: Set(countries), top: 0, toggle: toggle)
                    .frame(height: 220).background(Color.window).padding(-10)
                ForEach(countries, id: \.self) { code in
                    let name = Countries.name(code) ?? code
                    LabeledContent(name) {
                        cityMenu(code, name)
                        RemoveButton(name: name) { toggle(code) }
                    }
                    if naming == code {
                        AddField(label: "Another city in \(name)", placeholder: "In English, e.g. Lisbon", ready: true) { city in
                            naming = nil
                            change { $0.allow(code, cities: $0.cities(in: code) + [city]) }
                        }
                    }
                }
                HStack {
                    CountryPicker(exclude: Set(countries), onPick: toggle)
                    if let code = place?.countryCode, !countries.contains(code) {
                        Button("Add \(Countries.name(code) ?? code), Where You Appear Now") { toggle(code) }
                    }
                }
            } footer: {
                Footer(footer)
            }
            if !countries.isEmpty {
                Section {
                    if !s.browserWatch {
                        Notice("Your websites aren’t watched", "Nothing happens until you turn that on.") { Button("Turn On") { m.update { $0.browserWatch = true } } }
                    }
                    RefusedBrowser()
                    if s.killSwitch {
                        Toggle(isOn: option(\.killSwitch)) { Setting("Stop the internet", "Until you turn it back on in Whereabouts.") }
                    } else {
                        LabeledContent { Button("Open Your Rule") { m.settingsPage = .rule } } label: { Setting("Stop the internet", "Turn this on under Your Rule first.") }
                    }
                    Toggle(isOn: option(\.edgeLine)) { Setting("Mark the screen", "A red line along the top of every display.") }
                    if m.muted, s.alerts.notifications { Notice("Notifications are turned off", "macOS doesn’t show any from Whereabouts.") { TurnOnNotifications() } }
                } header: {
                    Text("If it sees you anywhere else")
                } footer: {
                    Footer("Notifications and sounds are as you set them under Your Rule.")
                }
                Section {
                    let wider = matchRule(domain, s.siteRules.filter { $0.domain != domain })
                    AddField(label: "Address", placeholder: "", now: domain,
                             note: wider.map { "Counts here instead of what you chose for \($0.domain)." } ?? "Also counts for everything under it, like login.\(domain).",
                             problem: renameProblem, onAdd: rename)
                    Button("Remove Website", role: .destructive) {
                        m.settingsPage = .websites
                        m.update { $0.siteRules.removeAll { $0.domain == domain } }
                    }
                }
            }
        }
    }

    private var footer: String {
        let click = "Click a country on the map to add or remove it.", s = m.settings
        if rule.locations.isEmpty {
            if let saved { return "Until you choose one, it’s still only \(saved.requirement)." }
            if !s.browserWatch, !s.siteRules.isEmpty { return "Watching is off. You can turn it on once you’ve chosen one." }
            return "Whereabouts watches it as soon as you choose one."
                + (s.browserWatch ? "" : " macOS then asks if it may control your browser. It only reads the address of the open tab.")
        }
        guard let place = m.appearsIn else { return click }
        return "You appear in \(place) right now\(m.isRightPlace(for: rule) == false ? ", the wrong place for this website" : ""). \(click)"
    }

    /// The names a rule goes by are the ones a lookup gives, so it offers those from places you've been in.
    private func cityMenu(_ code: String, _ name: String) -> some View {
        let chosen = rule.cities(in: code)
        let seen = [m.knownPlace].map { ($0?.countryCode, $0?.city) } + m.history.map { ($0.countryCode, $0.city) }
        let known = (chosen + seen.filter { $0.0 == code }.compactMap(\.1)).reduce(into: [String]()) { list, city in
            if list.count < max(8, chosen.count), !list.contains(where: { $0.caseInsensitiveCompare(city) == .orderedSame }) { list.append(city) }
        }.sorted()
        let title = chosen.isEmpty ? "Any city" : chosen.formatted(.list(type: .or))
        return Menu(title) {
            Toggle("Any City", isOn: Binding(get: { chosen.isEmpty }, set: { _ in change { $0.allow(code) } }))
            Divider()
            ForEach(known, id: \.self) { city in
                Toggle(city, isOn: Binding(get: { chosen.contains(city) }, set: { on in change { $0.allow(code, cities: on ? chosen + [city] : chosen.filter { $0 != city }) } }))
            }
            Button("Another City…") { naming = code }
        }
        // As switches, like in the rest of the window, they'd be greyed out in a menu.
        .toggleStyle(.automatic)
        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Cities in \(name)").accessibilityValue(title)
    }

    private func toggle(_ code: String) {
        naming = nil
        change { rule in
            if rule.countries.contains(code) {
                cities[code] = rule.cities(in: code)
                rule.locations.removeAll { $0.countryCode == code }
            } else {
                rule.allow(code, cities: cities[code] ?? [])
            }
        }
    }

    private func option(_ path: WritableKeyPath<SiteRule, Bool>) -> Binding<Bool> {
        Binding(get: { rule[keyPath: path] }, set: { on in change { $0[keyPath: path] = on } })
    }

    private func change(_ edit: (inout SiteRule) -> Void) {
        var next = rule
        edit(&next)
        draft = next.locations.isEmpty ? next : nil
        if draft == nil { m.save(next, for: domain) }
    }

    private func renameProblem(_ address: String) -> String? {
        let new = normalizeDomain(address)
        return addressProblem(address) ?? (new != domain && m.settings.siteRules.contains { $0.domain == new } ? "This website is already on your list." : nil)
    }

    private func rename(_ address: String) {
        var next = rule
        next.domain = normalizeDomain(address) ?? domain
        m.save(next, for: domain)
        m.settingsSite = next.domain
    }
}

// MARK: - Blend In

struct BlendInSettings: View {
    @Environment(Monitor.self) private var m
    @State private var automaticZone = false
    @State private var systemClockShrunk = SystemClock.isShrunk
    @State private var newName = ""

    var body: some View {
        SettingsForm("Blend In", "Websites can compare this Mac’s clock and region with where you appear. Here you make them agree.") {
            matching
            if m.originals != SystemOriginals() || m.restoreError != nil { restore }
            home
            homeTimeApps
            computerName
        }
        .onAppear { automaticZone = m.systemAccess.automatic() }
        // Automatic time zone or Clock Options may have changed in System Settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            automaticZone = m.systemAccess.automatic()
            systemClockShrunk = SystemClock.isShrunk
        }
    }

    private var matching: some View {
        Section {
            Group {
                Toggle(isOn: matching(.timeZone)) { Setting("Match the clock", "Sets the time zone to where you appear. Asks for your password once.") }
                    .disabled((automaticZone && !m.settings.matchTimeZone) || m.needsZoneRestore)
                if automaticZone {
                    Notice("macOS sets the time zone itself", "From where you really are. Turn that off first.") {
                        Button("Open Date & Time") { Answer.Step.dateAndTime.run(m) }
                    }
                }
                Toggle(isOn: matching(.region)) { Setting("Match dates and currency", "Writes them as people do where you appear. Your language stays.") }
                    .disabled(m.needsRegionRestore)
                Toggle(isOn: m.binding(\.followAlibi)) { Setting("Follow Alibi instead", "Uses the place Alibi shows websites, even if you appear somewhere else.") }
                    .disabled(!m.settings.matchingSystemSettings || m.settings.privacyMode)
            }
            .disabled(m.changingMatching || m.restoreError != nil || Demo.enabled)
            if let error = m.timeZoneError { Problem(error) }
            if let error = m.regionError { Problem(error) }
            if let error = m.matchingVerificationError { Problem(error) }
            DisclosureGroup {
                Text("Calendar, reminders, alarms and scheduled tasks follow the Mac’s clock. Calendar has its own Time Zone Override. The region changes how dates, numbers and prices are written. Open browser tabs may need a reload.")
                    .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
            } label: { Text("What changes on my Mac?").padding(.vertical, 4) }
        } header: {
            Text("Follow where you appear")
        } footer: {
            let region = m.systemRegion.map(Countries.phrase), alibi = m.alibiPlace?.zone.map(zoneCity)
            Footer("Now on \(zoneCity(m.systemTimeZone)) time" + (region.map { ", with dates as in \($0)" } ?? "") + "." + (alibi.map { " Alibi is in \($0)." } ?? ""))
        }
    }

    private func matching(_ target: MatchingTarget) -> Binding<Bool> {
        Binding(get: { target == .timeZone ? m.settings.matchTimeZone : m.settings.matchRegion },
                set: { enabled in Task { await m.setMatching(target, enabled: enabled) } })
    }

    private var restore: some View {
        Section {
            if let error = m.restoreError {
                Problem(error)
                Button("Try Loading Them Again") { m.loadOriginals() }
            }
            if let zone = m.originals.zone { LabeledContent("Time zone", value: zoneName(zone)) }
            if m.needsZoneRestore {
                Button(m.originals.zone == nil ? "Try Removing the Helper Again" : "Try Restoring the Time Zone Again") {
                    Task { await m.setMatching(.timeZone, enabled: false, retry: true) }
                }
            }
            if let code = m.originals.region { LabeledContent("Region", value: Countries.name(code) ?? code) }
            if m.needsRegionRestore {
                Button("Try Restoring the Region Again") { Task { await m.setMatching(.region, enabled: false, retry: true) } }
            }
        } header: {
            Text("What you had before")
        } footer: {
            Footer("Turning off matching puts these back. Without a VPN, your home settings below are used.")
        }
        .disabled(m.changingMatching || Demo.enabled)
    }

    private var home: some View {
        Section("Home") {
            LabeledContent("Home time zone") {
                SearchPicker(title: zoneName(m.settings.homeTimeZone ?? m.systemTimeZone), prompt: "Search time zones",
                             items: TimeZone.knownTimeZoneIdentifiers.map { ($0, zoneName($0), "") }) { zone in
                    m.update { $0.homeTimeZone = zone }
                }
            }
            LabeledContent("Home region") {
                let home = m.settings.homeRegion ?? m.systemRegion
                CountryPicker(title: home.map { Countries.name($0) ?? $0 } ?? "Choose…") { code in
                    m.update { $0.homeRegion = code }
                }
            }
            Picker(selection: m.binding(\.menuBarClock)) {
                ForEach(MenuBarClock.allCases, id: \.self) { Text($0.label).tag($0) }
            } label: { Setting("Home time in the menu bar", "Also while the Mac’s clock is set to somewhere else.") }
            Toggle(isOn: Binding(get: { systemClockShrunk }, set: { on in
                Task { await SystemClock.setShrunk(on); systemClockShrunk = SystemClock.isShrunk }
            })) { Setting("Make the Mac’s own clock small", "A tiny clock face without a date. Turning this off brings your clock back.") }
        }
    }

    private var homeTimeApps: some View {
        Section {
            ForEach(m.settings.homeTimeApps, id: \.self) { id in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                RemovableRow(name: url?.deletingPathExtension().lastPathComponent ?? id, onRemove: { m.update { $0.homeTimeApps.removeAll { $0 == id } } }) {
                    if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16) }
                    Text(url?.deletingPathExtension().lastPathComponent ?? id)
                }
            }
            Button("Add Apps…") {
                let ids = pickApplications()
                m.update { $0.homeTimeApps += ids }
            }
        } header: {
            Text("Apps that stay on home time")
        } footer: {
            Footer(m.settings.matchTimeZone ? "One that opens in another time zone quits and opens again on home time." : "Used while the clock is matched to where you appear.")
        }
    }

    private var computerName: some View {
        let current = m.computerName.name ?? m.computerName.host ?? "", trimmed = newName.trimmingCharacters(in: .whitespaces)
        return Section {
            LabeledContent("Now", value: [current, m.computerName.host.map { "\($0).local" }].compactMap { $0 }.joined(separator: ", "))
            LabeledContent("New name") {
                TextField("New name", text: $newName, prompt: Text("e.g. MacBook Pro")).labelsHidden().frame(maxWidth: 190)
                Button("Rename…") { Task { await m.renameComputer(trimmed) } }.disabled(trimmed.isEmpty || trimmed == current)
            }
            if let error = m.renameError { Problem(error) }
        } header: {
            Text("This Mac’s name")
        } footer: {
            Footer("Others on the same Wi-Fi can see it. Renaming asks for your password.")
        }
        .onAppear {
            m.refreshComputerName()
            if newName.isEmpty { newName = ComputerName.suggestion(m.computerName.name, ComputerName.ownerWords) }
        }
    }
}

// MARK: - Checks

func customIntervalSeconds(_ text: String) -> Int? {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (10...86_400).contains(value) else { return nil }
    return value
}

struct CheckSettings: View {
    @Environment(Monitor.self) private var m
    @State private var customInterval = false
    @State private var draftSeconds = ""

    private static let presets = [(10_000, "Every 10 seconds"), (30_000, "Every 30 seconds"), (60_000, "Every minute"),
                                  (300_000, "Every 5 minutes"), (900_000, "Every 15 minutes")]

    var body: some View {
        SettingsForm("Checks", "What Whereabouts looks at, and how often.") {
            Section {
                Picker("Check where you appear", selection: intervalSelection) {
                    ForEach(Self.presets, id: \.0) { Text($0.1).tag($0.0) }
                    Divider()
                    Text("Custom…").tag(0)
                }
                if customInterval || !Self.presets.contains(where: { $0.0 == m.settings.intervalMs }) {
                    LabeledContent {
                        HStack {
                            TextField("Interval in seconds", text: $draftSeconds)
                                .labelsHidden().textFieldStyle(FieldStyle(invalid: validSeconds == nil, alignment: .trailing))
                                .frame(width: 76)
                                .onSubmit(applyInterval)
                            Stepper("Adjust interval", value: seconds, in: 10...86_400, step: 5).labelsHidden()
                            Text("seconds")
                            if draftSeconds != String(m.settings.intervalMs / 1000) {
                                Button("Apply", action: applyInterval).disabled(validSeconds == nil)
                            }
                        }
                    } label: {
                        Text("How often")
                        if validSeconds == nil {
                            Text("Enter a whole number from 10 to 86,400.").foregroundStyle(Tone.error.textColor)
                        } else {
                            Text("10 to 86,400 seconds").foregroundStyle(Color.quiet)
                        }
                    }
                }
            } footer: {
                Footer("It also checks by itself whenever your network changes.")
            }
            // By the names and in the order the main window lists them.
            Section {
                Toggle(isOn: m.binding(\.ipv6Check)) { Setting(Clue.ID.connection.label, "Also looks at the second address some networks give you (IPv6). The first is always checked.") }
                Toggle(isOn: m.binding(\.dnsCheck)) { Setting(Clue.ID.lookups.label, "Where your Mac looks up a website’s address (DNS).") }
                Toggle(isOn: m.binding(\.udpCheck)) { Setting(Clue.ID.calls.label, "What calls and video chats show the other side (WebRTC).") }
                Toggle(isOn: m.binding(\.warnTimeZone)) { Setting(Clue.ID.clock.label, "If its time zone fits where you appear.") }
                Toggle(isOn: m.binding(\.warnAutomaticZone)) { Setting("Automatic time zone", "If macOS sets the clock from where you really are.") }
                Toggle(isOn: m.binding(\.warnRegion)) { Setting(Clue.ID.region.label, "If they fit where you appear.") }
                Toggle(isOn: m.binding(\.warnComputerName)) { Setting(Clue.ID.name.label, "If it has your own name in it.") }
            } header: {
                Text("What could give you away")
            } footer: {
                Footer("The main window lists the results. With notifications on, you hear about a new problem right away.")
            }
            Section {
                let hosts = m.settings.domains
                if !hosts.isEmpty { Chips(items: hosts.map { ($0, $0) }) { host in m.update { $0.domains.removeAll { $0 == host } } } }
                AddField(label: "Add a website", placeholder: "e.g. github.com", problem: addressProblem) { host in m.update { $0.domains.append(host) } }
            } header: {
                Text("Websites you test")
            } footer: {
                Footer("Whereabouts checks if these answer. The results are under Technical details in the main window.")
            }
        }
        .onChange(of: m.settings.intervalMs, initial: true) { draftSeconds = String(m.settings.intervalMs / 1000) }
    }

    private var validSeconds: Int? {
        customIntervalSeconds(draftSeconds)
    }

    private func applyInterval() {
        guard let value = validSeconds else { return }
        seconds.wrappedValue = value
    }

    private var intervalSelection: Binding<Int> {
        Binding(
            get: { customInterval || !Self.presets.contains(where: { $0.0 == m.settings.intervalMs }) ? 0 : m.settings.intervalMs },
            set: { value in
                customInterval = value == 0
                if value != 0 {
                    draftSeconds = String(value / 1000)
                    m.update { $0.intervalMs = value }
                }
            })
    }

    private var seconds: Binding<Int> {
        Binding(get: { m.settings.intervalMs / 1000 }, set: { value in
            draftSeconds = String(value)
            m.update { $0.intervalMs = value * 1000 }
        })
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(Monitor.self) private var m
    @AppStorage("theme") private var theme = "system"
    @State private var checking = false
    @State private var failedAt: Date?

    var body: some View {
        SettingsForm("General") {
            RecoverySettings()
            Section {
                Toggle(isOn: m.binding(\.launchAtLogin)) { Setting("Open at login", "So you’re covered as soon as you log in.") }
            }
            Section("Menu bar and look") {
                Picker("Show in the menu bar", selection: m.binding(\.menuBarDisplay)) {
                    ForEach(MenuBarDisplay.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Color the icon by how things stand", isOn: m.binding(\.alerts.menuBarColor))
                Picker("Appearance", selection: $theme) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented).tint(.home)
                .onChange(of: theme) { (NSApp.delegate as? AppDelegate)?.applyTheme(theme) }
            }
            PrivacySettings()
            Section("Updates") {
                LabeledContent { updateActions } label: { Setting(updateStatus.title, updateStatus.detail) }
                Toggle(isOn: m.binding(\.checkUpdates)) { Setting("Check every day", "New versions show up in the menu.") }
                if canInstallUpdates {
                    Toggle(isOn: m.binding(\.installUpdates)) {
                        Setting("Install new versions automatically", m.settings.checkUpdates ? "Whereabouts restarts once you switch to another app." : "Turn on Check every day first.")
                    }
                    .disabled(!m.settings.checkUpdates)
                } else {
                    LabeledContent {
                        WebLink("Open Downloads", repoURL.appending(path: "releases"))
                    } label: { Setting("Install by hand", "This copy can’t update itself. New versions are on GitHub.") }
                }
            }
            Section {
                LabeledContent {
                    WebLink("What’s New", repoURL.appending(path: "releases/tag/v\(appVersion)"))
                } label: {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                        Text("Whereabouts \(appVersion)").textSelection(.enabled)
                    }
                }
                LabeledContent("Something wrong?") { WebLink("Report a Problem", repoURL.appending(path: "issues/new")) }
                LabeledContent("Free and open source") { WebLink("Source Code", repoURL) }
                LabeledContent("Alibi, its browser extension") { WebLink("Get Alibi", URL(string: "https://github.com/doxigo/alibi")!) }
                LabeledContent("Git IP Guard, for git") { WebLink("Get Git IP Guard", StatusFile.gitIpGuardURL) }
            } header: {
                Text("About")
            } footer: {
                let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
                Footer("\(copyright). Free software under the GNU General Public License v3.")
            }
        }
    }

    @ViewBuilder private var updateActions: some View {
        if checking || m.installingUpdate {
            ProgressView().controlSize(.small)
        } else if let release = m.latestRelease {
            HStack {
                Button("Release Notes") { NSWorkspace.shared.open(release.page) }
                // If it can't install in place, the release page has the disk image.
                Button(canInstallUpdates ? "Install and Restart" : "Download Update") {
                    Task { if !(await m.installUpdate()) { NSWorkspace.shared.open(release.page) } }
                }
            }
        } else {
            Button("Check for Updates") {
                Task {
                    checking = true
                    failedAt = await m.fetchLatestRelease() ? nil : Date()
                    checking = false
                }
            }
        }
    }

    private var updateStatus: (title: String, detail: String) {
        if m.installingUpdate { return ("Installing update…", "Whereabouts restarts with the new version when it's done.") }
        if checking { return ("Checking for updates…", "Asking GitHub for the latest release.") }
        if let release = m.latestRelease { return ("Version \(release.version) is available", "You have \(appVersion).") }
        // A later automatic check that got through supersedes a failed manual one.
        if let failedAt, failedAt > m.lastUpdateCheck ?? .distantPast { return ("Couldn't reach GitHub", "Check your connection and try again.") }
        if let at = m.lastUpdateCheck { return ("Whereabouts is up to date", "Last checked \(at.formatted(date: .abbreviated, time: .shortened)).") }
        return ("Not checked yet", "You have \(appVersion).")
    }
}

// MARK: - Advanced

struct AdvancedSettings: View {
    @Environment(Monitor.self) private var m
    @State private var copied = false

    var body: some View {
        let s = m.settings
        SettingsForm("Advanced", "Most people never need these.") {
            Section {
                Toggle(isOn: m.binding(\.confirmViolations)) { Setting("Make sure first", "A second service, or the next check, has to agree before anything is stopped.") }
                Group {
                    Toggle(isOn: m.binding(\.holdOnWake)) { Setting("Hold while waking up", "After sleep, only your VPN gets through until the first check is fine.") }
                    Toggle(isOn: m.binding(\.strictProtection)) {
                        Setting("Strict mode", "Also stops everything when Whereabouts opens, after a network change and while a check gets no answer.")
                    }
                }
                .disabled(!s.killSwitch)
                if s.killSwitch || m.kill.active || m.kill.error != nil {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Going online anyway gives you two minutes to turn your VPN back on, and quitting Whereabouts lifts the stop. If you had to force it to quit, run this in Terminal:")
                                .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                            HStack(alignment: .top) {
                                Text(KillSwitch.manualUnblockCommand)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                                Button(copied ? "Copied" : "Copy") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(KillSwitch.manualUnblockCommand, forType: .string)
                                    copied = true
                                }
                            }
                        }
                    } label: { Text("If you’re ever stuck offline").padding(.vertical, 4) }
                }
            } header: {
                Text("Stopping the internet")
            } footer: {
                if !s.killSwitch {
                    Footer("Turn on Stop the internet under Your Rule to use the last two.")
                } else if s.strictProtection {
                    Footer("Even then, name lookups, your home network and your VPN’s own server stay reachable. Going online anyway pauses it for two minutes.")
                }
            }
            Section("More rules") {
                link(.providers, s.ispMode == .allowlist && !s.expectedIsps.isEmpty ? "\(s.expectedIsps.count) allowed" : "Off")
                link(.profiles, s.connectionProfilesEnabled ? m.effectiveSettings.activeProfile?.name ?? "None in use" : "Off")
            }
            Section("Apps") {
                link(.apps, m.filterStatus.1)
                link(.firefox, m.firefoxCleanupError != nil || m.firefoxLocationOutdated ? "Needs attention" : m.firefoxSessions.isEmpty ? "" : "Open")
            }
            Section {
                link(.lookup, s.customLookupURL.isEmpty ? "Built in" : URL(string: s.customLookupURL)?.host() ?? "Your own")
                link(.events, m.timelineError != nil ? "Needs attention" : s.recordsTimeline ? "Recording" : "Off")
                Toggle(isOn: m.binding(\.shareStatus)) {
                    Setting("Share with Git IP Guard", !StatusFile.gitIpGuardInstalled ? "A free tool that keeps git from connecting from the wrong country. It isn’t installed."
                            : s.privacyMode ? "Paused by privacy mode." : s.shareStatus ? "It uses Whereabouts’ answer instead of looking you up again."
                            : "It’s installed, and looks up where you are by itself.")
                }
                if !StatusFile.gitIpGuardInstalled { WebLink("Get Git IP Guard", StatusFile.gitIpGuardURL) }
            } header: {
                Text("Behind the scenes")
            } footer: {
                Footer("Sharing saves each check to status.json in Whereabouts’ folder, where tools on this Mac can read it. Nothing leaves your Mac.")
            }
        }
    }

    private func link(_ page: SettingsPage, _ value: String) -> some View {
        NavigationLink(value: page) { LabeledContent(page.rawValue, value: value) }
    }
}

struct ProviderSettings: View {
    @Environment(Monitor.self) private var m

    var body: some View {
        let s = m.settings
        SettingsForm(SettingsPage.providers.rawValue, "Also check who you’re connected through, such as the company behind your VPN.") {
            Section {
                Toggle(isOn: Binding(get: { s.ispMode == .allowlist }, set: { on in m.update { $0.ispMode = on ? .allowlist : .off } })) {
                    Setting("Only allow these providers", s.expectedIsps.isEmpty ? "Add one below to start." : "Any other one counts as a slip, even in the right country.")
                }
                if !s.expectedIsps.isEmpty { Chips(items: s.expectedIsps.map { ($0, $0) }) { name in m.update { $0.expectedIsps.removeAll { $0 == name } } } }
                AddField(label: "Add a provider", placeholder: "e.g. Mullvad") { name in m.update { $0.expectedIsps.append(name) } }
                // Provider names are awkward to type, so offer the live one.
                if let isp = m.geo.location?.isp, !s.expectedIsps.contains(where: { $0.caseInsensitiveCompare(isp) == .orderedSame }) {
                    Button("Add \(isp), in Use Now") { m.update { $0.expectedIsps.append(isp) } }
                }
            } footer: {
                Footer("Part of a name is enough. Mullvad also matches Mullvad VPN AB.")
            }
            Section {
                Toggle(isOn: m.binding(\.alertOnIspChange)) { Setting("Tell me when my provider changes", "Even if the country is still right.") }
            }
        }
    }
}
