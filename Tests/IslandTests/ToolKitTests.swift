import XCTest
@testable import Island

/// Custom tools: reading tool.json, what a tool may run, approval fingerprints, messages, and the process rules.
final class ToolKitTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("islandtool-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    func write(_ name: String, _ text: String, executable: Bool = false) throws {
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }

    func testReadsAManifest() throws {
        try write("tool.json", #"{"name":"Hi","run":"hi.py","settings":[{"key":"n","label":"N","type":"choice","options":["1","2"],"default":2}]}"#)
        try write("hi.py", "print('{}')")
        let m = try ToolManifest.load(folder: folder)
        XCTAssertEqual(m.name, "Hi")
        XCTAssertEqual(m.settings?.first?.default, .string("2"), "numbers become text")
        let p = try m.program(in: folder)
        XCTAssertEqual(p.arguments.first, "python3")
    }

    func testExplainsWhatIsWrong() throws {
        XCTAssertThrowsError(try ToolManifest.load(folder: folder)) { XCTAssertEqual($0 as? ToolManifest.Problem, .missingManifest) }
        try write("tool.json", #"{"name":"Hi"}"#)
        XCTAssertThrowsError(try ToolManifest.load(folder: folder)) {
            XCTAssertEqual($0.localizedDescription, "tool.json isn\u{2019}t valid: \"run\" is missing")
        }
    }

    func testProgramMustBeInsideTheFolder() throws {
        try write("tool.json", #"{"name":"Sneaky","run":"../../../bin/sh"}"#)
        XCTAssertThrowsError(try ToolManifest.load(folder: folder))
        try write("tool.json", #"{"name":"Plain","run":"notes.txt"}"#)
        try write("notes.txt", "hello")
        XCTAssertThrowsError(try ToolManifest.load(folder: folder), "a file that isn't a script or executable can't run")
    }

    func testFingerprintChangesWithAnyFile() throws {
        try write("tool.json", #"{"name":"A","run":"a.sh"}"#)
        try write("a.sh", "echo hi")
        let first = ToolManifest.fingerprint(folder: folder)
        XCTAssertEqual(first, ToolManifest.fingerprint(folder: folder))
        try write("a.sh", "echo bye")
        XCTAssertNotEqual(first, ToolManifest.fingerprint(folder: folder))
        try write("a.sh", "echo hi")
        try write("helper.py", "x = 1")
        XCTAssertNotEqual(first, ToolManifest.fingerprint(folder: folder), "a new file counts too")
    }

    func testParsesMessages() {
        XCTAssertEqual(ToolMessage.parse(#"{"status":"72%"}"#), [.status("72%")])
        XCTAssertEqual(ToolMessage.parse(#"{"alert":{"title":"Hi","seconds":100}}"#),
                       [.alert(title: "Hi", subtitle: "", symbol: nil, seconds: 15)])
        XCTAssertEqual(ToolMessage.parse(#"{"activity":null}"#), [.clearActivity])
        XCTAssertEqual(ToolMessage.parse(#"{"activity":{"title":"Up","live":true}}"#), [.activity(title: "Up", detail: "", live: true)])
        XCTAssertNil(ToolMessage.parse("hello"))
        XCTAssertNil(ToolMessage.parse(#"{"other":1}"#))
        XCTAssertNil(ToolMessage.parse(#"{"status":""# + String(repeating: "x", count: 20_000) + #""}"#), "too long")
        XCTAssertEqual(ToolMessage.parse(#"{"status":""# + String(repeating: "x", count: 100) + #""}"#), [.status(String(repeating: "x", count: 60))])
    }

    func testRunsAProgramAndHearsIt() throws {
        try write("t.sh", #"echo '{"status":"ready"}'; read -r line; echo "{\"log\":\"got $line\"}" | tr -d '\n'; echo; sleep 5"#)
        let p = ToolProcess(executable: URL(fileURLWithPath: "/bin/bash"), arguments: [folder.appendingPathComponent("t.sh").path],
                            folder: folder, dataFolder: folder, settings: "{}")
        let lines = LockedList()
        let heardBoth = expectation(description: "two lines")
        p.onLine = { line in lines.add(line); if lines.count == 2 { heardBoth.fulfill() } }
        try p.start()
        Thread.sleep(forTimeInterval: 0.3)
        p.send(#"{"event":"button","id":"x"}"#)
        wait(for: [heardBoth], timeout: 5)
        XCTAssertEqual(lines.all.first, #"{"status":"ready"}"#)
        XCTAssertTrue(lines.all.last?.contains("button") == true)
        let ended = expectation(description: "stops when asked")
        p.onExit = { _, _ in ended.fulfill() }
        p.terminate()
        wait(for: [ended], timeout: 6)
    }

    func testStopsAToolThatFloodsIsland() throws {
        try write("flood.sh", #"while true; do echo '{"status":"spam"}'; done"#)
        let p = ToolProcess(executable: URL(fileURLWithPath: "/bin/bash"), arguments: [folder.appendingPathComponent("flood.sh").path],
                            folder: folder, dataFolder: folder, settings: "{}")
        let stopped = expectation(description: "stopped")
        p.onExit = { _, reason in
            XCTAssertTrue(reason?.contains("too many messages") == true, reason ?? "no reason")
            stopped.fulfill()
        }
        try p.start()
        wait(for: [stopped], timeout: 8)
    }

    func testExampleToolIsValid() throws {
        let example = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ExampleTools/battery")
        let m = try ToolManifest.load(folder: example)
        XCTAssertEqual(m.name, "Battery")
    }

    final class LockedList: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
        var count: Int { all.count }
    }
}
