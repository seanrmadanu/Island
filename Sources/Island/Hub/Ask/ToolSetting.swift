import SwiftUI

/// One setting a tool lets Island change by name, from the search field under the notch ("turn off knock alerts",
/// "make the prompter text bigger"). A tool lists these in `IslandTool.settings`. Its settings page is still the
/// tool's own SwiftUI view; this is only the part Island can read and change without opening it.
@MainActor
struct ToolSetting {
    enum Kind {
        case toggle(get: () -> Bool, set: (Bool) -> Void)
        /// One of a fixed list of options. `ordered`: they run from least to most, so "more", "bigger" or "longer"
        /// step to the next one. `get` returns the index of the current option (nil if it's none of them).
        case choice(options: [Option], ordered: Bool, get: () -> Int?, set: (Int) -> Void)
        /// Any text. Say one of `phrases`, then the text.
        case text(get: () -> String, set: (String) -> Void)
    }

    /// Lets a choice take any number in a range too ("focus for 52 minutes"), not only the options on its buttons.
    struct Number {
        let range: ClosedRange<Double>
        let unit: NumberSetting.Unit
        var step: Double = 5
        let get: () -> Double
        let set: (Double) -> Void
    }

    struct Option {
        /// As shown on the option's chip, e.g. "Balanced" or "8 s".
        let label: String
        /// Other ways to say it, e.g. ["quiet", "sensitive"].
        var aliases: [String] = []
    }

    /// Unique across Island, e.g. "awareness.knockSensitivity".
    let id: String
    /// Where it is on the tool's settings page, by the labels shown there, e.g. ["Knocks & doorbells", "Sensitivity"].
    /// The last one is the setting's name. Island adds "Island › <tool>" in front for the breadcrumb.
    let path: [String]
    /// Other words for it, e.g. ["knock alerts", "doorbell"].
    var keywords: [String] = []
    let kind: Kind
    var number: Number?
    /// Text settings: what comes right before the value ("weather in").
    var phrases: [String] = []
    /// Text settings: how to say it was done, when "X set to Y" doesn't fit ("Learning %@").
    var saying: String?

    var title: String { path.last ?? id }

    /// This setting, also taking any number in `range`.
    func anyNumber(_ range: ClosedRange<Double>, _ unit: NumberSetting.Unit, step: Double = 5,
                   get: @escaping () -> Double, set: @escaping (Double) -> Void) -> ToolSetting {
        var s = self
        s.number = Number(range: range, unit: unit, step: step, get: get, set: set)
        return s
    }

    /// A choice over values of any type: the options are matched to the current value by equality.
    static func choice<V: Equatable>(id: String, path: [String], keywords: [String] = [], ordered: Bool = true,
                                     options: [(V, String, [String])], get: @escaping () -> V,
                                     set: @escaping (V) -> Void) -> ToolSetting {
        let values = options.map(\.0)
        return ToolSetting(id: id, path: path, keywords: keywords,
                           kind: .choice(options: options.map { Option(label: $0.1, aliases: $0.2) }, ordered: ordered,
                                         get: { values.firstIndex(of: get()) },
                                         set: { i in if values.indices.contains(i) { set(values[i]) } }))
    }

    /// A choice where each option needs no other words.
    static func choice<V: Equatable>(id: String, path: [String], keywords: [String] = [], ordered: Bool = true,
                                     options: [(V, String)], get: @escaping () -> V,
                                     set: @escaping (V) -> Void) -> ToolSetting {
        choice(id: id, path: path, keywords: keywords, ordered: ordered, options: options.map { ($0.0, $0.1, []) },
               get: get, set: set)
    }

    /// The setting as plain data, for the command parser.
    func catalogEntry(toolID: String) -> CommandCatalog.Setting {
        switch kind {
        case .toggle(let get, _):
            return .init(id: id, toolID: toolID, path: path, keywords: keywords, kind: .toggle(current: get()))
        case .choice(let options, let ordered, let get, _):
            return .init(id: id, toolID: toolID, path: path, keywords: keywords,
                         kind: .choice(options: options.map { .init(label: $0.label, aliases: $0.aliases) },
                                       ordered: ordered, current: get()),
                         number: number.map { .init(range: $0.range, unit: $0.unit, step: $0.step, current: $0.get()) })
        case .text(let get, _):
            return .init(id: id, toolID: toolID, path: path, keywords: keywords, kind: .text(current: get()), phrases: phrases, saying: saying)
        }
    }

    /// What the setting is now, as shown to the user ("On", "Balanced").
    var currentLabel: String {
        switch kind {
        case .toggle(let get, _): return get() ? "On" : "Off"
        case .choice(let options, _, let get, _): return get().map { options[$0].label } ?? number.map { $0.unit.label($0.get()) } ?? ""
        case .text(let get, _):
            let t = get()
            return t.count > 24 ? t.prefix(22) + "\u{2026}" : t
        }
    }
}

/// Something a tool can do from the search field, like the buttons on its page ("Learn my face", "Pause the timer").
@MainActor
struct ToolAction {
    /// Unique across Island, e.g. "timer.pause".
    let id: String
    let title: String
    let phrases: [String]
    /// Does it, and says what happened ("Timer paused"), or nil when that's plain to see.
    let run: () -> String?
}

extension IslandTool {
    var actions: [ToolAction] { [] }
    /// Most tools don't list any settings yet; they can still be opened and switched on or off by name.
    var settings: [ToolSetting] { [] }
    /// Other names for the tool when typed in the search field, e.g. ["pomodoro"] for the Timer.
    var aliases: [String] { [] }
}

/// Where a setting lives, for the confirmation after Island changes it: "Island › Awareness › Alert sound".
enum Breadcrumb {
    static let separator = " \u{203A} "
    static let root = "Island"
    /// Island's own settings (not a tool's) belong to this id.
    static let islandID = "island"

    static func setting(_ path: [String], toolName: String?) -> [String] {
        [root] + (toolName.map { [$0] } ?? []) + path
    }

    /// A tool's on/off switch is in the Active column of the home page.
    static func toolSwitch(_ toolName: String) -> [String] { [root, "Active", toolName] }

    static func text(_ parts: [String]) -> String { parts.joined(separator: separator) }
}
