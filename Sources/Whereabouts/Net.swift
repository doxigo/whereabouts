import Foundation
import Network
import SystemConfiguration
import os

let log = Logger(subsystem: "com.doxigo.Whereabouts", category: "app")

// MARK: - Shell

struct ShellError: Error, LocalizedError {
    let status: Int32
    let output: String
    var errorDescription: String? { "exit \(status): \(output)" }
}

/// Runs a binary and returns stdout. Killed after `timeout`; throws on a non-zero exit.
func runSync(_ path: String, _ args: [String], timeout: TimeInterval) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()

    let killer = DispatchWorkItem {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    // Drain stderr concurrently so a chatty command can't fill a pipe and stall.
    let errData = OSAllocatedUnfairLock(initialState: Data())
    let errDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        let bytes = err.fileHandleForReading.readDataToEndOfFile()
        errData.withLock { $0 = bytes }
        errDone.signal()
    }
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    errDone.wait()
    process.waitUntilExit()
    killer.cancel()

    let stdout = String(decoding: outData, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw ShellError(status: process.terminationStatus,
                         output: String(decoding: errData.withLock { $0 }, as: UTF8.self) + stdout)
    }
    return stdout
}

func run(_ path: String, _ args: [String], timeout: TimeInterval = 5) async throws -> String {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global().async {
            cont.resume(with: Result { try runSync(path, args, timeout: timeout) })
        }
    }
}

// MARK: - HTTP

struct HTTPError: Error { let status: Int }

private final class HTTPSOnly: NSObject, URLSessionTaskDelegate {
    let allowRedirects: Bool
    init(allowRedirects: Bool) { self.allowRedirects = allowRedirects }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(allowRedirects && request.url?.scheme == "https" ? request : nil)
    }
}

/// A fresh ephemeral session per request: a pooled keep-alive connection opened
/// before a VPN switch would otherwise report the old exit.
func fetchData(_ url: String, timeout: TimeInterval = 10, allowRedirects: Bool = true) async throws -> Data {
    guard let url = URL(string: url), url.scheme == "https" else { throw URLError(.secureConnectionFailed) }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = timeout
    config.timeoutIntervalForResource = timeout
    config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    let session = URLSession(configuration: config, delegate: HTTPSOnly(allowRedirects: allowRedirects), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (bytes, response) = try await session.bytes(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw HTTPError(status: status) }
    let limit = 1_048_576
    guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
    var data = Data()
    for try await byte in bytes {
        guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
        data.append(byte)
    }
    return data
}

func fetchJSON(_ url: String) async throws -> [String: Any] {
    let object = try JSONSerialization.jsonObject(with: try await fetchData(url))
    guard let dict = object as? [String: Any] else { throw HTTPError(status: -1) }
    return dict
}

// MARK: - TCP probe

private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// Connect latency in ms, or nil on failure/timeout. No ICMP, so no root needed.
func tcpProbe(_ host: String, _ port: UInt16, timeout: TimeInterval) async -> Int? {
    await withCheckedContinuation { cont in
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        let once = Once()
        let start = Date()
        let finish: @Sendable (Int?) -> Void = { result in
            guard once.claim() else { return }
            connection.cancel()
            cont.resume(returning: result)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish(Int(Date().timeIntervalSince(start) * 1000))
            case .failed, .cancelled, .waiting: finish(nil)
            default: break
            }
        }
        connection.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }
}

/// Probe raw IPs, never hostnames: a resolver still coming up after wake would look like a dead link.
func anyReachable(_ targets: [(String, UInt16)] = [("1.1.1.1", 443), ("8.8.8.8", 443)],
                  timeout: TimeInterval = 2.5) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
        for (host, port) in targets { group.addTask { await tcpProbe(host, port, timeout: timeout) != nil } }
        for await ok in group where ok { group.cancelAll(); return true }
        return false
    }
}

// MARK: - STUN

private let stunCookie: [UInt8] = [0x21, 0x12, 0xA4, 0x42]

/// A STUN binding request (RFC 5389), the question WebRTC asks: which address did this come from?
func stunRequest(_ transaction: [UInt8]) -> Data { Data([0x00, 0x01, 0x00, 0x00] + stunCookie + transaction) }

/// The address in a STUN server's answer to `transaction`: XOR-MAPPED-ADDRESS, or the older MAPPED-ADDRESS
/// that some NATs rewrite. nil for anything else.
// ponytail: IPv4 only; stunAddress asks over IPv4.
func stunMappedAddress(_ data: Data, transaction: [UInt8]) -> String? {
    let b = [UInt8](data)
    guard b.count >= 20, b[0] == 0x01, b[1] == 0x01, Array(b[4..<8]) == stunCookie, Array(b[8..<20]) == transaction else { return nil }
    var plain: String?
    var i = 20
    while i + 4 <= b.count {
        let type = Int(b[i]) << 8 | Int(b[i + 1]), length = Int(b[i + 2]) << 8 | Int(b[i + 3])
        let value = b.dropFirst(i + 4).prefix(length)
        if value.count == 8, value[value.startIndex + 1] == 0x01 {
            let address = value.suffix(4)
            if type == 0x0020 { return zip(address, stunCookie).map { String($0 ^ $1) }.joined(separator: ".") }
            if type == 0x0001 { plain = address.map(String.init).joined(separator: ".") }
        }
        i += 4 + (length + 3) / 4 * 4
    }
    return plain
}

/// The address `host` saw a UDP request from this Mac come from, as a page's WebRTC would learn it.
/// Over IPv4, so it compares with the IPv4 exit; the IPv6 check covers the rest.
func stunAddress(_ host: String, _ port: UInt16, timeout: TimeInterval = 4) async -> String? {
    let parameters = NWParameters.udp
    (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
    let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: parameters)
    let transaction = (0..<12).map { _ in UInt8.random(in: 0...255) }
    return await withCheckedContinuation { cont in
        let once = Once()
        let finish: @Sendable (String?) -> Void = { result in
            guard once.claim() else { return }
            connection.cancel()
            cont.resume(returning: result)
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: stunRequest(transaction), completion: .contentProcessed { if $0 != nil { finish(nil) } })
                connection.receiveMessage { data, _, _, _ in finish(data.flatMap { stunMappedAddress($0, transaction: transaction) }) }
            case .failed, .cancelled, .waiting: finish(nil)
            default: break
            }
        }
        connection.start(queue: .global())
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }
}

// MARK: - Interfaces

/// The interface this Mac's internet traffic leaves by. Sends nothing, like `canRouteIPv6`.
func outgoingInterface() -> String? {
    let fd = socket(AF_INET, SOCK_DGRAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var addr = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
    addr.sin_len = UInt8(size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = UInt16(53).bigEndian
    inet_pton(AF_INET, "8.8.8.8", &addr.sin_addr)
    // The address the kernel picks to send from is that of the interface.
    let picked = withUnsafeMutablePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 }
    }
    var head: UnsafeMutablePointer<ifaddrs>?
    guard picked, getifaddrs(&head) == 0 else { return nil }
    defer { freeifaddrs(head) }
    for ifa in sequence(first: head, next: { $0?.pointee.ifa_next }) {
        guard let ifa, let its = ifa.pointee.ifa_addr, its.pointee.sa_family == UInt8(AF_INET) else { continue }
        if its.withMemoryRebound(to: sockaddr_in.self, capacity: 1, { $0.pointee.sin_addr.s_addr }) == addr.sin_addr.s_addr {
            return String(cString: ifa.pointee.ifa_name)
        }
    }
    return nil
}

func isTunnelInterface(_ name: String?) -> Bool {
    guard let name = name?.lowercased() else { return false }
    return name.wholeMatch(of: /(utun|ipsec|ppp|tun|tap)\d+/) != nil
}

/// The interface `route -n get` says packets leave from. Where an address is configured says nothing about this.
func routeInterface(_ routeOutput: String) -> String? {
    routeOutput.firstMatch(of: /interface: (\S+)/).map { String($0.1) }
}

/// Whether the kernel has a route and a source address for IPv6 beyond this network. Sends nothing:
/// connecting a UDP socket only makes the kernel pick them. A router that advertises itself without
/// handing out an address leaves NWPath saying IPv6 is supported while nothing can leave over it.
func canRouteIPv6() -> Bool {
    let fd = socket(AF_INET6, SOCK_DGRAM, 0)
    guard fd >= 0 else { return true }
    defer { close(fd) }
    var addr = sockaddr_in6()
    addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    addr.sin6_family = sa_family_t(AF_INET6)
    addr.sin6_port = UInt16(53).bigEndian
    inet_pton(AF_INET6, "2001:4860:4860::8888", &addr.sin6_addr)
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0 }
    }
}

// MARK: - Geolocation providers

/// In the order they're asked. The raw value is the name the timeline shows.
enum Provider: String {
    case ipWho = "ipwho.is", ipApi = "ipapi.co", ipInfo = "ipinfo.io", custom = "Custom HTTPS"
    static let builtIns: [Self] = [.ipWho, .ipApi, .ipInfo]

    func fetch(_ ip: String) async throws -> Location {
        switch self {
        case .ipWho: try await fetchIpWho(ip)
        case .ipApi: try await fetchIpApi(ip)
        case .ipInfo: try await fetchIpInfo(ip)
        case .custom: throw URLError(.badURL)
        }
    }
}

private func string(_ d: [String: Any], _ key: String) -> String? { d[key] as? String }

private func coordinate(_ value: Any?) throws -> Double? {
    guard let value, !(value is NSNull) else { return nil }
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { throw HTTPError(status: -2) }
    return number.doubleValue
}

private func providerZone(_ value: Any?, nested: Bool = false) throws -> String? {
    guard let value, !(value is NSNull) else { return nil }
    let name: Any? = nested ? (value as? [String: Any])?["id"] : value
    guard let zone = name as? String else { throw HTTPError(status: -2) }
    return zone
}

/// ipapi.co is an independent HTTPS fallback. Neither provider's free tier supplies VPN flags.
func fetchIpApi(_ ip: String? = nil) async throws -> Location {
    let path = ip.map { $0 + "/" } ?? ""
    if let ip, !isIPAddress(ip) { throw HTTPError(status: -2) }
    return try parseIpApi(try await fetchJSON("https://ipapi.co/\(path)json/"))
}

func parseIpApi(_ d: [String: Any]) throws -> Location {
    guard d["error"] as? Bool != true, let ip = string(d, "ip"), isIPAddress(ip),
          let country = string(d, "country_code"), country.count == 2 else { throw HTTPError(status: -2) }
    return Location(ip: ip, country: string(d, "country_name"), countryCode: country.uppercased(),
                    region: string(d, "region"), city: string(d, "city"), isp: string(d, "org"),
                    asn: string(d, "asn").flatMap(asNumber), timeZone: try providerZone(d["timezone"]),
                    lat: try coordinate(d["latitude"]), lon: try coordinate(d["longitude"]))
}

/// ipwho.is over HTTPS — no VPN detection.
func fetchIpWho(_ ip: String? = nil) async throws -> Location {
    if let ip, !isIPAddress(ip) { throw HTTPError(status: -2) }
    return try parseIpWho(try await fetchJSON("https://ipwho.is/\(ip ?? "")"))
}

func parseIpWho(_ d: [String: Any]) throws -> Location {
    guard d["success"] as? Bool == true, let ip = string(d, "ip"), isIPAddress(ip),
          let country = string(d, "country_code"), country.count == 2 else { throw HTTPError(status: -2) }
    let connection = d["connection"] as? [String: Any] ?? [:]
    return Location(ip: ip, country: string(d, "country"),
                    countryCode: country.uppercased(), region: string(d, "region"), city: string(d, "city"),
                    isp: string(connection, "isp") ?? string(connection, "org"), asn: connection["asn"] as? Int, isVpn: nil,
                    timeZone: try providerZone(d["timezone"], nested: true),
                    lat: try coordinate(d["latitude"]), lon: try coordinate(d["longitude"]))
}

/// ipinfo.io, the third: ipapi.co turns away a VPN's shared addresses as rate-limited, which left ipwho.is alone.
func fetchIpInfo(_ ip: String) async throws -> Location {
    guard isIPAddress(ip) else { throw HTTPError(status: -2) }
    return try parseIpInfo(try await fetchJSON("https://ipinfo.io/\(ip)/json"))
}

func parseIpInfo(_ d: [String: Any]) throws -> Location {
    guard let ip = string(d, "ip"), isIPAddress(ip), let country = string(d, "country"), country.count == 2 else { throw HTTPError(status: -2) }
    // "AS9009 M247 Europe SRL", and "53.4809,-2.2374".
    let org = string(d, "org"), asn = org.flatMap(asNumber)
    var place: (lat: Double, lon: Double)?
    if let raw = d["loc"], !(raw is NSNull) {
        guard let text = raw as? String else { throw HTTPError(status: -2) }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { throw HTTPError(status: -2) }
        place = (lat, lon)
    }
    return Location(ip: ip, country: Countries.name(country.uppercased()), countryCode: country.uppercased(),
                    region: string(d, "region"), city: string(d, "city"),
                    isp: asn == nil ? org : org?.split(separator: " ").dropFirst().joined(separator: " "), asn: asn,
                    timeZone: try providerZone(d["timezone"]), lat: place?.lat, lon: place?.lon)
}

func isIPAddress(_ text: String) -> Bool { IPv4Address(text) != nil || IPv6Address(text) != nil }

let exitEchoHosts = ["api.ipify.org", "ipv4.icanhazip.com"]

func lookupExit(settings: AppSettings, vpn: String? = nil) async -> (Location, Provider)? {
    if !settings.customLookupURL.isEmpty {
        guard let location = try? await customLocation(settings.customLookupURL) else { return nil }
        return (location, .custom)
    }
    // A fresh IP echo checks the route every time; cache only that exact IP's metadata.
    guard let ip = await publicIPv4() else { return nil }
    var rules = settings
    if rules.automaticProfiles {
        rules.activeProfileID = matchingProfile(rules.connectionProfiles, ip: ip, vpn: vpn)?.id
    }
    return await exitMetadata(ip, settings: rules)
}

func publicIPv4() async -> String? {
    for host in exitEchoHosts {
        guard let data = try? await fetchData("https://\(host)", timeout: 5),
              let ip = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              IPv4Address(ip) != nil else { continue }
        return ip
    }
    return nil
}

@MainActor private var exitCache: (at: Date, location: Location, source: Provider)?

@MainActor func invalidateExitMetadata() { exitCache = nil }

@MainActor private func exitMetadata(_ ip: String, settings: AppSettings) async -> (Location, Provider)? {
    func needsMoreMetadata(_ location: Location) -> Bool {
        if location.metadataIssue != nil { return true }
        if settings.connectionProfilesEnabled, settings.activeProfile == nil { return false }
        return evaluateLocation(location, settings).kind == .unknown
    }
    if let hit = exitCache, hit.location.ip == ip, hit.at.timeIntervalSinceNow > -3600,
       !needsMoreMetadata(hit.location) { return (hit.location, hit.source) }
    var partial: (Location, Provider)?
    for source in Provider.builtIns {
        guard let location = try? await source.fetch(ip), location.ip == ip else { continue }
        if needsMoreMetadata(location) {
            if partial == nil { partial = (location, source) }
            continue
        }
        exitCache = (Date(), location, source)
        return (location, source)
    }
    return partial
}

func confirmLocationViolation(_ primary: Location, source: Provider, reason: ViolationReason, settings: AppSettings) async -> Bool {
    guard source != .custom, let ip = primary.ip else { return false }
    // The first other provider to answer decides: one that's down or rate-limited is no opinion.
    var answer: Location?
    for other in Provider.builtIns where other != source && answer == nil { answer = try? await other.fetch(ip) }
    guard let second = answer, second.metadataIssue == nil, second.ip == ip, second.countryCode == primary.countryCode else { return false }
    if reason == .isp {
        guard let isp = second.isp else { return false }
        return !ispMatches(isp, settings.expectedIsps)
    }
    if reason == .profile {
        guard let profile = settings.activeProfile, second.asn == primary.asn,
              second.city?.lowercased() == primary.city?.lowercased() else { return false }
        return profileVerdict(second, profile).kind == .violation
    }
    return true
}

@MainActor private var geolocated: [String: (at: Date, location: Location)] = [:]

/// The /24 (IPv4) or /48 (IPv6) an address sits in: one operator, one location. A public
/// resolver's egress hops between addresses there on nearly every lookup.
func networkKey(_ ip: String) -> String {
    ip.contains(":") ? ip.split(separator: ":", omittingEmptySubsequences: false).prefix(3).joined(separator: ":")
        : ip.split(separator: ".").prefix(3).joined(separator: ".")
}

/// Geolocate any address (leak checks). HTTPS first — a leak verdict shouldn't rest on plaintext.
/// Kept an hour per network: the leak checks ask about the same few every minute, and only
/// read the place and provider, which the whole network shares.
@MainActor func geolocate(_ ip: String, allowFallback: Bool = true) async -> Location? {
    let key = networkKey(ip)
    if let hit = geolocated[key], hit.at.timeIntervalSinceNow > -3600 { return hit.location }
    var location = try? await fetchIpWho(ip)
    if allowFallback && (location == nil || location?.metadataIssue != nil) { location = try? await fetchIpApi(ip) }
    guard let location, location.ip == ip, location.metadataIssue == nil else { return nil }
    if geolocated.count >= 256 { geolocated.removeAll(keepingCapacity: true) }
    geolocated[key] = (Date(), location)
    return location
}

/// ip-api's "AS56655 Gigahost AS" → 56655.
func asNumber(_ text: String) -> Int? {
    text.split(separator: " ").first.flatMap { $0.hasPrefix("AS") ? Int($0.dropFirst(2)) : nil }
}

/// Whether two lookups found the same network. Each service names it its own way (ip-api: "TERRAHOST",
/// ipwho.is: "Gigahost AS"), so the AS number settles it when both have one.
func sameNetwork(_ a: Location, _ b: Location) -> Bool {
    if let x = a.asn, let y = b.asn { return x == y }
    return ispMatches(a.isp, [b.isp ?? ""])
}

/// Provider names drift ("Mullvad VPN AB" vs "Mullvad"), so match a fragment either way.
func ispMatches(_ isp: String?, _ expected: [String]) -> Bool {
    guard let value = isp?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { return false }
    return expected.contains { entry in
        let needle = entry.trimmingCharacters(in: .whitespaces).lowercased()
        return !needle.isEmpty && (value.contains(needle) || needle.contains(value))
    }
}

// MARK: - VPN name

/// For programs outside an app, by a word in the name of their file.
private let vpnPrograms = [
    ("mullvad", "Mullvad VPN"), ("tailscale", "Tailscale"), ("nordvpn", "NordVPN"),
    ("expressvpn", "ExpressVPN"), ("protonvpn", "Proton VPN"), ("surfshark", "Surfshark"), ("cloudflarewarp", "Cloudflare WARP"),
    ("windscribe", "Windscribe"), ("privateinternetaccess", "Private Internet Access"), ("wireguard", "WireGuard"), ("openvpn", "OpenVPN"), ("ovpn", "OpenVPN"),
]

/// "/Applications/Mullvad VPN.app/Contents/Resources/mullvad-daemon" → "Mullvad VPN".
func vpnName(ofProgram path: String) -> String? {
    let parts = path.split(separator: "/")
    if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
    let file = parts.last?.lowercased() ?? ""
    return vpnPrograms.first { file.contains($0.0) }?.1
}

/// The program behind a `utun`, from the kernel's list of who opened one: what `netstat -av -f systm` prints.
/// The list needs no admin rights but isn't documented, and macOS 27 keeps it from some programs, so anything
/// unexpected in it means nil.
func tunnelOwner(_ interface: String, in list: [UInt8]) -> pid_t? {
    guard interface.hasPrefix("utun"), let number = UInt32(interface.dropFirst(4)) else { return nil }
    func value(_ offset: Int) -> UInt32 { list.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) } }
    var at = 0, found = false
    while at + 8 <= list.count {
        let size = Int(value(at)), kind = value(at + 4)
        guard size >= 8, at + size <= list.count else { return nil }
        // One record says which tunnel it is, the next one who holds it.
        if kind == 0x80, size >= 128 {
            found = value(at + 16) == number + 1 && list[(at + 32)..<(at + 128)].prefix { $0 != 0 }.elementsEqual("com.apple.net.utun_control".utf8)
        } else if kind == 1, size >= 104, found {
            return pid_t(bitPattern: value(at + 68))
        }
        at += (size + 7) & ~7
    }
    return nil
}

/// Where that program is on disk.
func tunnelProgram(_ interface: String) -> String? {
    var size = 0
    guard sysctlbyname("net.systm.kctl.pcblist", nil, &size, nil, 0) == 0 else { return nil }
    // It can grow in between.
    var list = [UInt8](repeating: 0, count: size + 8192)
    size = list.count
    guard sysctlbyname("net.systm.kctl.pcblist", &list, &size, nil, 0) == 0,
          let owner = tunnelOwner(interface, in: Array(list.prefix(size))) else { return nil }
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return proc_pidpath(owner, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
}

func uniqueVPNService(in list: String) -> String? {
    let services = list.split(separator: "\n").compactMap { line -> String? in
        let fields = line.split(separator: "\"", omittingEmptySubsequences: false)
        guard fields.count >= 3, fields[0].contains("(Connected)"), !fields[1].isEmpty else { return nil }
        return String(fields[1])
    }
    return services.count == 1 ? services.first : nil
}

func vpnServices() async -> String? { try? await run("/usr/sbin/scutil", ["--nc", "list"], timeout: 4) }

/// The VPN this Mac's traffic goes through, for display only: automatic rules require the actual service.
/// Not one that's only open or connected for something else. One on your router can't be seen from here.
func activeVpnName(in services: String? = nil) async -> String? {
    let way = outgoingInterface()
    var list = services
    if list == nil { list = await vpnServices() }
    if let list {
        // Its tunnel has to be the one in use. macOS can still call a service connected when it has none.
        let inUse = list.split(separator: "\n").filter { line in
            guard let id = line.firstMatch(of: /[0-9A-F-]{36}/),
                  let state = SCDynamicStoreCopyValue(nil, "State:/Network/Service/\(id.0)/IPv4" as CFString) as? [String: Any],
                  let tunnel = state["InterfaceName"] as? String else { return false }
            return tunnel == way
        }
        if let service = uniqueVPNService(in: inUse.joined(separator: "\n")) { return service }
    }
    guard let way, isTunnelInterface(way) else { return nil }
    return tunnelProgram(way).flatMap(vpnName(ofProgram:)) ?? way
}
