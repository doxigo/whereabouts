import SwiftUI

/// The apps that only get online while your rule holds, and how that's going.
struct AppProtectionSettings: View {
    @Environment(Monitor.self) private var m
    @State private var draftIP = ""
    @State private var lastCheck: (result: PreflightResult, path: Int, ip: String?)?
    @State private var details = false
    private var filter: SensitiveApps { m.sensitiveApps }
    private var busy: Bool { filter.busy || filter.preflighting || Demo.enabled }

    var body: some View {
        let report = m.preflightReport
        SettingsForm(SettingsPage.apps.rawValue, "The apps you choose only get online while your rule holds. Everything else stays online.") {
            Section {
                if filter.team == nil {
                    Notice("This copy can’t block apps yet", "Blocking needs a copy with a network filter approved by Apple. You can already choose your apps here.")
                } else {
                    Toggle(isOn: Binding(get: { filter.enabled }, set: { on in Task { await m.setSensitiveApps(m.selectedSensitiveApps, enabled: on) } })) {
                        Setting("Protect these apps", status)
                    }
                    .disabled(busy || (m.selectedSensitiveApps.isEmpty && !filter.enabled))
                }
                ForEach(m.selectedSensitiveApps, id: \.self) { appRow($0, report: report) }
                Button("Add Apps…") {
                    let ids = pickApplications()
                    guard !ids.isEmpty else { return }
                    Task { await m.setSensitiveApps(m.selectedSensitiveApps + ids, enabled: filter.enabled) }
                }
                .disabled(busy)
            } footer: {
                if m.settings.killSwitch { Footer("Stop the internet is on under Your Rule, so a slip stops every app, not only these.") }
            }

            Section("When they get online") {
                LabeledContent { Button("Open Your Rule") { m.settingsPage = .rule } } label: {
                    Setting("While your rule holds", m.settings.hasLocationRules ? "Your countries, internet providers and connection profile all count."
                            : m.settings.sensitiveAppIP.isEmpty ? "You have no rule yet, so these apps would always be blocked." : "You have no rule yet, so only the address below counts.")
                }
                LabeledContent {
                    TextField("Public IPv4 address", text: $draftIP, prompt: Text("e.g. 203.0.113.10"))
                        .labelsHidden().textFieldStyle(FieldStyle(invalid: cleanIP == nil)).monospacedDigit()
                        .frame(width: 140).onSubmit(saveIP)
                    if draftIP != m.settings.sensitiveAppIP { Button(cleanIP == "" ? "Remove" : "Save", action: saveIP).disabled(cleanIP == nil) }
                } label: {
                    Text("Only from one address")
                    if cleanIP == nil {
                        Text("Enter four numbers from 0 to 255, with dots between them.").foregroundStyle(Tone.error.textColor)
                    } else {
                        Text("If your VPN always gives you the same one (IPv4).").foregroundStyle(Color.quiet)
                    }
                }
                if filter.team != nil {
                    Toggle(isOn: Binding(get: { filter.requirePreflight }, set: { filter.setRequirePreflight($0) })) {
                        Setting("Only if every check is fine", "Your clock, your network and the leak checks you’ve turned on. Also lets you open the apps from here.")
                    }
                    .disabled(!filter.enabled || busy)
                }
            }

            Section("How it’s going") {
                LabeledContent("Internet stop (firewall)") { badge(m.firewallStatus) }
                LabeledContent("App protection (filter)") { badge(m.filterStatus) }
                if let date = filter.lastAcknowledgement {
                    LabeledContent("Last confirmed by the filter", value: date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                }
                if let error = filter.error { Problem(error) }
                LabeledContent {
                    Button("Check Now") { check(nil) }.disabled(filter.preflighting || Demo.enabled)
                } label: {
                    if filter.preflighting {
                        Setting("Every check", "Checking your connection…")
                    } else if let lastCheck, lastCheck.path == m.pathChanges, lastCheck.ip == m.geo.location?.ip, !lastCheck.result.passed || report.passed {
                        Text("Every check")
                        Text(lastCheck.result.message).foregroundStyle(lastCheck.result.passed ? Color.quiet : Tone.warning.textColor)
                    } else {
                        Setting("Every check", "See if everything would be fine right now.")
                    }
                }
                DisclosureGroup("What each check says", isExpanded: $details) {
                    ForEach(report.signals) { signal in
                        LabeledContent(signal.label) {
                            badge((signal.tone, signal.detail)).help(signal.id == "DNS" ? m.leak.dns.message : signal.detail)
                        }
                    }
                }
            }

            Section {
                DisclosureGroup("Good to know") {
                    Text("Open a newly added app again, so the connections it already has are covered too. Quitting Whereabouts blocks these apps while protection is on. An app with its own proxy or tunnel can appear somewhere else than Whereabouts checks.")
                        .foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { draftIP = m.settings.sensitiveAppIP }
    }

    private var status: String {
        if !filter.status.isEmpty { return filter.status }
        if filter.busy || filter.enabled { return "Waiting for the network filter…" }
        return m.selectedSensitiveApps.isEmpty ? "Add an app first." : "Off. Your list is saved."
    }

    private var cleanIP: String? { normalizedAppIP(draftIP) }

    private func saveIP() {
        guard let cleanIP else { return }
        draftIP = cleanIP
        if cleanIP != m.settings.sensitiveAppIP { m.update { $0.sensitiveAppIP = cleanIP } }
    }

    private func badge(_ value: (Tone, String)) -> some View { StatusBadge(tone: value.0, text: value.1) }

    private func appRow(_ id: String, report: PreflightReport) -> some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let name = url?.deletingPathExtension().lastPathComponent ?? id
        let turnsOff = filter.enabled && m.selectedSensitiveApps.count == 1
        return LabeledContent {
            if filter.enabled && filter.requirePreflight {
                Button("Check and Open") { check(id) }
                    .accessibilityLabel("Check everything and open \(name)")
                    .disabled(!filter.canLaunch(id) || filter.preflighting || Demo.enabled)
            }
            Button(turnsOff ? "Remove and Turn Off" : "Remove") {
                Task { await m.setSensitiveApps(m.selectedSensitiveApps.filter { $0 != id }, enabled: filter.enabled) }
            }
            .disabled(busy)
            .accessibilityLabel(turnsOff ? "Remove \(name) and turn off app protection" : "Remove \(name)")
        } label: {
            HStack {
                if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                    if filter.enabled { Text(appStatus(id, report: report)).font(.callout).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
    }

    private func appStatus(_ id: String, report: PreflightReport) -> String {
        guard filter.apps.contains(id) else { return "Not protected yet" }
        guard filter.receipt?.applied == true, filter.error == nil, filter.receipt?.allowed == false else { return m.filterStatus.1 }
        let reason = report.signals.first { ($0.state == .failed || $0.state == .waiting) && (filter.requirePreflight || $0.id == "Location") }
        return reason.map { "Blocked. \($0.label): \($0.detail)" } ?? "Blocked until your connection is checked again"
    }

    private func check(_ id: String?) {
        details = true
        lastCheck = nil
        let path = m.pathChanges
        Task {
            let result = if let id { await m.launchProtectedApp(id) } else { await m.runPreflight() }
            lastCheck = (result, path, m.geo.location?.ip)
        }
    }
}

extension Monitor {
    var firewallStatus: (Tone, String) {
        if kill.degraded { return (.error, "Not confirmed") }
        if kill.error != nil { return (.error, "Needs attention") }
        if kill.active { return (.warning, kill.held ? "Restricted" : "Blocking") }
        if !settings.killSwitch { return (.neutral, "Off") }
        if kill.needsSetup { return (.warning, "Needs setting up") }
        if pausedUntil != nil || kill.suppressed { return (.warning, "Paused") }
        if geo.kind == .checking { return (.loading, "Checking") }
        return (.neutral, settings.strictProtection ? "Ready, strict" : "Ready")
    }

    var filterStatus: (Tone, String) {
        let filter = sensitiveApps
        if filter.team == nil { return (.neutral, "Not in this copy") }
        if filter.error != nil { return (.error, "Needs attention") }
        if filter.busy { return (.loading, "Setting up") }
        if !filter.enabled { return (.neutral, "Off") }
        guard let receipt = filter.receipt, receipt.applied, receipt.received.duration(to: .now) < .seconds(15) else {
            return (.warning, "Waiting for confirmation")
        }
        if !receipt.allowed { return (.warning, "Blocking") }
        guard receipt.confirms(filter.checkedAt, since: 0) else { return (.warning, "Approval expired") }
        return (.success, "Allowing connections")
    }
}

private extension PreflightSignal {
    /// As Technical details calls it.
    var label: String {
        switch id {
        case "Location": "Where you appear"
        case "ASN": "Network number (ASN)"
        case "Time zone": "This Mac’s clock"
        case "DNS": "Website lookups (DNS)"
        case "IPv6": "Second address (IPv6)"
        case "UDP": "Video calls (UDP)"
        case "Firewall": "Internet stop (firewall)"
        default: id
        }
    }

    var tone: Tone {
        switch state {
        case .passed: .success
        case .failed: .error
        case .waiting: .warning
        case .disabled: .neutral
        }
    }
}
