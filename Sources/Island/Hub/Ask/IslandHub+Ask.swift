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
                                   set: { [weak self] in self?.setLaunchAtLogin($0) }))]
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
            settings: namedSettings.map { $0.setting.catalogEntry(toolID: $0.toolID) })
    }

    /// Runs a command: opens a tool, or makes the change and drops a confirmation out of the notch saying what
    /// changed and where that setting lives.
    func run(_ command: IslandCommand) {
        let catalog = commandCatalog()
        guard let text = catalog.describe(command) else { return }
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
        }
        browsing = false
        showAlert(IslandAlert(symbol: "checkmark.circle.fill", tint: .white, title: text.done,
                              subtitle: Breadcrumb.text(text.breadcrumb), seconds: 4.5, breadcrumb: text.breadcrumb))
    }
}
