import Foundation

/// Keep geographic names like Europe/Oslo distinct even when tzdb links their clock rules to Berlin.
struct ZoneDirectory {
    static let system = ZoneDirectory()
    private var countries = [String: String]()
    private var aliases = [String: String]()

    private init() {
        func rows(_ name: String) -> [Substring] {
            let data = try? String(contentsOfFile: "/usr/share/zoneinfo/\(name)", encoding: .utf8)
            return (data ?? "").split(separator: "\n")
        }
        for line in rows("zone.tab") where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t")
            if fields.count >= 3 { countries[String(fields[2])] = String(fields[0]) }
        }
        for line in rows("tzdata.zi") where line.first == "L" {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0] == "L" || fields[0] == "Link" else { continue }
            aliases[String(fields[2])] = String(fields[1])
        }
        if countries["Europe/Kyiv"] == "UA" { aliases["Europe/Kiev"] = "Europe/Kyiv" }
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
