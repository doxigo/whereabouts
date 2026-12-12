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

struct PrivacySettings: View {
    @Environment(Monitor.self) private var m
    @State private var confirmingClear = false
    @State private var confirmingReset = false

    var body: some View {
        if let error = m.settingsError {
            Section("Settings recovery") {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Tone.error.textColor)
                if m.settingsNeedRecovery {
                    Text("To keep your rules, repair settings.json and reopen Whereabouts.")
                    HStack {
                        Button("Show Settings Folder") { NSWorkspace.shared.open(Store.dir) }
                        Button("Reset Settings...", role: .destructive) { confirmingReset = true }
                    }
                }
            }
            .alert("Replace unreadable settings?", isPresented: $confirmingReset) {
                Button("Cancel", role: .cancel) {}
                Button("Reset Settings", role: .destructive) { m.resetUnreadableSettings() }
            } message: {
                Text("This replaces your saved rules and preferences with defaults. The Mac-wide kill switch will be off and local status sharing will be on.")
            }
        }
        Section {
            Toggle(isOn: m.binding(\.privacyMode)) {
                Text("Privacy mode")
                Text("Pause saving activity, recording the timeline and sharing with Git IP Guard and Alibi. Connection checks continue.")
            }
            Picker("Keep saved activity and timeline", selection: m.binding(\.retentionDays)) {
                Text("Until the entry limit").tag(0)
                Text("1 day").tag(1)
                ForEach(Array(Set([7, 30, 90, m.settings.retentionDays]).filter { $0 > 1 }).sorted(), id: \.self) { days in
                    Text("\(days) days").tag(days)
                }
            }
            Button("Clear All Activity...", role: .destructive) { confirmingClear = true }
                .disabled(m.history.isEmpty && m.timeline.isEmpty && m.timelineError == nil && m.storageError == nil)
        } header: {
            Text("Privacy and storage")
        } footer: {
            Footer("This Mac keeps up to 200 activity entries and 500 timeline events. Privacy mode keeps existing records. Shortening retention deletes older records.")
        }
        .disabled(m.settingsNeedRecovery)
        .alert("Clear all saved activity?", isPresented: $confirmingClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All Activity", role: .destructive) {
                m.clearHistory()
                m.clearTimeline()
            }
        } message: {
            Text("This permanently removes the location history and protection timeline from this Mac. Your rules stay in place.")
        }
    }
}
