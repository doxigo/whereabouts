@testable import WhereaboutsCore
import os

@MainActor func dnsTests(_ check: (Bool, String) -> Void) async {
    let ip = "198.51.100.194"
    let exit = Location(ip: ip, countryCode: "XB", asn: 64500)
    let client = dnsEgress("\"198.51.100.194\"\n")
    let subnet = dnsEgress("\"203.0.113.1\"\n\"edns0-client-subnet 198.51.100.0/24\"\n")
    check(client?.matches(ip) == true && client?.matches("198.51.100.195") == false, "a reported client IP must match exactly")
    check(subnet?.matches(ip) == true && subnet?.matches("198.51.101.194") == false, "ECS matches only its reported subnet")
    let narrow = dnsEgress("\"edns0-client-subnet 198.51.100.192/26\"")
    check(narrow?.matches(ip) == true && narrow?.matches("198.51.100.191") == false, "ECS honors non-byte-aligned prefixes")
    let single = dnsEgress("\"edns0-client-subnet 198.51.100.194/32\"")
    check(single?.matches(ip) == true && single?.matches("198.51.100.195") == false, "a /32 ECS names just one client")

    for bad in ["0.0.0.0/0", "198.51.100.0/23", "198.51.100.0/33", "198.51.100.0", "invalid/24",
                "198.51.100.0/24/32", "198.51.100.12/24", "192.168.1.0/24"] {
        check(dnsEgress("\"\(ip)\"\n\"edns0-client-subnet \(bad)\"") == nil, "invalid ECS cannot fall back to a matching address: \(bad)")
    }
    check(dnsEgress("\"\(ip)\"\n\"edns0-client-subnet\"") == nil, "missing ECS value cannot certify an exit")
    check(dnsEgress("\"\(ip)\"\n\"203.0.113.12\"") == nil, "conflicting address answers are ambiguous")
    check(dnsEgress("\"edns0-client-subnet 198.51.100.0/24\"\n\"edns0-client-subnet 203.0.113.0/24\"") == nil,
          "conflicting ECS answers are ambiguous")
    check(dnsEgress("\"127.0.0.1\"") == nil && dnsEgress("not an address") == nil, "a local or malformed reply cannot identify public egress")
    check(egressQuery("1.1.1.1").first == "@1.1.1.1" && egressQuery("8.8.8.8").first == "@8.8.8.8",
          "each DNS query targets its configured resolver")
    let questions = OSAllocatedUnfairLock(initialState: [[String]]())
    let forwarded = await dnsPath("1.1.1.1", iface: "en0") { query in
        questions.withLock { $0.append(query) }
        return query.last == "whoami.cloudflare" ? "" : "\"2001:db8::1\""
    }
    check(questions.withLock({ $0 }) == [["@1.1.1.1", "ch", "txt", "whoami.cloudflare"], ["@1.1.1.1", "txt", "o-o.myaddr.l.google.com"]]
          && forwarded.usedStandardFallback && forwarded.egress?.address == "2001:db8::1",
          "a router refusing CHAOS gets a standard query on the same configured resolver")
    let direct = await dnsPath("1.1.1.1", iface: "utun3") { query in
        questions.withLock { $0.append(query) }
        return nil
    }
    check(direct.iface == "utun3" && questions.withLock({ $0.count }) == 2, "the route is preserved without a DNS query")

    let cloudflare = ResolverBlock(nameservers: ["1.1.1.1"], iface: "en0")
    let google = ResolverBlock(nameservers: ["8.8.8.8"], iface: "en0", scopedDomain: ".")
    let split = ResolverBlock(nameservers: ["10.0.0.53"], iface: "en0", scopedDomain: "work.test")
    let tunnel = ResolverBlock(nameservers: ["100.64.0.53"], iface: "utun3")
    let probes = OSAllocatedUnfairLock(initialState: [String]())
    let router = await assessDns([split, cloudflare, google], baseline: exit, vpnLikely: false, probe: { address in
        probes.withLock { $0.append(address) }
        return DnsPath(iface: "en0", egress: address == "1.1.1.1" ? client : subnet)
    }, locate: { _ in
        check(false, "direct DNS evidence should not require geolocation")
        return nil
    })
    check(router.state == .ok && probes.withLock({ $0.sorted() }) == ["1.1.1.1", "8.8.8.8"],
          "router VPN without a local service or ISP verifies both default resolvers and skips split DNS")
    probes.withLock { $0.removeAll() }
    let routed = await assessDns([tunnel, cloudflare], baseline: nil, vpnLikely: false, probe: { address in
        probes.withLock { $0.append(address) }
        return DnsPath(iface: "utun4")
    }, locate: { _ in nil })
    check(routed.state == .ok && probes.withLock({ $0 }) == ["1.1.1.1"] && routed.resolvers.last?.iface == "utun4",
          "configured tunnels skip probes and a tunnel route overrides the Wi-Fi interface")

    func assess(_ blocks: [ResolverBlock], vpn: Bool = false, paths: [String: DnsPath] = [:],
                locations: [String: Location] = [:]) async -> DnsCheck {
        await assessDns(blocks, baseline: exit, vpnLikely: vpn,
                        probe: { paths[$0] ?? DnsPath(iface: "en0") }, locate: { locations[$0] })
    }
    let matching = DnsPath(iface: "en0", egress: client)
    let missing = await assessDns([cloudflare], baseline: nil, vpnLikely: true, probe: { _ in matching }, locate: { _ in nil })
    check(missing.state == .unknown, "a public DNS address needs an exit to compare against")
    let mixed = await assess([cloudflare, google], paths: ["1.1.1.1": matching])
    check(mixed.state == .inconclusive && mixed.reason != nil, "one matching address cannot clear an unanswered second resolver")
    let different = DnsPath(iface: "en0", egress: dnsEgress("\"edns0-client-subnet 203.0.113.0/24\""))
    let mismatch = await assess([google, cloudflare], vpn: true, paths: ["1.1.1.1": matching, "8.8.8.8": different],
                                locations: ["203.0.113.0": Location(asn: 64500)])
    check(mismatch.state == .inconclusive, "provider agreement and a later match cannot override a different client subnet")
    let upstream = DnsPath(iface: "en0", egress: dnsEgress("\"203.0.113.37\""))
    let provider = ["203.0.113.37": Location(asn: 64500)]
    let wrongClient = await assess([cloudflare], vpn: true, paths: ["1.1.1.1": upstream], locations: provider)
    check(wrongClient.state == .inconclusive, "an exact client IP mismatch cannot pass on ASN alone")
    let noHint = await assess([google], paths: ["8.8.8.8": upstream], locations: provider)
    check(noHint.state == .inconclusive, "an upstream address alone cannot verify a router VPN")
    let shared = await assess([cloudflare, google], paths: ["1.1.1.1": forwarded, "8.8.8.8": forwarded],
                              locations: ["2001:db8::1": Location(countryCode: "XB", isp: "DNS Provider", asn: 64501)])
    check(shared.state == .inconclusive && shared.label.contains("64501") && shared.message.contains("DNS Provider"),
          "a different upstream in the exit country is identified without clearing preflight or claiming a leak")
    check(shared.message.components(separatedBy: "Lookups to").count == 2 && shared.message.contains("1.1.1.1") && shared.message.contains("8.8.8.8"),
          "what's true of several servers is said once: \(shared.message)")
    let splitOnly = await assess([split])
    check(splitOnly.state == .unknown, "split DNS alone provides no default resolver")
    let proxy = await assess([ResolverBlock(nameservers: ["127.0.0.1"])], vpn: true)
    check(proxy.state == .inconclusive, "an unverified local proxy is not a confirmed leak")
    let invalid = await assess([ResolverBlock(nameservers: ["bad-address"], iface: "utun3")])
    let servers = ["1.1.1.1", "1.0.0.1", "8.8.8.8", "8.8.4.4"]
    let excess = await assess([ResolverBlock(nameservers: servers, iface: "en0")])
    check(invalid.state == .inconclusive && excess.state == .inconclusive, "invalid or unchecked resolvers cannot pass")
    let tunneled = await assess([ResolverBlock(nameservers: servers, iface: "utun3")])
    check(tunneled.state == .ok, "tunnel-bound resolvers need no active DNS probe")

    let lan = ResolverBlock(nameservers: ["192.168.1.1"])
    let bypass = await assess([google, lan], vpn: true)
    check(bypass.state == .leak, "a VPN with DNS routed to the LAN fails even when another resolver is inconclusive")
    let foreign = await assess([ResolverBlock(nameservers: ["203.0.113.53"])], vpn: true,
                               locations: ["203.0.113.53": Location(countryCode: "XA")])
    check(foreign.state == .leak, "a non-anycast resolver outside the VPN exit country still signals a leak")
}
