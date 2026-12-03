import AppFilterPolicy
import Foundation
import Network
import NetworkExtension

@objc(WAFilterDataProvider)
final class FilterDataProvider: NEFilterDataProvider, NSXPCListenerDelegate {
    private let lock = NSLock()
    private var apps: Set<String> = []
    private var owner: uid_t?
    private var lease = AppFilterLease()
    private var expiryTimer: DispatchSourceTimer?
    private var client: NSXPCConnection?
    private var listener: NSXPCListener?
    private var configurationWatch: NSKeyValueObservation?
    private var pathMonitor: NWPathMonitor?
    private var route: String?
    private let identities = AppFilterIdentity()
    private var tracked: [UUID: (flow: NEFilterSocketFlow, ids: Set<String>)] = [:]

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        guard let team = AppFilter.signingTeam else {
            completionHandler(CocoaError(.fileReadCorruptFile))
            return
        }
        guard filterConfiguration.vendorConfiguration?["owner"] is UInt32,
              filterConfiguration.vendorConfiguration?["apps"] is [String] else {
            completionHandler(CocoaError(.fileReadCorruptFile))
            return
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .global(qos: .userInitiated))
        timer.setEventHandler { [weak self] in self?.cutBlockedSockets() }
        timer.activate()
        lock.withLock { expiryTimer = timer }
        configurationWatch = observe(\.filterConfiguration, options: [.initial, .new]) { [weak self] provider, _ in
            guard let self else { return }
            let config = provider.filterConfiguration.vendorConfiguration
            lock.withLock {
                self.lease.revoke()
                if let uid = config?["owner"] as? UInt32, let ids = config?["apps"] as? [String] {
                    self.owner = uid
                    self.apps = Set(ids)
                }
            }
            cutBlockedSockets()
        }
        let listener = NSXPCListener(machServiceName: AppFilter.service(team: team))
        listener.setConnectionCodeSigningRequirement(AppFilter.requirement(for: AppFilter.hostID, team: team))
        listener.delegate = self
        self.listener = listener
        listener.resume()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let current = AppFilter.route(path)
            lock.withLock {
                if self.route != nil, self.route != current { self.lease.invalidate() }
                self.route = current
            }
            cutBlockedSockets()
        }
        pathMonitor = monitor
        monitor.start(queue: DispatchQueue(label: "Whereabouts.filter.path"))
        apply(NEFilterSettings(rules: [], defaultAction: .filterData), completionHandler: completionHandler)
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        configurationWatch = nil
        pathMonitor?.cancel()
        listener?.invalidate()
        lock.withLock {
            expiryTimer?.cancel()
            expiryTimer = nil
            client?.invalidate()
            client = nil
            lease.invalidate()
            tracked.removeAll()
        }
        completionHandler()
    }

    override func sleep(completionHandler: @escaping () -> Void) {
        lock.withLock { lease.invalidate() }
        cutBlockedSockets()
        completionHandler()
    }

    override func wake() { lock.withLock { lease.invalidate() } }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let user = connection.effectiveUserIdentifier
        return lock.withLock {
            guard user == owner else { return false }
            client?.invalidate()
            lease.revoke()
            let session = FilterSession(provider: self, connection: connection)
            connection.exportedInterface = NSXPCInterface(with: AppFilterSession.self)
            connection.exportedObject = session
            connection.invalidationHandler = { [weak self, weak connection] in
                guard let self else { return }
                lock.withLock {
                    if self.client === connection { self.client = nil; self.lease.revoke() }
                }
                cutBlockedSockets()
            }
            client = connection
            connection.resume()
            return true
        }
    }

    fileprivate func verify(_ connection: NSXPCConnection?, expected: [String], checkedUptime: UInt64, expiresUptime: UInt64) -> (Bool, Bool) {
        let result = lock.withLock {
            guard let connection, client === connection, connection.effectiveUserIdentifier == owner else { return (false, false) }
            guard Set(expected) == apps else { lease.revoke(); return (false, false) }
            lease.verify(checkedUptime: checkedUptime, expiresUptime: expiresUptime)
            if let deadline = lease.deadline { expiryTimer?.schedule(deadline: deadline) }
            return (true, lease.permits())
        }
        if !result.1 { cutBlockedSockets() }
        return result
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socket = flow as? NEFilterSocketFlow, let owner = lock.withLock({ self.owner }) else { return .allow() }
        var ids = identities.bundleIDs(for: socket.sourceAppAuditToken, owner: owner)
        if socket.sourceProcessAuditToken != socket.sourceAppAuditToken {
            ids.formUnion(identities.bundleIDs(for: socket.sourceProcessAuditToken, owner: owner))
        }
        return lock.withLock {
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

    private func cutBlockedSockets() {
        let blocked: [NEFilterSocketFlow] = lock.withLock {
            if let deadline = lease.deadline, DispatchTime.now() < deadline {
                expiryTimer?.schedule(deadline: deadline)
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
