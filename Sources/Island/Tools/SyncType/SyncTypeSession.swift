import AppKit
import ApplicationServices
import SwiftUI
import SyncTypeCore

/// One picked text field in another app.
struct PickedField: Identifiable {
    let id = UUID()
    let element: AXUIElement
    let field: SyncedField
    /// Where it is on screen, in AppKit coordinates (origin bottom-left of the main screen).
    var frame: CGRect
}

/// What the overlay and the typing box show.
@MainActor
final class SyncTypeModel: ObservableObject {
    @Published var fields: [PickedField] = []
    @Published var typed = ""
    @Published var note: String?
}

/// A syncType run: dims the screens, lets you click fields to pick them, and mirrors the typing box into each.
@MainActor
final class SyncTypeSession {
    private let model = SyncTypeModel()
    private var selection = FieldSelection<AXUIElement>()
    private var overlays: [NSPanel] = []
    private var composer: SyncTypePanel?
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    private var attaching = false
    private var refresh: Timer?
    private let onEnd: () -> Void
    private var ended = false

    init(onEnd: @escaping () -> Void) { self.onEnd = onEnd }

    var count: Int { model.fields.count }

    func begin() {
        // Chromium-based apps (ChatGPT, Claude, Slack…) hide their text boxes from accessibility until an
        // assistive app asks. Ask every open app now, so their fields can be clicked a moment later.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            Self.exposeAccessibility(pid: app.processIdentifier)
        }
        for screen in NSScreen.screens {
            let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.level = .popUpMenu   // above apps, under Island and the typing box
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true   // clicks go through to the field underneath
            panel.contentView = NSHostingView(rootView: SyncTypeOverlay(model: model, screenFrame: screen.frame))
            panel.setFrame(screen.frame, display: false)
            panel.orderFrontRegardless()
            overlays.append(panel)
        }

        let composer = SyncTypePanel(model: model, onType: { [weak self] in self?.mirror() },
                                     onSend: { [weak self] in self?.send() },
                                     onFinish: { [weak self] in self?.end() })
        self.composer = composer
        composer.show()

        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                // Let the app handle the click first, then look at what was clicked and take the keyboard back.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self?.picked(at: point) }
            }
        }
        // ⌘U in the typing box: pick files and paste them into every picked field.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let isAttach = SyncTypeShortcuts.isAttachFiles(characters: event.charactersIgnoringModifiers,
                                                           command: mods.contains(.command),
                                                           otherModifiers: !mods.subtracting([.command, .capsLock]).isEmpty)
            guard isAttach else { return event }
            MainActor.assumeIsolated { self?.chooseFiles() }
            return nil
        }
        refresh = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateFrames() }
        }
    }

    func end() {
        guard !ended else { return }
        ended = true
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        refresh?.invalidate()
        overlays.forEach { $0.orderOut(nil) }
        overlays.removeAll()
        composer?.orderOut(nil)
        composer = nil
        onEnd()
    }

    // MARK: - Send (Return)

    /// Return: sends what was typed in every picked field, then finishes. One field at a time: bring its app and
    /// window forward, focus the field with the caret at the end, nudge it (space, delete) so chat apps built on
    /// web pages notice the text, then press Return.
    private func send() {
        guard !ended, !attaching else { return }
        guard !model.fields.isEmpty, !model.typed.isEmpty else { end(); return }
        attaching = true   // picking is off from here on
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        overlays.forEach { $0.orderOut(nil) }
        composer?.orderOut(nil)
        let targets = model.fields.map(\.element)
        func step(_ index: Int) {
            guard !ended else { return }
            guard index < targets.count else { end(); return }
            let element = targets[index]
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            NSRunningApplication(processIdentifier: pid)?.activate()
            if let window = Self.value(element, kAXWindowAttribute) {
                AXUIElementPerformAction(window as! AXUIElement, kAXRaiseAction as CFString)
            }
            AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let length = (Self.string(element, kAXValueAttribute) ?? "").utf16.count
            var end = CFRange(location: length, length: 0)
            if let range = AXValueCreate(.cfRange, &end) {
                AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, range)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                Self.press(49)   // space
                Self.press(51)   // delete
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    Self.press(36)   // Return
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { step(index + 1) }
                }
            }
        }
        step(0)
    }

    private static func press(_ key: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Files (⌘U)

    private func chooseFiles() {
        guard !ended, !attaching else { return }
        guard !model.fields.isEmpty else { model.note = "Pick a text field first, then ⌘U"; return }
        attaching = true
        overlays.forEach { $0.orderOut(nil) }   // the dimming would sit on top of the file browser
        composer?.orderOut(nil)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = "Add"
        panel.message = "Choose files to add to \(model.fields.count) field\(model.fields.count == 1 ? "" : "s")"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, !self.ended else { return }
                self.overlays.forEach { $0.orderFrontRegardless() }
                if response == .OK, !panel.urls.isEmpty {
                    self.paste(panel.urls)
                } else {
                    self.attaching = false
                    self.composer?.show()
                }
            }
        }
    }

    /// Pastes the files into each picked field in turn: bring its app forward, focus the field, ⌘V. Chat apps
    /// (ChatGPT, Claude, Messages) add them as attachments; Notes and Mail put them in the text. The clipboard
    /// is put back afterwards.
    private func paste(_ urls: [URL]) {
        let board = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        board.clearContents()
        board.writeObjects(urls as [NSURL])

        let targets = model.fields.map(\.element)
        func step(_ index: Int) {
            guard !ended, index < targets.count else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    board.clearContents()
                    for entry in saved where !entry.isEmpty {
                        let item = NSPasteboardItem()
                        for (type, data) in entry { item.setData(data, forType: type) }
                        board.writeObjects([item])
                    }
                    guard let self, !self.ended else { return }
                    self.attaching = false
                    self.model.note = "Added \(urls.count) file\(urls.count == 1 ? "" : "s") to \(targets.count) field\(targets.count == 1 ? "" : "s")"
                    self.composer?.show()
                }
                return
            }
            let element = targets[index]
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            NSRunningApplication(processIdentifier: pid)?.activate()
            AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                Self.pressCommandV()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { step(index + 1) }
            }
        }
        step(0)
    }

    private static func pressCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)   // V
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Picking

    private func picked(at point: NSPoint) {
        // While the file browser (⌘U) is open, clicks belong to it: it runs in its own process, so the
        // click watcher sees them, and picking would steal the keyboard back mid-selection.
        guard !ended, !attaching else { return }
        defer { composer?.show() }
        guard let element = Self.textField(at: point) else {
            model.note = "That isn’t a text field in a Mac app"
            return
        }
        if selection.toggle(element) {
            let original = Self.string(element, kAXValueAttribute) ?? ""
            let frame = Self.frame(of: element) ?? CGRect(origin: point, size: .zero)
            model.fields.append(PickedField(element: element, field: SyncedField(original: original), frame: frame))
            model.note = nil
            mirror()   // anything already typed goes into the new field too
        } else {
            model.fields.removeAll { CFEqual($0.element, element) }
        }
    }

    /// The text field under a point (AppKit coordinates), walking up from the deepest element. Nil for
    /// password fields, Island's own windows, and fields whose text can't be set.
    static func textField(at point: NSPoint) -> AXUIElement? {
        guard let main = NSScreen.screens.first else { return nil }
        let x = Float(point.x), y = Float(main.frame.maxY - point.y)   // accessibility uses top-left origin
        // The dimming overlay is Island's own window on top of everything, so the screen-wide hit test can land
        // on it. Then ask the app that took the click (it's in front by now) instead.
        let me = ProcessInfo.processInfo.processIdentifier
        var hit: AXUIElement?
        var pid: pid_t = 0
        if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), x, y, &hit) == .success, let found = hit {
            AXUIElementGetPid(found, &pid)
        }
        if hit == nil || pid == me {
            hit = nil
            guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me else { return nil }
            exposeAccessibility(pid: front.processIdentifier)
            let app = AXUIElementCreateApplication(front.processIdentifier)
            guard AXUIElementCopyElementAtPosition(app, x, y, &hit) == .success else { return nil }
        }
        guard let element = hit else { return nil }
        // Walk up from what was hit. In web-based apps (ChatGPT) the click often lands on a box around or
        // over the text area, so also look a little way down each ancestor for a text area under the point.
        var current = element
        for _ in 0..<10 {
            if let found = typable(current) { return found }
            if let found = typableDescendant(of: current, containing: point) { return found }
            guard let parent = value(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            current = parent as! AXUIElement
            if string(current, kAXRoleAttribute) == "AXWindow" { break }
        }
        return nil
    }

    /// The element itself, if it's a text field whose text can be set (never a password field).
    private static func typable(_ element: AXUIElement) -> AXUIElement? {
        let role = string(element, kAXRoleAttribute)
        let subrole = string(element, kAXSubroleAttribute)
        guard FieldRules.isTypable(role: role, subrole: subrole) else { return nil }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
        return settable.boolValue ? element : nil
    }

    private static func typableDescendant(of root: AXUIElement, containing point: NSPoint) -> AXUIElement? {
        var queue = value(root, kAXChildrenAttribute) as? [AXUIElement] ?? []
        var index = 0
        while index < queue.count && index < 200 {
            let node = queue[index]
            index += 1
            if let found = typable(node), let frame = frame(of: found), frame.insetBy(dx: -6, dy: -6).contains(point) {
                return found
            }
            queue.append(contentsOf: value(node, kAXChildrenAttribute) as? [AXUIElement] ?? [])
        }
        return nil
    }

    // MARK: - Typing

    private func mirror() {
        for picked in model.fields {
            let text = picked.field.text(typed: model.typed) as CFString
            AXUIElementSetAttributeValue(picked.element, kAXValueAttribute as CFString, text)
        }
    }

    private func updateFrames() {
        for index in model.fields.indices {
            if let frame = Self.frame(of: model.fields[index].element), frame != model.fields[index].frame {
                model.fields[index].frame = frame
            }
        }
    }

    // MARK: - Accessibility helpers

    /// Electron's switch for building the page's accessibility tree. Native apps just ignore it.
    static func exposeAccessibility(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .attributeUnsupported,
           NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.hasPrefix("com.openai.") == true {
            // ChatGPT refuses Electron's switch but honours the one VoiceOver uses.
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }

    static func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success ? result : nil
    }

    static func string(_ element: AXUIElement, _ key: String) -> String? { value(element, key) as? String }

    /// The element's frame in AppKit coordinates.
    static func frame(of element: AXUIElement) -> CGRect? {
        guard let posRef = value(element, kAXPositionAttribute), let sizeRef = value(element, kAXSizeAttribute),
              CFGetTypeID(posRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID(),
              let main = NSScreen.screens.first else { return nil }
        var position = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(x: position.x, y: main.frame.maxY - position.y - size.height, width: size.width, height: size.height)
    }
}

// MARK: - Overlay

/// Dims one screen except the picked fields, which get a glow and their number.
struct SyncTypeOverlay: View {
    @ObservedObject var model: SyncTypeModel
    let screenFrame: CGRect

    var body: some View {
        // AppKit frame (bottom-left origin, global) → this view's top-left coordinates.
        let rects = model.fields.map { field in
            CGRect(x: field.frame.minX - screenFrame.minX, y: screenFrame.maxY - field.frame.maxY,
                   width: field.frame.width, height: field.frame.height).insetBy(dx: -4, dy: -4)
        }
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var path = Path(CGRect(origin: .zero, size: size))
                for rect in rects { path.addRoundedRect(in: rect, cornerSize: CGSize(width: 6, height: 6)) }
                context.fill(path, with: .color(.black.opacity(0.35)), style: FillStyle(eoFill: true))
                for rect in rects {
                    let outline = Path(roundedRect: rect, cornerRadius: 6)
                    context.fill(outline, with: .color(.white.opacity(0.1)))
                    context.stroke(outline, with: .color(.white), lineWidth: 2)
                }
            }
            ForEach(Array(rects.enumerated()), id: \.offset) { index, rect in
                Text("\(index + 1)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.black)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white))
                    .position(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: screenFrame.width, height: screenFrame.height)
        .animation(.easeOut(duration: 0.15), value: model.fields.count)
    }
}

// MARK: - Typing box

/// The box under the notch you type into. It takes the keyboard without bringing Island to the front, so the
/// app with the fields stays active.
final class SyncTypePanel: NSPanel {
    init(model: SyncTypeModel, onType: @escaping () -> Void, onSend: @escaping () -> Void,
         onFinish: @escaping () -> Void) {
        let size = CGSize(width: 420, height: 150)
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        appearance = NSAppearance(named: .darkAqua)
        contentView = NSHostingView(rootView: SyncTypeBox(model: model, onType: onType, onSend: onSend, onFinish: onFinish))
        if let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main {
            let top = screen.frame.maxY - max(screen.safeAreaInsets.top, 24) - 8
            setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: top - size.height))
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { (contentView as? NSHostingView<SyncTypeBox>)?.rootView.onFinish() }

    func show() {
        orderFrontRegardless()
        makeKey()
    }
}

struct SyncTypeBox: View {
    @ObservedObject var model: SyncTypeModel
    let onType: () -> Void
    /// Return: send the text in every picked field.
    let onSend: () -> Void
    let onFinish: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "character.cursor.ibeam").foregroundStyle(.white)
                Text(header)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("↩ send · ⇧↩ new line · ⌘U files · Esc to close")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.45))
            }
            TextField(model.fields.isEmpty ? "Click a text field first…" : "Type here", text: $model.typed, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .focused($focused)
                .onChange(of: model.typed) { _, _ in onType() }
                // Return sends in every field; Shift+Return starts a new line (single-line fields just ignore it).
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { model.typed += "\n" } else { onSend() }
                    return .handled
                }
                .onExitCommand(perform: onFinish)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.08)))
        }
        .padding(12)
        .frame(width: 420)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black))
        .frame(width: 420, height: 150, alignment: .top)   // grows down as lines are added
        .onAppear { focused = true }
    }

    private var header: String {
        if let note = model.note { return note }
        switch model.fields.count {
        case 0: return "Select the text fields you want to type in"
        case 1: return "1 field selected · click more"
        default: return "\(model.fields.count) fields selected"
        }
    }
}
