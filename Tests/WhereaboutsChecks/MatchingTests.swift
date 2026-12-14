@testable import WhereaboutsCore
import Foundation

@MainActor func matchingTests(_ check: (Bool, String) -> Void) async {
    let vienna = Location(ip: "192.0.2.4", countryCode: "AT", asn: 64500, timeZone: "Europe/Vienna", lat: 48.2, lon: 16.37)
    let tokyo = Location(ip: "192.0.2.5", countryCode: "JP", asn: 64500, timeZone: "Asia/Tokyo", lat: 35.7, lon: 139.7)
    var broken = vienna
    broken.timeZone = "Asia/Tokyo"
    var settings = AppSettings()
    settings.ruleMode = .allowlist
    settings.countries = ["AT", "UA", "JP"]
    settings.ipv6Check = false
    settings.udpCheck = false
    settings.dnsCheck = false
    func passes(_ location: Location, _ mac: String) -> Bool {
        PreflightReport(settings: settings, geo: GeoStatus(kind: .safe, location: location), leak: LeakStatus(),
                        zone: mac, locationCurrent: true, diagnosticsCurrent: true, firewall: KillSwitchStatus()).passed
    }
    check(passes(vienna, "Europe/Vienna") && !passes(broken, "Asia/Tokyo"), "preflight checks the country even when the clocks agree")
    check(evaluateLocation(broken, settings).kind == .unknown && alibiCover(broken) == nil,
          "a contradictory provider result cannot grant approval or produce an Alibi cover")
    let kyiv = Location(ip: "192.0.2.6", countryCode: "UA", asn: 64500, timeZone: "Europe/Kiev")
    check(passes(kyiv, "Europe/Kyiv") && sameTimeZone("Europe/Kyiv", "Europe/Kiev"), "preflight accepts IANA aliases")
    check(!sameTimeZone("Europe/Oslo", "Europe/Berlin") && !sameTimeZone("Europe/Vienna", "Europe/Paris"),
          "places with the same clock rules remain different locations")
    check(["Europe/Lisbon", "Atlantic/Azores", "Atlantic/Madeira"].allSatisfy { ZoneDirectory.system.contains($0, in: "PT") },
          "all of Portugal's zones can be used")
    check(!ZoneDirectory.system.contains("Unknown/Zone", in: "AT"), "unsupported zones cannot drive automatic changes")
    var partial = vienna
    partial.lat = nil
    check(!passes(partial, "Europe/Vienna") && alibiCover(partial) == nil, "partial coordinates fail validation")
    partial.lon = nil
    check(passes(partial, "Europe/Vienna") && alibiCover(partial) == nil, "optional coordinates can be absent without inventing a browser location")
    for (lat, lon) in [(91.0, 0.0), (-91, 0), (0, 181), (0, -181), (Double.nan, 0), (0, Double.infinity)] {
        var invalid = vienna
        invalid.lat = lat
        invalid.lon = lon
        check(!passes(invalid, "Europe/Vienna") && alibiCover(invalid) == nil, "reject invalid coordinates \(lat), \(lon)")
    }
    let api: [String: Any] = ["ip": "192.0.2.4", "country_code": "AT", "latitude": true, "longitude": 12]
    check((try? parseIpApi(api)) == nil, "booleans cannot become numeric coordinates")
    let malformed: [String: Any] = ["ip": "192.0.2.4", "country_code": "AT", "success": true, "timezone": ["id": true]]
    check((try? parseIpWho(malformed)) == nil && (try? parseIpApi(malformed)) == nil, "malformed time zones do not become missing fields")
    check((try? parseIpInfo(["ip": "192.0.2.4", "country": "AT", "loc": "1,broken,2"])) == nil, "do not collapse malformed coordinates")
    let failed = AlibiHost.lookupMessage(nil, checked: 123)
    let status = try? JSONSerialization.jsonObject(with: failed) as? [String: [String: Any]]
    check(status?["lookupStatus"]?["failed"] as? Bool == true, "Alibi can tell when a route no longer has a verified location")
    let valid = try? JSONDecoder().decode(AlibiCover.self, from: AlibiHost.lookupMessage(alibiCover(vienna), checked: 123))
    check(valid != nil && valid == alibiCover(vienna), "Alibi location updates remain backward compatible")

    let legacy = try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"matchTimeZone":true}"#.utf8))
    check(legacy?.matchRegion == true, "migrate the old combined switch")
    settings.matchTimeZone = true
    let saved = try? JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
    check(saved?.matchTimeZone == true && saved?.matchRegion == false, "time zone only survives a restart")
    let monitor = Monitor(settings: settings, history: [], testing: true)
    monitor.lookup = { (broken, .ipWho) }
    let unknown = await monitor.checkGeo()
    check(unknown.kind == .unknown && unknown.location == nil && monitor.sensitiveApps.checkedAt == nil, "invalid location has no usable evidence")
    monitor.geo = GeoStatus(kind: .safe, location: vienna)
    monitor.showPublicIP = true
    monitor.geo.checkedAt = .now
    check(monitor.showPublicIP, "unchanged exit stays revealed until hidden")
    monitor.geo = GeoStatus(kind: .safe, location: tokyo)
    check(!monitor.showPublicIP, "a new exit hides the address")
    monitor.showPublicIP = true
    monitor.markChecking()
    check(!monitor.showPublicIP, "a route change immediately hides the address")

    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let backup = directory.appending(path: "originals.json")
    var zone = "Europe/London", region = "GB", installs = 0, removals = 0
    var failRemoval = false, failZone = false, failRegion = false
    let access = SystemAccess(backup: backup, zone: { zone }, region: { region }, automatic: { false },
                              checkExit: { _, _ in .current },
                              setZone: { if !failZone { zone = $0 } }, setRegion: { if !failRegion { region = $0 }; return true },
                              install: { installs += 1 }, remove: { if failRemoval { throw CocoaError(.userCancelled) }; removals += 1 })
    func simulated(_ settings: AppSettings) -> Monitor {
        let m = Monitor(settings: settings, history: [], testing: true)
        m.systemAccess = access
        m.loadOriginals()
        m.geo = GeoStatus(kind: .safe, location: vienna)
        return m
    }
    let m = simulated(AppSettings())
    m.systemAccess.install = { throw CocoaError(.userCancelled) }
    await m.setMatching(.timeZone, enabled: true)
    check(!m.settings.matchTimeZone && m.originals == SystemOriginals() && !FileManager.default.fileExists(atPath: backup.path),
          "canceling the initial setup leaves no active setting or spurious restore")
    m.systemAccess.install = access.install
    await m.setMatching(.region, enabled: true)
    await m.syncTimeZone()
    check(region == "AT" && zone == "Europe/London" && installs == 0, "region matching needs no helper or clock change")
    await m.setMatching(.timeZone, enabled: true)
    await m.syncTimeZone()
    check(zone == "Europe/Vienna" && installs == 1, "time zone matching installs the helper once")
    m.update { $0.homeTimeZone = "America/New_York"; $0.homeRegion = "US" }
    m.geo = GeoStatus(kind: .safe, location: tokyo)
    await m.syncTimeZone()
    check(zone == "Asia/Tokyo" && region == "JP", "switch both targets on a new verified connection")
    let originals = try? SystemOriginals.load(from: backup)
    check(originals?.zone == "Europe/London" && originals?.region == "GB", "home edits and later matches never overwrite the original values")
    let attrs = try? FileManager.default.attributesOfItem(atPath: backup.path)
    check(attrs?[.posixPermissions] as? Int == 0o600, "system originals are private")
    failZone = true
    await m.setMatching(.timeZone, enabled: false)
    check(m.needsZoneRestore && !m.settings.matchTimeZone && m.timeZoneError != nil && removals == 0,
          "unverified time zone restore stops automation and preserves the helper")
    failRegion = true
    await m.setMatching(.region, enabled: false)
    check(m.needsRegionRestore && m.regionError != nil, "a successful return without a changed region retains the backup")
    let retry = simulated(m.settings)
    check(retry.needsRegionRestore && retry.needsZoneRestore, "both restore retries survive restart")
    failZone = false
    failRemoval = true
    await retry.setMatching(.timeZone, enabled: false, retry: true)
    check(zone == "Europe/London" && retry.originals.zone == nil && retry.needsZoneRestore && retry.timeZoneError != nil,
          "helper removal failure is distinct from a failed restore")
    failRemoval = false
    await retry.setMatching(.timeZone, enabled: false, retry: true)
    check(!retry.needsZoneRestore && removals == 1 && retry.originals.region == "GB", "cleanup does not discard pending region recovery")
    failRegion = false
    await retry.setMatching(.region, enabled: false, retry: true)
    check(region == "GB" && !FileManager.default.fileExists(atPath: backup.path), "forget originals only after verified restores")

    settings.matchRegion = true
    settings.homeTimeZone = "Europe/London"
    settings.homeRegion = "GB"
    zone = "Asia/Tokyo"
    region = "JP"
    let changing = simulated(settings)
    check(changing.captureOriginals() && changing.originals.zone == "Europe/London" && changing.originals.region == "GB",
          "upgrades use the saved home values even while the Mac matches an exit")
    zone = "Europe/London"
    region = "GB"
    var probes = 0
    changing.systemAccess.checkExit = { _, _ in probes += 1; return .changed }
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB" && changing.geo.kind == .checking && probes == 1,
          "an unannounced router VPN switch revokes the old approval before writing")
    changing.geo = GeoStatus(kind: .safe, location: vienna)
    changing.systemAccess.checkExit = { _, _ in probes += 1; return probes == 2 ? .current : .changed }
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB" && changing.geo.kind == .checking && probes == 3,
          "a different IP after the write rolls back the zone without applying the region")
    changing.geo = GeoStatus(kind: .safe, location: vienna)
    changing.systemAccess.checkExit = { _, _ in .unavailable }
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB" && changing.matchingVerificationError != nil,
          "a missing verification cannot change the Mac")
    changing.systemAccess.checkExit = access.checkExit
    changing.systemAccess.setZone = { [weak changing] next in
        zone = next
        if next == "Europe/Vienna" { changing?.markChecking() }
    }
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB", "losing the route during a write rolls back the clock and skips the old region")
    changing.geo = GeoStatus(kind: .violation, location: tokyo, confirmed: false)
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB", "a disputed result cannot change system settings")
    changing.geo = GeoStatus(kind: .safe, location: broken)
    await changing.syncTimeZone()
    check(zone == "Europe/London" && region == "GB", "a contradictory result cannot change system settings")
    changing.systemAccess.setZone = access.setZone
    changing.geo = GeoStatus(kind: .safe, location: vienna)
    await changing.syncTimeZone()
    check(zone == "Europe/Vienna" && region == "AT", "a fresh result resumes matching after the route changes")
    changing.systemAccess.checkExit = { _, _ in probes += 1; return .current }
    await changing.syncTimeZone()
    check(probes == 3, "an unchanged system adds no extra public IP checks")
    await changing.setMatching(.region, enabled: false)
    changing.geo = GeoStatus(kind: .safe, location: tokyo)
    await changing.syncTimeZone()
    check(zone == "Asia/Tokyo" && region == "GB", "time zone matching works independently")
    let custom = "https://geo.example.com/lookup"
    changing.update { $0.customLookupURL = custom }
    changing.geo = GeoStatus(kind: .safe, location: vienna)
    var endpoints: [String] = []
    changing.systemAccess.checkExit = { _, endpoint in endpoints.append(endpoint); return .unavailable }
    await changing.syncTimeZone()
    check(endpoints == [custom] && zone == "Asia/Tokyo", "matching verifies the selected custom provider without falling back")
    await changing.setMatching(.timeZone, enabled: false)
    check(changing.matchingVerificationError == nil && zone == "Europe/London",
          "turning matching off clears a pending verification and restores the original zone")
    try? Data("broken".utf8).write(to: backup)
    let unreadable = simulated(settings)
    await unreadable.syncTimeZone()
    check(unreadable.restoreError != nil && zone == "Europe/London" && region == "GB", "an unreadable backup prevents system changes")
}
