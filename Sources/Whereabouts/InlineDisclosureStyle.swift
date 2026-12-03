import SwiftUI

struct InlineDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func toggleTransaction(reduceMotion: Bool, event: NSEvent.EventType?) -> Transaction {
        let animate = !reduceMotion && (event == .leftMouseDown || event == .leftMouseUp)
        var transaction = Transaction(animation: animate ? .timingCurve(0.23, 1, 0.32, 1, duration: 0.2) : nil)
        transaction.disablesAnimations = !animate
        return transaction
    }

    func makeBody(configuration: Configuration) -> some View {
        let expanded = Binding(get: { configuration.isExpanded }, set: { value in
            let transaction = Self.toggleTransaction(reduceMotion: reduceMotion, event: NSApp.currentEvent?.type)
            withTransaction(transaction) { configuration.isExpanded = value }
        })
        DisclosureGroup(isExpanded: expanded) {
            configuration.content
        } label: {
            configuration.label
        }
        .disclosureGroupStyle(.automatic)
    }
}
