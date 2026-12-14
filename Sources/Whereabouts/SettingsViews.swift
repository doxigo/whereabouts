import SwiftUI
import UniformTypeIdentifiers

@MainActor private func pickApplications() -> [String] {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.application]
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.prompt = "Add"
    guard panel.runModal() == .OK else { return [] }
    return panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { $0 != Bundle.main.bundleIdentifier }
}

struct RecoveryAwareSettings<Content: View>: View {
    @Environment(Monitor.self) private var monitor
    let content: Content

    var body: some View {
        if monitor.settingsNeedRecovery {
            Form { PrivacySettings() }.formStyle(.grouped)
        } else {
            content
        }
    }
}

// MARK: - General

func customIntervalSeconds(_ text: String) -> Int? {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (10...86_400).contains(value) else { return nil }
    return value
}

struct GeneralSettings: View {
    @Environment(Monitor.self) private var m
    @AppStorage("theme") private var theme = "system"
    @State private var customInterval = false
    @State private var draftSeconds = ""

    private static let presets = [(10_000, "Every 10 seconds"), (30_000, "Every 30 seconds"), (60_000, "Every minute"),
                                  (300_000, "Every 5 minutes"), (900_000, "Every 15 minutes")]

    var body: some View {
        Form {
            Section("Location checks") {
                Picker("Check my connection", selection: intervalSelection) {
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
                        Text("Custom interval")
                        if validSeconds == nil {
                            Text("Enter a whole number from 10 to 86,400.").foregroundStyle(Tone.error.textColor)
                        } else {
                            Text("10 to 86,400 seconds")
                        }
                    }
                }
                Toggle(isOn: m.binding(\.launchAtLogin)) {
                    Text("Launch at login")
                    Text("Start monitoring automatically when you log in.")
                }
            }

            PrivacySettings()
            LookupSettings()

            Section("Menu bar and appearance") {
                Picker("Location label", selection: m.binding(\.menuBarDisplay)) {
                    ForEach(MenuBarDisplay.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Toggle("Color the icon by connection status", isOn: m.binding(\.alerts.menuBarColor))
                Picker("Theme", selection: $theme) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: theme) { (NSApp.delegate as? AppDelegate)?.applyTheme(theme) }
            }

            Section("Alerts") {
                Toggle("Show notification banners", isOn: m.binding(\.alerts.notifications))
                Toggle("Play a sound for violations and leaks", isOn: m.binding(\.alerts.sound))
                Toggle("Mark each screen with a red line for location violations", isOn: m.binding(\.alerts.edgeLine))
            }
        }
        .formStyle(.grouped)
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

// MARK: - Location

struct LocationSettings: View {
    @Environment(Monitor.self) private var m

    var body: some View {
        let allowlist = m.settings.ruleMode == .allowlist
        Form {
            Section {
                Picker("Treat listed countries as", selection: m.binding(\.ruleMode)) {
                    Text("Blocked").tag(RuleMode.blocklist)
                    Text("Allowed").tag(RuleMode.allowlist)
                }
                .pickerStyle(.segmented)
                ForEach(m.settings.countries, id: \.self) { code in
                    RemovableRow(name: Countries.name(code) ?? code, onRemove: { m.update { $0.countries.removeAll { $0 == code } } }) {
                        Text(Countries.flag(code))
                        Text(Countries.name(code) ?? code)
                    }
                }
                CountryPicker(exclude: Set(m.settings.countries)) { code in m.update { $0.countries.append(code) } }
                if let code = m.geo.location?.countryCode, !m.settings.countries.contains(code) {
                    Button("Add Current Country (\(Countries.name(code) ?? code))") { m.update { $0.countries.append(code) } }
                }
            } header: {
                Text("Country rules")
            } footer: {
                Footer(m.settings.countries.isEmpty ? "Add a country to start checking this rule."
                       : allowlist ? "A connection outside these countries triggers a violation." : "A connection in any listed country triggers a violation.")
            }

            Section {
                Toggle(isOn: Binding(get: { m.settings.ispMode == .allowlist }, set: { on in m.update { $0.ispMode = on ? .allowlist : .off } })) {
                    Text("Require a listed provider")
                    Text(m.settings.expectedIsps.isEmpty ? "Add a provider below to start checking." : "The connection must match one of the names below when this is on.")
                }
                ForEach(m.settings.expectedIsps, id: \.self) { name in
                    RemovableRow(name: name, onRemove: { m.update { $0.expectedIsps.removeAll { $0 == name } } }) { Text(name) }
                }
                AddField(label: "Provider name", placeholder: "e.g. Mullvad") { name in m.update { $0.expectedIsps.append(name) } }
                // Provider names are awkward to type, so offer the live one.
                if let isp = m.geo.location?.isp,
                   !m.settings.expectedIsps.contains(where: { $0.caseInsensitiveCompare(isp) == .orderedSame }) {
                    Button("Add Current Provider (\(isp))") { m.update { $0.expectedIsps.append(isp) } }
                }
                Toggle(isOn: m.binding(\.alertOnIspChange)) {
                    Text("Alert on provider change")
                    Text("Notify when the ISP changes, even inside an allowed country.")
                }
            } header: {
                Text("Internet providers")
            } footer: {
                Footer("A partial name works. For example, Mullvad also matches Mullvad VPN AB.")
            }

            ConnectionProfileSettings()
            RuleSimulatorButton()
        }
        .formStyle(.grouped)
    }
}

// MARK: - Time Zone

struct TimeZoneSettings: View {
    @Environment(Monitor.self) private var m
    @State private var automaticZone = TimeZoneHelper.automaticIsOn
    @State private var systemClockShrunk = SystemClock.isShrunk

    var body: some View {
        Form {
            timeZone
            if m.originals != SystemOriginals() || m.restoreError != nil { restore }
            home
            clock
            homeTimeApps
            warningsSection
        }
        .formStyle(.grouped)
        // Automatic time zone or Clock Options may have changed in System Settings meanwhile.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            automaticZone = TimeZoneHelper.automaticIsOn
            systemClockShrunk = SystemClock.isShrunk
        }
    }

    private var timeZone: some View {
        Section {
            Toggle(isOn: matching(.timeZone)) {
                Text("Match time zone to my connection")
                Text("Use the time zone of your public IP. Requires administrator permission.")
            }
            .disabled((automaticZone && !m.settings.matchTimeZone) || m.needsZoneRestore)
            Toggle(isOn: matching(.region)) {
                Text("Match region to my connection")
                Text("Change date, number and currency formats while keeping your language.")
            }
            .disabled(m.needsRegionRestore)
            Toggle(isOn: m.binding(\.followAlibi)) {
                Text("Follow Alibi's location")
                Text("Use Alibi's location for the settings enabled above, even when it differs from your public IP.")
            }
            .disabled(!m.settings.matchingSystemSettings || m.settings.privacyMode)
            if automaticZone {
                LabeledContent {
                    Button("Open Date & Time") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")!)
                    }
                } label: {
                    Label("Automatic time zone is on", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Tone.warning.textColor)
                    Text("Turn off automatic time zone in Date & Time to let Whereabouts manage it.")
                }
            }
            LabeledContent("Current Mac time zone", value: zoneName(m.systemTimeZone))
            if let code = m.systemRegion { LabeledContent("Current Mac region", value: Countries.name(code) ?? code) }
            if let zone = m.alibiPlace?.zone {
                LabeledContent("Alibi's location", value: zoneName(zone))
            }
            if let error = m.timeZoneError {
                Label(error, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Tone.error.textColor)
            }
            if let error = m.regionError {
                Label(error, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Tone.error.textColor)
            }
            if let error = m.matchingVerificationError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.warning.textColor)
            }
            DisclosureGroup("What changes on my Mac?") {
                Text("Calendar, reminders, alarms and scheduled tasks use the Mac's local time. Calendar has its own Time Zone Override. The region changes date, number and currency formats. Open browser tabs may need a reload.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Connection settings")
        }
        .disabled(m.changingMatching || m.restoreError != nil || Demo.enabled)
    }

    private func matching(_ target: MatchingTarget) -> Binding<Bool> {
        Binding(get: { target == .timeZone ? m.settings.matchTimeZone : m.settings.matchRegion },
                set: { enabled in Task { await m.setMatching(target, enabled: enabled) } })
    }

    private var restore: some View {
        Section {
            if let error = m.restoreError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.error.textColor)
                Button("Retry Loading Backup") { m.loadOriginals() }
            }
            if let zone = m.originals.zone { LabeledContent("Time zone", value: zoneName(zone)) }
            if m.needsZoneRestore {
                Button(m.originals.zone == nil ? "Retry Helper Removal" : "Retry Time Zone Restore") {
                    Task { await m.setMatching(.timeZone, enabled: false, retry: true) }
                }
            }
            if let code = m.originals.region { LabeledContent("Region", value: Countries.name(code) ?? code) }
            if m.needsRegionRestore {
                Button("Retry Region Restore") { Task { await m.setMatching(.region, enabled: false, retry: true) } }
            }
        } header: {
            Text("Original settings")
        } footer: {
            Footer("Turning off matching restores the saved value. A confirmed direct connection uses your home settings below.")
        }
        .disabled(m.changingMatching || Demo.enabled)
    }

    private var home: some View {
        Section("Home settings") {
            LabeledContent("Home time zone") {
                SearchPicker(title: zoneName(m.settings.homeTimeZone ?? m.systemTimeZone), prompt: "Search time zones",
                             items: TimeZone.knownTimeZoneIdentifiers.map { ($0, zoneName($0), "") }) { zone in
                    m.update { $0.homeTimeZone = zone }
                }
            }
            LabeledContent("Home region") {
                let home = m.settings.homeRegion ?? m.systemRegion
                CountryPicker(title: home.map { "\(Countries.flag($0)) \(Countries.name($0) ?? $0)" } ?? "Choose…") { code in
                    m.update { $0.homeRegion = code }
                }
            }
        }
    }

    private var homeTimeApps: some View {
        Section {
            LabeledContent {
                Button("Add Apps…", systemImage: "plus", action: addHomeTimeApps)
            } label: {
                Text("Keep selected apps on home time")
                Text(m.settings.matchTimeZone ? "An app that opens in another time zone will quit and reopen on home time." : "Turn on connection time zone matching to apply this list.")
            }
            ForEach(m.settings.homeTimeApps, id: \.self) { id in
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                RemovableRow(name: url?.deletingPathExtension().lastPathComponent ?? id, onRemove: { m.update { $0.homeTimeApps.removeAll { $0 == id } } }) {
                    if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 16, height: 16) }
                    Text(url?.deletingPathExtension().lastPathComponent ?? id)
                }
            }
        } header: {
            Text("App exceptions")
        }
    }

    private func addHomeTimeApps() {
        let ids = pickApplications()
        m.update { $0.homeTimeApps += ids }
    }

    private var clock: some View {
        Section("Clock") {
            Picker(selection: m.binding(\.menuBarClock)) {
                ForEach(MenuBarClock.allCases, id: \.self) { Text($0.label).tag($0) }
            } label: {
                Text("Menu bar clock")
                Text("Always your home time, even while the Mac is on the VPN's time zone.")
            }
            Toggle(isOn: Binding(get: { systemClockShrunk }, set: { on in
                Task { await SystemClock.setShrunk(on); systemClockShrunk = SystemClock.isShrunk }
            })) {
                Text("Shrink the system clock")
                Text("Switch the macOS clock to a small analog face without a date. Turning this off restores your clock options.")
            }
        }
    }

    private var warningsSection: some View {
        Section {
            Toggle(isOn: m.binding(\.warnTimeZone)) {
                Text("Time zone")
                Text("Warn when the Mac's time zone differs from the connection's while a VPN is up.")
            }
            Toggle(isOn: m.binding(\.warnAutomaticZone)) {
                Text("Automatic time zone")
                Text("Warn while macOS sets the time zone from your real location.")
            }
            Toggle(isOn: m.binding(\.warnRegion)) {
                Text("Region")
                Text("Mention when the Mac's region differs from the connection's country and matching is off.")
            }
        } header: {
            Text("Consistency warnings")
        } footer: {
            Footer("Warnings appear in the menu bar. You'll get a notification when a new mismatch appears if notifications are on.")
        }
    }
}

// MARK: - Sites

private struct RuleDraft: Identifiable {
    let id = UUID()
    var rule: SiteRule
    /// Domain being edited; nil for a new rule.
    var original: String?
}

struct SiteSettings: View {
    @Environment(Monitor.self) private var m
    @State private var draft: RuleDraft?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: m.binding(\.browserWatch)) {
                    Text("Check the active browser tab")
                    Text("Compare the current website with the locations allowed by its rule.")
                }
            } header: {
                Text("Website monitoring")
            }

            Section {
                ForEach(m.settings.siteRules) { rule in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(rule.domain).bold()
                            Spacer()
                            Button("Edit…") { draft = RuleDraft(rule: rule, original: rule.domain) }
                                .accessibilityLabel("Edit rule for \(rule.domain)")
                            Button("Remove") { m.update { $0.siteRules.removeAll { $0.domain == rule.domain } } }
                                .accessibilityLabel("Remove rule for \(rule.domain)")
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("Allowed from").foregroundStyle(.secondary)
                            RuleLocations(rule: rule)
                        }
                        .accessibilityElement(children: .combine)
                        if let parent = matchRule(rule.domain, m.settings.siteRules.filter { $0.domain != rule.domain }) {
                            Text("Overrides \(parent.domain) for this domain and its subdomains.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack(spacing: 16) {
                            Toggle("Show red screen edge", isOn: ruleBinding(rule.domain, \.edgeLine)).help("Show the red screen-edge line on mismatch")
                            Toggle("Block Mac internet", isOn: ruleBinding(rule.domain, \.killSwitch))
                                .disabled(!m.settings.killSwitch)
                                .help("Cut the network on mismatch")
                        }
                        .toggleStyle(.checkbox)
                        .font(.callout)
                    }
                    .padding(.vertical, 2)
                }
                HStack {
                    Button("Add Rule…", systemImage: "plus") { draft = RuleDraft(rule: SiteRule(domain: "", locations: [])) }
                    if m.settings.siteRules.isEmpty {
                        Text("Choose a website and where you can access it.").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Website rules")
            } footer: {
                if !m.settings.killSwitch && !m.settings.siteRules.isEmpty {
                    HStack {
                        Text("Blocking requires the Mac-wide kill switch.")
                        Button("Open Protection") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Protection") }
                            .buttonStyle(.link)
                    }
                }
            }

            Section {
                AddField(label: "Host to check", placeholder: "e.g. github.com") { host in
                    m.update { s in if !s.domains.contains(where: { $0.caseInsensitiveCompare(host) == .orderedSame }) { s.domains.append(host) } }
                }
                ForEach(m.settings.domains, id: \.self) { host in
                    RemovableRow(name: host, onRemove: { m.update { $0.domains.removeAll { $0 == host } } }) { Text(host) }
                }
            } header: {
                Text("Host reachability")
            } footer: {
                Footer("These checks run separately from website rules. See the results in the status window.")
            }
        }
        .formStyle(.grouped)
        .sheet(item: $draft) { d in
            SiteRuleEditor(rule: d.rule, isNew: d.original == nil) { saved in save(saved, replacing: d.original) }
                .environment(m)
        }
    }

    private func ruleBinding(_ domain: String, _ path: WritableKeyPath<SiteRule, Bool>) -> Binding<Bool> {
        Binding(get: { m.settings.siteRules.first { $0.domain == domain }?[keyPath: path] ?? false },
                set: { v in m.update { s in if let i = s.siteRules.firstIndex(where: { $0.domain == domain }) { s.siteRules[i][keyPath: path] = v } } })
    }

    private func save(_ edited: SiteRule, replacing original: String?) {
        guard let domain = normalizeDomain(edited.domain) else { return }
        var rule = edited
        rule.domain = domain
        m.update { s in
            if let original {
                // Renaming onto a domain that already has a rule must not leave two.
                s.siteRules.removeAll { $0.domain == domain && $0.domain != original }
                if let i = s.siteRules.firstIndex(where: { $0.domain == original }) { s.siteRules[i] = rule }
            } else if let i = s.siteRules.firstIndex(where: { $0.domain == domain }) {
                // A new rule for an existing domain extends it; normalize() drops duplicate locations.
                s.siteRules[i].locations += rule.locations
            } else {
                s.siteRules.append(rule)
            }
        }
    }
}

private struct SiteRuleEditor: View {
    @State var rule: SiteRule
    let isNew: Bool
    let onSave: (SiteRule) -> Void
    @Environment(Monitor.self) private var m
    @Environment(\.dismiss) private var dismiss
    @State private var pending = PendingSiteLocation()

    /// A picked country counts even if "Add" was never pressed, so it's never silently dropped.
    private var locations: [SiteLocation] {
        pending.appending(to: rule.locations)
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(isNew ? "New website rule" : "Edit website rule").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            Form {
                Section {
                    LabeledContent("Website") {
                        TextField("Website", text: $rule.domain, prompt: Text("example.com"))
                            .labelsHidden().textFieldStyle(.field).frame(maxWidth: 280)
                    }
                    if isNew, let host = m.lastSiteHost, normalizeDomain(rule.domain) != host {
                        Button("Use last tab: \(host)") { rule.domain = host }
                    }
                }
                Section("Allowed locations") {
                    ForEach(rule.locations, id: \.key) { location in
                        RemovableRow(name: location.label, onRemove: { rule.locations.removeAll { $0.key == location.key } }) {
                            Text(Countries.flag(location.countryCode))
                            Text(location.label)
                        }
                    }
                    HStack {
                        CountryPicker(title: pending.country.map { "\(Countries.flag($0)) \(Countries.name($0) ?? $0)" } ?? "Choose Country…") { pending.country = $0 }
                        TextField("City", text: $pending.city, prompt: Text("City (optional)")).labelsHidden().textFieldStyle(.field)
                        Button("Add") {
                            pending.add(to: &rule.locations)
                        }
                        .disabled(pending.country == nil)
                    }
                    if let loc = m.geo.location, let code = loc.countryCode {
                        let current = SiteLocation(countryCode: code, country: loc.country ?? code, city: loc.city)
                        if !rule.locations.contains(where: { $0.key == current.key }) {
                            Button("Add current: \(Countries.flag(code)) \(current.label)") { rule.locations.append(current) }
                        }
                    }
                }
                Section {
                    Toggle("Red screen-edge line on mismatch", isOn: $rule.edgeLine)
                    Toggle("Cut the network on mismatch", isOn: $rule.killSwitch).disabled(!m.settings.killSwitch)
                } header: {
                    Text("When the location is wrong")
                } footer: {
                    if !m.settings.killSwitch { Footer("To block internet access, turn on the Mac-wide kill switch in Protection.") }
                }
            }
            .formStyle(.grouped)

            HStack {
                if normalizeDomain(rule.domain) == nil || locations.isEmpty {
                    Text("Enter a website and choose a country.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Rule" : "Save") {
                    rule.locations = locations
                    onSave(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(normalizeDomain(rule.domain) == nil || locations.isEmpty)
            }
            .padding()
        }
        .frame(width: 540, height: 490)
    }
}

// MARK: - Protection

struct ProtectionSettings: View {
    @Environment(Monitor.self) private var m
    @State private var copied = false
    @State private var newName = ""

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { m.settings.killSwitch }, set: { v in Task { await m.setKillSwitch(v) } })) {
                    Text("Enable Mac-wide kill switch")
                    Text("Block internet access for the whole Mac when a location rule is violated. Setup asks for your admin password once.")
                }
                if m.kill.active {
                    LabeledContent {
                        Button("Unblock Now") { Task { await m.restoreConnection() } }
                    } label: {
                        Text(m.kill.degraded ? "Firewall state unverified" : m.kill.held ? "Internet access is restricted" : "Internet is blocked")
                        Text(m.kill.degraded ? "Check the firewall error below before relying on protection." : m.kill.reason ?? "Traffic is currently blocked by the kill switch.")
                    }
                }
                if let until = m.pausedUntil {
                    LabeledContent {
                        Button("Resume Protection") { m.resume() }
                    } label: {
                        Text("Monitoring alerts and blocking are paused")
                        Text("Resumes at \(until.formatted(date: .omitted, time: .shortened)).")
                    }
                }
                if let at = m.kill.reblockAt, !m.kill.active, m.settings.killSwitch {
                    LabeledContent {
                        Button("Re-arm Now") { m.rearmKillSwitch() }
                    } label: {
                        Text("Unblocked")
                        Text("Reconnect your VPN: if your location still isn't allowed at \(at.formatted(date: .omitted, time: .shortened)), the kill switch blocks again. It re-arms sooner once everything is clear.")
                    }
                }
                if m.kill.needsSetup {
                    LabeledContent {
                        Button("Set Up Now") { Task { if await m.installKillSwitchHelper() { await m.refreshKillSwitchState() } } }
                    } label: {
                        Text("Setup needed")
                        Text("The privileged helper is missing or out of date, so the kill switch may not engage, or hold the network during sleep.")
                    }
                }
                if let error = m.kill.error {
                    Label(error, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Tone.error.textColor)
                }
            } header: {
                Text("Mac-wide kill switch")
            } footer: {
                Button("Manage per-app protection…") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Apps") }
                    .buttonStyle(.link)
            }

            Section("When to block") {
                Toggle(isOn: m.binding(\.confirmViolations)) {
                    Text("Confirm before blocking")
                    Text("Require a second provider, or the next check, to agree before traffic is cut.")
                }
                Toggle(isOn: m.binding(\.holdOnWake)) {
                    Text("Hold the network during sleep")
                    Text(m.settings.killSwitch ? "Restrict traffic until the first allowed check after waking, so apps have time to reconnect through the VPN." : "Turn on the Mac-wide kill switch to restrict traffic across sleep and wake.")
                }
                .disabled(!m.settings.killSwitch)
                Toggle(isOn: m.binding(\.strictProtection)) {
                    Text("Strict protection mode")
                    Text(m.settings.killSwitch ? "Restrict traffic at startup, after a network change and while a check is inconclusive." : "Turn on the Mac-wide kill switch to restrict traffic during verification.")
                }
                .disabled(!m.settings.killSwitch)
                if m.settings.strictProtection {
                    Text("Verification services, DNS, local networks and configured IP addresses of connecting or connected VPN services remain reachable. An allowed check lifts the restriction; Unblock Now pauses it for two minutes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if m.settings.killSwitch {
                DisclosureGroup("Recover a blocked connection") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Unblock Now gives you two minutes to reconnect your VPN. Quitting Whereabouts normally lifts the block. If you force-quit it while blocked, run this command in Terminal.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
                }
            }

            Section {
                Toggle(isOn: m.binding(\.ipv6Check)) { Text("IPv6 exit"); Text("Compare where IPv6 traffic exits with your IPv4 location.") }
                Toggle(isOn: m.binding(\.udpCheck)) { Text("UDP exit"); Text("Compare the address UDP leaves from, which WebRTC shows sites, with your IP address.") }
                Toggle(isOn: m.binding(\.dnsCheck)) { Text("DNS resolvers"); Text("Check whether DNS queries are resolved outside your tunnel.") }
            } header: {
                Text("VPN leak checks")
            } footer: {
                Footer("The paths that can bypass a VPN even when your IPv4 exit looks right.")
            }

            ProtectionTimelineSettings()
            computerName

            Section {
                Toggle(isOn: m.binding(\.shareStatus)) {
                    Text("Share location with Git IP Guard")
                    Text(!StatusFile.gitIpGuardInstalled ? "Git IP Guard isn't installed. It's a free command-line tool that stops git from reaching your remotes while your IP is in a sanctioned country."
                         : m.settings.privacyMode ? "Sharing is paused in privacy mode." : m.settings.shareStatus ? "Git IP Guard is installed and checks git against this location, with no IP lookup of its own."
                         : "Git IP Guard is installed and looks up your IP itself before git connects.")
                }
                if !StatusFile.gitIpGuardInstalled {
                    Link("Get Git IP Guard", destination: StatusFile.gitIpGuardURL)
                }
            } header: {
                Text("Git IP Guard")
            } footer: {
                Footer("Each check is saved to status.json in Whereabouts' folder, where other tools on this Mac can read it. Nothing leaves your Mac.")
            }
        }
        .formStyle(.grouped)
    }

    private var computerName: some View {
        let current = m.computerName.name ?? m.computerName.host ?? ""
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        return Section {
            LabeledContent {
                Text(current)
            } label: {
                Text("This Mac")
                if let host = m.computerName.host { Text("\(host).local") }
            }
            Toggle(isOn: m.binding(\.warnComputerName)) {
                Text("Warn when it includes your name")
                Text("Show a warning when the computer name includes your account name.")
            }
            LabeledContent("New computer name") {
                TextField("New computer name", text: $newName, prompt: Text("e.g. MacBook Pro"))
                    .labelsHidden().frame(maxWidth: 190)
                Button("Rename…") { Task { await m.renameComputer(trimmed) } }
                    .disabled(trimmed.isEmpty || trimmed == current)
            }
            if let error = m.renameError {
                Label(error, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Tone.error.textColor)
            }
        } header: {
            Text("Computer name")
        } footer: {
            Footer("Devices on the local network can see this name. Renaming changes the Mac's sharing settings and asks for your admin password.")
        }
        .onAppear {
            m.refreshComputerName()
            if newName.isEmpty { newName = ComputerName.suggestion(m.computerName.name, ComputerName.ownerWords) }
        }
    }
}

// MARK: - About

struct AboutSettings: View {
    @Environment(Monitor.self) private var m
    @State private var checking = false
    @State private var failedAt: Date?

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Whereabouts").font(.title2.bold())
                        Text("Version \(appVersion)").foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Monitors your public IP and checks it against your location rules.").foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Updates") {
                LabeledContent {
                    updateActions
                } label: {
                    Text(updateStatus.title)
                    Text(updateStatus.detail)
                }
                Toggle(isOn: m.binding(\.checkUpdates)) {
                    Text("Check for updates automatically")
                    Text("Check GitHub daily and show available updates in the menu bar.")
                }
                if canInstallUpdates {
                    Toggle(isOn: m.binding(\.installUpdates)) {
                        Text("Install updates automatically")
                        Text(m.settings.checkUpdates ? "Restart with the new version after you switch to another app." : "Turn on automatic checks to use automatic installation.")
                    }
                    .disabled(!m.settings.checkUpdates)
                } else {
                    LabeledContent {
                        Link("Open Releases", destination: repoURL.appending(path: "releases"))
                    } label: {
                        Text("Manual installation")
                        Text("Download updates from GitHub for this build.")
                    }
                }
            }

            Section {
                Link("Release Notes for \(appVersion)", destination: repoURL.appending(path: "releases/tag/v\(appVersion)"))
                Link("Report an Issue", destination: repoURL.appending(path: "issues/new"))
                Link("Source Code", destination: repoURL)
            } header: {
                Text("Project and support")
            }

            Section {
                Link("Alibi browser extension", destination: URL(string: "https://github.com/doxigo/alibi")!)
                Link("Git IP Guard for Git connections", destination: StatusFile.gitIpGuardURL)
            } header: {
                Text("Companion tools")
            } footer: {
                let copyright = Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? ""
                Footer("\(copyright). Free software under the GNU General Public License v3.")
            }
        }
        .formStyle(.grouped)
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
        return ("Not checked yet", m.settings.checkUpdates ? "Whereabouts checks once a day." : "Automatic checks are off.")
    }
}

struct SensitiveAppSettings: View {
    @Environment(Monitor.self) private var m
    @State private var draftIP = ""

    var body: some View {
        Form {
            Section("Per-app kill switch") {
                if m.sensitiveApps.team == nil {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Tone.warning.textColor).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("App blocking is unavailable").font(.headline)
                            Text("You can save apps and rules here. Blocking their traffic requires a build with an Apple-authorized network filter.")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Toggle(isOn: Binding(get: { m.sensitiveApps.enabled }, set: { enabled in
                        Task { await m.setSensitiveApps(m.selectedSensitiveApps, enabled: enabled) }
                    })) {
                        Text("Block apps on untrusted connections").font(.headline)
                        Text(filterDetail)
                    }
                    .disabled(m.sensitiveApps.busy || m.sensitiveApps.preflighting || Demo.enabled || (m.selectedSensitiveApps.isEmpty && !m.sensitiveApps.enabled))
                }
                if m.settings.killSwitch {
                    LabeledContent("The Mac-wide kill switch is on.") {
                        Button("Open Protection") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Protection") }
                    }
                }
            }

            ProtectionDashboard {
                let ids = pickApplications()
                guard !ids.isEmpty else { return }
                Task { await m.setSensitiveApps(m.selectedSensitiveApps + ids, enabled: m.sensitiveApps.enabled) }
            }

            Section("Connection rules") {
                LabeledContent {
                    Button("Edit Location Rules…") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Location") }
                } label: {
                    Text("Location rules")
                    Text(m.settings.hasLocationRules ? "Your country, provider and connection profile rules apply here." : "No country, provider or connection profile rule is active.")
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Public IPv4 address (optional)")
                    Text("To restrict these apps to one public IP, enter that address here.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        TextField("Public IPv4 address", text: $draftIP, prompt: Text("e.g. 203.0.113.10"))
                            .labelsHidden().textFieldStyle(FieldStyle(invalid: cleanIP == nil)).font(.body.monospacedDigit())
                            .frame(width: 195).onSubmit(saveIP)
                        if draftIP != m.settings.sensitiveAppIP {
                            Button(cleanIP == "" ? "Remove IP rule" : "Save IP", action: saveIP)
                                .disabled(cleanIP == nil)
                        }
                    }
                    if cleanIP == nil {
                        Label("Enter four numbers from 0 to 255, separated by dots.", systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(Tone.error.textColor)
                    }
                }
                .padding(.vertical, 3)
                if !m.settings.hasLocationRules && m.settings.sensitiveAppIP.isEmpty {
                    Text("Add a location rule or a public IP. With neither set, turning on protection blocks all selected apps.")
                        .font(.callout)
                }
            }

            DisclosureGroup("How app blocking works") {
                Text("Reopen newly added apps to cover existing connections. While protection is on, quitting Whereabouts blocks the selected apps. A split-tunneled app can use a different public IP than the one Whereabouts checks.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { draftIP = m.settings.sensitiveAppIP }
    }

    private var filterDetail: String {
        let filter = m.sensitiveApps
        if !filter.status.isEmpty { return filter.status }
        if filter.busy || filter.enabled { return "Waiting for the network filter…" }
        if m.selectedSensitiveApps.isEmpty { return "Off. Add an app below to turn on protection." }
        return "Off. Turn on to allow selected apps online only when your connection rules pass."
    }

    private var cleanIP: String? { normalizedAppIP(draftIP) }

    private func saveIP() {
        guard let cleanIP else { return }
        draftIP = cleanIP
        if cleanIP != m.settings.sensitiveAppIP { m.update { $0.sensitiveAppIP = cleanIP } }
    }
}
