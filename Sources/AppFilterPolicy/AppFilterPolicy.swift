import Foundation
import Network
import Security

public enum AppFilter {
    public static let hostID = "com.doxigo.Whereabouts"
    public static let providerID = hostID + ".AppFilter"

    public static let signingTeam: String? = {
        guard let task = SecTaskCreateFromSelf(nil),
              let capabilities = SecTaskCopyValueForEntitlement(task, "com.apple.developer.networking.networkextension" as CFString, nil) as? [String],
              capabilities.contains("content-filter-provider-systemextension") else { return nil }
        if Bundle.main.bundleIdentifier == hostID,
           SecTaskCopyValueForEntitlement(task, "com.apple.developer.system-extension.install" as CFString, nil) as? Bool != true {
            return nil
        }
        return SecTaskCopyValueForEntitlement(task, "com.apple.developer.team-identifier" as CFString, nil) as? String
    }()

    public static func embeddedProvider(in host: Bundle) -> Bundle? {
        let url = host.bundleURL.appending(path: "Contents/Library/SystemExtensions/\(providerID).systemextension")
        guard let provider = Bundle(url: url), provider.bundleIdentifier == providerID, let executable = provider.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return provider
    }

    public static func service(team: String) -> String { team + "." + hostID + ".filter" }

    public static func requirement(for id: String, team: String) -> String {
        "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
    }

    public static func selection(_ ids: [String]) -> [String] {
        Set(ids).subtracting(["", hostID, providerID]).sorted()
    }

    public static func route(_ path: NWPath) -> String {
        "\(path.status) \(path.availableInterfaces.map(\.name)) \(path.gateways) \(path.supportsIPv4) \(path.supportsIPv6) \(path.supportsDNS)"
    }
}

public final class AppFilterIdentity {
    private let cache = NSCache<NSData, NSSet>()

    public init() { cache.countLimit = 1024 }

    public func bundleIDs(for data: Data?, owner: uid_t) -> Set<String> {
        guard let data, data.count == MemoryLayout<audit_token_t>.size else { return [] }
        var token = data.withUnsafeBytes { $0.loadUnaligned(as: audit_token_t.self) }
        guard audit_token_to_euid(token) == owner else { return [] }
        if let ids = cache.object(forKey: data as NSData) as? Set<String> { return ids }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var ids: Set<String>
        if proc_pidpath_audittoken(&token, &path, UInt32(path.count)) > 0 {
            ids = Self.enclosingApps(URL(fileURLWithPath: String(cString: path)))
        } else {
            var code: SecCode?
            let attributes = [kSecGuestAttributeAudit: data] as CFDictionary
            var staticCode: SecStaticCode?
            var url: CFURL?
            guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
                  SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
                  SecCodeCopyPath(staticCode, [], &url) == errSecSuccess, let url else { return [] }
            ids = Self.enclosingApps(url as URL)
        }
        cache.setObject(ids as NSSet, forKey: data as NSData)
        return ids
    }

    public static func enclosingApps(_ executable: URL) -> Set<String> {
        let path = executable.path
        guard executable.isFileURL, path.hasPrefix("/") else { return [] }
        // Repeated separators can make URL.deleteLastPathComponent() stop progressing.
        let parts = path.split(separator: "/")
        var ids = Set<String>()
        for index in parts.indices where parts[index].hasSuffix(".app") {
            let folder = "/" + parts[...index].joined(separator: "/")
            let url = URL(fileURLWithPath: folder, isDirectory: true)
            if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) }
        }
        return ids
    }
}

@objc(WAAppFilterSession) public protocol AppFilterSession {
    func verify(_ apps: [String], checkedUptime: UInt64, expiresUptime: UInt64, reply: @escaping (Bool, Bool) -> Void)
}

public struct AppFilterLease {
    private var invalidatedUptime: UInt64 = 0
    public private(set) var deadline: DispatchTime?
    public static let maximumDuration: DispatchTimeInterval = .seconds(15)

    public init() {}

    public mutating func revoke() { deadline = nil }

    public mutating func invalidate(at now: DispatchTime = .now()) {
        invalidatedUptime = now.uptimeNanoseconds
        revoke()
    }

    public mutating func verify(checkedUptime: UInt64, expiresUptime: UInt64, now: DispatchTime = .now()) {
        let uptime = now.uptimeNanoseconds
        guard checkedUptime > invalidatedUptime, checkedUptime <= uptime, expiresUptime > uptime else {
            revoke()
            return
        }
        deadline = min(DispatchTime(uptimeNanoseconds: expiresUptime), now + Self.maximumDuration)
    }

    public func permits(at now: DispatchTime = .now()) -> Bool { deadline.map { now < $0 } ?? false }
}
