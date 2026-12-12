import Foundation
@testable import WhereaboutsCore

@MainActor func firewallTests(_ check: (Bool, String) -> Void) async {
    var settings = AppSettings()
    settings.killSwitch = true
    settings.browserWatch = true
    let allowed = Location(ip: "192.0.2.1", countryCode: "XA", city: "Home")
    let wrong = Location(ip: "192.0.2.2", countryCode: "XB", city: "Away")
    let rule = SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "XA", country: "Home", city: "Home")],
                        killSwitch: true)
    let site = SiteWatchStatus(state: .mismatch, rule: rule, message: "site")
    let violation = GeoStatus(kind: .violation, location: wrong, message: "geo", confirmed: true)
    func action(_ geo: GeoStatus, _ site: SiteWatchStatus = SiteWatchStatus()) -> ProtectionAction {
        ProtectionState.action(settings: settings, geo: geo, site: site, kill: KillSwitchStatus(), paused: false)
    }
    check(action(violation) == .block("geo"), "a confirmed violation blocks")
    check(action(GeoStatus(kind: .violation, location: wrong, confirmed: false)) == .none, "a disputed violation waits")
    check(action(GeoStatus(kind: .unknown, location: wrong), site) == .block("site"),
          "missing ASN evidence does not mask a known website country mismatch")
    check(action(GeoStatus(kind: .unknown), site) == .none, "a stale site verdict without a location cannot block")
    check(action(GeoStatus(kind: .safe, location: allowed), site) == .none, "the current location overrides a stale site mismatch")
    check(!canEvaluateSite(Location(countryCode: "XA"), rule: rule), "a city rule waits when the required city is missing")

    let grace = Monitor(settings: settings, history: [], testing: true)
    grace.kill.reblockAt = Date()
    grace.triggerStates["site"] = .violating
    grace.site = site
    grace.lookup = { (allowed, .ipWho) }
    var commands: [String] = []
    grace.firewall = { commands.append($0); return "active" }
    await grace.reblockIfStillWrong()
    check(commands.isEmpty && !grace.kill.suppressed, "grace expiry also discards a stale site mismatch")

    let partial = Monitor(settings: settings, history: [], testing: true)
    partial.kill.active = true
    partial.firewall = { command in
        commands.append(command)
        if command == "release" { throw ShellError(status: 4, output: "token cleanup pending") }
        return "inactive"
    }
    await partial.restoreConnection()
    check(!partial.kill.active && partial.kill.suppressed && partial.kill.error != nil,
          "an empty anchor with pending reference cleanup is not reported as blocked")
    await partial.reconcileProtection()
    check(commands == ["release", "cleanup"] && partial.kill.error == nil, "cleanup retries without flushing rules again")
    partial.rearmKillSwitch()
    partial.geo = violation
    await partial.reconcileProtection()
    check(partial.kill.active && commands.last == "engage", "a later violation re-engages after a partial release")

    let uncertain = Monitor(settings: settings, history: [], testing: true)
    uncertain.kill.active = true
    uncertain.firewall = { command in
        if command == "status" { return "inactive" }
        throw ShellError(status: 3, output: "failed to read anchor after flush")
    }
    await uncertain.restoreConnection()
    check(!uncertain.kill.active && uncertain.kill.suppressed, "a successful status read resolves an ambiguous release")
    uncertain.reblockTask?.cancel()

    let degraded = Monitor(settings: settings, history: [], testing: true)
    degraded.geo = violation
    degraded.firewall = { _ in throw ShellError(status: 6, output: "state flush failed") }
    await degraded.reconcileProtection()
    check(degraded.kill.active && degraded.kill.degraded && degraded.kill.error != nil,
          "installed rules with a failed state flush remain recoverable and visibly unverified")
    degraded.firewall = { _ in "active" }
    await degraded.reconcileProtection()
    check(degraded.kill.active && !degraded.kill.degraded && degraded.kill.error == nil, "a degraded block is retried")

    settings.strictProtection = true
    let route = Monitor(settings: settings, history: [], testing: true)
    route.geo = GeoStatus(kind: .safe, location: allowed)
    route.kill = KillSwitchStatus(active: true, held: true, verifying: true)
    var release: CheckedContinuation<String, Never>?
    var order: [String] = []
    route.firewall = { command in
        order.append(command)
        return await withCheckedContinuation { release = $0 }
    }
    route.verificationAddresses = { _ in [] }
    route.verificationFirewall = { _ in order.append("verify") }
    let releasing = Task { await route.reconcileProtection() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while release == nil && .now < deadline { await Task.yield() }
    guard let release else {
        check(false, "allowed route must release its hold")
        return
    }
    route.markChecking()
    let overlapping = Task { await route.reconcileProtection() }
    while route.firewallControl.waiters.isEmpty && .now < deadline { await Task.yield() }
    check(!route.firewallControl.waiters.isEmpty && order == ["release"], "a route change waits for an in-flight release")
    release.resume(returning: "inactive")
    await releasing.value
    await overlapping.value
    check(order == ["release", "verify", "verify", "verify"] && route.kill.verifying && route.kill.active,
          "the latest route is restricted immediately after an in-flight release")

    let pending = Monitor(settings: settings, history: [], testing: true)
    pending.geo = GeoStatus(kind: .safe, location: allowed)
    pending.verificationAddresses = { _ in [] }
    pending.verificationFirewall = { _ in }
    await pending.holdForInconclusiveCheck()
    check(pending.kill.verifying && pending.geo.kind == .checking, "strict mode restricts a formerly safe route before confirmation")

    await firewallScriptTests(check)
}

@MainActor private func firewallScriptTests(_ check: (Bool, String) -> Void) async {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Whereabouts-helper-\(UUID().uuidString)")
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let helper = root.appendingPathComponent("helper")
        let stub = root.appendingPathComponent("pfctl")
        let token = root.appendingPathComponent("token")
        try "fixture\n".write(to: token, atomically: true, encoding: .utf8)
        let script = #"""
        #!/bin/bash
        case "$*" in
          '-s rules') echo 'anchor "com.apple/*"' ;;
          '-s info') echo 'Status: Enabled' ;;
          *'-f -') /bin/cat >/dev/null ;;
          '-F states') exit 1 ;;
          *'-s rules') echo 'block drop quick all' ;;
          *) exit 99 ;;
        esac
        """#
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let content = KillSwitch.helperScript
            .replacingOccurrences(of: "PFCTL=/sbin/pfctl", with: "PFCTL=\(Privileged.q(stub.path))")
            .replacingOccurrences(of: Privileged.q(KillSwitch.tokenFile), with: Privileged.q(token.path))
        guard !content.contains("/sbin/pfctl"), !content.contains(KillSwitch.tokenFile) else {
            check(false, "helper fixture must replace live commands and token path")
            return
        }
        try content.write(to: helper, atomically: true, encoding: .utf8)
        for (command, expected) in [("engage", Int32(6)), ("cleanup", Int32(3))] {
            do {
                _ = try await run("/bin/bash", [helper.path, command])
                check(false, "helper must fail on \(command) fixture")
            } catch let error as ShellError {
                check(error.status == expected, "helper reports failed state flush and refuses cleanup over active rules")
            }
        }
        let grant = root.appendingPathComponent("grant")
        try "old helper".write(to: helper, atomically: true, encoding: .utf8)
        try "old grant".write(to: grant, atomically: true, encoding: .utf8)
        let setup = Privileged.installScript(helperPath: helper.path, helper: "#!/bin/bash\nexit 0",
                                             sudoersPath: grant.path, grants: ["new grant"])
            .replacingOccurrences(of: Privileged.q(Privileged.appDir), with: Privileged.q(root.path))
            .replacingOccurrences(of: " = 0 ]", with: " = \(getuid()) ]")
            .replacingOccurrences(of: "/usr/sbin/chown root:wheel", with: "/usr/bin/true")
            .replacingOccurrences(of: "/usr/sbin/visudo -cf", with: "/usr/bin/true")
        guard !setup.contains("/Library/"), !setup.contains("/etc/"), !setup.contains("/usr/sbin/") else {
            check(false, "install fixture must use only scratch files and unprivileged commands")
            return
        }
        for operation in [#"/usr/bin/true "$SUDOERS_TMP""#, #"/bin/mv -f "$SUDOERS_TMP" "$SUDOERS""#] {
            let failing = setup.replacingOccurrences(of: operation, with: "/usr/bin/false")
            let result = try? await run("/bin/bash", ["-c", failing])
            let originalHelper = try String(contentsOf: helper, encoding: .utf8)
            let originalGrant = try String(contentsOf: grant, encoding: .utf8)
            check(result == nil && originalHelper == "old helper" && originalGrant == "old grant",
                  "failed grant validation or replacement preserves the previous installation")
        }
        _ = try await run("/bin/bash", ["-c", setup])
        let installed = try String(contentsOf: helper, encoding: .utf8)
        let installedGrant = try String(contentsOf: grant, encoding: .utf8)
        check(installed.hasPrefix("#!/bin/bash") && installedGrant == "new grant\n", "both staged files are installed on success")
    } catch { check(false, "firewall script fixtures failed: \(error)") }
}
