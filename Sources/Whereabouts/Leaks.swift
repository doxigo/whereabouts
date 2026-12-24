import Foundation
import Network

// Leak checks: the paths that bypass a VPN even when the IPv4 exit looks
// perfect — IPv6 traffic, UDP (what WebRTC shows a page) and DNS queries. Each is
// judged against the current IPv4 exit, and they deliberately never engage the kill
// switch: a verdict drawn from a resolver list can't justify cutting someone's internet.

// Anycast resolvers geolocate to the nearest edge node, not a path, so country
// alone never makes them a leak.
private let globalResolvers: Set<String> = [
    "1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4", "9.9.9.9", "149.112.112.112",
    "208.67.222.222", "208.67.220.220", "94.140.14.14", "94.140.15.15",
    "2606:4700:4700::1111", "2606:4700:4700::1001", "2001:4860:4860::8888", "2001:4860:4860::8844", "2620:fe::fe",
]

struct ResolverBlock: Equatable {
    var nameservers: [String] = []
    var iface: String?
    /// Split-DNS entries serve one domain only, so they aren't the default.
    var scopedDomain: String?
}

/// Default resolver blocks from `scutil --dns` (the section above the scoped ones).
func parseResolvers(_ output: String) -> [ResolverBlock] {
    let head = output.components(separatedBy: "DNS configuration (for scoped queries)")[0]
    var blocks: [ResolverBlock] = []
    for raw in head.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.wholeMatch(of: /resolver #\d+/) != nil {
            blocks.append(ResolverBlock())
        } else if blocks.isEmpty {
            continue
        } else if let m = line.wholeMatch(of: /nameserver\[\d+\]\s*:\s*(\S+)/) {
            blocks[blocks.count - 1].nameservers.append(String(m.1))
        } else if let m = line.firstMatch(of: /^if_index\s*:\s*\d+\s*\(([^)]+)\)/) {
            blocks[blocks.count - 1].iface = String(m.1)
        } else if let m = line.wholeMatch(of: /domain\s*:\s*(\S+)/) {
            blocks[blocks.count - 1].scopedDomain = String(m.1)
        }
    }
    return blocks.filter { !$0.nameservers.isEmpty }
}

/// Reachable only on the LAN or a tunnel's own subnet — a router or a VPN-internal resolver.
func isPrivateAddress(_ address: String) -> Bool {
    let value = address.lowercased()
    if value.contains(":") {
        return value == "::1" || ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains { value.hasPrefix($0) }
    }
    let parts = value.split(separator: ".").compactMap { Int($0) }
    guard parts.count == 4 else { return false }
    let (a, b) = (parts[0], parts[1])
    return a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && (16...31).contains(b))
        || (a == 192 && b == 168)
        // 100.64.0.0/10 (carrier-grade NAT) is what many VPNs use for their resolver.
        || (a == 100 && (64...127).contains(b))
}

private let cloudflareResolvers: Set<String> = ["1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"]

func egressQuery(_ resolver: String, standardClass: Bool = false) -> [String] {
    if !standardClass, cloudflareResolvers.contains(resolver.lowercased()) {
        return ["@\(resolver)", "ch", "txt", "whoami.cloudflare"]
    }
    return ["@\(resolver)", "txt", "o-o.myaddr.l.google.com"]
}

struct DnsEgress: Equatable {
    let address: String
    var prefix: Int?

    func matches(_ exit: String) -> Bool {
        guard let prefix else { return address == exit }
        guard (24...32).contains(prefix), let network = IPv4Address(address), let ip = IPv4Address(exit) else { return false }
        let mask = UInt8.max << (32 - prefix)
        return network.rawValue.prefix(3) == ip.rawValue.prefix(3)
            && network.rawValue[3] == (ip.rawValue[3] & mask)
    }
}

/// Google can report both the recursive resolver and the client subnet (ECS).
/// Only the latter identifies the client. Never treat a broad prefix as an exit match.
func dnsEgress(_ digOutput: String) -> DnsEgress? {
    let values = digOutput.split(separator: "\n")
        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \r")) }
        .filter { !$0.isEmpty && !$0.hasPrefix(";") }
    let marker = "edns0-client-subnet "
    let addresses = values.filter(isIPAddress)
    guard addresses.count <= 1 else { return nil }
    if let ecs = values.first(where: { $0.hasPrefix(marker) }), values.count == addresses.count + 1 {
        let parts = ecs.dropFirst(marker.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let prefix = Int(parts[1]), (24...32).contains(prefix),
              IPv4Address(String(parts[0])) != nil, !isPrivateAddress(String(parts[0])) else { return nil }
        let subnet = DnsEgress(address: String(parts[0]), prefix: prefix)
        return subnet.matches(subnet.address) ? subnet : nil
    }
    guard values.count == 1, let address = addresses.first, !isPrivateAddress(address) else { return nil }
    return DnsEgress(address: address)
}

struct DnsPath {
    var iface: String?
    var egress: DnsEgress?
    var usedStandardFallback = false
}

func dnsPath(_ address: String, iface: String?, query: @Sendable ([String]) async -> String?) async -> DnsPath {
    guard !isTunnelInterface(iface), !Task.isCancelled else { return DnsPath(iface: iface) }
    let output = await query(egressQuery(address))
    // A forwarding router can refuse CHAOS queries while answering ordinary TXT queries.
    if cloudflareResolvers.contains(address.lowercased()), (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
       !Task.isCancelled {
        let fallback = await query(egressQuery(address, standardClass: true))
        return DnsPath(iface: iface, egress: fallback.flatMap(dnsEgress), usedStandardFallback: true)
    }
    return DnsPath(iface: iface, egress: output.flatMap(dnsEgress))
}

func probeDnsPath(_ address: String) async -> DnsPath {
    let args = ["-n", "get"] + (address.contains(":") ? ["-inet6"] : []) + [address]
    let route = try? await run("/sbin/route", args, timeout: 3)
    return await dnsPath(address, iface: route.flatMap(routeInterface)) { query in
        try? await run("/usr/bin/dig", ["+short", "+time=2", "+tries=2"] + query, timeout: 6)
    }
}

/// A resolver on this Mac itself: a DNS proxy (Cloudflare WARP, NextDNS, dnscrypt-proxy) that forwards queries on its own.
func isLoopbackAddress(_ address: String) -> Bool { address == "::1" || address.hasPrefix("127.") }

@MainActor
func assessDns(_ blocks: [ResolverBlock], baseline: Location?, vpnLikely: Bool,
               probe: @escaping @Sendable (String) async -> DnsPath,
               locate: (String) async -> Location?) async -> DnsCheck {
    let defaults = blocks.filter { $0.scopedDomain == nil || $0.scopedDomain == "." }
    var resolvers = defaults.flatMap { block in
        block.nameservers.map { DnsResolver(address: $0, iface: block.iface, isPrivate: isPrivateAddress($0)) }
    }
    guard !resolvers.isEmpty else {
        return DnsCheck(state: .unknown, message: "No default DNS resolvers are configured.", reason: "No default DNS")
    }
    let addresses = Set(resolvers.filter { !isTunnelInterface($0.iface) }.map(\.address))
    guard addresses.count <= 3, resolvers.allSatisfy({ isIPAddress($0.address) }) else {
        return DnsCheck(state: .inconclusive, resolvers: resolvers, message: "Whereabouts couldn't check every default resolver.", reason: "Unverified resolvers")
    }

    // A router VPN leaves the Mac on Wi-Fi. Test each configured destination even without a VPN name.
    let paths = await withTaskGroup(of: (String, DnsPath).self) { group in
        for address in addresses {
            group.addTask { (address, await probe(address)) }
        }
        var paths: [String: DnsPath] = [:]
        for await (address, path) in group { paths[address] = path }
        return paths
    }

    var unverified: [(reason: String, server: String, finding: String)] = []
    var evidence: [(server: String, finding: String)] = []
    for i in resolvers.indices {
        let address = resolvers[i].address
        let path = paths[address]
        if !isTunnelInterface(resolvers[i].iface), let iface = path?.iface { resolvers[i].iface = iface }
        if let iface = resolvers[i].iface, isTunnelInterface(iface) {
            evidence.append((address, "go through the VPN tunnel (\(iface))."))
            continue
        }
        guard let baseline, let exit = baseline.ip else {
            return DnsCheck(state: .unknown, resolvers: resolvers, message: "DNS needs a public IPv4 address to compare with.", reason: "Waiting on IPv4")
        }
        let egress = path?.egress
        if let egress, egress.matches(exit) {
            evidence.append((address, egress.prefix == nil ? "leave from the same public IP as your IPv4 connection."
                             : "leave from a subnet that includes your public IPv4 address."))
            continue
        }

        let reportsClient = (cloudflareResolvers.contains(address.lowercased()) && path?.usedStandardFallback == false)
            || egress?.prefix != nil
        var upstream: Location?
        if !reportsClient, let egress {
            upstream = await locate(egress.address)
            if vpnLikely, let upstream, sameNetwork(upstream, baseline) {
                evidence.append((address, "are forwarded through the same provider as your IPv4 exit."))
                continue
            }
        }
        if isLoopbackAddress(address) {
            unverified.append(("Local DNS proxy", address, "go to a DNS proxy on this Mac, which didn’t confirm where it forwards them."))
            continue
        }
        if vpnLikely, resolvers[i].isPrivate, let iface = path?.iface {
            return DnsCheck(state: .leak, resolvers: resolvers, message: "DNS goes to \(address) on \(iface) outside the VPN tunnel.")
        }
        if vpnLikely, !resolvers[i].isPrivate, !globalResolvers.contains(address.lowercased()),
           let location = await locate(address) {
            resolvers[i].country = location.country
            resolvers[i].countryCode = location.countryCode
            resolvers[i].isp = location.isp
            if let code = location.countryCode, let exitCode = baseline.countryCode, code != exitCode {
                return DnsCheck(state: .leak, resolvers: resolvers,
                                message: "DNS goes to \(address) in \(location.country ?? code), while IPv4 exits in \(baseline.place).")
            }
        }
        if egress == nil {
            unverified.append(("No DNS evidence", address, "got no usable address back, so it isn’t clear where they leave."))
        } else if reportsClient {
            unverified.insert((DnsCheck.differentExit, address, "leave from another address or subnet than your IPv4 connection."), at: 0)
        } else if let upstream, let asn = upstream.asn {
            let provider = [upstream.isp, "AS\(asn)", upstream.country].compactMap { $0 }.joined(separator: ", ")
            unverified.append(("Unverified (AS\(asn))", address, "are passed on by \(provider), which reported no client IP or subnet."))
        } else {
            unverified.append(("No client IP", address, "are passed on by a server that didn’t say where they came from."))
        }
    }
    if let first = unverified.first {
        return DnsCheck(state: .inconclusive, resolvers: resolvers,
                        message: dnsFindings(unverified.map { ($0.server, $0.finding) }), reason: first.reason)
    }
    return DnsCheck(state: .ok, resolvers: resolvers, message: dnsFindings(evidence))
}

/// One sentence for all the servers it's true of, instead of the same one for each.
func dnsFindings(_ all: [(server: String, finding: String)]) -> String {
    var findings: [String] = []
    for one in all where !findings.contains(one.finding) { findings.append(one.finding) }
    return findings.map { finding in
        "Lookups to \(ListFormatter.localizedString(byJoining: all.filter { $0.finding == finding }.map(\.server))) \(finding)"
    }.joined(separator: " ")
}

func unansweredExitCheck(_ transport: String) -> ExitCheck {
    ExitCheck(state: .unknown, message: "No \(transport) probe answered. Connectivity and leak protection could not be verified.", reason: "No answer")
}

/// An IPv4 echo alone says nothing about the route an IPv6 connection could take.
func missingIpv6Check(ipv4Answered: Bool, pathSupportsIPv6: Bool?) -> ExitCheck {
    if ipv4Answered && pathSupportsIPv6 == false {
        return ExitCheck(state: .none, message: "This network gives your Mac no IPv6 connection, so nothing can leave over IPv6.")
    }
    if ipv4Answered {
        return ExitCheck(state: .unknown, message: "Your Mac has an IPv6 route, but no IPv6 test site answered, so Whereabouts can't tell where IPv6 traffic exits. A VPN that blocks IPv6 looks like this.", reason: "Unverified")
    }
    return unansweredExitCheck("IPv6")
}

extension Monitor {
    func checkLeaks() async {
        guard !leakInFlight else { leakRecheckQueued = true; return }
        let generation = pathChanges
        leakInFlight = true
        defer {
            if generation == pathChanges {
                leakInFlight = false
                leakRecheckQueued = false
                let waiters = leakWaiters
                leakWaiters = []
                waiters.forEach { $0.resume() }
            }
        }
        repeat {
            leakRecheckQueued = false
            let started = ContinuousClock.now
            let baseline = geo.location
            let result = if let leakProbe { await leakProbe(baseline) } else { await probeLeaks(baseline) }
            guard !Task.isCancelled, generation == pathChanges else { return }
            if baseline != geo.location {
                leakRecheckQueued = true
                continue
            }
            if !leakRecheckQueued {
                leak = result
                leakCheckedAt = started
                refreshProtectedLaunches()
                announceLeaks()
            }
        } while leakRecheckQueued
    }

    private func probeLeaks(_ baseline: Location?) async -> LeakStatus {
        async let ipv6 = checkIpv6(baseline)
        async let udp = checkUdp(baseline)
        async let dns = checkDns(baseline)
        return LeakStatus(ipv6: await ipv6, udp: await udp, dns: await dns)
    }

    private func diagnosticLocation(_ ip: String) async -> Location? {
        if settings.customLookupURL.isEmpty { return await geolocate(ip) }
        let location = try? await customLocation(settings.customLookupURL, ip: ip)
        return location?.metadataIssue == nil ? location : nil
    }

    private func checkIpv6(_ baseline: Location?) async -> ExitCheck {
        guard settings.ipv6Check else { return ExitCheck(state: .off, message: "IPv6 leak check is off.") }

        // AAAA-only hosts: an answer proves real IPv6 egress and shows the address the internet sees.
        // Then dual-stack ones: a proxy on the way reaches those over IPv6 even when this Mac has none.
        var ip: String?, ipv4Answered = false
        for url in ["https://api6.ipify.org?format=json", "https://ipv6.icanhazip.com",
                    "https://api64.ipify.org?format=json", "https://icanhazip.com"] where ip == nil {
            guard let data = try? await fetchData(url, timeout: 6) else { continue }
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = text.hasPrefix("{")
                ? ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["ip"] as? String
                : text
            // No colon isn't IPv6 — an IPv4 echo would be a false "you have IPv6". Only a dual-stack host can send one.
            guard let value, isIPAddress(value) else { continue }
            if value.contains(":") { ip = value } else { ipv4Answered = true }
        }
        guard let ip else { return missingIpv6Check(ipv4Answered: ipv4Answered, pathSupportsIPv6: pathSupportsIPv6) }

        let located = await diagnosticLocation(ip)
        var check = ExitCheck(state: .unknown, ip: ip, isp: located?.isp, countryCode: located?.countryCode, message: "")
        guard let located, let code = located.countryCode else {
            check.message = "You have IPv6 (\(ip)) but its location couldn't be resolved."
            check.reason = "Can't locate"
            return check
        }
        guard let baseline, let baseCode = baseline.countryCode else {
            check.message = "IPv6 exits in \(located.place) — waiting on an IPv4 result to compare against."
            check.reason = "Waiting on IPv4"
            return check
        }
        if code != baseCode {
            check.state = .leak
            check.message = "IPv6 traffic exits in \(located.place) while IPv4 exits in \(baseline.place) — your IPv6 is bypassing the tunnel."
        } else if settings.ispMode == .allowlist, !settings.expectedIsps.isEmpty, let isp = located.isp,
                  !ispMatches(isp, settings.expectedIsps) {
            // Same country, different provider: the "VPN only tunnels IPv4" case.
            check.state = .leak
            check.message = "IPv6 exits in \(located.place) through \(isp), which isn't one of your expected providers."
        } else {
            check.state = .ok
            check.message = "IPv6 exits in \(located.place), same as IPv4."
        }
        return check
    }

    /// Asks two STUN servers, since a proxy can send each connection out a different address.
    private func checkUdp(_ baseline: Location?) async -> ExitCheck {
        guard settings.udpCheck else { return ExitCheck(state: .off, message: "UDP leak check is off.") }
        let seen = await withTaskGroup(of: String?.self) { group in
            for (host, port) in [("stun.l.google.com", UInt16(19302)), ("stun.cloudflare.com", 3478)] {
                group.addTask { await stunAddress(host, port) }
            }
            var seen: [String] = []
            for await ip in group { if let ip, !seen.contains(ip) { seen.append(ip) } }
            return seen
        }
        guard !seen.isEmpty else {
            return unansweredExitCheck("UDP")
        }
        guard let baseline, let exitIp = baseline.ip, let exitCode = baseline.countryCode else {
            return ExitCheck(state: .unknown, ip: seen.joined(separator: ", "),
                             message: "UDP leaves from \(seen.joined(separator: ", ")). Waiting on an IPv4 result to compare against.", reason: "Waiting on IPv4")
        }
        let others = udpStrays(seen, exit: exitIp)
        guard !others.isEmpty else {
            return ExitCheck(state: .ok, ip: exitIp, isp: baseline.isp, message: seen.allSatisfy { $0 == exitIp }
                ? "UDP leaves from your IP address too, so WebRTC shows sites nothing new."
                : "UDP leaves from \(seen.joined(separator: ", ")), your VPN's own addresses beside \(exitIp): it shares connections among them.")
        }
        var places: [Location] = []
        for other in others {
            guard let located = await diagnosticLocation(other), let code = located.countryCode else { continue }
            if code != exitCode {
                return ExitCheck(state: .leak, ip: other, isp: located.isp, countryCode: code,
                                 message: "UDP leaves from \(other) in \(located.place) while your IP exits in \(baseline.place). WebRTC shows sites that address: UDP is bypassing the tunnel.")
            }
            if settings.ispMode == .allowlist, !settings.expectedIsps.isEmpty, let isp = located.isp, !ispMatches(isp, settings.expectedIsps) {
                return ExitCheck(state: .leak, ip: other, isp: isp, countryCode: code,
                                 message: "UDP leaves from \(other) in \(located.place) through \(isp), which isn't one of your expected providers.")
            }
            places.append(located)
        }
        let list = others.joined(separator: ", ")
        guard let place = places.first else {
            return ExitCheck(state: .unknown, ip: list, message: "UDP leaves from \(list), not your IP address, and its location couldn't be resolved.", reason: "Can't locate")
        }
        // Same place, but a page sees two addresses for one visitor: a proxy sending UDP, or each connection, out another way.
        return ExitCheck(state: .differs, ip: list, isp: place.isp,
                         message: "UDP leaves from \(list), not \(exitIp), though in \(place.place) too. WebRTC shows sites both addresses, which gives a proxy away. Send everything out one address, or seal WebRTC in Alibi.")
    }

    private func checkDns(_ baseline: Location?) async -> DnsCheck {
        guard settings.dnsCheck else { return DnsCheck(state: .off, message: "DNS leak check is off.") }
        guard let output = try? await run("/usr/sbin/scutil", ["--dns"]) else {
            return DnsCheck(state: .unknown, message: "Couldn't read the system DNS configuration.", reason: "Can't read settings")
        }
        let vpnLikely = geo.vpnName != nil || baseline?.isVpn == true
            || (settings.ispMode == .allowlist && ispMatches(baseline?.isp, settings.expectedIsps))
        return await assessDns(parseResolvers(output), baseline: baseline, vpnLikely: vpnLikely,
                               probe: { await probeDnsPath($0) }) { ip in
            if !vpnLikely && self.settings.customLookupURL.isEmpty { return await geolocate(ip, allowFallback: false) }
            return await self.diagnosticLocation(ip)
        }
    }

    /// Notifies once per distinct leak; the menu bar shows it for as long as it lasts.
    private func announceLeaks() {
        let messages = [leak.ipv6.state == .leak ? leak.ipv6.message : nil, leak.udp.state == .leak ? leak.udp.message : nil,
                        leak.dns.state == .leak ? leak.dns.message : nil]
            .compactMap { $0 }
        guard !messages.isEmpty else { leakAlertKey = nil; return }
        let key = messages.joined(separator: "|")
        guard key != leakAlertKey else { return }
        leakAlertKey = key
        log.warning("Leak detected: \(key)")
        let found: [Clue.ID?] = [leak.ipv6.state == .leak ? .connection : nil, leak.udp.state == .leak ? .calls : nil, leak.dns.state == .leak ? .lookups : nil]
        let words = giveawayWords(found.compactMap { $0 })
        notify(words.title, words.body, sound: true, topic: "leak")
    }

    /// What gives you away, in the window's words. Several at once are one message, which only names them.
    func giveawayWords(_ ids: [Clue.ID]) -> (title: String, body: String) {
        let found = clues.filter { ids.contains($0.id) }
        if found.count == 1 { return (found[0].id.givesAway, found[0].note) }
        let names = found.map { $0.id.givesAway.replacingOccurrences(of: " gives? you away", with: "", options: .regularExpression).lowercased() }
        let list = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        return ("\(found.count) things give you away", list.prefix(1).uppercased() + list.dropFirst() + ". Open Whereabouts to see how.")
    }
}

/// The addresses UDP left from that aren't the exit's. One in the exit's own network is the VPN's pool,
/// which every connection is dealt from (the IP itself alternates check to check), not a second way out.
func udpStrays(_ seen: [String], exit: String) -> [String] {
    seen.filter { networkKey($0) != networkKey(exit) }
}
