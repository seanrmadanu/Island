import Foundation
import Network

/// Advertises this Mac over Bonjour and streams audio packets to every
/// listener that has said hello recently.
final class StreamServer {
    struct ListenerInfo: Identifiable, Hashable {
        let id: ObjectIdentifier
        var name: String
        var endpoint: String
        /// The phone's own id (newer AudioSync apps send one), else its name. What gets approved.
        var deviceID: String
        /// Gets audio. A device that isn't approved is listed but hears nothing.
        var approved: Bool
    }

    /// Decides whether a device may hear this Mac (called on the server's queue). Without one, everyone may,
    /// as in the original menu bar app.
    var isApproved: ((_ deviceID: String) -> Bool)?

    /// Called on the main queue whenever the set of listeners changes.
    var onListenersChanged: (([ListenerInfo]) -> Void)?
    /// Called on the main queue with a human-readable state.
    var onStateChanged: ((String) -> Void)?

    private let queue = DispatchQueue(label: "audiosync.server", qos: .userInteractive)
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Client] = [:]
    private var purgeTimer: DispatchSourceTimer?

    let sourceID = UInt32.random(in: 1...UInt32.max)
    private var sequence: UInt32 = 0

    /// Master gain applied before sending, 0...1.
    var gain: Float = 1.0

    // Packetizer state (only touched on the tap queue).
    private var pending = [Int16]()
    private var pendingSampleRate: Double = 48_000

    private final class Client {
        let connection: NWConnection
        var name: String
        var deviceID = ""
        var approved = false
        var lastSeen: Date
        init(connection: NWConnection) {
            self.connection = connection
            name = "Unknown device"
            lastSeen = Date()
        }
    }

    // MARK: - Lifecycle

    func start(name: String) throws {
        let params = NWParameters.udp
        params.serviceClass = .interactiveVoice // DSCP marking for low latency on Wi-Fi
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        listener.service = NWListener.Service(name: name, type: AudioSyncProtocol.serviceType)
        listener.stateUpdateHandler = { [weak self] state in
            let text: String
            switch state {
            case .ready: text = "Broadcasting on port \(listener.port?.rawValue ?? 0)"
            case .failed(let error): text = "Network error: \(error.localizedDescription)"
            case .waiting(let error): text = "Waiting: \(error.localizedDescription)"
            case .cancelled: text = "Stopped"
            default: return
            }
            DispatchQueue.main.async { self?.onStateChanged?(text) }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.purgeStaleClients() }
        timer.resume()
        purgeTimer = timer
    }

    /// The UDP port it listens on, once ready (for tests).
    var portForTesting: NWEndpoint.Port? { listener?.port }

    func stop() {
        purgeTimer?.cancel()
        purgeTimer = nil
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            let bye = Packet(type: .bye, sourceID: sourceID).encoded()
            for client in clients.values {
                client.connection.send(content: bye, completion: .contentProcessed { _ in })
                client.connection.cancel()
            }
            clients.removeAll()
            publishListeners()
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let client = Client(connection: connection)
        let key = ObjectIdentifier(connection)
        clients[key] = client
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.queue.async { self?.remove(key) }
            default: break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, key: key)
    }

    private func receive(on connection: NWConnection, key: ObjectIdentifier) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, let packet = Packet(data: data), let client = self.clients[key] {
                switch packet.type {
                case .hello:
                    let isNew = client.name == "Unknown device"
                    client.lastSeen = Date()
                    // "name", or "name<US>device id" from newer phone apps.
                    if let text = String(data: packet.payload, encoding: .utf8), !text.isEmpty {
                        let parts = text.split(separator: "\u{1F}", maxSplits: 1).map(String.init)
                        client.name = String(parts[0].prefix(64))
                        client.deviceID = parts.count > 1 ? String(parts[1].prefix(64)) : client.name
                    }
                    let approved = self.isApproved?(client.deviceID) ?? true
                    if isNew || approved != client.approved {
                        client.approved = approved
                        self.publishListeners()
                    }
                case .bye:
                    self.remove(key)
                    return
                case .audio:
                    break // two-way comes later
                }
            }
            if error == nil, self.clients[key] != nil {
                self.receive(on: connection, key: key)
            }
        }
    }

    private func remove(_ key: ObjectIdentifier) {
        guard let client = clients.removeValue(forKey: key) else { return }
        client.connection.cancel()
        publishListeners()
    }

    private func purgeStaleClients() {
        let cutoff = Date().addingTimeInterval(-AudioSyncProtocol.listenerTimeout)
        for (key, client) in clients where client.lastSeen < cutoff {
            remove(key)
        }
    }

    private func publishListeners() {
        let list = clients.map { key, client in
            ListenerInfo(id: key, name: client.name, endpoint: "\(client.connection.endpoint)",
                         deviceID: client.deviceID, approved: client.approved)
        }.sorted { $0.name < $1.name }
        DispatchQueue.main.async { self.onListenersChanged?(list) }
    }

    // MARK: - Audio (called on the tap's real-time queue)

    /// Converts captured float audio to stereo Int16 and sends it in
    /// fixed-size packets.
    func push(samples: UnsafePointer<Float>, frames: Int, channels: Int, sampleRate: Double) {
        if sampleRate != pendingSampleRate {
            pending.removeAll(keepingCapacity: true)
            pendingSampleRate = sampleRate
        }
        let g = gain
        pending.reserveCapacity(pending.count + frames * 2)
        for f in 0..<frames {
            let base = f * channels
            let left = samples[base]
            let right = channels > 1 ? samples[base + 1] : left
            pending.append(Self.toInt16(left * g))
            pending.append(Self.toInt16(right * g))
        }

        let samplesPerPacket = AudioSyncProtocol.framesPerPacket * 2
        var offset = 0
        while pending.count - offset >= samplesPerPacket {
            let payload = pending[offset..<(offset + samplesPerPacket)].withUnsafeBytes { Data($0) }
            offset += samplesPerPacket
            send(payload: payload, sampleRate: sampleRate)
        }
        if offset > 0 { pending.removeFirst(offset) }
    }

    private func send(payload: Data, sampleRate: Double) {
        var packet = Packet(type: .audio, sourceID: sourceID, payload: payload)
        sequence &+= 1
        packet.sequence = sequence
        packet.sampleRate = UInt32(sampleRate)
        packet.channels = 2
        packet.frameCount = UInt16(AudioSyncProtocol.framesPerPacket)
        packet.timestamp = nowNanos()
        let data = packet.encoded()
        queue.async { [self] in
            for client in clients.values where client.approved {
                client.connection.send(content: data, completion: .idempotent)
            }
        }
    }

    @inline(__always)
    private static func toInt16(_ x: Float) -> Int16 {
        Int16(max(-1, min(1, x)) * 32_767)
    }
}
