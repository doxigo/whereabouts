import Foundation

enum ProtectionAction: Equatable {
    case none
    case block(String)
    case releaseHold
    case verify
}

func canEvaluateSite(_ location: Location, rule: SiteRule) -> Bool {
    guard let country = location.countryCode?.uppercased(), !country.isEmpty, !rule.locations.isEmpty else { return false }
    let matching = rule.locations.filter { $0.countryCode == country }
    if matching.isEmpty || matching.contains(where: { $0.city == nil }) { return true }
    return location.city?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
}

struct ProtectionState {
    private var previousViolation: Location?

    mutating func accept(_ status: inout GeoStatus) {
        guard status.kind == .violation else { previousViolation = nil; return }
        if status.confirmed == false, let location = status.location, location == previousViolation {
            status.confirmed = true
        }
        previousViolation = status.location
    }

    mutating func invalidate() { previousViolation = nil }

    /// Whether a website's own rule asks for a stop where you are.
    static func asksToStop(_ site: SiteWatchStatus, settings: AppSettings, geo: GeoStatus) -> Bool {
        guard settings.browserWatch, let rule = site.rule, rule.killSwitch,
              geo.kind != .offline, geo.kind != .checking, let location = geo.location else { return false }
        return canEvaluateSite(location, rule: rule) && !locationSatisfies(location, rule)
    }

    static func action(settings: AppSettings, geo: GeoStatus, site: SiteWatchStatus,
                       kill: KillSwitchStatus, paused: Bool) -> ProtectionAction {
        guard settings.killSwitch, !kill.suppressed else { return .none }
        let release = kill.held && (geo.kind == .safe || (kill.verifying && !settings.strictProtection))
        if paused { return release ? .releaseHold : .none }
        var siteReason: String?
        if asksToStop(site, settings: settings, geo: geo), let rule = site.rule, let location = geo.location {
            siteReason = site.state == .mismatch ? site.message
                : "\(site.host ?? rule.domain) should see you in \(rule.requirement), but it sees you in \(location.cityPlace)."
        }
        if let reason = geo.isSlip ? geo.message : siteReason {
            return !kill.active || kill.held || kill.degraded ? .block(reason) : .none
        }
        if kill.active, !kill.held, kill.degraded { return .block(kill.reason ?? "Retrying the firewall block.") }
        if settings.strictProtection, geo.kind != .safe, !kill.active || kill.held { return .verify }
        return release ? .releaseHold : .none
    }
}

func statusMark(geo: GeoKind, site: SiteState, blocked: Bool, leaking: Bool) -> StampGlyph.Mark {
    if blocked { return .blocked }
    if geo == .violation || site == .mismatch { return .refused }
    if leaking { return .leak }
    switch geo {
    case .safe: return .admitted
    case .violation: return .refused
    case .unknown: return .unknown
    case .offline: return .offline
    case .checking: return .checking
    }
}

func nextCheckDelay(interval: Double, elapsed: Double) -> Double {
    max(0, interval - elapsed)
}
