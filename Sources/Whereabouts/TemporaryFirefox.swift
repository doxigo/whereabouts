import SwiftUI

enum FirefoxEdition: String, CaseIterable {
    case standard = "org.mozilla.firefox"
    case developer = "org.mozilla.firefoxdeveloperedition"
    case nightly = "org.mozilla.nightly"

    var title: String {
        switch self {
        case .standard: "Firefox"
        case .developer: "Firefox Developer Edition"
        case .nightly: "Firefox Nightly"
        }
    }
}

enum FirefoxDNS: String, CaseIterable {
    case quad9 = "Quad9"
    case cloudflare = "Cloudflare"

    var url: String { self == .quad9 ? "https://dns.quad9.net/dns-query" : "https://cloudflare-dns.com/dns-query" }
    var bootstrap: String { self == .quad9 ? "9.9.9.9" : "1.1.1.1" }
}

struct FirefoxOptions: Equatable {
    var edition = FirefoxEdition.standard
    var dns = FirefoxDNS.quad9
    var offerLocation = false

    func preferences(for exit: Location?) throws -> String {
        var provider = ""
        if offerLocation {
            guard let exit, exit.metadataIssue == nil, exit.timeZone != nil, exit.hasCoordinates,
                  let latitude = exit.lat, let longitude = exit.lon else {
                throw FirefoxError.noCoordinates
            }
            let data = try JSONSerialization.data(withJSONObject: [
                "location": ["lat": latitude, "lng": longitude], "accuracy": 25000
            ])
            provider = "data:application/json;base64," + data.base64EncodedString()
        }
        return """
        user_pref("browser.privatebrowsing.autostart", true);
        user_pref("browser.shell.checkDefaultBrowser", false);
        user_pref("browser.aboutwelcome.enabled", false);
        user_pref("browser.startup.homepage", "about:blank");
        user_pref("browser.newtabpage.enabled", false);
        user_pref("media.peerconnection.enabled", false);
        user_pref("network.trr.mode", 3);
        user_pref("network.trr.uri", "\(dns.url)");
        user_pref("network.trr.bootstrapAddress", "\(dns.bootstrap)");
        user_pref("network.dns.disablePrefetch", true);
        user_pref("network.prefetch-next", false);
        user_pref("network.captive-portal-service.enabled", false);
        user_pref("network.connectivity-service.enabled", false);
        user_pref("geo.enabled", \(offerLocation));
        user_pref("permissions.default.geo", \(offerLocation ? 0 : 2));
        user_pref("geo.provider.use_corelocation", false);
        user_pref("geo.provider.network.scan", false);
        user_pref("geo.wifi.scan", false);
        user_pref("geo.provider.network.url", "\(provider)");
        """
    }
}

enum FirefoxError: LocalizedError {
    case noCoordinates
    var errorDescription: String? { "No verified exit coordinates. Turn off location sharing or check the connection again." }
}

struct FirefoxProfile {
    static let root = Store.dir.appending(path: "Firefox Sessions", directoryHint: .isDirectory)
    private static let marker = ".whereabouts-session"
    let directory: URL
    var arguments: [String] { ["-no-remote", "-profile", directory.path, "-private-window", "about:blank"] }

    init(options: FirefoxOptions, exit: Location?, root: URL = Self.root) throws {
        let prefs = try options.preferences(for: exit)
        try Store.prepareDirectory(root)
        directory = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try Store.writePrivate(Data(), to: directory.appending(path: Self.marker))
            try Store.writePrivate(Data(prefs.utf8), to: directory.appending(path: "user.js"))
        } catch {
            try? remove()
            throw error
        }
    }

    func remove() throws { try FileManager.default.removeItem(at: directory) }

    static func removeAbandoned(in root: URL = Self.root) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        guard try fm.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw CocoaError(.fileReadNoPermission)
        }
        for entry in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard UUID(uuidString: entry.lastPathComponent) != nil,
                  try fm.attributesOfItem(atPath: entry.path)[.type] as? FileAttributeType == .typeDirectory,
                  fm.fileExists(atPath: entry.appending(path: marker).path) else { continue }
            try fm.removeItem(at: entry)
        }
    }
}

struct FirefoxSession {
    let profile: FirefoxProfile
    let sharedExit: Location?

    func needsLocationRefresh(for location: Location?) -> Bool {
        guard let sharedExit else { return false }
        return sharedExit.ip != location?.ip || sharedExit.lat != location?.lat || sharedExit.lon != location?.lon
    }
}

extension Monitor {
    func watchFirefoxSessions() {
        cleanUpFirefoxSessions()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                                           object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let id = app.bundleIdentifier, FirefoxEdition(rawValue: id) != nil else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if let session = self.firefoxSessions.removeValue(forKey: app.processIdentifier) {
                    self.discardFirefoxProfile(session.profile)
                }
                self.cleanUpFirefoxSessions()
            }
        }
    }

    private func cleanUpFirefoxSessions() {
        guard !sensitiveApps.preflighting, firefoxSessions.isEmpty,
              FirefoxEdition.allCases.allSatisfy({ NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).isEmpty })
        else { return }
        do { try FirefoxProfile.removeAbandoned(); firefoxCleanupError = nil }
        catch { firefoxCleanupError = "Couldn't clean up temporary Firefox profiles. Check the Firefox Sessions folder." }
    }

    func discardFirefoxProfile(_ profile: FirefoxProfile) {
        do { try profile.remove() }
        catch { firefoxCleanupError = "Couldn't remove the temporary Firefox profile. Check the Firefox Sessions folder." }
    }

    var firefoxLocationOutdated: Bool {
        firefoxSessions.values.contains { $0.needsLocationRefresh(for: geo.verifiedLocation) }
    }
}

struct TemporaryFirefoxSettings: View {
    @Environment(Monitor.self) private var monitor
    @State private var options = FirefoxOptions()
    @State private var installed: [FirefoxEdition] = []
    @State private var result: PreflightResult?

    var body: some View {
        let filter = monitor.sensitiveApps
        let selected = filter.enabled && filter.apps.contains(options.edition.rawValue)
        SettingsForm(SettingsPage.firefox.rawValue, "Opens Firefox with a new, private profile that’s deleted when you quit it.") {
            Group {
                Section {
                    if let error = monitor.firefoxCleanupError { Problem(error) }
                    if monitor.firefoxLocationOutdated { Notice("Your connection changed", "Quit temporary Firefox and open it again, so websites get the new place.") }
                    if installed.isEmpty {
                        Text("Install Firefox first. Developer Edition and Nightly work too.").foregroundStyle(Color.quiet)
                    } else {
                        Picker("Browser", selection: $options.edition) {
                            ForEach(installed, id: \.self) { Text($0.title).tag($0) }
                        }
                        Picker(selection: $options.dns) {
                            ForEach(FirefoxDNS.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        } label: { Setting("Website lookups through", "Encrypted, so your network can’t read them (DNS over HTTPS).") }
                        Toggle(isOn: $options.offerLocation) { Setting("Let websites ask where you are", "If you allow it, they get about where you appear, not where you really are.") }
                    }
                } footer: {
                    if !installed.isEmpty { Footer("Video calls may not work in it, because WebRTC is off.") }
                }
                if !installed.isEmpty {
                    Section {
                        LabeledContent {
                            Button("Check and Open") {
                                result = nil
                                let request = options
                                Task { result = await monitor.launchTemporaryFirefox(request, protected: selected) }
                            }
                            .disabled(selected && !filter.canLaunch(options.edition.rawValue))
                        } label: {
                            Text("Quit \(options.edition.title) first")
                            if let result {
                                Text(result.message).foregroundStyle(result.passed ? Color.quiet : Tone.warning.textColor)
                            } else {
                                Text(!selected ? "Everything is checked once, before it opens. App Protection doesn’t cover it after that."
                                     : filter.requirePreflight ? "App Protection covers it for as long as it’s open." : "Turn on Only if every check is fine under App Protection.").foregroundStyle(Color.quiet)
                            }
                        }
                    }
                }
            }
            .disabled(filter.preflighting || filter.busy || Demo.enabled)
        }
        .onAppear {
            installed = FirefoxEdition.allCases.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.rawValue) != nil }
            if let first = installed.first, !installed.contains(options.edition) { options.edition = first }
        }
        .onChange(of: options) { result = nil }
        .onChange(of: monitor.geo.location?.ip) { result = nil }
        .onChange(of: selected) { result = nil }
    }
}
