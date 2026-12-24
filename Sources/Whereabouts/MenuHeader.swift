import SwiftUI

/// The menu's first row, which acts like an item: a view-based item gets no action from a click or a key,
/// so its view closes the menu and runs it, as AppKit does for any other item.
final class MenuRowView: NSHostingView<MenuHeader> {
    var onClick: () -> Void = {}

    private func run() {
        enclosingMenuItem?.menu?.cancelTracking()
        onClick()
    }

    override func mouseUp(with event: NSEvent) { run() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { rootView.highlight.row = self }
    }

    /// For VoiceOver the focus stays on the item, which has the label.
    override var accessibilityFocusedUIElement: Any? { enclosingMenuItem }

    /// Return, Space and Enter. The menu takes the arrows, Esc and typed letters itself.
    override func keyDown(with event: NSEvent) {
        if [36, 49, 76].contains(event.keyCode) { run() } else { super.keyDown(with: event) }
    }

    // The content can change while the menu is open (a check finishing adds an issue line), so the
    // frame follows it. SwiftUI relays out without invalidating the intrinsic size, so this watches
    // layout, and resizes on the next turn rather than mid-layout.
    override func layout() {
        super.layout()
        let fit = fittingSize
        guard fit.height != frame.height || fit.width > frame.width else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            setFrameSize(NSSize(width: max(fit.width, frame.width), height: fit.height))
        }
    }
}

@MainActor @Observable final class MenuHighlight {
    /// The focus comes and goes with it. Keys only reach a view that has the focus, but a row that has it
    /// from the start is highlighted as soon as the menu opens.
    var on = false { didSet { row?.window?.makeFirstResponder(on ? row : nil) } }
    @ObservationIgnored weak var row: NSView?
}

/// The menu's first row: the window's sentence, with its mark but not its map. The menu is glass, so any box or
/// filled-in land glares as soon as something dark or bright is behind it.
struct MenuHeader: View {
    /// Read in `body`, so the header follows the monitor while the menu is open instead of
    /// showing what it was when the menu opened.
    let monitor: Monitor
    let highlight: MenuHighlight
    let width: CGFloat

    var body: some View {
        let answer = monitor.answer()
        HStack(alignment: .top, spacing: 10) {
            // Level with the first two lines, however many there are. The words say it too, so VoiceOver skips it.
            mark(answer.scene.mark).font(.system(size: 22, weight: .medium)).frame(width: 22, height: 22).padding(.top, 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(answer.title).font(.system(size: 14, weight: .semibold))
                // As strong as the items' own words: a gray that reads well on white glass is lost on gray glass.
                Text(answer.detail).font(.system(size: 12))
                // When it stops again by itself.
                if monitor.kill.suppressed, let caption = answer.caption { Text(caption).font(.system(size: 12)) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        // The highlight takes some contrast away, so the words get stronger on it, as the other items' do.
        .foregroundStyle(highlight.on ? Color(nsColor: .textColor) : .primary)
        // On the same edges as the items' words and the lines between them.
        .padding(.horizontal, 16).padding(.vertical, 13)
        .frame(minWidth: width, idealWidth: width, maxWidth: .infinity, alignment: .leading)
        // It leads somewhere, so it's highlighted like the other items.
        .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.quaternary).padding(.horizontal, 3).opacity(highlight.on ? 1 : 0) }
    }

    /// Calm is an outline in the color of the words. Only an alarm is solid and brings color: it's the map's own mark,
    /// whose ring sets it off from any glass.
    @ViewBuilder private func mark(_ mark: MapMark?) -> some View {
        switch mark {
        case .warning?, .stopped?: MarkView(kind: mark!).scaleEffect(26 / 30)
        case .fine?: Image(systemName: "checkmark.circle")
        case .here?: Image(systemName: "smallcircle.filled.circle")
        case nil: Image(systemName: "circle.dashed")  // nothing to say about a place yet
        }
    }
}
