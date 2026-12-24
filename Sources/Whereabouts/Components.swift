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
        case .error: Color(light: 0xC4001A, dark: 0xFF6961)
        case .warning: Color(light: 0xA84300, dark: 0xFF9F0A)
        default: color
        }
    }
}

extension Color {
    /// `home` for words and small signs: on dark grey that one is too dark to read.
    static let homeText = Color(light: 0x5856D6, dark: 0xA5A3FF)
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
        .foregroundStyle(Color.quiet)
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

/// The app's text field: a white well with a hairline border, an accent ring while it has focus
/// and a red border while its value is invalid. `.roundedBorder` in a grouped form draws a grey
/// well on a grey card, which reads as disabled.
struct FieldStyle: @preconcurrency TextFieldStyle {
    var invalid = false
    var icon: String?
    var alignment = TextAlignment.leading

    @MainActor func _body(configuration: TextField<Self._Label>) -> some View {
        Chrome(invalid: invalid, icon: icon) { configuration.multilineTextAlignment(alignment) }
    }

    private struct Chrome<Field: View>: View {
        let invalid: Bool
        let icon: String?
        @ViewBuilder let field: Field
        @FocusState private var focused: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            let tint = invalid ? Tone.error.color : Color.home
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).foregroundStyle(.secondary).accessibilityHidden(true) }
                field.textFieldStyle(.plain).focused($focused)
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(shape.fill(Color(nsColor: .textBackgroundColor)))
            .overlay(shape.strokeBorder(focused || invalid ? tint : Color.primary.opacity(contrast == .increased ? 0.6 : 0.22),
                                        lineWidth: focused || invalid ? 1.5 : 1))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(focused ? 0.3 : 0), lineWidth: 3).padding(-3))
            .opacity(enabled ? 1 : 0.5)
            .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

extension TextFieldStyle where Self == FieldStyle {
    static var field: FieldStyle { FieldStyle() }
    static var searchField: FieldStyle { FieldStyle(icon: "magnifyingglass") }
}

/// A field + Add button that submits on Return.
struct AddField: View {
    let label: String
    let placeholder: String
    /// What it says now, for one that changes something instead of adding to a list.
    var now = ""
    var note: String?
    /// What's wrong with it, if anything. Then it stays in the field, and isn't added.
    var problem: (String) -> String? = { _ in nil }
    /// Ready to type into as soon as it's there, for one you asked for.
    var ready = false
    let onAdd: (String) -> Void
    @FocusState private var typing: Bool
    @State private var typed: String?
    @State private var wrong: String?
    private var text: String { typed ?? now }

    var body: some View {
        LabeledContent {
            TextField(label, text: Binding(get: { text }, set: { typed = $0 }), prompt: Text(placeholder)).labelsHidden().textFieldStyle(FieldStyle(invalid: wrong != nil)).frame(width: 200).onSubmit(submit)
                .focused($typing).task { if ready { typing = true } }
            Button(now.isEmpty ? "Add" : "Change", action: submit).disabled([now, ""].contains(value)).accessibilityLabel(now.isEmpty ? label : "Change \(label)")
        } label: {
            Text(label)
            // Not as wide as it would like to be, or the field would move below it.
            if let line = wrong ?? note { Text(line).foregroundStyle(wrong == nil ? Color.quiet : Tone.error.textColor).frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading) }
        }
        .onChange(of: text) { wrong = nil }
    }

    private var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func submit() {
        guard !value.isEmpty, value != now else { return }
        wrong = problem(value)
        if let wrong { return AccessibilityNotification.Announcement(wrong).post() }
        onAdd(value)
        typed = nil
    }
}

/// Button that opens a searchable list. Typing an item's `id` or `detail` exactly, such as a country code, also finds it.
struct SearchPicker: View {
    typealias Item = (id: String, label: String, detail: String)
    let title: String
    let prompt: String
    let items: [Item]
    let onPick: (String) -> Void
    @State private var shown = false
    @State private var query = ""

    private var results: [Item] { Self.matches(query, in: items) }

    /// The best match first, because Return takes that one: "Can" is Canada before American Samoa, "US" isn't Australia.
    static func matches(_ query: String, in items: [Item]) -> [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return items }
        let code = ["UK": "GB", "USA": "US", "UAE": "AE"][q.uppercased()] ?? q.uppercased()
        func rank(_ item: Item) -> Int? {
            if item.id.uppercased() == code || item.detail.uppercased() == code { return 0 }
            guard let found = item.label.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
            return found.lowerBound == item.label.startIndex ? 1 : 2
        }
        let ranked = items.map { ($0, rank($0)) }
        return (0...2).flatMap { place in ranked.filter { $0.1 == place }.map(\.0) }
    }

    var body: some View {
        Button(title) { query = ""; shown = true }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                VStack(spacing: 0) {
                    TextField(prompt, text: $query)
                        .textFieldStyle(.searchField)
                        .padding(8)
                        .onSubmit { if let first = results.first { pick(first.id) } }
                    List(results, id: \.id) { item in
                        Button { pick(item.id) } label: {
                            HStack {
                                Text(item.label)
                                Spacer()
                                Text(item.detail).foregroundStyle(Color.quiet)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .overlay {
                        if results.isEmpty {
                            Text(query.isEmpty ? "No items available" : "No matches for this search")
                                .foregroundStyle(Color.quiet)
                        }
                    }
                }
                .frame(width: 300, height: 340)
                // Not the look of the button that opened it.
                .font(.body).foregroundStyle(Color.primary)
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
                     items: Countries.all.filter { !exclude.contains($0.code) }.map { ($0.code, $0.name, "") },
                     onPick: onPick)
    }
}

/// Section footer, leading-aligned like System Settings.
struct Footer: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).foregroundStyle(Color.quiet).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
    }
}
