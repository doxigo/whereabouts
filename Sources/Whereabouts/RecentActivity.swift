import SwiftUI

/// A while in one place, as far as the saved entries can tell.
struct Stay: Identifiable {
    /// Newest first. The same place is saved again after every break in the connection.
    var entries: [HistoryEntry]
    /// When the next place was first seen, if that was the same day. Overnight, nobody knows when you left.
    var end: Date?
    /// The newest entry is where you are at this moment. It isn't a saved one.
    var isNow = false

    /// When you were first seen there. Nil if all that's known is that you're there now.
    var start: Date? { isNow && entries.count == 1 ? nil : entries.last?.date }
    /// The same while newer entries are added, so what you picked stays picked.
    var id: Double { start?.timeIntervalSince1970 ?? 0 }

    /// An unknown place has nowhere to be on the map.
    var canBePicked: Bool { isNow || entries[0].spot != nil }

    /// "09:12 – now", "09:08 – 09:12" or "From 22:04": never an end that isn't known.
    func times(_ zone: TimeZone) -> String {
        func clock(_ date: Date) -> String { date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)) }
        guard let start else { return "Now" }
        if isNow { return "\(clock(start)) – now" }
        guard let end else { return "From \(clock(start))" }
        return clock(start) == clock(end) ? clock(start) : "\(clock(start)) – \(clock(end))"
    }

    /// The day it began: "Today", "Yesterday" or "Monday, December 21", and on the map just "December 21".
    func day(_ calendar: Calendar, short: Bool = false) -> String {
        let date = start ?? entries[0].date, style = Date.FormatStyle(timeZone: calendar.timeZone).day().month(.wide)
        return calendar.isDateInToday(date) ? "Today" : calendar.isDateInYesterday(date) ? "Yesterday" : date.formatted(short ? style : style.weekday(.wide))
    }
}

/// Stays instead of lookups, newest first. `now` is where you are at this moment, if that's certain.
func stays(_ history: [HistoryEntry], now: HistoryEntry? = nil, today: Date = Date(), calendar: Calendar) -> [Stay] {
    func isToday(_ entry: HistoryEntry) -> Bool { calendar.isDate(entry.date, inSameDayAs: today) }
    var stays = now.map { [Stay(entries: [$0], isNow: true)] } ?? []
    for entry in history {
        // Today is told on its own. Before that, days on end in the same place are one stay.
        if let last = stays.last?.entries.last, last.isSamePlace(as: entry), isToday(last) == isToday(entry) {
            stays[stays.count - 1].entries.append(entry)
        } else {
            stays.append(Stay(entries: [entry]))
        }
    }
    for i in stays.indices.dropFirst() {
        guard let start = stays[i].start, let next = stays[i - 1].start, start < next, calendar.isDate(start, inSameDayAs: next) else { continue }
        stays[i].end = next
    }
    return stays
}

extension HistoryEntry {
    /// The address and the provider can change while you stay where you are, and two lookups can name one address differently.
    fileprivate func isSamePlace(as other: HistoryEntry) -> Bool {
        status == other.status && (countryCode ?? country) == (other.countryCode ?? other.country)
            && (city == other.city || ip != nil && ip == other.ip)
    }

    /// The country as the answer above the list calls it.
    fileprivate var countryName: String? { Countries.name(countryCode) ?? country }

    /// "Lisbon, Portugal", and just "Singapore" for Singapore.
    var place: String {
        let names = [city == countryName ? nil : city, countryName].compactMap { $0 }
        return names.isEmpty ? "Unknown place" : names.joined(separator: ", ")
    }

    /// Where to point on the map. Entries are saved without a position, but for many cities the Mac knows it, because a time zone
    /// is named after them. For the others it's the middle of the country.
    var spot: (at: Spot, isCity: Bool)? {
        guard let countryCode else { return nil }
        return city.flatMap { cities[cityKey($0, countryCode)] }.map { ($0, true) } ?? Atlas.shared.middle(of: countryCode).map { ($0, false) }
    }
}

private func cityKey(_ city: some StringProtocol, _ country: String) -> String {
    country + " " + city.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
}

private let cities: [String: Spot] = Dictionary(TimeZone.knownTimeZoneIdentifiers.compactMap { zone in
    // An older name for another city's zone would put it in that city.
    guard ZoneDirectory.system.canonical(zone) == zone, let place = ZoneDirectory.system.place(of: zone) else { return nil }
    return (cityKey(zone.split(separator: "/").last!.replacing("_", with: " "), place.country), place.spot)
}, uniquingKeysWith: { first, _ in first })

/// What you chose to see of your recent places. The list and the map share it.
struct PlacesShown {
    static let few = 6
    var picked: Stay.ID?
    var all = false
}

extension Monitor {
    /// Matching the clock to a VPN moves these times too.
    fileprivate var clock: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = TimeZone(identifier: systemTimeZone) ?? .current
        return calendar
    }

    /// The recent places, how many there are in all, and the map with them on it. One can be picked only while all is well now:
    /// otherwise the map keeps showing what's wrong.
    func recentPlaces(_ shown: PlacesShown, _ answer: Answer) -> (stays: [Stay], total: Int, picked: Stay?, map: MapScene) {
        let here = history.isEmpty || kill.active ? nil : geo.verifiedLocation
        let now = here.map {
            HistoryEntry(ts: Date().timeIntervalSince1970 * 1000, ip: $0.ip, countryCode: $0.countryCode, country: $0.country, city: $0.city,
                         isp: $0.isp, isVpn: $0.isVpn, status: geo.kind == .safe ? .safe : .violation)
        }
        // In privacy mode you may have been elsewhere in between, and nothing was saved about it.
        let all = settings.recordsHistory ? stays(history, now: now, calendar: clock) : stays([], now: now, calendar: clock) + stays(history, calendar: clock)
        let listed = Array(all.prefix(shown.all ? all.count : PlacesShown.few))

        func spot(_ stay: Stay) -> (at: Spot, isCity: Bool)? {
            let entry = stay.entries[0]
            if let at = here?.spot, entry.city == here?.city, entry.countryCode == here?.countryCode { return (at, true) }
            return entry.spot
        }
        func mark(_ stay: Stay) -> MapMark? {
            switch stay.entries[0].status {
            case .safe: answer.scene.mark
            case .violation: .warning
            case .unknown: .here
            }
        }
        guard geo.kind == .safe, answer.scene.mark == .fine || answer.scene.mark == .here,
              let picked = listed.first(where: { $0.id == shown.picked && $0.canBePicked }) ?? listed.first(where: \.isNow)
        else { return (listed, all.count, nil, answer.scene) }
        var map = answer.scene
        if !picked.isNow, let (at, isCity) = spot(picked) {
            // Without its position a city would be a lie: then the mark is the country's.
            let entry = picked.entries[0], day = picked.day(clock, short: true)
            map.mark = mark(picked)
            map.place = MapPlace(country: entry.countryCode, spot: at, label: MapLabel(title: (isCity ? entry.city : entry.countryName) ?? entry.place,
                                                                                       detail: day == "Today" ? picked.times(clock.timeZone) : day))
        }
        // Not all of them fit on every map. Where you are now comes first, then what wasn't all right, then the newest.
        func rank(_ stay: Stay) -> Int { stay.isNow ? 0 : stay.entries[0].status == .violation ? 1 : 2 }
        for stay in listed.sorted(by: { rank($0) < rank($1) }) where stay.id != picked.id {
            guard let mark = mark(stay), let at = spot(stay)?.at, !map.dots.contains(MapDot(mark: mark, spot: at)) else { continue }
            map.dots.append(MapDot(mark: mark, spot: at))
        }
        return (listed, all.count, picked, map)
    }
}

/// Where you've been, newest first, as a row of the main window. The one you pick is marked on the map above.
struct RecentPlaces: View {
    @Environment(Monitor.self) private var m
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Binding var shown: PlacesShown
    @State private var confirmingClear = false
    @FocusState private var focused: Bool
    @AccessibilityFocusState private var spoken: Stay.ID?

    var body: some View {
        let (stays, total, picked, _) = m.recentPlaces(shown, m.answer())
        VStack(alignment: .leading, spacing: 0) {
            if stays.isEmpty {
                note(m.settings.recordsHistory ? "Nothing saved yet. Each new place you appear in is listed here." : "Places aren’t saved in privacy mode.")
            } else {
                list(stays, picked)
                HStack(spacing: 8) {
                    if total > PlacesShown.few { Button(shown.all ? "Show Fewer" : "Show All") { shown.all.toggle() } }
                    Button("Clear…") { confirmingClear = true }
                }
                .controlSize(.small).padding(.top, 6)
                note("Times are in \(zoneCity(m.systemTimeZone)) time. "
                    + (m.settings.recordsHistory ? "Places aren’t saved while you’re offline or Whereabouts is closed." : "Places aren’t saved in privacy mode."))
            }
        }
        // Ready for the arrow keys, unless you're finding your own way with the keyboard.
        .onAppear { focused = !voiceOver && !NSApp.isFullKeyboardAccessEnabled }
        // After an alarm the map starts again where you are.
        .onChange(of: picked == nil) { shown.picked = nil }
        .confirmationDialog("Clear recent places?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Recent Places", role: .destructive) { m.clearHistory() }
        } message: {
            Text("This permanently deletes them. The event log is kept separately.")
        }
    }

    private func list(_ stays: [Stay], _ picked: Stay?) -> some View {
        // The map stays in sight above it: a long list scrolls in what the screen has left.
        let room = (NSApp.delegate as? AppDelegate)?.mainWindowRoom ?? 800
        return ScrollViewReader { list in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(stays.enumerated()), id: \.element.id) { index, stay in
                        let day = stay.day(m.clock)
                        VStack(alignment: .leading, spacing: 0) {
                            if index == 0 || day != stays[index - 1].day(m.clock) { EntryHeading(day).padding(.horizontal, 8) }
                            StayRow(stay: stay, picked: stay.id == picked?.id, focused: focused,
                                    pick: picked == nil || !stay.canBePicked ? nil : { shown.picked = stay.id; focused = true })
                                .accessibilityFocused($spoken, equals: stay.id)
                        }
                    }
                }
                .padding(.horizontal, MainWindow.inset - 8)
            }
            // The place you pick stops clear of the fades.
            .safeAreaPadding(.vertical, 8)
            .frame(maxHeight: min(440, max(180, room - 600))).fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize)
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 8)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 8)
                }
            }
            // Out to the edges of the box, so the scroll bar is beside the times and not over them.
            .padding(.horizontal, -MainWindow.inset).padding(.top, -8)
            .onChange(of: picked?.id) { _, id in if let id { list.scrollTo(id) } }
        }
        .focusable(picked != nil).focused($focused).focusEffectDisabled()
        .onMoveCommand { direction in
            let choices = stays.filter(\.canBePicked)
            guard let at = choices.firstIndex(where: { $0.id == picked?.id }) else { return }
            let next = direction == .up ? at - 1 : direction == .down ? at + 1 : at
            guard next != at, choices.indices.contains(next) else { return }
            shown.picked = choices[next].id
            spoken = choices[next].id
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).lineSpacing(2).foregroundStyle(Color.quiet).padding(.top, 12)
    }
}

private struct StayRow: View {
    let stay: Stay
    let picked: Bool
    let focused: Bool
    /// Nil if it can't be picked.
    let pick: (() -> Void)?
    @Environment(Monitor.self) private var m
    @State private var hovering = false

    var body: some View {
        // As in any list: filled in while the arrow keys work here, gray while they don't.
        let entry = stay.entries[0], times = stay.times(m.clock.timeZone), day = stay.day(m.clock), lit = picked && focused
        // Only what wasn't all right is said. An unknown place says so already.
        let trouble: (sign: String, text: String)? = switch entry.status {
        case .safe: nil
        case .violation: ("exclamationmark.circle.fill", "Not allowed")
        case .unknown: entry.countryName == nil ? nil : ("questionmark.circle", "Couldn’t tell if it was allowed")
        }
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(entry.place).fontWeight(.medium).foregroundStyle(lit ? Color.white : .primary).frame(maxWidth: .infinity, alignment: .leading)
                Text(times).monospacedDigit().fixedSize()
            }
            .font(.system(size: 13))
            if let trouble {
                HStack(spacing: 4) {
                    Image(systemName: trouble.sign).foregroundStyle(lit ? Color.white : entry.status == .violation ? .warn : .quiet)
                    Text(trouble.text)
                }
            }
            ForEach(addresses, id: \.self) { Text($0).textSelection(.enabled) }
        }
        .font(.system(size: 12))
        .foregroundStyle(lit ? Color.white : .quiet)
        .padding(.horizontal, 8).padding(.vertical, 9)
        .background(lit ? Color.home : .primary.opacity(picked ? 0.1 : hovering && pick != nil ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { pick?() }
        .accessibilityElement(children: .ignore)
        // Without rules nothing is called all right.
        .accessibilityLabel(([entry.place, day == "Today" ? nil : day, times.replacing("–", with: "to"),
                              trouble?.text ?? (entry.status == .safe && m.settings.hasLocationRules ? "All right" : nil)] + addresses)
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAction { pick?() }
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : pick == nil ? .isStaticText : .isButton)
        .accessibilityRemoveTraits(pick == nil ? .isButton : [])
    }

    /// Every provider and address you had there, once each.
    private var addresses: [String] {
        stay.entries.map { [$0.isp, $0.ip].compactMap { $0 }.joined(separator: " · ") }
            .reduce(into: []) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
    }
}
