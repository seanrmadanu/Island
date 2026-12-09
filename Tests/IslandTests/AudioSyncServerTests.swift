import XCTest
import Network
@testable import Island

/// Audio Sync only sends the Mac's sound to devices the owner allowed.
final class AudioSyncServerTests: XCTestCase {
    func testOnlyApprovedDevicesGetAudio() throws {
        let server = StreamServer()
        server.isApproved = { $0 == "allowed-phone" }
        let ready = expectation(description: "listening")
        server.onStateChanged = { if $0.hasPrefix("Broadcasting") { ready.fulfill() } }
        try server.start(name: "IslandTest-\(UUID().uuidString.prefix(6))")
        defer { server.stop() }
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(server.portForTesting)

        let good = Listener(port: port, hello: "Good\u{1F}allowed-phone")
        let bad = Listener(port: port, hello: "Bad\u{1F}stranger")
        // Let both say hello, then send a second of audio.
        Thread.sleep(forTimeInterval: 1.2)
        var silence = [Float](repeating: 0, count: 480 * 2)
        for _ in 0..<100 {
            silence.withUnsafeBufferPointer { server.push(samples: $0.baseAddress!, frames: 480, channels: 2, sampleRate: 48_000) }
        }
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertGreaterThan(good.audioPackets, 50, "the allowed phone hears the Mac")
        XCTAssertEqual(bad.audioPackets, 0, "a stranger on the Wi-Fi hears nothing")
        good.stop(); bad.stop()
    }

    /// A pretend phone on this Mac.
    final class Listener: @unchecked Sendable {
        let connection: NWConnection
        private let lock = NSLock()
        private var count = 0
        var audioPackets: Int { lock.lock(); defer { lock.unlock() }; return count }
        private var timer: DispatchSourceTimer?

        init(port: NWEndpoint.Port, hello: String) {
            connection = NWConnection(host: "127.0.0.1", port: port, using: .udp)
            let queue = DispatchQueue(label: "test.listener")
            connection.start(queue: queue)
            let packet = Packet(type: .hello, sourceID: 0, payload: Data(hello.utf8)).encoded()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 0.5)
            t.setEventHandler { [connection] in connection.send(content: packet, completion: .idempotent) }
            t.resume()
            timer = t
            receive()
        }

        private func receive() {
            connection.receiveMessage { [weak self] data, _, _, error in
                guard let self else { return }
                if let data, Packet(data: data)?.type == .audio { self.lock.lock(); self.count += 1; self.lock.unlock() }
                if error == nil { self.receive() }
            }
        }

        func stop() { timer?.cancel(); connection.cancel() }
    }
}
