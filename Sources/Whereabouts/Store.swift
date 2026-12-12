import Foundation
import SQLite3

// Only the serial queue touches pending or invokes save. Callbacks return to the main actor.
final class TimelineWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "whereabouts.timeline", qos: .utility)
    private let save: ([ProtectionEvent]) throws -> Void
    private var pending: [ProtectionEvent]?
    @MainActor var onError: ((String?) -> Void)?

    init(save: @escaping ([ProtectionEvent]) throws -> Void) { self.save = save }

    func submit(_ events: [ProtectionEvent]) {
        queue.async {
            if events.isEmpty {
                self.pending = nil
                self.persist([])
                return
            }
            if self.pending == nil {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(250)) { self.writePending() }
            }
            self.pending = events
        }
    }

    func flush() {
        queue.sync { writePending() }
    }

    private func writePending() {
        guard let events = pending else { return }
        pending = nil
        persist(events)
    }

    private func persist(_ events: [ProtectionEvent]) {
        let message: String?
        do {
            try save(events)
            message = nil
        } catch {
            message = "Could not save the protection timeline. \(error.localizedDescription)"
        }
        DispatchQueue.main.async { self.onError?(message) }
    }
}

enum Store {
    static let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Whereabouts", isDirectory: true)
    static let settingsURL = dir.appendingPathComponent("settings.json")
    static let maxHistory = 200
    static let maxTimeline = 500
    private static let backup = "settings-backup.json"

    static func prepareDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteNoPermission) }
        if attrs[.posixPermissions] as? Int != 0o700 {
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }

    static func writePrivate(_ data: Data, to url: URL) throws {
        try prepareDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func removeFile(_ url: URL) throws {
        guard unlink(url.path) == 0 || errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    private static func decodeSettings(_ data: Data) throws -> AppSettings {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["countries"] != nil || object["ruleMode"] != nil || object["killSwitch"] != nil
        else { throw CocoaError(.fileReadCorruptFile) }
        var settings = try JSONDecoder().decode(AppSettings.self, from: data)
        let ruleCount = settings.siteRules.count
        settings.normalize()
        guard settings.siteRules.count == ruleCount,
              settings.countries.allSatisfy({ $0.count == 2 && $0.allSatisfy { $0.isASCII && $0.isLetter } })
        else { throw CocoaError(.fileReadCorruptFile) }
        return settings
    }

    typealias LoadedSettings = (settings: AppSettings, warning: String?, needsRecovery: Bool)

    static func loadSettings(in directory: URL = dir) -> LoadedSettings {
        let primary = directory.appending(path: "settings.json")
        let fallback = directory.appending(path: backup)
        do {
            if let data = try read(primary) {
                let settings = try decodeSettings(data)
                do {
                    try prepareDirectory(directory)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: primary.path)
                    if try read(fallback) != data { try writePrivate(data, to: fallback) }
                    return (settings, nil, false)
                } catch {
                    return (settings, "Settings loaded but could not be secured or backed up. \(error.localizedDescription)", false)
                }
            }
            if let data = try read(fallback) {
                return (try decodeSettings(data), "Settings were missing. Using the last saved backup.", false)
            }
            if let imported = try importGeoMeister(in: directory) { return imported }
            return (AppSettings(), nil, false)
        } catch {
            if let data = try? read(fallback), let restored = try? decodeSettings(data) {
                return (restored, "Settings could not be read. Using the last saved backup. Review your rules.", false)
            }
            var disabled = AppSettings()
            disabled.privacyMode = true
            disabled.shareStatus = false
            disabled.checkUpdates = false
            disabled.installUpdates = false
            disabled.ipv6Check = false
            disabled.udpCheck = false
            disabled.dnsCheck = false
            return (disabled, "Settings are unreadable and no valid backup is available. Review recovery options in Settings.", true)
        }
    }

    @discardableResult
    static func save(_ settings: AppSettings, in directory: URL = dir) -> String? {
        guard !Demo.enabled else { return nil }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(settings)
            try writePrivate(data, to: directory.appending(path: "settings.json"))
            do { try writePrivate(data, to: directory.appending(path: backup)) }
            catch { return "Settings saved, but the backup failed. \(error.localizedDescription)" }
            return nil
        } catch {
            return "Could not save settings. \(error.localizedDescription)"
        }
    }

    private static func importGeoMeister(in directory: URL) throws -> LoadedSettings? {
        let support = directory.deletingLastPathComponent()
        for bundle in ["app.glaze.macos.12fbzqnu-local", "app.glaze.macos.12fbzqnu"] {
            let source = support.appendingPathComponent(bundle)
            guard let data = try read(source.appending(path: "settings.json")) else { continue }
            let settings = try decodeSettings(data)
            if let warning = save(settings, in: directory) { return (settings, warning, false) }
            let history = directory.appending(path: "history.json")
            do {
                if try read(history) == nil, let data = try read(source.appending(path: "history.json")) {
                    try writePrivate(data, to: history)
                }
            } catch {
                return (settings, "Could not import previous activity. \(error.localizedDescription)", false)
            }
            return (settings, nil, false)
        }
        return nil
    }

    typealias Activity = (history: [HistoryEntry], timeline: [ProtectionEvent], warning: String?)

    static func loadActivity(in directory: URL = dir) -> Activity {
        var result: Activity = ([], [], nil)
        let history = directory.appending(path: "history.json")
        do {
            if let data = try read(history) {
                result.history = Array(try JSONDecoder().decode([HistoryEntry].self, from: data).prefix(maxHistory))
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: history.path)
            }
        } catch { result.warning = "Could not load or secure saved activity. \(error.localizedDescription)" }
        do {
            let db = TimelineStore(directory: directory)
            if let events = try db.load() {
                result.timeline = events
                try removeFile(db.legacyFile)
            } else if let data = try read(db.legacyFile) {
                result.timeline = Array(try JSONDecoder().decode([ProtectionEvent].self, from: data).prefix(maxTimeline))
                try db.save(result.timeline)
            }
        } catch { result.warning = "Could not load or migrate the protection timeline. \(error.localizedDescription)" }
        return result
    }

    static func saveTimeline(_ events: [ProtectionEvent]) throws {
        guard !Demo.enabled else { return }
        try TimelineStore(directory: dir).save(events)
    }

    @discardableResult
    static func save(_ history: [HistoryEntry], in directory: URL = dir) -> String? {
        guard !Demo.enabled else { return nil }
        do {
            let data = try JSONEncoder().encode(Array(history.prefix(maxHistory)))
            try writePrivate(data, to: directory.appending(path: "history.json"))
            return nil
        } catch {
            return "Could not save activity. \(error.localizedDescription)"
        }
    }
}

// Rows are immutable. Each transaction inserts only new events and removes expired rows.
struct TimelineStore {
    let directory: URL
    private var url: URL { directory.appending(path: "protection-timeline.sqlite") }
    var legacyFile: URL { directory.appending(path: "protection-timeline.json") }

    private func database<T>(create: Bool, _ work: (OpaquePointer) throws -> T) throws -> T {
        try Store.prepareDirectory(directory)
        // Foundation can shorten /private/var to /var. SQLite NOFOLLOW rejects that alias.
        guard let parent = realpath(directory.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        defer { free(parent) }
        let physicalPath = String(cString: parent) + "/" + url.lastPathComponent
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_NOFOLLOW | (create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READWRITE)
        let code = sqlite3_open_v2(physicalPath, &handle, flags, nil)
        defer { sqlite3_close(handle) }
        guard code == SQLITE_OK, let db = handle else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: physicalPath)
        sqlite3_busy_timeout(db, 1000)
        return try work(db)
    }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
    }

    private func query(_ db: OpaquePointer, _ sql: String, _ row: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row(statement)
            case SQLITE_DONE: return
            default: throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    func load() throws -> [ProtectionEvent]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try database(create: false) { db in
            var initialized = false
            try query(db, "PRAGMA user_version") { initialized = sqlite3_column_int($0, 0) == 1 }
            guard initialized else { return nil }
            let decoder = JSONDecoder()
            var events: [ProtectionEvent] = []
            try query(db, "SELECT payload FROM events ORDER BY seq DESC LIMIT \(Store.maxTimeline)") { row in
                guard let bytes = sqlite3_column_blob(row, 0) else { throw CocoaError(.fileReadCorruptFile) }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
                events.append(try decoder.decode(ProtectionEvent.self, from: data))
            }
            return events
        }
    }

    func save(_ events: [ProtectionEvent]) throws {
        let events = events.prefix(Store.maxTimeline)
        try database(create: true) { db in
            try execute(db, """
                PRAGMA secure_delete = ON;
                BEGIN IMMEDIATE;
                CREATE TABLE IF NOT EXISTS events(seq INTEGER PRIMARY KEY, id TEXT NOT NULL, payload BLOB NOT NULL);
                """)
            var stored: [String] = []
            try query(db, "SELECT id FROM events ORDER BY seq DESC") { row in
                guard let id = sqlite3_column_text(row, 0) else { throw CocoaError(.fileReadCorruptFile) }
                stored.append(String(cString: id))
            }
            let ids = events.map { $0.id.uuidString }
            let newCount = stored.first.flatMap { ids.firstIndex(of: $0) } ?? events.count
            let retained = ids.dropFirst(newCount)
            let keep = retained.elementsEqual(stored.prefix(retained.count)) ? retained.count : 0
            if keep != stored.count {
                try execute(db, "DELETE FROM events WHERE seq NOT IN (SELECT seq FROM events ORDER BY seq DESC LIMIT \(keep))")
            }
            let encoder = JSONEncoder()
            for event in events.prefix(events.count - keep).reversed() {
                let data = try encoder.encode(event)
                let sql = "INSERT INTO events(id,payload) VALUES ('\(event.id.uuidString)', ?)"
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    throw CocoaError(.fileWriteUnknown)
                }
                defer { sqlite3_finalize(statement) }
                try data.withUnsafeBytes { bytes in
                    defer { sqlite3_clear_bindings(statement) }
                    guard sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), nil) == SQLITE_OK,
                          sqlite3_step(statement) == SQLITE_DONE else { throw CocoaError(.fileWriteUnknown) }
                }
            }
            try execute(db, "PRAGMA user_version = 1; COMMIT")
        }
        try Store.removeFile(legacyFile)
    }
}

/// status.json is a stable public interface for local tools. Unknown fields are left out.
enum StatusFile {
    static let url = Store.dir.appendingPathComponent("status.json")
    static let gitIpGuardURL = URL(string: "https://github.com/doxigo/git-ip-guard")!
    static var gitIpGuardInstalled: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.local/share/git-ip-guard/git-ip-check")
    }

    private struct Record: Encodable {
        var version = 1
        var pid: Int32
        var checkedAt: Int
        var kind: String
        var ip, countryCode, country, region, city, isp: String?
        var isVpn: Bool?
    }

    static func encode(_ status: GeoStatus, pid: Int32 = getpid()) -> Data? {
        let l = status.kind == .safe || status.kind == .violation ? status.location : nil
        let record = Record(pid: pid, checkedAt: Int((status.checkedAt ?? Date()).timeIntervalSince1970), kind: status.kind.rawValue,
                            ip: l?.ip, countryCode: l?.countryCode, country: l?.country, region: l?.region,
                            city: l?.city, isp: l?.isp, isVpn: l?.isVpn)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try? encoder.encode(record)
    }

    @discardableResult
    static func publish(_ status: GeoStatus, to destination: URL = url,
                        write: (Data, URL) throws -> Void = Store.writePrivate) -> String? {
        guard !Demo.enabled else { return nil }
        do {
            guard let data = encode(status) else { throw CocoaError(.fileWriteUnknown) }
            try write(data, destination)
            return nil
        } catch {
            return remove(at: destination) ?? "Could not share the latest connection status. \(error.localizedDescription)"
        }
    }

    @discardableResult
    static func remove(at destination: URL = url) -> String? {
        guard !Demo.enabled else { return nil }
        do {
            try Store.removeFile(destination)
            return nil
        } catch {
            return "Could not remove the shared status. Other tools may still see an old result. \(error.localizedDescription)"
        }
    }
}
