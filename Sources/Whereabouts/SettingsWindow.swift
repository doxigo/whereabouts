import SwiftUI

/// The pages of Settings, by the names on screen. Everyday ones are in the sidebar, the rest open from one of those.
enum SettingsPage: String, CaseIterable {
    case rule = "Your Rule", websites = "Websites", blendIn = "Blend In", checks = "Checks", general = "General", advanced = "Advanced"
    case providers = "Internet Providers", profiles = "Connection Profiles", apps = "App Protection", firefox = "Temporary Firefox"
    case lookup = "Location Service", events = "Event Log"
    /// The page of `Monitor.settingsSite`.
    case website = "Website"
    case tryRules = "Try Your Rules"

    static let sidebar: [SettingsPage] = [.rule, .websites, .blendIn, .checks, .general, .advanced]
    /// The page in the sidebar it belongs to. For those pages, itself.
    var parent: SettingsPage { Self.sidebar.contains(self) ? self : self == .website ? .websites : self == .tryRules ? .rule : .advanced }

    var symbol: String {
        switch self {
        case .rule: "mappin.and.ellipse"
        case .websites: "globe"
        case .blendIn: "clock"
        case .checks: "checklist"
        case .general: "gearshape"
        default: "slider.horizontal.3"
        }
    }
}

struct SettingsWindow: View {
    static let size = CGSize(width: 740, height: 700)
    @Environment(Monitor.self) private var m

    var body: some View {
        let shown = m.settingsPage, top = shown.parent
        NavigationSplitView {
            List(selection: Binding(get: { top }, set: { if let page = $0 { m.settingsPage = page } })) {
                ForEach(SettingsPage.sidebar, id: \.self) { page in
                    Label { Text(page.rawValue) } icon: { Image(systemName: page.symbol).foregroundStyle(page == top ? Color.white : .homeText) }
                        .foregroundStyle(page == top ? Color.white : .primary).padding(.vertical, 3)
                        .listRowBackground(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(page == top ? Color.home : .clear).padding(.horizontal, 10))
                }
            }
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(190)
        } detail: {
            if m.settingsNeedRecovery {
                SettingsForm("Your settings can’t be read") { RecoverySettings() }
            } else {
                NavigationStack(path: Binding(get: { shown == top ? [] : [shown] }, set: { m.settingsPage = $0.last ?? top })) {
                    page(top).navigationDestination(for: SettingsPage.self, destination: page)
                }
            }
        }
        // The same when another page opens. The sidebar keeps the focus, so the arrow keys go on working there.
        .onChange(of: shown) {
            DispatchQueue.main.async { if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) } }
        }
        .textFieldStyle(.field)
        .toggleStyle(HomeSwitch())
        .disclosureGroupStyle(InlineDisclosureStyle())
        .alert("This would stop your internet", isPresented: Binding(get: { m.asking != nil }, set: { if !$0 { m.asking = nil } }), presenting: m.asking) { asking in
            Button("Change Anyway", role: .destructive, action: asking.change)
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.why) }
    }

    @ViewBuilder private func page(_ page: SettingsPage) -> some View {
        switch page {
        case .rule: RuleSettings()
        case .websites: WebsiteSettings()
        case .website: WebsiteRule(domain: m.settingsSite).id(m.settingsSite)
        case .tryRules: TryRules()
        case .blendIn: BlendInSettings()
        case .checks: CheckSettings()
        case .general: GeneralSettings()
        case .advanced: AdvancedSettings()
        case .providers: ProviderSettings()
        case .profiles: ConnectionProfileSettings()
        case .apps: AppProtectionSettings()
        case .firefox: TemporaryFirefoxSettings()
        case .lookup: LookupSettings()
        case .events: ProtectionTimelineSettings()
        }
    }
}

// MARK: - What the pages are made of

/// Violet when it's on. Everything else you can press stays plain.
struct HomeSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { Toggle(configuration).toggleStyle(.switch).tint(.home) }
}

/// A page: what it's about in large type, then its groups.
struct SettingsForm<Content: View>: View {
    @Environment(Monitor.self) private var m
    @State private var bar = scrollBarWidth()
    let title: String
    let detail: String?
    let content: Content

    init(_ title: String, _ detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        let parent = m.settingsPage.parent
        GeometryReader { room in ScrollView { VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if parent != m.settingsPage {
                    Button { m.settingsPage = parent } label: {
                        Label(parent.rawValue, systemImage: "chevron.left").labelStyle(BackLabel()).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.quiet).keyboardShortcut("[").accessibilityLabel("Back to \(parent.rawValue)").padding(.bottom, 4)
                }
                Text(title).font(.system(size: 22, weight: .bold)).tracking(-0.3).accessibilityAddTraits(.isHeader)
                if let detail { Text(detail).foregroundStyle(Color.quiet) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 30).padding(.top, 10).padding(.bottom, 6)
            Form { content }.labeledContentStyle(RoomyRow()).formStyle(.grouped).scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
        }
        // Room for a scroll bar that's always shown, also while the page is too short for one: a map you're clicking stays as it is.
        .frame(width: max(0, room.size.width - bar)).frame(maxWidth: .infinity, alignment: .leading)
        } }
        .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in bar = scrollBarWidth() }
        .scrollContentBackground(.hidden)
        .background(Color.window)
        .navigationTitle("Settings").navigationBarBackButtonHidden()
        .untitled()
    }
}

/// None for one that only shows while you scroll, as with a trackpad.
@MainActor private func scrollBarWidth() -> CGFloat {
    NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
}

/// The Form's own row, with more room above and below. Toggles and pickers are made of it too.
private struct RoomyRow: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View { LabeledContent(configuration).padding(.vertical, 4) }
}

private struct BackLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.font(.system(size: 11, weight: .semibold)); configuration.title }
    }
}

private extension View {
    /// Every page has its own heading. The window's name is only for VoiceOver and the Window menu.
    @ViewBuilder func untitled() -> some View {
        if #available(macOS 15.0, *) { toolbar(removing: .title) } else { self }
    }
}

/// A setting's name, and below it what it does.
struct Setting: View {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) { (self.title, self.detail) = (title, detail) }

    var body: some View {
        Text(title)
        Text(detail).foregroundStyle(Color.quiet)
    }
}

/// Something that needs you, and why.
struct Notice<Action: View>: View {
    let title: String
    let detail: String
    let action: Action
    init(_ title: String, _ detail: String, @ViewBuilder action: () -> Action) { (self.title, self.detail, self.action) = (title, detail, action()) }

    var body: some View {
        LabeledContent { action } label: {
            Label(title, systemImage: "exclamationmark.circle.fill").foregroundStyle(Tone.warning.textColor)
            Text(detail).foregroundStyle(Color.quiet)
        }
    }
}

extension Notice where Action == EmptyView {
    init(_ title: String, _ detail: String) { self.init(title, detail) { EmptyView() } }
}

/// What went wrong.
struct Problem: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label(text, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Tone.error.textColor).fixedSize(horizontal: false, vertical: true)
    }
}

/// The heading of a sheet. In the first section's header, so it lines up with the rows below.
struct SheetTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 17, weight: .bold)).padding(.bottom, 4) }
}

/// Only macOS can turn them back on. If it never got your answer, it also asks again.
struct TurnOnNotifications: View {
    @Environment(Monitor.self) private var m
    var body: some View {
        Button("Turn On…") { Task { await m.mayNotify() }; NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")!) }
    }
}

/// Opens in the browser.
struct WebLink: View {
    let title: String
    let url: URL
    init(_ title: String, _ url: URL) { (self.title, self.url) = (title, url) }
    var body: some View { Link(title, destination: url).foregroundStyle(Color.homeText) }
}

/// Names side by side, each with a button that takes it off the list.
struct Chips: View {
    let items: [(id: String, name: String)]
    let remove: (String) -> Void

    var body: some View {
        Flow(spacing: 6) {
            ForEach(items, id: \.id) { item in
                HStack(spacing: 2) {
                    Text(item.name).lineLimit(1)
                    RemoveButton(name: item.name) { remove(item.id) }
                }
                .padding(.leading, 11).padding(.trailing, 4)
                .background(Color.window, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14)))
            }
        }
    }
}

/// Takes one thing off a list.
struct RemoveButton: View {
    let name: String
    let remove: () -> Void

    var body: some View {
        Button(action: remove) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.quiet)
                .frame(width: 22, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \(name)")
    }
}

/// Lines of as many as fit.
struct Flow: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity, frames = frames(subviews, width)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ subviews: Subviews, _ width: CGFloat) -> [CGRect] {
        var at = CGPoint.zero, line: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if at.x > 0, at.x + size.width > width { (at.x, at.y, line) = (0, at.y + line + spacing, 0) }
            defer { (at.x, line) = (at.x + size.width + spacing, max(line, size.height)) }
            return CGRect(origin: at, size: size)
        }
    }
}
