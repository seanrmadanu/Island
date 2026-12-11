import AVFoundation
import AudioToolbox
import AwarenessCore

enum CaptureError: LocalizedError {
    case noAudioUnit
    case cannotSelectDevice(OSStatus)
    case noInputFormat

    var errorDescription: String? {
        switch self {
        case .noAudioUnit: return "Could not access the audio input unit."
        case .cannotSelectDevice(let s): return "Could not switch to the chosen input device (error \(s))."
        case .noInputFormat: return "The input device reports no audio format. Is microphone access allowed?"
        }
    }
}

/// Captures every channel of one input device into a ring buffer, and hands a mono mix to
/// speech recognition. Nothing is written to disk or sent anywhere.
final class AudioCapture {
    private var engine = AVAudioEngine()
    private(set) var sampleRate: Double = 0
    private(set) var channelCount = 0
    private(set) var ring: MultiChannelRingBuffer?
    /// Channel used for speech recognition; nil = average of `mixChannels`.
    var speechChannel: Int?
    var mixChannels: [Int] = []
    /// Called on the audio thread with a mono buffer and the absolute frame index of its first sample.
    var onSpeechBuffer: (@Sendable (AVAudioPCMBuffer, Int64) -> Void)?
    /// When the last buffer arrived (nil: none yet). Read on the main thread for the no-audio check.
    private let lastLock = NSLock()
    private var _lastBuffer: Date?
    var lastBuffer: Date? { lastLock.lock(); defer { lastLock.unlock() }; return _lastBuffer }
    private var levelPeak: Float = 0
    private var levelSince = Date()
    /// Called on the main thread when the device or its format changes (e.g. unplugged).
    var onConfigurationChange: (@Sendable () -> Void)?
    private var monoFormat: AVAudioFormat?
    private var observer: NSObjectProtocol?

    func start(device: InputDevice?) throws {
        engine = AVAudioEngine()
        let input = engine.inputNode
        if let device {
            guard let unit = input.audioUnit else { throw CaptureError.noAudioUnit }
            var id = device.id
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                              kAudioUnitScope_Global, 0, &id,
                                              UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr { throw CaptureError.cannotSelectDevice(status) }
        }
        // The device's own format: after switching device the output side can still report the old device's
        // rate (44.1 kHz for a 48 kHz mic), and a tap in that format is refused, so no audio ever arrives.
        let hw = input.inputFormat(forBus: 0)
        let format = hw.sampleRate > 0 && hw.channelCount > 0 ? hw : input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw CaptureError.noInputFormat }
        sampleRate = format.sampleRate
        channelCount = Int(format.channelCount)
        ring = MultiChannelRingBuffer(channelCount: channelCount, capacity: Int(sampleRate * 8))
        monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                          object: engine, queue: .main) { [weak self] _ in
            self?.onConfigurationChange?()
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard let ring, let monoFormat, let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        lastLock.lock(); _lastBuffer = Date(); lastLock.unlock()
        let chs = Int(buffer.format.channelCount)
        let interleaved = buffer.format.isInterleaved
        @inline(__always) func sample(_ ch: Int, _ f: Int) -> Float {
            let c = min(ch, chs - 1)
            return interleaved ? data[0][f * chs + c] : data[c][f]
        }
        let start = ring.append(frames: frames) { ch, f in sample(ch, f) }

        guard let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
              let out = mono.floatChannelData?[0] else { return }
        mono.frameLength = AVAudioFrameCount(frames)
        if let sc = speechChannel, sc < chs {
            for f in 0..<frames { out[f] = sample(sc, f) }
        } else {
            let sources = mixChannels.filter { $0 >= 0 && $0 < chs }
            let list = sources.isEmpty ? Array(0..<chs) : sources
            let scale = 1 / Float(list.count)
            for f in 0..<frames {
                var s: Float = 0
                for c in list { s += sample(c, f) }
                out[f] = s * scale
            }
        }
        if SpeechListener.debugWords, let d = mono.floatChannelData?[0], mono.frameLength > 0 {
            var peak: Float = 0
            for i in 0..<Int(mono.frameLength) { peak = max(peak, abs(d[i])) }
            levelPeak = max(levelPeak, peak)
            if Date().timeIntervalSince(levelSince) > 2 {
                Log.write(String(format: "Mic peak over 2 s: %.4f", levelPeak)); levelPeak = 0; levelSince = Date()
            }
        }
        onSpeechBuffer?(mono, start)
    }
}
