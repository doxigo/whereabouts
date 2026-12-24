import SwiftUI

extension Monitor {
    func pruneActivity(now: Date = Date()) {
        guard settings.retentionDays > 0, !Demo.enabled else { return }
        let cutoff = now.addingTimeInterval(-TimeInterval(settings.retentionDays) * 86_400)
        if history.contains(where: { $0.date < cutoff }) {
            history.removeAll { $0.date < cutoff }
            if !testing, let error = Store.save(history) { storageError = error }
        }
        if timeline.contains(where: { $0.date < cutoff }) {
            timeline.removeAll { $0.date < cutoff }
            timelineWriter?.submit(timeline)
        }
    }

    func resetUnreadableSettings() {
        guard settingsNeedRecovery, !testing, !Demo.enabled else { return }
        let defaults = AppSettings()
        if let message = Store.save(defaults) { storageError = message; return }
        settingsNeedRecovery = false
        storageError = nil
        update { $0 = defaults }
    }
}

/// What couldn't be read or saved, and what to do about it.
struct RecoverySettings: View {
    @Environment(Monitor.self) private var m
    @State private var confirmingReset = false

    var body: some View {
        if m.settingsError != nil || m.settingsNeedRecovery {
            Section {
                if let error = m.settingsError { Problem(error) }
                if m.settingsNeedRecovery {
                    Text("To keep your rules, repair settings.json and open Whereabouts again. Or start over with new settings.").foregroundStyle(Color.quiet)
                    HStack {
                        Button("Show Settings Folder") { NSWorkspace.shared.open(Store.dir) }
                        Button("Reset Settings…", role: .destructive) { confirmingReset = true }
                    }
                }
            }
            .alert("Replace unreadable settings?", isPresented: $confirmingReset) {
                Button("Cancel", role: .cancel) {}
                Button("Reset Settings", role: .destructive) { m.resetUnreadableSettings() }
            } message: {
                Text("Your rules and choices are gone after this. Stopping the internet will be off, and sharing with Git IP Guard on.")
            }
        }
    }
}

struct PrivacySettings: View {
    @Environment(Monitor.self) private var m
    @State private var confirmingClear = false

    var body: some View {
        Section {
            Toggle(isOn: m.binding(\.privacyMode)) {
                Setting("Privacy mode", "Checks go on, but places and events aren’t saved or shared with other tools.")
            }
            Picker("Keep recent places and events", selection: m.binding(\.retentionDays)) {
                Text("Until the list is full").tag(0)
                Text("1 day").tag(1)
                ForEach(Array(Set([7, 30, 90, m.settings.retentionDays]).filter { $0 > 1 }).sorted(), id: \.self) { days in
                    Text("\(days) days").tag(days)
                }
            }
            Button("Clear Places and Events…", role: .destructive) { confirmingClear = true }
                .disabled(m.history.isEmpty && m.timeline.isEmpty && m.timelineError == nil && m.storageError == nil)
        } header: {
            Text("Privacy")
        } footer: {
            Footer("Up to 200 places and 500 events stay on this Mac.\nA shorter time deletes what’s older right away.")
        }
        .alert("Clear all places and events?", isPresented: $confirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Places and Events", role: .destructive) {
                m.clearHistory()
                m.clearTimeline()
            }
        } message: {
            Text("This permanently deletes them from this Mac. Your rules stay.")
        }
    }
}
