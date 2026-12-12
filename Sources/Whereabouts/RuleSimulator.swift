import SwiftUI

enum SimulatedLookup: String, CaseIterable {
    case location = "Location found"
    case failure = "Lookup failed"
    case offline = "Offline"
}

struct SimulatedConnection {
    var lookup = SimulatedLookup.location
    var country: String?
    var city = ""
    var asn = ""
    var isp = ""
    var ip = "192.0.2.1"
    var vpn = ""
    var site = ""
    var confirmed = true

    private func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    var inputError: String? {
        guard lookup == .location else { return nil }
        guard country != nil else { return "Choose a country." }
        guard let ip = normalizedAppIP(ip), !ip.isEmpty else { return "Enter a valid IPv4 address." }
        if let asn = trimmed(asn), parseASNs(asn)?.count != 1 { return "Enter one valid network number." }
        return nil
    }

    func simulate(settings: AppSettings) -> SimulatedVerdict? {
        guard inputError == nil else { return nil }
        var rules = settings
        let geo: GeoStatus
        if lookup == .location {
            let location = Location(ip: normalizedAppIP(ip), country: Countries.name(country), countryCode: country,
                                    city: trimmed(city), isp: trimmed(isp), asn: parseASNs(asn)?.first)
            if rules.connectionProfilesEnabled && rules.automaticProfiles {
                rules.activeProfileID = matchingProfile(rules.connectionProfiles, ip: location.ip, vpn: trimmed(vpn))?.id
            }
            let verdict = evaluateLocation(location, rules)
            let confirmation = verdict.kind == .violation && rules.confirmViolations ? confirmed : nil
            geo = GeoStatus(kind: verdict.kind, location: location, message: verdict.message, confirmed: confirmation)
        } else {
            geo = lookup == .offline ? GeoStatus(kind: .offline, message: "No internet connection.")
                : GeoStatus(kind: .unknown, message: "No location provider answered.")
        }
        let siteStatus = simulateSite(rules, geo: geo)
        let action = ProtectionState.action(settings: rules, geo: geo, site: siteStatus, kill: KillSwitchStatus(), paused: false)
        return SimulatedVerdict(geo: geo, site: siteStatus, action: action,
                                permitsApps: permitsSensitiveApps(geo.kind, location: geo.location, settings: rules),
                                profile: geo.location == nil ? nil : rules.activeProfile?.name)
    }

    private func simulateSite(_ settings: AppSettings, geo: GeoStatus) -> SiteWatchStatus {
        guard settings.browserWatch else { return SiteWatchStatus() }
        guard let host = normalizeDomain(site), let rule = matchRule(host, settings.siteRules) else {
            return SiteWatchStatus(state: .idle, message: "No matching rule")
        }
        guard let location = geo.location, canEvaluateSite(location, rule: rule) else {
            return SiteWatchStatus(state: .noLocation, host: host, rule: rule, message: "Location incomplete")
        }
        let matches = locationSatisfies(location, rule)
        return SiteWatchStatus(state: matches ? .match : .mismatch, host: host, rule: rule,
                               message: matches ? "Matches \(rule.domain)" : "\(rule.domain) requires \(rule.requirement).")
    }
}

struct SimulatedVerdict {
    let geo: GeoStatus
    let site: SiteWatchStatus
    let action: ProtectionAction
    let permitsApps: Bool
    let profile: String?
}

struct RuleSimulatorButton: View {
    @State private var showing = false

    var body: some View {
        Section {
            LabeledContent {
                Button("Simulate Rules...") { showing = true }
            } label: {
                Text("Rule simulator")
                Text("Preview a different connection without changing your network or settings.")
            }
        }
        .sheet(isPresented: $showing) { RuleSimulator() }
    }
}

private struct RuleSimulator: View {
    @Environment(Monitor.self) private var monitor
    @Environment(\.dismiss) private var dismiss
    @State private var draft = SimulatedConnection()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Rule simulator").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            Form {
                Section("Hypothetical connection") {
                    Picker("Lookup", selection: $draft.lookup) {
                        ForEach(SimulatedLookup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if draft.lookup == .location {
                        inputs
                    }
                }
                if let error = draft.inputError {
                    Text(error).foregroundStyle(.secondary)
                } else if let result = draft.simulate(settings: monitor.settings) {
                    outcome(result)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 540, height: 610)
    }

    @ViewBuilder private var inputs: some View {
        LabeledContent("Country") {
            CountryPicker(title: Countries.name(draft.country) ?? "Choose a country...") { draft.country = $0 }
        }
        field("City", $draft.city, "Optional")
        field("Public IPv4", $draft.ip, "192.0.2.1")
        field("Network number", $draft.asn, "AS64500")
        field("Internet provider", $draft.isp, "Optional")
        field("VPN service", $draft.vpn, "Leave blank for no VPN")
        field("Website", $draft.site, "example.com")
        if monitor.settings.confirmViolations {
            Toggle("Assume location violations are confirmed", isOn: $draft.confirmed)
        }
    }

    private func field(_ label: String, _ value: Binding<String>, _ prompt: String) -> some View {
        LabeledContent(label) {
            TextField(label, text: value, prompt: Text(prompt)).labelsHidden().textFieldStyle(.field).frame(width: 258)
        }
    }

    private func outcome(_ result: SimulatedVerdict) -> some View {
        Section {
            LabeledContent("Location") {
                StatusBadge(tone: result.geo.kind.tone, text: result.geo.kind.label)
            }
            Text(result.geo.message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if monitor.settings.connectionProfilesEnabled {
                LabeledContent("Profile", value: result.profile ?? "None")
            }
            if !draft.site.isEmpty && draft.lookup == .location {
                LabeledContent("Website", value: result.site.message)
            }
            LabeledContent("Mac firewall") {
                switch result.action {
                case .block: StatusBadge(tone: .error, text: "Block internet")
                case .verify: StatusBadge(tone: .warning, text: "Restrict for verification")
                case .none, .releaseHold:
                    Text(!monitor.settings.killSwitch ? "Off" : result.geo.confirmed == false ? "Await confirmation" : "No new block")
                }
            }
            LabeledContent("App connection rules", value: result.permitsApps ? "Pass" : "Do not pass")
        } header: {
            Text("Predicted result")
        } footer: {
            Footer("Assumes a new connection without a pause or existing block. App rules cover location and the IPv4 pin. Filter availability and preflight checks are separate.")
        }
    }
}
