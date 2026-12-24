import AppKit

struct PreflightSignal: Identifiable {
    enum State { case passed, failed, waiting, disabled }
    let id: String
    let state: State
    let detail: String

    init(_ name: String, _ state: State, _ detail: String) {
        id = name
        self.state = state
        self.detail = detail
    }
}

struct PreflightResult {
    let passed: Bool
    let message: String

    static func refused(_ reason: String) -> Self { Self(passed: false, message: reason) }
}

struct PreflightReport {
    let signals: [PreflightSignal]
    var failed: PreflightSignal? { signals.first { $0.state == .failed || $0.state == .waiting } }
    var passed: Bool { failed == nil }

    init(settings: AppSettings, geo: GeoStatus, leak: LeakStatus, zone: String, locationCurrent: Bool,
         diagnosticsCurrent: Bool, firewall: KillSwitchStatus, settingsError: String? = nil) {
        var results: [PreflightSignal] = []
        if let settingsError { results.append(.init("Settings", .failed, settingsError)) }
        if firewall.degraded || firewall.error != nil || (settings.killSwitch && firewall.needsSetup) {
            results.append(.init("Firewall", .failed, "Not confirmed"))
        } else if firewall.active {
            results.append(.init("Firewall", .failed, firewall.held ? "The internet is held" : "The internet is stopped"))
        }
        let location = geo.location
        if !settings.hasLocationRules && settings.sensitiveAppIP.isEmpty {
            results.append(.init("Location", .failed, "Add a location rule or an IPv4 address."))
        } else if geo.kind == .violation {
            results.append(.init("Location", .failed, geo.message))
        } else if geo.kind != .safe || location == nil {
            results.append(.init("Location", .waiting, geo.message))
        } else if !permitsSensitiveApps(geo.kind, location: location, settings: settings) {
            let mismatch = !settings.sensitiveAppIP.isEmpty && settings.sensitiveAppIP != location?.ip
            results.append(.init("Location", .failed, mismatch ? "Public IPv4 does not match." : "Missing IPv4 or provider information."))
        } else if !locationCurrent {
            results.append(.init("Location", .waiting, "Waiting for a fresh location."))
        } else {
            results.append(.init("Location", .passed, location?.cityPlace ?? "Allowed"))
        }
        if let asn = location?.asn, asn > 0, asn <= Int(UInt32.max) {
            let matches = !settings.connectionProfilesEnabled || settings.activeProfile?.asns.contains(asn) == true
            results.append(.init("ASN", matches ? .passed : .failed, matches ? "AS\(asn)" : "AS\(asn) is outside the profile."))
        } else {
            results.append(.init("ASN", .waiting, "Unknown network number"))
        }
        if let issue = location?.metadataIssue {
            results.append(.init("Location data", .waiting, issue))
        } else if let exitZone = location?.timeZone {
            let matches = sameTimeZone(zone, exitZone)
            results.append(.init("Time zone", matches ? .passed : .failed,
                                 matches ? zoneName(zone) : "Mac uses \(zoneName(zone)), exit uses \(zoneName(exitZone))."))
        } else {
            results.append(.init("Time zone", .waiting, "Unknown exit time zone"))
        }
        func diagnostic(_ name: String, _ enabled: Bool, _ clear: Bool, _ detail: String) -> PreflightSignal {
            guard enabled else { return .init(name, .disabled, "Off") }
            guard diagnosticsCurrent else { return .init(name, .waiting, "Waiting for a fresh result.") }
            return .init(name, clear ? .passed : .failed, detail)
        }
        if settings.dnsCheck && diagnosticsCurrent && [.unknown, .inconclusive].contains(leak.dns.state) {
            results.append(.init("DNS", .waiting, leak.dns.label))
        } else {
            results.append(diagnostic("DNS", settings.dnsCheck, leak.dns.state == .ok, leak.dns.label))
        }
        results.append(diagnostic("IPv6", settings.ipv6Check, [.none, .ok].contains(leak.ipv6.state), leak.ipv6.label))
        results.append(diagnostic("UDP", settings.udpCheck, leak.udp.state == .ok, leak.udp.label))
        if settings.matchTimeZone, let home = settings.homeTimeZone, !sameTimeZone(home, zone),
           !Set(settings.homeTimeApps).isDisjoint(with: settings.sensitiveAppIDs) {
            results.append(.init("Home time", .failed, "A selected app is set to use a different time zone."))
        }
        signals = results
    }
}

extension Monitor {
    var needsLeakEvidence: Bool { settings.ipv6Check || settings.udpCheck || settings.dnsCheck }

    var preflightDeadline: DispatchTime? {
        guard let checkedAt = sensitiveApps.checkedAt else { return nil }
        var deadline = checkedAt + .milliseconds(min(settings.intervalMs + 15_000, 90_000))
        if needsLeakEvidence {
            guard let leakCheckedAt else { return nil }
            let now = DispatchTime.now()
            let remaining = ContinuousClock.now.duration(to: leakCheckedAt + .seconds(90))
            guard remaining > .zero else { return nil }
            let parts = remaining.components
            deadline = min(deadline, now + Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
        }
        return deadline > .now() ? deadline : nil
    }

    var preflightReport: PreflightReport {
        var rules = effectiveSettings
        rules.sensitiveAppIDs = selectedSensitiveApps
        let locationCurrent = sensitiveApps.checkedAt.map { $0 + .milliseconds(min(settings.intervalMs + 15_000, 90_000)) > .now() } ?? false
        let diagnosticsCurrent = leakCheckedAt.map { $0.duration(to: .now) < .seconds(90) } ?? false
        return PreflightReport(settings: rules, geo: geo, leak: leak, zone: systemTimeZone,
                               locationCurrent: locationCurrent, diagnosticsCurrent: diagnosticsCurrent,
                               firewall: kill, settingsError: settingsError)
    }

    func refreshProtectedLaunches() {
        sensitiveApps.refreshPolicy()
    }

    func runPreflight() async -> PreflightResult { await preflight(launch: nil) }

    func launchProtectedApp(_ bundleID: String) async -> PreflightResult { await preflight(launch: bundleID) }

    func launchTemporaryFirefox(_ options: FirefoxOptions, protected: Bool) async -> PreflightResult {
        await preflight(launch: options.edition.rawValue, firefox: options, protected: protected)
    }

    private func preflight(launch id: String?, firefox: FirefoxOptions? = nil, protected: Bool = true) async -> PreflightResult {
        guard !Demo.enabled, !sensitiveApps.preflighting else { return .refused("A check is already in progress.") }
        if let id {
            guard !testing, !sensitiveApps.busy else { return .refused("App launch is unavailable.") }
            if protected {
                guard sensitiveApps.canLaunch(id) else { return .refused("Turn on “Protect these apps” and “Only if every check is fine” first.") }
            } else if firefox == nil || (sensitiveApps.enabled && sensitiveApps.apps.contains(id)) {
                return .refused("App Protection covers this app. Open it from there.")
            }
            guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
                return .refused("Quit the app first to include all its connections.")
            }
        }
        sensitiveApps.preflighting = true
        defer { sensitiveApps.preflighting = false }
        let generation = pathChanges, policy = settings, filterGeneration = sensitiveApps.policyGeneration
        let started = DispatchTime.now(), startClock = ContinuousClock.now
        func current() -> Bool {
            !Task.isCancelled && generation == pathChanges && policy == settings
                && (id == nil || filterGeneration == sensitiveApps.policyGeneration)
                && (sensitiveApps.checkedAt.map { $0 >= started } ?? false)
                && (!needsLeakEvidence || (leakCheckedAt.map { $0 >= startClock } ?? false))
                && preflightDeadline != nil
        }
        let fresh = await freshDiagnostics()
        if !testing, settings.matchingSystemSettings { await syncTimeZone() }
        if !testing { refreshSystemTimeZone() }
        if let signal = preflightReport.failed { return .refused("\(signal.id) · \(signal.detail)") }
        guard fresh, current() else { return .refused("Results expired or the connection changed. Check again.") }
        guard let id else { return PreflightResult(passed: true, message: "All required checks passed.") }

        let exit = geo.verifiedLocation
        if protected {
            guard await sensitiveApps.requestConfirmation(for: id) else {
                return .refused("The filter did not confirm access for this app. Check its status and retry.")
            }
        }
        func ready() -> Bool {
            current() && preflightReport.passed && exit != nil && exit == geo.verifiedLocation
                && !sensitiveApps.busy && (!protected || sensitiveApps.confirmed(id))
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              Bundle(url: url)?.bundleIdentifier == id else { return .refused("The selected application could not be found.") }
        let config = NSWorkspace.OpenConfiguration()
        let home = settings.matchTimeZone && settings.homeTimeApps.contains(id) ? settings.homeTimeZone : nil
        if let home {
            guard sameTimeZone(home, systemTimeZone) else { return .refused("This app is set to use a different home time zone.") }
            config.environment = ["TZ": home]
        }
        guard !homeTimeReopening.contains(id), NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty, ready() else {
            return .refused("The app or protection status changed. Check again.")
        }
        homeTimeReopening.insert(id)
        defer { homeTimeReopening.remove(id) }
        var profile: FirefoxProfile?
        defer { if let profile { discardFirefoxProfile(profile) } }
        do {
            if let firefox {
                let temporary = try FirefoxProfile(options: firefox, exit: exit)
                profile = temporary
                config.arguments = temporary.arguments
                config.createsNewApplicationInstance = true
                config.allowsRunningApplicationSubstitution = false
            }
            guard ready() else { return .refused("The connection changed. Check again.") }
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            if home != nil, app.bundleIdentifier == id { homeTimeOpened[id] = app.processIdentifier }
            guard app.bundleIdentifier == id, !app.isTerminated else { return .refused("The application did not start.") }
            if let temporary = profile {
                firefoxSessions[app.processIdentifier] = FirefoxSession(profile: temporary,
                    sharedExit: firefox?.offerLocation == true ? exit : nil)
                profile = nil
            }
            guard ready() else {
                if firefox != nil { app.terminate() }
                return .refused("Protection changed during launch. Check the app and connection.")
            }
            let detail = protected ? "with app protection" : "after a one-time check"
            return PreflightResult(passed: true, message: "Opened \(app.localizedName ?? id) \(detail).")
        } catch { return .refused("Unable to open the app. \(error.localizedDescription)") }
    }
}
