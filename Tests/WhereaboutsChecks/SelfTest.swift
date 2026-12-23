@testable import WhereaboutsCore
import Foundation

/// `Scripts/check.sh`: asserts on the pure rule logic. No XCTest needed (it isn't in Command Line Tools).
@MainActor func selfTest() async {
    var failures = 0
    var checks = 0
    func check(_ ok: Bool, _ what: String, line: Int = #line) {
        checks += 1
        if !ok { failures += 1; print("FAIL line \(line): \(what)") }
    }

    let pointerToggle = InlineDisclosureStyle.toggleTransaction(reduceMotion: false, event: .leftMouseUp)
    let reducedToggle = InlineDisclosureStyle.toggleTransaction(reduceMotion: true, event: .leftMouseUp)
    let keyboardToggle = InlineDisclosureStyle.toggleTransaction(reduceMotion: false, event: .keyDown)
    check(pointerToggle.animation != nil && !pointerToggle.disablesAnimations, "click animates the disclosure")
    check(reducedToggle.animation == nil && reducedToggle.disablesAnimations, "Reduce Motion opens the disclosure immediately")
    check(keyboardToggle.animation == nil && keyboardToggle.disablesAnimations, "keyboard opens the disclosure immediately")

    // Domains
    check(normalizeDomain("https://www.Example.com/en?x=1") == "example.com", "normalizeDomain URL")
    check(normalizeDomain("github.com:443") == "github.com", "normalizeDomain port")
    check(normalizeDomain("   ") == nil, "normalizeDomain empty")
    check(normalizeDomain("https://Bank.example./login") == "bank.example" && normalizeDomain("...") == nil, "normalizeDomain trailing dot")

    // Country / ISP rule. Fixtures are made up: user-assigned ISO codes (XA, XB),
    // documentation IPs and fixed-offset zones, so no real place is hardcoded.
    var s = AppSettings()
    s.countries = ["XA"]
    let homeLoc = Location(ip: "192.0.2.1", country: "Home Country", countryCode: "XA", city: "Home City", isp: "Home ISP", isVpn: false)
    let exitLoc = Location(ip: "198.51.100.1", country: "Exit Country", countryCode: "XB", city: "Exit City", isp: "Tunnel Provider AB", isVpn: true)
    check(evaluateLocation(homeLoc, s).kind == .violation, "blocklist hit")
    check(evaluateLocation(exitLoc, s).kind == .safe, "blocklist miss")
    s.ruleMode = .allowlist
    check(evaluateLocation(homeLoc, s).kind == .safe, "allowlist hit")
    check(evaluateLocation(exitLoc, s).reason == .country, "allowlist miss")
    s.countries = []
    check(evaluateLocation(exitLoc, s).kind == .safe, "empty allowlist is no rule yet")
    s.countries = ["XA"]
    s.ruleMode = .blocklist
    s.ispMode = .allowlist
    s.expectedIsps = ["tunnel"]
    check(evaluateLocation(exitLoc, s).kind == .safe, "expected ISP fragment matches")
    var dropped = exitLoc
    dropped.isp = "Local Telecom"
    check(evaluateLocation(dropped, s).reason == .isp, "unexpected ISP is a violation")
    dropped.isp = nil
    check(evaluateLocation(dropped, s).kind == .unknown, "missing required ISP cannot establish safety")
    check(evaluateLocation(Location(), s).kind == .unknown, "no country is unknown")

    await firewallTests { check($0, $1) }
    await storageTests { check($0, $1) }
    await preflightTests { check($0, $1) }
    await monitoringTests { check($0, $1) }
    await ruleSimulatorTests { check($0, $1) }

    // Settings normalization
    var n = AppSettings()
    n.intervalMs = 1
    n.expectedIsps = ["Tunnel", " tunnel ", ""]
    n.siteRules = [SiteRule(domain: "https://www.Shop.example/", locations: [
        SiteLocation(countryCode: "xb", country: "Exit Country", city: " Exit City "),
        SiteLocation(countryCode: "XB", country: "Exit Country", city: "exit city"),
        SiteLocation(countryCode: "XYZ", country: "?", city: nil),
    ])]
    n.domains = ["https://www.GitHub.com/", "github.com", " ", "example.com."]
    n.normalize()
    check(n.domains == ["github.com", "example.com"], "reachability hosts are kept as probed, once each: \(n.domains)")
    var slow = AppSettings()
    slow.intervalMs = .max
    slow.normalize()
    check(slow.intervalMs == 86_400_000, "interval ceiling")
    check(n.intervalMs == 10_000, "interval floor")
    check(n.expectedIsps == ["Tunnel"], "ISP dedupe")
    check(n.siteRules.first?.domain == "shop.example" && n.siteRules.first?.locations.count == 1, "site rule normalize")

    // Old GeoMeister JSON (city null, missing newer keys) decodes leniently
    let legacy = #"{"ruleMode":"allowlist","countries":["xb"],"siteRules":[{"domain":"shop.example","locations":[{"countryCode":"XA","country":"Home Country","city":null}]}],"alerts":{"sound":true}}"#
    if var decoded = try? JSONDecoder().decode(AppSettings.self, from: Data(legacy.utf8)) {
        decoded.normalize()
        check(decoded.ruleMode == .allowlist && decoded.countries == ["XB"], "legacy rule mode/countries")
        check(decoded.alerts.sound && decoded.alerts.notifications, "legacy alerts merge with defaults")
        check(decoded.siteRules.first?.edgeLine == false && decoded.dnsCheck, "legacy missing keys default")
    } else {
        check(false, "legacy settings decode")
    }

    // Site rules
    let rule = SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "XA", country: "Home Country", city: "Home City")])
    check(matchRule("accounts.bank.example", [rule]) != nil, "subdomain matches")
    check(matchRule("notbank.example", [rule]) == nil, "suffix without dot doesn't match")
    check(normalizeDomain("https://accounts.bank.example./").flatMap { matchRule($0, [rule]) } != nil, "a trailing dot doesn't slip past a rule")
    check(appleScriptTarget(bundleID: "com.google.Chrome", name: "Google Chrome") == "application id \"com.google.Chrome\"", "a browser is named by its bundle ID")
    check(appleScriptTarget(bundleID: "x\" to do shell script \"id", name: "Google Chrome") == "application \"Google Chrome\""
          && appleScriptTarget(bundleID: nil, name: "Safari") == "application \"Safari\"", "a bundle ID that isn't one never reaches the script")
    check(locationSatisfies(Location(countryCode: "XA", city: "home city"), rule), "city match is case-insensitive")
    check(!locationSatisfies(Location(countryCode: "XA", city: "Other City"), rule), "wrong city")
    // Browser scripts must not block the main actor.
    do {
        check((try? await runAppleScript("return \"ok\"")) == "ok", "AppleScript runs in a helper")
        do {
            _ = try await runAppleScript("error \"Not authorized to send Apple events to Browser.\" number -1743")
            check(false, "AppleScript error throws")
        } catch {
            check(isAutomationDenied(error), "Automation denial is recognized: \(error.localizedDescription)")
        }
    }

    // Leak helpers
    check(isPrivateAddress("100.64.0.53"), "CGNAT resolver is private")
    check(isPrivateAddress("192.168.1.1") && isPrivateAddress("fd00::1"), "LAN addresses are private")
    check(!isPrivateAddress("8.8.8.8") && !isPrivateAddress("2001:4860:4860::8888"), "public addresses")
    check(isLoopbackAddress("127.0.2.2") && isLoopbackAddress("::1") && !isLoopbackAddress("10.0.0.1"), "loopback resolvers are local proxies")
    check(networkKey("198.51.100.7") == networkKey("198.51.100.240") && networkKey("198.51.100.7") != networkKey("198.51.101.7"), "IPv4 lookups share a /24")
    check(udpStrays(["198.51.100.74", "198.51.100.66"], exit: "198.51.100.66").isEmpty, "UDP from the exit's own pool of addresses isn't another way out")
    check(udpStrays(["198.51.100.66", "203.0.113.9"], exit: "198.51.100.66") == ["203.0.113.9"], "UDP from another network still stands out")
    check(networkKey("2001:db8:12:1::a") == networkKey("2001:db8:12:ff::b") && networkKey("2001:db8:12::1") != networkKey("2001:db8:13::1"), "IPv6 lookups share a /48")
    check(asNumber("AS56655 Gigahost AS") == 56655 && asNumber("Gigahost") == nil, "AS number from ip-api")
    let viaApi = Location(isp: "Tunnel Provider AB", asn: 64500), viaWho = Location(isp: "Tunnel Hosting", asn: 64500)
    check(sameNetwork(viaApi, viaWho), "one AS number is one network, whatever its names")
    check(!sameNetwork(viaApi, Location(isp: "Tunnel Provider AB", asn: 64501)), "another AS number is another network")
    check(sameNetwork(Location(isp: "Tunnel Provider AB"), Location(isp: "Tunnel Provider")), "without AS numbers, names decide")
    let info = try? parseIpInfo(["ip": "192.0.2.1", "city": "Manchester", "country": "gb", "loc": "53.4809,-2.2374", "org": "AS9009 M247 Europe SRL", "timezone": "Europe/London"])
    check(info?.countryCode == "GB" && info?.asn == 9009 && info?.isp == "M247 Europe SRL" && info?.timeZone == "Europe/London" && info?.lat == 53.4809,
          "ipinfo.io's answer reads as the others do")
    check((try? parseIpInfo(["ip": "192.0.2.1", "bogon": true])) == nil, "an ipinfo.io answer with no country is no answer")
    // STUN: 203.0.113.42 port 54321, XOR'd with the magic cookie as a server sends it.
    let tid: [UInt8] = Array(1...12)
    let stunHead: [UInt8] = [0x01, 0x01, 0x00, 0x0C, 0x21, 0x12, 0xA4, 0x42] + tid
    let xorMapped: [UInt8] = [0x00, 0x20, 0x00, 0x08, 0x00, 0x01, 0xF5, 0x23, 0xEA, 0x12, 0xD5, 0x68]
    check(stunRequest(tid).count == 20 && stunRequest(tid).prefix(2) == Data([0x00, 0x01]), "STUN binding request")
    check(stunMappedAddress(Data(stunHead + xorMapped), transaction: tid) == "203.0.113.42", "STUN XOR-MAPPED-ADDRESS")
    check(stunMappedAddress(Data(stunHead + xorMapped), transaction: Array(repeating: 0, count: 12)) == nil, "STUN answer to another request")
    let mapped: [UInt8] = [0x00, 0x01, 0x00, 0x08, 0x00, 0x01, 0xD4, 0x31, 198, 51, 100, 9]
    check(stunMappedAddress(Data([0x01, 0x01, 0x00, 0x0C, 0x21, 0x12, 0xA4, 0x42] + tid + mapped), transaction: tid) == "198.51.100.9", "STUN MAPPED-ADDRESS fallback")
    check(stunMappedAddress(Data([0x01, 0x01, 0x00, 0x18, 0x21, 0x12, 0xA4, 0x42] + tid + mapped + xorMapped), transaction: tid) == "203.0.113.42", "STUN prefers the XOR'd address")
    check(stunMappedAddress(Data(stunHead + xorMapped.prefix(9)), transaction: tid) == nil, "STUN truncated attribute")
    let scutil = """
    DNS configuration

    resolver #1
      search domain[0] : lan
      nameserver[0] : 100.64.0.53
      if_index : 23 (utun4)
      flags    : Request A records

    resolver #2
      domain   : local
      options  : mdns

    DNS configuration (for scoped queries)

    resolver #1
      nameserver[0] : 192.168.1.1
      if_index : 15 (en0)
    """
    let blocks = parseResolvers(scutil)
    check(blocks == [ResolverBlock(nameservers: ["100.64.0.53"], iface: "utun4")], "scutil parse: \(blocks)")
    check(isTunnelInterface("utun4") && !isTunnelInterface("en0"), "tunnel interfaces")
    check(routeInterface("   route to: 100.64.0.1\n    gateway: 10.33.0.2\n  interface: utun22\n      flags: <UP>\n") == "utun22"
          && routeInterface("route: writing to routing socket: not in table\n") == nil, "route lookup names the interface a resolver leaves from")
    check(dnsEgress("\"45.13.191.194\"\n") == DnsEgress(address: "45.13.191.194"), "DNS egress: resolver address")
    check(dnsEgress("\"172.253.1.2\"\n\"edns0-client-subnet 45.13.191.0/24\"\n") == DnsEgress(address: "45.13.191.0", prefix: 24), "DNS egress: client subnet wins")
    check(dnsEgress(";; connection timed out; no servers could be reached\n") == nil, "DNS egress: timeout")
    check(egressQuery("1.1.1.1") == ["@1.1.1.1", "ch", "txt", "whoami.cloudflare"] && egressQuery("8.8.8.8") == ["@8.8.8.8", "txt", "o-o.myaddr.l.google.com"],
          "Cloudflare is asked its own whoami, which names the client")

    // Kill switch helper
    check(KillSwitch.setupScript(user: "alice").contains("alice ALL=(root) NOPASSWD: /Library/Application\\ Support/Whereabouts/killswitch-helper.sh engage"), "sudoers grant")
    check(KillSwitch.helperScript.contains("# WHEREABOUTS_HELPER_VERSION=\(KillSwitch.helperVersion)\n") && KillSwitch.helperScript.contains("\nWA_RULES\n"), "helper script")
    check(KillSwitch.setupScript(user: "alice").contains("killswitch-helper.sh hold *"), "sudoers grant for the sleep hold")
    // The hold checks its own arguments before touching pf, so that runs unprivileged.
    let killPath = NSTemporaryDirectory() + "wa-selftest-kill.sh"
    try? KillSwitch.helperScript.replacingOccurrences(of: "PFCTL=/sbin/pfctl", with: "PFCTL=/usr/bin/false").write(toFile: killPath, atomically: true, encoding: .utf8)
    func holdStatus(_ args: [String]) -> Int32 {
        do { _ = try runSync("/bin/bash", [killPath, "hold"] + args, timeout: 10); return 0 }
        catch let error as ShellError { return error.status }
        catch { return -1 }
    }
    for bad in [["192.0.2.1; pass all"], ["any"], ["192.0.2.1/0"], ["{ 0.0.0.0/0 }"], ["2001:db8::1 to any"], ["dns:any"], ["dns:dns:192.0.2.1"],
                Array(repeating: "192.0.2.1", count: 65)] {
        check(holdStatus(bad) == 2, "hold rejects \(bad.prefix(2))")
    }
    // A normal user gets past validation, then can't read pf (exit 5).
    if getuid() != 0 { check(holdStatus(["192.0.2.1", "2001:db8::1", "dns:192.0.2.53", "dns:2001:db8::53"]) == 5, "hold accepts addresses") }
    // One refused address fails the whole hold, so the app leaves out what the helper won't take.
    for bad in ["fe80::1%en0", "::ffff:192.0.2.1"] {
        check(isIPAddress(bad) && !KillSwitch.accepts(bad) && holdStatus([bad]) == 2, "an address only Foundation takes is refused by both: \(bad)")
    }
    check(KillSwitch.accepts("192.0.2.1") && KillSwitch.accepts("2001:db8::1") && !KillSwitch.accepts("192.0.2") && !KillSwitch.accepts("2001:db8:1111:22")
          && !KillSwitch.accepts(""), "the app takes the addresses the helper does")
    // A router that hands out its link-local address as an IPv6 DNS server is common on home networks.
    let homeDns = """
    DNS configuration

    resolver #1
      nameserver[0] : 1.1.1.1
      nameserver[1] : fe80::1%en0
      nameserver[2] : 127.0.0.1
      nameserver[3] : 2606:4700:4700::1111
      nameserver[4] : 100.64.0.53
      if_index : 14 (en0)
    """
    let dnsArgs = dnsHoldAddresses(homeDns)
    check(dnsArgs == ["dns:1.1.1.1", "dns:2606:4700:4700::1111", "dns:100.64.0.53"], "hold DNS leaves out link-local and loopback resolvers: \(dnsArgs)")
    if getuid() != 0 { check(holdStatus(dnsArgs) == 5, "the helper takes the DNS servers the app passes") }
    // sudo passes the caller's PATH through, so a planted grep must never be the one the helper runs.
    let fakeBin = NSTemporaryDirectory() + "wa-selftest-fakebin-\(UUID().uuidString)"
    let planted = fakeBin + "/ran"
    try? FileManager.default.createDirectory(atPath: fakeBin, withIntermediateDirectories: true)
    try? "#!/bin/sh\ntouch \(Privileged.q(planted))\nexit 0\n".write(toFile: fakeBin + "/grep", atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBin + "/grep")
    _ = try? runSync("/usr/bin/env", ["PATH=\(fakeBin):/usr/bin:/bin", "/bin/bash", killPath, "status"], timeout: 10)
    check(!FileManager.default.fileExists(atPath: planted), "helper ignores the caller's PATH")
    // Admin scripts go to osascript inline, never through a file; run one unprivileged to prove the quoting survives.
    let tricky = "#!/bin/bash\n/bin/cat <<'EOF'\nit's \"quoted\" \\ $HOME\nEOF\n"
    let inline = Privileged.appleScript(tricky, prompt: "p").replacingOccurrences(of: " with prompt \"p\" with administrator privileges", with: "")
    check((try? runSync("/usr/bin/osascript", ["-e", inline], timeout: 10))?.trimmingCharacters(in: .newlines) == "it's \"quoted\" \\ $HOME",
          "admin scripts survive inline quoting")
    try? FileManager.default.removeItem(atPath: fakeBin)
    try? FileManager.default.removeItem(atPath: killPath)
    let netstat = """
    Active Internet connections (including servers)
    Proto Recv-Q Send-Q  Local Address          Foreign Address        (state)
    tcp4       0      0  10.64.0.2.52258        203.0.113.10.443       ESTABLISHED
    tcp4       0      0  192.168.1.20.52257     198.51.100.7.443       ESTABLISHED
    udp4       0      0  192.168.1.20.61000     198.51.100.7.51820
    tcp4       0      0  192.168.1.20.52300     192.168.1.1.80         ESTABLISHED
    udp4       0      0  *.5353                 *.*
    tcp6       0      0  2001:db8::20.52310     2001:db8:1::5.443      ESTABLISHED
    tcp46      0      0  *.59461                *.*                    LISTEN
    """
    let peers = directPeers(netstat, local: ["192.168.1.20", "2001:db8::20"])
    check(peers == ["198.51.100.7", "2001:db8:1::5"], "direct peers: only public ones from a physical address, once: \(peers)")
    // netstat -l prints IPv6 in full. Cut to 16 characters, as it is without -l, a peer is no address at all.
    let wide = """
    tcp6       0      0  2001:db8:aaaa:bbbb:cccc:dddd:eeee:20.52311      2001:db8:1111:2222:3333:4444:5555:6.443      ESTABLISHED
    tcp6       0      0  2001:db8::20.52312     2001:db8:1111:22.443   ESTABLISHED
    tcp6       0      0  fe80::1%en0.52313      fe80::2%en0.443        ESTABLISHED
    """
    let widePeers = directPeers(wide, local: ["2001:db8:aaaa:bbbb:cccc:dddd:eeee:20", "2001:db8::20", "fe80::1%en0"])
    check(widePeers == ["2001:db8:1111:2222:3333:4444:5555:6"], "direct peers: full IPv6 addresses, never a cut-off one: \(widePeers)")
    for (name, script) in [("setup", KillSwitch.setupScript(user: "alice")), ("teardown", KillSwitch.teardownScript), ("helper", KillSwitch.helperScript)] {
        let path = NSTemporaryDirectory() + "wa-selftest-\(name).sh"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        check((try? runSync("/bin/bash", ["-n", path], timeout: 5)) != nil, "\(name) script parses")
        try? FileManager.default.removeItem(atPath: path)
    }
    // Time zone helper: validation runs before anything privileged, so it can be exercised unprivileged.
    check(TimeZoneHelper.setupScript(user: "alice").contains("alice ALL=(root) NOPASSWD: /Library/Application\\ Support/Whereabouts/timezone-helper.sh *"), "tz sudoers grant")
    check(KillSwitch.teardownScript.contains("rmdir") && !KillSwitch.teardownScript.contains("rm -rf"), "kill switch teardown leaves the tz helper alone")
    let tzPath = NSTemporaryDirectory() + "wa-selftest-tz.sh"
    try? TimeZoneHelper.helperScript.components(separatedBy: "/usr/sbin/systemsetup")[0].write(toFile: tzPath, atomically: true, encoding: .utf8)
    func tzStatus(_ zone: String) -> Int32 {
        do { _ = try runSync("/bin/bash", [tzPath, zone], timeout: 10); return 0 }
        catch let error as ShellError { return error.status }
        catch { return -1 }
    }
    for (name, script) in [("tz setup", TimeZoneHelper.setupScript(user: "alice")), ("tz teardown", TimeZoneHelper.teardownScript)] {
        let path = NSTemporaryDirectory() + "wa-selftest-\(name.replacingOccurrences(of: " ", with: "-")).sh"
        try? script.write(toFile: path, atomically: true, encoding: .utf8)
        check((try? runSync("/bin/bash", ["-n", path], timeout: 5)) != nil, "\(name) script parses")
        try? FileManager.default.removeItem(atPath: path)
    }
    for bad in ["", "../../etc/passwd", "Europe", "Etc/UTC; rm -rf /", "Europe/../../etc/hosts"] {
        check(tzStatus(bad) == 2, "tz helper rejects \(bad.debugDescription)")
    }
    // The test fixture ends after validation.
    if getuid() != 0 {
        // Real two- and three-part names, taken from the system rather than hardcoded.
        let known = TimeZone.knownTimeZoneIdentifiers
        let named = [2, 3].compactMap { parts in known.first { $0.split(separator: "/").count == parts } }
        for good in named + ["UTC", "Etc/GMT+3"] {
            check(tzStatus(good) == 0, "tz helper accepts \(good)")
        }
    }
    try? FileManager.default.removeItem(atPath: tzPath)
    // Must agree with System Settings › General › Date & Time; the legacy plist didn't.
    print("selftest info: automatic time zone reads \(TimeZoneHelper.automaticIsOn ? "on" : "off")")

    // Consistency warnings: each appears on a mismatch and clears when the Mac agrees.
    var exitZoned = exitLoc
    exitZoned.timeZone = "Etc/GMT-1"
    let home = MacFacts(timeZone: "GMT+0330", automaticZone: false, region: "XA")
    let agreeing = MacFacts(timeZone: "Etc/GMT-1", automaticZone: false, region: "XB")
    func kinds(_ mac: MacFacts, _ s: AppSettings = AppSettings(), loc: Location? = exitZoned, vpn: Bool = true, failing: Bool = false) -> [ConsistencyKind] {
        consistencyWarnings(location: loc, onVpn: vpn, mac: mac, settings: s, matchFailing: failing).map(\.kind)
    }
    check(kinds(home) == [.timeZone, .region], "zone and region mismatch on a VPN")
    check(kinds(agreeing).isEmpty, "matching Mac clears zone and region")
    check(kinds(home, vpn: false).isEmpty, "no VPN, nothing to give away")
    check(kinds(home, loc: nil).isEmpty, "no location, no zone/region verdict")
    var auto = agreeing
    auto.automaticZone = true
    check(kinds(auto) == [.automaticZone], "automatic zone on a VPN")
    check(kinds(auto, vpn: false).isEmpty, "automatic zone is harmless off a VPN")
    var w = AppSettings()
    w.matchTimeZone = true
    w.matchRegion = true
    check(kinds(auto, w, vpn: false) == [.automaticZone], "automatic zone blocks Match time zone")
    check(kinds(home, w).isEmpty, "working Match handles the zone and region")
    check(kinds(home, w, failing: true) == [.timeZone], "failing Match time zone warns; the region needs no helper")
    var homeAuto = home
    homeAuto.automaticZone = true
    check(kinds(homeAuto, w) == [.timeZone, .automaticZone], "automatic zone defeats Match time zone")
    // Region: only the rg override moves; language and other keywords stay.
    check(regionLocale("en_US@rg=nozzzz", "SE") == "en_US@rg=sezzzz", "region override replaced")
    check(regionLocale("en_US@rg=sezzzz", "US") == "en_US", "home region matching the language drops the override")
    check(regionLocale("en_SE", "NO") == "en_SE@rg=nozzzz", "region override added")
    check(regionLocale("en_US@calendar=gregorian;rg=nozzzz", "SE") == "en_US@calendar=gregorian;rg=sezzzz", "other keywords kept")
    check(Locale(identifier: regionLocale("fa_IR", "DE")).region?.identifier == "DE", "result reads back as the new region")
    w = AppSettings()
    w.warnTimeZone = false; w.warnAutomaticZone = false; w.warnRegion = false
    check(kinds(homeAuto, w).isEmpty, "each warning can be turned off")
    check(consistencyWarnings(location: exitZoned, onVpn: true, mac: home, settings: AppSettings(), matchFailing: false)[0].detail
        .contains("GMT+0330, your connection is in Etc/GMT-1"), "zone warning names both zones")
    // Notify once per appearance; a failed lookup forgets nothing.
    var announced = Set<ConsistencyKind>()
    let both = consistencyWarnings(location: exitZoned, onVpn: true, mac: home, settings: AppSettings(), matchFailing: false)
    check(newWarnings(both, announced: &announced, connectionKnown: true).count == 2, "first appearance notifies")
    check(newWarnings(both, announced: &announced, connectionKnown: true).isEmpty, "repeat check stays quiet")
    check(newWarnings([], announced: &announced, connectionKnown: false).isEmpty && announced.count == 2, "blip keeps state")
    check(newWarnings(both, announced: &announced, connectionKnown: true).isEmpty, "no re-notify after a blip")
    _ = newWarnings([], announced: &announced, connectionKnown: true)
    check(announced.isEmpty && newWarnings(both, announced: &announced, connectionKnown: true).count == 2, "cleared then back notifies again")
    if let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)) {
        check(legacy.warnTimeZone && legacy.warnAutomaticZone && legacy.warnRegion, "warnings default on")
        check(legacy.shareStatus, "status file defaults on")
    }
    var unshared = AppSettings()
    unshared.shareStatus = false
    check((try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(unshared)))?.shareStatus == false, "status file off survives a save")

    // Apps on home time
    check(processEnvironment(getpid())?["HOME"] == ProcessInfo.processInfo.environment["HOME"], "reads a process's environment")
    check(!offHomeTime(["TZ": "GMT+0330"], home: "GMT+0330", justLaunched: true), "app opened on home time is left alone")
    check(offHomeTime(["HOME": "/"], home: "GMT+0330", justLaunched: false), "app opened without TZ is reopened")
    check(offHomeTime(["TZ": "Etc/GMT-1"], home: "GMT+0330", justLaunched: false), "app on an old home zone is reopened")
    check(!offHomeTime(nil, home: "GMT+0330", justLaunched: false) && offHomeTime(nil, home: "GMT+0330", justLaunched: true),
          "hidden environment: reopened only as it starts")
    check(isOwnReopen("x.app", pid: 7, reopening: ["x.app"], opened: [:]) && isOwnReopen("x.app", pid: 7, reopening: [], opened: ["x.app": 7]),
          "a reopen under way, and the copy it opened, are left alone")
    check(!isOwnReopen("x.app", pid: 8, reopening: [], opened: ["x.app": 7]) && !isOwnReopen("x.app", pid: 7, reopening: ["y.app"], opened: ["y.app": 7]),
          "a copy opened by anyone else, however soon after, is checked")
    let gone = Process()
    gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try? gone.run()
    gone.waitUntilExit()
    check(processExists(getpid()) && processExists(1) && !processExists(gone.processIdentifier), "a quit app is known by its process, gone or not")

    // The in-process tab read: URL of <front tab> of window 1.
    func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }
    let chromium = TabCodes(tab: "acTa", url: "URL ")
    let urlOf = activeTabEvent(pid: getpid(), codes: chromium).paramDescriptor(forKeyword: code("----"))
    let tabOf = urlOf?.forKeyword(code("from")), windowOf = tabOf?.forKeyword(code("from"))
    check(urlOf?.descriptorType == code("obj ") && urlOf?.forKeyword(code("seld"))?.typeCodeValue == code("URL ")
          && tabOf?.forKeyword(code("seld"))?.typeCodeValue == code("acTa")
          && windowOf?.forKeyword(code("want"))?.typeCodeValue == code("cwin") && windowOf?.forKeyword(code("seld"))?.int32Value == 1,
          "the tab event asks for the front window's active tab URL")
    func status(_ code: Int) -> NSError { NSError(domain: NSOSStatusErrorDomain, code: code) }
    check(isAutomationDenied(status(-1743)) && ![-1743, -1712, -600, -609].contains { needsScript(status($0)) },
          "a refused, hung or closed browser isn't asked again through osascript")
    check([-1708, -1719, -1728].allSatisfy { needsScript(status($0)) }, "a browser that doesn't follow the event gets the script")
    do {
        _ = try await activeTabURL(pid: gone.processIdentifier, codes: chromium)
        check(false, "a closed browser has no tab")
    } catch { check(!needsScript(error), "a closed browser is left closed: \(error)") }
    var apps = AppSettings()
    apps.homeTimeApps = ["test.app", "", "test.app"]
    apps.normalize()
    check(apps.homeTimeApps == ["test.app"], "home-time apps dedupe")

    // Menu-bar clock: home time in every mode, whatever zone the Mac is on.
    let homeTZ = TimeZone(identifier: "GMT+0330")!, macTZ = TimeZone(identifier: "GMT+0200")!
    let at = Date(timeIntervalSince1970: 1_792_348_920) // 2026-10-18 18:42 UTC: 22:12 at home (+3:30), 20:42 on the Mac (+2)
    var zs = AppSettings()
    zs.homeTimeZone = "GMT+0330"
    check(homeClockZone(zs, mac: macTZ) == macTZ, "stale home zone ignored while matching is off")
    zs.matchTimeZone = true
    check(homeClockZone(zs, mac: macTZ) == homeTZ, "matching shows the home zone")
    zs.homeTimeZone = nil
    check(homeClockZone(zs, mac: macTZ) == macTZ, "no home zone falls back to the Mac's")
    let gb = Locale(identifier: "en_GB")
    func clock(_ style: MenuBarClock, _ home: TimeZone, _ mac: TimeZone, _ locale: Locale = gb) -> String? {
        clockText(style, home: home, mac: mac, at: at, locale: locale)
    }
    check(clock(.time, homeTZ, macTZ) == "22:12", "time in the home zone: \(clock(.time, homeTZ, macTZ) ?? "nil")")
    check(clock(.time, macTZ, macTZ) == "20:42", "time shows even when zones agree")
    check(clock(.away, homeTZ, macTZ) == "22:12 home", "away mode while the Mac is moved")
    check(clock(.away, macTZ, TimeZone(identifier: "Etc/GMT-2")!) == nil, "away mode hides when the offset matches")
    let day = clock(.day, homeTZ, macTZ) ?? "", date = clock(.date, homeTZ, macTZ) ?? ""
    check(day.contains("Sun") && day.contains("22:12") && !day.contains("Oct"), "day style: \(day)")
    check(date.contains("Sun") && date.contains("18") && date.contains("Oct") && date.contains("22:12") && !date.contains(" at "), "date style: \(date)")
    let us = clock(.time, homeTZ, macTZ, Locale(identifier: "en_US")) ?? ""
    check(us.hasPrefix("10:12") && us.hasSuffix("PM"), "12-hour locale: \(us)")

    check(Countries.flag("XA") == "\u{1F1FD}\u{1F1E6}" && Countries.flag(nil) == "🏳️" && Countries.flag("1A") == "🏳️", "flags")

    // Alibi host
    check(alibiCover(Location(countryCode: "SE", timeZone: "Europe/Stockholm", lat: 59.3, lon: 18.1))
          == AlibiCover(timezone: "Europe/Stockholm", locale: "sv-SE", lat: 59.3, lon: 18.1), "Alibi cover takes the country's language")
    check(alibiCover(Location(countryCode: "SE", timeZone: "Nowhere/Else")) == nil, "no cover without a real zone")
    check(nativeMessage(Data("{}".utf8)) == Data([2, 0, 0, 0]) + Data("{}".utf8), "native message length prefix")
    check(String(decoding: AlibiHost.helloMessage(takesCovers: true), as: UTF8.self) == #"{"accepts":["cover"],"hello":"whereabouts"}"#, "hello says it takes Alibi's cover")
    check(String(decoding: AlibiHost.helloMessage(takesCovers: false), as: UTF8.self) == #"{"accepts":[],"hello":"whereabouts"}"#,
          "hello says it takes no cover while the app doesn't follow Alibi")
    check(String(decoding: AlibiHost.systemMessage("Etc/GMT-1"), as: UTF8.self) == #"{"system":"Etc/GMT-1"}"#, "system zone")
    check(String(decoding: AlibiHost.systemMessage(nil), as: UTF8.self) == #"{"system":null}"#, "no system zone is null, not left out")

    // Alibi's All sites cover, for the Mac's clock. Its zone and locale: a fixed-offset zone, Sweden's language.
    let place = alibiWish(fromMessage: Data(#"{"cover":{"configuration":"stockholm","timezone":"Etc/GMT-1","locale":"sv-SE"}}"#.utf8))
    check(place == AlibiWish(configuration: "stockholm", timezone: "Etc/GMT-1", locale: "sv-SE"), "Alibi's cover read")
    check(place?.zone == "Etc/GMT-1" && place?.country == "SE", "a place's zone and country")
    let off = alibiWish(fromMessage: Data(#"{"cover":{"configuration":"browserDefault","timezone":null,"locale":null}}"#.utf8))
    check(off != nil && off?.zone == nil && off?.country == nil, "Alibi off names no place")
    let byIp = alibiWish(fromMessage: Data(#"{"cover":{"configuration":"ipAddress","timezone":"Etc/GMT-1","locale":"sv-SE"}}"#.utf8))
    check(byIp != nil && byIp?.zone == nil, "Match my IP address leaves the clock to the connection")
    check(alibiWish(fromMessage: Data(#"{"cover":{"configuration":"x","timezone":"Nowhere/Else"}}"#.utf8)) == nil, "a cover with no real zone is refused")
    check(alibiWish(fromMessage: Data(#"{"cover":{"configuration":"","timezone":"Etc/GMT-1"}}"#.utf8)) == nil, "a cover with no kind is refused")
    check(alibiWish(fromMessage: Data(#"{"something":"else"}"#.utf8)) == nil && alibiWish(fromMessage: Data("[".utf8)) == nil, "other messages aren't covers")
    check(AlibiWish(configuration: "custom", timezone: "Etc/GMT-1", locale: nil).country == nil, "a place without a locale names no country")
    // Foundation takes zones the helper refuses; the Mac can't be held on those, so they name no place.
    for zone in ["EST5EDT", "GMT+0330", "Etc", "../etc/localtime", "Etc/GMT-1/a/b", "Etc//UTC", ""] {
        check(!TimeZoneHelper.accepts(zone), "the helper refuses \(zone)")
    }
    check(TimeZoneHelper.accepts("Etc/GMT-1") && TimeZoneHelper.accepts("Etc/UTC"), "the helper takes zone database names")
    check(TimeZone(identifier: "GMT+0330") != nil && AlibiWish(configuration: "custom", timezone: "GMT+0330", locale: nil).zone == nil,
          "a zone only Foundation takes names no place")
    // Alibi in more than one browser or profile, each with a host and a file of its own: the newest place wins,
    // and Off or Match my IP address in one never outvotes a place in another.
    let stockholm = AlibiWish(configuration: "stockholm", timezone: "Etc/GMT-1", locale: "sv-SE")
    let further = AlibiWish(configuration: "custom", timezone: "Etc/GMT-9", locale: nil)
    let quiet = AlibiWish(configuration: "browserDefault", timezone: nil, locale: nil)
    let early = Date(timeIntervalSince1970: 1_761_217_200), late = early.addingTimeInterval(60)
    check(pickWish([AlibiHeard(pid: 1, heard: early, cover: stockholm), AlibiHeard(pid: 2, heard: late, cover: quiet)]) == stockholm,
          "Off in another browser leaves a place alone")
    check(pickWish([AlibiHeard(pid: 1, heard: early, cover: stockholm), AlibiHeard(pid: 2, heard: late, cover: further)]) == further
          && pickWish([AlibiHeard(pid: 2, heard: late, cover: further), AlibiHeard(pid: 1, heard: early, cover: stockholm)]) == further,
          "the newest place wins")
    check(pickWish([AlibiHeard(pid: 1, heard: late, cover: quiet)]) == nil && pickWish([]) == nil, "no place, nothing for the Mac")
    let file = try? JSONDecoder().decode(AlibiHeard.self, from: JSONEncoder().encode(AlibiHeard(pid: 7, heard: early, cover: stockholm)))
    check(file == AlibiHeard(pid: 7, heard: early, cover: stockholm), "a host's file reads back")
    check(AlibiHost.wishURL(pid: 7).lastPathComponent == "alibi-cover-7.json", "a file per host")
    // Alibi's place counts only with Match time zone and Follow Alibi's location both on; the second is off by default.
    var matching = AppSettings()
    matching.matchTimeZone = true
    check(followedPlace(place, matching) == nil, "Follow Alibi's location starts off")
    var alibiOnly = AppSettings()
    alibiOnly.followAlibi = true
    check(followedPlace(place, alibiOnly) == nil, "following Alibi needs Match time zone")
    matching.followAlibi = true
    check(followedPlace(place, matching) == place, "both on: the Mac follows Alibi's place")
    let saved = try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(matching))
    check(saved?.followAlibi == true && (try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)))?.followAlibi == false,
          "Follow Alibi's location is saved, and off when settings.json doesn't say")
    // Where the clock goes: Alibi's place first, otherwise as before. Off asks nothing of the Mac.
    func zoneFor(_ wish: AlibiWish?, vpn: Bool = true, known: Bool = true) -> String? {
        timeZoneTarget(wish: wish, exitZone: "Etc/GMT-2", onVpn: vpn, connectionKnown: known, home: "GMT+0330")
    }
    check(zoneFor(place) == "Etc/GMT-1", "Alibi's place wins over the exit")
    check(zoneFor(place, vpn: false, known: false) == "Etc/GMT-1", "Alibi's place needs no connection")
    check(zoneFor(off) == "Etc/GMT-2" && zoneFor(byIp) == "Etc/GMT-2" && zoneFor(nil) == "Etc/GMT-2",
          "Alibi off, Match my IP address, or no word from Alibi: the exit")
    check(zoneFor(off, vpn: false) == "GMT+0330" && zoneFor(nil, vpn: false) == "GMT+0330", "no VPN: home, Alibi off or not")
    check(zoneFor(nil, known: false) == nil && zoneFor(off, known: false) == nil, "no connection and no place: no answer yet")
    func regionFor(_ wish: AlibiWish?, vpn: Bool = true) -> String? {
        regionTarget(wish: wish, exitCountry: "XB", onVpn: vpn, connectionKnown: true, home: "XA")
    }
    check(regionFor(place) == "SE", "the region follows Alibi's place")
    check(regionFor(AlibiWish(configuration: "custom", timezone: "Etc/GMT-1", locale: nil)) == "XA", "a place without a country keeps the home region")
    check(regionFor(off) == "XB" && regionFor(byIp) == "XB" && regionFor(off, vpn: false) == "XA" && regionFor(nil, vpn: false) == "XA",
          "region: the exit on a VPN, home without one, Alibi off or not")
    // The Mac on Alibi's place, the connection somewhere else: a site can compare the two.
    var following = AppSettings()
    following.matchTimeZone = true
    following.matchRegion = true
    let onPlace = MacFacts(timeZone: "Etc/GMT-1", automaticZone: false, region: "SE")
    func warned(_ place: AlibiWish, at loc: Location = exitZoned) -> [ConsistencyKind] {
        consistencyWarnings(location: loc, onVpn: true, mac: onPlace, settings: following, matchFailing: false, alibiPlace: place).map(\.kind)
    }
    check(warned(stockholm) == [.timeZone], "Alibi's place in another country than the connection")
    var exitInSweden = exitZoned
    exitInSweden.countryCode = "SE"
    check(warned(stockholm, at: exitInSweden).isEmpty, "Alibi's place in the connection's country")
    // A custom cover with a zone and no locale names no country: its zone against the exit's.
    let zoneOnly = AlibiWish(configuration: "custom", timezone: "Etc/GMT-1", locale: nil)
    var exitElsewhere = exitZoned
    exitElsewhere.timeZone = "Etc/GMT-2"
    check(warned(zoneOnly, at: exitElsewhere) == [.timeZone], "a place without a country on another zone than the exit")
    check(warned(zoneOnly).isEmpty, "a place without a country on the exit's zone")

    // Computer name
    let owner = ["alice", "liddell", "aliddell"]
    check(ComputerName.mentions("Alice's MacBook Pro", owner) && ComputerName.mentions("Alices-MacBook-Pro", owner)
          && ComputerName.mentions("aliddell-mbp", owner), "computer names that give the owner away")
    check(!ComputerName.mentions("MacBook Pro", owner) && !ComputerName.mentions("Malice", owner), "whole words only")
    check(ComputerName.suggestion("Alice’s MacBook Pro", owner) == "MacBook Pro", "suggestion drops the owner's name")
    check(ComputerName.suggestion("alice", owner) == "Mac" && ComputerName.suggestion(nil, owner) == "Mac", "suggestion falls back to Mac")
    check(ComputerName.hostName("Studio Mac (2)") == "Studio-Mac-2" && ComputerName.hostName("☕️") == "Mac", "Bonjour name")
    var namedMac = MacFacts(timeZone: "Etc/GMT-1", automaticZone: false, region: "XB",
                         computerName: ComputerName.Names(name: "Alice's MacBook Pro", host: "Alices-MacBook-Pro"), ownerWords: owner)
    check(kinds(namedMac, vpn: false) == [.computerName], "the computer name warns with or without a VPN")
    var nameOff = AppSettings()
    nameOff.warnComputerName = false
    check(kinds(namedMac, nameOff).isEmpty, "computer name warning off")
    namedMac.computerName = ComputerName.Names(name: "MacBook Pro", host: "MacBook-Pro")
    check(kinds(namedMac).isEmpty, "a generic name doesn't warn")

    // status.json: git-ip-guard reads these exact names. Whole seconds; unknowns left out.
    let regional = Location(ip: "198.51.100.1", country: "Exit Country", countryCode: "XB", region: "Exit Region", isp: "Tunnel Provider AB", isVpn: true)
    let at1 = Date(timeIntervalSince1970: 1_761_217_200.7)
    let full = String(decoding: StatusFile.encode(GeoStatus(kind: .safe, location: regional, checkedAt: at1), pid: 42) ?? Data(), as: UTF8.self)
    check(full == #"{"checkedAt":1761217200,"country":"Exit Country","countryCode":"XB","ip":"198.51.100.1","isVpn":true,"isp":"Tunnel Provider AB","kind":"safe","pid":42,"region":"Exit Region","version":1}"#, "status file shape: \(full)")
    let bare = String(decoding: StatusFile.encode(GeoStatus(kind: .offline, checkedAt: at1), pid: 42) ?? Data(), as: UTF8.self)
    check(bare == #"{"checkedAt":1761217200,"kind":"offline","pid":42,"version":1}"#, "status file without a location: \(bare)")

    var profileSettings = AppSettings()
    let requiringASN = ConnectionProfile(name: "Exit", locations: [SiteLocation(countryCode: "XB", country: "Exit Country")], asns: [64500])
    profileSettings.connectionProfiles = [requiringASN]
    profileSettings.activeProfileID = requiringASN.id
    profileSettings.connectionProfilesEnabled = true
    let profileKind = evaluateLocation(regional, profileSettings).kind
    check(profileKind == .unknown, "the missing ASN produces an inconclusive profile result")
    for kind: GeoKind in [profileKind, .offline, .checking, .violation] {
        let status = GeoStatus(kind: kind, location: regional, checkedAt: at1)
        let json = StatusFile.encode(status, pid: 42).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let keys = Set(json?.keys.map { $0 } ?? [])
        check(kind == .violation ? json?["ip"] as? String == regional.ip : keys == ["pid", "checkedAt", "kind", "version"],
              "status.json publishes location fields only for conclusive verdicts")
    }

    // Updates
    let release: [String: Any] = ["tag_name": "v1.10.0", "html_url": "https://github.com/doxigo/whereabouts/releases/tag/v1.10.0", "assets": [
        ["name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"],
        ["name": "Whereabouts-1.10.0.dmg", "browser_download_url": "https://github.com/doxigo/whereabouts/releases/download/v1.10.0/app.dmg"],
    ]]
    check(newerRelease(release, than: "1.9.2")?.dmg?.lastPathComponent == "app.dmg", "newer release picks the disk image")
    check(newerRelease(release, than: "1.10.0") == nil, "same version isn't an update")
    check(newerRelease(["tag_name": "v2.0.0", "html_url": "https://example.com/r"], than: "1.0")?.dmg == nil, "release without a disk image")

    await dnsTests { ok, message in check(ok, message) }
    await matchingTests { ok, message in check(ok, message) }
    await firefoxTests { ok, message in check(ok, message) }
    await regressionTests { ok, message in check(ok, message) }
    await protectionFeatureTests { ok, message in check(ok, message) }

    print(failures == 0 ? "selftest: all \(checks) checks passed" : "selftest: \(failures) of \(checks) checks failed")
    exit(failures == 0 ? 0 : 1)
}
