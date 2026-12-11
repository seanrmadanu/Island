import SwiftUI
import AppKit

/// Island: a Dynamic Island for the Mac's notch, and the home for every tool built for this Mac.
/// Hover the notch to open it. There is no menu bar icon and no Dock icon.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let hub = IslandHub()
    private var window: IslandWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        // Add new tools here.
        // Tools that live in the owner's own project folders only show when those folders are on this Mac.
        hub.install(planned: Self.plannedTools.filter { Self.exists($0.path) })
        var tools: [IslandTool] = [AwarenessTool(), BehindMeTool()]
        if Self.exists("~/Documents/Projects/AirMouse") { tools.append(AirMouseTool()) }
        tools += [hub.gifs, AILimitsTool(), AIUpdatesTool(), TimerTool(), PrompterTool(), SyncTypeTool(), AudioSyncTool()]
        if Self.exists("~/Documents/Projects/Nova") {
            tools.append(AppLauncherTool(id: "nova", name: "Nova", symbol: "waveform.circle.fill",
                                         tint: Color(red: 0.3, green: 0.55, blue: 1.0),
                                         blurb: "Voice assistant: say \u{201C}Hey Nova\u{201D} and it does things on your Mac (local Ollama or cloud model) and answers out loud.",
                                         appPath: "~/Documents/Projects/Nova/build/Nova.app",
                                         bundleID: "com.seanmadanu.nova",
                                         projectFolder: "~/Documents/Projects/Nova"))
        }
        hub.install(tools: tools)
        hub.install(toolKit: ToolKit())
        let window = IslandWindowController(hub: hub)
        window.start()
        self.window = window
    }

    static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath)
    }

    /// Tools found in Sean's project folders that can't run yet: shown in Apps with their stage.
    static let plannedTools: [PlannedTool] = [
        PlannedTool(id: "spriteVault", name: "Sprite Vault", symbol: "sparkles.rectangle.stack.fill",
                    tint: Color(red: 0.95, green: 0.65, blue: 0.2), stage: .inDevelopment,
                    blurb: "Tracks all 117 Fortnite Sprites and scans the game window live. Being fixed (see its fix plan).",
                    path: "~/Documents/Projects/FortSprite/SpriteVault_active_overlay"),
        PlannedTool(id: "racingTrainer", name: "Racing Trainer", symbol: "steeringwheel",
                    tint: Color(red: 0.9, green: 0.3, blue: 0.25), stage: .inDevelopment,
                    blurb: "Driving coach for The Crew Motorfest from capture-card video. Roadmap v2: dataset replay first, then live.",
                    path: "~/Documents/Projects/Racing Trainer"),
        PlannedTool(id: "usdinrWatch", name: "USD/INR Watch", symbol: "indianrupeesign.circle.fill",
                    tint: Color(red: 0.25, green: 0.7, blue: 0.4), stage: .inDevelopment,
                    blurb: "Alerts when USD/INR is in the cheapest 20% of 90 days, plus morning and evening briefs. Not set up yet (no .env, not installed).",
                    path: "~/Documents/Projects/Claude/usdinr-watch"),
    ]

    /// Island has no menu bar of its own, so ⌘V / ⌘C / ⌘X / ⌘A / ⌘Z did nothing in its text fields: those keys are
    /// handled through the app's Edit menu. This menu is never shown; it only gives the shortcuts a home.
    private func installEditMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Island", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    func applicationWillTerminate(_ notification: Notification) {
        hub.shutdown()
    }
}

// `Island --gif-test <out>`: time to first GIFs for a list of songs, then quits.
if let i = CommandLine.arguments.firstIndex(of: "--gif-test"), CommandLine.arguments.count > i + 1 {
    let out = CommandLine.arguments[i + 1]
    Task { @MainActor in
        let r = await SongGifs.measureFirstGifs([
            ("Lavender Sunflower", "Tory Lanez"), ("Welcome to Los Santos", "MC Eiht"), ("Megalomaniac", "KMFDM"),
            ("Can't Take My Eyes Off You", "Erei"), ("Welcome", "DJ X"), ("Inner Light", "Elderbrook"), ("Ева", "Винтаж"),
            ("Espresso", "Sabrina Carpenter"), ("MONOLITH", "KXRDELIUS"), ("Blinding Lights", "The Weeknd"),
        ])
        try? r.write(toFile: out, atomically: true, encoding: .utf8)
        exit(0)
    }
    RunLoop.main.run()
}

// `Island --mix-test <out>`: asks the song AI what some songs make you picture, then shows the GIF groups and the
// first sets the row would deal, then quits.
if let i = CommandLine.arguments.firstIndex(of: "--mix-test"), CommandLine.arguments.count > i + 1 {
    let out = CommandLine.arguments[i + 1]
    Task { @MainActor in
        let all = [("Faux Armour", "Fourier"), ("Inner Light", "Elderbrook"), ("Pursuit", "isq"),
                   ("Espresso", "Sabrina Carpenter"), ("Murder In My Mind", "Kordhell")]
        // `--mix-test <out> small`: only the two small pools, over 20 sets.
        let small = CommandLine.arguments.contains("small")
        // `--songs <file>`: one "Title|Artist" per line instead of the built-in list. `fresh`: ask the AI again.
        var songs = small ? [all[3], all[4]] : all
        if let j = CommandLine.arguments.firstIndex(of: "--songs"), CommandLine.arguments.count > j + 1,
           let text = try? String(contentsOfFile: CommandLine.arguments[j + 1], encoding: .utf8) {
            songs = text.split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.first.map { ($0, parts.count > 1 ? parts[1] : "") }
            }
        }
        let r = await SongGifs.mixTest(songs, sets: small ? 20 : 4, fresh: CommandLine.arguments.contains("fresh"))
        try? r.write(toFile: out, atomically: true, encoding: .utf8)
        exit(0)
    }
    RunLoop.main.run()
}

// `Island --listen-test <list> <out>`: measures Awareness's call-out detection on prepared clips, then quits.
if let i = CommandLine.arguments.firstIndex(of: "--listen-test"), CommandLine.arguments.count > i + 2 {
    let list = CommandLine.arguments[i + 1], out = CommandLine.arguments[i + 2]
    Task { exit(await ListenTest.run(listPath: list, outPath: out)) }
    RunLoop.main.run()
}

// `Island --install-speech-model [locale]`: downloads Apple's on-device SpeechAnalyzer model (macOS 26+) for
// Awareness and the Prompter, then quits. Awareness uses it from the next start.
if let i = CommandLine.arguments.firstIndex(of: "--install-speech-model") {
    let id = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "en-US"
    Task { exit(await SpeechModelInstall.run(localeID: id)) }
    RunLoop.main.run()
}

// `Island --compare-taggers`: compare the two song AIs in the terminal, then quit (no island).
if CommandLine.arguments.contains("--compare-taggers") {
    let args = CommandLine.arguments
    let only: TagProviderChoice? = args.contains("gemini") ? .gemini : args.contains("claude") ? .claude : nil
    var extra: [(title: String, artist: String)] = []
    for (i, a) in args.enumerated() where a == "--song" && i + 1 < args.count {
        let parts = args[i + 1].split(separator: "|", maxSplits: 1).map(String.init)
        extra.append((parts[0], parts.count > 1 ? parts[1] : ""))
    }
    Task { @MainActor in exit(await TaggerComparison.run(only: only, extra: extra)) }
    RunLoop.main.run()
}

// Only one Island at a time: a second copy (./build.sh run while one is open, or Island in two places) would draw a
// second island over the first and fight it for the pointer.
if let me = Bundle.main.bundleIdentifier,
   NSRunningApplication.runningApplications(withBundleIdentifier: me)
       .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier && !$0.isTerminated }) {
    NSLog("[Island] already running, so this copy quits")
    exit(0)
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
