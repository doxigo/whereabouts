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
    let place = Countries.phrase(code)
    let blocklist = settings.ruleMode == .blocklist
    // An empty allowlist is no rule yet, not "everywhere is wrong": picking
    // Allowlist before adding a country must not cut the network.
    let unset = !blocklist && settings.countries.isEmpty

    if blocklist ? listed : (!listed && !unset) {
        return Verdict(kind: .violation,
                       message: "You appear in \(place), " + (blocklist ? "one of the countries you avoid." : "which isn’t one of your countries."),
                       reason: .country)
    }
    if settings.ispMode == .allowlist, !settings.expectedIsps.isEmpty {
        guard let isp = location.isp, !isp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Verdict(kind: .unknown, message: "The lookup did not identify your required provider.", reason: .isp)
        }
        if !ispMatches(isp, settings.expectedIsps) {
            return Verdict(kind: .violation, message: "You’re connected through \(isp), which isn’t one of the providers you allow.", reason: .isp)
        }
    }
    if settings.connectionProfilesEnabled {
        guard let profile = settings.activeProfile else {
            return Verdict(kind: .unknown, message: settings.automaticProfiles ? "Not exactly one connection profile fits your VPN or address." : "Choose a connection profile under Settings › Advanced.", reason: .profile)
        }
        return profileVerdict(location, profile)
    }
    return Verdict(kind: .safe, message: "You appear in \(place)" + (settings.countries.isEmpty ? ". No country is chosen yet."
                   : blocklist ? ", which isn’t one of the countries you avoid." : ", one of your countries."))
}
