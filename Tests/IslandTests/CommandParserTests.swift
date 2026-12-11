import XCTest
import SwiftUI
@testable import Island

/// Typed commands in the search field under the notch, and the breadcrumbs that say where a setting lives.
/// The catalog mirrors the real tools' names and settings (see each tool's `settings`).
final class CommandParserTests: XCTestCase {
    typealias S = CommandCatalog.Setting
    typealias O = CommandCatalog.Setting.Option

    static func opts(_ labels: [String]) -> [O] { labels.map { O(label: $0) } }

    let catalog = CommandCatalog(
        tools: [
            .init(id: "awareness", name: "Awareness", aliases: ["name alerts"], isOn: true),
            .init(id: "behindMe", name: "Behind Me", isOn: false),
            .init(id: "timer", name: "Timer", aliases: ["pomodoro"], isOn: true),
            .init(id: "prompter", name: "Prompter", aliases: ["teleprompter"], isOn: true),
            .init(id: "aiLimits", name: "AI Limits", aliases: ["limits"], isOn: true),
            .init(id: "aiUpdates", name: "AI Updates", isOn: true),
            .init(id: "song-gifs", name: "Song GIFs", aliases: ["gifs"], isOn: true),
            .init(id: "syncType", name: "syncType", aliases: ["sync type"], isOn: true),
        ],
        settings: [
            S(id: "awareness.callOuts", toolID: "awareness", path: ["Casual call-outs"], keywords: ["greetings"],
              kind: .toggle(current: true)),
            S(id: "awareness.knocks", toolID: "awareness", path: ["Knocks & doorbells"],
              keywords: ["knock alerts", "doorbell alerts", "door"], kind: .toggle(current: true)),
            S(id: "awareness.knockSensitivity", toolID: "awareness", path: ["Knocks & doorbells", "Sensitivity"],
              keywords: ["knock sensitivity", "sensitive"],
              kind: .choice(options: [O(label: "Fewer false alarms", aliases: ["less sensitive"]),
                                      O(label: "Balanced", aliases: ["normal"]),
                                      O(label: "Catch quiet knocks", aliases: ["quiet", "more sensitive"])],
                            ordered: true, current: 1)),
            S(id: "awareness.alertSound", toolID: "awareness", path: ["Alert sound"], keywords: ["chime"],
              kind: .choice(options: opts(["None", "Glass", "Ping", "Pop"]), ordered: false, current: 1)),
            S(id: "awareness.alertSeconds", toolID: "awareness", path: ["Show alert for"], keywords: ["alert length"],
              kind: .choice(options: opts(["3 s", "5 s", "8 s", "12 s"]), ordered: true, current: 1)),
            S(id: "behindMe.voice", toolID: "behindMe", path: ["Speak warnings"], keywords: ["voice"],
              kind: .toggle(current: true)),
            S(id: "behindMe.sound", toolID: "behindMe", path: ["Play sound"], kind: .toggle(current: true)),
            S(id: "behindMe.feet", toolID: "behindMe", path: ["Use feet"], kind: .toggle(current: false)),
            S(id: "timer.focus", toolID: "timer", path: ["Focus for"],
              kind: .choice(options: opts(["15 min", "25 min", "30 min", "45 min", "50 min", "60 min"]), ordered: true, current: 1)),
            S(id: "timer.shortBreak", toolID: "timer", path: ["Short break"],
              kind: .choice(options: opts(["3 min", "5 min", "10 min", "15 min"]), ordered: true, current: 1)),
            S(id: "timer.longBreak", toolID: "timer", path: ["Long break"],
              kind: .choice(options: opts(["10 min", "15 min", "20 min", "30 min"]), ordered: true, current: 1)),
            S(id: "timer.rounds", toolID: "timer", path: ["Long break after"], keywords: ["rounds"],
              kind: .choice(options: opts(["2 rounds", "3 rounds", "4 rounds", "5 rounds", "6 rounds"]), ordered: true, current: 2)),
            S(id: "timer.autoContinue", toolID: "timer", path: ["Start next by itself"], kind: .toggle(current: true)),
            S(id: "timer.breakReminders", toolID: "timer", path: ["Break reminders"],
              kind: .choice(options: opts(["Off", "20 min", "30 min", "45 min"]), ordered: true, current: 2)),
            S(id: "timer.sound", toolID: "timer", path: ["Sound"], keywords: ["timer sound"],
              kind: .choice(options: opts(["None", "Glass", "Hero", "Ping"]), ordered: false, current: 2)),
            S(id: "prompter.textSize", toolID: "prompter", path: ["Text size"], keywords: ["font size", "font"],
              kind: .choice(options: opts(["Small", "Medium", "Large", "Huge"]), ordered: true, current: 1)),
            S(id: "aiLimits.resetAlerts", toolID: "aiLimits", path: ["Alert when a limit resets"], keywords: ["reset alerts"],
              kind: .toggle(current: true)),
            S(id: "song-gifs.rotation", toolID: "song-gifs", path: ["New GIFs every"], keywords: ["rotation"],
              kind: .choice(options: opts(["10 s", "15 s", "30 s", "60 s"]), ordered: true, current: 1)),
            S(id: "island.openAtLogin", toolID: Breadcrumb.islandID, path: ["Open at login"],
              keywords: ["launch at login", "startup"], kind: .toggle(current: false)),
        ])

    func parse(_ text: String) -> CommandParse { CommandParser(catalog: catalog).parse(text) }

    func assertParse(_ text: String, _ expected: IslandCommand, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(parse(text), .command(expected), "\u{201C}\(text)\u{201D}", file: file, line: line)
    }

    // MARK: Opening tools and switching them on or off

    func testOpensATool() {
        assertParse("open Awareness", .openTool("awareness"))
        assertParse("Awareness settings", .openTool("awareness"))
        assertParse("show me the timer", .openTool("timer"))
        assertParse("behind me", .openTool("behindMe"))
        assertParse("teleprompter", .openTool("prompter"))
    }

    func testTurnsAToolOnOrOff() {
        assertParse("turn Awareness off", .setToolOn("awareness", false))
        assertParse("turn off awareness", .setToolOn("awareness", false))
        assertParse("pause awareness", .setToolOn("awareness", false))
        assertParse("Turn on Behind Me", .setToolOn("behindMe", true))
        assertParse("enable ai updates", .setToolOn("aiUpdates", true))
        assertParse("stop syncType", .setToolOn("syncType", false))
        assertParse("start sync type", .setToolOn("syncType", true))
    }

    func testTheLongestToolNameWins() {
        // "AI Limits" and "limits" both match; "AI Updates" must not be mistaken for anything else.
        assertParse("turn off ai limits", .setToolOn("aiLimits", false))
        assertParse("open ai updates", .openTool("aiUpdates"))
    }

    // MARK: Changing settings

    func testTogglesBySaying() {
        assertParse("turn off knock alerts", .setToggle("awareness.knocks", false))
        assertParse("turn knocks back on", .setToggle("awareness.knocks", true))
        assertParse("stop speaking warnings", .setToggle("behindMe.voice", false))
        assertParse("don\u{2019}t speak warnings", .setToggle("behindMe.voice", false))
        assertParse("use feet", .setToggle("behindMe.feet", true))
        assertParse("disable casual call-outs", .setToggle("awareness.callOuts", false))
        assertParse("turn off start next by itself", .setToggle("timer.autoContinue", false))
        assertParse("no limit reset alerts", .setToggle("aiLimits.resetAlerts", false))
    }

    func testSayingAToggleByNameTurnsItOn() {
        assertParse("speak warnings", .setToggle("behindMe.voice", true))
        assertParse("open Island at login", .setToggle("island.openAtLogin", true))
    }

    func testChoicesByOptionName() {
        assertParse("set alert sound to ping", .setChoice("awareness.alertSound", 2))
        assertParse("make knocks catch quiet knocks", .setChoice("awareness.knockSensitivity", 2))
        assertParse("knock sensitivity balanced", .setChoice("awareness.knockSensitivity", 1))
        assertParse("less sensitive knock detection", .setChoice("awareness.knockSensitivity", 0))
        assertParse("timer sound hero", .setChoice("timer.sound", 2))
    }

    func testChoicesByNumber() {
        assertParse("show alerts for 8 seconds", .setChoice("awareness.alertSeconds", 2))
        assertParse("focus for 50 minutes", .setChoice("timer.focus", 4))
        assertParse("long break after 3 rounds", .setChoice("timer.rounds", 1))
        assertParse("short break 10", .setChoice("timer.shortBreak", 2))
        assertParse("new gifs every thirty seconds", .setChoice("song-gifs.rotation", 2))
    }

    func testChoicesStepUpAndDown() {
        assertParse("make the prompter text bigger", .setChoice("prompter.textSize", 2))
        assertParse("smaller prompter font", .setChoice("prompter.textSize", 0))
        assertParse("show alerts longer", .setChoice("awareness.alertSeconds", 2))
    }

    func testOffPicksTheNoneOption() {
        assertParse("turn off the alert sound", .setChoice("awareness.alertSound", 0))
        assertParse("turn break reminders off", .setChoice("timer.breakReminders", 0))
    }

    func testNamingTheToolSettlesWhichSetting() {
        // Three tools have a sound; naming one picks it.
        assertParse("timer sound off", .setChoice("timer.sound", 0))
        assertParse("turn off sound in behind me", .setToggle("behindMe.sound", false))
    }

    // MARK: When it can't tell, it changes nothing

    func testAmbiguousCommandsOfferEveryFit() {
        guard case .choices(let options) = parse("turn off sound") else {
            return XCTFail("\u{201C}turn off sound\u{201D} should offer a choice, got \(parse("turn off sound"))")
        }
        XCTAssertEqual(Set(options), [.setToggle("behindMe.sound", false), .setChoice("awareness.alertSound", 0),
                                      .setChoice("timer.sound", 0)])
    }

    func testNamingASettingWithoutAValueChangesNothing() {
        // "knocks" names the Knocks toggle but says nothing about it: no change, and no other setting either.
        XCTAssertEqual(parse("knocks"), .none)
        XCTAssertEqual(parse("alert sound"), .none)
    }

    func testOpenASettingOpensItsTool() {
        assertParse("open knock sensitivity", .openTool("awareness"))
    }

    func testUnknownTextDoesNothing() {
        XCTAssertEqual(parse(""), .none)
        XCTAssertEqual(parse("   "), .none)
        XCTAssertEqual(parse("order a pizza"), .none)
    }

    // MARK: Words

    func testWordsAndStems() {
        XCTAssertEqual(CommandParser.words("Don\u{2019}t show call-outs!"), ["dont", "show", "call", "outs"])
        XCTAssertEqual(CommandParser.words("1.5 s."), ["1.5", "s"])
        XCTAssertEqual(CommandParser.stem("alerts"), "alert")
        XCTAssertEqual(CommandParser.stem("speaking"), "speak")
        XCTAssertEqual(CommandParser.stem("warnings"), "warn")
        XCTAssertEqual(CommandParser.stem("less"), "less")
    }

    // MARK: Breadcrumbs and descriptions

    func testBreadcrumbForAToolSetting() {
        let s = catalog.setting("awareness.knockSensitivity")!
        XCTAssertEqual(catalog.breadcrumb(for: s), ["Island", "Awareness", "Knocks & doorbells", "Sensitivity"])
        XCTAssertEqual(Breadcrumb.text(catalog.breadcrumb(for: s)), "Island \u{203A} Awareness \u{203A} Knocks & doorbells \u{203A} Sensitivity")
    }

    func testBreadcrumbForIslandsOwnSetting() {
        XCTAssertEqual(catalog.breadcrumb(for: catalog.setting("island.openAtLogin")!), ["Island", "Open at login"])
    }

    func testDescriptionsSayWhatChangedAndWhere() {
        let off = catalog.describe(.setToolOn("awareness", false))!
        XCTAssertEqual(off.action, "Turn Awareness off")
        XCTAssertEqual(off.done, "Awareness turned off")
        XCTAssertEqual(off.breadcrumb, ["Island", "Active", "Awareness"], "a tool's switch is in the Active column")

        let sound = catalog.describe(.setChoice("awareness.alertSound", 2))!
        XCTAssertEqual(sound.done, "Alert sound set to Ping")
        XCTAssertEqual(sound.breadcrumb, ["Island", "Awareness", "Alert sound"])

        let voice = catalog.describe(.setToggle("behindMe.voice", false))!
        XCTAssertEqual(voice.done, "Speak warnings turned off")
        XCTAssertEqual(voice.breadcrumb, ["Island", "Behind Me", "Speak warnings"])

        XCTAssertNil(catalog.describe(.setChoice("awareness.alertSound", 99)), "no such option")
        XCTAssertNil(catalog.describe(.openTool("nope")))
    }

    // MARK: Searching while typing

    func testSearchFindsToolsByAnyWordStart() {
        let parser = CommandParser(catalog: catalog)
        XCTAssertEqual(parser.searchTools("awa").map(\.id), ["awareness"])
        XCTAssertEqual(parser.searchTools("open beh").map(\.id), ["behindMe"], "on/off/open words don't count")
        XCTAssertEqual(parser.searchTools("pomo").map(\.id), ["timer"], "other names count")
        XCTAssertEqual(parser.searchTools("").count, catalog.tools.count)
    }

    func testSearchFindsSettingsByBreadcrumb() {
        let parser = CommandParser(catalog: catalog)
        XCTAssertEqual(Set(parser.searchSettings("knock").map(\.id)), ["awareness.knocks", "awareness.knockSensitivity"])
        XCTAssertEqual(parser.searchSettings("behind me speak").map(\.id), ["behindMe.voice"])
        XCTAssertTrue(parser.searchSettings("turn off").isEmpty, "only on/off words: nothing to look for")
    }
}

/// The settings a real tool lists, and running a command through the hub.
@MainActor
final class NamedSettingsTests: XCTestCase {
    func testChoiceMatchesTheCurrentValueAndSetsByIndex() {
        var value = 0.7
        let s = ToolSetting.choice(id: "t.x", path: ["X"], options: [(0.85, "Low"), (0.7, "Mid"), (0.55, "High")],
                                   get: { value }, set: { value = $0 })
        XCTAssertEqual(s.currentLabel, "Mid")
        guard case .choice(_, _, let get, let set) = s.kind else { return XCTFail() }
        XCTAssertEqual(get(), 1)
        set(2)
        XCTAssertEqual(value, 0.55)
        set(7)   // out of range: ignored
        XCTAssertEqual(value, 0.55)
        XCTAssertEqual(s.catalogEntry(toolID: "t").kind, .choice(options: [.init(label: "Low"), .init(label: "Mid"),
                                                                          .init(label: "High")], ordered: true, current: 2))
    }

    /// A tool with one switch and one setting, standing in for a real one.
    final class FakeTool: IslandTool {
        let id = "fake", name = "Fake", symbol = "star", tint = Color.white, statusLine = ""
        var isOn = true
        var chime = true
        func setOn(_ on: Bool) { isOn = on }
        func start(hub: IslandHub) {}
        func stop() {}
        func makeSettingsView() -> AnyView { AnyView(EmptyView()) }
        var settings: [ToolSetting] {
            [ToolSetting(id: "fake.chime", path: ["Alerts", "Chime"],
                         kind: .toggle(get: { [unowned self] in chime }, set: { [unowned self] in chime = $0 }))]
        }
    }

    func testRunningACommandChangesTheSettingAndConfirmsWithABreadcrumb() {
        let hub = IslandHub()
        let tool = FakeTool()
        hub.install(tools: [tool])
        defer { hub.shutdown() }
        hub.browsing = true

        guard case .command(let command) = CommandParser(catalog: hub.commandCatalog()).parse("turn the fake chime off")
        else { return XCTFail("should parse") }
        hub.run(command)
        XCTAssertFalse(tool.chime)
        XCTAssertFalse(hub.browsing, "the panels close")
        XCTAssertEqual(hub.alert?.title, "Chime turned off")
        XCTAssertEqual(hub.alert?.breadcrumb, ["Island", "Fake", "Alerts", "Chime"])
        XCTAssertEqual(hub.events.first?.text, "Chime turned off \u{00B7} Island \u{203A} Fake \u{203A} Alerts \u{203A} Chime",
                       "and it's kept in the notifications")
    }

    func testRunningSwitchesAToolOff() {
        let hub = IslandHub()
        let tool = FakeTool()
        hub.install(tools: [tool])
        defer { hub.shutdown() }
        hub.run(.setToolOn("fake", false))
        XCTAssertFalse(tool.isOn)
        XCTAssertEqual(hub.alert?.breadcrumb, ["Island", "Active", "Fake"])
    }

    func testEveryBuiltInSettingHasAUniqueIDAndAPath() {
        let hub = IslandHub()
        // The tools that only keep preferences (Awareness and Behind Me set up audio and camera classes, which is slow).
        let tools: [IslandTool] = [TimerTool(), PrompterTool(), AILimitsTool()]
        let all = tools.flatMap(\.settings) + hub.islandSettings
        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count, "setting ids must be unique")
        for s in all { XCTAssertFalse(s.path.isEmpty, s.id) }
    }
}

/// The area around the notch that opens the island.
final class HoverAreaTests: XCTestCase {
    // A 185 × 32 notch at the top centre of a 1512-wide screen (y grows upward, the top edge is 982).
    let notch = CGRect(x: 663.5, y: 950, width: 185, height: 32)

    func testOnTheNotchOpens() {
        XCTAssertTrue(IslandMetrics.isNear(CGPoint(x: notch.midX, y: 970), notch: notch))
    }

    func testBelowTheNotchWithinTheRadiusOpens() {
        let r = IslandMetrics.hoverRadius
        XCTAssertTrue(IslandMetrics.isNear(CGPoint(x: notch.midX, y: notch.minY - r + 1), notch: notch))
        XCTAssertFalse(IslandMetrics.isNear(CGPoint(x: notch.midX, y: notch.minY - r - 1), notch: notch))
    }

    func testBesideTheNotchWithinTheRadiusOpens() {
        let r = IslandMetrics.hoverRadius
        XCTAssertTrue(IslandMetrics.isNear(CGPoint(x: notch.maxX + r - 1, y: 981), notch: notch))
        XCTAssertFalse(IslandMetrics.isNear(CGPoint(x: notch.minX - r - 1, y: 981), notch: notch))
    }

    func testCornersAreRounded() {
        // Diagonally off a corner: inside the square but further than the radius.
        let r = IslandMetrics.hoverRadius
        let d = r * 0.8
        XCTAssertFalse(IslandMetrics.isNear(CGPoint(x: notch.maxX + d, y: notch.minY - d), notch: notch))
        XCTAssertTrue(IslandMetrics.isNear(CGPoint(x: notch.maxX + d / 2, y: notch.minY - d / 2), notch: notch))
    }

    func testStaysCloseToTheNotch() {
        // 72 pt caught browser tabs and menu bar icons beside the notch (10 Dec): it now reaches about a tab's height.
        XCTAssertLessThanOrEqual(IslandMetrics.hoverRadius, 30)
        XCTAssertTrue(IslandMetrics.isNear(CGPoint(x: notch.midX, y: notch.minY - 20), notch: notch))
        XCTAssertFalse(IslandMetrics.isNear(CGPoint(x: notch.midX, y: notch.minY - 40), notch: notch))
        XCTAssertFalse(IslandMetrics.isNear(CGPoint(x: notch.maxX + 40, y: notch.midY), notch: notch))
    }

    func testAConfirmationAlertIsWider() {
        let m = IslandMetrics(notch: CGSize(width: 185, height: 32))
        XCTAssertGreaterThan(m.size(for: .alert, media: 0, wideAlert: true).width, m.size(for: .alert, media: 0).width)
        XCTAssertLessThanOrEqual(m.size(for: .alert, media: 0, wideAlert: true).width, m.windowSize.width)
    }
}
