import AppFilterPolicy
import Foundation
import Network

extension Monitor {
    // MARK: Loops

    func loop(every seconds: Double, delay: Double = 0, _ body: @escaping (Monitor) async -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            while !Task.isCancelled {
                guard let self else { return }
                await body(self)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    private var intervalSeconds: Double {
        let configured = Double(settings.intervalMs) / 1000
        return sensitiveApps.enabled && sensitiveApps.requirePreflight ? min(60, configured) : configured
    }

    func preflightPolicyChanged() {
        guard !testing, !Demo.enabled, checkTask != nil else { return }
        startChecks()
    }

    func startLeakSchedule() {
        leakSchedule?.cancel()
        leakSchedule = nil
        guard needsLeakEvidence else {
            Task { await checkLeaks() }
            return
        }
        leakSchedule = Task { [weak self] in
            var deadline = ContinuousClock.now
            while !Task.isCancelled {
                guard let self else { return }
                // Restarting the timer must not cancel an in-flight probe or strand its waiters.
                Task {
                    if !self.leakInFlight && !self.sensitiveApps.preflighting && !self.isCheckingAll && self.geo.kind != .checking {
                        await self.checkLeaks()
                    }
                }
                deadline += .seconds(60)
                if deadline <= .now { deadline = .now + .seconds(60) }
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
            }
        }
    }

    func freshDiagnostics() async -> Bool {
        let generation = pathChanges
        let previous = geo.checkedAt
        let status = await checkGeo()
        guard generation == pathChanges, !Task.isCancelled, status.checkedAt != previous, status.location != nil else { return false }
        let start = ContinuousClock.now
        if leakInFlight {
            leakRecheckQueued = true
            await withCheckedContinuation { leakWaiters.append($0) }
        } else {
            await checkLeaks()
        }
        return generation == pathChanges && !Task.isCancelled && geo.location == status.location
            && (leakCheckedAt.map { $0 >= start } ?? false)
    }

    func startChecks() {
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let start = ContinuousClock.now
                await runChecks()
                let elapsed = start.duration(to: .now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                do { try await Task.sleep(for: .seconds(max(1, nextCheckDelay(interval: intervalSeconds, elapsed: seconds)))) }
                catch { return }
            }
        }
    }

    private func runChecks() async {
        refreshComputerName()
        pruneActivity()
        // The leak checks compare against the IPv4 exit, so refresh that first.
        _ = await checkGeo()
        prepareSleepHold()
        guard !Task.isCancelled else { return }
        if leakSchedule == nil && needsLeakEvidence { startLeakSchedule() }
        guard diagnosticsTask == nil else { return }
        diagnosticsTask = Task {
            defer { diagnosticsTask = nil }
            await checkReach()
        }
    }

    func checkAll() async {
        if Demo.enabled { return geo.checkedAt = Date() }
        let generation = pathChanges
        isCheckingAll = true
        defer { isCheckingAll = false }
        // The leak checks compare against the IPv4 exit, so refresh that first.
        _ = await checkGeo()
        guard generation == pathChanges, !Task.isCancelled else { return }
        async let r: Void = checkReach()
        async let s: Void = checkSite()
        async let l: Void = checkLeaks()
        _ = await (r, s, l)
    }

    var pathSupportsIPv6: Bool? {
        guard let path = pathMonitor?.currentPath, path.status == .satisfied else { return nil }
        return path.supportsIPv6 && canRouteIPv6()
    }

    func startNetworkWatch() {
        configurationWatch = NetworkConfigurationWatch { [weak self] in self?.networkChanged() }
        if configurationWatch == nil { log.warning("Network configuration notifications unavailable") }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            // Wi-Fi link quality is part of the path too, so it going good → moderate → good fires
            // updates on an unchanged route. Only these fields say where traffic goes.
            let route = AppFilter.route(path)
            Task { @MainActor in
                guard let self else { return }
                self.pathSatisfied = satisfied
                guard route != self.pathRoute else { return }
                defer { self.pathRoute = route }
                guard self.pathRoute != nil else { return }
                self.networkChanged()
            }
        }
        monitor.start(queue: DispatchQueue(label: "path-monitor"))
        pathMonitor = monitor
    }

    /// Revoke the old result immediately. Let VPN, route and DNS notifications settle before probing.
    func networkChanged() {
        markChecking()
        netDebounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.recheckConnectivity()
        }
    }

    /// The last answer may belong to the old route: status.json says "checking" until the
    /// re-check lands, so no reader acts on a stale "safe" after the VPN drops.
    func markChecking(_ reason: String = "Network route changed.") {
        netDebounce?.cancel()
        wakeTask?.cancel()
        sensitiveApps.approval(nil, interval: settings.intervalMs)
        pathChanges += 1
        protection.invalidate()
        vpnLookup = nil
        geo = GeoStatus(checkedAt: Date())
        geoBefore = nil
        // A provider timeout on the previous route must not hold up the new one.
        geoInFlight = false
        geoWaiters.forEach { $0.resume(returning: geo) }
        geoWaiters = []
        leakInFlight = false
        leakRecheckQueued = false
        leakWaiters.forEach { $0.resume() }
        leakWaiters = []
        site = settings.browserWatch ? SiteWatchStatus(state: .noLocation, message: "Waiting for your location…") : SiteWatchStatus()
        automaticProfileID = nil
        leak = LeakStatus()
        leakCheckedAt = nil
        refreshProtectedLaunches()
        preparedHoldAddresses = []
        publishStatus(geo)
        recordProtection("Connection", reason)
        if !testing {
            AlibiHost.publish(nil)
            prepareSleepHold()
            if settings.strictProtection { Task { await reconcileProtection() } }
        }
    }

    func prepareSleepHold() {
        guard !testing, !Demo.enabled, settings.killSwitch, settings.holdOnWake || settings.strictProtection, !kill.active,
              holdPreparationTask == nil else { return }
        let generation = pathChanges
        let strict = settings.strictProtection, hosts = settings.lookupHosts
        holdPreparationTask = Task {
            let addresses = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async { continuation.resume(returning: KillSwitch.holdAddresses(strict: strict, hosts: hosts)) }
            }
            holdPreparationTask = nil
            if generation == pathChanges && strict == settings.strictProtection { preparedHoldAddresses = addresses }
            else { prepareSleepHold() }
        }
    }

    func publishStatus(_ status: GeoStatus) {
        if !testing && settings.sharesStatus { sharingError = StatusFile.publish(status) }
    }

    /// After wake or a network change the link takes a moment, so retry with backoff
    /// until a real answer arrives, then re-probe reachability and leaks — doing that
    /// mid-reconnect would raise false "host blocked" alerts.
    func recheckConnectivity() {
        wakeTask?.cancel()
        wakeTask = Task {
            for delay in [0.0, 2, 5, 10, 20] {
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                if Task.isCancelled { return }
                let status = await checkGeo()
                guard !Task.isCancelled else { return }
                if status.kind == .safe || status.kind == .violation {
                    async let reach: Void = checkReach()
                    if needsLeakEvidence && !kill.active && leakCheckedAt == nil && !leakInFlight {
                        await checkLeaks()
                    }
                    await reach
                    return
                }
            }
        }
    }

    // MARK: Reachability

    func checkReach() async {
        // A block makes every host unreachable, which says nothing about them.
        guard !kill.active else { return }
        guard !reachInFlight else { reachQueued = true; return }
        reachInFlight = true
        let generation = pathChanges, activation = killActivation, probe = reachProbe
        defer {
            reachInFlight = false
            if reachQueued {
                reachQueued = false
                Task { await checkReach() }
            }
        }

        let hosts = settings.domains.compactMap(normalizeDomain)
        let previous = Dictionary(reach.map { ($0.host, $0) }, uniquingKeysWith: { a, _ in a })
        reach = hosts.map { previous[$0] ?? ReachResult(host: $0) }

        let results = await withTaskGroup(of: ReachResult.self) { group in
            for host in hosts {
                group.addTask {
                    for port: UInt16 in [443, 80] {
                        if let ms = await probe(host, port, 4) { return ReachResult(host: host, status: .reachable, latencyMs: ms) }
                    }
                    return ReachResult(host: host, status: .blocked)
                }
            }
            var collected: [String: ReachResult] = [:]
            for await result in group { collected[result.host] = result }
            return collected
        }
        guard generation == pathChanges, activation == killActivation, !kill.active, !Task.isCancelled else {
            reachQueued = !kill.active && !Task.isCancelled
            return
        }
        // Domains may have changed while probing; keep the current list's order.
        reach = settings.domains.compactMap(normalizeDomain).map { results[$0] ?? ReachResult(host: $0) }

        for result in reach {
            guard let prev = previous[result.host]?.status, prev != .checking, prev != result.status else { continue }
            if result.status == .blocked { notify("\(result.host) didn’t answer", "It may be down, or something on the way blocks it.", topic: "reach|\(result.host)") }
            if result.status == .reachable { notify("\(result.host) answers again", "Whereabouts could connect to it just now.", topic: "reach|\(result.host)") }
        }
        // A host added while this ran has no result yet: probe again (the task runs after `defer`
        // clears the flag), rather than leave it "checking" until the next interval.
        if reach.contains(where: { $0.status == .checking }) { reachQueued = true }
    }
}
