import Foundation

/// Wire protocol shared by every AudioSync app.
///
/// Transport: UDP on the local network. A sender advertises itself over Bonjour
/// as `_audiosync._udp`. A listener connects and sends a `hello` once a second;
/// the sender streams `audio` packets back to every listener it has heard from
/// in the last few seconds. Any number of listeners can join, and because each
/// packet carries a `sourceID`, a device can later listen to several senders
/// at once (the multi-device / two-way plan).
///
/// Header (32 bytes, big-endian):
///   0  magic       UInt32  "ASNC"
///   4  version     UInt8
///   5  type        UInt8   (PacketType)
///   6  channels    UInt8
///   7  reserved    UInt8
///   8  sourceID    UInt32  random per sender session
///  12  sequence    UInt32  increments per audio packet
///  16  sampleRate  UInt32
///  20  frameCount  UInt16
///  22  reserved    UInt16
///  24  timestamp   UInt64  sender capture time, nanoseconds
///  32  payload     audio: interleaved Int16 PCM (little-endian)
///                  hello: UTF-8 device name
enum AudioSyncProtocol {
    static let serviceType = "_audiosync._udp"
    static let magic: UInt32 = 0x4153_4E43 // "ASNC"
    static let version: UInt8 = 1
    /// 240 frames is 5 ms at 48 kHz. Small packets keep latency low; at
    /// 960 bytes each they stay well under the Wi-Fi MTU.
    static let framesPerPacket = 240
    static let helloInterval: TimeInterval = 1.0
    static let listenerTimeout: TimeInterval = 5.0
}

enum PacketType: UInt8 {
    case hello = 1
    case audio = 2
    case bye = 3
}

struct Packet {
    static let headerSize = 32

    var type: PacketType
    var sourceID: UInt32
    var sequence: UInt32 = 0
    var sampleRate: UInt32 = 0
    var channels: UInt8 = 0
    var frameCount: UInt16 = 0
    var timestamp: UInt64 = 0
    var payload = Data()

    init(type: PacketType, sourceID: UInt32, payload: Data = Data()) {
        self.type = type
        self.sourceID = sourceID
        self.payload = payload
    }

    func encoded() -> Data {
        var d = Data(capacity: Self.headerSize + payload.count)
        d.appendBE(AudioSyncProtocol.magic)
        d.append(AudioSyncProtocol.version)
        d.append(type.rawValue)
        d.append(channels)
        d.append(0)
        d.appendBE(sourceID)
        d.appendBE(sequence)
        d.appendBE(sampleRate)
        d.appendBE(frameCount)
        d.appendBE(UInt16(0))
        d.appendBE(timestamp)
        d.append(payload)
        return d
    }

    init?(data: Data) {
        guard data.count >= Self.headerSize,
              data.readBE(UInt32.self, at: 0) == AudioSyncProtocol.magic,
              data[data.startIndex + 4] == AudioSyncProtocol.version,
              let type = PacketType(rawValue: data[data.startIndex + 5])
        else { return nil }
        self.type = type
        channels = data[data.startIndex + 6]
        sourceID = data.readBE(UInt32.self, at: 8)
        sequence = data.readBE(UInt32.self, at: 12)
        sampleRate = data.readBE(UInt32.self, at: 16)
        frameCount = data.readBE(UInt16.self, at: 20)
        timestamp = data.readBE(UInt64.self, at: 24)
        payload = data.subdata(in: (data.startIndex + Self.headerSize)..<data.endIndex)
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ value: T) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    func readBE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var value: T = 0
        let start = startIndex + offset
        _ = Swift.withUnsafeMutableBytes(of: &value) { dst in
            copyBytes(to: dst, from: start..<(start + MemoryLayout<T>.size))
        }
        return T(bigEndian: value)
    }
}

func nowNanos() -> UInt64 {
    DispatchTime.now().uptimeNanoseconds
}
