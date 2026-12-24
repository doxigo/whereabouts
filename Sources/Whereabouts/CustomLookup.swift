import Network
import SwiftUI

func customEndpoint(_ input: String, ip: String? = nil) -> URL? {
    guard var parts = URLComponents(string: input), parts.scheme == "https",
          let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
          parts.port == nil || parts.port == 443, parts.fragment == nil, parts.query == nil else { return nil }
    if let ip {
        guard isIPAddress(ip) else { return nil }
        parts.queryItems = [URLQueryItem(name: "ip", value: ip)]
    }
    return parts.url
}

extension AppSettings {
    var lookupHosts: [String] {
        if customLookupURL.isEmpty { return exitEchoHosts + Provider.builtIns.map(\.rawValue) }
        guard let host = customEndpoint(customLookupURL)?.host(percentEncoded: false) else { return [] }
        return [host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))]
    }
}

func parseCustomLocation(_ data: Data, ip: String?) throws -> Location {
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw HTTPError(status: -2) }
    let location = try parseIpWho(json)
    guard let address = location.ip, let code = location.countryCode,
          code.count == 2, code.allSatisfy({ $0.isASCII && $0.isLetter }),
          ip.map({ address == $0 }) ?? (IPv4Address(address) != nil) else { throw HTTPError(status: -2) }
    return location
}

func customLocation(_ input: String, ip: String? = nil) async throws -> Location {
    guard let url = customEndpoint(input, ip: ip) else { throw URLError(.badURL) }
    let data = try await fetchData(url.absoluteString, allowRedirects: false)
    return try parseCustomLocation(data, ip: ip)
}

struct LookupSettings: View {
    @Environment(Monitor.self) private var monitor
    @State private var draft = ""
    private var input: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var invalid: Bool { !input.isEmpty && customEndpoint(input) == nil }

    var body: some View {
        SettingsForm(SettingsPage.lookup.rawValue, "Whereabouts asks public services where you appear. You can have it ask your own instead.") { Section {
            HStack {
                TextField("HTTPS lookup URL", text: $draft, prompt: Text(verbatim: "https://geo.example.com/lookup"))
                    .labelsHidden().textFieldStyle(FieldStyle(invalid: invalid))
                Button(input.isEmpty ? "Use Defaults" : "Save") { monitor.update { $0.customLookupURL = input } }
                    .disabled(invalid || input == monitor.settings.customLookupURL)
            }
            if invalid {
                Text("Use HTTPS on port 443 without a password, query or fragment.").foregroundStyle(Tone.error.textColor)
            }
        } header: {
            Text("Your own service")
        } footer: {
            Footer("It has to answer like ipwho.is. If it doesn’t answer, the public ones aren’t asked instead. The checks for a second address, video calls and website lookups keep using public services.")
        } }
        .onChange(of: monitor.settings.customLookupURL, initial: true) { draft = monitor.settings.customLookupURL }
    }
}
