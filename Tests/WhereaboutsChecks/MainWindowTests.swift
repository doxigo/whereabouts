import SwiftUI
@testable import WhereaboutsCore

@MainActor func mainWindowTests(_ check: (Bool, String) -> Void) async {
    answerTests(check)
    clueTests(check)
    for (ok, what) in onMainThread { check(ok, what) }
    await reconnectTests(check)
    await setupTests(check)
    placesTests(check)
    websiteTests(check)
    await askingTests(check)

    guard let atlas = try? Atlas(contentsOf: URL(fileURLWithPath: "Resources/Countries.json")) else { return check(false, "the map file loads") }
    check(atlas.countries.count > 230 && ["SG", "MT", "HK", "VA"].allSatisfy { atlas.countries[$0] != nil }, "the map has the small countries too")
    // Seen from some places the joined-up land once came out inverted, with the sea filled in.
    let size = CGSize(width: 440, height: 276), room = CGRect(x: 0, y: 64, width: 440, height: 172)
    for (country, land, sea) in [("PT", Spot(lat: 40, lon: -4), Spot(lat: 38, lon: -12)), ("SG", Spot(lat: 2.5, lon: 102.8), Spot(lat: 1.2, lon: 104.8)),
                                 ("CL", Spot(lat: -34, lon: -68), Spot(lat: -34, lon: -76)), ("FJ", Spot(lat: -17.8, lon: 178), Spot(lat: -19.5, lon: 176)),
                                 ("NZ", Spot(lat: -43.5, lon: 171), Spot(lat: -40, lon: 167))] {
        let view = Projection.close(on: country, spot: nil, in: room, atlas)
        let map = Chart(atlas, view, size: size).path(atlas.countries.values.flatMap { $0 })
        check(map.contains(view.point(land.vector), eoFill: true) && !map.contains(view.point(sea.vector), eoFill: true), "land and sea are the right way round near \(country)")
    }
    countryMapTests(atlas, check)
    for country in ["CA", "HR", "VN"] {
        let middle = atlas.middle(of: country)!, flat = Projection(center: middle.vector, scale: 1000)
        check(Path { $0.addLines(atlas.landmass(country, at: nil)!.map(flat.point)) }.contains(.zero), "the middle of \(country) is on land")
    }
    let auckland = Spot(lat: -36.9, lon: 174.8), suva = Spot(lat: -18.1, lon: 178.4), apia = Spot(lat: -13.8, lon: -171.8)
    let across = Projection.around(auckland, [Spot(lat: 38.7, lon: -9.1), apia, suva], in: room)
    check(across.map { view in [auckland, suva, apia].allSatisfy { room.insetBy(dx: -1, dy: -1).contains(view.point($0.vector)) } && view.scale > 150 } == true,
          "places on both sides of the date line are side by side, and one across the world doesn't shrink them")
    check(Projection.around(auckland, [auckland, Spot(lat: 38.7, lon: -9.1)], in: room) == nil, "a place on its own keeps its own map")
    check(Projection.around(Spot(lat: 35.7, lon: 139.7), [Spot(lat: 40.7, lon: -74)], in: room) == nil, "no map goes over the pole, with a country on its side")
    let lisbon = ZoneDirectory.system.place(of: "Europe/Lisbon")
    check(lisbon?.country == "PT" && abs((lisbon?.spot.lat ?? 0) - 38.7) < 0.2 && abs((lisbon?.spot.lon ?? 0) + 9.1) < 0.2, "a time zone has its city's place on the map")
    check(Countries.phrase("NL") == "the Netherlands" && Countries.phrase("PT") == "Portugal", "country names read right in a sentence")

    let countries: [SearchPicker.Item] = [("AS", "American Samoa", ""), ("AU", "Australia", ""), ("CA", "Canada", ""), ("CW", "Curaçao", ""),
                     ("UA", "Ukraine", ""), ("GB", "United Kingdom", ""), ("US", "United States", "")]
    func first(_ typed: String) -> String? { SearchPicker.matches(typed, in: countries).first?.id }
    check(first("Can") == "CA" && first("us") == "US" && first("UK") == "GB" && first("USA") == "US" && first("curacao") == "CW" && first("samoa") == "AS",
          "Return picks the country that was meant")
    check(first("xyz") == nil && SearchPicker.matches(" ", in: countries).count == countries.count, "the list is empty without a match and whole without a search")

    var rule = AppSettings()
    rule.countries = []
    check(ruleSentence(rule).hasPrefix("You have no rule yet."), "Settings doesn't invent a rule")
    rule.countries = ["NL"]; rule.ruleMode = .allowlist; rule.killSwitch = true; rule.alerts.notifications = true
    check(ruleSentence(rule) == "Stay in the Netherlands.\nIf you slip, stop the internet and tell me.", "the rule is said in words")
    rule.ruleMode = .blocklist; rule.killSwitch = false
    check(ruleSentence(rule) == "Stay out of the Netherlands.\nIf you slip, tell me.", "avoiding a country isn't said as staying in it")
    rule.alerts.notifications = false; rule.alerts.sound = false; rule.alerts.edgeLine = false
    rule.countries = ["PT", "NL", "DE", "AT", "CH"]
    check(ruleSentence(rule).hasPrefix("Stay out of Portugal and 4 other countries.") && ruleSentence(rule).hasSuffix("only the menu bar shows it."), "a long list is counted, and nothing is promised that's turned off")
    rule.ruleMode = .allowlist; rule.countries = ["ES", "IT", "FR", "MT"]
    check(ruleSentence(rule).hasPrefix("Stay in Spain, Italy, France, or Malta."), "short names are all there as long as they fit on a line")
    rule.countries = ["GB", "NL", "CH"]
    check(ruleSentence(rule).hasPrefix("Stay in the United Kingdom or 2 other countries."), "long ones aren't, so the map below doesn't move")
    rule.countries = ["GS", "NL", "CH"]; rule.ruleMode = .blocklist
    check(ruleSentence(rule).hasPrefix("Stay out of these 3 countries."), "nor by a name that's too long with \"other countries\" after it")
    check(!Countries.all.contains { ["EU", "EZ", "UN"].contains($0.code) }, "only places a connection can be in are offered")
}

/// The pages for websites under Settings.
@MainActor private func websiteTests(_ check: (Bool, String) -> Void) {
    let m = healthy(), lisbon = SiteRule(domain: "bank.example", locations: [SiteLocation(countryCode: "PT", country: "Portugal", city: "Lisbon")])
    var rule = SiteRule(domain: "bank.example", locations: [])
    func says(_ title: String, _ detail: String) -> Bool { siteSentence(rule, m.settings) == (title, detail) }
    check(says("bank.example\nWhere may it see you?", "Click a country on the map."), "a website without a place asks for one")

    rule.allow("PT", cities: ["Lisbon"])
    m.save(rule, for: "bank.example")
    check(m.settings.browserWatch && m.settings.siteRules == [lisbon], "the first website is watched right away, or its rule would do nothing")
    rule.killSwitch = true
    check(says("bank.example\nOnly in Lisbon.", "Anywhere else, stop the internet and tell me."), "a website's rule is said in words")
    m.update { $0.killSwitch = false }
    check(says("bank.example\nOnly in Lisbon.", "Anywhere else, tell me."), "no stop is promised while your own rule has none")
    m.update { $0.alerts.notifications = false; $0.alerts.sound = false }
    check(says("bank.example\nOnly in Lisbon.", "Anywhere else, only the menu bar shows it."), "nor to tell you when nothing does")
    m.update { $0.browserWatch = false }
    check(says("bank.example\nOnly in Lisbon.", "Watching is off, so nothing happens anywhere else."), "nor anything while websites aren't watched")

    rule.allow("NL")
    rule.allow("PT", cities: ["Lisbon", "Porto"])
    check(rule.locations.map(\.key) == ["PT|lisbon", "PT|porto", "NL|"] && rule.countries == ["PT", "NL"], "a country with more cities stays where it was on the list")
    check(rule.cities(in: "PT") == ["Lisbon", "Porto"] && rule.cities(in: "NL").isEmpty, "a country without cities counts as a whole")
    rule.allow("PT")
    check(rule.locations.map(\.key) == ["PT|", "NL|"] && siteSentence(rule, m.settings).title.hasSuffix("Only in Portugal or the Netherlands."), "and so does one that loses them")
    for code in ["GB", "CH"] { rule.allow(code) }
    check(siteSentence(rule, m.settings).title.hasSuffix("\nOnly in Portugal or 3 other places."), "a list that doesn't fit on the line is counted")

    m.save(SiteRule(domain: "tv.example", locations: rule.locations), for: "tv.example")
    rule.domain = "new.example"
    m.save(rule, for: "bank.example")
    check(m.settings.siteRules.map(\.domain) == ["new.example", "tv.example"] && !m.settings.browserWatch, "a new address keeps its place, and watching stays off once you've turned it off")
    check(["", "bank", "my bank", "my bank.com"].allSatisfy { addressProblem($0) != nil } && ["bank.example", " https://www.Bank.example/login?x=1 "].allSatisfy { addressProblem($0) == nil },
          "an address that could never match isn't taken")

    let amsterdam = SiteRule(domain: "tv.example", locations: [SiteLocation(countryCode: "NL", country: "Netherlands", city: "Amsterdam")])
    check(m.isRightPlace(for: lisbon) == true && m.isRightPlace(for: amsterdam) == false, "the list says where you'd be seen in the right place")
    for (why, right, wrong, happens) in [("something gives you away", nil, false, { $0.leak.dns.state = .leak }), ("you slipped", nil, false, { $0.geo.kind = .violation }),
                                         ("your internet is stopped", nil, nil, { $0.kill.active = true }), ("a second lookup hasn't agreed", nil, nil, { $0.geo.confirmed = false }),
                                         ("nobody knows where you are", nil, nil, { $0.geo.location = nil })] as [(String, Bool?, Bool?, (Monitor) -> Void)] {
        let m = healthy()
        happens(m)
        check(m.isRightPlace(for: lisbon) == right && m.isRightPlace(for: amsterdam) == wrong, "it never says all is right while \(why)")
    }
}

/// Changes that would stop your internet right away wait for an answer.
@MainActor private func askingTests(_ check: (Bool, String) -> Void) async {
    func guarded(_ countries: [String] = ["PT", "NL"]) -> Monitor {
        let m = healthy(countries: countries)
        m.update { $0.killSwitch = false }
        m.update { $0.killSwitch = true }
        return m
    }
    var m = guarded()
    check(m.settings.killSwitch && m.asking == nil, "in the right place nothing is asked")
    m.update { $0.countries = ["NL"] }
    check(m.settings.countries == ["PT", "NL"] && m.asking?.why.hasPrefix("You appear in Portugal, and the new rule doesn’t allow that.") == true, "taking away the country you appear in waits for an answer")
    m.asking?.change()
    check(m.settings.countries == ["NL"], "and happens if that's what you want")

    m = guarded()
    m.update { $0.countries.append("ES") }
    check(m.asking == nil && m.geo.location == nil && m.knownPlace?.countryCode == "PT", "a country more changes nothing for you")
    m.update { $0.countries.removeAll { $0 == "PT" } }
    check(m.settings.countries.contains("PT") && m.asking != nil, "a second change is asked about too, while the first is still checked")
    m.markChecking()
    m.asking = nil
    m.update { $0.countries.removeAll { $0 == "PT" } }
    check(m.asking == nil, "nothing is claimed about where you are after a network change")

    m = guarded()
    m.update { $0.ruleMode = .blocklist }
    check(m.settings.ruleMode == .allowlist && m.asking != nil, "turning the list around waits for an answer")
    m = guarded(["PT"])
    m.update { $0.countries = [] }
    check(m.settings.countries.isEmpty && m.asking == nil, "without a rule there's nothing to stop for")
    m.update { $0.countries = ["ES"] }
    check(m.asking != nil, "a first country that isn't yours waits for an answer")
    m = guarded()
    m.update { $0.ispMode = .allowlist; $0.expectedIsps = ["Somebody Else"] }
    check(m.asking?.why.hasPrefix("You’re connected through ") == true, "a provider that isn't yours says so")
    let work = ConnectionProfile(name: "Work", locations: [SiteLocation(countryCode: "NL", country: "Netherlands")], asns: [64500])
    m.update { $0.connectionProfiles = [work]; $0.activeProfileID = work.id; $0.connectionProfilesEnabled = true }
    check(m.asking?.why.hasPrefix("Your connection doesn’t fit the profile “Work”.") == true && !m.settings.connectionProfilesEnabled, "neither does a profile that doesn't fit")

    for (why, quiet) in [("the stop is off", { $0.update { $0.killSwitch = false } }), ("it's paused", { $0.pause() }),
                         ("you're online anyway", { $0.kill.reblockAt = .distantFuture }), ("it's stopped already", { $0.kill.active = true })] as [(String, (Monitor) -> Void)] {
        m = guarded()
        quiet(m)
        m.update { $0.countries = ["NL"] }
        check(m.asking == nil && m.settings.countries == ["NL"], "nothing is asked while \(why)")
    }

    // A profile that picks itself goes by the address you have now, also before a check has done so.
    var auto = work
    auto.trustedIPv4 = "192.0.2.1"
    m = guarded()
    m.update { $0.connectionProfiles = [auto]; $0.connectionProfilesEnabled = true; $0.automaticProfiles = true }
    check(m.asking?.why.hasPrefix("Your connection doesn’t fit the profile “Work”.") == true, "neither does one that picks itself")

    // Strict mode stops the internet whenever it can't tell.
    let unclear: [(String, (inout AppSettings) -> Void)] = [("without a profile to use", { $0.connectionProfilesEnabled = true }),
                                                            ("when no profile picks itself", { $0.connectionProfiles = [work]; $0.connectionProfilesEnabled = true; $0.automaticProfiles = true })]
    for (what, change) in unclear {
        m = guarded()
        m.update(change)
        check(m.asking == nil && m.settings.connectionProfilesEnabled, "without strict mode nothing stops \(what)")
        m = guarded()
        m.update { $0.strictProtection = true }
        check(m.asking == nil && m.settings.strictProtection, "nothing is asked for strict mode where you should be")
        m.update(change)
        check(m.asking?.why.hasPrefix("Whereabouts couldn’t tell") == true && !m.settings.connectionProfilesEnabled, "with it, you're asked before it stops \(what)")
        m.asking?.change()
        m.geo = GeoStatus(kind: .unknown, location: healthy().geo.location, message: "Choose a connection profile.")
        m.kill = KillSwitchStatus(active: true, held: true, verifying: true)
        check(m.answer().detail.hasPrefix("Choose a connection profile.") && m.answer().steps.last == .settings(.profiles, title: "Change Profiles…"), "and then the window says what it's waiting for")
    }

    // One lookup saw you in the wrong place, and the second one didn't. That alone doesn't stop anything.
    for (what, change) in [("not making sure first", { $0.confirmViolations = false }), ("strict mode", { $0.strictProtection = true })] as [(String, (inout AppSettings) -> Void)] {
        m = healthy(countries: ["NL"])
        m.geo.kind = .violation
        m.geo.confirmed = false
        m.update { $0.countries.append("ES") }
        check(m.asking == nil, "after a lookup that wasn't confirmed nothing is asked")
        m.update(change)
        check(m.asking?.why.hasPrefix("You may appear in Portugal, and your rule doesn’t allow that.") == true, "but \(what) would stop the internet")
    }

    // The second one only knew your provider by another name.
    m = healthy()
    m.update(anyway: true) { $0.ispMode = .allowlist; $0.expectedIsps = ["Somebody Else"] }
    m.geo = GeoStatus(kind: .violation, location: healthy().geo.location, confirmed: false)
    m.update { $0.countries = ["NL"] }
    check(m.asking?.why.hasPrefix("You may appear in Portugal, and the new rule doesn’t allow that.") == true, "an unconfirmed provider doesn't excuse a country you take away")

    m = healthy()
    m.geo = GeoStatus(kind: .unknown)
    m.update { $0.strictProtection = true }
    check(m.asking?.why.hasPrefix("Whereabouts couldn’t tell where you appear") == true && !m.settings.strictProtection, "strict mode is asked about after a check without an answer")
    m.geo = GeoStatus()
    m.asking = nil
    m.update { $0.strictProtection = true }
    check(m.asking == nil && m.settings.strictProtection, "but not while one is under way")

    // Connected, but not the way out: the profile goes by it all the same.
    let office = ConnectionProfile(name: "Office", locations: [SiteLocation(countryCode: "PT", country: "Portugal")], asns: [64500], vpnService: "Office VPN")
    m = healthy()
    m.update(anyway: true) { $0.connectionProfiles = [office]; $0.connectionProfilesEnabled = true; $0.automaticProfiles = true; $0.strictProtection = true }
    let place = Location(ip: "192.0.2.1", country: "Portugal", countryCode: "PT", isp: "Tunnel", asn: 64500)
    m.lookup = { (place, .ipWho) }
    m.geo.vpnName = "Office VPN"
    await m.checkGeo()
    check(m.geo.kind == .safe && m.geo.vpnService == "Office VPN", "a check keeps the VPN it picked a profile by")
    m.geo.vpnName = nil
    m.update { $0.alerts.sound.toggle() }
    check(m.asking == nil, "an unrelated switch asks nothing in strict mode")
    m.update { $0.connectionProfiles[0].locations = [SiteLocation(countryCode: "NL", country: "Netherlands")] }
    check(m.asking?.why.hasPrefix("Your connection doesn’t fit the profile “Office”.") == true, "a profile that no longer fits is asked about")

    m = healthy(countries: ["NL"])
    m.update { $0.killSwitch = false }
    m.geo = GeoStatus(kind: .violation, location: healthy().geo.location)
    await m.setKillSwitch(true)
    check(!m.settings.killSwitch && m.asking?.why.hasPrefix("You appear in Portugal, and your rule doesn’t allow that.") == true, "turning the stop on in the wrong place waits for an answer")
}

/// The map in setup: which country a click means.
@MainActor private func countryMapTests(_ atlas: Atlas, _ check: (Bool, String) -> Void) {
    let size = CGSize(width: 440, height: 250), top: CGFloat = 52, open = CGRect(x: 0, y: top, width: 440, height: 250 - top)
    func map(_ country: String, _ lat: Double, _ lon: Double) -> CountryShapes {
        CountryShapes(around: MapPlace(country: country, spot: Spot(lat: lat, lon: lon)), size: size, atlas)
    }
    func click(_ map: CountryShapes, _ lat: Double, _ lon: Double, off: CGFloat = 0) -> String? {
        let p = map.view.point(Spot(lat: lat, lon: lon).vector), point = CGPoint(x: p.x + off, y: p.y)
        return open.contains(point) ? map.country(at: point) : "not in sight"
    }

    let portugal = map("PT", 38.72, -9.14), you = portugal.you ?? .zero
    check(click(portugal, 40.4, -3.7) == "ES" && click(portugal, 45.8, 3) == "FR" && click(portugal, 34.5, -5.3) == "MA" && click(portugal, 40.2, -8.2) == "PT",
          "the countries around Portugal can be clicked")
    check(click(portugal, 45, -5) == nil && click(portugal, 39, -14) == nil, "a click on the sea does nothing")
    check(click(portugal, 42.55, 1.58) == "AD" && click(portugal, 42.55, 1.58, off: 4) == "AD" && click(portugal, 41.6, -0.9) == "ES",
          "a click near Andorra finds it before the big countries around it")
    check(portugal.country(at: CGPoint(x: you.x - 10, y: you.y)) == "PT", "your mark is your country, also over the sea")
    let germany = map("DE", 52.52, 13.4)
    check(click(germany, 49.77, 6.1) == "LU" && click(germany, 50.6, 4.8) == "BE", "Luxembourg can be clicked and leaves Belgium alone")
    check(click(map("MY", 3.14, 101.7), 1.35, 103.8) == "SG", "Singapore can be clicked")
    let fiji = map("FJ", -18.14, 178.44), zealand = map("NZ", -36.85, 174.76)
    check(click(fiji, -25, 134) == "AU" && click(fiji, -39, 176) == "NZ" && click(fiji, -21.2, -175.2) == "TO", "Fiji's neighbours are there on both sides of the date line")
    check(click(zealand, -17.8, 178) == "FJ" && click(zealand, -16.9, -179.9) == "FJ", "Fiji is one country across the date line")
    let gibraltar = map("GI", 36.14, -5.35)
    check(gibraltar.you.flatMap { gibraltar.country(at: $0) } == "GI" && click(gibraltar, 40.4, -3.7) == "ES", "a place the map has no shape for still has its area")
    check(CountryShapes(around: portugal.here, size: size, Atlas(lines: [], countries: [:])).country(at: you) == nil, "a missing map file leaves the map empty")

    let world = CountryShapes(around: nil, size: size, atlas)
    func far(_ lat: Double, _ lon: Double) -> String? {
        world.country(at: world.view.point(Atlas(lines: [[Spot(lat: lat, lon: lon).vector]], countries: [:]).flat.lines[0][0]))
    }
    check(far(40, -4) == "ES" && far(40, -100) == "US" && far(-12, -50) == "BR" && far(-25, 134) == "AU" && far(67, -175) == "RU" && far(65, -153) == "US" && far(-30, -30) == nil,
          "every continent can be clicked while your place isn't known")
    let known = CountryShapes(around: MapPlace(country: "PT", spot: Spot(lat: 38.72, lon: -9.14)), with: ["AU", "US", "PT"], size: CGSize(width: 510, height: 220), top: 0, atlas)
    check(known.isWorld && known.you.map { known.country(at: $0) == "PT" && known.country(at: CGPoint(x: $0.x + 9, y: $0.y)) == "ES" } == true, "on the whole world your mark leaves the country next to yours alone")
    check(world.you == nil && world.shapes.allSatisfy { $0.size < 200 }, "no country is torn at the edge of the world")

    let page = CGSize(width: 510, height: 220), lisbon = MapPlace(country: "PT", spot: Spot(lat: 38.72, lon: -9.14))
    func inSettings(_ chosen: Set<String>, _ here: MapPlace? = lisbon) -> CountryShapes { CountryShapes(around: here, with: chosen, size: page, top: 0, atlas) }
    check(inSettings(["PT", "ES", "FR"]).view == inSettings([]).view, "countries around you leave the map as it is")
    let lists: [Set<String>] = [["PT", "NL", "DE"], ["PT", "MA"], ["PT", "BR"], ["US", "CA"], ["CN", "RU"], ["JP", "US", "PT"], ["AU", "NZ", "SE"], ["ES"]]
    for list in lists {
        let map = inSettings(list), before = inSettings(list, nil)
        check(list.allSatisfy { map.middle(of: $0) != nil }, "a country from the list can be marked: \(list.sorted())")
        check(list.allSatisfy(map.shows) && map.you.map { CGRect(origin: .zero, size: page).insetBy(dx: 15, dy: 15).contains($0) } == true, "you and every country you chose are on the map: \(list.sorted())")
        check(list.allSatisfy(before.shows) && before.you == nil, "so are they while your place isn't known: \(list.sorted())")
    }

    let far = inSettings(["AE", "CY", "HK", "IL", "LU", "MC", "MT", "NL", "SG", "VA"])
    check(far.shapes.contains { $0.code == "JP" } && !far.shows("JP") && far.shows("CN"), "one island in sight isn't Japan on the map")

    // Another country's land is that country's, however many small ones are close by.
    func inside(_ lat: Double, _ lon: Double, _ chosen: Set<String> = []) -> String? {
        let map = inSettings(chosen)
        return map.country(at: map.view.point(Spot(lat: lat, lon: lon).vector), chosen)
    }
    check(inside(46.8, 8.2) == "CH" && inside(47.2, 14.8) == "AT" && inside(50.6, 4.8) == "BE" && inside(41.9, 12.45) == "IT", "a small country next door doesn't take the click")
    check(inside(41.9, 12.45, ["VA"]) == "VA", "one that you chose can be clicked again, also if it's only a dot")

    // A country you try has its mark on it, unless its middle is out of sight.
    for map in [inSettings([]), inSettings(["PT", "BR"]), CountryShapes(around: nil, size: page, top: 0, atlas)] {
        let marks = map.shapes.compactMap { shape in map.middle(of: shape.code).map { (shape, $0) } }, off = marks.filter { shape, spot in
            !shape.path.contains(spot, eoFill: true) && shape.corners.allSatisfy { hypot($0.x - spot.x, $0.y - spot.y) > (map.isWorld ? 7 : 14) }
        }
        check(marks.count > 20 && off.isEmpty, "a country's mark is on it: \(off.map(\.0.code))")
    }

    let widest = atlas.countries.keys.compactMap { Countries.name($0) }.map { MapLabel(title: $0).size }.max { $0.width < $1.width } ?? .zero
    check(stride(from: CGFloat(0), through: 440, by: 11).allSatisfy { x in
        stride(from: top, through: 250, by: 6).allSatisfy { y in
            let box = portugal.frame(for: widest, at: CGPoint(x: x, y: y))
            return open.contains(box) && !box.insetBy(dx: -4, dy: -4).contains(CGPoint(x: x, y: y))
        }
    }, "a country's name stays on the map and off the pointer")

    // Real mouse events, without a window.
    var clicked: [String] = []
    let area = CountryPointer.Area(CountryPointer(top: top, country: { portugal.country(at: $0) }, moved: { _ in }, toggle: { clicked.append($0) }))
    area.frame = CGRect(x: 0, y: 0, width: 440, height: open.height)
    let spain = Spot(lat: 40.4, lon: -3.7), sea = Spot(lat: 45, lon: -5)
    let drags: [(from: Spot, to: Spot)] = [(spain, Spot(lat: 40.9, lon: -3.2)), (spain, Spot(lat: 45.8, lon: 3)), (sea, sea)]
    for drag in drags {
        for (type, spot) in [(NSEvent.EventType.leftMouseDown, drag.from), (.leftMouseUp, drag.to)] {
            let p = portugal.view.point(spot.vector), at = area.convert(CGPoint(x: p.x, y: p.y - top), to: nil)
            guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            if type == .leftMouseDown { area.mouseDown(with: event) } else { area.mouseUp(with: event) }
        }
    }
    check(clicked == ["ES"] && !area.mouseDownCanMoveWindow, "a click with a small drag chooses the country, and the window isn't moved by the map: \(clicked)")
}

/// The list of recent places, and the map it shares.
@MainActor private func placesTests(_ check: (Bool, String) -> Void) {
    let m = healthy(countries: ["PT", "NL"]), now = Date().timeIntervalSince1970 * 1_000
    func seen(_ minutesAgo: Double, _ code: String?, _ city: String?, _ status: HistoryStatus) -> HistoryEntry {
        HistoryEntry(ts: now - minutesAgo * 60_000, countryCode: code, city: city, status: status)
    }
    func places(_ shown: PlacesShown = PlacesShown()) -> (stays: [Stay], total: Int, picked: Stay?, map: MapScene) { m.recentPlaces(shown, m.answer()) }
    check(places().stays.isEmpty && places().map == m.answer().scene, "without saved places the map stays as it is")
    m.history = [seen(0, "PT", "Lisbon", .safe), seen(14, "CA", "Toronto", .violation), seen(20, nil, nil, .unknown), seen(5_000, "NL", "Amsterdam", .safe), seen(9_000, "CA", "Toronto", .violation)]
    var closed = places().map
    closed.dots = []
    check(places().picked?.isNow == true && closed == m.answer().scene && places().map.dots.map(\.mark) == [.warning, .fine], "the map starts where you are, with one small mark for each other place")
    let slip = places().stays.first { $0.entries[0].status == .violation }!.id, picked = places(PlacesShown(picked: slip))
    check(picked.picked?.id == slip && picked.map.mark == .warning && picked.map.place?.country == "CA" && picked.map.place?.label?.title == "Toronto"
        && picked.map.place?.label?.detail != nil, "a place you weren't allowed in is marked as one, and says when it was")
    check(picked.map.dots.map(\.mark) == [.fine, .warning, .fine], "where you are now is the first to share the map with it, then what wasn't all right")
    let nowhere = places().stays.first { $0.entries[0].countryCode == nil }!.id
    check(places(PlacesShown(picked: nowhere)).picked?.isNow == true && places(PlacesShown(picked: 1)).picked?.isNow == true, "an unknown place can't be picked, and neither can one that's gone")
    m.update { $0.privacyMode = true }
    check(places().stays[0].start == nil && places().stays[1].start != nil && places().stays[1].end == nil, "in privacy mode nobody says how long you've been here, you may have been elsewhere in between")
    m.update { $0.privacyMode = false }
    let unset = healthy(countries: [])
    unset.history = m.history
    check(unset.recentPlaces(PlacesShown(), unset.answer()).map.dots.map(\.mark) == [.warning, .here], "without countries no place is called fine")
    m.systemTimeZone = "America/Toronto"
    check(places(PlacesShown(picked: slip)).picked == nil && places(PlacesShown(picked: slip)).map == m.answer().scene, "what's wrong now keeps the map to itself")
    m.systemTimeZone = "Europe/Lisbon"
    m.kill.active = true
    check(places().map == m.answer().scene && !places().stays.contains(where: \.isNow), "nobody is said to be somewhere while the internet is stopped")
    m.kill.active = false
    m.geo = GeoStatus(kind: .offline)
    check(places().map == m.answer().scene && !places().stays.contains(where: \.isNow), "nobody is said to be somewhere while they're offline")
    m.history = (0..<20).map { seen(Double($0) * 2_000, $0 % 2 == 0 ? "NL" : "CA", nil, .safe) }
    check(places().stays.count == 6 && places().total == 20 && places(PlacesShown(all: true)).stays.count == 20, "the list starts short and can show everything")
}

/// Lisbon through a VPN, with every check passed.
@MainActor private func healthy(countries: [String] = ["PT"]) -> Monitor {
    var s = AppSettings()
    s.ruleMode = .allowlist
    s.countries = countries
    s.killSwitch = true
    let m = Monitor(settings: s, history: [], testing: true)
    let exit = Location(ip: "192.0.2.1", country: "Portugal", countryCode: "PT", city: "Lisbon", isp: "Tunnel", isVpn: true, timeZone: "Europe/Lisbon")
    m.geo = GeoStatus(kind: .safe, location: exit, checkedAt: Date(), vpnName: "Test VPN")
    m.vpn = UsualVPN(name: "Test VPN")
    m.systemTimeZone = "Europe/Lisbon"
    m.systemRegion = "PT"
    m.computerName = ComputerName.Names(name: "Mac", host: "Mac")
    m.leak = LeakStatus(ipv6: ExitCheck(state: .ok, message: ""), udp: ExitCheck(state: .ok, message: ""), dns: DnsCheck(state: .ok, message: ""))
    return m
}

@MainActor private func answerTests(_ check: (Bool, String) -> Void) {
    let m = healthy()
    func says(_ title: String) -> Bool { m.answer().title == title }
    func summary() -> String { let t = Clue.title(m.clues, about: m.answer().about); return "\(t.text), \(t.count)" }
    check(says("You appear to be in Portugal") && m.answer().scene.mark == .fine && summary() == "Nothing gives you away, 6 checks", "all well says so")
    for state in [DnsState.off, .unknown, .inconclusive] {
        m.leak.dns.state = state
        check(summary() == "No giveaways so far, 5 of 6 checked", "a check that didn't answer is never counted as passed: \(state)")
    }
    m.leak.dns.state = .ok
    m.leak.udp.state = .differs
    check(m.clues.first { $0.id == .calls }?.verdict == .differs && summary() == "Video calls give you away, 6 checks", "another address for calls shows in the list")
    m.leak.udp.state = .ok

    // Each of these is worse than the ones before it, so it takes over the headline while they stay.
    let canada = Location(ip: "198.51.100.1", country: "Canada", countryCode: "CA", city: "Toronto", isp: "Provider", isVpn: false, timeZone: "America/Toronto")
    let worse: [(String, () -> Void)] = [
        ("Your region setting gives you away", { m.systemRegion = "CA" }),
        ("Your clock gives you away", { m.systemTimeZone = "America/Toronto" }),
        ("Website lookups give you away", { m.leak.dns.state = .leak }),
        ("Video calls give you away", { m.leak.udp.state = .leak }),
        ("Your connection gives you away", { m.leak.ipv6.state = .leak }),
        ("bank.example sees the wrong place", { m.site = SiteWatchStatus(state: .mismatch, host: "bank.example") }),
        ("You may appear to be in Canada", { m.geo = GeoStatus(kind: .violation, location: canada, checkedAt: Date(), confirmed: false) }),
        ("You appear to be in Canada", { m.geo.confirmed = true }),
        ("Your internet is stopped", { m.kill.active = true }),
        ("Checking before you go online", { m.kill.held = true }),
        ("Your internet may not be stopped", { m.kill.degraded = true }),
        ("Your settings can’t be read", { m.settingsNeedRecovery = true }),
    ]
    for (title, happens) in worse {
        happens()
        check(says(title) && m.answer().scene.mark != .fine, "\(title), not: \(m.answer().title)")
    }
    let unread = m.answer()
    check(unread.detail.hasPrefix("Your internet was stopped") && unread.steps.last == .goOnline(paused: false), "with the settings gone too, it still says the internet was stopped, and there's a way back online")
    m.kill = KillSwitchStatus()
    check(m.answer().steps.count == 1 && m.answer().detail.hasSuffix("nothing is checked or stopped."), "without a block, the settings are the only thing to deal with")

    let unstuck = healthy()
    unstuck.kill = KillSwitchStatus(active: true, degraded: true)
    check(unstuck.answer().title == "Your internet may still be stopped" && unstuck.answer().steps.map(\.title) == ["Go Online Anyway"], "once you're back, an uncertain stop asks you to go online, not to turn off Wi-Fi")
    unstuck.kill.degraded = false
    check(unstuck.answer().title == "Your internet may still be stopped" && !unstuck.answer().detail.contains("isn’t on your list"), "nor does a stop that's on claim that you're in the wrong place")

    let held = healthy()
    held.kill = KillSwitchStatus(active: true, held: true)
    check(held.answer().detail == "Until you appear in Portugal, your internet only works through Test VPN.", "a hold lets the VPN through, and says so")
    held.update { $0.countries.append("DE") }
    check(held.answer().detail.hasPrefix("Until you appear somewhere you allow,"), "with several countries, any of them will do")
    held.update { $0.countries = ["PT"] }
    held.kill.verifying = true
    check(held.answer().detail == "Your internet stays stopped until you appear in Portugal.", "strict protection lets nothing through")

    held.kill.verifying = false
    held.geo = GeoStatus(kind: .unknown, location: healthy().geo.location, message: "Choose a connection profile.", vpnName: "Test VPN")
    check(held.answer().title == "Can’t tell if this place is allowed"
          && held.answer().detail == "Choose a connection profile. Until that’s settled, your internet only works through Test VPN.", "a hold after waking up isn't put down to strict mode")

    let online = healthy()
    online.geo = GeoStatus(kind: .violation, location: canada, checkedAt: Date())
    online.vpn.canStart = true
    online.kill.reblockAt = Date().addingTimeInterval(100)
    var answer = online.answer()
    check(answer.steps == [.reconnect("Test VPN"), .stop(now: true)] && answer.scene.mark == .warning && answer.detail.contains("without Test VPN")
          && answer.caption == "It stops by itself in 2 minutes unless you’re back.", "going online anyway never looks fine, and says when it ends")
    online.pause()
    answer = online.answer()
    check(answer.steps.map(\.title) == ["Reconnect Test VPN", "Change Countries…"] && answer.caption == nil && answer.scene.mark == .warning && answer.rows.contains(.slip), "a pause keeps it from ending, so nothing says it will")
    online.kill = KillSwitchStatus(active: true)
    answer = online.answer()
    check(answer.steps.map(\.title) == ["Reconnect Test VPN", "Go Online Anyway"], "nor does going online last two minutes then")

    let back = healthy()
    back.kill.reblockAt = Date().addingTimeInterval(100)
    answer = back.answer()
    check(answer.steps == [.stop(now: false)] && answer.caption == "Protection comes back on by itself in 2 minutes.", "once a check passes, ending the two minutes stops nothing, and doesn't say it will")
    back.geo = GeoStatus(kind: .unknown, message: "No answer")
    check(back.answer().steps == [.check, .stop(now: false)], "nor while it can't tell where you are")
    back.update { $0.strictProtection = true }
    check(back.answer().steps == [.check, .stop(now: true)], "unless strict protection stops it then too")
    back.update { $0.strictProtection = false }
    back.geo = healthy().geo
    back.leak.dns.state = .leak
    check(back.answer().steps == [.check, .stop(now: false)], "a leak doesn't hide that protection is off")
    back.leak.dns.state = .ok
    back.storageError = "x"
    check(back.answer().rows.contains(.unsaved), "what couldn't be saved always shows")

    let unset = healthy(countries: [])
    unset.kill.needsSetup = true
    answer = unset.answer()
    check(answer.scene.mark == .here && answer.rows.contains(.slip), "without countries nothing is called fine, and a kill switch that isn't set up always shows")
}

/// The menu's first row is a view, and macOS gives those no keys by itself.
@MainActor func menuRowTests() -> [(Bool, String)] {
    autoreleasepool {
        let highlight = MenuHighlight(), row = MenuRowView(rootView: MenuHeader(monitor: healthy(), highlight: highlight, width: 310))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 310, height: 60), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = row
        var ran = 0
        row.onClick = { ran += 1 }
        let early = window.firstResponder === row
        highlight.on = true
        for (key, code) in [("\r", 36), (" ", 49), ("\u{3}", 76)] as [(String, UInt16)] {
            window.firstResponder?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                                  characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
        }
        highlight.on = false
        return [(!early, "the menu's first row isn't highlighted before you get to it"),
                (ran == 3, "Return, Space and Enter open the window from it once it's highlighted: \(ran) of 3"),
                (window.firstResponder !== row, "and the next row gets the keys after that")]
    }
}

/// Every country at once, also the ones too small to draw, and at the widths the page has while it opens: the lines across
/// a country to stay out of have to end.
@MainActor func drawingTests() -> [(Bool, String)] {
    guard let atlas = try? Atlas(contentsOf: URL(fileURLWithPath: "Resources/Countries.json")) else { return [(false, "the map file loads")] }
    let every = Set(atlas.countries.keys), here = MapPlace(country: "PT", spot: Spot(lat: 38.72, lon: -9.14))

    // In Settings, a stop comes and goes without moving the map or making the window taller.
    let m = healthy(countries: ["PT", "NL"]), window = NSWindow(contentViewController: NSHostingController(rootView: SettingsWindow().environment(m)))
    window.setContentSize(SettingsWindow.size)
    func area(in view: NSView) -> CountryPointer.Area? { view as? CountryPointer.Area ?? view.subviews.lazy.compactMap(area).first }
    func spot() -> CGRect? {
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date() + 0.05)
        window.layoutIfNeeded()
        return area(in: window.contentView!).map { $0.convert($0.bounds, to: nil) }
    }
    let before = spot()
    m.kill.active = true
    let stopped = spot()
    m.kill.active = false
    let after = spot()

    // Nor does a website's page move it, whatever you choose.
    m.settingsSite = "bank.example"
    m.settingsPage = .website
    var site = SiteRule(domain: m.settingsSite, locations: []), spots = [spot()]
    for code in ["PT", "NL", "GB", "CH"] {
        site.allow(code)
        m.save(site, for: site.domain)
        spots.append(spot())
    }
    m.update { $0.browserWatch = false }
    spots.append(spot())

    // Nor does trying your rules, whatever the answer.
    m.settingsPage = .tryRules
    var tries = [spot()]
    for code in ["ES", "PT", "GB", "NL"] {
        area(in: window.contentView!)?.pointer.toggle(code)
        tries.append(spot())
    }

    func event(_ type: NSEvent.EventType, _ count: Int) -> NSEvent {
        .mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
    }
    var clicked: [String] = []
    let map = CountryPointer.Area(CountryPointer(top: 0, country: { _ in "ES" }, moved: { _ in }, toggle: { clicked.append($0) }))
    for count in [1, 2, 1] {
        map.mouseDown(with: event(.leftMouseDown, count))
        map.mouseUp(with: event(.leftMouseUp, count))
    }
    var pressed: [Int] = []
    m.firewall = { _ in pressed[pressed.count - 1] += 1; return "inactive" }
    for count in [1, 2] {
        m.kill = KillSwitchStatus()
        m.kill.active = true
        pressed.append(0)
        NSApplication.shared.postEvent(event(.leftMouseUp, count), atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
        Answer.Step.goOnline(paused: false).run(m)
        RunLoop.main.run(until: Date() + 0.05)
    }
    let still = [(before != nil && before == stopped && before == after, "a stop that comes or goes leaves the map where it is: \([before, stopped, after])"),
                 (spots[0] != nil && spots.allSatisfy { $0 == spots[0] }, "clicking countries for a website leaves its map where it is: \(spots)"),
                 (tries[0] != nil && tries.allSatisfy { $0 == tries[0] }, "trying a country leaves the map where it is: \(tries)"),
                 (clicked == ["ES", "ES"], "a double-click on a country counts once"),
                 (pressed == [1, 0], "nor does a double-click press what comes up where a button was")]

    return still + [38, 60, 510].map { width in
        let map = CountryShapes(around: here, with: every, size: CGSize(width: width, height: 220), top: 0, atlas)
        let picture = CountryPicture(map: map, chosen: every, avoided: true, under: "VA").frame(width: width, height: 220)
        return (map.shapes.contains { $0.path.isEmpty } && ImageRenderer(content: picture).cgImage != nil, "countries to stay out of can be drawn, \(Int(width)) points wide")
    }
}

/// The list has to tell a check that's off from one that got no answer, and both from a problem.
@MainActor private func clueTests(_ check: (Bool, String) -> Void) {
    let m = healthy()
    func clue(_ id: Clue.ID) -> Clue { m.clues.first { $0.id == id }! }
    m.leak.dns.state = .off
    check(clue(.lookups).verdict == .off && clue(.lookups).fix == .settings(.checks, title: "Turn On in Settings…"), "a check that's off can be turned on from the list")
    m.leak.dns.state = .inconclusive
    let vague = clue(.lookups)
    m.leak.dns.reason = DnsCheck.differentExit
    check(vague.verdict == .unsure && clue(.lookups).verdict == .unsure && vague.note != clue(.lookups).note, "lookups that leave from somewhere else aren't put down to a vague answer")

    // With every warning off, a clock and a region that don't match aren't called right.
    m.update { $0.warnTimeZone = false; $0.warnRegion = false; $0.warnComputerName = false }
    m.systemTimeZone = "America/Toronto"
    m.systemRegion = "CA"
    m.leak = LeakStatus(ipv6: ExitCheck(state: .off, message: ""), udp: ExitCheck(state: .off, message: ""), dns: DnsCheck(state: .off, message: ""))
    check(Clue.title(m.clues, about: nil) == ("Nothing is checked", "0 of 6 checked") && m.clues.allSatisfy { $0.verdict == .off && $0.fix != nil }, "with every check off, nothing sounds checked")

    let home = healthy()
    home.geo.vpnName = nil
    home.geo.location?.isVpn = false
    home.systemRegion = "US"
    let region = home.clues.first { $0.id == .region }!
    check(region.verdict == .unsure && region.fix == nil && home.answer().scene.mark == .fine, "without a VPN your own region is no problem, and nothing asks you to change it")

}

/// A block must stay up from the press of the button until a check finds you're back.
@MainActor private func reconnectTests(_ check: (Bool, String) -> Void) async {
    check(KillSwitch.server(in: "  RemoteAddress : vpn.example.com:51820\n") == "vpn.example.com"
          && KillSwitch.server(in: "RemoteAddress : 192.0.2.1:51820") == "192.0.2.1" && KillSwitch.server(in: "RemoteAddress : [2001:db8::1]:51820") == "2001:db8::1"
          && KillSwitch.server(in: "RemoteAddress : Multiple endpoints") == nil && KillSwitch.server(in: "") == nil, "read a VPN's server")

    let away = GeoStatus(kind: .violation, location: Location(ip: "198.51.100.1", country: "Canada", countryCode: "CA", isVpn: false), checkedAt: Date(), message: "Away")
    let m = healthy()
    var list = "* (Disconnected) ID VPN \"Test VPN\""
    m.vpnControl = { _ in list }
    await m.rememberVPN(m.geo)
    await m.rememberVPN(away)
    check(m.vpn == UsualVPN(name: "Test VPN", canStart: true), "the VPN that was up when all was well can be started once it's gone")
    var other = away
    other.vpnName = "Other VPN"
    await m.rememberVPN(other)
    check(!m.vpn.canStart, "nothing to reconnect while another VPN is up")
    list = "* (Disconnected) ID VPN \"Unrelated\""
    await m.rememberVPN(away)
    check(!m.vpn.canStart, "a VPN macOS doesn't know can't be started")

    for (status, unblocked) in [("Connected", false), ("Disconnected", false), ("Disconnected", true)] {
        let m = healthy()
        var log: [String] = [], stopped = true
        m.geo = away
        m.vpn = UsualVPN(name: "Test VPN", canStart: true)
        m.kill = KillSwitchStatus(active: true, reason: "Away")
        m.verificationAddresses = { _ in ["dns:192.0.2.53"] }
        m.vpnServer = { _ in ["192.0.2.9"] }
        m.holdFirewall = { log.append("hold " + $0.joined(separator: " ")) }
        m.firewall = { log.append($0); return "active" }
        m.vpnControl = { arguments in
            log.append(arguments[0])
            stopped = stopped && m.vpn.starting && m.kill.active && m.kill.held
            if unblocked { m.kill = KillSwitchStatus(reblockAt: Date().addingTimeInterval(120)) }
            return arguments[0] == "status" ? status : ""
        }
        await m.reconnectVPN()
        check(Array(log.prefix(3)) == ["hold dns:192.0.2.53", "hold 192.0.2.9 dns:192.0.2.53", "start"], "only name lookups and the VPN's own server are let through first: \(log)")
        check(stopped || unblocked, "the block stays up the whole time")
        if unblocked {
            check(!m.kill.active && !log.contains("engage"), "going online meanwhile is left alone")
        } else if status == "Connected" {
            check(m.kill.active && m.kill.held && !m.vpn.starting && log.filter { $0 != "status" }.count == 3, "connected: stopped until a check finds you're back")
        } else {
            check(m.kill.active && !m.kill.held && log.last == "engage" && m.geo == away && m.answer().title == "Your internet is stopped"
                  && m.answer().detail == m.vpn.error, "not back: fully stopped again, with the reason and the last answer")
            m.update { $0.countries.append("ES") }
            await m.reconnectVPN()
            check(m.kill.active && m.geo.location == nil && m.knownPlace == away.location, "also after a rule change meanwhile: allowing that place still ends the stop")
            m.vpnControl = { [weak m] arguments in
                if arguments[0] == "status" { m?.update { $0.countries = ["PT", "CA"] } }
                return arguments[0] == "status" ? status : ""
            }
            await m.reconnectVPN()
            check(!m.kill.active, "allowing the place while it still tries brings the internet back too")
        }
    }
}
