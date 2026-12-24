import Foundation
import SystemConfiguration

// Network kill switch: loads block rules into the macOS packet filter (pf), the
// same mechanism a VPN client's "network lock" uses. Interfaces are never touched
// (Wi-Fi keeps its lease), the LAN keeps working, and nothing persistent is
// written, so a reboot always restores traffic.
//
// Rules live in the anchor `com.apple/100.Whereabouts`: /etc/pf.conf already
// evaluates `anchor "com.apple/*"`, and `100.` sorts ahead of Apple's own
// anchors so our `quick` rules win. pf needs root, so a one-time admin prompt
// installs a root-owned helper and grants only its listed commands. The helper
// validates address arguments for hold and verify.

/// What a monitor currently sees, for deciding when a paused kill switch may
/// re-arm. `unknown` (offline, mid-reconnect) must never count as a recovery.
enum TriggerState { case violating, clear, unknown }

enum KillSwitch {
    static let helperVersion = 7
    static let helperPath = "\(Privileged.appDir)/killswitch-helper.sh"
    static let tokenFile = "\(Privileged.appDir)/killswitch-pf.token"
    static let sudoersPath = "/etc/sudoers.d/whereabouts-killswitch"
    static let anchor = "com.apple/100.Whereabouts"

    /// Emergency recovery also works if the installed helper is missing.
    static var manualUnblockCommand: String {
        "sudo \(Privileged.q(helperPath)) release || sudo /sbin/pfctl -a \(Privileged.q(anchor)) -F all"
    }

    // Use the current release logic during uninstall too, including for older installations.
    private static let releaseRules = #"""
    if [ "${1:-}" != cleanup ]; then $PFCTL -a "$ANCHOR" -F all >/dev/null || exit 3; fi
    RULES=$($PFCTL -a "$ANCHOR" -s rules) || exit 3
    [ -z "$RULES" ] || { echo "whereabouts: firewall anchor still has rules" >&2; exit 3; }
    if [ -s "$TOKEN_FILE" ]; then
      remaining=$(/usr/bin/mktemp "${TOKEN_FILE}.XXXXXX") || exit 4
      trap '/bin/rm -f "$remaining"' EXIT
      while IFS= read -r tok || [ -n "$tok" ]; do
        [ -n "$tok" ] || continue
        if ! error=$($PFCTL -X "$tok" 2>&1); then
          # A reboot, or an interrupted earlier release, can leave an already-invalid token.
          if [[ "$error" != *"pf: token invalid"* ]]; then
            printf '%s\n' "$error" >&2
            printf '%s\n' "$tok" >> "$remaining" || exit 4
          fi
        fi
      done < "$TOKEN_FILE" || exit 4
      if [ -s "$remaining" ]; then
        /bin/mv -f "$remaining" "$TOKEN_FILE" || exit 4
        exit 4
      fi
      /bin/rm -f "$remaining" "$TOKEN_FILE" || exit 4
    fi
    """#

    static let helperScript = #"""
    #!/bin/bash
    # WHEREABOUTS_HELPER_VERSION=\#(helperVersion)
    # Whereabouts kill switch helper. Cuts internet traffic with pf. Interfaces are
    # never touched and nothing persistent is written, so a reboot restores traffic.
    set -uo pipefail
    umask 077
    # macOS sudo keeps the caller's PATH (no secure_path), so without this any program
    # running as the user could plant its own grep or rm and run it as root.
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin

    PFCTL=/sbin/pfctl
    ANCHOR=\#(Privileged.q(anchor))
    TOKEN_FILE=\#(Privileged.q(tokenFile))

    emit_rules() {
      cat <<'WA_RULES'
    pass quick on lo0 all
    # Local network stays reachable (router, printers, AirDrop, VMs). DESTINATION
    # only: a "from <private>" rule would match this Mac's own address and pass
    # the entire internet.
    pass quick inet from any to { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }
    pass quick inet6 from any to { ::1, fe80::/10, fc00::/7, ff00::/8 }
    # DHCP/DHCPv6, so interfaces keep their leases.
    pass quick inet proto udp from any port 68 to any port 67
    pass quick inet proto udp from any port 67 to any port 68
    pass quick inet6 proto udp from any port 546 to any port 547
    pass quick inet6 proto udp from any port 547 to any port 546
    WA_RULES
      # A hold for sleep also lets through VPN tunnels and the addresses it was given.
      [ -n "${HOLD_RULES:-}" ] && printf '%s\n' "$HOLD_RULES"
      # Everything else - the internet, including any VPN tunnel outside a hold - is dropped.
      if [ "${mode:-}" = verify ]; then echo 'block drop quick all label "whereabouts-verify"'
      elif [ "${mode:-}" = hold ]; then echo 'block drop quick all label "whereabouts-hold"'
      else echo 'block drop quick all'; fi
    }

    load_rules() {
      # Without the anchor point our rules would load but never be evaluated.
      if ! $PFCTL -s rules 2>/dev/null | grep -qF 'anchor "com.apple/*"'; then
        echo "whereabouts: /etc/pf.conf has no com.apple anchor point" >&2
        exit 5
      fi
      if ! RULE_ERROR=$(emit_rules | $PFCTL -a "$ANCHOR" -f - 2>&1); then
        echo "whereabouts: failed to load pf block rules: $RULE_ERROR" >&2
        exit 3
      fi
      # pf enable is reference counted; hold our own token so other pf users
      # (Internet Sharing, the app firewall) are never disturbed. The token file
      # outlives its reference when the Mac reboots or loses power while blocked,
      # so ask again whenever pf isn't actually on; release drops every token listed.
      # ponytail: a stale token is trusted while someone else keeps pf on. Check
      # `pfctl -s References` for it if that ever lets a block lapse.
      if [ ! -s "$TOKEN_FILE" ] || ! $PFCTL -s info 2>/dev/null | grep -qF "Status: Enabled"; then
        TOKEN=$($PFCTL -E 2>&1 | awk '/Token/ { print $NF }' | tail -n 1)
        if [ -n "$TOKEN" ]; then
          if ! echo "$TOKEN" >> "$TOKEN_FILE"; then
            $PFCTL -X "$TOKEN" >/dev/null 2>&1
            echo "whereabouts: could not save firewall reference" >&2
            exit 4
          fi
          chmod 600 "$TOKEN_FILE" || exit 4
        else
          echo "whereabouts: missing firewall reference" >&2
          exit 4
        fi
      fi
      if ! $PFCTL -s info 2>/dev/null | grep -qF "Status: Enabled"; then
        $PFCTL -a "$ANCHOR" -F all >/dev/null 2>&1
        echo "whereabouts: pf could not be enabled" >&2
        exit 4
      fi
      # Drop existing state, or traffic already in flight rides past the block.
      if ! $PFCTL -F states >/dev/null; then
        echo "whereabouts: could not clear existing firewall states" >&2
        exit 6
      fi
      echo active
    }

    case "${1:-}" in
      engage)
        load_rules
        ;;
      hold|verify)
        # The Mac is going to sleep: block, but let a VPN reconnect and the app check where
        # it is. Tunnels pass whole (what goes in still leaves through the physical interface,
        # where only the given addresses pass). "flags any" keeps a flow alive after the flush.
        # "dns:<address>" passes only DNS to it, so the app's lookups can resolve.
        mode="$1"
        shift
        [ $# -le 64 ] || { echo "whereabouts: too many addresses" >&2; exit 2; }
        HOLD_RULES=""
        if [ "$mode" = hold ]; then
          HOLD_RULES="pass quick on { $(echo utun{0..31} ipsec{0..3} ppp{0..3}) } all flags any"
        fi
        for arg in "$@"; do
          addr="${arg#dns:}"
          addr="${addr#vpn:}"
          if [[ "$addr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then family=inet
          elif [[ "$addr" =~ ^[0-9A-Fa-f:]{2,39}$ && "$addr" == *:* ]]; then family=inet6
          else echo "whereabouts: invalid address" >&2; exit 2
          fi
          if [[ "$arg" == dns:* ]]; then
            HOLD_RULES+=$'\n'"pass quick $family proto udp from any to $addr port 53"$'\n'"pass quick $family proto tcp from any to $addr port 53 flags any"
          elif [ "$mode" = verify ] && [[ "$arg" != vpn:* ]]; then
            HOLD_RULES+=$'\n'"pass quick $family proto tcp from any to $addr port 443 flags any"
          else
            HOLD_RULES+=$'\n'"pass quick $family from any to $addr flags any"$'\n'"pass quick $family from $addr to any flags any"
          fi
        done
        load_rules
        ;;
      release|cleanup)
        \#(releaseRules)
        echo inactive
        ;;
      status)
        RULES=$($PFCTL -a "$ANCHOR" -s rules) || exit 3
        if [ -z "$RULES" ]; then
          if [ -s "$TOKEN_FILE" ]; then echo cleanup; else echo inactive; fi
        elif ! $PFCTL -s info 2>/dev/null | grep -qF "Status: Enabled" ||
             ! $PFCTL -s rules 2>/dev/null | grep -qF 'anchor "com.apple/*"'; then
          echo degraded
        elif echo "$RULES" | grep -qF "whereabouts-verify"; then
          echo verifying
        elif echo "$RULES" | grep -qF "whereabouts-hold"; then
          echo held
        elif echo "$RULES" | grep -qF "block drop quick"; then
          echo active
        else
          echo degraded
        fi
        ;;
      *)
        echo "Usage: $0 {engage|hold [address...]|verify [address...]|release|cleanup|status}" >&2
        exit 1
        ;;
    esac
    """#

    static func setupScript(user: String) -> String {
        let helper = Privileged.sudoersPath(helperPath)
        return Privileged.installScript(helperPath: helperPath, helper: helperScript, sudoersPath: sudoersPath,
                                        grants: ["engage", "hold", "hold *", "verify", "verify *", "release", "cleanup", "status"].map { "\(user) ALL=(root) NOPASSWD: \(helper) \($0)" })
    }

    static let teardownScript = """
    #!/bin/bash
    set -uo pipefail
    PFCTL=/sbin/pfctl
    ANCHOR=\(Privileged.q(anchor))
    TOKEN_FILE=\(Privileged.q(tokenFile))
    \(releaseRules)
    /bin/rm -f \(Privileged.q(sudoersPath)) \(Privileged.q(helperPath)) || exit 1
    /bin/rmdir \(Privileged.q(Privileged.appDir)) 2>/dev/null
    exit 0
    """

    static func sudoHelper(_ command: String, timeout: TimeInterval = 10) async throws -> String {
        try await run("/usr/bin/sudo", ["-n", helperPath, command], timeout: timeout)
    }

    /// Installed helper version: nil when absent, 0 when unversioned.
    static func installedVersion() -> Int? {
        guard let content = try? String(contentsOfFile: helperPath, encoding: .utf8) else { return nil }
        return content.firstMatch(of: /WHEREABOUTS_HELPER_VERSION=(\d+)/).flatMap { Int($0.1) } ?? 0
    }

    /// Whether the helper takes `address`, by its own test: a dotted quad, or IPv6 written in hex digits
    /// and colons alone. Foundation takes more ("fe80::1%en0", "::ffff:192.0.2.1"), and one address the
    /// helper refuses fails the whole hold.
    static func accepts(_ address: String) -> Bool {
        isIPAddress(address) && address.wholeMatch(of: /([0-9]{1,3}\.){3}[0-9]{1,3}|[0-9A-Fa-f:]{2,39}/) != nil
    }

    /// What a hold lets through: the location lookups, DNS to public resolvers (the local
    /// network's pass already), and, while a tunnel carries the connection, the VPN's server.
    /// Blocking discovery, prepared off the main thread before sleep.
    static func dnsAddresses() -> [String] {
        (try? runSync("/usr/sbin/scutil", ["--dns"], timeout: 3)).map(dnsHoldAddresses) ?? []
    }

    static func holdAddresses(strict: Bool = false, includeLookups: Bool = true,
                              hosts: [String] = exitEchoHosts + Provider.builtIns.map(\.rawValue),
                              resolve: (String) -> [String] = resolveAddresses,
                              dns: () -> [String] = dnsAddresses, vpnPeers: () -> [String] = configuredVPNPeers,
                              sleepPeers: ([String]) -> [String] = sleepPeers) -> [String] {
        let lookups = includeLookups ? hosts.flatMap(resolve).filter(accepts) : []
        let peers = strict ? vpnPeers().filter(accepts).map { "vpn:\($0)" } : sleepPeers(lookups)
        var seen = Set<String>()
        return Array((dns() + lookups + peers).filter { seen.insert($0).inserted }.prefix(64))
    }

    static func configuredVPNPeers() -> [String] {
        guard let store = SCDynamicStoreCreate(nil, "Whereabouts" as CFString, nil, nil),
              let services = SCDynamicStoreCopyMultiple(store, nil, ["Setup:/Network/Service/[^/]+/(IPSec|PPP|VPN)$"] as CFArray)
                as? [String: [String: Any]] else { return [] }
        return configuredVPNPeers(in: services) { id in
            guard let connection = SCNetworkConnectionCreateWithServiceID(nil, id as CFString, nil, nil) else { return false }
            let status = SCNetworkConnectionGetStatus(connection)
            return status == .connected || status == .connecting
        }
    }

    static func configuredVPNPeers(in services: [String: [String: Any]], active: (String) -> Bool) -> [String] {
        services.sorted { $0.key < $1.key }.compactMap { key, options in
            let parts = key.split(separator: "/")
            guard parts.count == 5, parts.prefix(3) == ["Setup:", "Network", "Service"],
                  ["IPSec", "PPP", "VPN"].contains(parts[4]),
                  let endpoint = options[parts[4] == "PPP" ? "CommRemoteAddress" : "RemoteAddress"] as? String,
                  accepts(endpoint), active(String(parts[3])) else { return nil }
            return endpoint
        }
    }

    private static func sleepPeers(_ lookups: [String]) -> [String] {
        guard let probe = lookups.first(where: { !$0.contains(":") }),
              let route = try? runSync("/sbin/route", ["-n", "get", probe], timeout: 3),
              isTunnelInterface(routeInterface(route)) else { return [] }
        let netstat = ["inet", "inet6"].compactMap { try? runSync("/usr/sbin/netstat", ["-anl", "-f", $0], timeout: 3) }.joined(separator: "\n")
        return directPeers(netstat, local: Set(physicalAddresses())).filter { !lookups.contains($0) }
    }
}

/// The `dns:` arguments for a hold, from `scutil --dns`: the default resolvers, but not a proxy on this
/// Mac or an address the helper refuses. A link-local one ("fe80::1%en0") is on the local network, which passes anyway.
func dnsHoldAddresses(_ scutil: String) -> [String] {
    let resolvers = parseResolvers(scutil).first { $0.scopedDomain == nil }?.nameservers ?? []
    return resolvers.filter { KillSwitch.accepts($0) && !isLoopbackAddress($0) }.prefix(4).map { "dns:\($0)" }
}

/// The public peers this Mac reaches from a physical interface's own address, from `netstat -anl`.
/// While a tunnel carries the connection, that's the VPN's server, plus whatever bypasses the VPN anyway.
// ponytail: a VPN on an unconnected socket (wireguard-go) shows no peer here, so a hold can't let it reconnect.
func directPeers(_ netstat: String, local: Set<String>) -> [String] {
    // "192.0.2.1.443" → "192.0.2.1"; "*.*" and "*.5353" have no address.
    func address(_ field: Substring) -> String? {
        guard !field.hasPrefix("*"), let dot = field.lastIndex(of: ".") else { return nil }
        return String(field[..<dot])
    }
    var peers: [String] = []
    for line in netstat.split(separator: "\n") {
        let fields = line.split(separator: " ")
        guard fields.count >= 5, fields[0].hasPrefix("tcp") || fields[0].hasPrefix("udp"),
              let mine = address(fields[3]), local.contains(mine),
              let peer = address(fields[4]), KillSwitch.accepts(peer), !isPrivateAddress(peer), !peers.contains(peer) else { continue }
        peers.append(peer)
    }
    return peers
}

/// Numeric addresses of every interface that isn't loopback or a tunnel.
private func physicalAddresses() -> [String] {
    var addresses: [String] = []
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    for ifa in sequence(first: head, next: { $0?.pointee.ifa_next }) {
        guard let ifa, let addr = ifa.pointee.ifa_addr, Int32(ifa.pointee.ifa_flags) & IFF_LOOPBACK == 0,
              !isTunnelInterface(String(cString: ifa.pointee.ifa_name)), let text = numericHost(addr) else { continue }
        addresses.append(text)
    }
    return addresses
}

private func resolveAddresses(_ host: String) -> [String] {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var head: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &head) == 0 else { return [] }
    defer { freeaddrinfo(head) }
    var addresses: [String] = []
    for ai in sequence(first: head, next: { $0?.pointee.ai_next }) {
        if let addr = ai?.pointee.ai_addr, let text = numericHost(addr), !addresses.contains(text) { addresses.append(text) }
    }
    return addresses
}

private func numericHost(_ addr: UnsafePointer<sockaddr>) -> String? {
    guard [AF_INET, AF_INET6].contains(Int32(addr.pointee.sa_family)) else { return nil }
    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return nil }
    return String(cString: host)
}

@MainActor final class FirewallControl {
    var waiters: [CheckedContinuation<Void, Never>] = []
    var cleanupPending = false
    var retryCleanupAt: ContinuousClock.Instant?
    var sleepPending = false
    var quitting = false
}

extension Monitor {
    // Transfer ownership directly to the next waiter. Address discovery never holds the queue.
    private func beginFirewallChange() async {
        if killInFlight {
            await withCheckedContinuation { firewallControl.waiters.append($0) }
        } else {
            killInFlight = true
        }
    }

    private func endFirewallChange() {
        killInFlight = false
        if firewallControl.sleepPending {
            firewallControl.sleepPending = false
            holdForSleep()
        }
        if !firewallControl.waiters.isEmpty {
            killInFlight = true
            firewallControl.waiters.removeFirst().resume()
        }
    }

    func prepareFirewallForQuit() async {
        firewallControl.quitting = true
        verificationTask?.cancel()
        await beginFirewallChange()
        endFirewallChange()
    }

    private var protectionAction: ProtectionAction {
        ProtectionState.action(settings: settings, geo: geo, site: site, kill: kill, paused: pausedUntil != nil)
    }

    /// The website that asks for a stop where you are: the one in front, or the one it was stopped for, by its rule as it
    /// is now. As soon as you open Whereabouts, no website is in front.
    var stopSite: SiteWatchStatus? {
        let host = kill.site?.host
        var stopped = kill.site
        stopped?.rule = host.flatMap { matchRule($0, settings.siteRules) }
        return [site, stopped].compactMap { $0 }.first { ProtectionState.asksToStop($0, settings: settings, geo: known) }
    }

    func reconcileProtection() async {
        guard !Demo.enabled else { return }
        while !firewallControl.quitting {
            await beginFirewallChange()
            if firewallControl.quitting { endFirewallChange(); return }
            let generation = pathChanges
            let action = protectionAction
            switch action {
            case .none: await retryFirewallCleanup()
            case .block(let reason):
                let site = geo.isSlip ? nil : stopSite ?? kill.site // a stop that's tried again is still for the same one
                await activateKillSwitch(reason)
                kill.site = site
            case .releaseHold:
                if await releaseFirewall() { recordProtection("Firewall", "Verification hold released.") }
            case .verify: break
            }
            endFirewallChange()
            if action == .verify { await engageVerificationHold() }
            // A route change during release invalidates the permission that started it.
            if generation == pathChanges { return }
        }
    }

    func holdForInconclusiveCheck() async {
        guard settings.killSwitch, settings.strictProtection, !kill.suppressed, pausedUntil == nil else { return }
        if geo.kind == .safe {
            geo = GeoStatus(checkedAt: Date())
            publishStatus(geo)
        }
        await reconcileProtection()
    }

    func reconcileStrictSetting() async {
        if !settings.strictProtection { verificationTask?.cancel() }
        await reconcileProtection()
    }

    private func engageVerificationHold() async {
        if let task = verificationTask { await task.value; return }
        guard protectionAction == .verify, !firewallControl.quitting else { return }
        if kill.verifying && !kill.degraded && verificationGeneration == pathChanges { return }
        let generation = pathChanges
        let task = Task { await configureVerificationHold(generation) }
        verificationTask = task
        await task.value
        verificationTask = nil
    }

    private func configureVerificationHold(_ generation: Int) async {
        for bootstrap: Bool? in [nil, true, false] {
            guard generation == pathChanges, !Task.isCancelled else { return }
            let addresses: [String]
            if let bootstrap { addresses = await verificationAddresses(bootstrap) }
            else { addresses = [] }

            await beginFirewallChange()
            defer { endFirewallChange() }
            guard generation == pathChanges, protectionAction == .verify, !firewallControl.quitting, !Task.isCancelled else { return }
            do {
                try await verificationFirewall(addresses)
                if bootstrap == nil {
                    setFirewallActive(reason: "Strict protection is waiting for an allowed location check.", held: true, verifying: true)
                    recordProtection("Firewall", "Restricted internet while verifying the connection.")
                } else if bootstrap == false {
                    verificationGeneration = generation
                    if !testing { verifyBlocked(killActivation) }
                }
            } catch {
                if (error as? ShellError)?.status == 6 {
                    setFirewallActive(reason: "Strict protection", held: true, verifying: true)
                    markFirewallDegraded("Connections that were already open could not be closed.")
                }
                guard settings.killSwitch, settings.strictProtection, !kill.suppressed, !Task.isCancelled else { return }
                await activateKillSwitch("Strict protection could not set up verification rules.")
                if kill.active && !kill.held && !kill.degraded {
                    kill.error = "Strict mode could not be set up. Go online anyway, then set it up again under Settings › Your Rule."
                    recordProtection("Firewall error", kill.error ?? "Verification setup failed.")
                }
                return
            }
        }
    }

    /// An unanswered check cannot end the recovery window.
    func reportTriggerState(_ source: String, _ state: TriggerState) {
        triggerStates[source] = state
        guard kill.suppressed, !triggerStates.isEmpty, triggerStates.values.allSatisfy({ $0 == .clear }) else { return }
        kill.reblockAt = nil
        log.info("Kill switch re-armed after all checks cleared")
    }

    func rearmKillSwitch() {
        kill.reblockAt = nil
        reblockTask?.cancel()
        recordProtection("Firewall", "Protection re-armed.")
        if !testing { Task { await checkAll(); await reconcileProtection() } }
    }

    /// Seconds a manual unblock gives the VPN to reconnect before the kill switch blocks again.
    static let reblockDelay: Double = 120

    /// The end of the unblock window: the kill switch arms again, and blocks at once
    /// if the location still isn't allowed.
    func reblockIfStillWrong() async {
        guard kill.suppressed else { return } // re-armed meanwhile
        // A fresh answer, taken while still standing down so this check can't fire twice.
        let window = kill.reblockAt
        _ = await checkGeo()
        guard kill.reblockAt == window else { return }
        kill.reblockAt = nil
        siteAlertKey = nil
        await reconcileProtection()
        if !kill.active, !toldUnsure { treatViolationAsNew() }
    }

    /// Why your internet would stop as soon as `next` counts, if it doesn't with your settings so far. nil if it wouldn't.
    func stopsInternet(_ next: AppSettings) -> String? {
        guard !kill.active || kill.held, !kill.suppressed, pausedUntil == nil else { return nil }
        let now = known, rules = effective(next, at: now), new = now.location.map { evaluateLocation($0, rules) }
        let same = new?.reason == now.location.flatMap { evaluateLocation($0, effective(settings, at: now)).reason }
        // A second lookup that doesn't agree keeps a stop away, but only one for the same reason. Strict mode doesn't wait
        // for one, and stops for less, also after a check without an answer.
        func stops(_ s: AppSettings, _ kind: GeoKind, unsure: Bool) -> Bool {
            s.killSwitch && (s.strictProtection ? kind == .violation || kind == .unknown : kind == .violation && !(s.confirmViolations && unsure))
        }
        guard stops(next, new?.kind ?? now.kind, unsure: now.confirmed == false && same),
              !stops(settings, now.kind, unsure: now.confirmed == false) else { return nil }
        guard let place = now.location, let new, new.kind == .violation else {
            return "Whereabouts couldn’t tell \(now.location == nil ? "where you appear" : "if this place is allowed"), and strict mode stops the internet until it can."
        }
        let not = "and \(now.kind == .violation && same ? "your" : "the new") rule doesn’t allow that."
        let why = switch new.reason {
        case .isp: "You’re connected through \(place.isp ?? "another provider"), \(not)"
        case .profile: "Your connection doesn’t fit the profile “\(rules.activeProfile?.name ?? "")”."
        default: "You \(now.confirmed == false ? "may appear" : "appear") in \(Countries.phrase(place.countryCode ?? "")), \(not)"
        }
        return "\(why) To stay online, first \(otherPlace)."
    }

    func setKillSwitch(_ on: Bool, anyway: Bool = false) async {
        guard !settingsNeedRecovery else { return }
        var next = settings
        next.killSwitch = on
        if !anyway, let why = stopsInternet(next) {
            asking = (why, { [weak self] in Task { await self?.setKillSwitch(on, anyway: true) } })
            return
        }
        if Demo.enabled { return update(anyway: true) { $0.killSwitch = on } }
        if !on { verificationTask?.cancel() }
        await beginFirewallChange()
        guard on != settings.killSwitch, !firewallControl.quitting else { endFirewallChange(); return }
        if on {
            if await installHelper() {
                update(anyway: true) { $0.killSwitch = true }
                await readFirewallStatus()
                rearmKillSwitch()
            }
        } else {
            do {
                try await asRoot(KillSwitch.teardownScript, "Whereabouts needs your admin password to remove the part that stops the internet.")
                update { $0.killSwitch = false }
                reblockTask?.cancel()
                setFirewallInactive()
                kill = KillSwitchStatus()
            } catch {
                await readFirewallStatus()
                kill.error = "Stopping the internet couldn’t be turned off. Try again in Settings."
                log.error("Kill switch teardown failed: \(error.localizedDescription)")
            }
        }
        endFirewallChange()
        await reconcileProtection()
    }

    @discardableResult
    func installKillSwitchHelper() async -> Bool {
        guard !settingsNeedRecovery, !Demo.enabled else { return false }
        await beginFirewallChange()
        defer { endFirewallChange() }
        guard !firewallControl.quitting else { return false }
        return await installHelper()
    }

    private func installHelper() async -> Bool {
        guard let user = Privileged.sudoUser() else {
            kill.error = "The internet stop can’t be set up: your Mac account’s name has a character it can’t work with."
            return false
        }
        do {
            try await asRoot(KillSwitch.setupScript(user: user), "Whereabouts needs your admin password once, so it can stop the internet when you slip. It won't ask again.")
            guard KillSwitch.installedVersion() == KillSwitch.helperVersion else {
                kill.error = "The internet stop was set up, but that couldn’t be confirmed. Try again in Settings."
                return false
            }
            kill.needsSetup = false
            kill.error = nil
            return true
        } catch {
            if !Privileged.isUserCanceled(error) { log.error("Kill switch setup failed: \(error.localizedDescription)") }
            kill.error = "Setting up the internet stop was canceled or failed. Try again in Settings."
            return false
        }
    }

    func refreshKillSwitchState() async {
        await beginFirewallChange()
        defer { endFirewallChange() }
        let version = KillSwitch.installedVersion()
        kill.needsSetup = settings.killSwitch && version != KillSwitch.helperVersion
        if version != nil { await readFirewallStatus() }
    }

    private func readFirewallStatus() async {
        guard let state = try? await firewall("status").trimmingCharacters(in: .whitespacesAndNewlines),
              ["active", "held", "verifying", "degraded", "inactive", "cleanup"].contains(state) else {
            markFirewallDegraded("Could not check if the internet is stopped. Set it up again under Settings › Your Rule.")
            return
        }
        if state == "inactive" || state == "cleanup" {
            setFirewallInactive(cleanupPending: state == "cleanup")
        } else if state == "degraded" {
            kill.active = true
            markFirewallDegraded("The internet should be stopped, but that could not be confirmed.")
        } else {
            setFirewallActive(reason: kill.reason ?? "Still stopped from the last time Whereabouts was open.",
                              held: state != "active", verifying: state == "verifying")
            if !testing && state != "held" { verifyBlocked(killActivation) }
        }
    }

    private func setFirewallActive(reason: String, held: Bool = false, verifying: Bool = false) {
        kill.active = true
        kill.held = held
        kill.verifying = verifying
        kill.degraded = false
        kill.reason = reason
        kill.error = nil
        firewallControl.cleanupPending = false
        verificationGeneration = nil
        killActivation += 1
    }

    private func setFirewallInactive(cleanupPending: Bool = false) {
        kill.active = false
        kill.held = false
        kill.verifying = false
        kill.degraded = false
        kill.reason = nil
        kill.site = nil
        kill.error = cleanupPending ? "You’re online. Whereabouts still has to clean up after the last stop and tries that again by itself." : nil
        firewallControl.cleanupPending = cleanupPending
        firewallControl.retryCleanupAt = nil
        verificationGeneration = nil
        killActivation += 1
    }

    private func markFirewallDegraded(_ message: String) {
        kill.degraded = true
        kill.error = message
        verificationGeneration = nil
        recordProtection("Firewall error", message)
        tellUnsureStop()
    }

    /// A stop can fail long after a message counted on it: a second lookup agreed, the two minutes are over,
    /// or something turns out to get through.
    private func tellUnsureStop() {
        guard settings.killSwitch, !kill.suppressed, !toldUnsure else { return }
        if geo.isSlip { notify(slipTitle(geo.location, sure: true), Self.unsureStop, sound: true, topic: "geo") }
        else if let stopSite { notify(siteWords(stopSite).title, Self.unsureStop, sound: true, topic: "site") }
    }

    private func activateKillSwitch(_ reason: String) async {
        do {
            _ = try await firewall("engage")
            setFirewallActive(reason: reason)
            log.warning("Kill switch engaged: \(reason)")
            recordProtection("Firewall", "Blocked traffic: \(reason)")
            if !testing { verifyBlocked(killActivation) }
        } catch {
            if (error as? ShellError)?.status == 6 {
                setFirewallActive(reason: reason)
                markFirewallDegraded("Connections that were already open could not be closed. Whereabouts tries again.")
                return
            }
            if !testing { await readFirewallStatus() }
            markFirewallDegraded("\(error)".contains("no com.apple anchor point")
                ? "Could not stop the internet. A line that macOS puts in /etc/pf.conf is missing: anchor \"com.apple/*\""
                : "Could not stop the internet. Set it up again under Settings › Your Rule before you rely on it.")
            log.error("Kill switch engage failed: \(error.localizedDescription)")
        }
    }

    private func verifyBlocked(_ generation: Int) {
        Task {
            let leaking = await anyReachable()
            guard generation == killActivation, kill.active else { return }
            if leaking {
                markFirewallDegraded("Something still gets through to the internet. Whereabouts tries to stop it again.")
            }
        }
    }

    private func releaseFirewall() async -> Bool {
        do {
            _ = try await firewall("release")
            setFirewallInactive()
            return true
        } catch {
            // Helper versions 6 and later return 4 only after verifying an empty anchor.
            if (error as? ShellError)?.status == 4 && (testing || (KillSwitch.installedVersion() ?? 0) >= 6) {
                setFirewallInactive(cleanupPending: true)
            } else {
                await readFirewallStatus()
            }
            if !kill.active && !kill.degraded {
                recordProtection("Firewall error", kill.error ?? "The firewall was released with a helper error.")
                return true
            }
            kill.error = "Could not confirm that you’re back online. Try again, or see “If you’re ever stuck offline” under Settings › Advanced."
            return false
        }
    }

    private func retryFirewallCleanup() async {
        guard firewallControl.cleanupPending, !kill.active,
              firewallControl.retryCleanupAt.map({ $0 <= .now }) ?? true else { return }
        do {
            _ = try await firewall("cleanup")
            setFirewallInactive()
            recordProtection("Firewall", "Released remaining firewall references.")
        } catch {
            firewallControl.retryCleanupAt = .now.advanced(by: .seconds(30))
            kill.error = "Cleaning up after the last stop didn’t work yet. Setting it up again under Settings › Your Rule usually helps."
        }
    }

    func restoreConnection() async {
        if Demo.enabled { kill.active = false; kill.reblockAt = Date().addingTimeInterval(Self.reblockDelay); return }
        verificationTask?.cancel()
        await beginFirewallChange()
        defer { endFirewallChange() }
        guard !firewallControl.quitting, kill.active else { return }
        reblockTask?.cancel()
        guard await releaseFirewall() else { kill.reblockAt = nil; return }
        toldUnsure = false
        triggerStates["geo"] = .unknown
        kill.reblockAt = Date().addingTimeInterval(Self.reblockDelay)
        reblockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.reblockDelay))
            if !Task.isCancelled { await self?.reblockIfStillWrong() }
        }
        recordProtection("Firewall", "Manually unblocked for two minutes.")
    }

    /// New rules can end what a stop was for. Nothing got out since, so you're still in the same place, and the check
    /// after this makes sure.
    func endStop() async {
        /// What your rules ask for there, as if nothing was stopped yet.
        func asked() -> ProtectionAction {
            ProtectionState.action(settings: settings, geo: known, site: stopSite ?? SiteWatchStatus(), kill: KillSwitchStatus(), paused: pausedUntil != nil)
        }
        let path = pathChanges
        await beginFirewallChange()
        defer { endFirewallChange() }
        let site = kill.site
        guard path == pathChanges, kill.active, !kill.held, !firewallControl.quitting,
              known.location != nil, asked() == .none, await releaseFirewall() else { return }
        kill.site = site
        // The next change can already ask for it again.
        if case .block(let reason) = asked() {
            let site = known.isSlip ? nil : stopSite
            await activateKillSwitch(reason)
            kill.site = site
        } else {
            kill.site = nil
            recordProtection("Firewall", "The new rules don’t ask for a stop here.")
        }
    }

    /// Going to sleep: block until the first check after waking finds the location allowed, so
    /// nothing reconnects over a bare connection before the VPN does. The VPN and the app's own
    /// lookups still get through. Synchronous: macOS waits for this notification's observers.
    func holdForSleep() {
        guard settings.killSwitch, settings.holdOnWake || settings.strictProtection, !kill.suppressed, pausedUntil == nil,
              !firewallControl.quitting, !Demo.enabled, testing || (KillSwitch.installedVersion() ?? 0) >= 5 else { return }
        if killInFlight {
            firewallControl.sleepPending = true
            markChecking("Mac is going to sleep during a firewall change.")
            return
        }
        guard !kill.active else { return }
        let addresses = preparedHoldAddresses
        do {
            if settings.strictProtection { try strictSleepFirewall(addresses) }
            else { try holdFirewall(addresses) }
            setFirewallActive(reason: "Network held until an allowed check after wake.", held: true, verifying: settings.strictProtection)
            recordProtection("Firewall", "Held the network for sleep.")
        } catch {
            if (error as? ShellError)?.status == 6 {
                setFirewallActive(reason: "Sleep hold", held: true, verifying: settings.strictProtection)
            }
            markFirewallDegraded("Could not confirm that the internet is held while your Mac sleeps. Set it up again under Settings › Your Rule.")
            log.error("Sleep hold failed: \(error.localizedDescription)")
        }
        markChecking("Mac is going to sleep.")
    }

    /// On quit — synchronous so the app can't exit first. A crash still fails closed.
    func releaseKillSwitchOnQuit() {
        // A demo's "engaged" switch is made up; releasing would touch the real firewall.
        guard kill.active || firewallControl.cleanupPending, !Demo.enabled, !testing else { return }
        let command = kill.active ? "release" : "cleanup"
        do { _ = try runSync("/usr/bin/sudo", ["-n", KillSwitch.helperPath, command], timeout: 3) }
        catch { log.error("Failed to lift the kill switch on quit: \(error.localizedDescription)") }
    }
}

// MARK: - Bringing the VPN back

/// The VPN that was up when your location was last allowed, remembered so it can be started once it drops.
struct UsualVPN: Equatable {
    static let key = "usualVPN"
    var name: String?
    /// It's off now, and macOS can start it.
    var canStart = false
    var starting = false
    var error: String?
}

extension KillSwitch {
    /// The server in `scutil --nc show`: "vpn.example.com:51820" → "vpn.example.com". nil for "Multiple endpoints".
    static func server(in config: String) -> String? {
        guard let match = config.firstMatch(of: /RemoteAddress : (\S+)\s*(\n|$)/) else { return nil }
        let value = String(match.1)
        if isIPAddress(value) { return value }
        if value.hasPrefix("[") { return String(value.dropFirst().prefix { $0 != "]" }) }
        return value.wholeMatch(of: /([A-Za-z0-9.-]+)(:\d+)?/).map { String($0.1) }
    }

    /// The addresses of a VPN's server. Most apps save it by name.
    static func serverAddresses(_ service: String) async -> [String] {
        guard let config = try? await run("/usr/sbin/scutil", ["--nc", "show", service], timeout: 5), let host = server(in: config) else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: resolveAddresses(host).filter(accepts)) }
        }
    }
}

extension Monitor {
    /// After each check: which VPN is the usual one, and whether macOS can start it now that it's gone.
    func rememberVPN(_ status: GeoStatus) async {
        if status.kind == .safe {
            let next = UsualVPN(name: status.vpnName.flatMap { isTunnelInterface($0) ? nil : $0 })
            guard vpn != next, !vpn.starting else { return }
            vpn = next
            if !testing { UserDefaults.standard.set(settings.privacyMode ? nil : next.name, forKey: UsualVPN.key) }
        } else if status.kind == .violation, !vpn.starting {
            // Strict protection keeps its own block, which lets a VPN back in only by a server address macOS knows.
            guard let name = vpn.name, status.vpnName == nil, !settings.strictProtection else { vpn.canStart = false; return }
            let list = (try? await vpnControl(["list"])) ?? ""
            vpn.canStart = list.split(separator: "\n").contains { $0.contains("\"\(name)\"") && !$0.contains("(Connected)") }
        }
    }

    /// Starts the usual VPN. A block stays up meanwhile, loosened to the one used for sleep: it lets VPN tunnels,
    /// name lookups, this VPN's server and the app's own checks through.
    func reconnectVPN() async {
        guard let name = vpn.name, vpn.canStart, !vpn.starting, !Demo.enabled else { return }
        vpn.starting = true
        vpn.error = nil
        recordProtection("Connection", "Reconnecting \(name).")
        let before = (geo, geoBefore), last = known, reason = kill.reason, stopped = kill.active
        // A location that isn't allowed would turn the looser block straight back into the full one.
        if stopped {
            markChecking("Waiting for \(name).")
            geoBefore = last // your rules can change while it waits
        }
        let path = pathChanges
        var connected = false
        do {
            if stopped {
                try await loosenBlock(await verificationAddresses(true))
                let server = await vpnServer(name)
                try await loosenBlock(Array((server + (await verificationAddresses(false))).prefix(64)))
            }
            _ = try await vpnControl(["start", name])
            for _ in 0..<20 where !connected {
                try await Task.sleep(for: testing ? .zero : .seconds(1))
                connected = try await vpnControl(["status", name]).hasPrefix("Connected")
            }
        } catch { log.error("Could not start \(name): \(error.localizedDescription)") }
        vpn.starting = false
        if connected {
            vpn.canStart = false
            if !testing { recheckConnectivity() }
            return
        }
        vpn.error = "\(name) didn’t come back. Open it and connect there\(kill.active ? ", or go online for 2 minutes to give it time" : "")."
        recordProtection("Connection", "\(name) did not reconnect.")
        guard stopped else { return }
        await beginFirewallChange()
        if kill.active, !firewallControl.quitting { await activateKillSwitch(reason ?? before.0.message) }
        endFirewallChange()
        // Nothing got out meanwhile, so the last answer still stands.
        if kill.active, pathChanges == path {
            (geo, geoBefore) = before
            publishStatus(geo)
        } else {
            // They did, or the network did.
            await endStop()
            await checkGeo()
        }
    }

    private func loosenBlock(_ addresses: [String]) async throws {
        await beginFirewallChange()
        defer { endFirewallChange() }
        // Unblocked by hand meanwhile: leave it that way.
        guard kill.active, !firewallControl.quitting else { return }
        try holdFirewall(addresses)
        setFirewallActive(reason: kill.reason ?? "Waiting for the VPN.", held: true)
    }

    /// Ends the two minutes early. If the last check already found the location isn't allowed, this doesn't wait for another.
    func stopInternetNow() async {
        if Demo.enabled { kill.reblockAt = nil; kill.active = geo.kind == .violation; return }
        rearmKillSwitch()
        await reconcileProtection()
    }
}
