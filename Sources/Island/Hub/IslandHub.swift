import AppKit
import Combine
import ServiceManagement
import SwiftUI
import os

/// A tool that lives in the island instead of having its own menu bar icon.
/// To add a new tool: make a class that conforms, and add it to the list in main.swift.
@MainActor
protocol IslandTool: AnyObject {
    var id: String { get }
    var name: String { get }
    /// SF Symbol shown on the tool's tile.
    var symbol: String { get }
    var tint: Color { get }
    /// One line for the tile in the apps view, e.g. "Listening" or "Paused".
    var statusLine: String { get }
    /// Whether the tool is switched on (its switch in the Active column). Kept across launches.
    var isOn: Bool { get }
    func setOn(_ on: Bool)
    func start(hub: IslandHub)
    func stop()
    /// The tool's settings, shown inside the island.
    func makeSettingsView() -> AnyView
    /// Settings Island can change by name from the search field ("turn off knock alerts"). Optional: the default
    /// (in ToolSetting.swift) is none.
    var settings: [ToolSetting] { get }
    /// Things it can do from the search field ("pause the timer"). Optional: the default is none.
    var actions: [ToolAction] { get }
    /// Other names for the tool when typed in the search field. Optional: the default is none.
    var aliases: [String] { get }
}

/// A tool that isn't ready to run yet: shown in the Apps grid only (never in Active), with its stage and notes.
struct PlannedTool: Identifiable {
    enum Stage: String { case inDevelopment = "In development", planned = "Planned" }
    let id: String
    let name: String
    let symbol: String
    let tint: Color
    let stage: Stage
    let blurb: String
    let path: String
}

/// Something a tool is doing right now. Shown in the middle of the expanded island.
struct IslandActivity: Identifiable, Equatable {
    var id: String
    var symbol: String
    var tint: Color
    var title: String
    var detail: String
    /// Shows a pulsing dot, for things that are running.
    var isLive: Bool
}

/// A short message that drops out of the notch on its own, without hovering.
struct IslandAlert: Equatable {
    var symbol: String
    var tint: Color
    var title: String
    var subtitle: String
    var seconds: Double
    /// Where the thing this alert is about lives ("Island › Awareness › Alert sound"). When set, it's shown in place
    /// of the subtitle, as a path.
    var breadcrumb: [String] = []
    var token = UUID()
}

/// A countdown shown beside the notch while the island is closed (the Timer's): a ring on the left, time left on the right.
struct IslandCountdown: Equatable {
    var symbol: String
    var tint: Color
    var length: TimeInterval
    var endsAt: Date?
    var pausedLeft: TimeInterval?

    func left(at now: Date) -> TimeInterval { pausedLeft ?? max(0, (endsAt ?? now).timeIntervalSince(now)) }
    func progress(at now: Date) -> Double { length > 0 ? min(1, max(0, 1 - left(at: now) / length)) : 1 }
}

/// Something a tool told you about, kept for the notifications list under the Active stack.
struct IslandEvent: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var tint: Color
    var text: String
    var date = Date()
}

@MainActor
final class IslandHub: ObservableObject {
    enum Page: Equatable {
        case home
        /// A tool's settings. (Browsing every tool happens in the panels under the notch, `openBrowse()`.)
        case tool(String)
        /// Every notification, in full (opened by clicking the three under the Active card).
        case notifications
        /// The playing song's lyrics, opened by clicking the equalizer bars beside the notch. Stays open until its × is
        /// clicked.
        case lyrics
    }

    /// What the island is showing. Drives the size and the content.
    enum Display: Equatable {
        case collapsed
        /// Closed, with music playing (artwork and progress ring beside the notch) or an AI working on Island
        /// (the "line" loader).
        case compact
        case alert
        case page(Page)
    }

    @Published private(set) var expanded = false
    @Published var page: Page = .home
    @Published private(set) var alert: IslandAlert?
    @Published private(set) var activities: [IslandActivity] = []
    /// Recent events from the tools, newest first (the last 20; not saved between launches).
    @Published private(set) var events: [IslandEvent] = []
    @Published private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?
    /// Who is working on Island right now (Claude rebuilding or testing it), from `AgentWork`. Checked every second.
    @Published private(set) var workingAgent: String?
    /// How far along that work is (0-100), shown left of the loader, when the assistant reports it.
    @Published private(set) var workingProgress: Int?
    @Published private(set) var countdown: IslandCountdown?
    /// The search and browse panels under the notch are open (see BrowsePanel.swift). The island stays closed meanwhile.
    @Published var browsing = false
    /// Text to start the browse panels with (the layout check, `ISLAND_PIN_OPEN=browse:<text>`).
    var browseQuery = ""
    /// Opened on a tool's page from the browse panels: stays open until the pointer has been over it once (or a click
    /// elsewhere, or Esc), since the pointer may be nowhere near the notch.
    @Published var keepOpenUntilVisited = false
    /// Asked on Return when the word matcher can't place what was typed. Nil for now: the place to plug in an LLM
    /// (see `CommandInterpreter`).
    var askFallback: CommandInterpreter?

    func setCountdown(_ c: IslandCountdown?) { if c != countdown { countdown = c } }
    private var agentTimer: Timer?

    let nowPlaying = NowPlaying()
    let volumes = AppVolumes()
    let gifs = SongGifs()
    /// Weather, reminders and calendar, under the clock.
    /// Weather, reminders and calendar under the clock. Opening the Weather app from it folds the island away.
    lazy var glance: GlanceModel = {
        let g = GlanceModel()
        g.onOpenedApp = { [weak self] in self?.collapse() }
        return g
    }()
    private(set) var tools: [IslandTool] = []
    /// Tools still being built or planned (Apps grid only).
    private(set) var plannedTools: [PlannedTool] = []
    func install(planned: [PlannedTool]) { plannedTools = planned }
    private var alertWork: DispatchWorkItem?
    /// An alert that came in while the island was open. It drops out, for its full time, once the island closes.
    private var pendingAlert: IslandAlert?
    private let alertLog = Logger(subsystem: "local.island.hub", category: "alerts")
    private var bag = Set<AnyCancellable>()

    var display: Display {
        if expanded { return .page(page) }
        if alert != nil { return .alert }
        return compactItem != nil || workingAgent != nil || countdown != nil ? .compact : .collapsed
    }

    /// What the closed island shows beside the notch: the first source that is playing.
    var compactItem: MediaItem? { mediaItems.first { $0.isPlaying } }

    /// The closed island shows the equalizer bars (music playing, no timer, nobody working on Island): they open lyrics.
    var compactShowsBars: Bool { !expanded && alert == nil && workingAgent == nil && countdown == nil && compactItem != nil }

    /// Whose lyrics show: what's playing beside the notch, else the GIF row's song.
    var lyricsItem: MediaItem? { compactItem?.track != nil ? compactItem : gifItem }
    let lyrics = LyricsStore()
    /// The To-do list on Home.
    let todos = TodoStore()

    /// Opens the island on the lyrics page. It stays open until `closeLyrics()`.
    func openLyrics() {
        if !expanded { expand() }
        page = .lyrics
    }

    func closeLyrics() {
        page = .home
        collapse()
    }

    func install(tools: [IslandTool]) {
        self.tools = tools
        tools.forEach { $0.start(hub: self) }
        checkAgentWork()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkAgentWork() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        agentTimer = t
        volumes.start()
        // For checking the notifications layout: `ISLAND_DEMO_NOTES=1` fills the list with sample lines.
        if ProcessInfo.processInfo.environment["ISLAND_DEMO_NOTES"] != nil {
            notify(symbol: "checkmark.circle.fill", tint: .green, text: "Claude · Done · Fixed the Island layout")
            notify(symbol: "heart.fill", tint: .pink, text: "Favourited a GIF for Dirty Cash (Money Talks)")
            notify(symbol: "timer", tint: .orange, text: "Time\u{2019}s up · Your 25-minute timer ended")
            notify(symbol: "ear", tint: .blue, text: "Awareness heard \u{201C}Sean\u{201D} · Someone may be calling you from the next room")
            notify(symbol: "checkmark.circle.fill", tint: .green, text: "Claude · Done · Lyrics view")
        }
        // Keep checking what's playing (slowly) while closed, for the artwork beside the notch.
        nowPlaying.setActive(false)
        // The GIF row changes the island's size, so redraw when its settings change.
        gifs.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &bag)
        SpotifyLibrary.shared.hub = self
        gifs.canRotate = { [weak self] in
            guard let self else { return false }
            return self.expanded && self.gifItem?.isPlaying == true
        }
        // Look up GIFs as soon as the song changes, even while the island is closed, so they're ready on open.
        nowPlaying.$tracks
            .sink { [weak self] _ in DispatchQueue.main.async { self?.prefetchGifs() } }
            .store(in: &bag)
    }

    private var lastGifSong = ""

    private func prefetchGifs() {
        let top = gifItem
        let song = "\(top?.track?.title ?? "-") – \(top?.track?.artist ?? "-")"
        if song != lastGifSong {
            lastGifSong = song
            let others = mediaItems.filter { $0.id != top?.id && $0.track != nil }
                .map { "\($0.track?.title ?? "?") (\($0.isPlaying ? "playing" : "paused"), \($0.source.bundleID))" }
            GifLog.write("Now playing for GIFs: \(song) (\(top?.isPlaying == true ? "playing" : "paused"), "
                         + "\(top?.source.bundleID ?? "-"), front card \(top?.id == frontMediaID ? "yes" : "no"))"
                         + (others.isEmpty ? "" : "; also: " + others.joined(separator: ", ")))
        }
        gifs.show(title: top?.track?.title, artist: top?.track?.tabURL == nil ? top?.track?.artist : nil)
    }

    func shutdown() {
        tools.forEach { $0.stop() }
        toolKit?.stop()
        volumes.stop()
    }

    func tool(_ id: String) -> IslandTool? { tools.first { $0.id == id } ?? (id == toolKit?.id ? toolKit : nil) }

    /// The "Make a tool" page (a tile at the end of Apps, not a tool you switch on).
    private(set) var toolKit: ToolKit?

    func install(toolKit kit: ToolKit) {
        toolKit = kit
        kit.start(hub: self)
    }

    /// Custom tools from the Tools folder, after the built-in ones. Already started by the tool kit.
    func setCustomTools(_ custom: [IslandTool]) {
        tools = tools.filter { !$0.id.hasPrefix("custom.") } + custom
        objectWillChange.send()
    }

    /// Music and video sources for the right-hand column.
    var mediaItems: [MediaItem] { MediaItem.list(sources: volumes.sources, tracks: nowPlaying.tracks) }

    /// The source in front of the media stack (nil: the first one). Kept by id so it stays put as the list refreshes.
    @Published var frontMediaID: String? {
        didSet { if frontMediaID != oldValue { prefetchGifs() } }
    }

    /// Whose song the GIFs are for: what's actually playing. The front card counts only if it's playing, or if
    /// nothing is (a paused card never wins over a playing one, so the row doesn't flip between two players).
    var gifItem: MediaItem? {
        let items = mediaItems
        let playing = items.filter { $0.isPlaying && $0.track != nil }
        if let front = items.first(where: { $0.id == frontMediaID }), front.track != nil, front.isPlaying || playing.isEmpty {
            return front
        }
        return playing.first ?? items.first { $0.track != nil }
    }

    // MARK: - Expanding

    func expand() {
        guard !expanded else { return }
        if alert != nil { alertLog.notice("alert cleared: island opened") }
        alertWork?.cancel()
        alert = nil
        page = .home
        expanded = true
        nowPlaying.setActive(true)
        volumes.setActive(true)
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func collapse() {
        gifs.preview = nil
        keepOpenUntilVisited = false
        guard expanded else { return }
        expanded = false
        nowPlaying.setActive(false)
        volumes.setActive(false)
        if let pending = pendingAlert {
            pendingAlert = nil
            present(pending)
        }
    }

    func open(_ page: Page) {
        self.page = page
    }

    // MARK: - Tool API

    func setActivity(_ activity: IslandActivity?, for toolID: String) {
        var list = activities.filter { $0.id != toolID }
        if let activity { list.append(activity) }
        if list != activities { activities = list }
    }

    /// Adds a line to the notifications list under the Active stack.
    func notify(symbol: String, tint: Color, text: String) {
        events.insert(IslandEvent(symbol: symbol, tint: tint, text: text), at: 0)
        if events.count > 20 { events.removeLast(events.count - 20) }
    }

    /// Same, using a tool's own icon and colour.
    func notify(toolID: String, text: String) {
        let tool = tools.first { $0.id == toolID }
        notify(symbol: tool?.symbol ?? "bell.fill", tint: tool?.tint ?? .gray, text: text)
    }

    /// Drops an alert out of the notch for `alert.seconds`. If the island is open, the alert waits and
    /// drops out once it closes (only the latest one waits).
    func showAlert(_ alert: IslandAlert, historyText: String? = nil) {
        // Every alert also goes in the notifications list, so it's still there after it fades.
        notify(symbol: alert.symbol, tint: alert.tint,
               text: historyText ?? (alert.subtitle.isEmpty ? alert.title : "\(alert.title) \u{00B7} \(alert.subtitle)"))
        alertLog.notice("alert \(alert.title, privacy: .public): \(self.expanded ? "waiting, island open" : "shown", privacy: .public)")
        if expanded { pendingAlert = alert } else { present(alert) }
    }

    private func present(_ alert: IslandAlert) {
        alertWork?.cancel()
        self.alert = alert
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.alert?.token == alert.token else { return }
            self.alert = nil
        }
        alertWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + alert.seconds, execute: work)
    }

    /// Who holds the island right now, if anyone: an AI working on Island, or syncType while its typing box sits
    /// under the notch. The island doesn't open then; hovering shows who has it instead.
    var heldBy: String? {
        if let workingAgent { return workingAgent }
        let syncTypeOpen = NSApp.windows.contains { $0 is SyncTypePanel && $0.isVisible }
        return syncTypeOpen ? (tool("syncType")?.name ?? "syncType") : nil
    }

    private let launchedAt = Date()

    private func checkAgentWork() {
        let fm = FileManager.default
        // About to be quit for a new build: say so, and leave a note for the next launch.
        if fm.fileExists(atPath: AgentWork.restartNotice.path) {
            try? fm.removeItem(at: AgentWork.restartNotice)
            fm.createFile(atPath: AgentWork.updatedFlag.path, contents: nil)
            showSystemNotice(IslandAlert(symbol: "arrow.clockwise", tint: .white, title: "Island is restarting",
                                         subtitle: "Updating now. Back in a moment", seconds: 8))
        }
        let now = AgentWork.current()
        if now != workingAgent { workingAgent = now }
        let progress = now == nil ? nil : AgentWork.progress()
        if progress != workingProgress { workingProgress = progress }
        // Back after an update, and nobody is working on Island any more: it's ready.
        if now == nil, Date().timeIntervalSince(launchedAt) > 1,
           let made = (try? fm.attributesOfItem(atPath: AgentWork.updatedFlag.path))?[.modificationDate] as? Date,
           made < launchedAt {
            try? fm.removeItem(at: AgentWork.updatedFlag)
            showSystemNotice(IslandAlert(symbol: "checkmark.circle.fill", tint: .white, title: "Island is updated",
                                         subtitle: "Ready to use", seconds: 7))
        }
    }

    /// A message about Island itself (restarting, updated). Shown right away, folding the island if it's open,
    /// and not added to the notifications.
    private func showSystemNotice(_ alert: IslandAlert) {
        if expanded { collapse() }
        pendingAlert = nil
        present(alert)
    }

    /// The pop-up shown when you hover the notch while another app holds the island. It isn't added to the
    /// notifications list.
    func showHeld(by app: String) {
        if alert?.title == Self.heldTitle { return }
        present(IslandAlert(symbol: "lock.fill", tint: .white, title: Self.heldTitle,
                            subtitle: "Island is currently being used by \(app)", seconds: 2.5))
    }

    static let heldTitle = "Island is in use"

    func dismissAlert() {
        alertWork?.cancel()
        alert = nil
    }

    // MARK: - Island settings

    func setLaunchAtLogin(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = "Couldn\u{2019}t change this. Run ./build.sh install so Island is in Applications, then try again."
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
