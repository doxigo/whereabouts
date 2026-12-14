import SwiftUI

struct ProtectionDashboard: View {
    @Environment(Monitor.self) private var monitor
    @State private var lastCheck: (result: PreflightResult, path: Int, ip: String?)?
    @State private var details = false
    private var filter: SensitiveApps { monitor.sensitiveApps }
    let addApps: (() -> Void)?

    init(addApps: (() -> Void)? = nil) { self.addApps = addApps }

    var body: some View {
        let report = monitor.preflightReport
        Section("Protection") {
            LabeledContent("Mac firewall") { badge(firewallStatus) }
            LabeledContent("App filter") { badge(filterStatus) }
            if let date = filter.lastAcknowledgement {
                LabeledContent("Last filter confirmation") {
                    Text(date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                }
            }
            if let error = filter.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.error.textColor)
            }
            DisclosureGroup(isExpanded: $details) {
                ForEach(report.signals) { signal in
                    LabeledContent(signal.id) {
                        StatusBadge(tone: signal.tone, text: signal.detail)
                            .help(signal.id == "DNS" ? monitor.leak.dns.message : signal.detail)
                    }
                }
            } label: {
                Text("Preflight checks")
            }
            LabeledContent {
                Button("Run Preflight") { check(nil) }
                    .disabled(filter.preflighting || Demo.enabled)
            } label: {
                if filter.preflighting {
                    StatusBadge(tone: .loading, text: "Checking the connection...")
                } else if let lastCheck, lastCheck.path == monitor.pathChanges, lastCheck.ip == monitor.geo.location?.ip,
                          !lastCheck.result.passed || report.passed {
                    let result = lastCheck.result
                    Label(result.message, systemImage: result.passed ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(result.passed ? Color.secondary : Tone.warning.textColor)
                } else {
                    Text("Test the connection now").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        TemporaryFirefoxControls()
        if addApps != nil || !monitor.selectedSensitiveApps.isEmpty {
            Section {
                if filter.team != nil {
                    Toggle(isOn: Binding(get: { filter.requirePreflight }, set: { filter.setRequirePreflight($0) })) {
                        Text("Require continuous preflight")
                        Text("Block all selected apps unless location rules pass, the ASN is known, time zones match and enabled leak checks are clear.")
                    }
                    .disabled(!filter.enabled || filter.busy || filter.preflighting || Demo.enabled)
                }
                ForEach(monitor.selectedSensitiveApps, id: \.self) { id in
                    appRow(id, report: report)
                }
                if let addApps {
                    HStack {
                        Button("Add Apps...", systemImage: "plus") { addApps() }
                            .disabled(filter.busy || filter.preflighting || Demo.enabled)
                        if monitor.selectedSensitiveApps.isEmpty {
                            Text("Choose the apps you want to protect.").foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Selected apps")
            } footer: {
                if filter.team == nil {
                    Footer("Protected launch requires a build with an Apple-authorized network filter.")
                } else {
                    Footer(filter.requirePreflight && filter.enabled
                           ? "Protected launch runs new checks and waits for the filter. Quit running apps before opening them here. The checks use this Mac's route. An app using its own proxy or tunnel can have a different exit."
                           : "For protected launch, enable app blocking and continuous preflight in Apps settings. Preflight alone checks the connection once.")
                }
            }
        }
    }

    private func badge(_ value: (Tone, String)) -> some View {
        StatusBadge(tone: value.0, text: value.1)
    }

    private var firewallStatus: (Tone, String) {
        let kill = monitor.kill
        if kill.degraded { return (.error, "Firewall unverified") }
        if kill.error != nil { return (.error, "Needs attention") }
        if kill.active { return (.warning, kill.held ? "Restricted" : "Blocking") }
        if !monitor.settings.killSwitch { return (.neutral, "Off") }
        if kill.needsSetup { return (.warning, "Setup required") }
        if monitor.pausedUntil != nil || kill.suppressed { return (.warning, "Paused") }
        if monitor.geo.kind == .checking { return (.loading, "Checking") }
        return (.neutral, monitor.settings.strictProtection ? "Strict mode armed" : "Armed")
    }

    private var filterStatus: (Tone, String) {
        if filter.team == nil { return (.neutral, "Unavailable in this build") }
        if filter.error != nil { return (.error, "Needs attention") }
        if filter.busy { return (.loading, "Configuring") }
        if !filter.enabled { return (.neutral, "Off") }
        guard let receipt = filter.receipt, receipt.applied, receipt.received.duration(to: .now) < .seconds(15) else {
            return (.warning, "Waiting for confirmation")
        }
        if !receipt.allowed { return (.warning, "Blocking") }
        guard receipt.confirms(filter.checkedAt, since: 0) else { return (.warning, "Approval expired") }
        return (.success, "Allowing connections")
    }

    private func appRow(_ id: String, report: PreflightReport) -> some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        let name = url?.deletingPathExtension().lastPathComponent ?? id
        let turnsOff = filter.enabled && monitor.selectedSensitiveApps.count == 1
        return HStack {
            if let url, addApps != nil {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                    .frame(width: 24, height: 24).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).fontWeight(.medium)
                Text(appDetail(id, report: report)).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if filter.enabled && filter.requirePreflight {
                Button("Protected Launch") { check(id) }
                    .accessibilityLabel("Launch \(name) with protection")
                    .disabled(!filter.canLaunch(id) || filter.preflighting || Demo.enabled)
            }
            if addApps != nil {
                Button(turnsOff ? "Remove and Turn Off" : "Remove") {
                    Task { await monitor.setSensitiveApps(monitor.selectedSensitiveApps.filter { $0 != id }, enabled: filter.enabled) }
                }
                .disabled(filter.busy || filter.preflighting || Demo.enabled)
                .accessibilityLabel(turnsOff ? "Remove \(name) and turn off app protection" : "Remove \(name)")
            }
        }
    }

    private func appDetail(_ id: String, report: PreflightReport) -> String {
        guard filter.enabled, filter.apps.contains(id) else { return "Saved only. App blocking is off." }
        guard filter.receipt?.applied == true, filter.error == nil else { return filterStatus.1 }
        if filter.receipt?.allowed == false {
            if let reason = report.signals.first(where: { signal in
                (signal.state == .failed || signal.state == .waiting) && (filter.requirePreflight || signal.id == "Location")
            }) {
                return "Blocked. \(reason.id) · \(reason.detail)"
            }
            return "Blocked. Waiting for fresh network approval."
        }
        return filterStatus.1
    }

    private func check(_ id: String?) {
        details = true
        lastCheck = nil
        let path = monitor.pathChanges
        Task {
            let result = if let id { await monitor.launchProtectedApp(id) } else { await monitor.runPreflight() }
            lastCheck = (result, path, monitor.geo.location?.ip)
        }
    }
}

private extension PreflightSignal {
    var tone: Tone {
        switch state {
        case .passed: .success
        case .failed: .error
        case .waiting: .warning
        case .disabled: .neutral
        }
    }
}
