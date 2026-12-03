import AppFilterPolicy
import AppKit
import Network
import NetworkExtension
import Observation
import SystemExtensions

func normalizedAppIP(_ input: String) -> String? {
    let ip = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if ip.isEmpty { return "" }
    var address = in_addr()
    guard !ip.utf8.contains(0), inet_pton(AF_INET, ip, &address) == 1 else { return nil }
    return ip
}

func permitsSensitiveApps(_ kind: GeoKind, location: Location?, settings: AppSettings) -> Bool {
    guard kind == .safe, let ip = location?.ip, let exit = IPv4Address(ip),
          settings.hasLocationRules || !settings.sensitiveAppIP.isEmpty else { return false }
    if !settings.sensitiveAppIP.isEmpty, IPv4Address(settings.sensitiveAppIP) != exit { return false }
    if settings.ispMode == .allowlist, !settings.expectedIsps.isEmpty,
       location?.isp?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { return false }
    return true
}

@MainActor @Observable
final class SensitiveApps: NSObject, @preconcurrency OSSystemExtensionRequestDelegate {
    let team = AppFilter.embeddedProvider(in: .main) == nil ? nil : AppFilter.signingTeam
    private(set) var apps: [String] = []
    private(set) var enabled = false
    private(set) var busy = false
    private(set) var status = ""
    private(set) var error: String?
    @ObservationIgnored private var activation: CheckedContinuation<Void, Error>?
    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var preferencesObserver: NSObjectProtocol?
    @ObservationIgnored private(set) var checkedAt: DispatchTime?
    @ObservationIgnored private var lastReply: ContinuousClock.Instant?
    @ObservationIgnored private var validUntil: DispatchTime?
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var refreshPending = false

    func start() async {
        guard team != nil else { return }
        preferencesObserver = NotificationCenter.default.addObserver(forName: .NEFilterConfigurationDidChange,
                                                                      object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
        await reload()
        if enabled {
            do { try await activate() } catch { self.error = error.localizedDescription }
        }
    }

    private func reload() async {
        guard !busy else { refreshPending = true; return }
        busy = true
        defer { finish() }
        do {
            let manager = NEFilterManager.shared()
            try await manager.loadFromPreferences()
            try read(manager)
        } catch { self.error = error.localizedDescription; disconnect() }
    }

    private func read(_ manager: NEFilterManager) throws {
        let config = manager.providerConfiguration?.vendorConfiguration
        if let owner = config?["owner"] as? UInt32, owner != getuid() {
            throw failure("Another Mac user manages this filter.")
        }
        let stored = config?["apps"] as? [String] ?? []
        if stored != apps || enabled != manager.isEnabled { status = ""; lastReply = nil }
        apps = stored
        enabled = manager.isEnabled
        error = nil
        if enabled {
            if status.isEmpty { status = "Waiting for the network filter…" }
            if heartbeat == nil {
                heartbeat = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.publish()
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    }
                }
            }
            publish()
        } else { disconnect() }
    }

    func configure(apps ids: [String], enabled on: Bool) async -> Bool {
        guard team != nil, !busy else { return false }
        busy = true
        defer { finish() }
        let manager = NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
            try read(manager)
            if on && !enabled { try await activate() }
            let config = NEFilterProviderConfiguration()
            config.filterSockets = true
            config.filterDataProviderBundleIdentifier = AppFilter.providerID
            config.vendorConfiguration = ["apps": ids, "owner": getuid()]
            manager.providerConfiguration = config
            manager.localizedDescription = "Whereabouts sensitive apps"
            manager.isEnabled = on
            try await manager.saveToPreferences()
            try read(manager)
            return true
        } catch {
            let message = error.localizedDescription
            if (try? await manager.loadFromPreferences()) != nil { try? read(manager) }
            self.error = message
            return false
        }
    }

    private func finish() {
        busy = false
        if refreshPending {
            refreshPending = false
            Task { await reload() }
        }
    }

    func approval(_ check: DispatchTime?, interval: Int) {
        checkedAt = check
        validUntil = check.map { $0 + .milliseconds(interval) + AppFilterLease.maximumDuration }
        publish()
    }

    private func disconnect() {
        heartbeat?.cancel()
        heartbeat = nil
        sequence += 1
        connection?.invalidate()
        connection = nil
        lastReply = nil
        status = ""
    }

    private func publish() {
        guard enabled, heartbeat != nil, let team else { return }
        if let lastReply, lastReply.duration(to: .now) >= .seconds(15) {
            status = "Waiting for confirmation from the network filter."
        }
        if connection == nil {
            let client = NSXPCConnection(machServiceName: AppFilter.service(team: team), options: .privileged)
            client.setCodeSigningRequirement(AppFilter.requirement(for: AppFilter.providerID, team: team))
            client.remoteObjectInterface = NSXPCInterface(with: AppFilterSession.self)
            connection = client
            client.resume()
        }
        guard let client = connection else { return }
        sequence += 1
        let sent = sequence
        let proxy = client.remoteObjectProxyWithErrorHandler { [weak self, weak client] _ in
            Task { @MainActor in
                guard let self, let client, self.connection === client else { return }
                client.invalidate()
                self.connection = nil
                self.status = "Filter unavailable. Waiting for macOS."
            }
        } as? AppFilterSession
        let deadline = validUntil.map { min($0, .now() + AppFilterLease.maximumDuration) }
        proxy?.verify(apps, checkedUptime: checkedAt?.uptimeNanoseconds ?? 0, expiresUptime: deadline?.uptimeNanoseconds ?? 0) { [weak self, weak client] applied, allowed in
            Task { @MainActor in
                guard let self, let client, self.connection === client, self.sequence == sent else { return }
                self.lastReply = .now
                self.status = !applied ? "Waiting for the filter to apply the app list."
                    : allowed ? "Selected apps can connect." : "Selected apps are blocked."
            }
        }
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: AppFilter.providerID, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func activate() async throws {
        guard activation == nil else { throw failure("Filter approval is already in progress.") }
        try await withCheckedThrowingContinuation { continuation in
            activation = continuation
            let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: AppFilter.providerID, queue: .main)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
        }
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        status = "Approve the Whereabouts network extension in System Settings."
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction { .replace }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        if result == .completed { activation?.resume() }
        else { activation?.resume(throwing: failure("Restart your Mac to finish filter activation.")) }
        activation = nil
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        activation?.resume(throwing: error)
        activation = nil
    }
}

extension Monitor {
    var selectedSensitiveApps: [String] {
        sensitiveApps.enabled ? sensitiveApps.apps : settings.sensitiveAppIDs
    }

    func setSensitiveApps(_ ids: [String], enabled: Bool) async {
        let selection = AppFilter.selection(ids)
        let on = enabled && !selection.isEmpty
        if sensitiveApps.enabled || on {
            guard !testing, !Demo.enabled, await sensitiveApps.configure(apps: selection, enabled: on) else { return }
        }
        update { $0.sensitiveAppIDs = selection }
        if on { await checkGeo() }
    }
}
