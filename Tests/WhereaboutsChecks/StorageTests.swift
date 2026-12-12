@testable import WhereaboutsCore
import Foundation

@MainActor func storageTests(_ check: (Bool, String) -> Void) async {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "Whereabouts-storage-\(UUID().uuidString)")
    let directory = root.appending(path: "fixture")
    let primary = directory.appending(path: "settings.json")
    let backup = directory.appending(path: "settings-backup.json")
    let status = directory.appending(path: "status.json")
    let legacy = directory.appending(path: "protection-timeline.json")
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let first = Store.loadSettings(in: directory)
        check(first.settings == AppSettings() && first.warning == nil && !first.needsRecovery, "a missing settings file starts fresh")
        var saved = AppSettings()
        saved.killSwitch = true
        saved.strictProtection = true
        saved.ruleMode = .allowlist
        saved.countries = ["XA"]
        saved.automaticProfiles = true
        saved.customLookupURL = "https://ip.example"
        saved.privacyMode = true
        saved.retentionDays = 1
        saved.protectionTimeline = true
        check(Store.save(saved, in: directory) == nil, "settings and backup save")
        check(Store.loadSettings(in: directory).settings == saved, "security and privacy settings round-trip")
        check(!saved.sharesStatus && !saved.recordsTimeline && !saved.recordsHistory, "privacy overrides sharing and recording")
        func permissions(_ file: URL) throws -> Int? { try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int }
        check(try permissions(directory) == 0o700 && permissions(primary) == 0o600 && permissions(backup) == 0o600,
              "settings and backup are private")
        let invalid = Data(#"{"ruleMode":"allowlist","countries":["XA",42],"killSwitch":true}"#.utf8)
        try invalid.write(to: primary, options: .atomic)
        let recovered = Store.loadSettings(in: directory)
        check(recovered.settings == saved && recovered.warning != nil && !recovered.needsRecovery,
              "a malformed rule restores the last valid settings with a visible warning")
        try fm.removeItem(at: primary)
        check(Store.loadSettings(in: directory).settings == saved, "a missing primary uses the backup before defaults")
        try invalid.write(to: primary)
        try Data("{".utf8).write(to: backup)
        let failed = Store.loadSettings(in: directory)
        check(failed.warning != nil && failed.needsRecovery && !failed.settings.sharesStatus && failed.settings.privacyMode,
              "unreadable settings without a valid backup need explicit recovery")
        check(try Data(contentsOf: primary) == invalid, "failed recovery preserves the original settings")
        check(Store.save(saved, in: primary) != nil, "a failed settings write reaches the caller")
        check(StatusFile.publish(GeoStatus(kind: .safe), to: status) == nil, "status publication succeeds in a private folder")
        let message = StatusFile.publish(GeoStatus(), to: status) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        check(message != nil && !fm.fileExists(atPath: status.path), "failed invalidation removes a previously safe result")

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-90_000)
        let past = ProtectionEvent(date: old, category: "Fixture", detail: "past")
        let current = ProtectionEvent(date: now, category: "Fixture", detail: "now")
        let newest = ProtectionEvent(date: now, category: "Fixture", detail: "new")
        try JSONEncoder().encode([current, past]).write(to: legacy)
        let migration = Store.loadActivity(in: directory)
        check(migration.warning == nil && migration.timeline == [current, past] && !fm.fileExists(atPath: legacy.path),
              "legacy timeline is removed only after successful migration")
        let store = TimelineStore(directory: directory)
        try store.save([newest, current])
        check(try store.load() == [newest, current], "incremental storage prepends new events and removes evicted ones")
        let entries = [now, old].map { HistoryEntry(ts: $0.timeIntervalSince1970 * 1000, status: .safe) }
        let m = Monitor(settings: saved, history: entries, testing: true)
        m.timeline = [current, past]
        m.recordProtection("Fixture", "suppressed")
        m.pruneActivity(now: now)
        check(m.history.map(\.date) == [now] && m.timeline == [current], "retention still expires old records in privacy mode")
        let full = (0...Store.maxTimeline).map { ProtectionEvent(category: "Fixture", detail: String($0)) }
        try store.save(full)
        check(try store.load() == Array(full.prefix(Store.maxTimeline)), "timeline storage enforces its physical entry limit")
        try store.save([])
        check(try store.load() == [], "cleared events stay gone on relaunch")
    } catch { check(false, "storage fixture failed: \(error)") }
}
