import CoreAudio
import Foundation

struct InputDevice {
    let id: AudioDeviceID
    let name: String
    let channels: Int
    let transport: UInt32

    var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
    var isBluetooth: Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
    var isVirtual: Bool {
        transport == kAudioDeviceTransportTypeVirtual
            || transport == kAudioDeviceTransportTypeAggregate
            || transport == kAudioDeviceTransportTypeAutoAggregate
    }
}

enum AudioDevices {
    static func inputDevices() -> [InputDevice] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let ch = inputChannels(id)
            guard ch > 0 else { return nil }
            return InputDevice(id: id, name: name(id), channels: ch, transport: transport(id))
        }
    }

    /// The configured device if its name matches, otherwise the non-Bluetooth, non-virtual input
    /// with the most channels (built-in wins ties). Bluetooth headsets are skipped on purpose:
    /// opening an AirPods mic drops your music to call quality, and it hears you, not the room.
    static func choose(preferred: String) -> InputDevice? {
        let all = inputDevices()
        let wanted = preferred.trimmingCharacters(in: .whitespaces)
        if !wanted.isEmpty,
           let match = all.first(where: { $0.name.localizedCaseInsensitiveContains(wanted) }) {
            return match
        }
        let usable = all.filter { !$0.isBluetooth && !$0.isVirtual }
        // A real mic array (ReSpeaker) gives direction finding: worth taking over the Mac's own mic.
        if let array = usable.first(where: { $0.name.localizedCaseInsensitiveContains("respeaker") }) { return array }
        // Otherwise the mic macOS itself uses (System Settings > Sound > Input). Picking the input with the most
        // channels used to grab USB audio adapters and docks ("USB2 Digital Audio") with nothing plugged into
        // them, so Awareness listened to silence.
        if let id = defaultInputID(), let d = usable.first(where: { $0.id == id }) { return d }
        return usable
            .max { a, b in
                if a.channels != b.channels { return a.channels < b.channels }
                return rank(a) < rank(b)
            }
    }

    /// The system's default input device.
    static func defaultInputID() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }

    /// Tie-break among inputs with the same channel count. The headphone-jack mic ("External
    /// Microphone") is also transport Built-in, but it is a headset mic that hears you, not the room,
    /// so the Mac's own microphone beats it.
    private static func rank(_ d: InputDevice) -> Int {
        let headsetJack = d.name.localizedCaseInsensitiveContains("External")
            || d.name.localizedCaseInsensitiveContains("Headset")
        if d.isBuiltIn && !headsetJack { return 2 }
        if !headsetJack { return 1 }
        return 0
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                              mScope: kAudioDevicePropertyScopeInput,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func name(_ id: AudioDeviceID) -> String {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &addr, 0, nil, &size, ptr)
        }
        guard status == noErr, let value else { return "Unknown device" }
        return value.takeRetainedValue() as String
    }

    private static func transport(_ id: AudioDeviceID) -> UInt32 {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr else { return 0 }
        return value
    }
}
