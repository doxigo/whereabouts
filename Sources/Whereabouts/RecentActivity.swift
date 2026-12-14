import SwiftUI

struct ActivityGroup: Identifiable {
    var entries: [HistoryEntry]
    var latest: HistoryEntry { entries[0] }
    // Preserve the row and any in-flight animation when a newer matching event arrives.
    var id: Double { entries.last!.id }

    func isExpanded(in expandedEvents: Set<Double>) -> Bool {
        entries.contains { expandedEvents.contains($0.id) }
    }
}

func activityGroups(_ history: [HistoryEntry], calendar: Calendar) -> [ActivityGroup] {
    var groups: [ActivityGroup] = []
    for entry in history {
        if let last = groups.last?.latest, calendar.isDate(last.date, inSameDayAs: entry.date),
           last.status == entry.status, last.countryCode == entry.countryCode, last.country == entry.country,
           last.city == entry.city, last.isp == entry.isp, last.ip == entry.ip, last.isVpn == entry.isVpn {
            groups[groups.count - 1].entries.append(entry)
        } else { groups.append(ActivityGroup(entries: [entry])) }
    }
    return groups
}

struct RecentActivity: View {
    @Environment(Monitor.self) private var m
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAll = false
    @State private var showIPs = false
    @State private var confirmingClear = false
    @State private var expandedEvents: Set<Double> = []

    private var calendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: m.systemTimeZone) ?? .current
        return calendar
    }

    var body: some View {
        let groups = activityGroups(m.history, calendar: calendar)
        let previewCount = 10
        let visible = Array(groups.prefix(showAll ? groups.count : previewCount))
        let chevronInset = visible.contains { $0.entries.count > 1 } ? InlineDisclosureStyle.chevronInset : 0
        Section {
            if visible.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No activity yet").font(.body.weight(.medium))
                    Text("Saved location and status changes will appear here.")
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
            }
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, group in
                if index == 0 || !calendar.isDate(visible[index - 1].latest.date, inSameDayAs: group.latest.date) {
                    Text(calendar.isDateInToday(group.latest.date) ? "Today" : group.latest.date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: calendar.timeZone)))
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.75))
                }
                if group.entries.count > 1 {
                    DisclosureGroup(isExpanded: Binding(get: { group.isExpanded(in: expandedEvents) }, set: { open in
                        if open { expandedEvents.insert(group.latest.id) }
                        else { expandedEvents.subtract(group.entries.map(\.id)) }
                    })) {
                        ForEach(group.entries) { entry in
                            HStack {
                                Text(entry.date.formatted(Date.FormatStyle(date: .omitted, time: .standard, timeZone: calendar.timeZone))).monospacedDigit()
                                Spacer()
                                Text(entry.status.label)
                            }.font(.caption).foregroundStyle(Color.primary.opacity(0.75))
                        }
                    } label: {
                        ActivityRow(group: group, timeZone: calendar.timeZone, showIPs: showIPs)
                    }
                } else {
                    ActivityRow(group: group, timeZone: calendar.timeZone, showIPs: showIPs).padding(.trailing, chevronInset)
                }
                if index + 1 == previewCount && groups.count > previewCount {
                    Button {
                        withTransaction(InlineDisclosureStyle.toggleTransaction(reduceMotion: reduceMotion, event: NSApp.currentEvent?.type)) {
                            showAll.toggle()
                        }
                    } label: {
                        Text(showAll ? "Show Less" : "Show All Saved Activity")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.link)
                }
            }
        } header: {
            HStack {
                Text("Recent activity")
                Spacer()
                if !m.history.isEmpty {
                    Button(showIPs ? "Hide IPs" : "Show IPs") { showIPs.toggle() }.buttonStyle(.link)
                    Button("Clear...") { confirmingClear = true }.buttonStyle(.link)
                }
            }
        } footer: {
            if !m.history.isEmpty {
                Text("\(m.history.count) saved events · Times: \(m.systemTimeZone)")
                    .font(.caption).foregroundStyle(Color.primary.opacity(0.75))
            }
        }
        .confirmationDialog("Clear recent activity?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { m.clearHistory() }
        } message: {
            Text("This permanently deletes saved location history. The protection timeline is stored separately.")
        }
        .onChange(of: m.geo.location) { showIPs = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in showIPs = false }
        .onChange(of: m.history.first?.id) {
            // Keep one current event per open group as history grows and old events expire.
            expandedEvents = Set(groups.filter { $0.isExpanded(in: expandedEvents) }.map { $0.latest.id })
        }
    }
}

private struct ActivityRow: View {
    let group: ActivityGroup
    let timeZone: TimeZone
    let showIPs: Bool

    var body: some View {
        let entry = group.latest
        let country = entry.country ?? Countries.name(entry.countryCode) ?? "Unknown location"
        HStack(alignment: .top, spacing: 10) {
            Text(Countries.flag(entry.countryCode)).font(.title3).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.city.map { "\($0), \(country)" } ?? country)
                        .font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Label(entry.status.label, systemImage: entry.status == .safe ? "checkmark.circle" : entry.status == .violation ? "exclamationmark.circle" : "questionmark.circle")
                        .font(.caption).foregroundStyle(entry.status == .safe ? Color.primary.opacity(0.75) : entry.status.tone.textColor)
                        .fixedSize()
                }
                HStack(spacing: 8) {
                    Text(entry.date.formatted(Date.FormatStyle(date: .omitted, time: .standard, timeZone: timeZone))).monospacedDigit()
                    if group.entries.count > 1 { Text("· \(group.entries.count) identical events") }
                }.font(.caption).foregroundStyle(Color.primary.opacity(0.75))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { connection(entry) }
                    VStack(alignment: .leading, spacing: 3) { connection(entry) }
                }
                .font(.caption).foregroundStyle(Color.primary.opacity(0.75))
                .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func connection(_ entry: HistoryEntry) -> some View {
        if let isp = entry.isp { Text(isp).fixedSize(horizontal: false, vertical: true) }
        if showIPs, let ip = entry.ip { Text(ip).monospaced().fixedSize().accessibilityLabel("IP address \(ip)") }
    }
}
