import Foundation
import SystemConfiguration

/// A VPN can change the active addresses or resolvers without changing the Wi-Fi path.
final class NetworkConfigurationWatch {
    @MainActor private final class Handler {
        let onChange: @MainActor () -> Void
        init(_ onChange: @escaping @MainActor () -> Void) { self.onChange = onChange }
    }

    private let store: SCDynamicStore

    @MainActor init?(onChange: @escaping @MainActor () -> Void) {
        let handler = Handler(onChange)
        var context = SCDynamicStoreContext(
            version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { @Sendable info in
                _ = Unmanaged<Handler>.fromOpaque(info).retain()
                return info
            },
            release: { @Sendable info in Unmanaged<Handler>.fromOpaque(info).release() },
            copyDescription: nil
        )
        let session = withExtendedLifetime(handler) {
            SCDynamicStoreCreate(nil, "Whereabouts.network" as CFString, { _, _, info in
                guard let info else { return }
                let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated { handler.onChange() }
            }, &context)
        }
        let patterns = [
            "^State:/Network/Global/(IPv4|IPv6|DNS)$",
            "^State:/Network/Service/[^/]+/(IPv4|IPv6|DNS|VPN|IPSec|PPP)$",
            "^State:/Network/Interface/(utun|ipsec|ppp|tun|tap|wg)[0-9]+/(IPv4|IPv6)$"
        ]
        guard let session, SCDynamicStoreSetNotificationKeys(session, nil, patterns as CFArray),
              SCDynamicStoreSetDispatchQueue(session, .main) else { return nil }
        store = session
    }

    deinit { SCDynamicStoreSetDispatchQueue(store, nil) }
}
