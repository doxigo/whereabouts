import SwiftUI

struct ConnectionProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var locations: [SiteLocation] = []
    var asns: [Int] = []
    var vpnService: String?
    var trustedIPv4: String?

    var isComplete: Bool { !name.isEmpty && !locations.isEmpty && !asns.isEmpty }
}

func matchingProfile(_ profiles: [ConnectionProfile], ip: String?, vpn: String?) -> ConnectionProfile? {
    let matches = profiles.filter { profile in
        guard profile.isComplete, profile.vpnService != nil || profile.trustedIPv4 != nil else { return false }
        if let service = profile.vpnService {
            guard !service.isEmpty, let vpn, service.caseInsensitiveCompare(vpn) == .orderedSame else { return false }
        }
        if let address = profile.trustedIPv4 {
            guard !address.isEmpty, normalizedAppIP(address) == ip, ip != nil else { return false }
        }
        return true
    }
    return matches.count == 1 ? matches.first : nil
}

func normalizedLocations(_ locations: [SiteLocation]) -> [SiteLocation] {
    var seen = Set<String>()
    return locations.compactMap { location in
        let code = location.countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        let city = location.city?.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = SiteLocation(countryCode: code, country: location.country.isEmpty ? code : location.country,
                                  city: city?.isEmpty == false ? city : nil)
        return seen.insert(result.key).inserted ? result : nil
    }
}

func profileVerdict(_ location: Location, _ profile: ConnectionProfile) -> Verdict {
    guard profile.isComplete else { return Verdict(kind: .unknown, message: "The connection profile \(profile.name) needs a place and a network number.", reason: .profile) }
    let countries = profile.locations.filter { $0.countryCode == location.countryCode }
    if !countries.isEmpty, countries.allSatisfy({ $0.city != nil }), location.city?.isEmpty != false {
        return Verdict(kind: .unknown, message: "The provider did not return a city for profile \(profile.name).", reason: .profile)
    }
    guard locationSatisfies(location, SiteRule(domain: "", locations: profile.locations)) else {
        return Verdict(kind: .violation, message: "\(location.cityPlace) does not match profile \(profile.name).", reason: .profile)
    }
    guard let asn = location.asn else { return Verdict(kind: .unknown, message: "The provider did not return an ASN for profile \(profile.name).", reason: .profile) }
    guard profile.asns.contains(asn) else {
        return Verdict(kind: .violation, message: "AS\(asn) is not allowed by profile \(profile.name).", reason: .profile)
    }
    return Verdict(kind: .safe, message: "Location and AS\(asn) match profile \(profile.name).")
}

func parseASNs(_ text: String) -> [Int]? {
    let parts = text.split { $0 == "," || $0.isWhitespace }
    guard !parts.isEmpty else { return nil }
    var values: [Int] = []
    for part in parts {
        let value = part.uppercased().hasPrefix("AS") ? String(part.dropFirst(2)) : String(part)
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(value), number > 0, number <= Int(UInt32.max) else { return nil }
        values.append(number)
    }
    return Array(Set(values)).sorted()
}

struct ConnectionProfileSettings: View {
    @Environment(Monitor.self) private var m
    @State private var draft: ConnectionProfile?

    var body: some View {
        SettingsForm(SettingsPage.profiles.rawValue, "A place and a network that belong together, such as your work VPN. Both have to be right.") { Section {
            Toggle(isOn: m.binding(\.connectionProfilesEnabled)) { Setting("Use a connection profile", "On top of your countries and providers.") }
            if m.settings.connectionProfilesEnabled {
                Toggle("Pick the right one by itself", isOn: m.binding(\.automaticProfiles))
                if m.settings.automaticProfiles {
                    LabeledContent("In use now", value: m.effectiveSettings.activeProfile?.name ?? "No single match")
                    Text("It goes by the VPN service or public address you enter for each profile. If not exactly one fits, your connection can’t be confirmed.")
                        .font(.callout).foregroundStyle(Color.quiet)
                } else if !m.settings.connectionProfiles.isEmpty {
                    Picker("Profile in use", selection: m.binding(\.activeProfileID)) {
                        Text("Choose a profile").tag(Optional<UUID>.none)
                        ForEach(m.settings.connectionProfiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
                if !m.settings.automaticProfiles && m.settings.activeProfile == nil {
                    Text(m.settings.connectionProfiles.isEmpty ? "Add a profile first. Until then your connection can’t be confirmed." : "Choose one. Until then your connection can’t be confirmed.")
                        .foregroundStyle(Tone.warning.textColor)
                }
            }
            ForEach(m.settings.connectionProfiles) { profile in
                LabeledContent {
                    Button("Edit…") { draft = profile }.accessibilityLabel("Edit \(profile.name)")
                } label: {
                    Setting(profile.name, "In " + SiteRule(domain: "", locations: profile.locations).requirement + ", on " + profile.asns.map { "AS\($0)" }.formatted(.list(type: .or)))
                }
            }
            Button("Add Profile…") { draft = ConnectionProfile() }
        } footer: {
            Footer("Turning this off keeps your profiles.")
        } }
        .sheet(item: $draft) { profile in
            ConnectionProfileEditor(profile: profile) { saved in
                m.update { settings in
                    if let index = settings.connectionProfiles.firstIndex(where: { $0.id == saved.id }) {
                        settings.connectionProfiles[index] = saved
                    } else { settings.connectionProfiles.append(saved) }
                    if settings.activeProfileID == nil { settings.activeProfileID = saved.id }
                }
            }.environment(m)
        }
    }
}

private struct ConnectionProfileEditor: View {
    @Environment(Monitor.self) private var m
    @Environment(\.dismiss) private var dismiss
    @State var profile: ConnectionProfile
    let onSave: (ConnectionProfile) -> Void
    @State private var pending = PendingSiteLocation()
    @State private var asns = ""
    @State private var service = ""
    @State private var trusted = ""

    private var locations: [SiteLocation] { normalizedLocations(pending.appending(to: profile.locations)) }
    private var valid: Bool {
        !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !locations.isEmpty && parseASNs(asns) != nil && normalizedAppIP(trusted) != nil
    }
    private var isNew: Bool { !m.settings.connectionProfiles.contains { $0.id == profile.id } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    LabeledContent("Name") {
                        TextField("Name", text: $profile.name, prompt: Text("e.g. Work VPN")).labelsHidden().textFieldStyle(.field).frame(width: 240)
                    }
                    if let location = m.geo.location, let code = location.countryCode, let asn = location.asn {
                        LabeledContent {
                            Button("Fill In") {
                                profile.locations = [SiteLocation(countryCode: code, country: location.country ?? code, city: location.city)]
                                pending = PendingSiteLocation()
                                asns = "AS\(asn)"
                            }
                        } label: { Setting("Use the connection you have now", "Replaces the place and the network number below.") }
                    }
                } header: {
                    SheetTitle(isNew ? "New connection profile" : "Connection profile")
                }
                Section {
                    if !profile.locations.isEmpty { Chips(items: profile.locations.map { ($0.key, $0.label) }) { key in profile.locations.removeAll { $0.key == key } } }
                    HStack {
                        CountryPicker(title: pending.country.map { Countries.name($0) ?? $0 } ?? "Choose Country…") { pending.country = $0 }
                        TextField("City", text: $pending.city, prompt: Text("City (optional)")).labelsHidden().textFieldStyle(.field)
                        Button("Add") { pending.add(to: &profile.locations) }.disabled(pending.country == nil)
                    }
                    LabeledContent {
                        TextField("Network numbers", text: $asns, prompt: Text("e.g. AS64500, AS64501"))
                            .labelsHidden().textFieldStyle(FieldStyle(invalid: !asns.isEmpty && parseASNs(asns) == nil)).frame(width: 240)
                    } label: {
                        Text("Network numbers")
                        if !asns.isEmpty && parseASNs(asns) == nil {
                            Text("Enter numbers like AS64500, with commas between them.").foregroundStyle(Tone.error.textColor)
                        } else {
                            Text("Of your VPN or provider (ASN).").foregroundStyle(Color.quiet)
                        }
                    }
                } header: {
                    Text("What has to be right")
                }
                Section("Recognize it by (optional)") {
                    LabeledContent {
                        TextField("VPN service", text: $service, prompt: Text("e.g. WireGuard")).labelsHidden().textFieldStyle(.field).frame(width: 240)
                    } label: { Setting("VPN service", "Its name in System Settings › VPN.") }
                    LabeledContent {
                        TextField("Public IPv4 address", text: $trusted, prompt: Text("e.g. 203.0.113.10"))
                            .labelsHidden().textFieldStyle(FieldStyle(invalid: normalizedAppIP(trusted) == nil)).monospacedDigit().frame(width: 240)
                    } label: {
                        Text("Public address")
                        if normalizedAppIP(trusted) == nil {
                            Text("Enter four numbers from 0 to 255, with dots between them.").foregroundStyle(Tone.error.textColor)
                        } else {
                            Text("If it’s always the same one (IPv4).").foregroundStyle(Color.quiet)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                if !isNew {
                    Button("Remove Profile", role: .destructive) {
                        m.update { $0.connectionProfiles.removeAll { $0.id == profile.id } }
                        dismiss()
                    }
                } else if !valid {
                    Text("Enter a name, a country and a network number.").foregroundStyle(Color.quiet)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add Profile" : "Save") {
                    profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.locations = locations
                    profile.asns = parseASNs(asns) ?? []
                    let name = service.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.vpnService = name.isEmpty ? nil : name
                    let address = normalizedAppIP(trusted)
                    profile.trustedIPv4 = address == "" ? nil : address
                    onSave(profile)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(.home)
                .disabled(!valid)
            }
            .padding()
        }
        .frame(width: 540, height: 590)
        .onAppear {
            asns = profile.asns.map { "AS\($0)" }.joined(separator: ", ")
            trusted = profile.trustedIPv4 ?? ""
            service = profile.vpnService ?? ""
        }
    }
}
