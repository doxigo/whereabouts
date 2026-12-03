import SwiftUI

enum Tone {
    case success, error, warning, neutral, loading

    var color: Color {
        switch self {
        case .success: .green
        case .error: .red
        case .warning: .orange
        case .neutral, .loading: .secondary
        }
    }

    /// For text in this tone. System orange and red are too light for text on a light menu or window
    /// (orange is under 2:1 there), so light mode gets darker values that clear 4.5:1.
    var textColor: Color {
        switch self {
        case .error: Self.text(light: 0xC4001A, dark: 0xFF6961)
        case .warning: Self.text(light: 0xA84300, dark: 0xFF9F0A)
        default: color
        }
    }

    private static func text(light: Int, dark: Int) -> Color {
        func rgb(_ v: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? rgb(dark) : rgb(light) })
    }
}

/// Colored dot + label, the status indicator used throughout.
struct StatusBadge: View {
    let tone: Tone
    let text: String

    var body: some View {
        HStack(spacing: 5) {
            if tone == .loading {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(tone.color).frame(width: 7, height: 7)
            }
            Text(text)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// A tinted notice row for kill-switch states and errors.
struct Banner<Actions: View>: View {
    let color: Color
    let icon: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions
        }
        .listRowBackground(color.opacity(0.12))
    }
}

extension Banner where Actions == EmptyView {
    init(color: Color, icon: String, text: String) {
        self.init(color: color, icon: icon, text: text) { EmptyView() }
    }
}

/// A list row with a trailing remove button.
struct RemovableRow<Content: View>: View {
    let name: String
    let onRemove: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        HStack {
            HStack { content }.frame(maxWidth: .infinity, alignment: .leading)
            Button("Remove", action: onRemove)
                .accessibilityLabel("Remove \(name)")
        }
    }
}

/// A field + Add button that submits on Return.
struct AddField: View {
    let label: String
    let placeholder: String
    let onAdd: (String) -> Void
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
            HStack {
                TextField(label, text: $text, prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                Button("Add", action: submit).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Add \(label.lowercased())")
            }
        }
    }

    private func submit() {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        onAdd(value)
        text = ""
    }
}

/// Button that opens a searchable list. Typing an item's `detail` exactly (a country code) also finds it.
struct SearchPicker: View {
    let title: String
    let prompt: String
    let items: [(id: String, label: String, detail: String)]
    let onPick: (String) -> Void
    @State private var shown = false
    @State private var query = ""

    private var results: [(id: String, label: String, detail: String)] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? items : items.filter { $0.label.lowercased().contains(q) || $0.detail.lowercased() == q }
    }

    var body: some View {
        Button(title) { query = ""; shown = true }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    TextField(prompt, text: $query)
                        .textFieldStyle(.roundedBorder)
                        .padding(8)
                        .onSubmit { if let first = results.first { pick(first.id) } }
                    List(results, id: \.id) { item in
                        Button { pick(item.id) } label: {
                            HStack {
                                Text(item.label)
                                Spacer()
                                Text(item.detail).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .overlay {
                        if results.isEmpty {
                            Text(query.isEmpty ? "No items available" : "No matches for this search")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 300, height: 340)
            }
    }

    private func pick(_ id: String) {
        onPick(id)
        shown = false
        query = ""
    }
}

struct CountryPicker: View {
    var title = "Add Country…"
    var exclude: Set<String> = []
    let onPick: (String) -> Void

    var body: some View {
        SearchPicker(title: title, prompt: "Search countries",
                     items: Countries.all.filter { !exclude.contains($0.code) }.map { ($0.code, "\(Countries.flag($0.code)) \($0.name)", $0.code) },
                     onPick: onPick)
    }
}

struct RuleLocations: View {
    let rule: SiteRule

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(rule.locations, id: \.key) { location in
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(Countries.flag(location.countryCode)).accessibilityHidden(true)
                    Text(location.label).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rule.requirement)
    }
}

/// Section footer, leading-aligned like System Settings.
struct Footer: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}
