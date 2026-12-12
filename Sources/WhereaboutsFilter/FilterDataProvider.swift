import AppFilterPolicy
import Foundation
import Network
import NetworkExtension

@objc(WAFilterDataProvider)
final class FilterDataProvider: NEFilterDataProvider, NSXPCListenerDelegate, @unchecked Sendable {
    // NetworkExtension, XPC, KVO and timer callbacks share this lock. A stopped
    // instance must ignore late callbacks even if macOS starts it again.
    private let lock = NSLock()
    private var generation = 0
    private var apps: Set<String> = []
    private var owner: uid_t?
    private var configurationValid = false
    private var lease = AppFilterLease()
    private struct Resources {
        var expiryTimer: DispatchSourceTimer?
        var client: NSXPCConnection?
        var listener: NSXPCListener?
        var configurationWatch: NSKeyValueObservation?
        var pathMonitor: NWPathMonitor?

        func invalidate() {
            configurationWatch?.invalidate()
            pathMonitor?.cancel()
            listener?.invalidate()
            expiryTimer?.cancel()
            client?.invalidate()
        }
    }

    private var resources = Resources()
    private var route: String?
    private let identities = AppFilterIdentity()
    private var tracked: [UUID: (flow: NEFilterSocketFlow, ids: Set<String>)] = [:]

    override func startFilter(completionHandler: @escaping @Sendable (Error?) -> Void) {
        guard let team = AppFilter.signingTeam else {
            completionHandler(CocoaError(.fileReadCorruptFile))
            return
        }
        guard filterConfiguration.vendorConfiguration?["owner"] is UInt32,
              filterConfiguration.vendorConfiguration?["apps"] is [String] else {
            completionHandler(CocoaError(.fileReadCorruptFile))
            return
        }
        let currentGeneration: Int? = lock.withLock {
            guard resources.listener == nil else { return nil }
            generation += 1
            return generation
        }
        guard let currentGeneration else {
            completionHandler(CocoaError(.userCancelled))
            return
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
        timer.setEventHandler { [weak self] in self?.cutBlockedSockets(generation: currentGeneration) }
        timer.activate()
        let watch = observe(\.filterConfiguration, options: [.initial, .new]) { [weak self] provider, _ in
            guard let self else { return }
            lock.withLock {
                guard self.generation == currentGeneration else { return }
                let config = provider.filterConfiguration.vendorConfiguration
                self.lease.revoke()
                self.configurationValid = false
                if let uid = config?["owner"] as? UInt32, let ids = config?["apps"] as? [String] {
                    self.owner = uid
                    self.apps = Set(ids)
                    self.configurationValid = true
                }
            }
            cutBlockedSockets(generation: currentGeneration)
        }
        let listener = NSXPCListener(machServiceName: AppFilter.service(team: team))
        listener.setConnectionCodeSigningRequirement(AppFilter.requirement(for: AppFilter.hostID, team: team))
        listener.delegate = self
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let current = AppFilter.route(path)
            lock.withLock {
                guard self.generation == currentGeneration else { return }
                if self.route != nil, self.route != current { self.lease.invalidate() }
                self.route = current
            }
            cutBlockedSockets(generation: currentGeneration)
        }
        let started = lock.withLock {
            guard generation == currentGeneration else { return false }
            resources = Resources(expiryTimer: timer, listener: listener, configurationWatch: watch, pathMonitor: monitor)
            listener.resume()
            monitor.start(queue: DispatchQueue(label: "Whereabouts.filter.path"))
            return true
        }
        guard started else {
            timer.cancel()
            completionHandler(CocoaError(.userCancelled))
            return
        }
        apply(NEFilterSettings(rules: [], defaultAction: .filterData)) { [weak self] error in
            guard let self, lock.withLock({ self.generation == currentGeneration }) else {
                completionHandler(CocoaError(.userCancelled))
                return
            }
            if error != nil { stop(generation: currentGeneration) }
            completionHandler(error)
        }
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        stop()
        completionHandler()
    }

    private func stop(generation expected: Int? = nil) {
        let previous: Resources? = lock.withLock {
            guard expected == nil || generation == expected else { return nil }
            generation += 1
            let previous = resources
            resources = Resources()
            owner = nil
            configurationValid = false
            apps.removeAll()
            route = nil
            lease.invalidate()
            tracked.removeAll()
            return previous
        }
        previous?.invalidate()
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        lock.withLock { lease.invalidate() }
        cutBlockedSockets()
        completionHandler()
    }

    override func wake() {
        lock.withLock { lease.invalidate() }
        cutBlockedSockets()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let user = connection.effectiveUserIdentifier
        var previous: NSXPCConnection?
        let accepted = lock.withLock {
            guard listener === resources.listener, configurationValid, user == owner else { return false }
            previous = resources.client
            lease.revoke()
            let session = FilterSession(provider: self, connection: connection)
            connection.exportedInterface = NSXPCInterface(with: AppFilterSession.self)
            connection.exportedObject = session
            connection.invalidationHandler = { [weak self, weak connection] in
                guard let self else { return }
                let disconnected = lock.withLock {
                    guard let connection, self.resources.client === connection else { return false }
                    self.resources.client = nil
                    self.lease.revoke()
                    return true
                }
                if disconnected { cutBlockedSockets() }
            }
            resources.client = connection
            connection.resume()
            return true
        }
        if let previous {
            previous.invalidate()
            cutBlockedSockets()
        }
        return accepted
    }

    fileprivate func verify(_ connection: NSXPCConnection?, expected: [String], checkedUptime: UInt64, expiresUptime: UInt64) -> (Bool, Bool) {
        let result = lock.withLock {
            guard let connection, resources.client === connection, configurationValid,
                  connection.effectiveUserIdentifier == owner else { return (false, false) }
            guard Set(expected) == apps else { lease.revoke(); return (false, false) }
            lease.verify(checkedUptime: checkedUptime, expiresUptime: expiresUptime)
            if let deadline = lease.deadline { resources.expiryTimer?.schedule(deadline: deadline) }
            return (true, lease.permits())
        }
        if !result.1 { cutBlockedSockets() }
        return result
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socket = flow as? NEFilterSocketFlow else { return .allow() }
        let (currentGeneration, uid) = lock.withLock { (generation, owner) }
        guard let owner = uid else { return .allow() }
        var ids = identities.bundleIDs(for: socket.sourceAppAuditToken, owner: owner)
        if socket.sourceProcessAuditToken != socket.sourceAppAuditToken {
            ids.formUnion(identities.bundleIDs(for: socket.sourceProcessAuditToken, owner: owner))
        }
        return lock.withLock {
            guard generation == currentGeneration && self.owner == owner else { return .drop() }
            guard !apps.isDisjoint(with: ids) else { return .allow() }
            guard lease.permits() else { return .drop() }
            tracked[socket.identifier] = (socket, ids)
            let verdict = NEFilterNewFlowVerdict.filterDataVerdict(withFilterInbound: true, peekInboundBytes: 1,
                                                                   filterOutbound: true, peekOutboundBytes: 1)
            verdict.shouldReport = true
            return verdict
        }
    }

    private func dataVerdict(_ flow: NEFilterFlow, count: Int) -> NEFilterDataVerdict {
        lock.withLock {
            guard let socket = tracked[flow.identifier] else { return .drop() }
            guard !apps.isDisjoint(with: socket.ids) else { return .allow() }
            return lease.permits() ? NEFilterDataVerdict(passBytes: count, peekBytes: 1) : .drop()
        }
    }

    override func handle(_ report: NEFilterReport) {
        if report.event == .flowClosed, let id = report.flow?.identifier {
            lock.withLock { _ = tracked.removeValue(forKey: id) }
        }
    }

    private func cutBlockedSockets(generation expected: Int? = nil) {
        let blocked: [NEFilterSocketFlow] = lock.withLock {
            guard expected == nil || generation == expected else { return [] }
            if let deadline = lease.deadline, DispatchTime.now() < deadline {
                resources.expiryTimer?.schedule(deadline: deadline)
                return []
            }
            return tracked.values.filter { !apps.isDisjoint(with: $0.ids) }.map(\.flow)
        }
        for socket in blocked { update(socket, using: .drop(), for: .any) }
    }

    override func handleOutboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        dataVerdict(flow, count: readBytes.count)
    }

    override func handleInboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        dataVerdict(flow, count: readBytes.count)
    }

    override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict { .allow() }
    override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict { .allow() }
}

private final class FilterSession: NSObject, AppFilterSession {
    weak var provider: FilterDataProvider?
    weak var connection: NSXPCConnection?

    init(provider: FilterDataProvider, connection: NSXPCConnection) {
        self.provider = provider
        self.connection = connection
    }

    func verify(_ apps: [String], checkedUptime: UInt64, expiresUptime: UInt64, reply: @escaping (Bool, Bool) -> Void) {
        let result = provider?.verify(connection, expected: apps, checkedUptime: checkedUptime, expiresUptime: expiresUptime) ?? (false, false)
        reply(result.0, result.1)
    }
}
