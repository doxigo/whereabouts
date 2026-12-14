import Foundation

// MARK: - Rule evaluation (pure)

enum ViolationReason { case country, isp, profile }

struct Verdict {
    var kind: GeoKind
    var message: String
    var reason: ViolationReason?
}

func evaluateLocation(_ location: Location, _ settings: AppSettings) -> Verdict {
    if let issue = location.metadataIssue {
        return Verdict(kind: .unknown, message: issue)
    }
    guard let code = location.countryCode else { return Verdict(kind: .unknown, message: "Unknown country.") }
    let listed = settings.countries.contains(code)
    let place = location.place
    let blocklist = settings.ruleMode == .blocklist
    // An empty allowlist is no rule yet, not "everywhere is wrong": picking
    // Allowlist before adding a country must not cut the network.
    let unset = !blocklist && settings.countries.isEmpty

    if blocklist ? listed : (!listed && !unset) {
        return Verdict(kind: .violation,
                       message: blocklist ? "Your IP is in a blocked country: \(place)." : "Your IP is outside your allowed countries: \(place).",
                       reason: .country)
    }
    if settings.ispMode == .allowlist, !settings.expectedIsps.isEmpty {
        guard let isp = location.isp, !isp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Verdict(kind: .unknown, message: "The lookup did not identify your required provider.")
        }
        if !ispMatches(isp, settings.expectedIsps) {
            return Verdict(kind: .violation, message: "Unexpected provider: \(isp) in \(place) isn't one you expect.", reason: .isp)
        }
    }
    if settings.connectionProfilesEnabled {
        guard let profile = settings.activeProfile else {
            return Verdict(kind: .unknown, message: settings.automaticProfiles ? "No unique profile matches the connected VPN or trusted network." : "Choose an active connection profile in Location settings.")
        }
        return profileVerdict(location, profile)
    }
    return Verdict(kind: .safe, message: settings.countries.isEmpty ? "Your IP is in \(place). No countries are set yet."
                   : blocklist ? "Your IP is in \(place) — not blocked."
                   : "Your IP is in an allowed country: \(place).")
}
