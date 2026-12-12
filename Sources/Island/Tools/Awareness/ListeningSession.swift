import AVFoundation
import AwarenessCore
import Speech

/// One run of Awareness listening: the open microphone, with speech recognition and knock detection fed from it.
/// Opening and closing can take seconds while macOS switches audio devices, so both are done off the main thread
/// (see `AwarenessTool.open`); on the main thread they froze the whole island.
final class ListeningSession {
    enum Problem: LocalizedError {
        case micAccess, speechAccess, noMicrophone
        case cannotOpen(String, Error)

        var errorDescription: String? {
            switch self {
            case .micAccess:
                return "Microphone access is off. Allow Island in System Settings > Privacy & Security > Microphone."
            case .speechAccess:
                return "Speech recognition is off. Allow Island in System Settings > Privacy & Security > Speech Recognition."
            case .noMicrophone: return "No microphone found"
            case .cannotOpen(let name, let error): return "Could not open \(name): \(error.localizedDescription)"
            }
        }
    }

    let deviceName: String
    let inputs: [InputDevice]
    let capture = AudioCapture()
    let speech: SpeechListener
    let knocks: KnockDetector?
    let estimator: DirectionEstimator?
    let micChannels: [Int]
    let openedAt = Date()

    /// Opens the microphone and starts listening. The callbacks come on background threads.
    init(config: AwarenessConfig, onHit: @escaping @Sendable (SpeechListener.Hit) -> Void,
         onKnock: @escaping @Sendable (String, Double) -> Void, onDeviceChange: @escaping @Sendable () -> Void) throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw Problem.micAccess }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw Problem.speechAccess }
        inputs = AudioDevices.inputDevices()
        guard let device = AudioDevices.choose(preferred: config.inputDevice) else { throw Problem.noMicrophone }
        deviceName = device.name
        capture.onConfigurationChange = onDeviceChange
        do {
            try capture.start(device: device)
        } catch {
            capture.stop()
            throw Problem.cannotOpen(device.name, error)
        }
        let channels = capture.channelCount

        // Mic layout: config first, then a device preset. Built-in mics give one channel: no direction.
        let preset = MicArrayPreset.preset(deviceName: device.name, channelCount: channels)
        var positions = config.micPositions ?? preset?.positions
        var mics = config.micChannels ?? preset?.micChannels ?? Array(0..<channels)
        if let p = positions, p.count != mics.count || mics.contains(where: { $0 >= channels }) {
            Log.write("micPositions/micChannels don't match the device's \(channels) channels; direction finding off")
            positions = nil
        }
        if positions == nil { mics = Array(0..<channels) }
        micChannels = mics
        capture.mixChannels = mics
        capture.speechChannel = config.speechChannel ?? preset?.speechChannel
        let sampleRate = capture.sampleRate
        estimator = positions.flatMap { $0.count >= 2 ? DirectionEstimator(positions: $0, sampleRate: sampleRate) : nil }

        let speech: SpeechListener
        do {
            speech = try SpeechListener(localeID: config.locale, phrases: config.triggerPhrases,
                                        greetings: config.greetingsEnabled ? config.greetingPhrases : [],
                                        sampleRate: capture.sampleRate, allowServer: config.allowServerRecognition)
        } catch {
            capture.stop()
            throw error
        }
        self.speech = speech
        speech.onHit = onHit
        speech.onStatus = { Log.write($0) }
        speech.onDebug = { Log.write($0) }

        var detector: KnockDetector?
        if config.knocksEnabled {
            do {
                detector = try KnockDetector(sampleRate: capture.sampleRate, threshold: config.knockThreshold)
                detector?.onKnock = onKnock
            } catch {
                Log.write("Knock detection unavailable: \(error.localizedDescription)")
            }
        }
        knocks = detector
        capture.onSpeechBuffer = { [weak speech, weak detector] buffer, frame in
            speech?.append(buffer, startFrame: frame)
            detector?.append(buffer, startFrame: frame)
        }
        speech.start()
    }

    func close() {
        speech.stop()
        knocks?.stop()
        capture.stop()
    }
}
