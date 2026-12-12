import SwiftUI

/// Browsing tools in the panels under the notch, and running typed commands.
extension IslandHub {
    // MARK: Browse panels

    /// Opens the search and browse panels under the notch, folding the island away first.
    func openBrowse() {
        if expanded { collapse() }
        browsing = true
    }

    func closeBrowse() {
        browsing = false
    }

    /// Opens the island on a tool's settings page, from the browse panels.
    func openTool(fromBrowse id: String) {
        guard tool(id) != nil else { return openHome() }   // Island's own settings are on the home page
        browsing = false
        expand()
        open(.tool(id))
        keepOpenUntilVisited = true
    }

    // MARK: Settings by name

    /// Island's own settings (not a tool's).
    var islandSettings: [ToolSetting] {
        [ToolSetting(id: "island.openAtLogin", path: ["Open at login"],
                     keywords: ["launch at login", "start at login", "startup", "login item"],
                     kind: .toggle(get: { [weak self] in self?.launchAtLogin ?? false },
                                   set: { [weak self] in self?.setLaunchAtLogin($0) })),
         ToolSetting(id: "glance.city", path: ["Weather city"], keywords: ["location", "weather place"],
                     kind: .text(get: { [weak self] in self?.glance.city ?? "" }, set: { [weak self] in self?.glance.setCity($0) }),
                     phrases: ["weather city", "weather location", "weather in", "city"])]
        + volumes.sources.map { source in
            // Each app making sound, as on its volume knob.
            .choice(id: "volume.\(source.id)", path: ["\(source.name) volume"], keywords: [source.name, "volume", "sound"],
                    options: [(Float(0), "Off", ["mute", "silent"]), (0.25, "25%", []), (0.5, "50%", ["half"]),
                              (0.75, "75%", []), (1, "100%", ["full", "max"])],
                    get: { [weak self] in self?.volumes.sources.first { $0.id == source.id }?.gain ?? 1 },
                    set: { [weak self] in self?.volumes.setGain(source.id, $0, final: true) })
            .anyNumber(0...150, .percent, step: 10,
                       get: { [weak self] in Double(self?.volumes.sources.first { $0.id == source.id }?.gain ?? 1) * 100 },
                       set: { [weak self] in self?.volumes.setGain(source.id, Float($0 / 100), final: true) })
        }
    }

    /// What Island itself can do by name: the music buttons, and the pages under the clock.
    var islandActions: [ToolAction] {
        func media(_ id: String, _ title: String, _ phrases: [String], _ action: NowPlaying.Action, when playing: Bool? = nil) -> ToolAction {
            ToolAction(id: "media.\(id)", title: title, phrases: phrases) { [weak self] in
                guard let self, let item = self.mediaItems.first else { return "Nothing is playing" }
                if let playing, item.isPlaying != playing { return playing ? "Nothing is playing" : "Already playing" }
                self.nowPlaying.perform(action, bundleID: item.source.bundleID, track: item.track)
                return title
            }
        }
        func page(_ p: GlanceModel.Page, _ name: String, _ phrases: [String]) -> ToolAction {
            ToolAction(id: "glance.\(p.rawValue)", title: "Show \(name)", phrases: phrases) { [weak self] in
                self?.glance.show(p)
                self?.openHome()
                return nil
            }
        }
        return [
            media("play", "Play", ["play", "play music", "play song", "play video", "resume music", "resume song", "unpause music"],
                  .playPause, when: false),
            media("pause", "Pause", ["pause", "pause music", "pause song", "pause video", "stop music", "stop song", "stop video"],
                  .playPause, when: true),
            media("next", "Next song", ["next", "next song", "next track", "skip song", "skip track"], .next),
            media("previous", "Previous song", ["previous", "previous song", "previous track", "last song", "go back song"], .previous),
            page(.weather, "weather", ["weather", "show weather", "open weather"]),
            page(.calendar, "calendar", ["calendar", "show calendar", "open calendar", "show events"]),
            page(.limits, "AI limits", ["show limits", "open limits", "show ai usage", "show usage"]),
            page(.reminders, "reminders", ["reminders", "show reminders", "open reminders"]),
        ]
    }

    var namedActions: [(toolID: String, action: ToolAction)] {
        tools.flatMap { t in t.actions.map { (t.id, $0) } } + islandActions.map { (Breadcrumb.islandID, $0) }
    }

    /// Opens the island on its home page from the browse panels.
    func openHome() {
        browsing = false
        expand()
        open(.home)
        keepOpenUntilVisited = true
    }

    /// Every setting Island can change by name, with the tool it belongs to (`Breadcrumb.islandID` for Island's own).
    var namedSettings: [(toolID: String, setting: ToolSetting)] {
        tools.flatMap { t in t.settings.map { (t.id, $0) } } + islandSettings.map { (Breadcrumb.islandID, $0) }
    }

    func namedSetting(_ id: String) -> ToolSetting? { namedSettings.first { $0.setting.id == id }?.setting }

    /// What typed commands can reach right now, as plain data for the parser.
    func commandCatalog() -> CommandCatalog {
        var list = tools
        if let toolKit { list.append(toolKit) }
        return CommandCatalog(
            tools: list.map { .init(id: $0.id, name: $0.name, aliases: $0.aliases, isOn: $0.isOn) },
            settings: namedSettings.map { $0.setting.catalogEntry(toolID: $0.toolID) },
            actions: namedActions.map { .init(id: $0.action.id, toolID: $0.toolID, title: $0.action.title, phrases: $0.action.phrases) })
    }

    /// Runs a command: opens a tool, or makes the change and drops a confirmation out of the notch saying what
    /// changed and where that setting lives.
    func run(_ command: IslandCommand) {
        let catalog = commandCatalog()
        guard let text = catalog.describe(command) else { return }
        var done = text.done
        switch command {
        case .openTool(let id):
            openTool(fromBrowse: id)
            return
        case .setToolOn(let id, let on):
            tool(id)?.setOn(on)
            objectWillChange.send()
        case .setToggle(let id, let on):
            guard case .toggle(_, let set)? = namedSetting(id)?.kind else { return }
            set(on)
        case .setChoice(let id, let index):
            guard case .choice(_, _, _, let set)? = namedSetting(id)?.kind else { return }
            set(index)
        case .setNumber(let id, let value):
            guard let number = namedSetting(id)?.number, number.range.contains(value) else { return }
            number.set(value)
        case .setText(let id, let value):
            guard case .text(_, let set)? = namedSetting(id)?.kind else { return }
            set(value)
        case .runAction(let id):
            guard let action = namedActions.first(where: { $0.action.id == id })?.action else { return }
            browsing = false
            guard let said = action.run() else { return }
            done = said
        case .startTimer(let seconds):
            guard let timer = tool("timer") as? TimerTool else { return }
            timer.setOn(true)
            timer.startPlain(seconds: seconds)
        case .addToTimer(let seconds):
            guard let timer = tool("timer") as? TimerTool else { return }
            if !timer.add(seconds) { done = "No timer is running" }
        }
        browsing = false
        showAlert(IslandAlert(symbol: "checkmark.circle.fill", tint: .white, title: done,
                              subtitle: Breadcrumb.text(text.breadcrumb), seconds: 4.5, breadcrumb: text.breadcrumb))
    }
}
