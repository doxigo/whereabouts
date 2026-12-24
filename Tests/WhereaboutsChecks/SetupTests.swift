import Foundation
@testable import WhereaboutsCore

/// The questions of the first start, from no rule at all to one that's kept.
@MainActor func setupTests(_ check: (Bool, String) -> Void) async {
    func at(_ code: String?, _ kind: GeoKind = .safe, vpn: String? = nil) -> GeoStatus {
        GeoStatus(kind: kind, location: code.map { Location(ip: "192.0.2.1", country: Countries.name($0), countryCode: $0, isVpn: vpn != nil) }, vpnName: vpn)
    }
    let m = Monitor(settings: AppSettings(), history: [], testing: true)
    check(m.needsSetup && !m.showsSetup, "a first start calls for the setup")
    m.setup = FirstSetup()
    m.geo = at(nil, .checking)
    check(m.showsSetup && m.setupCountries.isEmpty, "nothing is chosen for you before it's known where you appear")
    m.geo = at("NO")
    check(m.setupCountries == ["NO"] && m.setupWords.detail.contains("Norway") && m.setupWords.detail.contains("VPN"), "it starts with where you appear, and mentions a VPN that may be off")
    m.geo = at("PT", vpn: "Test VPN")
    check(m.setupCountries == ["PT"], "when the VPN comes on, the choice comes along")
    m.toggleSetupCountry("GB")
    m.geo = at("NO")
    check(m.setupCountries == ["PT", "GB"], "a list you've changed stays as you left it")
    m.toggleSetupCountry("GB")
    m.keepSetupCountries()
    check(m.setup?.step == .slip && m.setupWarning?.contains("Norway") == true, "you're warned when your own answer would stop the internet")
    m.geo = at("PT")
    check(m.setupWarning == nil, "and not when it wouldn't")
    m.setup?.kept = ["CA", "DE", "JP"]
    check(!["CA", "DE", "JP"].contains(m.setupExample) && m.setupScene.place?.country == m.setupExample && m.setupScene.other?.label?.title == "Your countries",
          "the example is somewhere you haven't chosen, and the rest is all yours")
    m.setup?.kept = ["PT"]

    await m.saveSetup() // no password in a test
    check(m.setup?.failed == true && m.setup?.step == .slip && !m.settings.hasLocationRules && !m.settings.killSwitch && m.kill.error == nil,
          "without the password nothing is kept, and you can choose again")
    m.setup?.stops = false
    await m.saveSetup()
    check(m.settings.ruleMode == .allowlist && m.settings.countries == ["PT"] && !m.settings.killSwitch && m.settings.alerts.notifications && m.settings.launchAtLogin
          && m.setup?.step == .practice, "your answers become the rule")
    m.geo = at("PT")
    await m.practiceSlip()
    check(m.setup?.practicing == true && m.setupScene.mark == .warning && !m.kill.active && m.geo.kind == .safe && m.showsSetup, "the practice changes nothing real")
    m.geo = at("CA", .violation)
    check(!m.showsSetup && m.setupIsOver, "a real slip comes before the practice")
    m.geo = at("PT")
    m.update { $0.countries = ["ES"] }
    check(m.setupIsOver, "what the last page says isn't shown once the countries were changed in Settings")
    m.update { $0.countries = ["PT"]; $0.killSwitch = true }
    check(m.setupIsOver, "nor once the internet stop was")
    m.update { $0.killSwitch = false }
    check(m.showsSetup, "until then it stays")
    m.endSetup()
    check(m.setup == nil && !m.needsSetup, "with a rule there's no setup")

    let other = Monitor(settings: AppSettings(), history: [], testing: true)
    other.setup = FirstSetup()
    other.update { $0.countries = ["US"] }
    check(!other.showsSetup && other.setupIsOver, "a rule made in Settings meanwhile isn't asked for again")

    var stopping = AppSettings()
    stopping.killSwitch = true
    let late = Monitor(settings: stopping, history: [], testing: true)
    late.setup = FirstSetup(kept: ["PT"], stops: false)
    late.asRoot = { [weak late] _, _ in await MainActor.run { late?.update { $0.countries = ["ES"] }; late?.endSetup() } }
    await late.saveSetup()
    check(late.settings.countries == ["ES"] && !late.settings.killSwitch && late.setup == nil, "nor overwritten once you've entered your password")

    // The first answers count already, and the check after them is still running.
    var chosen = AppSettings()
    chosen.ruleMode = .allowlist
    chosen.countries = ["NL"]
    let again = Monitor(settings: chosen, history: [], testing: true)
    again.geo = at("PT", .violation)
    again.setup = FirstSetup(step: .slip, kept: ["NL"])
    check(again.setupWarning?.contains("Your internet stops") == true, "going back to the other answer warns you as well")
    await again.saveSetup()
    check(again.asking == nil, "and then doesn't ask in Settings, where nobody is looking")

    let copied = Monitor(settings: stopping, history: [], testing: true)
    copied.kill.needsSetup = true
    copied.setup = FirstSetup(step: .slip, kept: ["PT"])
    await copied.saveSetup() // no password in a test
    check(copied.setup?.failed == true && copied.setup?.saved == false && !copied.settings.hasLocationRules, "it doesn't promise a stop that this Mac isn't set up for")

    for (history, settingsExist, asks, what) in [([], false, true, "a new Mac gets the setup"), ([], true, false, "an earlier version's settings mean you know the app"),
                                                 ([HistoryEntry(ts: 1, status: .safe)], false, false, "so does a place it saved")] {
        let first = Monitor(settings: AppSettings(), history: history, testing: true)
        first.rememberFirstStart(settingsExist: settingsExist)
        first.rememberFirstStart(settingsExist: true) // the next start
        check(first.needsSetup == asks, what)
        UserDefaults.standard.removeObject(forKey: FirstSetup.done)
    }
}
