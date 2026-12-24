import SwiftUI

/// What the everyday words stand for, as a row of the main window: your address and each check's result.
struct TechnicalDetails: View {
    @Environment(Monitor.self) private var m
    @State private var copied = false

    var body: some View {
        let loc = m.geo.location, leak = m.leak, filter = m.sensitiveApps
        VStack(alignment: .leading, spacing: 0) {
            if let loc {
                if let ip = loc.ip { address(ip) }
                let network = [loc.isp, loc.asn.map { "AS\($0)" }].compactMap { $0 }
                if !network.isEmpty { Text(network.joined(separator: " · ")).foregroundStyle(Color.quiet).padding(.top, 3) }
                Spacer().frame(height: 14)
                fact("VPN", m.geo.vpnName.map { isTunnelInterface($0) ? "Connected, name unknown (\($0))" : $0 } ?? "None found on this Mac",
                     m.geo.vpnName == nil ? loc.isVpn.map { $0 ? "The lookup sees one, maybe on your router" : nil } ?? "One on your router can’t be seen from here"
                         : loc.isVpn.map { $0 ? "Websites can recognize it" : "Not recognized by the lookup" })
            }
            zone(loc?.timeZone)
            if let profile = m.effectiveSettings.activeProfile { fact("Profile", profile.name) }

            if leak.ipv6.state != .off || leak.udp.state != .off || leak.dns.state != .off { heading("Leak checks") }
            check("Second address (IPv6)", leak.ipv6.state.verdict, leak.ipv6.state.label, leak.ipv6.message, [found(leak.ipv6)])
            check("Video calls (UDP)", leak.udp.state.verdict, leak.udp.state.label, leak.udp.message, [found(leak.udp)])
            check("Website lookups (DNS)", leak.dns.state.verdict, leak.dns.state.label, leak.dns.message, leak.dns.resolvers.map {
                [$0.address, $0.iface, $0.country ?? (isLoopbackAddress($0.address) ? "this Mac" : $0.isPrivate && !isTunnelInterface($0.iface) ? "local network" : nil)]
                    .compactMap { $0 }.joined(separator: " · ")
            })

            if m.settings.killSwitch || filter.enabled || filter.error != nil {
                heading("Protection")
                if m.settings.killSwitch { result("Internet stop (firewall)", m.firewallStatus.1) }
                if filter.enabled || filter.error != nil { result("App protection (filter)", m.filterStatus.1) }
                if let error = filter.error { Text(error).font(.system(size: 12)).foregroundStyle(Tone.error.textColor) }
            }
            if !m.reach.isEmpty { heading("Websites you test") }
            ForEach(m.reach) { site in
                result(site.host, site.status == .reachable ? site.latencyMs.map { "\($0) ms" } ?? "Answers" : site.status == .blocked ? "Didn’t answer" : "Checking…")
            }
        }
        .font(.system(size: 13))
        .textSelection(.enabled)
    }

    /// What people open this for, so it's the one large thing in here.
    private func address(_ ip: String) -> some View {
        HStack(spacing: 8) {
            Text(ip).font(.system(size: 17, weight: .semibold)).monospacedDigit().lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(ip, forType: .string)
            }
            .accessibilityLabel("Copy public IP address")
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
        .controlSize(.small).padding(.top, 4)
    }

    @ViewBuilder private func zone(_ exit: String?) -> some View {
        let mac = zoneName(m.systemTimeZone)
        if let exit, exit != m.systemTimeZone { fact("Time zone", zoneName(exit), "This Mac: \(mac)") }
        else { fact("Time zone", mac, exit == nil ? "This Mac" : "Same as this Mac") }
    }

    private func heading(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Hairline()
            Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 18).padding(.bottom, 8)
    }

    /// What it is, and right next to it what it says.
    private func fact(_ title: String, _ value: String, _ more: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(Color.quiet).frame(width: 74, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(value)
                if let more { Text(more).font(.system(size: 12)).foregroundStyle(Color.quiet) }
            }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    /// Lined up with the checks' results.
    private func result(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).foregroundStyle(Color.quiet).monospacedDigit()
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func found(_ check: ExitCheck) -> String? {
        check.ip.map { [$0, check.isp].compactMap { $0 }.joined(separator: " · ") }
    }

    @ViewBuilder private func check(_ title: String, _ verdict: Clue.Verdict, _ value: String, _ message: String, _ found: [String?]) -> some View {
        if verdict != .off {
            CheckLine(verdict: verdict, title: title, value: value, notes: ([message] + found.compactMap { $0 }).filter { !$0.isEmpty })
        }
    }
}

/// One check in one line. What it found opens below it, by itself if something's wrong.
private struct CheckLine: View {
    let verdict: Clue.Verdict
    let title, value: String
    let notes: [String]
    @State private var pressed: Bool?

    var body: some View {
        let open = pressed ?? (verdict == .differs)
        VStack(alignment: .leading, spacing: 0) {
            Button { pressed = !open } label: {
                HStack(spacing: 10) {
                    VerdictSign(verdict: verdict).frame(width: 16)
                    Text(title).frame(maxWidth: .infinity, alignment: .leading)
                    Text(value).foregroundStyle(verdict == .differs ? Color.warn : .quiet)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.quiet)
                        .rotationEffect(.degrees(open ? 180 : 0)).frame(width: 12).accessibilityHidden(true)
                }
                .frame(minHeight: 38).contentShape(Rectangle())
            }
            .buttonStyle(RowStyle())
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                VStack(alignment: .leading, spacing: 6) { ForEach(notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) } }
                    .font(.system(size: 12)).lineSpacing(2).foregroundStyle(Color.quiet)
                    .padding(.leading, 26).padding(.trailing, 18).padding(.top, 2).padding(.bottom, 14)
            }
        }
    }
}

// MARK: - Labels & tones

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

extension ExitState {
    var label: String {
        switch self {
        case .off: "Off"
        case .checking: "Checking…"
        case .none: "Not in use"
        case .ok: "No leak"
        case .differs: "Other address"
        case .leak: "Leak"
        case .unknown: "Not confirmed"
        }
    }

    var verdict: Clue.Verdict {
        switch self {
        case .off: .off
        case .checking: .checking
        case .none, .ok: .agrees
        case .differs, .leak: .differs
        case .unknown: .unsure
        }
    }
}

extension DnsState {
    var label: String {
        switch self {
        case .off: "Off"
        case .checking: "Checking…"
        case .ok: "No leak"
        case .leak: "Leak"
        case .inconclusive, .unknown: "Not confirmed"
        }
    }

    var verdict: Clue.Verdict {
        switch self {
        case .off: .off
        case .checking: .checking
        case .ok: .agrees
        case .leak: .differs
        case .inconclusive, .unknown: .unsure
        }
    }
}
