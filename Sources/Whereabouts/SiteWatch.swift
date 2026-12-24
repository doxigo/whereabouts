import AppKit

// Per-site location rules: reads the frontmost browser's active tab and alerts
// when the IP location is wrong for that site (e.g. a bank that should only see one city).

private enum BrowserKind { case chromium, webkit, firefox }

// Keyed by lowercased app name. Chromium and WebKit browsers script their tabs;
// Firefox-family browsers don't, so they get a best-effort accessibility read.
private let browsers: [String: BrowserKind] = [
    "google chrome": .chromium, "google chrome canary": .chromium, "google chrome beta": .chromium,
    "google chrome dev": .chromium, "chromium": .chromium, "brave browser": .chromium,
    "brave browser beta": .chromium, "brave browser nightly": .chromium, "microsoft edge": .chromium,
    "microsoft edge beta": .chromium, "microsoft edge dev": .chromium, "microsoft edge canary": .chromium,
    "arc": .chromium, "dia": .chromium, "vivaldi": .chromium, "opera": .chromium, "opera gx": .chromium,
    "sidekick": .chromium, "yandex": .chromium,
    "safari": .webkit, "safari technology preview": .webkit, "orion": .webkit,
    "firefox": .firefox, "firefox developer edition": .firefox, "firefox nightly": .firefox,
    "librewolf": .firefox, "zen": .firefox, "zen browser": .firefox, "waterfox": .firefox,
    "tor browser": .firefox, "mullvad browser": .firefox,
]

/// Matches the rule's domain exactly or as a parent domain.
func matchRule(_ host: String, _ rules: [SiteRule]) -> SiteRule? {
    rules.filter { host == $0.domain || host.hasSuffix("." + $0.domain) }
        .max { $0.domain.count < $1.domain.count }
}

func locationSatisfies(_ location: Location, _ rule: SiteRule) -> Bool {
    rule.locations.contains { required in
        location.countryCode?.uppercased() == required.countryCode
            && (required.city.map { $0.lowercased() == location.city?.trimmingCharacters(in: .whitespaces).lowercased() } ?? true)
    }
}

/// How a script names a running browser: by bundle ID, so a renamed or localized app still resolves.
/// The ID goes into the script's source, so one that isn't plainly an ID is never used: a quote in it
/// would end the string and run the rest as script, with this app's Automation grants. `name` is one
/// of the browser names above.
func appleScriptTarget(bundleID: String?, name: String) -> String {
    if let id = bundleID, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }) {
        return "application id \"\(id)\""
    }
    return "application \"\(name)\""
}

func isAutomationDenied(_ error: Error) -> Bool {
    let text = "\(error)"
    return ["-1743", "Not authorized", "not allowed", "assistive access"].contains { text.contains($0) }
}

func runAppleScript(_ source: String, timeout: Int = 2) async throws -> String {
    let source = "with timeout of \(timeout) seconds\n\(source)\nend timeout"
    return try await run("/usr/bin/osascript", ["-e", source], timeout: Double(timeout + 1))
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func fourCC(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

/// The scripting dictionary's codes for a window's front tab and that tab's URL.
struct TabCodes { let tab, url: String }

/// `get URL of <front tab> of window 1`. Addressed by pid, so it never launches a browser that just quit.
func activeTabEvent(pid: pid_t, codes: TabCodes) -> NSAppleEventDescriptor {
    func object(_ want: String, _ form: String, _ key: NSAppleEventDescriptor, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC(want)), forKeyword: fourCC("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC(form)), forKeyword: fourCC("form"))
        record.setDescriptor(key, forKeyword: fourCC("seld"))
        record.setDescriptor(container, forKeyword: fourCC("from"))
        return record.coerce(toDescriptorType: fourCC("obj ")) ?? record
    }
    func property(_ code: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        object("prop", "prop", NSAppleEventDescriptor(typeCode: fourCC(code)), of: container)
    }
    let window = object("cwin", "indx", NSAppleEventDescriptor(int32: 1), of: .null())
    let event = NSAppleEventDescriptor(eventClass: fourCC("core"), eventID: fourCC("getd"),
                                       targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                       returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    event.setParam(property(codes.url, of: property(codes.tab, of: window)), forKeyword: fourCC("----"))
    return event
}

/// Sends that event from a background queue. Launching osascript for each 5 s poll cost ~65 ms of CPU, and
/// NSAppleScript only runs on the main thread, where a hung browser would hold up the app.
func activeTabURL(pid: pid_t, codes: TabCodes, timeout: TimeInterval = 2) async throws -> String {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global().async {
            cont.resume(with: Result {
                let reply = try activeTabEvent(pid: pid, codes: codes).sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
                if let code = reply.paramDescriptor(forKeyword: fourCC("errn"))?.int32Value, code != 0 {
                    throw NSError(domain: NSOSStatusErrorDomain, code: Int(code))
                }
                guard let url = reply.paramDescriptor(forKeyword: fourCC("----")) else {
                    throw NSError(domain: NSOSStatusErrorDomain, code: Int(errAEDescNotFound))
                }
                return url.stringValue ?? "" // a blank tab answers "missing value"
            })
        }
    }
}

/// Whether the browser answered but didn't follow the event, so its own dictionary is worth trying through
/// osascript. Not when macOS refused the event, the browser hung, or it quit: a script would only repeat
/// that, or launch the browser again.
func needsScript(_ error: Error) -> Bool {
    ![errAEEventNotPermitted, errAETimeout, procNotFound, connectionInvalid].contains((error as NSError).code)
}

extension Monitor {
    func observeTabHints() {
        tabHintObserver = DistributedNotificationCenter.default().addObserver(
            forName: AlibiHost.tabChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.siteTask != nil, !self.settings.privacyMode else { return }
                let now = ContinuousClock.now
                if let last = self.lastTabHint, last.duration(to: now) < .milliseconds(500) { return }
                self.lastTabHint = now
                // Re-read the active tab locally. A notification never supplies a site or a verdict.
                self.configureSiteWatch()
            }
        }
    }

    func configureSiteWatch() {
        siteTask?.cancel()
        siteTask = nil
        guard !testing, !Demo.enabled else { return }
        guard settings.browserWatch, !settings.siteRules.isEmpty,
              let name = NSWorkspace.shared.frontmostApplication?.localizedName,
              browsers[name.lowercased()] != nil else {
            if settings.browserWatch || site.state != .disabled { Task { await checkSite() } }
            return
        }
        siteTask = loop(every: 5) { await $0.checkSite() }
    }

    func checkSite() async {
        guard !siteInFlight else { siteQueued = true; return }
        siteInFlight = true
        defer {
            siteInFlight = false
            if siteQueued {
                siteQueued = false
                Task { await checkSite() }
            }
        }
        let generation = pathChanges, rules = settings.siteRules, watching = settings.browserWatch

        var next: SiteWatchStatus
        if !settings.browserWatch {
            next = SiteWatchStatus(state: .disabled, message: "Browser monitoring is off.")
            siteAlertKey = nil
        } else if settings.siteRules.isEmpty {
            next = SiteWatchStatus(state: .idle, message: "No website has a rule yet. Add one in Settings.")
            siteAlertKey = nil
        } else {
            next = await evaluateActiveTab()
        }
        guard !Task.isCancelled, generation == pathChanges, rules == settings.siteRules, watching == settings.browserWatch else { return }
        await judgeSite(next)
    }

    /// If a website would see you in the right place now. nil while nobody can tell, and while something else is wrong:
    /// "right" would sound like an all-clear.
    func isRightPlace(for rule: SiteRule) -> Bool? {
        guard !kill.active, known.confirmed != false, let place = known.location, canEvaluateSite(place, rule: rule) else { return nil }
        let right = locationSatisfies(place, rule)
        return right && (known.kind != .safe || leaking) ? nil : right
    }

    /// Saves a website's rule in the place of the one for `domain`. The first website also turns on watching, or its
    /// rule would do nothing.
    func save(_ rule: SiteRule, for domain: String) {
        update { s in
            if s.siteRules.isEmpty { s.browserWatch = true }
            if let i = s.siteRules.firstIndex(where: { $0.domain == domain }) { s.siteRules[i] = rule } else { s.siteRules.append(rule) }
        }
    }

    /// Tells once about a site that sees the wrong place, and stops the internet if its rule asks for that.
    func judgeSite(_ next: SiteWatchStatus) async {
        // A tab we can't read is "unknown", not a recovery.
        let trigger: TriggerState = switch next.state {
        case .mismatch: .violating
        case .noLocation, .unsupported, .blocked: .unknown
        default: .clear
        }
        reportTriggerState("site", trigger)
        if next != site {
            site = next
            if next.rule != nil { recordProtection("Site rule", next.message) }
        }
        var tell = false
        if next.state == .mismatch {
            let key = siteKey(next.host, next.rule, geo.location)
            // With the internet stopped already, no site sees anything.
            tell = key != siteAlertKey && !(kill.active && !kill.held)
            if tell { siteAlertKey = key; toldUnsure = false }
        } else if next.state == .match || next.state == .disabled { siteAlertKey = nil }
        await reconcileProtection { [self] in
            guard tell, !toldUnsure else { return }
            let words = siteWords(next)
            notify(words.title, words.body, sound: true, topic: "site")
        }
    }

    private func siteKey(_ host: String?, _ rule: SiteRule?, _ loc: Location?) -> String {
        [rule?.domain, host, rule?.requirement, loc?.cityPlace].map { $0 ?? "" }.joined(separator: "|")
    }

    /// The tab in front sees a slip too. That's the same news, so it gets no message of its own, unless it's
    /// that site's rule that stops the internet.
    func countFrontTabAsTold(_ loc: Location?) {
        guard siteTask != nil, let host = lastSiteHost, let rule = matchRule(host, settings.siteRules),
              !(rule.killSwitch && settings.killSwitch) else { return }
        siteAlertKey = siteKey(host, rule, loc)
    }

    /// What a notification says about a site that sees the wrong place, going by what became of the internet since.
    func siteWords(_ next: SiteWatchStatus) -> (title: String, body: String) {
        let host = next.host ?? "A website"
        if next.rule?.killSwitch == true, stopIsUnsure(geo) { return ("\(host) sees the wrong place", Self.unsureStop) }
        if kill.active, !kill.held { let now = answer(); return (now.title, now.detail) }
        guard let loc = geo.location else { return ("\(host) may see the wrong place", "Open Whereabouts to see where you appear now.") }
        return ("\(host) sees the wrong place", "It should see you in \(next.rule?.requirement ?? "another place"), but you appear to be in "
                + "\(loc.city ?? loc.countryCode.map(Countries.phrase) ?? loc.place).")
    }

    private func evaluateActiveTab() async -> SiteWatchStatus {
        guard let app = NSWorkspace.shared.frontmostApplication, let name = app.localizedName,
              let kind = browsers[name.lowercased()] else {
            return SiteWatchStatus(state: .idle, message: "No supported browser is active.")
        }
        // A tab that can't be read stays that way until something changes: ask every 30 s, not every 5.
        // Switching apps ends the wait, so coming back from System Settings asks at once.
        if let last = unreadableTab, last.pid == app.processIdentifier, Date().timeIntervalSince(last.at) < 30 { return last.status }
        func unreadable(_ status: SiteWatchStatus) -> SiteWatchStatus {
            unreadableTab = (app.processIdentifier, Date(), status)
            return status
        }

        let target = appleScriptTarget(bundleID: app.bundleIdentifier, name: name)
        let script = switch kind {
        case .chromium: "tell \(target) to if (count of windows) > 0 then return URL of active tab of front window"
        case .webkit: "tell \(target) to if (count of windows) > 0 then return URL of current tab of front window"
        case .firefox: """
            tell application "System Events" to tell (first process whose unix id is \(app.processIdentifier))
              try
                return value of (first text field of front window whose value starts with "http")
              on error
                try
                  return value of text field 1 of front window
                on error
                  return ""
                end try
              end try
            end tell
            """
        }

        let codes: TabCodes? = switch kind {
        case .chromium: TabCodes(tab: "acTa", url: "URL ")
        case .webkit: TabCodes(tab: "cTab", url: "pURL")
        case .firefox: nil
        }

        let url: String
        do {
            // ponytail: a browser with no window open also answers with an error, so that case still launches osascript.
            do {
                guard let codes else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errAEEventNotHandled)) }
                url = try await activeTabURL(pid: app.processIdentifier, codes: codes)
            } catch where needsScript(error) {
                url = try await runAppleScript(script)
            }
        } catch {
            if isAutomationDenied(error) {
                return unreadable(SiteWatchStatus(state: .blocked, browser: name,
                                                  message: "Allow Whereabouts to control \(name) (System Settings → Privacy & Security → Automation)."))
            }
            if kind == .firefox {
                return unreadable(SiteWatchStatus(state: .unsupported, browser: name, message: "\(name)'s active tab URL can't be read for location checks."))
            }
            log.error("Couldn't read the active tab in \(name): \(error.localizedDescription)")
            return unreadable(SiteWatchStatus(state: .unsupported, browser: name, message: "Couldn't read the active tab in \(name)."))
        }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            return SiteWatchStatus(state: .idle, message: "The active application changed during the check.")
        }

        if unreadableTab?.pid == app.processIdentifier { unreadableTab = nil }

        // Only a web page has a site: chrome://newtab or a file's path would read as the hosts "newtab" and "users".
        guard url.hasPrefix("http://") || url.hasPrefix("https://"), let host = normalizeDomain(url) else {
            return kind == .firefox
                ? unreadable(SiteWatchStatus(state: .unsupported, browser: name, message: "\(name)'s active tab URL can't be read for location checks."))
                : SiteWatchStatus(state: .idle, browser: name, message: "No web page open in \(name).")
        }
        if host != lastSiteHost { lastSiteHost = host }

        guard let rule = matchRule(host, settings.siteRules) else {
            siteAlertKey = nil
            return SiteWatchStatus(state: .idle, browser: name, host: host, message: "\(host) has no location rule.")
        }
        guard let loc = geo.location, canEvaluateSite(loc, rule: rule), geo.kind != .offline, geo.kind != .checking else {
            return SiteWatchStatus(state: .noLocation, browser: name, host: host, rule: rule, message: "Waiting for your location to check \(host)…")
        }

        guard !locationSatisfies(loc, rule) else {
            siteAlertKey = nil
            return SiteWatchStatus(state: .match, browser: name, host: host, rule: rule, message: "\(host) sees you in \(loc.cityPlace), as it should.")
        }
        let status = SiteWatchStatus(state: .mismatch, browser: name, host: host, rule: rule,
                                     message: "\(host) should see you in \(rule.requirement), but it sees you in \(loc.cityPlace).")
        return status
    }
}
