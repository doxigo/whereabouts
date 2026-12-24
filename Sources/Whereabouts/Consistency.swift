import AppKit
import SystemConfiguration

// Consistency warnings: a site can compare what the Mac reports (time zone,
// region) with where the connection appears to be, so a mismatch gives a VPN
// away. These only point it out; nothing here changes the system.

enum ConsistencyKind: String, CaseIterable { case timeZone, automaticZone, region, computerName }

/// Which one, only. `Monitor.clues` has the words, for the window and the notification.
struct ConsistencyWarning: Equatable {
    var kind: ConsistencyKind
}

/// What the Mac says about itself, next to the connection.
struct MacFacts {
    var timeZone: String
    /// "Set time zone automatically using your current location".
    var automaticZone: Bool
    var region: String?
    /// The names every network sees, and the words of the account's own name.
    var computerName = ComputerName.Names()
    var ownerWords: [String] = []
}

/// `alibiPlace`: the place Alibi has the Mac's clock on, while Match time zone follows it.
func consistencyWarnings(location: Location?, onVpn: Bool, mac: MacFacts, settings s: AppSettings, matchFailing: Bool,
                         alibiPlace: AlibiWish? = nil, regionFailing: Bool = false) -> [ConsistencyWarning] {
    var warnings: [ConsistencyWarning] = []
    // A working Match time zone corrects the zone within the same check, so only a stuck one counts.
    let matchHandles = s.matchTimeZone && !matchFailing && !mac.automaticZone
    // Unless it's matching Alibi's place, and that's somewhere the connection isn't: the Mac does
    // what was asked, and a site can still compare the two. A place whose locale names no country
    // (a custom zone, say) goes by its zone against the exit's.
    if s.warnTimeZone, matchHandles, let place = alibiPlace, let zone = place.zone, let loc = location {
        let elsewhere: Bool
        if let country = place.country, let code = loc.countryCode { elsewhere = country.uppercased() != code.uppercased() }
        else if let exit = loc.timeZone { elsewhere = !sameTimeZone(exit, zone) }
        else { elsewhere = false }
        if elsewhere { warnings.append(ConsistencyWarning(kind: .timeZone)) }
    }
    if s.warnTimeZone, onVpn, !matchHandles, let loc = location, let exit = loc.timeZone, !sameTimeZone(exit, mac.timeZone) {
        warnings.append(ConsistencyWarning(kind: .timeZone))
    }
    // Harmless without a VPN; with one, macOS keeps putting the real zone back.
    if s.warnAutomaticZone, mac.automaticZone, onVpn || s.matchTimeZone {
        warnings.append(ConsistencyWarning(kind: .automaticZone))
    }
    if s.warnRegion, onVpn, !s.matchRegion || regionFailing, let code = location?.countryCode, let region = mac.region, region.uppercased() != code.uppercased() {
        warnings.append(ConsistencyWarning(kind: .region))
    }
    // Not about the connection: the router and the devices on any network see it, VPN or not.
    let names = [mac.computerName.name, mac.computerName.host].compactMap { $0 }
    if s.warnComputerName, names.contains(where: { ComputerName.mentions($0, mac.ownerWords) }) {
        warnings.append(ConsistencyWarning(kind: .computerName))
    }
    return warnings
}

func zoneName(_ zone: String) -> String { zone.replacingOccurrences(of: "_", with: " ") }

/// The warnings worth a notification: ones that weren't showing last time.
/// A failed lookup says nothing about the connection, so it forgets nothing —
/// otherwise every blip would re-notify.
func newWarnings(_ current: [ConsistencyWarning], announced: inout Set<ConsistencyKind>) -> [ConsistencyWarning] {
    announced.formIntersection(current.map(\.kind))
    return current.filter { announced.insert($0.kind).inserted }
}

extension Monitor {
    var consistency: [ConsistencyWarning] {
        let loc = geo.verifiedLocation
        let blocked = matchingVerificationError != nil || restoreError != nil || storageError != nil
        let mac = MacFacts(timeZone: systemTimeZone, automaticZone: systemAccess.automatic(),
                           region: systemRegion,
                           computerName: computerName, ownerWords: ComputerName.ownerWords)
        return consistencyWarnings(location: loc, onVpn: followsConnectionZone(location: loc, vpnName: geo.vpnName), mac: mac,
                                   settings: settings, matchFailing: blocked || timeZoneError != nil, alibiPlace: alibiPlace,
                                   regionFailing: blocked || regionError != nil)
    }

    /// Notifies once when a warning appears; the main window shows it for as long as it lasts.
    func announceWarnings() {
        // In the wrong place, that's the news. Whatever still doesn't match once you're back comes up then.
        // The same goes for what can't be told yet: before the first check, or during a pause.
        guard geo.kind != .violation, geo.location != nil, pausedUntil == nil else { return }
        // The computer name doesn't come and go, so a notification would only repeat at every launch.
        let new = newWarnings(consistency, announced: &warningAlertKinds).map(\.kind).filter { $0 != .computerName }
        guard !new.isEmpty else { return }
        log.info("Consistency warning: \(new.map(\.rawValue).joined(separator: ", "))")
        // Both warnings about the clock are one row in the window, and one message here.
        let ids: [Clue.ID] = (new == [.region] ? [] : [.clock]) + (new.contains(.region) ? [.region] : [])
        var words = giveawayWords(ids)
        if ids == [.clock], !consistency.contains(where: { $0.kind == .timeZone }) { words.title = "Your clock could give you away" }
        notify(words.title, words.body)
    }
}

// MARK: - Computer name

/// The Mac's name: "Alice's MacBook Pro" in AirDrop and file sharing, and its Bonjour form
/// (Alices-MacBook-Pro.local) on the local network and in the DHCP request to the router.
enum ComputerName {
    struct Names: Equatable {
        var name: String?
        var host: String?
    }

    static func current() -> Names {
        Names(name: SCDynamicStoreCopyComputerName(nil, nil) as String?, host: SCDynamicStoreCopyLocalHostName(nil) as String?)
    }

    /// The words of the account's full and short name that a computer name would give away.
    static var ownerWords: [String] { words(NSFullUserName()) + words(NSUserName()) }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 }
    }

    /// Whether `name` has one of `owner`'s words in it, possessive or not: "Alice's MacBook", "Alices-MacBook".
    // ponytail: whole words only, so a name inside another word ("Mac" in "MacBook") never counts.
    static func mentions(_ name: String, _ owner: [String]) -> Bool {
        words(name).contains { word in owner.contains { word == $0 || word == $0 + "s" } }
    }

    /// `name` without the owner's words: "Alice's MacBook Pro" → "MacBook Pro".
    static func suggestion(_ name: String?, _ owner: [String]) -> String {
        let kept = (name ?? "").split(whereSeparator: { $0 == " " || $0 == "-" }).filter { !mentions(String($0), owner) }
        return kept.isEmpty ? "Mac" : kept.joined(separator: " ")
    }

    /// The Bonjour name macOS would make of `name`: letters, digits and single hyphens.
    static func hostName(_ name: String) -> String {
        let parts = name.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        return parts.isEmpty ? "Mac" : String(parts.joined(separator: "-").prefix(63))
    }

    static func renameScript(_ name: String) -> String {
        """
        #!/bin/bash
        /usr/sbin/scutil --set ComputerName \(Privileged.q(name)) && /usr/sbin/scutil --set LocalHostName \(Privileged.q(hostName(name)))
        """
    }
}

extension Monitor {
    func refreshComputerName() {
        guard !Demo.enabled else { return }
        let names = ComputerName.current()
        if names != computerName { computerName = names }
    }

    /// Asks for the admin password once; both names change, as they do in System Settings › Sharing.
    func renameComputer(_ name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !Demo.enabled else { return }
        do {
            try await Privileged.run(ComputerName.renameScript(name), prompt: "Whereabouts needs your admin password to rename this Mac.")
            renameError = nil
        } catch {
            if !Privileged.isUserCanceled(error) {
                log.error("Rename failed: \(error.localizedDescription)")
                renameError = "Couldn't rename this Mac. Try System Settings › General › Sharing."
            }
        }
        refreshComputerName()
    }
}
