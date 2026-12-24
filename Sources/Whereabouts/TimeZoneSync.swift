import AppKit

// Match the Mac's time zone to the connection: while a VPN is up the system zone
// follows the exit (so nothing on the Mac contradicts the IP), otherwise it goes
// home. Changing the zone needs root, so a one-time admin prompt installs a
// helper that accepts nothing but a valid zone name. The region follows along;
// it's a per-user preference, so it needs no helper.

enum TimeZoneHelper {
    static let helperPath = "\(Privileged.appDir)/timezone-helper.sh"
    static let sudoersPath = "/etc/sudoers.d/whereabouts-timezone"

    static let helperScript = #"""
    #!/bin/bash
    # Whereabouts time zone helper: sets the system time zone, nothing else.
    set -uo pipefail
    ZONE="${1:-}"
    if ! [[ "$ZONE" =~ ^[A-Za-z]+(/[A-Za-z0-9_+-]+){0,2}$ ]] || [ ! -f "/usr/share/zoneinfo/$ZONE" ]; then
      echo "whereabouts: invalid time zone" >&2
      exit 2
    fi
    /usr/sbin/systemsetup -settimezone "$ZONE" >/dev/null 2>&1
    # If systemsetup didn't take, set the link it manages and announce the change.
    case "$(/usr/bin/readlink /etc/localtime)" in
      */zoneinfo/"$ZONE") ;;
      *) /bin/ln -sfn "/var/db/timezone/zoneinfo/$ZONE" /etc/localtime 2>/dev/null && /usr/bin/notifyutil -p com.apple.system.timezone ;;
    esac
    case "$(/usr/bin/readlink /etc/localtime)" in
      */zoneinfo/"$ZONE") echo "$ZONE" ;;
      *) echo "whereabouts: could not set the time zone" >&2; exit 3 ;;
    esac
    """#

    static func setupScript(user: String) -> String {
        // The helper validates its one argument, so the grant can allow any.
        Privileged.installScript(helperPath: helperPath, helper: helperScript, sudoersPath: sudoersPath,
                                 grants: ["\(user) ALL=(root) NOPASSWD: \(Privileged.sudoersPath(helperPath)) *"])
    }

    static let teardownScript = """
    #!/bin/bash
    set -eu
    /bin/rm -f \(Privileged.q(sudoersPath)) \(Privileged.q(helperPath))
    /bin/rmdir \(Privileged.q(Privileged.appDir)) 2>/dev/null || true
    """

    static func set(_ zone: String) async throws {
        _ = try await run("/usr/bin/sudo", ["-n", helperPath, zone], timeout: 15)
    }

    /// Whether the helper takes `zone`, by its own test: a name of letters, then up to two parts of
    /// letters, digits, _, + or -, naming a file in the zone database. Foundation takes more (EST5EDT,
    /// GMT+0330), and the helper would refuse those on every check.
    static func accepts(_ zone: String) -> Bool {
        let letter = { (c: Character) in c.isASCII && c.isLetter }
        let parts = zone.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), let first = parts.first, !first.isEmpty, first.allSatisfy(letter),
              parts.dropFirst().allSatisfy({ part in
                  !part.isEmpty && part.allSatisfy { letter($0) || ($0.isASCII && $0.isNumber) || "_+-".contains($0) }
              }) else { return false }
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: "/usr/share/zoneinfo/\(zone)", isDirectory: &folder) && !folder.boolValue
    }

    /// "Set time zone automatically using your current location": while it's on,
    /// macOS keeps switching the zone back. Asked of CoreTime, which System Settings
    /// uses — the old /Library/Preferences/com.apple.timezone.auto flag no longer
    /// tracks the switch, and the real store (/var/db/timed) is root-only.
    static var automaticIsOn: Bool { coreTimeAutomaticZone?() ?? false }

    // ponytail: private CoreTime symbol looked up at runtime. If Apple removes it this
    // reads "off" rather than wrongly locking the feature; the cost is a zone tug-of-war.
    private static let coreTimeAutomaticZone: (@convention(c) () -> Bool)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/CoreTime.framework/CoreTime", RTLD_LAZY),
              let symbol = dlsym(handle, "TMIsAutomaticTimeZoneEnabled") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) () -> Bool).self)
    }()
}

/// The Mac's region (System Settings › General › Language & Region). Only the
/// region changes; the language and any format overrides stay as they are.
enum RegionPref {
    private static var locale: String {
        CFPreferencesCopyAppValue("AppleLocale" as CFString, kCFPreferencesAnyApplication) as? String ?? Locale.current.identifier
    }

    static var current: String? { Locale(identifier: locale).region?.identifier }

    static func set(_ code: String) -> Bool {
        let (any, user, host) = (kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        CFPreferencesSetValue("AppleLocale" as CFString, regionLocale(locale, code) as CFString, any, user, host)
        guard CFPreferencesSynchronize(any, user, host) else { return false }
        // Running apps re-read the locale on this; without it they keep the old region until relaunched.
        DistributedNotificationCenter.default().postNotificationName(.init("AppleLanguagePreferencesChangedNotification"),
                                                                     object: nil, userInfo: nil, deliverImmediately: true)
        return true
    }
}

/// `identifier` with its region set to `code`: the rg override, dropped when the language already says it.
func regionLocale(_ identifier: String, _ code: String) -> String {
    var c = Locale.Components(identifier: identifier)
    c.region = c.languageComponents.region?.identifier == code ? nil : Locale.Region(code)
    return Locale(components: c).identifier
}

extension Monitor {
    func refreshSystemTimeZone() {
        let zone = systemAccess.zone()
        if zone != systemTimeZone { systemTimeZone = zone }
    }

    func syncTimeZone() async {
        guard !Demo.enabled, !settingsNeedRecovery, !changingMatching, settings.matchingSystemSettings else { return }
        if let matchingTask {
            matchingQueued = true
            await matchingTask.value
            return
        }
        let task = Task {
            repeat {
                matchingQueued = false
                await matchCurrentConnection()
            } while matchingQueued && !changingMatching
            matchingTask = nil
        }
        matchingTask = task
        await task.value
    }

    private func matchCurrentConnection() async {
        guard !changingMatching, storageError == nil, captureOriginals() else { return }
        let path = pathChanges, location = geo.verifiedLocation, wish = alibiPlace
        let onVpn = followsConnectionZone(location: location, vpnName: geo.vpnName)
        let home = settings.homeTimeZone ?? originals.zone
        let homeRegion = settings.homeRegion ?? originals.region
        let automatic = systemAccess.automatic()
        let zone = settings.matchTimeZone && !automatic ? home.flatMap {
            timeZoneTarget(wish: wish, exitZone: location?.timeZone, onVpn: onVpn, connectionKnown: location != nil, home: $0)
        } : nil
        let region = settings.matchRegion ? homeRegion.flatMap {
            regionTarget(wish: wish, exitCountry: location?.countryCode, onVpn: onVpn, connectionKnown: location != nil, home: $0)
        } : nil

        func current() -> Bool {
            !changingMatching && path == pathChanges && location == geo.verifiedLocation && wish == alibiPlace
                && home == (settings.homeTimeZone ?? originals.zone) && homeRegion == (settings.homeRegion ?? originals.region)
                && onVpn == followsConnectionZone(location: location, vpnName: geo.vpnName)
                && (zone == nil || !systemAccess.automatic())
        }
        func verified() async -> Bool {
            guard current() else { return false }
            guard wish?.zone == nil, let location else { return true }
            let result = await systemAccess.checkExit(location, settings.customLookupURL)
            guard current() else { return false }
            if result == .current { return true }
            matchingVerificationError = "Waiting for a stable public IP before changing your Mac settings."
            if result == .changed {
                markChecking("The exit changed during system settings verification.")
                // A rotating proxy can give every request a different IP.
                if !testing, lastExitMismatch.map({ $0.duration(to: .now) >= .seconds(30) }) ?? true {
                    lastExitMismatch = .now
                    recheckConnectivity()
                }
            }
            return false
        }

        refreshSystemTimeZone()
        let previous = systemTimeZone
        let changeZone = zone.map { !sameTimeZone(previous, $0) } ?? false
        let currentRegion = systemAccess.region()
        if currentRegion != systemRegion { systemRegion = currentRegion }
        let changeCountry = region.map { currentRegion != $0 } ?? false
        if region != nil && !changeCountry { regionError = nil }
        if changeZone || changeCountry {
            guard await verified() else {
                if !testing { AlibiHost.publishSystem(nil) }
                return
            }
        }
        if zone != nil || region != nil { matchingVerificationError = nil }
        var newZone: String?
        if let zone {
            var failed = false
            if changeZone {
                do {
                    guard TimeZoneHelper.accepts(zone) else { throw CocoaError(.fileReadInvalidFileName) }
                    try await systemAccess.setZone(zone)
                } catch { failed = true }
                refreshSystemTimeZone()
                guard await verified() else {
                    if !testing { AlibiHost.publishSystem(nil) }
                    refreshSystemTimeZone()
                    if !changingMatching, sameTimeZone(systemTimeZone, zone), !systemAccess.automatic() {
                        await undoStaleChange(previous)
                    }
                    return
                }
                refreshSystemTimeZone()
            }
            if failed || !sameTimeZone(systemTimeZone, zone) {
                if !testing { AlibiHost.publishSystem(nil) }
                timeZoneError = "Couldn't confirm \(zoneName(zone)). Turn time zone matching off and on to repair the helper."
            } else {
                timeZoneError = nil
                if !testing { AlibiHost.publishSystem(systemTimeZone) }
                if changeZone { newZone = zone }
            }
        } else if !testing { AlibiHost.publishSystem(nil) }

        var newRegion: String?
        if let region, current(), changeCountry, changeRegion(to: region) { newRegion = region }
        guard newZone != nil || newRegion != nil else { return }
        let words = matchWords(zone: newZone, region: newRegion, home: newZone.map { $0 == home } ?? (newRegion == homeRegion),
                               alibi: newZone.map { $0 == wish?.zone } ?? (newRegion == wish?.country))
        notify(words.title, words.body, topic: newZone == nil ? "region" : "clock")
    }

    /// What the app just changed on this Mac, and why. The clock and the region mostly change together: that's one message.
    func matchWords(zone: String?, region: String?, home: Bool, alibi: Bool) -> (title: String, body: String) {
        let why = "Whereabouts set it \(home ? "back to what you have at home" : alibi ? "to match your place in Alibi" : "to match where you appear")."
        let setting = region.map { "Your region setting is now \(Countries.name($0) ?? $0)" }
        guard let zone else { return (setting ?? "", why) }
        return ("Your clock now shows \(zoneCity(zone)) time", ([why] + [setting.map { $0 + "." }].compactMap { $0 }).joined(separator: " "))
    }

    private func undoStaleChange(_ previous: String) async {
        do {
            try await systemAccess.setZone(previous)
            refreshSystemTimeZone()
            guard sameTimeZone(systemTimeZone, previous) else { throw CocoaError(.fileWriteUnknown) }
        } catch { timeZoneError = "The connection changed and the previous time zone couldn't be restored." }
    }
}

func followedPlace(_ wish: AlibiWish?, _ s: AppSettings) -> AlibiWish? {
    s.matchingSystemSettings && s.followAlibi && !s.privacyMode ? wish : nil
}

func followsConnectionZone(location: Location?, vpnName: String?) -> Bool {
    vpnName != nil || (location != nil && location?.isVpn != false)
}

/// Where the Mac's clock should be. A place Alibi has you in for all sites comes first; otherwise,
/// Alibi off or not, the VPN's exit while one is up, and home without one. nil: no answer yet.
func timeZoneTarget(wish: AlibiWish?, exitZone: String?, onVpn: Bool, connectionKnown: Bool, home: String) -> String? {
    if let zone = wish?.zone { return zone }
    guard connectionKnown else { return nil }
    return onVpn ? exitZone : home
}

/// The region to go with it: the country of Alibi's place (home if its locale names none), otherwise
/// the exit's while a VPN is up, and home without one. nil: no answer yet.
func regionTarget(wish: AlibiWish?, exitCountry: String?, onVpn: Bool, connectionKnown: Bool, home: String) -> String? {
    if wish?.zone != nil { return wish?.country ?? home }
    guard connectionKnown else { return nil }
    return onVpn ? exitCountry : home
}

// MARK: - Apps on home time

// An app reads TZ once, as it starts, and keeps that zone whatever the Mac does after. So an app on
// the list is opened with TZ set to home, as `open --env TZ=<home>` would, and one that started
// without it (from the Dock, a login item, its own updater) is quit and opened again.

extension Monitor {
    func keepAppsOnHomeTime() {
        for app in NSWorkspace.shared.runningApplications { Task { await keepOnHomeTime(app, justLaunched: false) } }
    }

    func keepOnHomeTime(_ app: NSRunningApplication, justLaunched: Bool) async {
        guard settings.matchTimeZone, let home = settings.homeTimeZone, app != .current, firefoxSessions[app.processIdentifier] == nil,
              let id = app.bundleIdentifier, settings.homeTimeApps.contains(id), let url = app.bundleURL else { return }
        guard !isOwnReopen(id, pid: app.processIdentifier, reopening: homeTimeReopening, opened: homeTimeOpened),
              offHomeTime(processEnvironment(app.processIdentifier), home: home, justLaunched: justLaunched) else { return }
        homeTimeReopening.insert(id)
        defer { homeTimeReopening.remove(id) }
        let activate = justLaunched || app.isActive
        let config = NSWorkspace.OpenConfiguration()
        config.environment = ["TZ": home]
        config.activates = activate
        var app = app
        // More than once: a click in the Dock while the app is still quitting opens it first, without TZ,
        // and opening it then only hands that copy back.
        for _ in 1...3 {
            // An app that won't quit, say over unsaved work, is left as it is.
            guard app.terminate() else { return }
            // Some take a while: Claude stops its sessions and servers first, well past 10 seconds.
            let deadline = Date().addingTimeInterval(45)
            // The process itself, not isTerminated: for Claude that flips seconds after it exits, or never,
            // which left it closed, or let a click in the Dock open it first.
            let pid = app.processIdentifier
            while processExists(pid), Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            guard !processExists(pid) else {
                log.error("\(id, privacy: .public) didn't quit, so it stays on the Mac's time zone until it's opened again")
                return
            }
            do {
                app = try await open(url, config, replacing: pid)
            } catch {
                log.error("Couldn't reopen \(id, privacy: .public) on home time: \(error.localizedDescription, privacy: .public)")
                return
            }
            if !offHomeTime(processEnvironment(app.processIdentifier), home: home, justLaunched: false) {
                homeTimeOpened[id] = app.processIdentifier
                log.notice("Reopened \(id, privacy: .public) on home time, \(home, privacy: .public)")
                return
            }
        }
        log.error("\(id, privacy: .public) keeps opening without the home time zone")
    }
}

/// Opens the app at `url` in place of `gone`, the copy that just quit. LaunchServices hears of an exit a
/// moment after the process ends, and an open before then goes to the copy that quit: it fails with
/// procNotFound, or hands that copy back. Dato quits fast enough to lose that race every time, and was
/// left closed. So it tries again, for up to 10 seconds, until a new copy runs. Without a word from macOS, which
/// would otherwise say that the app "is not open anymore" for every try: ten times over after a restart.
func open(_ url: URL, _ config: NSWorkspace.OpenConfiguration, replacing gone: pid_t) async throws -> NSRunningApplication {
    config.promptsUserIfNeeded = false
    for attempt in 1...40 {
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            if app.processIdentifier != gone { return app }
        } catch where attempt < 40 {}
        try? await Task.sleep(for: .milliseconds(250))
    }
    throw POSIXError(.ESRCH)
}

/// Whether `pid` is still a process (one of another user's counts: it can't be signalled, but it's there).
func processExists(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

/// Whether this launch of `id` is this app's own reopen: one under way, or the very copy it opened (an Apple
/// app's environment can't be read back to tell). Any other launch, however soon after, is checked as usual.
func isOwnReopen(_ id: String, pid: pid_t, reopening: Set<String>, opened: [String: pid_t]) -> Bool {
    reopening.contains(id) || opened[id] == pid
}

/// Whether an app on the list has to be reopened on `home`. An environment macOS hides (Apple's own
/// apps) can't be checked, so such an app is reopened only as it starts.
func offHomeTime(_ env: [String: String]?, home: String, justLaunched: Bool) -> Bool {
    env.map { $0["TZ"] != home } ?? justLaunched
}

/// A process's environment as it started, read the way `ps -E` does. nil when macOS hides it, as it
/// does for Apple's own apps (only the path and arguments come back), or for another user's process.
func processEnvironment(_ pid: pid_t) -> [String: String]? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return nil }
    let argc = buffer.withUnsafeBytes { Int($0.load(as: Int32.self)) }
    // argc, then the executable path, its padding, the arguments and the environment, NUL-separated.
    // ponytail: skipping empty strings miscounts an empty argument, which an app opened by macOS doesn't have.
    var env: [String: String] = [:]
    for entry in buffer[4..<size].split(separator: 0).dropFirst(1 + argc) {
        let text = String(decoding: entry, as: UTF8.self)
        guard let eq = text.firstIndex(of: "="), env[String(text[..<eq])] == nil else { continue }
        env[String(text[..<eq])] = String(text[text.index(after: eq)...])
    }
    return env.isEmpty ? nil : env
}
