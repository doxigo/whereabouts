import Foundation

/// Keep geographic names like Europe/Oslo distinct even when tzdb links their clock rules to Berlin.
struct ZoneDirectory {
    static let system = ZoneDirectory()
    private var countries = [String: String]()
    private var aliases = [String: String]()
    private var spots = [String: Spot]()

    private init() {
        func rows(_ name: String) -> [Substring] {
            let data = try? String(contentsOfFile: "/usr/share/zoneinfo/\(name)", encoding: .utf8)
            return (data ?? "").split(separator: "\n")
        }
        for line in rows("zone.tab") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            guard fields.count >= 3 else { continue }
            countries[String(fields[2])] = String(fields[0])
            spots[String(fields[2])] = Self.spot(fields[1])
        }
        for line in rows("tzdata.zi") where line.first == "L" {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0] == "L" || fields[0] == "Link" else { continue }
            aliases[String(fields[2])] = String(fields[1])
        }
        if countries["Europe/Kyiv"] == "UA" { aliases["Europe/Kiev"] = "Europe/Kyiv" }
    }

    /// zone.tab's coordinates, as "+4339-07923" or with seconds, "+404251-0740023".
    private static func spot(_ text: Substring) -> Spot? {
        guard let split = text.dropFirst().firstIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        func angle(_ part: Substring, _ whole: Int) -> Double {
            func number(_ from: Int, _ count: Int) -> Double { Double(part.dropFirst(from + 1).prefix(count)) ?? 0 }
            let size = number(0, whole) + number(whole, 2) / 60 + number(whole + 2, 2) / 3600
            return part.first == "-" ? -size : size
        }
        return Spot(lat: angle(text[..<split], 2), lon: angle(text[split...], 3))
    }

    /// The city a zone is named after, for the map.
    func place(of zone: String) -> (country: String, spot: Spot)? {
        let zone = canonical(zone)
        return countries[zone].flatMap { country in spots[zone].map { (country, $0) } }
    }

    func canonical(_ zone: String) -> String {
        countries[zone] == nil ? aliases[zone] ?? zone : zone
    }

    func contains(_ zone: String, in country: String) -> Bool {
        countries[canonical(zone)] == country && TimeZone(identifier: zone) != nil
    }
}

func sameTimeZone(_ lhs: String, _ rhs: String) -> Bool {
    lhs == rhs || ZoneDirectory.system.canonical(lhs) == ZoneDirectory.system.canonical(rhs)
}

extension Location {
    var hasCoordinates: Bool {
        guard let lat, let lon else { return false }
        return (-90...90).contains(lat) && (-180...180).contains(lon)
    }

    var spot: Spot? {
        guard hasCoordinates, let lat, let lon else { return nil }
        return Spot(lat: lat, lon: lon)
    }

    var metadataIssue: String? {
        guard let countryCode, countryCode.utf8.count == 2, countryCode.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            return "Could not determine your country."
        }
        if let timeZone, !ZoneDirectory.system.contains(timeZone, in: countryCode) {
            return "The provider's time zone could not be verified for \(countryCode)."
        }
        if (lat != nil || lon != nil) && !hasCoordinates {
            return "The provider returned invalid coordinates."
        }
        return nil
    }
}

extension GeoStatus {
    var verifiedLocation: Location? {
        guard kind == .safe || kind == .violation, confirmed != false, location?.metadataIssue == nil else { return nil }
        return location
    }
}
