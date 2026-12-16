import AppKit
import SwiftUI

/// A teleprompter that hangs just under the notch, next to the camera so your eyes stay near the lens. It
/// listens (on the Mac, nothing is sent anywhere) and scrolls the script to keep up with what you say.
@MainActor
final class PrompterTool: ObservableObject, IslandTool {
    let id = "prompter"
    let name = "Prompter"
    let symbol = "text.alignleft"
    let tint = Color.cyan

    private static let onKey = "prompter.on"
    private static let scriptKey = "prompter.script"
    private static let sizeKey = "prompter.fontSize"

    private weak var hub: IslandHub?
    private(set) var isOn: Bool
    @Published var script: String { didSet { UserDefaults.standard.set(script, forKey: Self.scriptKey); rebuild() } }
    @Published private(set) var fontSize: Double
    @Published private(set) var running = false
    @Published private(set) var listening = false
    @Published private(set) var position = 0
    @Published private(set) var problem: String?
    /// The script as words (for following) and as display lines of words.
    private(set) var words: [String] = []
    private(set) var lines: [Line] = []
    private var listener: PrompterListener?
    private var panel: NSPanel?

    struct Line: Identifiable { let id: Int; let range: Range<Int>; let text: [String] }

    init() {
        let d = UserDefaults.standard
        isOn = d.object(forKey: Self.onKey) as? Bool ?? true
        script = d.string(forKey: Self.scriptKey) ?? ""
        fontSize = d.object(forKey: Self.sizeKey) as? Double ?? 22
        rebuild()
    }

    var statusLine: String {
        guard isOn else { return "Off" }
        if running { return problem != nil ? "Needs attention" : listening ? "Listening" : "Paused" }
        return words.isEmpty ? "Paste a script" : "\(words.count) words ready"
    }

    func start(hub: IslandHub) {
        self.hub = hub
        // For testing with ISLAND_PROMPTER_AUDIO: start straight away.
        if isOn, ProcessInfo.processInfo.environment["ISLAND_PROMPTER_AUDIO"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.begin() }
        }
    }
    func stop() { end() }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.onKey)
        if !on { end() }
        hub?.objectWillChange.send()
    }

    func setFontSize(_ s: Double) {
        fontSize = s
        UserDefaults.standard.set(s, forKey: Self.sizeKey)
        rebuild()
    }

    /// Splits the script into lines of about eight words (shorter at the end of a sentence), as shown.
    private func rebuild() {
        var shown: [String] = []
        var lineList: [Line] = []
        var start = 0
        let perLine = fontSize > 26 ? 6 : (fontSize < 20 ? 10 : 8)
        for raw in script.split(whereSeparator: \.isWhitespace).map(String.init) {
            // A "word" on screen can be "—" or "2." that isn't spoken; only spoken ones count for following.
            guard !ScriptFollower.words(raw).isEmpty else {
                if !shown.isEmpty { shown[shown.count - 1] += " " + raw }
                continue
            }
            shown.append(raw)
            let endsSentence = raw.last.map { ".!?:".contains($0) } ?? false
            if shown.count - start >= perLine || (endsSentence && shown.count - start >= 3) {
                lineList.append(Line(id: lineList.count, range: start..<shown.count, text: Array(shown[start...])))
                start = shown.count
            }
        }
        if start < shown.count {
            lineList.append(Line(id: lineList.count, range: start..<shown.count, text: Array(shown[start...])))
        }
        // One spoken word per shown word, so positions line up (a shown "don't" is one word, "dont").
        words = shown.map { ScriptFollower.words($0).joined() }
        lines = lineList
        position = min(position, words.count)
    }

    // MARK: Running

    func begin() {
        guard !words.isEmpty else { problem = "Paste a script first"; return }
        problem = nil
        position = 0
        running = true
        showPanel()
        listen()
        publish()
    }

    func toggleListening() {
        if listening { stopListening() } else { listen() }
        publish()
    }

    private func stopListening() {
        listener?.stop()
        listener = nil
        listening = false
        problem = nil
        if borrowedSpeech {
            borrowedSpeech = false
            // Give the recognizer a moment to wind down before Awareness takes it back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.awareness?.lendSpeech(false) }
        }
    }

    func restartFromTop() {
        position = 0
        heardOffset = 0
        lastHeard = []
    }

    /// Jumps to a line (clicking it), for when the speaker skips ahead or goes off script.
    func jump(to line: Line) {
        position = line.range.lowerBound
        heardOffset = lastHeard.count
    }

    func end() {
        stopListening()
        running = false
        panel?.orderOut(nil)
        panel = nil
        hub?.setActivity(nil, for: id)
        hub?.objectWillChange.send()
    }

    private var lastHeard: [String] = []
    /// Words heard before a jump, which mustn't pull the position back.
    private var heardOffset = 0

    private var awareness: AwarenessTool? { hub?.tools.first { $0.id == "awareness" } as? AwarenessTool }
    private var borrowedSpeech = false

    private func listen() {
        if !borrowedSpeech { awareness?.lendSpeech(true); borrowedSpeech = true }
        let l = PrompterListener()
        l.onWords = { [weak self] heard in self?.heard(heard) }
        // The listener keeps trying by itself, so a problem is only shown; it clears when sound comes again.
        l.onProblem = { [weak self] p in
            self?.problem = p
            self?.publish()
        }
        listener = l
        listening = true
        lastHeard = []
        heardOffset = 0
        l.start()
    }

    private func heard(_ heard: [String]) {
        // A guess revised down to fewer words mustn't leave the jump point past the end.
        heardOffset = min(heardOffset, heard.count)
        lastHeard = heard
        let fresh = Array(heard.dropFirst(min(heardOffset, heard.count)))
        let next = ScriptFollower.advance(script: words, from: position, heard: fresh)
        if next != position { position = next }
        if position >= words.count, !words.isEmpty {
            hub?.showAlert(IslandAlert(symbol: symbol, tint: tint, title: "End of script", subtitle: "Nicely done", seconds: 4))
            toggleListening()
        }
    }

    private func publish() {
        hub?.setActivity(running ? IslandActivity(id: id, symbol: symbol, tint: tint, title: "Prompter",
                                                  detail: problem ?? (listening ? "Listening and scrolling" : "Paused"),
                                                  isLive: listening && problem == nil) : nil, for: id)
        hub?.objectWillChange.send()
    }

    /// The prompter itself: a black panel under the notch, the width of a few words either side of the camera.
    private func showPanel() {
        guard panel == nil, let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let notch = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        let size = CGSize(width: 640, height: 190)
        let frame = CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - notch - size.height - 2,
                           width: size.width, height: size.height)
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.appearance = NSAppearance(named: .darkAqua)
        p.contentView = NSHostingView(rootView: PrompterPanel(tool: self))
        p.orderFrontRegardless()
        panel = p
    }

    func makeSettingsView() -> AnyView { AnyView(PrompterSettings(tool: self)) }
}

private struct PrompterPanel: View {
    @ObservedObject var tool: PrompterTool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: tool.fontSize * 0.35) {
                        ForEach(tool.lines) { line in
                            text(for: line)
                                .font(.system(size: tool.fontSize, weight: .semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { tool.jump(to: line) }
                                .id(line.id)
                        }
                        Color.clear.frame(height: 120)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                }
                .onChange(of: currentLine) { _, line in
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.9)) {
                        reader.scrollTo(line, anchor: UnitPoint(x: 0, y: 0.12))
                    }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.7),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            HStack(spacing: 8) {
                Circle().fill(tool.listening ? Color.red : Color.white.opacity(0.3)).frame(width: 7, height: 7)
                Text(tool.problem ?? (tool.listening ? "Listening" : "Paused"))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                Spacer()
                PillButton(title: tool.listening ? "Pause" : "Listen", symbol: tool.listening ? "pause.fill" : "mic.fill") {
                    tool.toggleListening()
                }
                PillButton(title: "Top", symbol: "arrow.up.to.line") { tool.restartFromTop() }
                PillButton(title: "Done", symbol: "xmark") { tool.end() }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
        .background(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22).fill(.black))
    }

    private var currentLine: Int {
        tool.lines.first { $0.range.contains(tool.position) }?.id ?? (tool.lines.last?.id ?? 0)
    }

    /// Said words dim, the next word in colour, the rest white.
    private func text(for line: Line) -> Text {
        var out = Text("")
        for (i, word) in line.text.enumerated() {
            let index = line.range.lowerBound + i
            let color: Color = index < tool.position ? .white.opacity(0.3) : (index == tool.position ? .cyan : .white)
            out = out + Text(word + " ").foregroundColor(color)
        }
        return out
    }

    typealias Line = PrompterTool.Line
}

private struct PrompterSettings: View {
    @ObservedObject var tool: PrompterTool
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextEditor(text: $draft)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(height: 120)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08)))
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text("Paste or type your script here")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.35)).padding(11).allowsHitTesting(false)
                    }
                }
                .onAppear { draft = tool.script }
                .onChange(of: draft) { _, v in tool.script = v }
            HStack(spacing: 8) {
                PillButton(title: tool.running ? "Stop" : "Start", symbol: tool.running ? "xmark" : "play.fill",
                           prominent: !tool.running) { tool.running ? tool.end() : tool.begin() }
                Text(tool.problem ?? "\(tool.lines.count) lines")
                    .font(.system(size: 11)).foregroundStyle(tool.problem == nil ? .white.opacity(0.5) : .orange)
            }
            SettingRow(label: "Text size") {
                ChipPicker(options: [(18.0, "Small"), (22.0, "Medium"), (28.0, "Large"), (34.0, "Huge")],
                           selection: tool.fontSize) { tool.setFontSize($0) }
            }
            Text("The script hangs under the notch, by the camera. It listens on this Mac (nothing is sent anywhere) and scrolls as you read; click a line to jump to it.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

// MARK: - Settings Island can change by name

extension PrompterTool {
    var aliases: [String] { ["teleprompter"] }

    var settings: [ToolSetting] {
        [.choice(id: "prompter.textSize", path: ["Text size"], keywords: ["font size", "font"],
                 options: [(18.0, "Small", []), (22.0, "Medium", ["normal", "default"]), (28.0, "Large", []),
                           (34.0, "Huge", ["biggest", "largest"])],
                 get: { [unowned self] in fontSize }, set: { [unowned self] in setFontSize($0) })
            .anyNumber(10...60, .points, step: 4, get: { [unowned self] in fontSize }, set: { [unowned self] in setFontSize($0) }),
         ToolSetting(id: "prompter.script", path: ["Script"], keywords: ["prompter script"],
                     kind: .text(get: { [unowned self] in script }, set: { [unowned self] in script = $0 }),
                     phrases: ["prompter script", "teleprompter script", "script"])]
    }

    var actions: [ToolAction] {
        [ToolAction(id: "prompter.start", title: "Start the Prompter",
                    phrases: ["start prompter", "start teleprompter", "start script", "run script"]) { [unowned self] in
             setOn(true)
             if running { restartFromTop() } else { begin() }
             return running ? nil : problem
         },
         ToolAction(id: "prompter.stop", title: "Stop the Prompter",
                    phrases: ["stop prompter", "stop teleprompter", "stop script", "close prompter"]) { [unowned self] in
             guard running else { return "The Prompter isn\u{2019}t running" }
             end()
             return "Prompter stopped"
         },
         ToolAction(id: "prompter.top", title: "Prompter back to the top",
                    phrases: ["restart script", "restart prompter", "script top", "prompter top"]) { [unowned self] in
             restartFromTop()
             return "Back to the top"
         }]
    }
}
