import AppKit
import AppFilterPolicy
import Network
import SwiftUI
import Observation
import ServiceManagement
import UserNotifications

/// All app state plus the monitoring loops. Views and the menu bar observe it directly.
@MainActor @Observable
final class Monitor {
    private(set) var settings: AppSettings
    var geo = GeoStatus()
    /// What's open in the main window. Here, so the menu can open it too.
    var openFold: MainWindow.Fold?
    var setup: FirstSetup?
    /// macOS shows none of this app's notifications.
    var muted = false
    var settingsPage = SettingsPage.rule
    /// The website that `SettingsPage.website` is about.
    var settingsSite = ""
    var reach: [ReachResult] = []
    var site = SiteWatchStatus()
    /// The last site read from a browser tab. `site.host` clears once Settings is in front; this is what Settings offers.
    var lastSiteHost: String?
    var leak = LeakStatus()
    var kill = KillSwitchStatus()
    var vpn = UsualVPN()
    let sensitiveApps = SensitiveApps()
    var firefoxSessions: [pid_t: FirefoxSession] = [:]
    var firefoxCleanupError: String?
    var storageError: String?
    var timelineError: String?
    var sharingError: String?
    var alibiError: String?
    var settingsNeedRecovery = false
    var settingsError: String? { storageError ?? timelineError ?? sharingError ?? alibiError }
    var leakCheckedAt: ContinuousClock.Instant?
    var automaticProfileID: UUID?
    /// What the last check found when you changed your rules, until it's checked anew. You're still in the same place.
    @ObservationIgnored var geoBefore: GeoStatus?
    /// What's known about where you are, by your rules as they are now.
    var known: GeoStatus {
        guard geo.location == nil, var last = geoBefore, let place = last.location else { return geo }
        let verdict = evaluateLocation(place, effective(settings, at: last))
        (last.kind, last.message) = (verdict.kind, verdict.message)
        return last
    }
    var knownPlace: Location? { known.location }
    /// To say where you appear now. nil if that isn't sure, or if no website can see you.
    var appearsIn: String? { kill.active || known.confirmed == false ? nil : knownPlace?.cityPlace }
    /// A change that would stop your internet right away, until you've said whether you want that.
    var asking: (why: String, change: @MainActor () -> Void)?
    var effectiveSettings: AppSettings { effective(settings) }
    /// With the connection profile that counts. One that picks itself goes by the last check, or by a place.
    func effective(_ settings: AppSettings, at place: GeoStatus? = nil) -> AppSettings {
        var result = settings
        if result.automaticProfiles {
            result.activeProfileID = if let place { matchingProfile(result.connectionProfiles, ip: place.location?.ip, vpn: place.vpnService)?.id } else { automaticProfileID }
        }
        return result
    }
    var history: [HistoryEntry]
    var timeline: [ProtectionEvent]
    @ObservationIgnored let timelineWriter: TimelineWriter?
    var isCheckingAll = false
    /// A newer GitHub release than this build, if update checks are on.
    private(set) var latestRelease: Release?
    private(set) var installingUpdate = false
    /// When GitHub last answered an update check.
    private(set) var lastUpdateCheck: Date?
    /// Alerts and the kill switch stand down until then, for turning the VPN off on purpose.
    private(set) var pausedUntil: Date?
    var systemTimeZone = TimeZone.current.identifier
    var systemRegion = RegionPref.current
    var timeZoneError: String?
    var regionError: String?
    var matchingVerificationError: String?
    var restoreError: String?
    var originals = SystemOriginals()
    var changingMatching = false
    var computerName = ComputerName.current()
    var renameError: String?
    /// Alibi's All sites cover, as its host last heard it.
    var alibiWish: AlibiWish?
    /// The place the Mac's clock follows: Alibi's, with Match time zone and Follow Alibi's location on.
    var alibiPlace: AlibiWish? { followedPlace(alibiWish, settings) }

    var leaking: Bool { leak.ipv6.state == .leak || leak.udp.state == .leak || leak.dns.state == .leak }
    var edgeLineVisible: Bool {
        pausedUntil == nil && ((settings.alerts.edgeLine && geo.kind == .violation)
            || (site.state == .mismatch && site.rule?.edgeLine == true))
    }

    // Loop bookkeeping — not UI state.
    @ObservationIgnored var geoInFlight = false
    var geoRecheckQueued: Bool { !geoWaiters.isEmpty }
    @ObservationIgnored var geoWaiters: [CheckedContinuation<GeoStatus, Never>] = []
    @ObservationIgnored var reachInFlight = false
    @ObservationIgnored var siteInFlight = false
    @ObservationIgnored var leakInFlight = false
    @ObservationIgnored var leakRecheckQueued = false
    @ObservationIgnored var leakProbe: ((Location?) async -> LeakStatus)?
    @ObservationIgnored let firewallControl = FirewallControl()
    @ObservationIgnored var killInFlight = false
    @ObservationIgnored var systemAccess = SystemAccess()
    @ObservationIgnored var matchingTask: Task<Void, Never>?
    @ObservationIgnored var matchingQueued = false
    @ObservationIgnored var lastExitMismatch: ContinuousClock.Instant?
    /// Apps on the home-time list being quit and reopened now, by bundle ID.
    @ObservationIgnored var homeTimeReopening: Set<String> = []
    /// The copy of each app this app opened on home time, by bundle ID.
    @ObservationIgnored var homeTimeOpened: [String: pid_t] = [:]
    @ObservationIgnored var killActivation = 0
    @ObservationIgnored var triggerStates: [String: TriggerState] = [:]
    @ObservationIgnored var siteAlertKey: String?
    /// A message about this slip or website already said that the internet may not be stopped.
    @ObservationIgnored var toldUnsure = false
    @ObservationIgnored var leakAlertKey: String?
    @ObservationIgnored var warningAlertKinds: Set<ConsistencyKind> = []
    @ObservationIgnored var prevKind: GeoKind?
    @ObservationIgnored var prevCode: String?
    @ObservationIgnored var prevIsp: String?
    @ObservationIgnored var prevAsn: Int?
    @ObservationIgnored var unknownStreak = 0
    @ObservationIgnored var protection = ProtectionState()
    /// The browser whose tab couldn't be read, and that result, so the site watch doesn't ask again right away.
    /// It stays until that tab can be read: Settings says what's wrong, and by then the browser isn't in front.
    var unreadableTab: (pid: pid_t, at: Date, status: SiteWatchStatus)?
    @ObservationIgnored var vpnLookup: (interface: String?, name: String?)?
    @ObservationIgnored var leakWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored var leakSchedule: Task<Void, Never>?
    @ObservationIgnored var reachQueued = false
    @ObservationIgnored var reachProbe: @Sendable (String, UInt16, TimeInterval) async -> Int? = { await tcpProbe($0, $1, timeout: $2) }
    @ObservationIgnored var reachability: () async -> Bool = { await anyReachable() }
    @ObservationIgnored var siteQueued = false
    @ObservationIgnored var lastTabHint: ContinuousClock.Instant?
    @ObservationIgnored var tabHintObserver: NSObjectProtocol?
    @ObservationIgnored var diagnosticsTask: Task<Void, Never>?
    @ObservationIgnored var checkTask: Task<Void, Never>?
    @ObservationIgnored var siteTask: Task<Void, Never>?
    @ObservationIgnored var wakeTask: Task<Void, Never>?
    @ObservationIgnored private var pauseTask: Task<Void, Never>?
    @ObservationIgnored var reblockTask: Task<Void, Never>?
    @ObservationIgnored var netDebounce: Task<Void, Never>?
    @ObservationIgnored private var wishWatch: DispatchSourceFileSystemObject?
    @ObservationIgnored private var launchWatch: NSKeyValueObservation?
    @ObservationIgnored var pathMonitor: NWPathMonitor?
    @ObservationIgnored var configurationWatch: NetworkConfigurationWatch?
    @ObservationIgnored var pathSatisfied = true
    @ObservationIgnored var pathRoute: String?
    /// Bumped on each network change or wake, so a check that straddles one isn't published as current.
    @ObservationIgnored var pathChanges = 0
    @ObservationIgnored var lookup: (() async -> (Location, Provider)?)?
    @ObservationIgnored var firewall: (String) async throws -> String = { try await KillSwitch.sudoHelper($0) }
    @ObservationIgnored var holdFirewall: ([String]) throws -> Void = { addresses in
        _ = try runSync("/usr/bin/sudo", ["-n", KillSwitch.helperPath, "hold"] + addresses, timeout: 5)
    }
    @ObservationIgnored var verificationFirewall: ([String]) async throws -> Void = { addresses in
        _ = try await run("/usr/bin/sudo", ["-n", KillSwitch.helperPath, "verify"] + addresses, timeout: 5)
    }
    @ObservationIgnored var strictSleepFirewall: ([String]) throws -> Void = { addresses in
        _ = try runSync("/usr/bin/sudo", ["-n", KillSwitch.helperPath, "verify"] + addresses, timeout: 5)
    }
    /// Runs a script as root, after macOS asked for your password.
    @ObservationIgnored var asRoot: (_ script: String, _ prompt: String) async throws -> Void = { try await Privileged.run($0, prompt: $1) }
    /// macOS's list of VPNs, and starting one.
    @ObservationIgnored var vpnControl: ([String]) async throws -> String = { try await run("/usr/sbin/scutil", ["--nc"] + $0, timeout: 5) }
    @ObservationIgnored var vpnServer: (String) async -> [String] = { await KillSwitch.serverAddresses($0) }
    @ObservationIgnored var verificationTask: Task<Void, Never>?
    @ObservationIgnored var verificationGeneration: Int?
    @ObservationIgnored lazy var verificationAddresses: @MainActor (Bool) async -> [String] = { [weak self] bootstrap in
        let hosts = self?.settings.lookupHosts ?? []
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: KillSwitch.holdAddresses(strict: true, includeLookups: !bootstrap, hosts: hosts))
            }
        }
    }
    @ObservationIgnored var confirm: (Location, Provider, ViolationReason, AppSettings) async -> Bool = confirmLocationViolation
    @ObservationIgnored let testing: Bool
    @ObservationIgnored var preparedHoldAddresses: [String] = []
    @ObservationIgnored var holdPreparationTask: Task<Void, Never>?

    init(settings: AppSettings? = nil, history: [HistoryEntry]? = nil, testing: Bool = false, timelineWriter: TimelineWriter? = nil) {
        self.testing = testing
        self.timelineWriter = timelineWriter ?? (testing || Demo.enabled ? nil : TimelineWriter(save: Store.saveTimeline))
        let local = !testing && !Demo.enabled
        let config = local && settings == nil ? Store.loadSettings() : nil
        let activity = local ? Store.loadActivity() : nil
        self.settings = settings ?? config?.settings ?? (Demo.enabled ? Demo.settings : AppSettings())
        self.history = history ?? activity?.history ?? (Demo.enabled ? Demo.history : [])
        timeline = activity?.timeline ?? []
        storageError = config?.warning
        timelineError = activity?.warning
        settingsNeedRecovery = config?.needsRecovery ?? false
        alibiWish = local && !self.settings.privacyMode ? AlibiHost.readWish() : nil
        if local {
            vpn.name = UserDefaults.standard.string(forKey: UsualVPN.key)
            loadOriginals()
            if self.settings.matchingSystemSettings && !settingsNeedRecovery && storageError == nil {
                _ = captureOriginals()
            }
        }
        self.timelineWriter?.onError = { [weak self] message in self?.timelineError = message }
        if testing {
            systemAccess = .disabled
            lookup = { nil }
            reachability = { false }
            reachProbe = { _, _, _ in nil }
            leakProbe = { _ in LeakStatus() }
            confirm = { _, _, _, _ in false }
            verificationAddresses = { _ in [] }
            firewall = { _ in throw URLError(.unsupportedURL) }
            holdFirewall = { _ in throw URLError(.unsupportedURL) }
            vpnControl = { _ in throw URLError(.unsupportedURL) }
            vpnServer = { _ in [] }
            verificationFirewall = { _ in throw URLError(.unsupportedURL) }
            strictSleepFirewall = { _ in throw URLError(.unsupportedURL) }
            asRoot = { _, _ in throw CocoaError(.userCancelled) }
        }
        // Restore the last outcome so a relaunch doesn't look like a country change.
        if let last = self.history.first {
            prevKind = GeoKind(rawValue: last.status.rawValue)
            prevCode = last.countryCode
            prevIsp = last.isp
        }
    }

    func start() {
        if Demo.enabled { Demo.apply(to: self); return }
        Task { await sensitiveApps.start(monitor: self) }
        watchFirefoxSessions()
        pruneActivity()
        configureSharing()
        if !settingsNeedRecovery { syncLoginItem() }
        rememberFirstStart()
        if needsSetup { setup = FirstSetup() }
        // The setup asks once you've said you want to be told.
        if setup == nil { Task { await mayNotify() } }
        Task {
            await refreshKillSwitchState()
            recordProtection("Connection", "Monitoring started.")
            await reconcileProtection()
            startChecks()
        }
        observeTabHints()
        configureSiteWatch()
        startNetworkWatch()
        prepareSleepHold()
        _ = loop(every: 86_400, delay: 30) { await $0.checkForUpdate() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let previous = self.pathChanges
                self.holdForSleep()
                if self.sensitiveApps.enabled, previous == self.pathChanges { self.markChecking("Mac is going to sleep.") }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.markChecking("Mac woke from sleep."); self?.recheckConnectivity() }
        }
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSystemTimeZone(); self?.refreshProtectedLaunches() }
        }
        NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemRegion = RegionPref.current }
        }
        // Not didLaunchApplicationNotification: it skips menu-bar apps (LSUIElement), and this list doesn't.
        launchWatch = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, change in
            guard change.kind == .insertion, let apps = change.newValue else { return }
            Task { @MainActor in for app in apps { await self?.keepOnHomeTime(app, justLaunched: true) } }
        }
        keepAppsOnHomeTime()
        // A new frontmost app gets its tab read now, not at the next poll.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.unreadableTab?.at = .distantPast
                self?.configureSiteWatch()
            }
        }
    }

    // MARK: Settings

    func binding<T>(_ path: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: path] }, set: { value in self.update { $0[keyPath: path] = value } })
    }

    /// Asks first if this would stop your internet, unless it's `anyway`.
    func update(anyway: Bool = false, _ change: @escaping (inout AppSettings) -> Void) {
        guard !settingsNeedRecovery else { return }
        let old = settings
        var next = settings
        change(&next)
        next.normalize()
        guard next != old else { return }
        if !anyway, let why = stopsInternet(next) {
            asking = (why, { [weak self] in self?.update(anyway: true, change) })
            return
        }
        settings = next
        if old.strictProtection != next.strictProtection { preparedHoldAddresses = [] }
        if Demo.enabled { return Demo.judge(self) }
        let rulesChanged = old.ruleMode != next.ruleMode || old.countries != next.countries
            || old.ispMode != next.ispMode || old.expectedIsps != next.expectedIsps || old.confirmViolations != next.confirmViolations
            || old.connectionProfilesEnabled != next.connectionProfilesEnabled || old.activeProfile != next.activeProfile
            || old.automaticProfiles != next.automaticProfiles || (next.automaticProfiles && old.connectionProfiles != next.connectionProfiles)
            || old.customLookupURL != next.customLookupURL
        let diagnosticsChanged = old.ipv6Check != next.ipv6Check || old.udpCheck != next.udpCheck || old.dnsCheck != next.dnsCheck
        if diagnosticsChanged {
            leakCheckedAt = nil
            leak = LeakStatus()
            if leakInFlight { leakRecheckQueued = true }
        }
        if old.protectionTimeline != next.protectionTimeline { recordProtection("Recording", "Event log turned on.") }
        let last = known
        if rulesChanged {
            markChecking("Location rules changed.")
            geoBefore = last
        }
        if old.sensitiveAppIP != next.sensitiveAppIP || old.intervalMs != next.intervalMs {
            sensitiveApps.approval(nil, interval: next.intervalMs)
            if !testing, sensitiveApps.enabled, old.intervalMs == next.intervalMs { Task { await checkGeo() } }
        }
        refreshProtectedLaunches()
        if testing { return }
        storageError = Store.save(next)
        if old.retentionDays != next.retentionDays { pruneActivity() }
        if old.privacyMode != next.privacyMode { configureSharing() }
        if old.strictProtection != next.strictProtection {
            recordProtection("Settings", "Strict protection \(next.strictProtection ? "enabled" : "disabled").")
            Task {
                await reconcileStrictSetting()
                await checkGeo()
            }
        }

        // Re-run only what the change affects — every geo check is a provider call.
        // A new interval restarts the timer, which runs every check at once.
        let interval = old.intervalMs != next.intervalMs
        if old.launchAtLogin != next.launchAtLogin { syncLoginItem() }
        if interval { startChecks() }
        let sitesChanged = old.browserWatch != next.browserWatch || old.siteRules != next.siteRules
        if !interval, rulesChanged || (sitesChanged && (kill.active || killInFlight)) {
            Task {
                await endStop()
                await reconcileProtection() // strict mode holds it until the check is done
                await checkGeo()
            }
        }
        if old.domains != next.domains {
            // Show the edit now: a probe still in flight holds the old list for up to 8 s,
            // which made a removed host look impossible to remove.
            let hosts = next.domains.compactMap(normalizeDomain)
            reach = hosts.map { host in reach.first { $0.host == host } ?? ReachResult(host: host) }
            if !interval { Task { await checkReach() } }
        }
        if sitesChanged {
            site = SiteWatchStatus()
            if !next.browserWatch || next.siteRules.isEmpty { reportTriggerState("site", .clear); siteAlertKey = nil }
            configureSiteWatch()
        }
        if old.holdOnWake != next.holdOnWake || old.killSwitch != next.killSwitch || old.strictProtection != next.strictProtection { prepareSleepHold() }
        if diagnosticsChanged { startLeakSchedule() }
        if !changingMatching, next.matchingSystemSettings && (old.homeTimeZone != next.homeTimeZone || old.homeRegion != next.homeRegion
            || old.followAlibi != next.followAlibi || old.privacyMode != next.privacyMode) {
            Task { await syncTimeZone() }
        }
        if next.matchTimeZone && (!old.matchTimeZone || old.homeTimeZone != next.homeTimeZone || old.homeTimeApps != next.homeTimeApps) {
            keepAppsOnHomeTime()
        }
        if old.checkUpdates != next.checkUpdates || old.installUpdates != next.installUpdates { Task { await checkForUpdate() } }
        // Turned on: a fresh check writes the file, rather than an answer that may predate a network change.
        if old.sharesStatus != next.sharesStatus {
            if next.sharesStatus { Task { await checkGeo() } } else { sharingError = StatusFile.remove() }
        }
    }

    private func configureSharing() {
        wishWatch?.cancel()
        wishWatch = nil
        if !settings.sharesStatus { sharingError = StatusFile.remove() }
        alibiError = AlibiHost.setSharing(!settings.privacyMode)
        if settings.privacyMode {
            alibiWish = nil
        } else {
            AlibiHost.install()
            AlibiHost.announce()
            watchAlibiWish()
        }
    }

    /// Alibi's host keeps the All sites cover in the app's folder. Atomic writes swap the file, so
    /// watch the folder; other files there change too, and an unchanged cover is ignored.
    private func watchAlibiWish() {
        try? FileManager.default.createDirectory(at: Store.dir, withIntermediateDirectories: true)
        let folder = open(Store.dir.path, O_EVTONLY)
        guard folder >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.alibiWishChanged() }
        }
        source.setCancelHandler { close(folder) }
        source.resume()
        wishWatch = source
    }

    private func alibiWishChanged() {
        if rereadAlibiWish() && settings.matchingSystemSettings && settings.followAlibi { Task { await syncTimeZone() } }
    }

    /// Reads Alibi's cover from its hosts' files again, and says whether it changed. Each check does
    /// this too: a host Chrome killed outright leaves its file behind, and the folder doesn't change.
    @discardableResult
    func rereadAlibiWish() -> Bool {
        guard !settings.privacyMode else { return false }
        let wish = AlibiHost.readWish()
        guard wish != alibiWish else { return false }
        alibiWish = wish
        log.info("Alibi's location for all sites: \(wish?.zone ?? "none, so the connection's")")
        return true
    }

    private func syncLoginItem() {
        do {
            if settings.launchAtLogin { try SMAppService.mainApp.register() }
            else if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("Login item sync failed: \(error.localizedDescription)")
        }
    }

    func clearHistory() {
        if !testing, let error = Store.save([HistoryEntry]()) { storageError = error; return }
        history = []
    }

    // MARK: Pause

    func pause(for seconds: Double = 3600) {
        pausedUntil = Date().addingTimeInterval(seconds)
        pauseTask?.cancel()
        pauseTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.resume() }
        }
    }

    func resume() {
        pauseTask?.cancel()
        pausedUntil = nil
        // Whatever went wrong during the pause was never announced or acted on, so treat it as new.
        treatViolationAsNew()
        siteAlertKey = nil
        leakAlertKey = nil
        Task { await checkAll() }
    }

    /// The next violating check counts as new: it alerts and can engage the kill switch again.
    func treatViolationAsNew() { if prevKind == .violation { prevKind = nil } }

    // MARK: Updates

    func checkForUpdate() async {
        guard settings.checkUpdates else { latestRelease = nil; return }
        guard await fetchLatestRelease(), latestRelease != nil, settings.installUpdates, canInstallUpdates else { return }
        // Never restart under the user's hands: wait until they're in another app.
        while NSApp.isActive { try? await Task.sleep(for: .seconds(60)) }
        if settings.checkUpdates && settings.installUpdates { await installUpdate() }
    }

    /// Asks GitHub for the latest release, without installing it. False if GitHub couldn't be reached.
    @discardableResult
    func fetchLatestRelease() async -> Bool {
        guard let json = try? await fetchJSON("https://api.github.com/repos/doxigo/whereabouts/releases/latest") else { return false }
        latestRelease = newerRelease(json, than: appVersion)
        lastUpdateCheck = Date()
        return true
    }

    /// Installs `latestRelease` and quits so the new copy opens. False if it couldn't,
    /// with this copy still in place.
    @discardableResult
    func installUpdate() async -> Bool {
        guard let release = latestRelease, !installingUpdate, canInstallUpdates else { return false }
        installingUpdate = true
        defer { installingUpdate = false }
        do {
            try await installRelease(release)
        } catch {
            log.error("Update to \(release.version) failed: \(error.localizedDescription)")
            return false
        }
        log.info("Updated to \(release.version) — relaunching")
        NSApp.terminate(nil)
        return true
    }

    // MARK: Alerts

    /// A new alert on the same `topic` (the title by default) replaces the old one in Notification Center.
    func notify(_ title: String, _ body: String, sound: Bool = false, topic: String? = nil) {
        if Demo.enabled || pausedUntil != nil { return }
        if body == Self.unsureStop { toldUnsure = true }
        // The checks read here what would be sent.
        if testing { return NotificationCenter.default.post(name: .init("notify"), object: self, userInfo: ["words": [title, body, topic ?? title], "sound": sound]) }
        if sound && settings.alerts.sound { NSSound.beep() }
        if settings.alerts.notifications { post(title, body, topic: topic ?? title) }
    }

    func post(_ title: String, _ body: String, topic: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: topic, content: content, trigger: nil)
        let asked = Date.now
        // Before macOS has your answer, it would drop it. Long after, it would be old news.
        Task { if await mayNotify(), Date.now.timeIntervalSince(asked) < 60 { try? await UNUserNotificationCenter.current().add(request) } }
    }

    /// macOS asks you the first time. After that it only repeats your answer.
    @discardableResult func mayNotify() async -> Bool {
        let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        await checkMuted()
        return allowed
    }

    /// You can change your answer in System Settings at any time. Without one, macOS shows nothing either.
    func checkMuted() async {
        muted = await withCheckedContinuation { done in
            UNUserNotificationCenter.current().getNotificationSettings { done.resume(returning: [.denied, .notDetermined].contains($0.authorizationStatus)) }
        }
    }
}
