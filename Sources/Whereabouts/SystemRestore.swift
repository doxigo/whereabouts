import Foundation

struct SystemOriginals: Codable, Equatable {
    var zone: String?
    var region: String?
    var helperInstalled = false

    static let file = Store.dir.appending(path: "system-restore.json")

    static func load(from file: URL) throws -> Self {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
        let saved = try JSONDecoder().decode(Self.self, from: data)
        if let zone = saved.zone, !TimeZoneHelper.accepts(zone) { throw CocoaError(.fileReadCorruptFile) }
        if let region = saved.region, !validRegion(region) { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }

    static func validRegion(_ code: String) -> Bool {
        code.count == 2 && code.allSatisfy { $0.isASCII && $0.isUppercase && $0.isLetter }
    }

    func save(to file: URL) throws {
        if self == Self() { try Store.removeFile(file) }
        else { try Store.writePrivate(JSONEncoder().encode(self), to: file) }
    }
}

struct SystemAccess {
    var backup = SystemOriginals.file
    var zone: () -> String = {
        NSTimeZone.resetSystemTimeZone()
        return TimeZone.current.identifier
    }
    var region: () -> String? = { RegionPref.current }
    var automatic: () -> Bool = { TimeZoneHelper.automaticIsOn }
    var checkExit: @MainActor (Location, String) async -> ExitVerification = { expected, custom in
        if !custom.isEmpty {
            guard let actual = try? await customLocation(custom), actual.metadataIssue == nil else { return .unavailable }
            let canonical = ZoneDirectory.system.canonical
            let sameZone = actual.timeZone.map(canonical) == expected.timeZone.map(canonical)
            return actual.ip == expected.ip && actual.countryCode == expected.countryCode && sameZone
                ? .current : .changed
        }
        guard let ip = await publicIPv4() else { return .unavailable }
        return ip == expected.ip ? .current : .changed
    }
    var setZone: @MainActor (String) async throws -> Void = { try await TimeZoneHelper.set($0) }
    var setRegion: (String) -> Bool = RegionPref.set
    var install: @MainActor () async throws -> Void = {
        guard let user = Privileged.sudoUser() else { throw CocoaError(.fileWriteNoPermission) }
        try await Privileged.run(TimeZoneHelper.setupScript(user: user),
                                 prompt: "Whereabouts needs permission to match your Mac's time zone.")
    }
    var remove: @MainActor () async throws -> Void = {
        try await Privileged.run(TimeZoneHelper.teardownScript, prompt: "Remove the Whereabouts time zone helper.")
    }

    @MainActor static let disabled = Self(backup: URL(fileURLWithPath: "/dev/null/disabled"), zone: { "UTC" }, region: { nil },
                               automatic: { false }, checkExit: { _, _ in .unavailable },
                               setZone: { _ in throw CocoaError(.userCancelled) }, setRegion: { _ in false },
                               install: { throw CocoaError(.userCancelled) }, remove: { throw CocoaError(.userCancelled) })
}

enum MatchingTarget { case timeZone, region }
enum ExitVerification { case current, changed, unavailable }

extension Monitor {
    var needsZoneRestore: Bool { !settings.matchTimeZone && (originals.zone != nil || originals.helperInstalled) }
    var needsRegionRestore: Bool { !settings.matchRegion && originals.region != nil }

    func loadOriginals() {
        do {
            originals = try SystemOriginals.load(from: systemAccess.backup)
            restoreError = nil
        } catch {
            restoreError = "Can't read system-restore.json. Repair the file before matching or restoring settings."
        }
    }

    private func saveOriginals(_ next: SystemOriginals) -> Bool {
        guard restoreError == nil else { return false }
        guard originals != next else { return true }
        do {
            try next.save(to: systemAccess.backup)
            originals = next
            return true
        } catch {
            restoreError = "Can't save the original settings. Check permissions in the Whereabouts settings folder."
            return false
        }
    }

    // Older builds kept only the home values. Never capture the current VPN exit over them.
    func captureOriginals(enabling target: MatchingTarget? = nil) -> Bool {
        var next = originals
        if (settings.matchTimeZone || target == .timeZone) && next.zone == nil {
            let zone = settings.matchTimeZone ? settings.homeTimeZone ?? systemAccess.zone() : systemAccess.zone()
            guard TimeZoneHelper.accepts(zone) else {
                timeZoneError = "Can't save a restorable time zone. Check Date & Time."
                return false
            }
            next.zone = zone
            next.helperInstalled = true
        }
        if (settings.matchRegion || target == .region) && next.region == nil {
            guard let region = settings.matchRegion ? settings.homeRegion ?? systemAccess.region() : systemAccess.region(),
                  SystemOriginals.validRegion(region) else {
                regionError = "Can't read the original region. Check Language & Region."
                return false
            }
            next.region = region
        }
        return saveOriginals(next)
    }

    func setMatching(_ target: MatchingTarget, enabled: Bool, retry: Bool = false) async {
        guard !Demo.enabled, !settingsNeedRecovery, !changingMatching, restoreError == nil else { return }
        let isZone = target == .timeZone
        let active = isZone ? settings.matchTimeZone : settings.matchRegion
        let pending = isZone ? needsZoneRestore : needsRegionRestore
        guard retry ? pending && !enabled : active != enabled && !pending else { return }
        changingMatching = true
        defer {
            changingMatching = false
            if !testing, settings.matchingSystemSettings { Task { await syncTimeZone() } }
        }
        await matchingTask?.value
        let previous = originals
        guard captureOriginals(enabling: enabled ? target : nil) else { return }
        if enabled && isZone {
            guard !systemAccess.automatic() else {
                _ = saveOriginals(previous)
                timeZoneError = "Turn off automatic time zone first."
                return
            }
            do { try await systemAccess.install() }
            catch {
                _ = saveOriginals(previous)
                timeZoneError = "Time zone helper installation failed or was canceled."
                return
            }
        }
        if isZone {
            timeZoneError = nil
            if !testing { AlibiHost.publishSystem(nil) }
        } else { regionError = nil }
        update { [originals] in
            if isZone {
                $0.matchTimeZone = enabled
                if enabled && $0.homeTimeZone == nil { $0.homeTimeZone = originals.zone }
            } else {
                $0.matchRegion = enabled
                if enabled && $0.homeRegion == nil { $0.homeRegion = originals.region }
            }
        }
        if !testing && retry { storageError = Store.save(settings) }
        matchingVerificationError = nil
        guard storageError == nil else { return }
        if enabled {
            if !testing && geo.verifiedLocation == nil && alibiPlace?.zone == nil { Task { await checkGeo() } }
        } else if isZone {
            await restoreTimeZone(retry: retry)
        } else if let region = originals.region {
            guard changeRegion(to: region) else { return }
            var next = originals
            next.region = nil
            _ = saveOriginals(next)
        }
    }

    private func restoreTimeZone(retry: Bool) async {
        var next = originals
        if let zone = next.zone {
            refreshSystemTimeZone()
            if !sameTimeZone(systemTimeZone, zone) {
                do {
                    if retry { try await systemAccess.install() }
                    try await systemAccess.setZone(zone)
                    refreshSystemTimeZone()
                    guard sameTimeZone(systemTimeZone, zone) else { throw CocoaError(.fileWriteUnknown) }
                } catch {
                    timeZoneError = "Couldn't restore \(zoneName(zone)). The original and helper are retained. Retry to repair the helper."
                    return
                }
            }
            next.zone = nil
            guard saveOriginals(next) else { return }
        }
        if next.helperInstalled {
            do { try await systemAccess.remove() }
            catch { timeZoneError = "Time zone restored. The helper still needs removal."; return }
            next.helperInstalled = false
            _ = saveOriginals(next)
        }
    }

    func changeRegion(to code: String) -> Bool {
        systemRegion = systemAccess.region()
        if systemRegion != code {
            let changed = SystemOriginals.validRegion(code) && systemAccess.setRegion(code)
            systemRegion = systemAccess.region()
            guard changed && systemRegion == code else {
                regionError = "Couldn't confirm the region change to \(code). Check Language & Region."
                return false
            }
        }
        regionError = nil
        return true
    }
}
