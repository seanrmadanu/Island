import AppKit
import ApplicationServices

/// Track details and play/pause/skip for each media app.
///
/// macOS has no public "now playing" API, and since macOS 15.4 the private MediaRemote one only
/// answers Apple's own apps. So Island asks each app directly over AppleScript, only while the
/// island is open, and only apps that are already running:
/// - Spotify and Music report the track, artist, artwork and play state.
/// - Browsers report every tab on a media site (YouTube, SoundCloud, ...). With "Allow JavaScript
///   from Apple Events" turned on (Chrome: View > Developer; Safari: Develop menu), Island also
///   reads whether each tab is playing or paused and its volume, and controls each tab on its own.
///   Without it, tabs are still listed, and the buttons send media keys.
/// - Anything else gets media keys, which need Accessibility permission.
@MainActor
final class NowPlaying: ObservableObject {
    struct Track: Equatable {
        var title: String
        var artist: String
        /// nil when unknown (a browser tab without JavaScript access).
        var isPlaying: Bool?
        var artworkURL: URL?
        /// Browser tabs: the address and position, to find the tab again.
        var tabURL: String?
        var window = 0
        var tab = 0
        /// Browser tabs: the page's own volume, 0...1, when JavaScript access is on.
        var volume: Float?
        /// Playback position and length in seconds, when the app reports them, and when the
        /// position was read (so the progress ring can keep moving between reads).
        var position: Double?
        var duration: Double?
        var sampledAt = Date()
        /// Spotify: the track's URI ("spotify:track:…"), for the like button.
        var uri: String?
        /// Apple Music: whether the song is favourited (the heart).
        var favorited: Bool?

        /// 0...1 at `date`, counting forward from the last read while playing.
        func progress(at date: Date) -> Double? {
            guard let position, let duration, duration > 0 else { return nil }
            let now = position + (isPlaying == true ? max(0, date.timeIntervalSince(sampledAt)) : 0)
            return min(1, max(0, now / duration))
        }
    }

    enum Action { case playPause, next, previous }

    /// Keyed by app bundle ID. Spotify and Music have at most one; browsers one per media tab.
    @Published private(set) var tracks: [String: [Track]] = [:]
    @Published private(set) var note: String?

    private enum Kind { case spotify, music, chromium, safari }

    private static let kinds: [String: Kind] = [
        "com.spotify.client": .spotify,
        "com.apple.Music": .music,
        "com.google.Chrome": .chromium, "com.google.Chrome.beta": .chromium, "com.google.Chrome.canary": .chromium,
        "com.brave.Browser": .chromium, "com.microsoft.edgemac": .chromium, "company.thebrowser.Browser": .chromium,
        "com.vivaldi.Vivaldi": .chromium,
        "com.apple.Safari": .safari,
    ]

    private static let mediaSites = ["youtube.com/watch", "music.youtube.com", "youtube.com/shorts", "soundcloud.com/",
                                     "open.spotify.com", "music.apple.com", "twitch.tv/", "netflix.com/watch",
                                     "vimeo.com/", "bandcamp.com", "tidal.com", "deezer.com", "primevideo.com",
                                     "disneyplus.com", "hulu.com/watch", "max.com/video", "podcasts.apple.com"]

    /// Reads a tab's main video/audio element: "playing:80" or "paused:100", or "none".
    private static let stateJS = "(function(){var m=[].slice.call(document.querySelectorAll('video,audio'));var p=m.find(function(e){return !e.paused})||m[0];if(!p)return 'none';return (p.paused?'paused':'playing')+':'+Math.round((p.muted?0:p.volume)*100)+':'+(p.currentTime||0)+':'+(isFinite(p.duration)?p.duration:0)})()"

    private let queue = DispatchQueue(label: "island.nowplaying")
    private var timer: Timer?
    private var busy = false
    private var pendingVolume: (Track, String, Float)?
    private var sendingVolume = false

    /// Open island: checks every 1.5 s. Closed: every 4 s, for the artwork beside the notch.
    func setActive(_ active: Bool) {
        timer?.invalidate()
        timer = nil
        if active { refresh() }
        let t = Timer(timeInterval: active ? 1.5 : 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh() {
        guard !busy else { return }
        // Only ask apps that are already open, so Island never launches one.
        let running = Self.kinds.filter { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.key).isEmpty }
        guard !running.isEmpty else {
            if !tracks.isEmpty { tracks = [:] }
            return
        }
        busy = true
        queue.async {
            var found: [String: [Track]] = [:]
            var denied = false
            var noJS = false
            for (id, kind) in running {
                var error: NSDictionary?
                let result = NSAppleScript(source: Self.readScript(id: id, kind: kind))?.executeAndReturnError(&error)
                if let error, (error[NSAppleScript.errorNumber] as? Int) == -1743 { denied = true }
                guard let text = result?.stringValue, !text.isEmpty, text != "stopped" else { continue }
                let list = Self.parse(text, kind: kind)
                if !list.isEmpty { found[id] = list }
                if (kind == .chromium || kind == .safari) && list.contains(where: { $0.isPlaying == nil }) { noJS = true }
            }
            DispatchQueue.main.async {
                self.busy = false
                if self.tracks != found { self.tracks = found }
                let n: String?
                if denied {
                    n = "Allow Island under System Settings > Privacy & Security > Automation to show tracks."
                } else if noJS {
                    n = "To see which tabs are playing and control each one, turn on Allow JavaScript from Apple Events (Chrome: View > Developer)."
                } else {
                    n = nil
                }
                if self.note != n { self.note = n }
            }
        }
    }

    // MARK: - Reading

    private static func readScript(id: String, kind: Kind) -> String {
        switch kind {
        case .spotify:
            return """
                tell application id "\(id)"
                    if player state is stopped then return "stopped"
                    set t to current track
                    return (player state as string) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & (artwork url of t) & linefeed & (player position as string) & linefeed & (((duration of t) / 1000) as string) & linefeed & (id of t)
                end tell
                """
        case .music:
            return """
                tell application id "\(id)"
                    if player state is stopped then return "stopped"
                    set t to current track
                    set fav to ""
                    try
                        set fav to (favorited of t) as string
                    on error
                        try
                            set fav to (loved of t) as string
                        end try
                    end try
                    return (player state as string) & linefeed & (name of t) & linefeed & (artist of t) & linefeed & "" & linefeed & (player position as string) & linefeed & (duration of t as string) & linefeed & fav
                end tell
                """
        case .chromium, .safari:
            let titleTerm = kind == .safari ? "name" : "title"
            let run = kind == .safari ? "do JavaScript \"\(esc(stateJS))\" in t" : "execute t javascript \"\(esc(stateJS))\""
            let test = mediaSites.map { "u contains \"\($0)\"" }.joined(separator: " or ")
            // One line per media tab: title, URL, state, window number, tab number (tab-separated).
            return """
                set out to ""
                set sep to ASCII character 9
                tell application id "\(id)"
                    set wi to 0
                    repeat with w in windows
                        set wi to wi + 1
                        set ti to 0
                        repeat with t in tabs of w
                            set ti to ti + 1
                            set u to URL of t
                            if u is not missing value and (\(test)) then
                                set st to "?"
                                try
                                    set r to \(run)
                                    if r is not missing value then set st to r
                                end try
                                set out to out & (\(titleTerm) of t) & sep & u & sep & st & sep & wi & sep & ti & linefeed
                            end if
                        end repeat
                    end repeat
                end tell
                return out
                """
        }
    }

    private static func parse(_ text: String, kind: Kind) -> [Track] {
        switch kind {
        case .spotify, .music:
            let parts = text.components(separatedBy: "\n")
            guard parts.count >= 3 else { return [] }
            var track = Track(title: parts[1], artist: parts[2], isPlaying: parts[0] == "playing",
                              artworkURL: parts.count > 3 && !parts[3].isEmpty ? URL(string: parts[3]) : nil)
            if parts.count > 5 {
                track.position = number(parts[4])
                track.duration = number(parts[5])
            }
            if parts.count > 6 {
                let extra = parts[6].trimmingCharacters(in: .whitespaces)
                if kind == .spotify { track.uri = extra.isEmpty ? nil : extra }
                else if extra == "true" || extra == "false" { track.favorited = extra == "true" }
            }
            return [track]
        case .chromium, .safari:
            return text.components(separatedBy: "\n").compactMap { line in
                let f = line.components(separatedBy: "\t")
                guard f.count >= 5 else { return nil }
                let url = f[1]
                var title = f[0]
                for suffix in [" - YouTube Music", " - YouTube", " | Netflix", " - Twitch", " | SoundCloud"] where title.hasSuffix(suffix) {
                    title = String(title.dropLast(suffix.count))
                }
                title = title.replacingOccurrences(of: #"^\(\d+\) "#, with: "", options: .regularExpression)
                let host = URL(string: url)?.host?.replacingOccurrences(of: "www.", with: "") ?? ""
                let site = host.contains("youtube") ? (host.hasPrefix("music.") ? "YouTube Music" : "YouTube") : host
                var playing: Bool?
                var volume: Float?
                let state = f[2].components(separatedBy: ":")
                if state[0] == "playing" || state[0] == "paused" {
                    playing = state[0] == "playing"
                    if state.count > 1, let v = Float(state[1]) { volume = v / 100 }
                } else if state[0] == "none" {
                    playing = false
                }
                var track = Track(title: title, artist: site, isPlaying: playing, artworkURL: youtubeThumbnail(url),
                                  tabURL: url, window: Int(f[3]) ?? 0, tab: Int(f[4]) ?? 0, volume: volume)
                if state.count > 3 {
                    track.position = number(state[2])
                    track.duration = number(state[3])
                }
                return track
            }
        }
    }

    /// AppleScript may write decimals with a comma, depending on the Mac's region.
    private static func number(_ s: String) -> Double? {
        Double(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    private static func youtubeThumbnail(_ url: String) -> URL? {
        guard let comps = URLComponents(string: url), comps.host?.contains("youtube") == true else { return nil }
        let id = comps.queryItems?.first { $0.name == "v" }?.value
            ?? (comps.path.hasPrefix("/shorts/") ? String(comps.path.dropFirst(8)) : nil)
        return id.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/mqdefault.jpg") }
    }

    // MARK: - Controls

    func perform(_ action: Action, bundleID: String, track: NowPlaying.Track?) {
        guard let kind = Self.kinds[bundleID] else { sendMediaKey(action); return }
        let script: String
        switch kind {
        case .spotify, .music:
            let verb = action == .playPause ? "playpause" : (action == .next ? "next track" : "previous track")
            script = "tell application id \"\(bundleID)\" to \(verb)"
        case .chromium, .safari:
            guard let track, track.tabURL != nil else { sendMediaKey(action); return }
            script = Self.tabScript(bundleID: bundleID, kind: kind, track: track, js: Self.javaScript(action))
        }
        run(script, kind: kind, fallback: action)
    }

    /// Apple Music: favourites (hearts) or un-favourites the song playing now.
    func setFavorite(_ on: Bool, bundleID: String) {
        let script = """
            tell application id "\(bundleID)"
                try
                    set favorited of current track to \(on)
                on error
                    set loved of current track to \(on)
                end try
            end tell
            """
        queue.async {
            var error: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&error)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
        }
    }

    /// Jumps to `seconds` in the song or video. Shows the new position right away, then asks the app.
    func seek(to seconds: Double, bundleID: String, track: Track) {
        guard let kind = Self.kinds[bundleID] else { return }
        let s = max(0, seconds)
        if var list = tracks[bundleID],
           let i = list.firstIndex(where: { $0.tabURL == track.tabURL && $0.window == track.window && $0.tab == track.tab }) {
            list[i].position = s
            list[i].sampledAt = Date()
            tracks[bundleID] = list
        }
        let script: String
        switch kind {
        case .spotify, .music:
            script = "tell application id \"\(bundleID)\" to set player position to \(String(format: "%.2f", s))"
        case .chromium, .safari:
            guard track.tabURL != nil else { return }
            let js = "(function(){var m=[].slice.call(document.querySelectorAll('video,audio'));var p=m.find(function(e){return !e.paused})||m[0];if(!p)return 'none';p.currentTime=\(String(format: "%.2f", s));return 'ok'})()"
            script = Self.tabScript(bundleID: bundleID, kind: kind, track: track, js: js)
        }
        queue.async {
            var error: NSDictionary?
            _ = NSAppleScript(source: script)?.executeAndReturnError(&error)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
        }
    }

    /// Sets one browser tab's own volume (0...1). Coalesced while a knob is being dragged.
    func setTabVolume(_ value: Float, bundleID: String, track: Track) {
        guard let kind = Self.kinds[bundleID], kind == .chromium || kind == .safari else { return }
        let v = min(1, max(0, value))
        // Show it right away.
        if var list = tracks[bundleID], let i = list.firstIndex(where: { $0.tabURL == track.tabURL }) {
            list[i].volume = v
            tracks[bundleID] = list
        }
        pendingVolume = (track, bundleID, v)
        guard !sendingVolume else { return }
        sendNextVolume()
    }

    private func sendNextVolume() {
        guard let (track, bundleID, v) = pendingVolume, let kind = Self.kinds[bundleID] else {
            sendingVolume = false
            return
        }
        pendingVolume = nil
        sendingVolume = true
        let js = "(function(){var m=document.querySelectorAll('video,audio');for(var i=0;i<m.length;i++){m[i].muted=false;m[i].volume=\(v)}return 'ok'})()"
        let script = Self.tabScript(bundleID: bundleID, kind: kind, track: track, js: js)
        queue.async {
            var error: NSDictionary?
            _ = NSAppleScript(source: script)?.executeAndReturnError(&error)
            DispatchQueue.main.async { self.sendNextVolume() }
        }
    }

    private func run(_ script: String, kind: Kind, fallback action: Action) {
        queue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
            let failed = error != nil || result?.stringValue == "notfound"
            DispatchQueue.main.async {
                if failed && (kind == .chromium || kind == .safari) {
                    self.note = "To control each tab, turn on Allow JavaScript from Apple Events (Chrome: View > Developer). Using media keys for now."
                    self.sendMediaKey(action)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refresh() }
            }
        }
    }

    private static func javaScript(_ action: Action) -> String {
        switch action {
        case .playPause:
            return "(function(){var m=[].slice.call(document.querySelectorAll('video,audio'));var p=m.find(function(e){return !e.paused})||m[0];if(!p)return 'none';if(p.paused){p.play()}else{p.pause()}return 'ok'})()"
        case .next:
            return "(function(){var b=document.querySelector('.ytp-next-button,.next-button,[aria-label=\"Next\"],[data-testid=\"control-button-skip-forward\"]');if(b){b.click();return 'ok'}var m=document.querySelector('video,audio');if(m){m.currentTime=Math.min(m.duration||1e9,m.currentTime+10)}return 'ok'})()"
        case .previous:
            return "(function(){var m=document.querySelector('video,audio');if(m){m.currentTime=Math.max(0,m.currentTime-10)}return 'ok'})()"
        }
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Runs JavaScript in one tab: first at its last known position, otherwise wherever its URL is now.
    private static func tabScript(bundleID: String, kind: Kind, track: Track, js: String) -> String {
        let url = esc(track.tabURL ?? "")
        let run = kind == .safari ? "do JavaScript \"\(esc(js))\" in t" : "execute t javascript \"\(esc(js))\""
        return """
            tell application id "\(bundleID)"
                try
                    set t to tab \(track.tab) of window \(track.window)
                    if URL of t is "\(url)" then
                        \(run)
                        return "ok"
                    end if
                end try
                repeat with w in windows
                    repeat with t in tabs of w
                        if URL of t is "\(url)" then
                            \(run)
                            return "ok"
                        end if
                    end repeat
                end repeat
            end tell
            return "notfound"
            """
    }

    /// Sends a keyboard media key, the same as pressing it. Goes to whatever macOS thinks is playing.
    private static var askedForAccessibility = false

    private func sendMediaKey(_ action: Action) {
        let key: Int32 = action == .playPause ? 16 : (action == .next ? 17 : 18)
        // Ask macOS once per launch, not on every press (it would show the same dialog again and again).
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: !Self.askedForAccessibility] as CFDictionary
        Self.askedForAccessibility = true
        guard AXIsProcessTrustedWithOptions(options) else {
            note = "Media keys need Island in System Settings > Privacy & Security > Accessibility. "
                + "For browser tabs, turn on Allow JavaScript from Apple Events (Chrome: View > Developer) instead."
            return
        }
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = Int((key << 16) | ((down ? 0xA : 0xB) << 8))
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags,
                                           timestamp: 0, windowNumber: 0, context: nil,
                                           subtype: 8, data1: data1, data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// One row in the media column: an app's audio, or one browser tab, plus what it's playing.
struct MediaItem: Identifiable, Equatable {
    /// Small rows shown under the two big cards; any more are summed up as "+ N more".
    static let maxRows = 5

    var source: AppVolumes.Source
    var track: NowPlaying.Track?
    var id: String { source.id + "#" + (track?.tabURL ?? "") + "#\(track?.window ?? 0).\(track?.tab ?? 0)" }

    var isPlaying: Bool { track?.isPlaying ?? source.isPlaying }
    var title: String { track?.title ?? source.name }
    var subtitle: String { track?.artist ?? (isPlaying ? "Playing" : "Paused") }
    /// A browser tab whose own volume Island can set (JavaScript access is on).
    var hasTabVolume: Bool { track?.tabURL != nil && track?.volume != nil }
    /// What the knob shows: the tab's own volume, or the whole app's.
    var knobValue: Float { hasTabVolume ? track!.volume! : source.gain }

    /// Music and video apps that are playing, or paused with something loaded. Each browser
    /// tab on a media site gets its own item. Playing first.
    /// For checking the layout with nothing playing: `ISLAND_HIDE_MEDIA=1`.
    static let debugHidden = ProcessInfo.processInfo.environment["ISLAND_HIDE_MEDIA"] != nil

    static func list(sources: [AppVolumes.Source], tracks: [String: [NowPlaying.Track]]) -> [MediaItem] {
        if debugHidden { return [] }
        var items: [MediaItem] = []
        for source in sources {
            let list = tracks[source.bundleID] ?? []
            if list.isEmpty {
                if source.isPlaying || source.gain != 1 { items.append(MediaItem(source: source, track: nil)) }
            } else {
                // A tab with unknown state (no JavaScript access) takes the app's state only when it's the only tab.
                for var t in list {
                    if t.isPlaying == nil { t.isPlaying = list.count == 1 ? source.isPlaying : false }
                    items.append(MediaItem(source: source, track: t))
                }
            }
        }
        return items.enumerated()
            .sorted { a, b in
                let ka = a.element.isPlaying ? 0 : 1, kb = b.element.isPlaying ? 0 : 1
                return ka != kb ? ka < kb : a.offset < b.offset
            }
            .map(\.element)
    }
}
