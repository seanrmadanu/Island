import AudioToolbox
import CoreAudio
import Foundation

/// Captures everything the Mac is playing, using a Core Audio process tap
/// (macOS 14.2+). The tap is attached to a private aggregate device and read
/// from an IO proc, so there is no screen-recording prompt and no virtual
/// audio driver to install. The first start shows the "System Audio
/// Recording" permission prompt (NSAudioCaptureUsageDescription).
final class SystemAudioTap {
    /// Called on the tap's real-time queue with interleaved Float32 samples.
    typealias Handler = (_ samples: UnsafePointer<Float>, _ frames: Int, _ channels: Int, _ sampleRate: Double) -> Void

    struct TapError: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "\(step) failed (OSStatus \(status))" }
    }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tapFormat = AudioStreamBasicDescription()
    private let queue = DispatchQueue(label: "audiosync.tap", qos: .userInteractive)
    private var scratch = [Float]()
    private var handler: Handler?

    private(set) var isRunning = false
    /// Called on the main queue if following a new output device failed (the tap is stopped then).
    var onFailure: ((Error) -> Void)?

    func start(handler: @escaping Handler) throws {
        guard !isRunning else { return }
        self.handler = handler
        do {
            try createTap()
            try createAggregateDevice()
            try startIO()
            isRunning = true
            watchOutputDevice()
        } catch {
            stop()
            throw error
        }
    }

    // MARK: - Following the output device

    /// The capture device is built around the output device in use when it starts. When the Mac switches output
    /// (headphones plugged in, AirPods connected, a different speaker picked), the old one stops delivering audio, so
    /// the stream went silent. Rebuild it around the new device instead.
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private var rebuildWork: DispatchWorkItem?

    private func watchOutputDevice() {
        guard deviceListener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // A device switch fires several changes in a row: rebuild once, after they settle.
            guard let self else { return }
            self.rebuildWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.rebuild() }
            self.rebuildWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        deviceListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, block)
    }

    private func unwatchOutputDevice() {
        rebuildWork?.cancel()
        rebuildWork = nil
        guard let block = deviceListener else { return }
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress, .main, block)
        deviceListener = nil
    }

    private func rebuild() {
        guard isRunning, let handler else { return }
        stop()
        do { try start(handler: handler) } catch { onFailure?(error) }
    }

    func stop() {
        unwatchOutputDevice()
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            if let procID {
                AudioDeviceStop(aggregateID, procID)
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tapID)
        }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        handler = nil
        isRunning = false
    }

    deinit { stop() }

    // MARK: - Setup

    private var tapUUID = UUID()

    private func createTap() throws {
        // Tap every process, excluding none. This app plays no audio itself.
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        tapUUID = UUID()
        description.uuid = tapUUID
        description.name = "AudioSync Tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted // keep playing on the Mac's speakers too

        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateProcessTap(description, &id), "Create process tap")
        tapID = id

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &tapFormat), "Read tap format")
    }

    private func createAggregateDevice() throws {
        let outputUID = try Self.defaultOutputDeviceUID()
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioSync Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                ],
            ],
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &id), "Create aggregate device")
        aggregateID = id

        // Ask for a small IO buffer (256 frames is about 5 ms at 48 kHz).
        // Best effort: some devices refuse, and the default still works.
        var frames: UInt32 = 256
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        _ = AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
    }

    private func startIO() throws {
        var proc: AudioDeviceIOProcID?
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) { [weak self] _, inInputData, _, _, _ in
            self?.process(inInputData)
        }, "Create IO proc")
        procID = proc
        try check(AudioDeviceStart(aggregateID, proc), "Start capture")
    }

    // MARK: - Real-time path

    private func process(_ input: UnsafePointer<AudioBufferList>) {
        guard let handler else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard buffers.count > 0, tapFormat.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { return }
        let sampleRate = tapFormat.mSampleRate
        let tapChannels = Int(max(tapFormat.mChannelsPerFrame, 1))

        if tapFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 {
            // Interleaved: the tap's stream is appended after any input streams
            // the output device has, so read the last buffer.
            let buffer = buffers[buffers.count - 1]
            guard let data = buffer.mData else { return }
            let channels = Int(max(buffer.mNumberChannels, 1))
            let frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
            handler(data.assumingMemoryBound(to: Float.self), frames, channels, sampleRate)
        } else {
            // Non-interleaved: one buffer per channel, the tap's are the last ones.
            let channels = min(tapChannels, buffers.count)
            let first = buffers.count - channels
            let frames = Int(buffers[first].mDataByteSize) / MemoryLayout<Float>.size
            // An empty buffer (it happens while a device switches) would leave `scratch` with no memory to point at.
            guard frames > 0 else { return }
            if scratch.count < frames * channels {
                scratch = [Float](repeating: 0, count: frames * channels)
            }
            scratch.withUnsafeMutableBufferPointer { out in
                for c in 0..<channels {
                    guard let src = buffers[first + c].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    for f in 0..<frames { out[f * channels + c] = src[f] }
                }
                handler(UnsafePointer(out.baseAddress!), frames, channels, sampleRate)
            }
        }
    }

    // MARK: - Helpers

    private static func defaultOutputDeviceUID() throws -> String {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID),
                  "Find default output device")

        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid), "Read output device UID")
        guard let uid else { throw TapError(step: "Read output device UID", status: -1) }
        return uid.takeRetainedValue() as String
    }
}

private func check(_ status: OSStatus, _ step: String) throws {
    guard status == noErr else { throw SystemAudioTap.TapError(step: step, status: status) }
}
