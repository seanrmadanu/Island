import AppKit
import ApplicationServices
import SwiftUI
import SQLite3
import os
import AIUpdatesCore

/// Tracks observable conversation windows while their owners are in the background.
final class ChatCompletionMonitor {
    private let queue = DispatchQueue(label: "Island.chatCompletions", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var tracker = CompletionTracker<AXUIElement>()
    private weak var hub: IslandHub?

    @MainActor
    func start(hub: IslandHub) {
        self.hub = hub
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(300))
        source.setEventHandler { [weak self] in self?.scan() }
        timer = source
        source.resume()
    }

    @MainActor
    func stop() {
        // A scan already in flight can still enqueue a result after cancellation.
        hub = nil
        timer?.cancel()
        timer = nil
    }

    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }

    private let started = Date()
    private var positions: [String: UInt64] = [:]

    private func scanSessions() {
        let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        var db: OpaquePointer?
        let status = sqlite3_open_v2(base.appendingPathComponent("state_5.sqlite").path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard status == SQLITE_OK else { return }
        var statement: OpaquePointer?
        let sql = """
            SELECT rollout_path, coalesce(nullif(name,''), title) FROM threads
            WHERE source='vscode' AND originator IN ('Codex Desktop','codex_work_desktop')
              AND (updated_at >= ? OR archived=0)
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(started.timeIntervalSince1970))
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let path = sqlite3_column_text(statement, 0), let title = sqlite3_column_text(statement, 1) else { continue }
            readCompletions(path: String(cString: path), title: String(cString: title))
        }
    }

    private func readCompletions(path: String, title: String) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attrs[.modificationDate] as? Date, modified >= started,
              let size = (attrs[.size] as? NSNumber)?.uint64Value, size != positions[path],
              let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        let previous = positions[path] ?? (size > 1048576 ? size - 1048576 : 0)
        let offset = previous > size ? 0 : previous
        do {
            try file.seek(toOffset: offset)
            guard let data = try file.read(upToCount: 4194304), let end = data.lastIndex(of: 10) else {
                if size - offset >= 4194304 { positions[path] = offset + 4194304 }
                return
            }
            positions[path] = offset + UInt64(end + 1)
            for line in data[..<end].split(separator: 10) where CodexRollout.isTaskComplete(Data(line), since: started) {
                completed(app: "ChatGPT", title: title)
            }
        } catch { return }
    }

    private func completed(app: String, title: String) {
        if let chat = ChatApp(rawValue: app), !deduper.shouldShow(chat) {
            log.notice("\(app, privacy: .public) completion skipped (already shown)")
            return
        }
        log.notice("\(app, privacy: .public) completion → alert")
        Task { @MainActor [weak self] in
            self?.hub?.showAlert(IslandAlert(symbol: "checkmark.circle.fill", tint: .green,
                                             title: app + " · Done", subtitle: title + " · now", seconds: 5),
                                 historyText: app + " · Done · " + title)
        }
    }

    private let log = Logger(subsystem: "local.island.hub", category: "aiUpdates")
    private var badges = BadgeWatcher()
    private var deduper = AlertDeduper()
    /// When a badge or banner last announced each app. A window that only catches up once it's opened again
    /// reports the same answer late; that late "done" is dropped.
    private var backgroundAlertAt: [ChatApp: Date] = [:]
    /// Banners already turned into alerts (by their text), with when they were seen.
    private var seenBanners: [String: Date] = [:]

    private var claudeLogOffset: UInt64?
    /// When Claude's window last showed an answer finishing.
    private var windowDoneAt: Date?

    /// Claude Code turns finishing, from Claude's own log. Claude's main process writes it, so it keeps up
    /// while Claude's window is hidden or on another desktop (the window itself stops updating then).
    private func scanClaudeLog() {
        let path = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Claude/main.log").path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else { return }
        let end = size.uint64Value
        guard let start = claudeLogOffset else { claudeLogOffset = end; return }   // only what's written from now on
        if end < start { claudeLogOffset = 0; return }                              // the log rolled over
        guard end > start, let file = FileHandle(forReadingAtPath: path) else { return }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: start)
            guard let data = try file.read(upToCount: 1_048_576), let last = data.lastIndex(of: 10) else { return }
            claudeLogOffset = start + UInt64(last + 1)
            let finished = data[...last].split(separator: 10).contains {
                ClaudeDesktopLog.isTurnFinished(String(decoding: $0, as: UTF8.self))
            }
            // Claude logs this up to about 30 s after the answer ends, so skip it if the window already said so.
            if finished, let shown = windowDoneAt, Date().timeIntervalSince(shown) < 90 {
                log.notice("Claude log: turn finished (already shown from the window)")
            } else if finished {
                log.notice("Claude log: turn finished")
                backgroundAlertAt[.claude] = Date()
                completed(app: ChatApp.claude.rawValue, title: "Claude Code")
            }
        } catch { return }
    }

    /// The Dock's badge on ChatGPT and Claude. It keeps updating while the app is in the background (the
    /// app's window doesn't), so a rise means a reply came in that you haven't seen yet.
    private func scanDockBadges() {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }
        let root = AXUIElementCreateApplication(dock.processIdentifier)
        for list in value(root, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            for item in value(list, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                guard let name = value(item, kAXTitleAttribute) as? String,
                      let app = ChatApp(rawValue: name) else { continue }
                if badges.rose(app, label: value(item, "AXStatusLabel") as? String) {
                    log.notice("\(name, privacy: .public) badge rose")
                    backgroundAlertAt[app] = Date()
                    completed(app: app.rawValue, title: "New reply")
                }
            }
        }
    }

    /// Notification banners from ChatGPT or Claude (when their notifications are on). Notification Center
    /// draws them itself, so they show up even while the app's own window is hidden or on another desktop.
    private func scanBanners() {
        guard let center = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first
        else { return }
        let root = AXUIElementCreateApplication(center.processIdentifier)
        let now = Date()
        seenBanners = seenBanners.filter { now.timeIntervalSince($0.value) < 120 }
        for window in value(root, kAXWindowsAttribute) as? [AXUIElement] ?? [] {
            var texts: [String] = []
            var queue = [window]
            var index = 0
            while index < queue.count && index < 300 {
                let node = queue[index]
                index += 1
                for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute, kAXIdentifierAttribute] {
                    if let text = value(node, key) as? String, !text.isEmpty { texts.append(text) }
                }
                if let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                    queue.append(contentsOf: children.prefix(300 - queue.count))
                }
            }
            guard let match = BannerMatch.match(texts) else { continue }
            let key = texts.joined(separator: "|")
            guard seenBanners[key] == nil else { continue }
            seenBanners[key] = now
            log.notice("\(match.app.rawValue, privacy: .public) banner seen")
            backgroundAlertAt[match.app] = now
            completed(app: match.app.rawValue, title: match.title)
        }
    }

    /// Claude processes already asked to expose their web content to accessibility.
    private var exposed: Set<pid_t> = []

    private var scans = 0

    /// Walking a chat window's accessibility tree (up to 8,000 elements for Claude) is most of what AI Updates
    /// costs, so it runs every other scan (4 s) while an answer is being written and every third scan (6 s)
    /// otherwise. A reply that starts and ends between walks is still caught by the Dock badge, the banner or
    /// Claude's log, which are read every scan (2 s).
    private func shouldWalkWindows() -> Bool {
        scans += 1
        return scans % (tracker.running.isEmpty ? 3 : 2) == 0
    }

    private func scan() {
        scanSessions()
        guard AXIsProcessTrusted() else { tracker.reset(); return }
        if shouldWalkWindows() { scanWindows() }
        scanDockBadges()
        scanClaudeLog()
        scanBanners()
        exposed = exposed.filter { pid in NSRunningApplication(processIdentifier: pid) != nil }
    }

    private func scanWindows() {
        var observed = Set<AXUIElement>()
        for app in ChatApp.allCases {
            for process in app.bundleIDs.flatMap(NSRunningApplication.runningApplications(withBundleIdentifier:)) {
                let root = AXUIElementCreateApplication(process.processIdentifier)
                if app.needsManualAccessibility { expose(root, pid: process.processIdentifier) }
                for window in windows(of: root) {
                    observed.insert(window)
                    if app == .claude {
                        let controls = composerControls(window, app: app, limit: 8000)
                        let title = ChatTitle.claude(page: controls.page, window: value(window, kAXTitleAttribute) as? String)
                        let wasRunning = tracker.running[window] != nil
                        if let done = tracker.claude(window, title: title, stop: controls.stop) {
                            log.notice("Claude done")
                            if let at = backgroundAlertAt[app], Date().timeIntervalSince(at) < 600 {
                                backgroundAlertAt[app] = nil   // already announced from the background
                            } else {
                                windowDoneAt = Date()
                                completed(app: app.rawValue, title: done)
                            }
                        } else if !wasRunning, tracker.running[window] != nil {
                            log.notice("Claude running")
                        }
                    } else {
                        let title = value(window, kAXTitleAttribute) as? String
                        let controls = composerControls(window, app: app, limit: 700)
                        if let done = tracker.chatGPT(window, title: title, stop: controls.stop, send: controls.send) {
                            completed(app: app.rawValue, title: done)
                        }
                    }
                }
            }
        }
        tracker.keep(only: observed)
    }


    /// AXWindows leaves out windows on another Space (a full-screen chat, say), but the main and focused
    /// windows still come back, so those are added in.
    private func windows(of root: AXUIElement) -> [AXUIElement] {
        var windows = value(root, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
            if let ref = value(root, key), CFGetTypeID(ref) == AXUIElementGetTypeID() {
                let window = ref as! AXUIElement
                if !windows.contains(window) { windows.append(window) }
            }
        }
        return windows
    }

    /// Claude and ChatGPT are Chromium-based apps: Chromium only builds the accessibility tree of the page (and so the
    /// composer's Stop button) once an assistive app asks for it. AXManualAccessibility is Electron's
    /// switch for that; it is re-sent each scan until Claude accepts it, and again after Claude relaunches.
    private func expose(_ root: AXUIElement, pid: pid_t) {
        guard !exposed.contains(pid) else { return }
        var result = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if result == .attributeUnsupported {
            // Some Chromium apps (ChatGPT) refuse Electron's switch but honour the one VoiceOver uses.
            result = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        exposed.insert(pid)   // one try per launch either way
        log.notice("accessibility switch pid \(pid) → \(result.rawValue)")
    }

    /// Walks the window breadth-first looking for the composer's Stop and Send buttons, and notes the
    /// page title on the way (Claude puts the chat's name there).
    private func composerControls(_ window: AXUIElement, app: ChatApp, limit: Int) -> (stop: Bool, send: Bool, page: String?) {
        var queue = [window]
        var index = 0
        var send = false
        var page: String?
        while index < queue.count && index < limit {
            let node = queue[index]
            index += 1
            let role = value(node, kAXRoleAttribute) as? String
            if page == nil, role == "AXWebArea", let title = value(node, kAXTitleAttribute) as? String, !title.isEmpty {
                page = title
            }
            if role == kAXButtonRole {
                let labels = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { value(node, $0) as? String }
                if app.isStop(labels) { return (true, send, page) }
                if ChatApp.isSend(labels) { send = true }
            }
            if queue.count < limit, let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(limit - queue.count))
            }
        }
        return (false, send, page)
    }
}
