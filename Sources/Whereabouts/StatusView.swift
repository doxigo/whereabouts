import SwiftUI

struct StatusView: View {
    @Environment(Monitor.self) private var m
    @State private var copiedIP: String?

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                connectionSummary
                killSwitchBanners
                ProtectionDashboard()
                warnings
                let watching = m.settings.browserWatch && m.site.state != .disabled
                let siteNeedsAttention = [.mismatch, .blocked, .unsupported].contains(m.site.state)
                if watching && siteNeedsAttention { activeSite }
                connectionDetails
                if watching && !siteNeedsAttention { activeSite }
                if m.leak.ipv6.state != .off || m.leak.udp.state != .off || m.leak.dns.state != .off { leakChecks }
                if !m.reach.isEmpty { reachability }
                RecentActivity()
            }
            .formStyle(.grouped)
            .task {
                await Task.yield()
                scroll.scrollTo("connection-summary", anchor: .top)
            }
        }
        .toolbar {
            ToolbarItem {
                Button { Task { await m.checkAll() } } label: {
                    if m.isCheckingAll {
                        ProgressView().controlSize(.small).accessibilityLabel("Checking connection")
                    } else {
                        Label("Check Now", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(m.isCheckingAll)
                .help("Check now")
            }
            ToolbarItem {
                Button { (NSApp.delegate as? AppDelegate)?.openSettings() } label: { Label("Settings", systemImage: "gearshape") }
                    .help("Settings")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            m.showPublicIP = false
        }
    }

    @ViewBuilder private var killSwitchBanners: some View {
        if m.kill.degraded {
            Section {
                Banner(color: .red, icon: "exclamationmark.shield.fill",
                       text: "Firewall unverified. Internet traffic may still be getting through.") {
                    if m.kill.active {
                        Button("Unblock Network") { Task { await m.restoreConnection() } }
                    }
                }
            }
        } else if m.kill.active {
            // The location and site rows already show their violation messages.
            let reason = m.kill.reason.flatMap { $0 == m.geo.message || $0 == m.site.message ? nil : $0 }
            Section {
                Banner(color: .red, icon: "xmark.shield.fill",
                       text: [reason, m.kill.held ? "Traffic is restricted until your connection is verified." : "The Mac-wide kill switch is blocking internet traffic. Your local network is still available."]
                           .compactMap { $0 }.joined(separator: " ")) {
                    Button("Unblock Network") { Task { await m.restoreConnection() } }
                }
            }
        }
        if let error = m.kill.error {
            Section { Banner(color: .red, icon: "exclamationmark.octagon.fill", text: error) }
        }
        if let until = m.pausedUntil {
            Section {
                Banner(color: .orange, icon: "pause.circle.fill",
                       text: "Paused until \(until.formatted(date: .omitted, time: .shortened)). Alerts and automatic blocking will resume then.") {
                    Button("Resume") { m.resume() }
                }
            }
        }
        if let at = m.kill.reblockAt, !m.kill.active, m.settings.killSwitch {
            Section {
                Banner(color: .orange, icon: "shield.slash",
                       text: "You unblocked the network. Reconnect your VPN: if your location still isn't allowed at \(at.formatted(date: .omitted, time: .shortened)), the kill switch blocks again.") {
                    Button("Re-arm") { m.rearmKillSwitch() }
                }
            }
        }
    }

    private var connectionSummary: some View {
        let loc = m.geo.location
        let place = [loc?.city, loc?.country ?? Countries.name(loc?.countryCode) ?? loc?.countryCode]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        let verdict = m.connectionBadge
        return Section {
            HStack(alignment: .center, spacing: 12) {
                if let code = loc?.countryCode {
                    Text(Countries.flag(code)).font(.system(size: 33)).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(place.isEmpty ? "Connection status" : place)
                        .font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    StatusBadge(tone: verdict.tone, text: verdict.label)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .id("connection-summary")
            if let ip = loc?.ip {
                LabeledContent {
                    if m.showPublicIP { Text(ip).monospacedDigit().textSelection(.enabled) }
                    Button(m.showPublicIP ? "Hide" : "Show") { m.showPublicIP.toggle() }
                        .accessibilityLabel(m.showPublicIP ? "Hide public IP address" : "Show public IP address")
                    Button(copiedIP == ip ? "Copied" : "Copy") {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        if pasteboard.setString(ip, forType: .string) { copiedIP = ip }
                    }
                    .accessibilityLabel("Copy public IP address")
                    .task(id: copiedIP) {
                        guard copiedIP != nil else { return }
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        copiedIP = nil
                    }
                } label: { Text("Public IP") }
            }
            if m.geo.kind != .safe || m.settings.activeProfile != nil {
                Text(m.geo.message).font(.callout)
            }
            if m.geo.kind == .safe && !m.settings.hasLocationRules {
                Button("Set Up Location Rules…") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Location") }
            }
            if m.geo.confirmed == false {
                Label("Waiting for independent confirmation.", systemImage: "clock")
                    .foregroundStyle(Tone.warning.textColor)
            }
        } footer: {
            if let checked = m.geo.checkedAt, m.geo.kind != .checking {
                TimelineView(.periodic(from: .now, by: 15)) { _ in
                    Text("Last location check \(checked.formatted(.relative(presentation: .named)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var warnings: some View {
        let issues = m.connectionIssues
        let consistency = m.consistency
        if !issues.isEmpty || !consistency.isEmpty {
            Section("Needs attention") {
                ForEach(issues, id: \.self) { issue in
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.warning.textColor)
                }
                ForEach(consistency, id: \.kind) { warning in
                    LabeledContent {
                        if let tab = warning.kind.settingsTab {
                            Button("Open \(tab)") { (NSApp.delegate as? AppDelegate)?.showSettingsTab(tab) }
                        } else if let url = warning.kind.systemPane {
                            Button("Open Date & Time") { NSWorkspace.shared.open(url) }
                        }
                    } label: {
                        Text(warning.title)
                        Text(warning.detail)
                    }
                }
            }
        }
    }

    private var activeSite: some View {
        Section("Browser monitoring") {
            if m.site.state == .idle {
                HStack {
                    Text(m.site.message).foregroundStyle(.secondary)
                    Spacer()
                    Button("Site Rules…") { (NSApp.delegate as? AppDelegate)?.showSettingsTab("Sites") }
                }
            } else {
                LabeledContent {
                    StatusBadge(tone: m.site.state.tone, text: m.site.state.label)
                } label: {
                    Text(m.site.host ?? m.site.browser ?? "Active tab")
                    if m.site.host != nil, let browser = m.site.browser { Text(browser) }
                }
                if m.site.state != .match || m.site.rule == nil {
                    Text(m.site.message).foregroundStyle(m.site.state == .mismatch ? Tone.error.textColor : .secondary)
                }
                if let rule = m.site.rule {
                    LabeledContent(rule.domain == m.site.host ? "Allowed locations" : "Rule for \(rule.domain)") {
                        RuleLocations(rule: rule)
                    }
                }
            }
        }
    }

    private var connectionDetails: some View {
        let loc = m.geo.location
        let detection = loc?.isVpn.map { $0 ? "Detected" : "Not detected" } ?? "Unknown"
        return Section("Network connection") {
            LabeledContent("Internet provider", value: loc?.isp ?? "Unknown")
            LabeledContent("VPN or proxy", value: m.geo.vpnName ?? detection)
            DisclosureGroup("Network details") {
                if m.geo.vpnName != nil {
                    LabeledContent("IP provider's VPN detection", value: detection)
                }
                LabeledContent("Network number (ASN)", value: loc?.asn.map { "AS\($0)" } ?? "Unknown")
                LabeledContent("IP time zone", value: loc?.timeZone.map(zoneName) ?? "Unknown")
                LabeledContent("Mac time zone", value: zoneName(m.systemTimeZone))
            }
        }
        .textSelection(.enabled)
    }

    private var leakChecks: some View {
        Section("Leak checks") {
            ForEach([("IPv6 exit", m.leak.ipv6), ("UDP exit", m.leak.udp)].filter { $0.1.state != .off }, id: \.0) { title, check in
                leakRow(title, tone: check.state.tone, label: check.label, message: check.message, isLeak: check.state == .leak,
                        details: check.ip.map { [[$0, check.isp].compactMap { $0 }.joined(separator: " · ")] } ?? [])
            }
            if m.leak.dns.state != .off {
                leakRow("DNS resolvers", tone: m.leak.dns.state.tone, label: m.leak.dns.label,
                        message: m.leak.dns.message, isLeak: m.leak.dns.state == .leak,
                        details: m.leak.dns.resolvers.map {
                            [$0.address, $0.iface, $0.country ?? (isLoopbackAddress($0.address) ? "this Mac" : $0.isPrivate && !isTunnelInterface($0.iface) ? "local network" : nil)].compactMap { $0 }.joined(separator: " · ")
                        })
            }
        }.id(m.geo.location?.ip)
    }

    private func leakRow(_ title: String, tone: Tone, label: String, message: String, isLeak: Bool, details: [String]) -> some View {
        DisclosureGroup {
            Text(message).font(.callout).foregroundStyle(isLeak ? Tone.error.textColor : .secondary)
            ForEach(details, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
        } label: {
            HStack {
                Text(title)
                Spacer()
                StatusBadge(tone: tone, text: label)
            }
        }
    }

    /// Results only; the domains are managed in Settings › Sites.
    private var reachability: some View {
        Section("Reachability") {
            ForEach(m.reach) { result in
                HStack {
                    StatusBadge(tone: result.status.tone, text: result.host)
                    Spacer()
                    Text(result.status == .reachable ? result.latencyMs.map { "Reachable · \($0) ms" } ?? "Reachable" : result.status == .blocked ? "Blocked" : "Checking…")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }

}

// MARK: - Labels & tones

extension Monitor {
    var connectionBadge: (tone: Tone, label: String) {
        if kill.degraded { return (.error, "Firewall unverified") }
        switch statusMark(geo: geo.kind, site: site.state, blocked: kill.active, leaking: leaking) {
        case .blocked: return kill.held ? (.warning, "Network restricted") : (.error, "Internet blocked")
        case .refused: return (.error, geo.kind == .violation ? "Location rule violated" : "Website location mismatch")
        case .leak: return (.error, "Leak detected")
        case .admitted: return settings.hasLocationRules ? (.success, "Location allowed") : (.neutral, "No location rules")
        case .offline, .unknown, .checking: return geoBadge
        }
    }

    /// The verdict's badge. "Allowed" with no rule at all would read as protection, so it says so instead.
    var geoBadge: (tone: Tone, label: String) {
        geo.kind == .safe && !settings.hasLocationRules ? (.neutral, "No rules") : (geo.kind.tone, geo.kind.label)
    }
}

extension GeoKind {
    var tone: Tone {
        switch self {
        case .safe: .success
        case .violation: .error
        case .unknown: .warning
        case .offline: .neutral
        case .checking: .loading
        }
    }
}

extension SiteState {
    var tone: Tone {
        switch self {
        case .match: .success
        case .mismatch: .error
        case .noLocation: .loading
        case .blocked, .unsupported: .warning
        case .disabled, .idle: .neutral
        }
    }

    var label: String {
        switch self {
        case .disabled: "Off"
        case .idle: "Watching"
        case .match: "Location OK"
        case .mismatch: "Wrong location"
        case .noLocation: "Checking…"
        case .unsupported: "Can't read tab"
        case .blocked: "Permission needed"
        }
    }
}

extension ExitState {
    var tone: Tone {
        switch self {
        case .leak: .error
        case .ok, .none: .success
        case .checking: .loading
        case .unknown, .differs: .warning
        case .off: .neutral
        }
    }

    var label: String {
        switch self {
        case .off: "Off"
        case .checking: "Checking…"
        case .none: "Not in use"
        case .ok: "No leak"
        case .differs: "Other address"
        case .leak: "Leak"
        case .unknown: "Unknown"
        }
    }
}

extension DnsState {
    var tone: Tone {
        switch self {
        case .leak: .error
        case .ok: .success
        case .checking: .loading
        case .unknown: .warning
        case .off, .inconclusive: .neutral
        }
    }

    var label: String {
        switch self {
        case .off: "Off"
        case .checking: "Checking…"
        case .ok: "No leak"
        case .leak: "Leak"
        case .inconclusive: "Inconclusive"
        case .unknown: "Unknown"
        }
    }
}

extension ReachKind {
    var tone: Tone {
        switch self {
        case .reachable: .success
        case .blocked: .error
        case .checking: .loading
        }
    }
}

extension HistoryStatus {
    var tone: Tone {
        switch self {
        case .safe: .success
        case .violation: .error
        case .unknown: .warning
        }
    }

    var label: String {
        switch self {
        case .safe: "Allowed"
        case .violation: "Not allowed"
        case .unknown: "Unknown"
        }
    }
}
