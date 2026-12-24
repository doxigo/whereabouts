import Foundation
@testable import WhereaboutsCore

private struct Message: Equatable, Sendable { var title, body, topic: String; var sound: Bool }

/// What one monitor would have sent, and when its firewall was called in between.
@MainActor private final class Outbox {
    static var all: [Message] = []
    var sent: [Message] = [], order: [String] = []
    private var token: NSObjectProtocol?

    init(_ m: Monitor) {
        token = NotificationCenter.default.addObserver(forName: .init("notify"), object: m, queue: nil) { [weak self] note in
            let words = note.userInfo?["words"] as? [String] ?? ["", "", ""], sound = note.userInfo?["sound"] as? Bool ?? false
            MainActor.assumeIsolated {
                let message = Message(title: words[0], body: words[1], topic: words[2], sound: sound)
                self?.sent.append(message)
                self?.order.append("message")
                Outbox.all.append(message)
            }
        }
    }

    /// The only message since the last look: nil for none, or for more than one.
    func only() -> Message? { defer { sent = [] }; return sent.count == 1 ? sent[0] : nil }
    func none() -> Bool { defer { sent = [] }; return sent.isEmpty }
}

private let lisbon = Location(ip: "192.0.2.1", country: "Portugal", countryCode: "PT", city: "Lisbon", isp: "Tunnel", asn: 64500, timeZone: "Europe/Lisbon")
private let toronto = Location(ip: "198.51.100.1", country: "Canada", countryCode: "CA", city: "Toronto", isp: "Home Net", asn: 64501, timeZone: "America/Toronto")

/// In Lisbon through WireGuard, with nothing wrong. The next check finds `next`.
@MainActor private func watched(next: Location = toronto, stops: Bool = true, vpn: String? = "WireGuard", _ change: (inout AppSettings) -> Void = { _ in }) -> (Monitor, Outbox) {
    var s = AppSettings()
    s.ruleMode = .allowlist
    s.countries = ["PT"]
    s.killSwitch = stops
    s.confirmViolations = true
    s.alertOnIspChange = true
    change(&s)
    let m = Monitor(settings: s, history: [], testing: true), out = Outbox(m)
    m.geo = GeoStatus(kind: .safe, location: lisbon, checkedAt: Date(), vpnName: vpn)
    m.vpn = UsualVPN(name: vpn)
    (m.prevKind, m.prevCode, m.prevIsp, m.prevAsn) = (.safe, "PT", "Tunnel", 64500)
    m.systemTimeZone = "Europe/Lisbon"
    m.systemRegion = "PT"
    m.computerName = ComputerName.Names(name: "Mac", host: "Mac")
    m.leak = LeakStatus(ipv6: ExitCheck(state: .ok, message: ""), udp: ExitCheck(state: .ok, message: ""), dns: DnsCheck(state: .ok, message: ""))
    m.lookup = { (next, .ipWho) }
    m.confirm = { _, _, _, _ in true }
    m.firewall = { [weak out] command in out?.order.append(command); return command == "release" ? "inactive" : "active" }
    return (m, out)
}

@MainActor func notificationTests(_ check: (Bool, String) -> Void) async {
    await slipTests(check)
    await ruleChangeTests(check)
    await backTests(check)
    await giveawayTests(check)
    await websiteTests(check)
    await matchedTests(check)
    let banned = /\b(IP|IPv4|IPv6|DNS|UDP|WebRTC|firewall|kill switch|leaks?)\b/.ignoresCase()
    let bad = Outbox.all.filter { "\($0.title) \($0.body)".contains(banned) || $0.title.isEmpty || $0.body.isEmpty }
    check(Outbox.all.count > 30 && bad.isEmpty, "no notification uses a technical word: \(bad)")
}

@MainActor private func slipTests(_ check: (Bool, String) -> Void) async {
    let title = "You appear to be in Canada", unsure = "Your internet may not be stopped. Turn off Wi-Fi to be safe."
    let stopped = "Your internet is stopped. Open Whereabouts to get back online."
    var (m, out) = watched()
    await m.checkGeo()
    check(out.order == ["engage", "message"], "the internet is stopped first, and then a slip is announced")
    check(out.only() == Message(title: title, body: stopped, topic: "geo", sound: true), "a slip that stopped the internet")
    await m.checkGeo()
    check(out.none(), "a slip is announced once")

    (m, out) = watched(stops: false)
    await m.checkGeo()
    check(out.only() == Message(title: m.answer().title, body: "WireGuard turned off. You’re still online.", topic: "geo", sound: true) && m.answer().title == title,
          "a slip while you stay online names the VPN that dropped")
    (m, out) = watched(stops: false, vpn: nil)
    await m.checkGeo()
    check(out.only()?.body == m.answer().detail && m.answer().detail.hasPrefix("Websites can see you in Canada"), "without a VPN's name it says what the window says")
    (m, out) = watched(stops: false)
    m.vpnLookup = (nil, "Mullvad")
    await m.checkGeo()
    check(out.only()?.body == m.answer().detail && m.answer().detail.hasPrefix("Mullvad puts you in Canada"), "another VPN that's up is the one it names")

    (m, out) = watched()
    m.firewall = { _ in throw ShellError(status: 1, output: "") }
    await m.checkGeo()
    let words = out.only(), window = m.answer()
    check(words?.title == title && words?.body == unsure, "a stop that failed is never announced as a stop")
    check(unsure.hasPrefix(window.title) && window.detail.hasSuffix("Turn off Wi-Fi to be safe."), "a failed stop reads as it does in the window")

    (m, out) = watched()
    m.firewall = { [weak out] _ in
        try await Task.sleep(for: .milliseconds(1500))
        out?.order.append("engaged")
        return "active"
    }
    await m.checkGeo()
    check(out.order == ["message", "engaged"] && out.only()?.body == unsure, "a stop that hangs doesn't hold up the message, and there's only one")

    (m, out) = watched()
    m.confirm = { _, _, _, _ in false }
    await m.checkGeo()
    check(out.only() == Message(title: m.answer().title, body: "\(m.answer().detail) If it does, your internet is stopped.", topic: "geo", sound: true)
          && m.answer().title == "You may appear to be in Canada" && !m.kill.active, "one lookup alone is only a maybe")
    await m.checkGeo()
    check(m.kill.active && out.none(), "the second lookup stops the internet, as the message said it would")

    (m, out) = watched()
    m.confirm = { _, _, _, _ in false }
    await m.checkGeo()
    m.firewall = { _ in throw ShellError(status: 1, output: "") }
    _ = out.only()
    await m.checkGeo()
    check(out.only() == Message(title: title, body: unsure, topic: "geo", sound: true), "if that stop fails, there's a message after all")
    await m.checkGeo()
    check(out.none(), "a stop that keeps failing is announced once")
    (m, out) = watched()
    await m.checkGeo()
    await m.restoreConnection()
    m.firewall = { _ in throw ShellError(status: 6, output: "") }
    _ = out.only()
    await m.reblockIfStillWrong()
    check(out.only() == Message(title: title, body: unsure, topic: "geo", sound: true), "nor does the end of the two minutes fail in silence")

    (m, out) = watched()
    m.firewall = { [weak m] _ in m?.markChecking(); return "active" }
    await m.checkGeo()
    check(out.only() == Message(title: "You may appear to be in Canada", body: stopped, topic: "geo", sound: true),
          "a network change while stopping still brings the message, without claiming where you are")

    (m, out) = watched()
    // The stop takes until the next check has seen that all is well, however fast this Mac is.
    var stopping = false
    m.firewall = { [weak m] command in
        stopping = true
        while command != "release", let m, m.geo.kind != .safe { try await Task.sleep(for: .milliseconds(1)) }
        return command == "release" ? "inactive" : "active"
    }
    let slow = m, slip = Task { _ = await slow.checkGeo() }
    while !stopping { try? await Task.sleep(for: .milliseconds(1)) }
    m.markChecking()
    m.lookup = { (lisbon, .ipWho) }
    await m.checkGeo()
    await slip.value
    check(out.only()?.title == "You’re back where you should be", "a slip that's over by the time it's stopped isn't the last word")

    (m, out) = watched()
    await m.checkGeo()
    _ = out.only()
    await m.endStop()
    check(m.kill.active, "a stop holds as long as the place isn't allowed")
    m.update { $0.countries.append("CA") }
    await m.endStop()
    await m.checkGeo()
    check(!m.kill.active && m.geo.kind == .safe && out.only()?.body == "You appear to be in Canada.", "allowing the place you're in brings the internet back")

    (m, out) = watched()
    await m.checkGeo()
    m.lookup = { nil } // the stop lets none out
    m.update { $0.countries.append("SE") }
    await m.checkGeo()
    check(m.kill.active && m.geo.location == nil && m.knownPlace == toronto, "the place a stop was for is still known after the rules changed")
    m.update { $0.countries.append("CA") }
    check(m.answer().title == "Your internet is stopped", "a stop that's about to end isn't called uncertain in between")
    await m.endStop()
    check(!m.kill.active, "a wrong country first doesn't keep the internet off once the right one is allowed")
    (m, out) = watched()
    await m.checkGeo()
    m.update { $0.countries.append("CA") }
    m.markChecking()
    await m.endStop()
    check(m.kill.active && m.knownPlace == nil, "after a network change nobody is said to be where they were, and no stop ends for it")

    (m, out) = watched { $0.countries = ["PT", "CA"]; $0.ispMode = .allowlist; $0.expectedIsps = ["Tunnel"] }
    await m.checkGeo()
    check(out.only() == Message(title: "Your provider isn’t one you expect", body: "You’re connected through Home Net. \(stopped)", topic: "geo", sound: true), "a provider you don't expect")
    let work = ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "PT", country: "Portugal")], asns: [64500])
    (m, out) = watched { $0.countries = []; $0.connectionProfiles = [work]; $0.connectionProfilesEnabled = true; $0.activeProfileID = work.id }
    await m.checkGeo()
    check(out.only() == Message(title: "Your connection doesn’t match “Work”", body: "You appear to be in Canada. \(stopped)", topic: "geo", sound: true), "a connection profile that doesn't fit")

    (m, out) = watched()
    m.pause()
    await m.checkGeo()
    m.resume()
    check(out.none(), "nothing is announced during a pause")
}

/// What ends a stop, and what it was for, when you change your rules meanwhile. A full stop lets no check out.
@MainActor private func ruleChangeTests(_ check: (Bool, String) -> Void) async {
    let rule = SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "NL", country: "Netherlands")], killSwitch: true), idle = SiteWatchStatus(state: .idle, message: "")
    func stoppedForSite() async -> Monitor {
        let (m, _) = watched { $0.browserWatch = true; $0.siteRules = [rule] }
        m.lookup = { nil }
        await m.judgeSite(SiteWatchStatus(state: .mismatch, host: "bank.example", rule: rule, message: "bank.example should see you in the Netherlands"))
        await m.judgeSite(idle) // Whereabouts is in front now
        return m
    }
    for (what, change) in [("its rule is gone", { $0.siteRules = [] }), ("its rule allows this place", { $0.siteRules[0].locations.append(SiteLocation(countryCode: "PT", country: "Portugal")) }),
                           ("its rule only warns", { $0.siteRules[0].killSwitch = false }), ("websites aren't watched", { $0.browserWatch = false })] as [(String, (inout AppSettings) -> Void)] {
        let m = await stoppedForSite()
        check(m.kill.active, "a website's rule stops the internet")
        m.update(change)
        await m.endStop()
        check(!m.kill.active, "the stop for a website ends once \(what)")
    }
    var m = await stoppedForSite()
    m.firewall = { [weak m] command in
        if command == "release" { m?.update { $0.browserWatch = true } }
        return command == "release" ? "inactive" : "active"
    }
    m.update { $0.browserWatch = false }
    await m.endStop()
    check(m.kill.active && m.kill.site?.host == "bank.example", "watching websites again before the internet is back keeps it stopped")

    m = await stoppedForSite()
    let said = m.answer()
    m.update { $0.countries.append("ES") }
    await m.endStop()
    await m.checkGeo()
    check(m.kill.active && m.answer().detail == said.detail && said.detail.hasPrefix("bank.example should only see you in the Netherlands, but"), "another change to your rules leaves it, and the window still says what it's for: \(m.answer().detail)")
    m = await stoppedForSite()
    m.kill.degraded = true
    m.markChecking()
    await m.judgeSite(SiteWatchStatus(state: .noLocation, host: "bank.example", rule: rule, message: ""))
    check(m.kill.active && m.kill.site?.host == "bank.example", "a stop that's tried again after a network change is still for the same website")

    // Which profile counts goes by your address, and is worked out anew by each check.
    let work = ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "PT", country: "Portugal")], asns: [64501], trustedIPv4: toronto.ip)
    (m, _) = watched { $0.countries = []; $0.connectionProfiles = [work]; $0.connectionProfilesEnabled = true; $0.automaticProfiles = true }
    await m.checkGeo()
    check(m.kill.active, "a profile that picks itself stops the internet too")
    m.lookup = { nil }
    m.update { $0.connectionProfiles[0].locations.append(SiteLocation(countryCode: "CA", country: "Canada")) }
    await m.endStop()
    check(!m.kill.active, "and allowing the place in it brings the internet back")

    // The next change can come while the internet is on its way back.
    for (what, change, stopped) in [("allowing it is taken back", { $0.countries = ["PT"] }, true), ("nothing is stopped any more", { $0.killSwitch = false }, false)] as [(String, (inout AppSettings) -> Void, Bool)] {
        (m, _) = watched()
        await m.checkGeo()
        m.firewall = { [weak m] command in
            if command == "release" { m?.update(change) }
            return command == "release" ? "inactive" : "active"
        }
        m.update { $0.countries.append("CA") }
        await m.endStop()
        check(m.kill.active == stopped && m.kill.site == nil, "\(stopped ? "stopped" : "online") if \(what) before the internet is back")
    }

    // Without strict mode, what can't be told doesn't stop the internet. It doesn't keep it stopped either.
    for strict in [false, true] {
        let trip = ConnectionProfile(name: "Trip", locations: [SiteLocation(countryCode: "NL", country: "Netherlands")], asns: [64500])
        (m, _) = watched(next: lisbon) { $0.connectionProfiles = [trip]; $0.activeProfileID = trip.id; $0.connectionProfilesEnabled = true; $0.strictProtection = strict }
        await m.checkGeo()
        check(m.kill.active && !m.kill.held, "a profile that doesn't fit stops the internet")
        m.lookup = { nil }
        m.update { $0.connectionProfiles = [] }
        await m.endStop()
        check(m.kill.active == strict, "without the profile \(strict ? "strict mode keeps it stopped" : "it's back")")
        await m.checkGeo()
        if strict { check(m.answer().detail == "Choose a connection profile under Settings › Advanced. Until that’s settled, strict mode keeps it stopped.", "and the window says why") }
    }

    (m, _) = watched()
    await m.checkGeo()
    m.lookup = { nil }
    m.update { $0.countries.append("ES") }
    await m.checkGeo()
    let answer = m.answer()
    check(answer.title == "Your internet is stopped" && answer.detail.contains("in Canada") && answer.steps.last == .settings(.rule, title: "Change Countries…"),
          "after a change that doesn't help, the window still says why it's stopped, and where to change it")
}

@MainActor private func backTests(_ check: (Bool, String) -> Void) async {
    let title = "You’re back where you should be"
    func slipped() -> (Monitor, Outbox) {
        let (m, out) = watched(next: lisbon)
        m.geo = GeoStatus(kind: .violation, location: toronto, confirmed: true)
        (m.prevKind, m.prevCode) = (.violation, "CA")
        return (m, out)
    }
    var (m, out) = slipped()
    await m.checkGeo()
    check(out.only() == Message(title: title, body: "You appear to be in Portugal.", topic: "geo", sound: false), "back, and the internet was never stopped")

    (m, out) = slipped()
    (m.kill.active, m.kill.held) = (true, true)
    await m.checkGeo()
    check(out.order == ["release", "message"] && out.only()?.body == "You appear to be in Portugal, and your internet works again.", "it says the internet is back once it is")

    (m, out) = slipped()
    (m.kill.active, m.kill.held) = (true, true)
    m.firewall = { _ in throw ShellError(status: 1, output: "") }
    await m.checkGeo()
    check(out.only()?.body == "Your internet may still be stopped. If it is, press Go Online Anyway in Whereabouts.", "it never says the internet is back when that failed")

    (m, out) = slipped()
    (m.kill.active, m.kill.held) = (true, true)
    m.firewall = { [weak m] _ in m?.markChecking(); return "inactive" }
    await m.checkGeo()
    check(out.none(), "a network change on the way back: not back yet")
    await m.checkGeo()
    check(out.only()?.title == title, "the check that finds you back says so")

    // Same country, other provider: that's all that changed.
    var elsewhere = lisbon
    (elsewhere.isp, elsewhere.asn, elsewhere.ip) = ("Home Net", 64502, "203.0.113.1")
    (m, out) = watched(next: elsewhere)
    await m.checkGeo()
    check(out.only() == Message(title: "Your provider changed", body: "WireGuard turned off. You’re now connected through Home Net.", topic: "Your provider changed", sound: false), "a new provider after the VPN dropped")
    (m, out) = watched(next: elsewhere, vpn: nil)
    await m.checkGeo()
    check(out.only()?.body == "You’re now connected through Home Net. That’s normal if you switched Wi-Fi or VPN.", "a new provider")
    (m, out) = watched(stops: false)
    await m.checkGeo()
    _ = out.only()
    var cafe = toronto
    (cafe.isp, cafe.asn, cafe.ip) = ("Cafe Net", 64510, "198.51.100.77")
    m.lookup = { [cafe] in (cafe, .ipWho) }
    await m.checkGeo()
    check(out.only()?.body == "You’re now connected through Cafe Net. That’s normal if you switched Wi-Fi or VPN.", "the VPN that dropped earlier isn't why the provider changes now")
}

@MainActor private func giveawayTests(_ check: (Bool, String) -> Void) async {
    /// Whether the only message says what the window says now.
    func asInWindow(_ m: Monitor, _ out: Outbox) -> Message? {
        let answer = m.answer()
        return out.only().flatMap { $0.title == answer.title && $0.body == answer.detail ? $0 : nil }
    }
    let ok = ExitCheck(state: .ok, message: ""), fine = DnsCheck(state: .ok, message: "")
    let ipv6 = ExitCheck(state: .leak, ip: "2001:db8::1", isp: "Home Net", countryCode: "CA", message: "IPv6 exits in Canada")
    let udp = ExitCheck(state: .leak, ip: "198.51.100.1", isp: "Home Net", countryCode: "CA", message: "UDP leaves from Canada")
    let here = ExitCheck(state: .leak, ip: "203.0.113.1", isp: "Home Net", countryCode: "PT", message: "UDP leaves through Home Net")
    let dns = DnsCheck(state: .leak, message: "DNS goes to 198.51.100.53")
    let cases: [(LeakStatus, String)] = [
        (LeakStatus(ipv6: ipv6, udp: ok, dns: fine), "Your connection gives you away"),
        (LeakStatus(ipv6: here, udp: ok, dns: fine), "Your connection gives you away"),
        (LeakStatus(ipv6: ok, udp: udp, dns: fine), "Video calls give you away"),
        (LeakStatus(ipv6: ok, udp: here, dns: fine), "Video calls give you away"),
        (LeakStatus(ipv6: ok, udp: ok, dns: dns), "Website lookups give you away"),
    ]
    for (leak, title) in cases {
        let (m, out) = watched()
        m.leakProbe = { _ in leak }
        await m.checkLeaks()
        let message = asInWindow(m, out)
        check(message?.title == title && message?.topic == "leak" && message?.sound == true, "a leak reads as it does in the window: \(title)")
        await m.checkLeaks()
        check(out.none(), "a leak is announced once")
    }
    var (m, out) = watched()
    m.leakProbe = { _ in LeakStatus(ipv6: ipv6, udp: udp, dns: dns) }
    await m.checkLeaks()
    check(out.only() == Message(title: Clue.title(m.clues, about: nil).text, body: "Your connection, website lookups and video calls. Open Whereabouts to see how.", topic: "leak", sound: true),
          "several leaks are one message that names them")

    (m, out) = watched()
    m.systemTimeZone = "America/Toronto"
    m.announceWarnings()
    check(asInWindow(m, out)?.title == "Your clock gives you away", "the clock reads as it does in the window")
    m.announceWarnings()
    check(out.none(), "the clock is announced once")
    let known = m.geo
    m.geo = GeoStatus()
    m.announceWarnings()
    m.geo = known
    m.announceWarnings()
    check(out.none(), "nor again after a moment without an answer")
    m.systemRegion = "CA"
    m.announceWarnings()
    check(out.only()?.title == "Your region setting gives you away", "the region is news of its own later on")

    (m, out) = watched()
    m.systemRegion = "CA"
    m.announceWarnings()
    check(asInWindow(m, out)?.title == "Your region setting gives you away", "the region reads as it does in the window")
    (m, out) = watched()
    m.systemAccess.automatic = { true }
    m.announceWarnings()
    check(asInWindow(m, out)?.title == "Your clock could give you away", "a clock that macOS sets reads as it does in the window")
    (m, out) = watched { $0.matchTimeZone = true }
    m.systemAccess.automatic = { true }
    let found = m.geo
    m.geo = GeoStatus()
    m.announceWarnings()
    check(out.none(), "before the first check there's nothing to compare the clock with")
    m.geo = found
    m.pause()
    m.announceWarnings()
    m.resume()
    m.announceWarnings()
    check(asInWindow(m, out)?.title == "Your clock could give you away", "what's kept back until then, or during a pause, comes after it")
    (m, out) = watched()
    m.systemAccess.automatic = { true }
    m.systemTimeZone = "America/Toronto"
    m.announceWarnings()
    check(asInWindow(m, out)?.title == "Your clock gives you away", "both warnings about the clock are one message")
    (m, out) = watched()
    (m.systemTimeZone, m.systemRegion) = ("America/Toronto", "CA")
    m.announceWarnings()
    check(out.only() == Message(title: Clue.title(m.clues, about: nil).text, body: "Your clock and your region setting. Open Whereabouts to see how.", topic: "2 things give you away", sound: false),
          "clock and region together are one message")

    (m, out) = watched(stops: false)
    await m.checkGeo()
    m.announceWarnings()
    check(out.only()?.title == "You appear to be in Canada", "a slip isn't followed by what it does to the clock and the region")
}

@MainActor private func websiteTests(_ check: (Bool, String) -> Void) async {
    let amsterdam = Location(ip: "203.0.113.9", country: "Netherlands", countryCode: "NL", city: "Amsterdam", isp: "Tunnel", asn: 64500, timeZone: "Europe/Amsterdam")
    func visiting(killSwitch: Bool, at place: Location = amsterdam) -> (Monitor, Outbox, SiteWatchStatus) {
        let rule = SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "PT", country: "Portugal", city: "Lisbon")], killSwitch: killSwitch)
        let (m, out) = watched { $0.countries = ["PT", "NL"]; $0.browserWatch = true; $0.siteRules = [rule] }
        m.geo = GeoStatus(kind: .safe, location: place, vpnName: "WireGuard")
        return (m, out, SiteWatchStatus(state: .mismatch, host: "bank.example", rule: rule, message: "bank.example should see you in Lisbon, Portugal"))
    }
    var (m, out, status) = visiting(killSwitch: false)
    await m.judgeSite(status)
    check(out.only() == Message(title: m.answer().title, body: m.answer().detail, topic: "site", sound: true) && m.answer().title == "bank.example sees the wrong place",
          "a website's own rule reads as it does in the window")
    await m.judgeSite(status)
    check(out.none(), "the same website is announced once")

    (m, out, status) = visiting(killSwitch: true)
    await m.judgeSite(status)
    check(out.order == ["engage", "message"] && m.answer().title == "Your internet is stopped"
          && out.only() == Message(title: m.answer().title, body: m.answer().detail, topic: "site", sound: true), "a website's rule that stops the internet says so once it has")
    let said = m.answer()
    await m.judgeSite(SiteWatchStatus(state: .idle, message: "No supported browser is active."))
    check(m.answer() == said && said.steps == [.goOnline(paused: false), .website("bank.example")] && said.scene.other?.country == "PT", "with Whereabouts in front, the window still says which website it was, where that should see you, and where to change it")
    m.geo.location = lisbon
    check(m.answer().title == "Your internet may still be stopped", "and no longer once that website may see you here")
    (m, out, status) = visiting(killSwitch: true)
    m.firewall = { _ in throw ShellError(status: 1, output: "") }
    await m.judgeSite(status)
    check(out.only() == Message(title: "bank.example sees the wrong place", body: "Your internet may not be stopped. Turn off Wi-Fi to be safe.", topic: "site", sound: true),
          "a website's rule that couldn't stop the internet")
    await m.judgeSite(SiteWatchStatus(state: .idle, message: "No supported browser is active."))
    check(m.answer().title == "Your internet may not be stopped" && out.none(), "the window says the same, without a browser in front")

    (m, out, status) = visiting(killSwitch: false)
    m.update { $0.countries = ["PT"] }
    m.lookup = { (toronto, .ipWho) }
    await m.checkGeo()
    m.geo.location = toronto
    _ = out.only()
    await m.judgeSite(status)
    check(m.kill.active && out.none(), "with the internet stopped, no website sees anything")

    (m, out, status) = visiting(killSwitch: false)
    m.update { $0.killSwitch = false; $0.countries = ["PT"] }
    m.lookup = { (toronto, .ipWho) }
    m.lastSiteHost = "bank.example"
    m.siteTask = Task {}
    await m.checkGeo()
    check(out.only()?.title == "You appear to be in Canada", "a slip with that website in front")
    await m.judgeSite(status)
    check(out.none(), "the tab in front saw the same slip: no second message")
    m.siteAlertKey = nil
    await m.judgeSite(status)
    check(out.only() == Message(title: "bank.example sees the wrong place", body: "It should see you in Lisbon, Portugal, but you appear to be in Toronto.", topic: "site", sound: true),
          "a website opened later during a slip still gets its message")

    (m, out) = watched { $0.domains = ["news.example"] }
    m.reach = [ReachResult(host: "news.example", status: .reachable)]
    await m.checkReach()
    check(out.only() == Message(title: "news.example didn’t answer", body: "It may be down, or something on the way blocks it.", topic: "reach|news.example", sound: false), "a website you test stops answering")
    m.reachProbe = { _, _, _ in 12 }
    await m.checkReach()
    check(out.only() == Message(title: "news.example answers again", body: "Whereabouts could connect to it just now.", topic: "reach|news.example", sound: false), "and answers again")
}

@MainActor private func matchedTests(_ check: (Bool, String) -> Void) async {
    let backup = FileManager.default.temporaryDirectory.appending(path: "whereabouts-notify-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: backup) }
    var zone = "Europe/Oslo", region = "NO"
    let (m, out) = watched { $0.matchTimeZone = true; $0.matchRegion = true; $0.homeTimeZone = "Europe/Oslo"; $0.homeRegion = "NO" }
    m.systemAccess = SystemAccess(backup: backup, zone: { zone }, region: { region }, automatic: { false }, checkExit: { _, _ in .current },
                                  setZone: { zone = $0 }, setRegion: { region = $0; return true }, install: {}, remove: {})
    await m.syncTimeZone()
    check(out.only() == Message(title: "Your clock now shows Lisbon time", body: "Whereabouts set it to match where you appear. Your region setting is now Portugal.", topic: "clock", sound: false),
          "clock and region that change together are one message")
    (zone, region) = ("Europe/Lisbon", "NO")
    await m.syncTimeZone()
    check(out.only() == Message(title: "Your region setting is now Portugal", body: "Whereabouts set it to match where you appear.", topic: "region", sound: false), "the region alone")
    m.geo = GeoStatus(kind: .safe, location: Location(ip: "203.0.113.1", country: "Norway", countryCode: "NO", isVpn: false, timeZone: "Europe/Oslo"))
    await m.syncTimeZone()
    check(out.only() == Message(title: "Your clock now shows Oslo time", body: "Whereabouts set it back to what you have at home. Your region setting is now Norway.", topic: "clock", sound: false), "back to your own time")
    check(m.matchWords(zone: "Asia/Tokyo", region: nil, home: false, alibi: true).body == "Whereabouts set it to match your place in Alibi.", "a clock that follows Alibi")
}
