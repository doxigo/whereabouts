import SwiftUI
import UserNotifications

// The first time, the main window asks instead of answering: where should you appear, what if you slip, and would you
// like to see that once? Nothing is kept until the second one is answered.

struct FirstSetup: Equatable {
    enum Step: Int, CaseIterable { case countries, slip, practice }
    /// In the defaults, once you've been through it or skipped it.
    static let done = "setupDone"
    static let notification = "practice"

    var step = Step.countries
    /// nil until you change the list. Until then it's wherever you appear, also when your VPN comes on meanwhile.
    var countries: [String]?
    /// The list you continued with, so it no longer moves.
    var kept: [String]?
    var stops = true
    var opensAtLogin = true
    /// Waiting for your password.
    var saving = false
    var failed = false
    /// Your answers count from here on, so a slip can be real.
    var saved = false
    /// The stamp and the notification look as they would in a slip.
    var practicing = false
}

extension Monitor {
    /// On the first start: with a rule you've answered it already.
    var needsSetup: Bool { !settings.hasLocationRules && !settingsNeedRecovery && settingsError == nil && !UserDefaults.standard.bool(forKey: FirstSetup.done) }

    /// Whoever has used the app before isn't asked. Decided once, because later there's a history either way.
    func rememberFirstStart(settingsExist: Bool = FileManager.default.fileExists(atPath: Store.settingsURL.path)) {
        guard UserDefaults.standard.object(forKey: FirstSetup.done) == nil else { return }
        UserDefaults.standard.set(settingsExist || !history.isEmpty, forKey: FirstSetup.done)
    }

    /// Unless there's something that can't wait.
    var showsSetup: Bool {
        guard let setup, !kill.active, !kill.degraded, settingsError == nil else { return false }
        guard setup.saved else { return !settings.hasLocationRules }
        // The last page tells what will happen, so not once your answers were changed in Settings.
        return geo.kind != .violation && (setup.step != .practice || settings.killSwitch == setup.stops && settings.countries == setupCountries)
    }

    /// Nothing left to practice, or a rule was made in Settings meanwhile.
    var setupIsOver: Bool {
        guard let setup else { return false }
        return setup.saved ? !showsSetup : settings.hasLocationRules
    }

    /// Where websites see you now, if that's known.
    var seenIn: String? { geo.kind == .unknown ? nil : geo.location?.countryCode }
    var setupCountries: [String] { setup?.kept ?? setup?.countries ?? seenIn.map { [$0] } ?? [] }

    func toggleSetupCountry(_ code: String) {
        var list = setupCountries
        if let i = list.firstIndex(of: code) { list.remove(at: i) } else { list.append(code) }
        setup?.countries = list
    }

    func keepSetupCountries() {
        let list = setupCountries // first: it reads `setup` itself
        setup?.kept = list
        setup?.step = .slip
    }

    var setupWords: (title: String, detail: String) {
        let setup = setup ?? FirstSetup()
        switch setup.step {
        case .countries:
            let detail = if let seenIn {
                "Websites see your Mac in \(Countries.phrase(seenIn)) right now. " + (geo.vpnName != nil || geo.location?.isVpn == true
                    ? "If other countries are fine too, add them." : "If you use a VPN, turn it on before you continue.")
            } else {
                switch geo.kind {
                case .checking: "Checking where websites see your Mac, which takes a few seconds. You can already choose the countries."
                case .offline: "You’re offline, so Whereabouts can’t see where you appear. You can still choose the countries."
                default: "Whereabouts can’t tell where you appear right now. You can still choose the countries."
                }
            }
            return ("Where should you appear to be?", detail)
        case .slip:
            return ("What if you appear elsewhere?", "That’s a slip. It can happen when a VPN drops, and it’s easy to miss.")
        case .practice where setup.practicing:
            return ("That’s a slip", "When it’s real, this window shows you what to do." + (setup.stops ? " Nothing was stopped this time." : ""))
        case .practice:
            return ("See what a slip looks like", "Your answers are saved. This is a quick practice, " + (setup.stops ? "and nothing really stops." : "so you know it when it’s real."))
        }
    }

    /// What happens the moment you continue, if you're not where you want to be.
    var setupWarning: String? {
        guard let setup, let seenIn, !setupCountries.contains(seenIn) else { return nil }
        return (setup.stops ? "Your internet stops" : "You get a notification") + " when you continue, because you appear to be in \(Countries.phrase(seenIn)). Add it, or \(vpnName.map { "pick another location in \($0)" } ?? "turn your VPN on first")."
    }

    /// Somewhere you haven't chosen.
    var setupExample: String { (["CA", "DE", "JP"] + Countries.all.map(\.code)).first { !setupCountries.contains($0) } ?? "CA" }

    var setupScene: MapScene {
        guard let setup, setup.step == .slip || setup.practicing else { return answer().scene }
        let list = setupCountries, here = seenIn.flatMap { list.contains($0) ? $0 : nil }, home = here ?? list.first, should = "Where you should be"
        func place(_ code: String, _ detail: String) -> MapPlace {
            MapPlace(country: code, spot: code == here ? geo.location?.spot : nil, label: MapLabel(title: Countries.name(code) ?? code, detail: detail))
        }
        return MapScene(mark: setup.stops ? .stopped : .warning, place: place(setupExample, "Where you’d appear"),
                        other: home.map { list.count == 1 ? place($0, should) : MapPlace(country: $0, label: MapLabel(title: "Your countries", detail: should)) }, mine: Set(list))
    }

    /// The password comes first. Without it nothing is kept, and you can still choose otherwise.
    func saveSetup() async {
        guard let answers = setup, !answers.saving, !setupCountries.isEmpty else { return }
        let countries = setupCountries
        setup?.saving = true
        setup?.failed = false
        await setKillSwitch(answers.stops, anyway: true) // this page has its own warning
        // It was on already, but on this Mac the part that does it is missing.
        if answers.stops, settings.killSwitch, kill.needsSetup, await installKillSwitchHelper() { await refreshKillSwitchState() }
        // A rule made in Settings meanwhile is the newer answer.
        guard setup != nil else { return }
        setup?.saving = false
        guard settings.killSwitch == answers.stops, !(answers.stops && kill.needsSetup) else {
            kill.error = nil // said here, in other words
            setup?.failed = true
            return
        }
        setup?.saved = true
        setup?.step = .practice
        update(anyway: true) {
            $0.ruleMode = .allowlist
            $0.countries = countries
            $0.alerts.notifications = true
            $0.launchAtLogin = answers.opensAtLogin
        }
        if !testing, !Demo.enabled { await mayNotify() }
    }

    func practiceSlip() async {
        setup?.practicing = true
        guard !testing, await mayNotify(), let setup, setup.practicing else { return }
        post("Practice: you appear to be in \(Countries.phrase(setupExample))", setup.stops ? "Your internet would be stopped now." : "You’d still be online.", topic: FirstSetup.notification)
    }

    func stopPractice() {
        setup?.practicing = false
        // Nobody should find it later and think it was real.
        if !testing { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [FirstSetup.notification]) }
    }

    func endSetup() {
        stopPractice()
        setup = nil
        guard !testing, !Demo.enabled else { return }
        UserDefaults.standard.set(true, forKey: FirstSetup.done)
        Task { await mayNotify() }
    }
}

// MARK: - The window's top and bottom half

struct SetupMap: View {
    let setup: FirstSetup
    @Environment(Monitor.self) private var m

    var body: some View {
        if setup.step == .countries {
            CountryMap(here: m.seenIn.map { MapPlace(country: $0, spot: m.geo.location?.spot) },
                       mark: m.setupCountries.contains(m.seenIn ?? "") ? .fine : .here, chosen: Set(m.setupCountries), toggle: m.toggleSetupCountry)
        } else {
            // Lower while there's a notification above it.
            PlainMap(scene: m.setupScene).equatable().padding(.top, setup.step == .slip ? 34 : 0).overlay(alignment: .topTrailing) { if setup.step == .slip { example } }
        }
    }

    /// What the notification looks like, about where macOS shows it.
    private var example: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Example: you appear to be in \(Countries.phrase(m.setupExample))").fontWeight(.semibold)
                Text(setup.stops ? Monitor.stopped : "Websites can see you in \(Countries.phrase(m.setupExample)), which isn’t on your list.")
            }
            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(width: 326)
        .background(Color(light: 0xFFFFFF, dark: 0x323236), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(10)
        .accessibilityElement(children: .combine)
    }
}

struct SetupWords: View {
    let setup: FirstSetup
    @Environment(Monitor.self) private var m
    @State private var turned = Date.distantPast

    var body: some View {
        let words = m.setupWords, notice = notice
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Headline(title: words.title, detail: notice == nil ? words.detail : nil)
                    if let notice {
                        Label { Text(notice.text) } icon: {
                            if setup.saving { ProgressView().controlSize(.small) } else { Image(systemName: "exclamationmark.circle.fill") }
                        }
                        .font(.system(size: 13)).lineSpacing(2).foregroundStyle(notice.color)
                    }
                }
                .padding(.horizontal, MainWindow.inset)
                .frame(minHeight: 71, alignment: .topLeading)
                switch setup.step {
                case .countries: countries
                case .slip: slip
                case .practice: practice
                }
            }
            // The title and the box start at the same height on every page, and stay there while you add countries.
            .frame(minHeight: 292, alignment: .topLeading)
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    ForEach(FirstSetup.Step.allCases, id: \.self) { Circle().fill(Color.primary.opacity($0 == setup.step ? 0.85 : 0.2)).frame(width: 7, height: 7) }
                }
                .padding(.leading, MainWindow.inset)
                .accessibilityElement().accessibilityLabel("Step \(setup.step.rawValue + 1) of \(FirstSetup.Step.allCases.count)")
                Spacer()
                buttons
            }
            .padding(.top, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .onChange(of: words.title) { turned = .now }
        // The button that was pressed stays where it is, so VoiceOver wouldn't notice that the page changed.
        .onChange(of: words.title + ". " + (notice?.text ?? "")) { AccessibilityNotification.Announcement($1).post() }
    }

    /// What can't wait, in the place of the line under the title. Below it nothing moves, so a click still hits what it was meant for.
    private var notice: (text: String, color: Color)? {
        guard setup.step == .slip else { return nil }
        if setup.saving { return (setup.stops ? "Waiting for your Mac’s password…" : "Saving…", .quiet) }
        if setup.failed {
            let text = if !setup.stops { "That didn’t work, so your internet still stops if you slip. Try again, or leave it on." }
                else if Privileged.sudoUser() == nil { "This can’t work, because of a character in your Mac account’s name. Choose “Just tell me”." }
                else if m.setupWarning != nil, let here = m.seenIn { "That didn’t work. Once it does, your internet stops, because you appear to be in \(Countries.phrase(here))." }
                else { "That didn’t work, so your internet won’t stop yet. Try again, or choose “Just tell me”." }
            return (text, Tone.error.textColor)
        }
        return m.setupWarning.map { ($0, Tone.warning.textColor) }
    }

    // MARK: The three pages

    private var countries: some View {
        let list = m.setupCountries
        return Card {
            Group {
                if list.isEmpty {
                    Text("No country chosen yet").foregroundStyle(Color.quiet).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                } else {
                    Chips(items: list.map { ($0, Countries.name($0) ?? $0) }, remove: m.toggleSetupCountry)
                }
            }
            .padding(.vertical, 13)
            Hairline()
            HStack {
                CountryPicker(exclude: Set(list), onPick: m.toggleSetupCountry).buttonStyle(.plain).foregroundStyle(Color.homeText)
                Spacer()
                Text("or click the map").foregroundStyle(Color.quiet).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
        }
        .font(.system(size: 14))
    }

    private var slip: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card {
                choice(true, "Tell me and stop the internet", "Websites and apps are cut off as soon as Whereabouts notices. You’ll be asked for your Mac’s password once.")
                Hairline()
                choice(false, "Just tell me", "You stay online, but websites see the wrong place.")
            }
            Card {
                Toggle(isOn: binding(\.opensAtLogin)) {
                    Text("Open Whereabouts when you log in").font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch).controlSize(.small).tint(.home).frame(minHeight: 44)
            }
        }
        .disabled(setup.saving)
    }

    private func choice(_ stops: Bool, _ title: String, _ detail: String) -> some View {
        let on = setup.stops == stops
        return Button { m.setup?.stops = stops; m.setup?.failed = false } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: on ? "inset.filled.circle" : "circle").font(.system(size: 16)).foregroundStyle(on ? Color.homeText : .quiet).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .medium))
                    Text(detail).font(.system(size: 13)).foregroundStyle(Color.quiet).lineSpacing(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var practice: some View {
        Card {
            row(Image(nsImage: StampGlyph.image(setup.stops ? .blocked : .refused, color: .systemRed)),
                setup.practicing ? "Look up: the stamp in your menu bar is red now" : "The stamp in your menu bar turns red")
            Hairline()
            if m.muted {
                HStack {
                    row(Image(systemName: "bell.slash"), "Notifications are turned off for Whereabouts")
                    TurnOnNotifications()
                }
            } else {
                row(Image(systemName: "bell"), "A notification says where you appear to be")
            }
            Hairline()
            row(Image(systemName: setup.stops ? "wifi.slash" : "wifi"), setup.stops ? "Your internet stops until you turn it back on" : "You stay online")
        }
        // Whoever leaves it at that shouldn't have a red stamp all day.
        .task(id: setup.practicing) {
            if setup.practicing, (try? await Task.sleep(for: .seconds(60))) != nil { m.stopPractice() }
        }
        // Back from turning them on.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if m.muted, setup.practicing { Task { await m.practiceSlip() } }
        }
    }

    private func row(_ image: Image, _ text: String) -> some View {
        HStack(spacing: 10) {
            image.font(.system(size: 14)).foregroundStyle(Color.quiet).frame(width: 22).accessibilityHidden(true)
            Text(text).font(.system(size: 14))
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        switch setup.step {
        case .countries:
            button("Skip") { m.endSetup() }
            button("Continue", filled: true) { m.keepSetupCountries() }.disabled(m.setupCountries.isEmpty)
        case .slip:
            button("Back") { m.setup?.kept = nil; m.setup?.step = .countries }.disabled(setup.saving)
            button("Continue", filled: true) { Task { await m.saveSetup() } }.disabled(setup.saving)
        case .practice:
            button("Back") { m.stopPractice(); m.setup?.step = .slip }
            if setup.practicing {
                button("Done", filled: true) { m.endSetup() }
            } else {
                button("Skip") { m.endSetup() }
                button("Show Me", filled: true) { Task { await m.practiceSlip() } }
            }
        }
    }

    private func button(_ title: String, filled: Bool = false, _ action: @escaping () -> Void) -> some View {
        // They stay in the same place, so the second click of a double click would answer the next page unread.
        Button { if Date.now.timeIntervalSince(turned) > NSEvent.doubleClickInterval { action() } } label: { Text(title).font(.system(size: 14, weight: .semibold)).padding(.horizontal, 4) }
            .bigButton(filled: filled).keyboardShortcut(filled ? .defaultAction : nil)
    }

    private func binding<T>(_ path: WritableKeyPath<FirstSetup, T>) -> Binding<T> {
        Binding(get: { setup[keyPath: path] }, set: { m.setup?[keyPath: path] = $0 })
    }
}
