import Foundation

/// User settings, stored as JSON at ~/Library/Application Support/Awareness/config.json.
/// Every field is optional in the file; missing ones fall back to the defaults below.
public struct AwarenessConfig: Codable, Equatable {
    /// Words or phrases that count as someone calling you. Spelling variants help: speech
    /// recognition may write "Sean" as "Shawn" or "Shaun".
    public var triggerPhrases: [String] = ["Sean", "Shawn", "Shaun", "excuse me", "scuse me"]
    /// Casual call-outs. Because they're common words, these only alert when said on their own
    /// after a pause, followed by a few words at most (see CallOutGate).
    public var greetingPhrases: [String] = ["hey", "hi", "yo", "ey", "ay", "bro", "what's up", "whats up",
                                            "wassup", "sup", "hello", "oi", "hey you", "yo bro"]
    public var greetingsEnabled: Bool = true
    /// Alert on knocking (and doorbells), using macOS's built-in sound classifier.
    public var knocksEnabled: Bool = true
    /// How sure the classifier must be (0...1) before a knock alerts. Higher = fewer false alarms.
    public var knockThreshold: Double = 0.7
    /// Part of the input device name to use, e.g. "ReSpeaker" or "MacBook Pro Microphone".
    /// Empty = pick automatically (the non-Bluetooth input with the most channels).
    public var inputDevice: String = ""
    /// Which input channels are the individual mics, in the same order as `micPositions`.
    /// nil = use the preset for the device, or all channels.
    public var micChannels: [Int]? = nil
    /// Mic positions in meters, [x, y] with x = right and y = front, as the array sits on your desk.
    /// nil = use the preset for the device.
    public var micPositions: [[Double]]? = nil
    /// Channel fed to speech recognition. nil = average of the mic channels.
    public var speechChannel: Int? = nil
    /// Set by "Calibrate front": the array's own angle that points at your front.
    public var frontOffsetDegrees: Double = 0
    /// Swap left and right (if the array is wired or placed mirrored).
    public var mirror: Bool = false
    /// Ignore repeats of the same word within this many seconds (different words still alert).
    public var cooldownSeconds: Double = 2
    /// How long the overlay stays up.
    public var overlaySeconds: Double = 5
    /// Play a short sound in your headphones on an alert.
    public var playSound: Bool = true
    /// A macOS system sound name: Glass, Ping, Pop, Purr, Tink, Submarine, ...
    public var soundName: String = "Glass"
    /// Below this direction confidence (0...1) the overlay says the direction is unclear.
    public var minConfidence: Double = 0.12
    /// Speech recognition language.
    public var locale: String = "en-US"
    /// Keep false to guarantee audio never leaves the Mac. If on-device recognition is unavailable,
    /// the app refuses to start listening instead of falling back to Apple's servers.
    public var allowServerRecognition: Bool = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AwarenessConfig()
        triggerPhrases = try c.decodeIfPresent([String].self, forKey: .triggerPhrases) ?? d.triggerPhrases
        greetingPhrases = try c.decodeIfPresent([String].self, forKey: .greetingPhrases) ?? d.greetingPhrases
        greetingsEnabled = try c.decodeIfPresent(Bool.self, forKey: .greetingsEnabled) ?? d.greetingsEnabled
        knocksEnabled = try c.decodeIfPresent(Bool.self, forKey: .knocksEnabled) ?? d.knocksEnabled
        knockThreshold = try c.decodeIfPresent(Double.self, forKey: .knockThreshold) ?? d.knockThreshold
        inputDevice = try c.decodeIfPresent(String.self, forKey: .inputDevice) ?? d.inputDevice
        micChannels = try c.decodeIfPresent([Int].self, forKey: .micChannels)
        micPositions = try c.decodeIfPresent([[Double]].self, forKey: .micPositions)
        speechChannel = try c.decodeIfPresent(Int.self, forKey: .speechChannel)
        frontOffsetDegrees = try c.decodeIfPresent(Double.self, forKey: .frontOffsetDegrees) ?? d.frontOffsetDegrees
        mirror = try c.decodeIfPresent(Bool.self, forKey: .mirror) ?? d.mirror
        cooldownSeconds = try c.decodeIfPresent(Double.self, forKey: .cooldownSeconds) ?? d.cooldownSeconds
        overlaySeconds = try c.decodeIfPresent(Double.self, forKey: .overlaySeconds) ?? d.overlaySeconds
        playSound = try c.decodeIfPresent(Bool.self, forKey: .playSound) ?? d.playSound
        soundName = try c.decodeIfPresent(String.self, forKey: .soundName) ?? d.soundName
        minConfidence = try c.decodeIfPresent(Double.self, forKey: .minConfidence) ?? d.minConfidence
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? d.locale
        allowServerRecognition = try c.decodeIfPresent(Bool.self, forKey: .allowServerRecognition) ?? d.allowServerRecognition
    }

    /// Converts an angle in the mic array's frame into one relative to you.
    public func userAzimuth(fromArray arrayAzimuth: Double) -> Double {
        let a = Angle.normalize(arrayAzimuth - frontOffsetDegrees)
        return mirror ? Angle.normalize(360 - a) : a
    }
}

/// Mic layout for a known device.
public struct MicArrayPreset: Equatable {
    public var name: String
    public var micChannels: [Int]
    public var positions: [[Double]]
    public var speechChannel: Int?

    /// ReSpeaker USB Mic Array v2.0 with the 6-channel firmware: channel 0 is its own beamformed,
    /// noise-suppressed output (good for speech recognition), channels 1-4 are the raw mics,
    /// which sit on a 32 mm radius circle. Positions follow the layout used by the ODAS project;
    /// run "Calibrate front" (and "Mirror" if left/right come out swapped) after placing it.
    public static let respeakerUSB4 = MicArrayPreset(
        name: "ReSpeaker USB 4-mic",
        micChannels: [1, 2, 3, 4],
        positions: [[-0.032, 0], [0, -0.032], [0.032, 0], [0, 0.032]],
        speechChannel: 0)

    /// Picks a layout for a device by name and channel count. Returns nil when direction finding
    /// is impossible (one channel) or the layout is unknown and the user has not configured one.
    public static func preset(deviceName: String, channelCount: Int) -> MicArrayPreset? {
        let lower = deviceName.lowercased()
        if lower.contains("respeaker") && channelCount >= 5 { return respeakerUSB4 }
        if channelCount == 2 {
            // Generic stereo input (stereo USB mic, two lavs into an interface, ...). Spacing is a
            // guess: left/right comes out right, but the exact angle needs real micPositions.
            return MicArrayPreset(name: "Stereo pair (assumed 10 cm apart)",
                                  micChannels: [0, 1],
                                  positions: [[-0.05, 0], [0.05, 0]],
                                  speechChannel: nil)
        }
        return nil
    }
}
