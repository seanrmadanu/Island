import AppKit
import Combine
import SwiftUI

// The search and browse panels that drop below the notch, like Spotlight: a pill-shaped search field ("Search or
// Ask", with a mic), and under it a separate panel listing Island's categories, tools and settings. Typing a command
// ("turn Awareness off") runs it on Return without opening any settings.

/// The first list, before anything is typed. ⌘1–⌘4 jump to each.
enum BrowseCategory: Int, CaseIterable, Identifiable {
    case tools = 1, active, settings, island

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .tools: return "Tools"
        case .active: return "Active"
        case .settings: return "Settings"
        case .island: return "Island"
        }
    }

    var symbol: String {
        switch self {
        case .tools: return "square.grid.2x2"
        case .active: return "dot.radiowaves.left.and.right"
        case .settings: return "slider.horizontal.3"
        case .island: return "capsule"
        }
    }

    var shortcut: String { "\u{2318}\(rawValue)" }
}

/// One row in the list panel.
struct BrowseRow: Identifiable {
    enum Action {
        case category(BrowseCategory)
        case openTool(String)
        case run(IslandCommand)
        case quit
        /// Nothing matched: hand the text to `IslandHub.askFallback`, if there is one.
        case ask
        case none
    }

    let id: String
    let symbol: String
    let title: String
    /// Under the title: where a setting lives, or a short note.
    var breadcrumb: [String] = []
    var detail: String?
    /// Right-aligned and dimmed: a shortcut, a status or the current value.
    var accessory = ""
    var dimmed = false
    let action: Action
}

@MainActor
final class BrowseModel: ObservableObject {
    @Published var query = "" { didSet { if query != oldValue { selection = 0 } } }
    @Published var category: BrowseCategory? { didSet { selection = 0; query = "" } }
    @Published var selection = 0
    /// Whether to highlight the selected row: once something is typed, an arrow key pressed or a row hovered.
    @Published var showsSelection = false
    @Published private(set) var asking = false
    let hub: IslandHub
    /// Told how many rows the list shows, so the window can fit the panels.
    var onRowCount: ((Int) -> Void)?

    init(hub: IslandHub) { self.hub = hub }

    var rows: [BrowseRow] {
        let catalog = hub.commandCatalog()
        let parser = CommandParser(catalog: catalog)
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return listing(category, catalog: catalog) }

        var rows: [BrowseRow] = []
        var commands: [IslandCommand] = []
        switch parser.parse(text) {
        case .command(let c): commands = [c]
        case .choices(let cs): commands = cs
        case .none: break
        }
        // Inside a category, only that kind of row (a typed command still comes first).
        let showTools = category == nil || category == .tools || category == .active
        let showSettings = category == nil || category == .settings
        rows += commands.compactMap { commandRow($0, catalog: catalog) }
        if showTools {
            let opened = Set(commands.compactMap { if case .openTool(let id) = $0 { return id } else { return nil } })
            rows += parser.searchTools(text)
                .filter { !opened.contains($0.id) && (category != .active || $0.isOn) }
                .compactMap { toolRow($0.id) }
        }
        if showTools {
            let said = Set(commands)
            rows += parser.searchActions(text).map { IslandCommand.runAction($0.id) }.filter { !said.contains($0) }
                .compactMap { commandRow($0, catalog: catalog, accessory: "") }
        }
        if showSettings {
            let named = Set(commands.compactMap { c -> String? in
                switch c {
                case .setToggle(let id, _), .setChoice(let id, _), .setNumber(let id, _), .setText(let id, _): return id
                default: return nil
                }
            })
            rows += parser.searchSettings(text).filter { !named.contains($0.id) }.map { settingRow($0, catalog: catalog) }
        }
        if category == .island { rows += islandRows().filter { $0.title.localizedCaseInsensitiveContains(text) } }
        if rows.isEmpty {
            rows = [BrowseRow(id: "nothing", symbol: "questionmark.circle", title: "No match for \u{201C}\(text)\u{201D}",
                              detail: hub.askFallback == nil
                                ? "Try \u{201C}set a timer for 23 mins\u{201D}, \u{201C}turn Awareness off\u{201D} or \u{201C}next song\u{201D}"
                                : "Press Return to ask",
                              dimmed: true, action: hub.askFallback == nil ? .none : .ask)]
        }
        return Array(rows.prefix(BrowseLayout.maxRows))
    }

    private func listing(_ category: BrowseCategory?, catalog: CommandCatalog) -> [BrowseRow] {
        switch category {
        case nil:
            return BrowseCategory.allCases.map {
                BrowseRow(id: "cat.\($0.rawValue)", symbol: $0.symbol, title: $0.title, accessory: $0.shortcut,
                          action: .category($0))
            }
        case .tools:
            return hub.tools.compactMap { toolRow($0.id) } + hub.plannedTools.map {
                BrowseRow(id: "planned.\($0.id)", symbol: $0.symbol, title: $0.name, detail: $0.blurb,
                          accessory: $0.stage == .planned ? "Planned" : "In development", dimmed: true, action: .none)
            }
        case .active:
            let on = hub.tools.filter(\.isOn).compactMap { toolRow($0.id) }
            return on.isEmpty
                ? [BrowseRow(id: "none", symbol: "moon.zzz", title: "Nothing is on", dimmed: true, action: .none)] : on
        case .settings:
            return catalog.settings.map { settingRow($0, catalog: catalog) }
        case .island:
            return islandRows()
        }
    }

    private func toolRow(_ id: String) -> BrowseRow? {
        guard let tool = hub.tool(id) else { return nil }
        return BrowseRow(id: "tool.\(id)", symbol: tool.symbol, title: tool.name, accessory: tool.statusLine,
                         action: .openTool(id))
    }

    private func settingRow(_ s: CommandCatalog.Setting, catalog: CommandCatalog) -> BrowseRow {
        let value = hub.namedSetting(s.id)?.currentLabel ?? ""
        let symbol = hub.tool(s.toolID)?.symbol ?? "capsule"
        // A tool's setting opens its page; Island's own switch flips here.
        let action: BrowseRow.Action
        if s.toolID == Breadcrumb.islandID, case .toggle(let current) = s.kind {
            action = .run(.setToggle(s.id, !current))
        } else {
            action = .openTool(s.toolID)
        }
        return BrowseRow(id: "setting.\(s.id)", symbol: symbol, title: s.title, breadcrumb: catalog.breadcrumb(for: s),
                         accessory: value, action: action)
    }

    private func commandRow(_ c: IslandCommand, catalog: CommandCatalog, accessory: String = "\u{21A9}") -> BrowseRow? {
        guard let text = catalog.describe(c) else { return nil }
        // The tool's own glyph, like everywhere else in Island.
        let toolID: String
        switch c {
        case .openTool(let id), .setToolOn(let id, _): toolID = id
        case .setToggle(let id, _), .setChoice(let id, _), .setNumber(let id, _), .setText(let id, _):
            toolID = catalog.setting(id)?.toolID ?? ""
        case .runAction(let id): toolID = catalog.action(id)?.toolID ?? ""
        case .startTimer, .addToTimer: toolID = "timer"
        }
        let symbol = hub.tool(toolID)?.symbol ?? "capsule"
        return BrowseRow(id: "cmd.\(text.action)", symbol: symbol, title: text.action, breadcrumb: text.breadcrumb,
                         accessory: accessory, action: .run(c))
    }

    private func islandRows() -> [BrowseRow] {
        var rows: [BrowseRow] = [
            BrowseRow(id: "island.login", symbol: "power", title: "Open Island at login",
                      detail: hub.loginError, accessory: hub.launchAtLogin ? "On" : "Off",
                      action: .run(.setToggle("island.openAtLogin", !hub.launchAtLogin))),
        ]
        if let kit = hub.toolKit {
            rows.append(BrowseRow(id: "island.kit", symbol: kit.symbol, title: kit.name, accessory: kit.statusLine,
                                  action: .openTool(kit.id)))
        }
        rows.append(BrowseRow(id: "island.quit", symbol: "xmark.circle", title: "Quit Island", action: .quit))
        return rows
    }

    // MARK: Keys and clicks

    func move(_ step: Int) {
        let count = rows.count
        guard count > 0 else { return }
        if showsSelection { selection = (selection + step + count) % count } else { selection = 0 }
        showsSelection = true
    }

    func submit() {
        let list = rows
        guard list.indices.contains(selection) else { return }
        activate(list[selection])
    }

    func activate(_ row: BrowseRow) {
        switch row.action {
        case .category(let c): category = c
        case .openTool(let id): hub.openTool(fromBrowse: id)
        case .run(let c): hub.run(c)
        case .quit: NSApp.terminate(nil)
        case .ask: ask()
        case .none: break
        }
    }

    func pick(_ c: BrowseCategory) { category = c }

    /// Esc: clear what's typed, then leave the category, then close.
    func back() {
        if !query.isEmpty { query = "" } else if category != nil { category = nil } else { hub.closeBrowse() }
    }

    private func ask() {
        guard let fallback = hub.askFallback, !asking else { return }
        asking = true
        let text = query
        let catalog = hub.commandCatalog()
        Task { @MainActor in
            let result = await fallback.interpret(text, catalog: catalog)
            asking = false
            if case .command(let c) = result { hub.run(c) }
        }
    }
}

enum BrowseLayout {
    /// The most rows the list shows at once (it scrolls past that).
    static let maxRows = 8
    static let width: CGFloat = 560
    static let searchHeight: CGFloat = 62
    static let gap: CGFloat = 10
    static let rowHeight: CGFloat = 52
    static let listPadding: CGFloat = 10
    /// Room around the panels for their shadow.
    static let sideMargin: CGFloat = 32
    static let bottomMargin: CGFloat = 36

    static func listHeight(rows: Int) -> CGFloat {
        rows == 0 ? 0 : CGFloat(min(rows, maxRows)) * rowHeight + 2 * listPadding
    }

    /// The window holds just the panels showing (plus room for their shadow), so the screen around them stays
    /// clickable.
    static func windowSize(rows: Int) -> CGSize {
        CGSize(width: width + 2 * sideMargin,
               height: searchHeight + (rows > 0 ? gap + listHeight(rows: rows) : 0) + bottomMargin)
    }
}

struct BrowseView: View {
    @ObservedObject var model: BrowseModel
    @ObservedObject var hub: IslandHub
    @FocusState private var focused: Bool
    @State private var shown = false

    var body: some View {
        let rows = model.rows
        VStack(spacing: BrowseLayout.gap) {
            searchPill
            if !rows.isEmpty { list(rows) }
        }
        .frame(width: BrowseLayout.width)
        // Drops out from under the notch.
        .scaleEffect(shown ? 1 : 0.9, anchor: .top)
        .offset(y: shown ? 0 : -14)
        .opacity(shown ? 1 : 0)
        .blur(radius: shown ? 0 : 6)
        .padding(.horizontal, BrowseLayout.sideMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .onAppear {
            withAnimation(IslandContent.open) { shown = true }
            focused = true
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: rows.count)
        .onChange(of: min(rows.count, BrowseLayout.maxRows), initial: true) { _, n in model.onRowCount?(n) }
    }

    private var searchPill: some View {
        HStack(spacing: 12) {
            if let c = model.category {
                HStack(spacing: 5) {
                    Image(systemName: c.symbol)
                    Text(c.title)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(Capsule().fill(.white.opacity(0.14)))
                .onTapGesture { model.category = nil }
            }
            TextField("", text: $model.query,
                      prompt: Text(model.category.map { "Search \($0.title)" } ?? "Search or Ask")
                        .foregroundColor(.white.opacity(0.42)))
                .textFieldStyle(.plain)
                .font(.system(size: 22))
                .foregroundStyle(.white)
                .focused($focused)
                .onSubmit { model.submit() }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.delete) {
                    guard model.query.isEmpty, model.category != nil else { return .ignored }
                    model.category = nil
                    return .handled
                }
                .onExitCommand { model.back() }
                .onChange(of: model.query) { _, q in if !q.isEmpty { model.showsSelection = true } }
            if model.asking {
                ProgressView().controlSize(.small)
            }
            Button {
                focused = true
                // macOS Dictation types into the field (it asks to turn Dictation on the first time).
                NSApp.sendAction(Selector(("startDictation:")), to: nil, from: nil)
            } label: {
                Image(systemName: "mic")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Dictate")
        }
        .padding(.leading, 26)
        .padding(.trailing, 18)
        .frame(height: BrowseLayout.searchHeight)
        .background(Capsule().fill(Color.black))
        .overlay(Capsule().strokeBorder(.white.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 22, y: 10)
        .contentShape(Capsule())
        .onTapGesture { focused = true }
    }

    private func list(_ rows: [BrowseRow]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        BrowseRowView(row: row, selected: model.showsSelection && i == model.selection)
                            .id(i)
                            .onTapGesture { model.selection = i; model.activate(row) }
                            .onHover { inside in
                                if inside { model.selection = i; model.showsSelection = true }
                            }
                    }
                }
                .padding(BrowseLayout.listPadding)
            }
            .onChange(of: model.selection) { _, i in proxy.scrollTo(i) }
        }
        .frame(height: BrowseLayout.listHeight(rows: rows.count))
        .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color(white: 0.075)))
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.09), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }
}

private struct BrowseRowView: View {
    let row: BrowseRow
    let selected: Bool

    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: row.symbol)
                .font(.system(size: 21, weight: .regular))
                .foregroundStyle(.white.opacity(row.dimmed ? 0.45 : 1))
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(row.dimmed ? 0.55 : 1))
                if !row.breadcrumb.isEmpty {
                    BreadcrumbText(parts: row.breadcrumb, size: 11)
                } else if let detail = row.detail {
                    Text(detail)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            Text(row.accessory)
                .font(.system(size: 15))
                .foregroundStyle(.white.opacity(0.32))
                .lineLimit(1)
        }
        .padding(.horizontal, 22)
        .frame(height: BrowseLayout.rowHeight)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(selected ? 0.09 : 0)))
        .contentShape(Rectangle())
    }
}

// MARK: - Window

/// The browse panels' window: takes the keyboard without bringing Island to the front, like syncType's typing box.
final class BrowsePanel: NSPanel {
    let model: BrowseModel

    @MainActor
    init(hub: IslandHub, screen: NSScreen, band: CGFloat) {
        model = BrowseModel(hub: hub)
        model.query = hub.browseQuery
        hub.browseQuery = ""
        let size = BrowseLayout.windowSize(rows: BrowseCategory.allCases.count)
        top = screen.frame.maxY - band - 8
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: top - size.height,
                           width: size.width, height: size.height)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false   // the panels draw their own
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: BrowseView(model: model, hub: hub))
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        setFrame(frame, display: false)
        model.onRowCount = { [weak self] rows in self?.fit(rows: rows) }
    }

    /// The top edge stays put under the notch; the window grows or shrinks downward with the list.
    private let top: CGFloat

    private func fit(rows: Int) {
        let size = BrowseLayout.windowSize(rows: rows)
        guard abs(frame.height - size.height) > 0.5 else { return }
        setFrame(NSRect(x: frame.minX, y: top - size.height, width: size.width, height: size.height), display: true)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        MainActor.assumeIsolated { model.back() }
    }

    /// ⌘1–⌘4 pick a category; ⌘X/C/V/A/Z edit the search field (Island has no menu bar to route them).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods == .command, let n = Int(event.charactersIgnoringModifiers ?? ""), let c = BrowseCategory(rawValue: n) {
            MainActor.assumeIsolated { model.pick(c) }
            return true
        }
        if IslandPanel.sendEditShortcut(event, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// Shows the browse panels while `hub.browsing` is set, and closes them when they lose the keyboard (a click
/// anywhere else).
@MainActor
final class BrowseController {
    private let hub: IslandHub
    private var panel: BrowsePanel?
    private var bag = Set<AnyCancellable>()
    private var resignObserver: NSObjectProtocol?
    private var clickMonitor: Any?

    init(hub: IslandHub) {
        self.hub = hub
        hub.$browsing
            .removeDuplicates()
            .sink { [weak self] on in self?.update(on) }
            .store(in: &bag)
    }

    private func update(_ on: Bool) {
        if on { show() } else { hide() }
    }

    private func show() {
        guard panel == nil,
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let band = IslandMetrics(screen: screen).band
        let panel = BrowsePanel(hub: hub, screen: screen, band: band)
        self.panel = panel
        panel.orderFrontRegardless()
        panel.makeKey()
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hub.closeBrowse() }
        }
        // Any click in another app closes the panels too, even if they somehow kept the keyboard.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hub.closeBrowse() }
        }
    }

    private func hide() {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        guard let panel else { return }
        self.panel = nil
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { panel.orderOut(nil) })
    }
}
