import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let monitor = Monitor()
    private var statusItem: NSStatusItem!
    private var statusWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var edgeLines: [NSWindow] = []
    private var clockTick: Timer?
    private let headerHighlight = MenuHighlight()
    private weak var topItem: NSMenuItem?, checksItem: NSMenuItem?, pauseItem: NSMenuItem?
    private var mainWindowHeight = MainWindow.size.height

    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        applyTheme(UserDefaults.standard.string(forKey: "theme") ?? "system")
        NSApp.mainMenu = mainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        // Tabular digits, so the item doesn't change width as the minutes go by.
        statusItem.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        statusItem.button?.toolTip = "Whereabouts"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        observe { [weak self] in self?.renderStatusItem() }
        observe { [weak self] in guard let self else { return }; setEdgeLine(monitor.edgeLineVisible) }
        // Re-evaluates on every connection check, system zone change and settings change.
        observe { [weak self] in self?.monitor.announceWarnings() }
        observe { [weak self] in self?.updateMenuWords() }
        observe { [weak self] in if let m = self?.monitor, m.setupIsOver { m.endSetup() } }

        monitor.start()
        // Timers stall during sleep and ignore clock changes, so redraw (and re-arm) on both.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderStatusItem() }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderStatusItem() }
        }
        // A display plugged in or rearranged while the edge line shows.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.setEdgeLine(self.monitor.edgeLineVisible) }
        }
        showStatus()
        if let page = Demo.settingsPage { showSettings(page) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Until the setup has your answers, macOS hasn't asked.
        if !Demo.enabled, monitor.setup?.saved != false { Task { await monitor.checkMuted() } }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard monitor.killInFlight || monitor.verificationTask != nil else { return .terminateNow }
        Task {
            await monitor.prepareFirewallForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting must never strand the user with their internet blocked.
        monitor.releaseKillSwitchOnQuit()
        // Readers also check the pid, which covers a crash.
        StatusFile.remove()
        monitor.timelineWriter?.flush()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let settingsWindow {
            present(settingsWindow)
        } else if !hasVisibleWindows {
            showStatus()
        }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list])
    }

    /// Clicking an alert opens the main window, which says what's wrong and what to do.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping () -> Void) {
        Task { @MainActor in self.showStatus() }
        completion()
    }

    /// Re-runs `body` whenever any observed Monitor property it read changes.
    private func observe(_ body: @escaping @MainActor @Sendable () -> Void) {
        withObservationTracking(body) { [weak self] in
            Task { @MainActor in self?.observe(body) }
        }
    }

    // MARK: Menu bar

    private func statusMark() -> (StampGlyph.Mark, NSColor) {
        let m = monitor
        if let setup = m.setup, setup.practicing, m.showsSetup { return (setup.stops ? .blocked : .refused, .systemRed) }
        if m.kill.degraded || m.settingsError != nil { return (.unknown, .systemRed) }
        let mark = WhereaboutsCore.statusMark(geo: m.geo.kind, site: m.site.state, blocked: m.kill.active, leaking: m.leaking)
        switch mark {
        case .blocked, .refused: return (mark, .systemRed)
        case .leak: return (mark, .systemOrange)
        case .admitted: return (mark, .systemGreen)
        default: return (mark, .systemGray)
        }
    }

    private func renderStatusItem() {
        guard let button = statusItem.button else { return }
        let m = monitor
        let (mark, color) = statusMark()
        button.image = StampGlyph.image(mark, color: m.settings.alerts.menuBarColor ? color : nil)
        let place = placeTitle()
        let clock = homeClock()
        button.title = clock.map { place.isEmpty ? " \($0)" : "\(place) · \($0)" } ?? place
        scheduleClockTick(clock != nil)
    }

    /// One wakeup per shown minute, re-armed from the wall clock each time so it lands on :00.
    private func scheduleClockTick(_ needed: Bool) {
        clockTick?.invalidate()
        clockTick = nil
        guard needed, let minute = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime) else { return }
        let tick = Timer(fire: minute, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderStatusItem() }
        }
        tick.tolerance = 0.2
        RunLoop.main.add(tick, forMode: .common)
        clockTick = tick
    }

    private func placeTitle() -> String {
        let m = monitor
        // While blocked every lookup fails, so "Offline" would hide the real reason.
        if m.kill.degraded { return " Unverified" }
        if m.settingsError != nil { return " Settings" }
        if m.kill.active { return m.kill.held ? " Restricted" : " Blocked" }
        if m.geo.kind == .offline { return " Offline" }
        guard let loc = m.geo.location, let code = loc.countryCode else { return "" }
        switch m.settings.menuBarDisplay {
        case .code: return " \(code)"
        case .name: return " \(loc.country ?? code)"
        case .city: return " \(loc.city ?? code)"
        case .cityCountry: return " \(loc.cityPlace)"
        case .cityCode: return " \(loc.city.map { "\($0), \(code)" } ?? code)"
        case .flag: return " \(Countries.flag(code))"
        case .full: return " \(Countries.flag(code)) \(loc.cityPlace)"
        }
    }

    /// Home time, even while Match time zone has the system clock on the VPN's zone.
    private func homeClock() -> String? {
        let mac = TimeZone(identifier: monitor.systemTimeZone) ?? .current
        return clockText(monitor.settings.menuBarClock, home: homeClockZone(monitor.settings, mac: mac), mac: mac, at: Date())
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let m = monitor, answer = m.answer()
        menu.removeAllItems()
        // The window's own words and buttons, so the two never disagree.
        for step in answer.steps where step != .check {
            let busy = step.busy(m)
            let item = action(busy ?? step.title, step.symbol) { step.run(m) }
            if busy != nil { item.action = nil }
            // The one to press.
            if step == answer.steps[0] { item.attributedTitle = NSAttributedString(string: item.title, attributes: [.font: NSFont.systemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize, weight: .semibold)]) }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if answer.rows.contains(.checks) {
            let item = action("", m.clues.contains { $0.id != answer.about && $0.verdict == .differs } ? "exclamationmark.circle" : "checklist") { [weak self] in self?.showStatus(.checks) }
            menu.addItem(item)
            checksItem = item
        }
        if answer.rows.contains(.unsaved) {
            menu.addItem(action("Something Couldn’t Be Saved…", "exclamationmark.triangle") { [weak self] in self?.showSettings(.general) })
        }
        menu.addItem(action("Check Again", "arrow.clockwise") { Task { await m.checkAll() } })
        if let ip = m.geo.location?.ip {
            menu.addItem(action("Copy \(ip)", "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ip, forType: .string)
            })
        }
        if let until = m.pausedUntil {
            menu.addItem(disabled: "Paused until \(until.formatted(date: .omitted, time: .shortened))")
            menu.addItem(action("Resume Now", "play.circle") { m.resume() })
        } else {
            let item = action("Pause for 1 Hour", "pause.circle") { m.pause() }
            menu.addItem(item)
            pauseItem = item
        }
        if m.installingUpdate {
            menu.addItem(disabled: "Installing Update…")
        } else if let release = m.latestRelease {
            // If it can't install in place, the release page has the disk image.
            menu.addItem(action("\(canInstallUpdates ? "Update to" : "Download") \(release.version)", "arrow.down.circle",
                                detail: canInstallUpdates ? "Installs the new version and restarts Whereabouts" : "Opens the release page for manual installation") {
                Task { if !(await m.installUpdate()) { NSWorkspace.shared.open(release.page) } }
            })
        }
        menu.addItem(.separator())
        menu.addItem(action("Open Whereabouts", "macwindow") { [weak self] in self?.showStatus() })
        menu.addItem(action("Settings…", "gearshape", key: ",") { [weak self] in self?.openSettings() })
        menu.addItem(action("Quit Whereabouts", "power", key: "q") { NSApp.terminate(nil) })
        updateMenuWords()
        // Comes last, because its words wrap at the width the other items give the menu.
        menu.insertItem(headerItem(width: max(310, menu.size.width)), at: 0)
        updateMenuWords()  // for its label
    }

    /// The top row follows what happens while the menu is open, so nothing below it may say otherwise: that nothing gives
    /// you away, for one, when your internet has just been stopped. Only the words change. A new row would move the
    /// others, and "Go Online Anyway" could end up under the pointer.
    private func updateMenuWords() {
        let m = monitor, answer = m.answer(), checks = Clue.title(m.clues, about: answer.about), known = answer.rows.contains(.checks)
        topItem?.setAccessibilityLabel("\(answer.title). \(answer.detail)")
        checksItem?.title = known ? checks.text : "See What Changed"
        checksItem?.badge = known ? NSMenuItemBadge(string: checks.count) : nil
        // A pause lets go of nothing by itself.
        pauseItem?.setDetail(m.kill.active ? "No alerts, but your internet stays stopped" : "No alerts, and your internet won’t be stopped")
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) { headerHighlight.on = item?.view != nil }

    /// The answer, with its mark. It opens the main window, on a click or Return.
    private func headerItem(width: CGFloat) -> NSMenuItem {
        let open = { [weak self] in self?.showStatus() ?? () }
        let view = MenuRowView(rootView: MenuHeader(monitor: monitor, highlight: headerHighlight, width: width))
        view.onClick = open
        view.frame.size = view.fittingSize
        view.autoresizingMask = .width  // stretch to the menu's widest item
        // A longer title would widen the menu, though it's never drawn.
        let item = action("Open Whereabouts", "macwindow", open)
        item.view = view
        topItem = item
        return item
    }

    private func action(_ title: String, _ symbol: String, key: String = "", detail: String? = nil, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: key)
        let target = MenuAction(run)
        item.target = target
        item.representedObject = target // the item keeps its target alive
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.setDetail(detail)
        return item
    }

    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
        }
        func item(_ title: String, _ selector: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item
        }
        submenu("Whereabouts", [
            item("About Whereabouts", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Settings…", #selector(openSettings), ","),
            .separator(),
            item("Quit Whereabouts", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        submenu("Window", [
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }

    // MARK: Windows

    /// The main window, with one of its rows opened if you ask for it.
    func showStatus(_ fold: MainWindow.Fold? = nil) {
        if let fold { monitor.openFold = fold }
        if statusWindow == nil {
            let host = NSHostingController(rootView: MainWindow().environment(monitor))
            host.sceneBridgingOptions = [.toolbars]
            // The view says how tall it wants to be, and the map runs up behind the title bar.
            host.sizingOptions = []
            host.safeAreaRegions = []
            let window = NSWindow(contentViewController: host)
            window.title = "Whereabouts"
            window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.backgroundColor = .textBackgroundColor
            window.setContentSize(MainWindow.size)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            if !Demo.enabled { window.setFrameAutosaveName("MainWindow") }
            statusWindow = window
            fitMainWindow(to: mainWindowHeight)
        }
        present(statusWindow!)
    }

    /// The most the main window can use of the screen it's on.
    var mainWindowRoom: CGFloat { (statusWindow?.screen ?? .main)?.visibleFrame.height ?? 800 }

    /// As tall as what it says. It grows down from where it is, and moves up only if there's no room below.
    func fitMainWindow(to height: CGFloat) {
        mainWindowHeight = height
        guard let window = statusWindow, let screen = (window.screen ?? .main)?.visibleFrame else { return }
        var frame = window.frame
        frame.size.height = min(height.rounded(), screen.height)
        frame.origin.y = max(window.frame.maxY - frame.height, screen.minY)
        guard frame != window.frame else { return }
        guard window.occlusionState.contains(.visible), !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return window.setFrame(frame, display: true) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            window.animator().setFrame(frame, display: true)
        }
    }

    /// It can't be resized by hand, so on a smaller screen it has to fit by itself.
    func windowDidChangeScreen(_ notification: Notification) {
        if notification.object as? NSWindow === statusWindow { fitMainWindow(to: mainWindowHeight) }
    }

    @objc func openSettings() {
        let isNew = settingsWindow == nil
        if isNew {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsWindow().environment(monitor)))
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            // Otherwise there's a strip with a line above the page while another app is in front.
            window.titlebarAppearsTransparent = true
            window.title = "Settings"
            window.setContentSize(SettingsWindow.size)
            window.contentMinSize = NSSize(width: SettingsWindow.size.width, height: 400)
            window.contentMaxSize = NSSize(width: SettingsWindow.size.width, height: .greatestFiniteMagnitude)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        present(settingsWindow!)
        // macOS puts the cursor in the page's first text field, also when that's further down and out of sight.
        if isNew { settingsWindow!.makeFirstResponder(nil) }
    }

    /// Frees a closed window and its SwiftUI views; the next open builds them again.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === statusWindow {
            monitor.openFold = nil
            // With your answers kept there's only the practice left. Before that, it's still there when you come back.
            if monitor.setup?.saved == true { monitor.endSetup() }
            statusWindow = nil
        }
        if window === settingsWindow {
            settingsWindow = nil
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func showSettings(_ page: SettingsPage, site: String? = nil) {
        if let site { monitor.settingsSite = site }
        monitor.settingsPage = page
        openSettings()
    }

    private func present(_ window: NSWindow) {
        // From the menu-bar menu, activate() is only a request and macOS refuses it while another
        // app is in front: the window opened behind that app, or in front but unfocused, taking a
        // click before it answered. Ignoring other apps activates regardless.
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func applyTheme(_ theme: String) {
        NSApp.appearance = theme == "light" ? NSAppearance(named: .aqua) : theme == "dark" ? NSAppearance(named: .darkAqua) : nil
    }

    // MARK: Edge line

    /// Thin click-through red line across the top of every display.
    private func setEdgeLine(_ visible: Bool) {
        let screens = visible ? NSScreen.screens : []
        while edgeLines.count < screens.count {
            let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            window.backgroundColor = .systemRed
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            edgeLines.append(window)
        }
        for (i, window) in edgeLines.enumerated() {
            guard i < screens.count else { window.orderOut(nil); continue }
            let f = screens[i].frame
            window.setFrame(NSRect(x: f.minX, y: f.maxY - 4, width: f.width, height: 4), display: true)
            window.orderFrontRegardless()
        }
    }
}

private final class MenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
}

private extension NSMenuItem {
    func setDetail(_ text: String?) {
        if #available(macOS 14.4, *) { subtitle = text } else { toolTip = text }
    }
}

private extension NSMenu {
    func addItem(disabled title: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        addItem(item)
    }
}

extension GeoKind {
    var label: String {
        switch self {
        case .safe: "Allowed"
        case .violation: "Not allowed"
        case .unknown: "Unknown"
        case .offline: "Offline"
        case .checking: "Checking…"
        }
    }
}
