import SwiftUI

/// A disclosure row whose whole header toggles it. The stock macOS style only answers to its
/// chevron, and hangs that chevron in front of the label so the label no longer lines up with
/// the rows around it. Here the label keeps the form's leading edge and the chevron sits trailing.
struct InlineDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Width the chevron and its gap take from a header, for rows that must line up with one.
    static let chevronInset: CGFloat = 20

    static func toggleTransaction(reduceMotion: Bool, event: NSEvent.EventType?) -> Transaction {
        let animate = !reduceMotion && (event == .leftMouseDown || event == .leftMouseUp)
        var transaction = Transaction(animation: animate ? .timingCurve(0.23, 1, 0.32, 1, duration: 0.2) : nil)
        transaction.disablesAnimations = !animate
        return transaction
    }

    func makeBody(configuration: Configuration) -> some View {
        Header(expanded: configuration.isExpanded, label: configuration.label) {
            let transaction = Self.toggleTransaction(reduceMotion: reduceMotion, event: NSApp.currentEvent?.type)
            withTransaction(transaction) { configuration.isExpanded.toggle() }
        }
        if configuration.isExpanded { configuration.content }
    }

    private struct Header: View {
        let expanded: Bool
        let label: Configuration.Label
        let toggle: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    label.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hovering ? .secondary : .tertiary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .frame(width: InlineDisclosureStyle.chevronInset - 8)
                        .accessibilityHidden(true)
                }
                // Reach into the row's own padding, so a click anywhere on the row lands.
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -8)
            .onHover { hovering = $0 }
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        }
    }
}
