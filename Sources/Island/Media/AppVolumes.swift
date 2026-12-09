import AppKit
import AudioToolbox
import CoreAudio
import Darwin

/// Which apps count as music or video sources. Only these get a row and a volume knob, so
/// apps that just make interface sounds (design tools, chat apps) stay out of the way.
enum MediaApps {
    static let bundleIDs: Set<String> = [
        "com.spotify.client", "com.apple.Music", "com.apple.podcasts", "com.apple.TV",
        "com.apple.QuickTimePlayerX", "org.videolan.vlc", "com.colliderli.iina",
        "com.tidal.desktop", "com.amazon.music", "com.deezer.deezer-desktop", "com.soundcloud.desktop",
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "com.apple.Safari", "company.thebrowser.Browser", "com.brave.Browser",
        "com.microsoft.edgemac", "org.mozilla.firefox", "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi", "app.zen-browser.zen", "com.openai.atlas",
    ]

    static func isMedia(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return bundleIDs.contains(bundleID)
    }
}

/// Per-app volume, without installing an audio driver.
///
/// macOS 14.2 added Core Audio "process taps". To change one app's volume, Island taps that app's
/// output (which mutes the app's own sound), scales the samples, and plays them on the current
/// output device. At 100% no tap exists at all, so the app plays exactly as before. If Island
/// quits or crashes, macOS removes the taps and every app goes back to normal.
@MainActor
final class AppVolumes: ObservableObject {
    struct Source: Identifiable, Equatable {
        /// Path of the app bundle the sound comes from (helpers are grouped under their app).
        let id: String
        let name: String
        let bundleID: String
        let icon: NSImage?
        let processObjects: [AudioObjectID]
        let isPlaying: Bool
        var gain: Float

        static func == (a: Source, b: Source) -> Bool {
            a.id == b.id && a.name == b.name && a.processObjects == b.processObjects
                && a.isPlaying == b.isPlaying && a.gain == b.gain
        }
    }

    /// Music and video apps that have audio open (playing or not).
    @Published private(set) var sources: [Source] = []
    @Published private(set) var note: String?

    static let maxGain: Float = 1.5
    private var gains: [String: Float] = [:]
    private var taps: [String: ProcessTap] = [:]
    private var outputUID: String?
    private var timer: Timer?
    private var iconCache: [String: NSImage] = [:]

    func start() {
        refresh()
        schedule(every: 4)   // closed at launch
    }

    /// Every 1.5 s while the island is open (the list is on screen) or an app's volume is changed (its tap has
    /// to follow new processes); every 4 s otherwise, which is enough for the artwork beside the notch.
    func setActive(_ open: Bool) {
        let interval: TimeInterval = open || !taps.isEmpty ? 1.5 : 4
        if timer?.timeInterval != interval { schedule(every: interval) }
        if open { refresh() }
    }

    private func schedule(every interval: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        taps.values.forEach { $0.stop() }
        taps = [:]
    }

    /// Called continuously while a knob is dragged (`final` false) and once when it's let go.
    func setGain(_ id: String, _ value: Float, final: Bool) {
        var v = min(Self.maxGain, max(0, value))
        if abs(v - 1) < 0.04 { v = 1 } // a soft click at 100%
        gains[id] = v == 1 ? nil : v
        if let tap = taps[id] {
            tap.gain = v
            publish(id, v)
            if final { refresh() }
        } else if gains[id] != nil {
            refresh() // starts a tap
        } else {
            publish(id, v)
        }
    }

    private func publish(_ id: String, _ gain: Float) {
        guard let i = sources.firstIndex(where: { $0.id == id }), sources[i].gain != gain else { return }
        sources[i].gain = gain
    }

    func refresh() {
        let output = CoreAudioHelpers.defaultOutputUID()
        if output != outputUID {
            // Headphones plugged in, AirPods connected, etc. Rebuild every tap on the new device.
            outputUID = output
            taps.values.forEach { $0.stop() }
            taps = [:]
        }

        // Every audio process of every media app, grouped under its app. Quiet helpers are kept
        // in the group too, so a new tab's sound doesn't slip past a changed volume.
        let me = getpid()
        var groups: [String: (name: String, bundleID: String, objects: [AudioObjectID], playing: Bool)] = [:]
        for object in CoreAudioHelpers.processObjects() {
            let pid = CoreAudioHelpers.pid(of: object)
            guard pid > 0, pid != me else { continue }
            let owner = Self.owner(pid: pid, bundleID: CoreAudioHelpers.bundleID(of: object))
            guard MediaApps.isMedia(owner.bundleID) else { continue }
            let playing = CoreAudioHelpers.isRunningOutput(object)
            var g = groups[owner.key] ?? (owner.name, owner.bundleID ?? "", [], false)
            g.objects.append(object)
            g.playing = g.playing || playing
            groups[owner.key] = g
        }

        // Apply volumes.
        var problem: String?
        for (key, tap) in taps where gains[key] == nil || groups[key] == nil {
            tap.stop()
            taps[key] = nil
        }
        if let outputUID {
            for (key, group) in groups {
                guard let gain = gains[key] else { continue }
                let objects = group.objects.sorted()
                if let tap = taps[key], tap.processObjects == objects {
                    tap.gain = gain
                    continue
                }
                taps[key]?.stop()
                taps[key] = nil
                let tap = ProcessTap(processObjects: objects, gain: gain)
                do {
                    try tap.start(outputUID: outputUID)
                    taps[key] = tap
                } catch {
                    problem = "Couldn\u{2019}t change \(group.name)\u{2019}s volume: \(error.localizedDescription)"
                    gains[key] = nil
                }
            }
        }

        let list = groups.map { key, g in
            Source(id: key, name: g.name, bundleID: g.bundleID, icon: icon(for: key),
                   processObjects: g.objects.sorted(), isPlaying: g.playing, gain: gains[key] ?? 1)
        }
        .sorted { ($0.isPlaying ? 0 : 1, $0.name) < ($1.isPlaying ? 0 : 1, $1.name) }
        if list != sources { sources = list }
        if let problem { note = problem } else if note != nil && taps.isEmpty { note = nil }
    }

    /// Finds the app a process belongs to. Browser and app helpers live inside the app bundle,
    /// so the outermost ".app" in the process's path names the app. Safari's audio comes from a
    /// shared WebKit process outside any app, so it's labelled Safari.
    nonisolated static func owner(pid: pid_t, bundleID: String?) -> (key: String, name: String, bundleID: String?) {
        var buffer = [CChar](repeating: 0, count: 4096)
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
        if let range = path.range(of: ".app/") {
            let full = String(path[..<range.upperBound].dropLast())
            // Looking up an app's display name and bundle asks LaunchServices, which was most of Island's CPU use
            // while closed (every audio process, every 1.5 s). An app's name doesn't change, so it's kept.
            ownerCache.lock()
            let cached = ownerCache.apps[full]
            ownerCache.unlock()
            if let cached { return (full, cached.name, cached.bundleID ?? bundleID) }
            let name = FileManager.default.displayName(atPath: full).replacingOccurrences(of: ".app", with: "")
            let id = Bundle(path: full)?.bundleIdentifier
            ownerCache.lock()
            ownerCache.apps[full] = (name, id)
            ownerCache.unlock()
            return (full, name, id ?? bundleID)
        }
        if let bundleID, bundleID.hasPrefix("com.apple.WebKit") {
            return ("/Applications/Safari.app", "Safari", "com.apple.Safari")
        }
        if let app = NSRunningApplication(processIdentifier: pid), let name = app.localizedName {
            return (app.bundleURL?.path ?? "pid:\(pid)", name, app.bundleIdentifier ?? bundleID)
        }
        let name = path.isEmpty ? (bundleID ?? "Process \(pid)") : (path as NSString).lastPathComponent
        return ("pid:\(pid)", name, bundleID)
    }

    private final class OwnerCache: NSLock, @unchecked Sendable {
        var apps: [String: (name: String, bundleID: String?)] = [:]
    }
    nonisolated private static let ownerCache = OwnerCache()

    private func icon(for key: String) -> NSImage? {
        guard key.hasPrefix("/") else { return nil }
        if let cached = iconCache[key] { return cached }
        let path = key == "/Applications/Safari.app" && !FileManager.default.fileExists(atPath: key)
            ? "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app" : key
        let image = NSWorkspace.shared.icon(forFile: path)
        iconCache[key] = image
        return image
    }
}

// MARK: - One tap: an app's sound, scaled and played on the output device

enum TapError: LocalizedError {
    case createTap(OSStatus)
    case createAggregate(OSStatus)
    case ioProc(OSStatus)
    case startDevice(OSStatus)

    var errorDescription: String? {
        switch self {
        case .createTap(let s): return "macOS refused the audio tap (error \(s)). Allow Island under System Settings > Privacy & Security > Screen & System Audio Recording."
        case .createAggregate(let s): return "couldn\u{2019}t set up the output (error \(s))"
        case .ioProc(let s): return "couldn\u{2019}t start audio processing (error \(s))"
        case .startDevice(let s): return "couldn\u{2019}t start the output (error \(s))"
        }
    }
}

/// Read on the real-time audio thread. A plain Float store/load is safe enough for a volume value.
final class GainBox: @unchecked Sendable {
    var value: Float
    init(_ value: Float) { self.value = value }
}

final class ProcessTap {
    let processObjects: [AudioObjectID]
    private let box: GainBox
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    var gain: Float {
        get { box.value }
        set { box.value = newValue }
    }

    init(processObjects: [AudioObjectID], gain: Float) {
        self.processObjects = processObjects
        box = GainBox(gain)
    }

    deinit { stop() }

    func start(outputUID: String) throws {
        let description = CATapDescription(stereoMixdownOfProcesses: processObjects)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true

        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw TapError.createTap(status) }
        tapID = tap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Island volume",
            kAudioAggregateDeviceUIDKey: "local.island.volume." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg)
        guard status == noErr else { stop(); throw TapError.createAggregate(status) }
        aggregateID = agg

        let box = self.box
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, agg, nil) { _, input, _, output, _ in
            ProcessTap.render(input: input, output: output, gain: box.value)
        }
        guard status == noErr, let procID else { stop(); throw TapError.ioProc(status) }

        // Headsets like AirPods also have a mic. Switch off every input stream except the tap,
        // so routing music through here never opens the mic (which drops AirPods to call quality).
        CoreAudioHelpers.enableOnlyLastInputStream(device: agg, procID: procID)

        status = AudioDeviceStart(agg, procID)
        guard status == noErr else { stop(); throw TapError.startDevice(status) }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    /// Real-time audio thread. The tap's stereo stream is the last input; copy it to every output
    /// channel pair with the gain applied. No allocation, no locks.
    static func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>, gain: Float) {
        let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputs = UnsafeMutableAudioBufferListPointer(output)

        // Find the tap's left and right channels: the last two input channels that have data.
        var right: UnsafeMutablePointer<Float>?
        var rightStride = 1
        var left: UnsafeMutablePointer<Float>?
        var leftStride = 1
        var frames = Int.max
        var i = inputs.count - 1
        while i >= 0 && left == nil {
            let b = inputs[i]
            if let data = b.mData?.assumingMemoryBound(to: Float.self), b.mNumberChannels > 0 {
                let n = Int(b.mNumberChannels)
                frames = min(frames, Int(b.mDataByteSize) / (4 * n))
                if right == nil {
                    right = data + (n - 1)
                    rightStride = n
                    if n >= 2 { left = data + (n - 2); leftStride = n }
                } else {
                    left = data + (n - 1)
                    leftStride = n
                }
            }
            i -= 1
        }
        if left == nil { left = right; leftStride = rightStride }
        if frames == Int.max { frames = 0 }

        var channel = 0
        for o in 0..<outputs.count {
            let b = outputs[o]
            guard let out = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let n = max(1, Int(b.mNumberChannels))
            let outFrames = Int(b.mDataByteSize) / (4 * n)
            for c in 0..<n {
                let global = channel + c
                let src: UnsafeMutablePointer<Float>? = global == 0 ? left : (global == 1 ? right : nil)
                let stride = global == 0 ? leftStride : rightStride
                for f in 0..<outFrames {
                    var v: Float = 0
                    if let src, f < frames {
                        v = src[f * stride] * gain
                        if v > 1 { v = 1 } else if v < -1 { v = -1 }
                    }
                    out[f * n + c] = v
                }
            }
            channel += n
        }
    }
}

// MARK: - Core Audio property helpers

enum CoreAudioHelpers {
    private static func fourCC(_ s: String) -> UInt32 {
        s.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    // Spelled out so this builds on any SDK that has process taps.
    static let processObjectList = fourCC("prs#") // kAudioHardwarePropertyProcessObjectList
    static let processPID = fourCC("ppid")        // kAudioProcessPropertyPID
    static let processBundleID = fourCC("pbid")   // kAudioProcessPropertyBundleID
    static let processRunningOutput = fourCC("piro") // kAudioProcessPropertyIsRunningOutput

    private static func address(_ selector: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func processObjects() -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(processObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func pid(of object: AudioObjectID) -> pid_t {
        var addr = address(processPID)
        var value: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return -1 }
        return value
    }

    static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        var addr = address(processRunningOutput)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return false }
        return value != 0
    }

    static func bundleID(of object: AudioObjectID) -> String? {
        string(object, processBundleID)
    }

    static func defaultOutputUID() -> String? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    private static func string(_ object: AudioObjectID, _ selector: UInt32) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let value else { return nil }
        let s = value.takeRetainedValue() as String
        return s.isEmpty ? nil : s
    }

    /// Sets the IOProc's input stream usage so only the last input stream (the tap) runs.
    static func enableOnlyLastInputStream(device: AudioObjectID, procID: AudioDeviceIOProcID) {
        var addr = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr else { return }
        let streams = Int(size) / MemoryLayout<AudioStreamID>.size
        guard streams > 1 else { return }

        // struct AudioHardwareIOProcStreamUsage { void* mIOProc; UInt32 mNumberStreams; UInt32 mStreamIsOn[]; }
        let pointerSize = MemoryLayout<UnsafeRawPointer>.size
        let byteCount = pointerSize + 4 + 4 * streams
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 8)
        defer { raw.deallocate() }
        raw.storeBytes(of: unsafeBitCast(procID, to: UnsafeRawPointer.self), as: UnsafeRawPointer.self)
        raw.storeBytes(of: UInt32(streams), toByteOffset: pointerSize, as: UInt32.self)
        for s in 0..<streams {
            raw.storeBytes(of: UInt32(s == streams - 1 ? 1 : 0), toByteOffset: pointerSize + 4 + 4 * s, as: UInt32.self)
        }
        var usage = address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        _ = AudioObjectSetPropertyData(device, &usage, 0, nil, UInt32(byteCount), raw)
    }
}
