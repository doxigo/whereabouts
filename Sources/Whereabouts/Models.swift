import AppFilterPolicy
import Foundation

// The settings/history JSON keeps GeoMeister's exact shape, so its files import as-is.

enum RuleMode: String, Codable, CaseIterable { case blocklist, allowlist }
enum IspMode: String, Codable { case off, allowlist }

enum MenuBarDisplay: String, Codable, CaseIterable {
    case code, name, city, cityCountry, cityCode, flag, full
    var label: String {
        switch self {
        case .code: return "Country code"
        case .name: return "Country name"
        case .cityCountry: return "City and country"
        case .cityCode: return "City and country code"
        case .full: return "Flag, city and country"
        default: return rawValue.capitalized
        }
    }
}

/// The menu-bar clock always shows home time; `away` shows it only while the Mac is on another zone.
enum MenuBarClock: String, Codable, CaseIterable {
    case away, time, day, date
    var label: String {
        switch self {
        case .away: "Only when it differs"
        case .time: "Always"
        case .day: "Always, with the day"
        case .date: "Always, with the date"
        }
    }
}

struct AlertPrefs: Codable, Equatable {
    var menuBarColor = true
    var notifications = true
    var sound = false
    var edgeLine = false
}

// Keep decoders in extensions so Swift still synthesizes the plain initializers.
extension AlertPrefs {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        menuBarColor = try c.get(.menuBarColor, menuBarColor)
        notifications = try c.get(.notifications, notifications)
        sound = try c.get(.sound, sound)
        edgeLine = try c.get(.edgeLine, edgeLine)
    }
}

/// One acceptable location for a site rule: a country, optionally narrowed to a city.
struct SiteLocation: Codable, Hashable {
    var countryCode: String
    var country: String
    var city: String?

    var key: String { "\(countryCode)|\((city ?? "").lowercased())" }
    var label: String { city.map { "\($0), \(country)" } ?? country }
}

struct PendingSiteLocation {
    var country: String?
    var city = ""

    func appending(to locations: [SiteLocation]) -> [SiteLocation] {
        guard let country else { return locations }
        let city = city.trimmingCharacters(in: .whitespaces)
        return locations + [SiteLocation(countryCode: country, country: Countries.name(country) ?? country,
                                         city: city.isEmpty ? nil : city)]
    }

    mutating func add(to locations: inout [SiteLocation]) {
        locations = appending(to: locations)
        self = PendingSiteLocation()
    }
}

/// When the active browser tab is on `domain`, the IP must resolve to ANY of `locations`.
struct SiteRule: Codable, Equatable, Identifiable {
    var domain: String
    var locations: [SiteLocation]
    var edgeLine = false
    var killSwitch = false
    var id: String { domain }

    /// As it reads after "in": "the Netherlands or Lisbon, Portugal".
    var requirement: String {
        let parts = locations.map { $0.city == nil ? Countries.phrase($0.countryCode) : $0.label }
        guard parts.count > 1 else { return parts.first ?? "an allowed location" }
        return parts.dropLast().joined(separator: ", ") + " or " + parts.last!
    }

    /// The same without the country of a city.
    var places: [String] { locations.map { $0.city ?? Countries.phrase($0.countryCode) } }

    /// The countries on its list, each once.
    var countries: [String] { locations.map(\.countryCode).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    /// The only cities that count in a country. Empty means anywhere in it.
    func cities(in code: String) -> [String] {
        let there = locations.filter { $0.countryCode == code }
        return there.contains { $0.city == nil } ? [] : there.compactMap(\.city)
    }

    /// Puts a country on the list, or changes which of its cities count. It keeps its place there.
    mutating func allow(_ code: String, cities: [String] = []) {
        let at = locations.firstIndex { $0.countryCode == code } ?? locations.count, name = Countries.name(code) ?? code
        locations.removeAll { $0.countryCode == code }
        let anywhere = SiteLocation(countryCode: code, country: name)
        locations.insert(contentsOf: cities.isEmpty ? [anywhere] : cities.map { SiteLocation(countryCode: code, country: name, city: $0) }, at: at)
    }
}

extension SiteRule {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        domain = try c.get(.domain, "")
        locations = try c.get(.locations, [])
        edgeLine = try c.get(.edgeLine, false)
        killSwitch = try c.get(.killSwitch, false)
    }
}

struct AppSettings: Codable, Equatable {
    var ruleMode = RuleMode.blocklist
    var countries: [String] = []
    var intervalMs = 60_000
    var domains: [String] = []
    var siteRules: [SiteRule] = []
    var browserWatch = false
    var alerts = AlertPrefs()
    var menuBarDisplay = MenuBarDisplay.code
    var menuBarClock = MenuBarClock.date
    var launchAtLogin = false
    var killSwitch = false
    var sensitiveAppIDs: [String] = []
    var sensitiveAppIP = ""
    /// While the Mac sleeps, block all but the VPN and the app's lookups, until a check after waking passes.
    var holdOnWake = false
    var strictProtection = false
    var privacyMode = false
    var retentionDays = 0
    var customLookupURL = ""
    var automaticProfiles = false
    var protectionTimeline = false
    var connectionProfilesEnabled = false
    var connectionProfiles: [ConnectionProfile] = []
    var activeProfileID: UUID?
    var ispMode = IspMode.off
    var expectedIsps: [String] = []
    var alertOnIspChange = false
    var confirmViolations = true
    var ipv6Check = true
    /// Compare the address UDP leaves from (what WebRTC shows sites) with the IPv4 exit.
    var udpCheck = true
    var dnsCheck = true
    var matchTimeZone = false
    /// The time zone to use when the connection is direct.
    var homeTimeZone: String?
    var matchRegion = false
    var matchingSystemSettings: Bool { matchTimeZone || matchRegion }
    /// The region (country code) to use when the connection is direct.
    var homeRegion: String?
    /// With matching on, a place Alibi has you in for all sites moves the Mac there instead of the connection's.
    var followAlibi = false
    /// Bundle IDs of apps kept on the home time zone (opened with TZ set to it) while matching is on.
    var homeTimeApps: [String] = []
    /// Consistency warnings: the Mac telling a different story than the connection.
    var warnTimeZone = true
    var warnAutomaticZone = true
    var warnRegion = true
    /// Warn when the computer name, which every network you join sees, includes your own.
    var warnComputerName = true
    /// Once a day, ask GitHub whether a newer release is out.
    var checkUpdates = true
    /// Install a newer release found by that check, then relaunch.
    var installUpdates = true
    /// Write each check to status.json, for Git IP Guard and other local tools.
    var shareStatus = true
    var recordsHistory: Bool { !privacyMode }
    var recordsTimeline: Bool { protectionTimeline && !privacyMode }
    var sharesStatus: Bool { shareStatus && !privacyMode }

    /// A country or provider rule. Without one, every location passes.
    var hasLocationRules: Bool { connectionProfilesEnabled || !countries.isEmpty || (ispMode == .allowlist && !expectedIsps.isEmpty) }

    var activeProfile: ConnectionProfile? {
        connectionProfilesEnabled ? connectionProfiles.first { $0.id == activeProfileID } : nil
    }

    mutating func normalize() {
        retentionDays = min(365, max(0, retentionDays))
        countries = countries.map { $0.uppercased() }
        // Kept as the host that gets probed, so "https://github.com" and "github.com" are one entry.
        var seenDomain = Set<String>()
        domains = domains.compactMap(normalizeDomain).filter { seenDomain.insert($0).inserted }
        intervalMs = min(86_400_000, max(10_000, intervalMs))
        if let zone = homeTimeZone, TimeZone(identifier: zone) == nil { homeTimeZone = nil }
        sensitiveAppIDs = AppFilter.selection(sensitiveAppIDs)
        var seenApp = Set<String>()
        homeTimeApps = homeTimeApps.filter { !$0.isEmpty && seenApp.insert($0).inserted }
        var profileIDs = Set<UUID>()
        connectionProfiles = connectionProfiles.filter { profileIDs.insert($0.id).inserted }.map { profile in
            var profile = profile
            profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            profile.asns = Array(Set(profile.asns.filter { $0 > 0 && $0 <= Int(UInt32.max) })).sorted()
            profile.locations = normalizedLocations(profile.locations)
            return profile
        }

        // Provider names match as loose fragments, so dedupe case-insensitively.
        var seenIsp = Set<String>()
        expectedIsps = Array(expectedIsps
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seenIsp.insert($0.lowercased()).inserted }
            .prefix(20))

        siteRules = siteRules.compactMap { rule in
            guard let domain = normalizeDomain(rule.domain) else { return nil }
            let locations = normalizedLocations(rule.locations)
            guard !locations.isEmpty else { return nil }
            return SiteRule(domain: domain, locations: locations, edgeLine: rule.edgeLine, killSwitch: rule.killSwitch)
        }
    }
}

extension AppSettings {
    // Older versions omit new keys. Invalid values must trigger recovery instead of disabling rules.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ruleMode = try c.get(.ruleMode, ruleMode)
        countries = try c.get(.countries, countries)
        intervalMs = try c.get(.intervalMs, intervalMs)
        domains = try c.get(.domains, domains)
        siteRules = try c.get(.siteRules, siteRules)
        browserWatch = try c.get(.browserWatch, browserWatch)
        alerts = try c.get(.alerts, alerts)
        menuBarDisplay = try c.get(.menuBarDisplay, menuBarDisplay)
        menuBarClock = try c.get(.menuBarClock, menuBarClock)
        launchAtLogin = try c.get(.launchAtLogin, launchAtLogin)
        killSwitch = try c.get(.killSwitch, killSwitch)
        sensitiveAppIDs = try c.get(.sensitiveAppIDs, sensitiveAppIDs)
        sensitiveAppIP = try c.get(.sensitiveAppIP, sensitiveAppIP)
        holdOnWake = try c.get(.holdOnWake, holdOnWake)
        strictProtection = try c.get(.strictProtection, strictProtection)
        privacyMode = try c.get(.privacyMode, privacyMode)
        retentionDays = try c.get(.retentionDays, retentionDays)
        customLookupURL = try c.get(.customLookupURL, customLookupURL)
        automaticProfiles = try c.get(.automaticProfiles, automaticProfiles)
        protectionTimeline = try c.get(.protectionTimeline, protectionTimeline)
        connectionProfilesEnabled = try c.get(.connectionProfilesEnabled, connectionProfilesEnabled)
        connectionProfiles = try c.get(.connectionProfiles, connectionProfiles)
        activeProfileID = try c.get(.activeProfileID, activeProfileID)
        ispMode = try c.get(.ispMode, ispMode)
        expectedIsps = try c.get(.expectedIsps, expectedIsps)
        alertOnIspChange = try c.get(.alertOnIspChange, alertOnIspChange)
        confirmViolations = try c.get(.confirmViolations, confirmViolations)
        ipv6Check = try c.get(.ipv6Check, ipv6Check)
        udpCheck = try c.get(.udpCheck, udpCheck)
        dnsCheck = try c.get(.dnsCheck, dnsCheck)
        matchTimeZone = try c.get(.matchTimeZone, matchTimeZone)
        matchRegion = try c.get(.matchRegion, matchTimeZone)
        homeTimeZone = try c.get(.homeTimeZone, homeTimeZone)
        homeRegion = try c.get(.homeRegion, homeRegion)
        followAlibi = try c.get(.followAlibi, followAlibi)
        homeTimeApps = try c.get(.homeTimeApps, homeTimeApps)
        warnTimeZone = try c.get(.warnTimeZone, warnTimeZone)
        warnAutomaticZone = try c.get(.warnAutomaticZone, warnAutomaticZone)
        warnRegion = try c.get(.warnRegion, warnRegion)
        warnComputerName = try c.get(.warnComputerName, warnComputerName)
        checkUpdates = try c.get(.checkUpdates, checkUpdates)
        installUpdates = try c.get(.installUpdates, installUpdates)
        shareStatus = try c.get(.shareStatus, shareStatus)
    }
}

extension KeyedDecodingContainer {
    func get<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        contains(key) ? try decode(T.self, forKey: key) : fallback
    }
}

/// "https://www.Example.com/en?x" → "example.com"
func normalizeDomain(_ raw: String) -> String? {
    var value = raw.trimmingCharacters(in: .whitespaces).lowercased()
    if let range = value.range(of: "://") {
        value = URL(string: value)?.host ?? String(value[range.upperBound...])
    }
    value = String(value.split(separator: "/").first ?? "")
    value = String(value.split(separator: "?").first ?? "")
    value = String(value.split(separator: ":").first ?? "")
    if value.hasPrefix("www.") { value.removeFirst(4) }
    // "example.com." is the same host written in full, and a rule for example.com has to match it.
    while value.hasSuffix(".") { value.removeLast() }
    return value.isEmpty ? nil : value
}

// MARK: - Status

struct Location: Equatable {
    var ip: String?
    var country: String?
    var countryCode: String?
    /// State or province. Only status.json carries it, not history.
    var region: String?
    var city: String?
    var isp: String?
    /// The network's AS number: one network whatever name each lookup gives it.
    var asn: Int?
    /// nil = the provider can't tell.
    var isVpn: Bool?
    /// IANA zone identifier of the exit.
    var timeZone: String?
    var lat: Double?
    var lon: Double?

    var place: String { country ?? countryCode ?? "unknown" }
    var cityPlace: String { city.map { "\($0), \(place)" } ?? place }
}

enum GeoKind: String { case safe, violation, unknown, offline, checking }

struct GeoStatus: Equatable {
    var kind = GeoKind.checking
    var location: Location?
    var checkedAt: Date?
    var message = "Checking your location…"
    /// Second-provider agreement on a violation; nil = nothing to confirm.
    var confirmed: Bool?
    /// The VPN that's actually up, named by the machine rather than the IP provider.
    var vpnName: String?
    /// The VPN that a connection profile was picked by. It can be connected without being the way out.
    var vpnService: String?
    /// A place you don't allow, and no second lookup that says otherwise.
    var isSlip: Bool { kind == .violation && confirmed != false }
}

enum HistoryStatus: String, Codable { case safe, violation, unknown }

struct HistoryEntry: Codable, Identifiable {
    /// Milliseconds since 1970, as GeoMeister wrote it.
    var ts: Double
    var ip: String?
    var countryCode: String?
    var country: String?
    var city: String?
    var isp: String?
    var isVpn: Bool?
    var status: HistoryStatus

    var id: Double { ts }
    var date: Date { Date(timeIntervalSince1970: ts / 1000) }
}

enum ReachKind { case reachable, blocked, checking }

struct ReachResult: Identifiable {
    var host: String
    var status = ReachKind.checking
    var latencyMs: Int?
    var id: String { host }
}

enum SiteState: Equatable { case disabled, idle, match, mismatch, noLocation, unsupported, blocked }

struct SiteWatchStatus: Equatable {
    var state = SiteState.disabled
    var browser: String?
    var host: String?
    var rule: SiteRule?
    var message = "Browser monitoring is off."
}

/// IPv6 and UDP exits. `differs`: another address in the same place, which a site can still set side by side.
enum ExitState { case off, checking, none, ok, differs, leak, unknown }
enum DnsState { case off, checking, ok, leak, inconclusive, unknown }

struct ExitCheck {
    var state: ExitState
    var ip: String?
    var isp: String?
    var countryCode: String?
    var message: String
    /// Why the state is `unknown`, in a word or two: App Protection's list has no room for `message`.
    var reason: String?

    var label: String { reason ?? state.label }
}

struct DnsResolver {
    var address: String
    var iface: String?
    var isPrivate: Bool
    var country: String?
    var countryCode: String?
    var isp: String?
}

struct DnsCheck {
    static let differentExit = "Different DNS exit"
    var state: DnsState
    var resolvers: [DnsResolver] = []
    var message: String
    /// As `ExitCheck.reason`.
    var reason: String?

    var label: String { reason ?? state.label }
}

struct LeakStatus {
    var ipv6 = ExitCheck(state: .checking, message: "Checking your IPv6 exit…")
    var udp = ExitCheck(state: .checking, message: "Checking where UDP leaves from…")
    var dns = DnsCheck(state: .checking, message: "Checking your DNS resolvers…")
}

struct KillSwitchStatus {
    var active = false
    var reason: String?
    /// The website it's for, if it wasn't a slip. `Monitor.stopSite` is what to ask.
    var site: SiteWatchStatus?
    /// The setting is on but the installed helper is missing or outdated.
    var needsSetup = false
    var degraded = false
    var error: String?
    /// The block is a hold for sleep, which lets VPN tunnels through until a check after waking passes.
    var held = false
    var verifying = false
    /// Manually unblocked: standing down until then (or until every monitor is clear),
    /// so the VPN can reconnect. At that time it blocks again if the location still isn't allowed.
    var reblockAt: Date?
    var suppressed: Bool { reblockAt != nil }
    func minutesLeft(at now: Date) -> Int? { reblockAt.map { max(1, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) } }
}

// MARK: - Countries

enum Countries {
    static let all: [(code: String, name: String)] = Locale.Region.isoRegions
        .filter(\.subRegions.isEmpty) // not the European Union: nobody appears there, only in one of its countries
        .map(\.identifier)
        .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .compactMap { code in Locale.current.localizedString(forRegionCode: code).map { (code, $0) } }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }

    static func name(_ code: String?) -> String? {
        code.flatMap { Locale.current.localizedString(forRegionCode: $0) }
    }

    /// The name as it reads in a sentence: "in the Netherlands", "in Portugal".
    static func phrase(_ code: String) -> String {
        let name = name(code) ?? code
        let takesThe = ["United ", "Islands", "Republic", "Territor"].contains { name.contains($0) }
            || ["NL", "BQ", "PH", "BS", "GM", "MV", "SC", "KM"].contains(code)
        return takesThe ? "the \(name)" : name
    }

    /// Where you should be, after "until you appear".
    static func back(_ codes: [String]) -> String { codes.count == 1 ? "in \(phrase(codes[0]))" : "somewhere you allow" }

    static func flag(_ code: String?) -> String {
        guard let code, code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "🏳️" }
        let scalars = code.uppercased().unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }
        return scalars.count == 2 ? String(String.UnicodeScalarView(scalars)) : "🏳️"
    }
}
