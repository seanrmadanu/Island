import AppKit
import Combine
import SwiftUI

/// Notch size and the island's size in each state.
struct IslandMetrics: Equatable {
    let hasNotch: Bool
    /// The camera notch (or, without one, a small sliver at the top center).
    let notch: CGSize

    static let width: CGFloat = 660
    static let toolHeight: CGFloat = 360
    /// The window is big enough for the largest state plus room for the shadow.
    static let margin: CGFloat = 30

    /// How close the pointer has to come to the notch for the island to open, in points: the same reach to the
    /// sides and below, so the pointer doesn't have to land exactly on the notch. The one number to tune: larger
    /// opens from further away, but also when reaching for things just under the menu bar (browser tabs).
    static let hoverRadius: CGFloat = 24

    /// Whether `p` is within `radius` of the notch rectangle `notch` (both in screen points). The area is the notch
    /// grown by `radius` with rounded corners. Above the notch counts as on it, since the pointer stops at the top edge.
    static func isNear(_ p: CGPoint, notch: CGRect, radius: CGFloat = hoverRadius) -> Bool {
        guard p.y <= notch.maxY + 2 else { return false }
        let dx = max(notch.minX - p.x, 0, p.x - notch.maxX)
        let dy = max(notch.minY - p.y, 0)
        return dx * dx + dy * dy <= radius * radius
    }

    init(screen: NSScreen) {
        var size = CGSize.zero
        if screen.safeAreaInsets.top > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            size = CGSize(width: screen.frame.width - left.width - right.width, height: screen.safeAreaInsets.top)
        }
        self.init(notch: size)
    }

    /// `notch` is the camera notch's size, or zero on a screen without one.
    init(notch size: CGSize) {
        hasNotch = size.width > 0 && size.height > 0
        notch = hasNotch ? size : CGSize(width: 190, height: 26)
    }

    /// Height of the black band beside the camera. Content starts below it.
    var band: CGFloat { notch.height }

    /// `media` is how many music/video sources are listed: the first two are big cards, the rest small rows.
    /// Width of each side piece of the closed island while music plays.
    var ear: CGFloat { notch.height + 12 }

    /// The island's bottom corner radius when open, and the inset from its border to the content. Cards inside use
    /// `cardRadius`, so their corners run parallel to the island's (concentric), all with continuous corners.
    static let corner: CGFloat = 26
    static let inset: CGFloat = 14
    static let cardRadius: CGFloat = corner - inset
    /// Space between the top band (beside the camera) and the content.
    static let contentTop: CGFloat = 6
    /// The clock column on Home: the time card, a gap, the weather card. The island is never shorter than this, so the
    /// weather can't slide under the clock when nothing is playing.
    static let timeCard: CGFloat = 62
    static let clockColumn: CGFloat = timeCard + 8 + 78

    /// `wideAlert`: the alert shows a breadcrumb (a confirmation from a typed command), which needs more room.
    /// `notes`: how many notifications there are (the Notifications page grows to fit them).
    func size(for display: IslandHub.Display, media: Int, gifRow: Bool = false, tools: Int = 0,
              wideAlert: Bool = false, notes: Int = 0) -> CGSize {
        switch display {
        case .collapsed:
            return hasNotch ? notch : CGSize(width: notch.width, height: 0)
        case .compact:
            return CGSize(width: notch.width + 2 * ear, height: notch.height)
        case .alert:
            return CGSize(width: max(notch.width + 150, wideAlert ? 480 : 400), height: band + 62)
        case .page(.home):
            // One card in front of a stack (cards behind peek out a little), then the GIF row. The media
            // column swipes through sources and the Active column scrolls, so neither makes the island grow.
            let card: CGFloat = media > 1 ? 74 + 2 * 5 : 74   // front card plus its row of dots when there are several
            let gifs: CGFloat = gifRow && media > 0 ? SongGifRow.height + 8 : 0
            let columns = max(Self.clockColumn, media > 0 ? card + gifs : 0)
            return CGSize(width: Self.width, height: band + Self.contentTop + columns + Self.inset)
        case .page(.notifications):
            let rows = CGFloat(min(max(notes, 1), 9))
            return CGSize(width: Self.width, height: band + Self.contentTop + rows * 34 + Self.inset)
        case .page(.lyrics):
            return CGSize(width: Self.width, height: band + Self.contentTop + LyricsMetrics.height + Self.inset)
        case .page(.tool):
            return CGSize(width: Self.width, height: band + Self.toolHeight)
        }
    }

    /// The equalizer bars on the right of the closed island (click them for lyrics), in screen coordinates.
    func barsRect(on screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.midX + notch.width / 2, y: screen.frame.maxY - notch.height, width: ear, height: notch.height)
    }

    var windowSize: CGSize {
        CGSize(width: Self.width + 2 * Self.margin, height: band + Self.toolHeight + Self.margin)
    }
}

/// Owns the island window: places it over the notch, expands it when the pointer hovers the
/// notch, and lets clicks through everywhere except the island itself.
@MainActor
final class IslandWindowController {
    private let hub: IslandHub
    private var panel: IslandPanel?
    private var metrics: IslandMetrics?
    private var screen: NSScreen?
    private var timer: Timer?
    private var enteredAt: Date?
    private var leftAt: Date?
    /// Whether this hover already showed "Island is in use" (shown again only after the pointer leaves).
    private var shownHeldThisHover = false
    private var bag = Set<AnyCancellable>()
    private var browse: BrowseController?
    private var clickMonitor: Any?
    private var allSpaces: AllSpaces?

    init(hub: IslandHub) {
        self.hub = hub
    }

    func start() {
        build()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.build() }
            .store(in: &bag)
        // 20 checks a second. Reading the pointer position costs next to nothing.
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.01
        RunLoop.main.add(t, forMode: .common)
        timer = t
        browse = BrowseController(hub: hub)
        // A click in another app lets go of a tool page opened from the browse panels (see `keepOpenUntilVisited`).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.hub.keepOpenUntilVisited == true { self?.hub.keepOpenUntilVisited = false }
            }
        }
    }

    /// The built-in screen with the notch; otherwise the main screen.
    private static func islandScreen() -> NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func build() {
        guard let screen = Self.islandScreen() else { return }
        let metrics = IslandMetrics(screen: screen)
        if metrics == self.metrics, screen.frame == self.screen?.frame, panel != nil { return }
        self.metrics = metrics
        self.screen = screen
        panel?.orderOut(nil)

        let size = metrics.windowSize
        let frame = NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
                           width: size.width, height: size.height)
        let panel = IslandPanel(frame: frame)
        let root = IslandRootView(hub: hub, volumes: hub.volumes, nowPlaying: hub.nowPlaying, metrics: metrics)
        let host = ClickThroughHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        // Its own space above all others, so it doesn't blink out while you swipe between desktops.
        if allSpaces == nil { allSpaces = AllSpaces() }
        allSpaces?.hold(panel)
        self.panel = panel
    }

    /// The island's current target rectangle, in screen coordinates.
    private func islandRect() -> NSRect {
        guard let screen, let metrics else { return .zero }
        let s = metrics.size(for: hub.display, media: hub.mediaItems.count, gifRow: hub.gifs.showsRow, tools: hub.tools.count,
                             wideAlert: hub.alert?.breadcrumb.isEmpty == false, notes: hub.events.count)
        return NSRect(x: screen.frame.midX - s.width / 2, y: screen.frame.maxY - s.height,
                      width: s.width, height: s.height)
    }

    /// The notch on screen (without one, a thin sliver at the top centre). The island opens when the pointer comes
    /// within `IslandMetrics.hoverRadius` of it.
    private func notchRect() -> NSRect {
        guard let screen, let metrics else { return .zero }
        let w = metrics.notch.width
        let h = metrics.hasNotch ? metrics.notch.height : 6
        return NSRect(x: screen.frame.midX - w / 2, y: screen.frame.maxY - h, width: w, height: h)
    }

    /// For checking the layout: `ISLAND_PIN_OPEN=home` (or `tool:<id>`) keeps the island open on that page; `browse`
    /// opens the search panels under the notch (`browse:<text>` with that text typed); `ask:<text>` runs a typed command; `held` shows the "Island is in use" pop-up. It lets go by itself after 10 s.
    /// The pin lasts only 10 s after launch, so a test can never leave the island stuck open.
    private static let pinnedPage = ProcessInfo.processInfo.environment["ISLAND_PIN_OPEN"]
    private static let pinUntil = Date().addingTimeInterval(10)
    private var ranPinnedAsk = false
    private var openedPinnedBrowse = false

    private func tick() {
        guard let panel else { return }
        if let pin = Self.pinnedPage, Date() < Self.pinUntil {
            if pin == "held" { hub.showHeld(by: "syncType"); return }
            if pin.hasPrefix("ask:") {
                // Runs the typed command once, as if typed in the search field and sent with Return.
                if !ranPinnedAsk, case .command(let c) = CommandParser(catalog: hub.commandCatalog()).parse(String(pin.dropFirst(4))) {
                    hub.run(c)
                }
                ranPinnedAsk = true
                return
            }
            if pin == "browse" || pin.hasPrefix("browse:") {
                // Once only: a click elsewhere must be able to close it (and give the keyboard back).
                if !openedPinnedBrowse { openedPinnedBrowse = true; hub.browseQuery = String(pin.dropFirst(7)); hub.openBrowse() }
                return
            }
            if pin == "lyrics" { if hub.page != .lyrics || !hub.expanded { hub.openLyrics() }; return }
            if !hub.expanded { hub.expand() }
            if pin == "notifications", hub.page != .notifications { hub.open(.notifications) }
            if pin.hasPrefix("tool:"), hub.page != .tool(String(pin.dropFirst(5))) { hub.open(.tool(String(pin.dropFirst(5)))) }
            return
        }
        let p = NSEvent.mouseLocation
        // The browse panels are under the notch: hovering there is for them, not for opening the island.
        if hub.browsing, !hub.expanded {
            enteredAt = nil
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        // Closed, with the pointer well below the top of the screen: nothing to work out (this runs 20 times a
        // second, and sizing the island walks the media list).
        if !hub.expanded, let screen, p.y < screen.frame.maxY - 200 || !screen.frame.contains(p) {
            enteredAt = nil
            shownHeldThisHover = false
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let now = Date()
        let island = islandRect()

        if hub.expanded {
            enteredAt = nil
            // A bit of slack so brushing the edge doesn't close it. Typing into a field keeps it open.
            let inside = island.insetBy(dx: -14, dy: -14).contains(p)
            if inside, hub.keepOpenUntilVisited { hub.keepOpenUntilVisited = false }
            // Also stays open while a knob is being dragged, even if the pointer wanders off, and when it was opened
            // from the browse panels until the pointer has been over it.
            // Lyrics stay open until their × is clicked.
            if inside || panel.isKeyWindow || NSEvent.pressedMouseButtons != 0 || hub.keepOpenUntilVisited
                || hub.page == .lyrics {
                leftAt = nil
            } else {
                if leftAt == nil { leftAt = now }
                let delay: TimeInterval = hub.page == .home ? 0.35 : 0.7
                if now.timeIntervalSince(leftAt!) > delay {
                    leftAt = nil
                    hub.collapse()
                }
            }
        } else {
            leftAt = nil
            // Closed with music playing: the equalizer bars beside the notch are a button (lyrics). Hovering them
            // doesn't open the island, so the click can land.
            if hub.compactShowsBars, let screen, metrics?.barsRect(on: screen).contains(p) == true {
                enteredAt = nil
                if panel.ignoresMouseEvents { panel.ignoresMouseEvents = false }
                return
            }
            // While an alert hangs below the notch, only the notch itself opens the island: the alert is much
            // bigger, and a pointer resting near the top of the screen would otherwise open it at once and hide the alert.
            let opensOnIsland = hub.display != .collapsed && hub.display != .alert
            if IslandMetrics.isNear(p, notch: notchRect()) || (opensOnIsland && island.insetBy(dx: -8, dy: -8).contains(p)) {
                if enteredAt == nil { enteredAt = now }
                if now.timeIntervalSince(enteredAt!) > 0.08 {
                    enteredAt = nil
                    // Another app holds the island (syncType's typing box under the notch): say so once per
                    // hover instead of opening over it.
                    if let owner = hub.heldBy {
                        if !shownHeldThisHover { shownHeldThisHover = true; hub.showHeld(by: owner) }
                    } else {
                        hub.expand()
                    }
                }
            } else {
                enteredAt = nil
                shownHeldThisHover = false
            }
        }

        // Clicks go to the island only while the pointer is over it. Everywhere else in the
        // (transparent) window, they fall through to whatever is underneath.
        let wantsMouse = hub.expanded && islandRect().contains(p)
        if panel.ignoresMouseEvents == wantsMouse { panel.ignoresMouseEvents = !wantsMouse }
    }
}

final class IslandPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver // above the menu bar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true // only text fields take the keyboard
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
    }

    // Borderless windows may sit over the menu bar; don't let AppKit push us down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { true }

    /// ⌘X/C/V/A/Z in text fields. Island never becomes the active app (the panel doesn't activate it), so these are
    /// sent straight to the focused field here rather than relying on the menu bar.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        Self.sendEditShortcut(event, from: self) || super.performKeyEquivalent(with: event)
    }

    /// Sends ⌘X/C/V/A/Z (and ⇧⌘Z) to the focused field. True if it was one of them and something handled it.
    static func sendEditShortcut(_ event: NSEvent, from window: NSWindow) -> Bool {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard mods == .command || mods == [.command, .shift], let key = event.charactersIgnoringModifiers?.lowercased()
        else { return false }
        let action: Selector?
        switch (key, mods.contains(.shift)) {
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("a", false): action = #selector(NSText.selectAll(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        default: action = nil
        }
        guard let action else { return false }
        return NSApp.sendAction(action, to: nil, from: window)
    }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        resignKey()
    }
}

final class ClickThroughHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
