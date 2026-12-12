import XCTest
@testable import Island

/// Edits typed in the search field, against the tools that use the microphone, the camera or other programs. They're
/// paused or off here, so nothing is opened, and Awareness saves to a temporary folder instead of its real one.
@MainActor
final class ToolEditsTests: XCTestCase {
    var hub: IslandHub!
    var awareness: AwarenessTool!
    var behindMe: BehindMeTool!
    var limits: AILimitsTool!
    var audioSync: AudioSyncTool!
    var custom: CustomTool!
    var folder: URL!
    private var realConfig: URL!
    private var realLog: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ToolEditsTests-\(UUID().uuidString)")
        let tool = folder.appendingPathComponent("plants")
        try FileManager.default.createDirectory(at: tool, withIntermediateDirectories: true)
        try Data(#"""
        {"name": "Plants", "run": "main.sh",
         "settings": [{"key": "nag", "label": "Nag me", "type": "toggle"},
                      {"key": "room", "label": "Room", "type": "choice", "options": ["Kitchen", "Bedroom"]},
                      {"key": "owner", "label": "Owner", "type": "text"}],
         "buttons": [{"id": "water", "label": "Water now"}]}
        """#.utf8).write(to: tool.appendingPathComponent("tool.json"))
        try Data("sleep 1".utf8).write(to: tool.appendingPathComponent("main.sh"))

        realConfig = ConfigStore.directory
        realLog = Log.url
        ConfigStore.directory = folder.appendingPathComponent("Awareness")
        Log.url = folder.appendingPathComponent("Awareness.log")
        Self.clearSaved()
        UserDefaults.standard.set(true, forKey: "awarenessPaused")

        hub = IslandHub()
        awareness = AwarenessTool()
        behindMe = BehindMeTool()
        limits = AILimitsTool()
        audioSync = AudioSyncTool()
        custom = CustomTool(folder: tool)
        hub.install(tools: [awareness, behindMe, limits, audioSync, AirMouseTool(), hub.gifs])
        hub.setCustomTools([custom])
    }

    override func tearDown() async throws {
        hub.shutdown()
        ConfigStore.directory = realConfig
        Log.url = realLog
        Self.clearSaved()
        try? FileManager.default.removeItem(at: folder)
    }

    /// These are the test runner's own preferences, not Island's.
    static func clearSaved() {
        let d = UserDefaults.standard
        let prefixes = ["awareness", "behindMe.", "aiLimits.", "audioSync.", "airMouse.", "gifRotation", "custom."]
        for key in d.dictionaryRepresentation().keys where prefixes.contains(where: key.hasPrefix) { d.removeObject(forKey: key) }
    }

    func parse(_ text: String) -> CommandParse { CommandParser(catalog: hub.commandCatalog()).parse(text) }

    func type(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        let parse = parse(text)
        if case .command(let c) = parse { hub.run(c) } else { XCTFail("\u{201C}\(text)\u{201D} gave \(parse)", file: file, line: line) }
    }

    // MARK: Awareness

    func testWordsToListenFor() {
        type("listen for Sean, excuse me")
        XCTAssertEqual(awareness.config.triggerPhrases, ["Sean", "excuse me"])
    }

    func testCallOutWords() {
        type("set call-out words to yo, psst")
        XCTAssertEqual(awareness.config.greetingPhrases, ["yo", "psst"])
    }

    func testAlertLengthOffTheButtons() {
        type("show alert for 7 seconds")
        XCTAssertEqual(awareness.config.overlaySeconds, 7)
    }

    func testIgnoringRepeatsForOddTimes() {
        type("ignore repeats for 4 seconds")
        XCTAssertEqual(awareness.config.cooldownSeconds, 4)
    }

    func testMicrophoneBackToAutomatic() {
        awareness.setMic("Some USB mic")
        type("microphone automatic")
        XCTAssertEqual(awareness.config.inputDevice, "")
    }

    func testAwarenessEditsAreSaved() throws {
        type("show alert for 7 seconds")
        let saved = try String(contentsOf: folder.appendingPathComponent("Awareness/config.json"), encoding: .utf8)
        XCTAssertTrue(saved.contains(#""overlaySeconds" : 7"#), saved)
    }

    func testAwarenessTestAlert() {
        type("test awareness alert")
        XCTAssertEqual(hub.alert?.title, "Hey, someone\u{2019}s calling you")
    }

    // MARK: Behind Me

    func testStrangerRangeInMetres() {
        behindMe.useFeet = false
        type("alert when a stranger is 1.5 m")
        XCTAssertEqual(behindMe.alertRange, 1.5)
    }

    func testStrangerRangeInFeet() throws {
        behindMe.useFeet = true
        type("stranger distance 5 feet")
        XCTAssertEqual(behindMe.alertRange, 1.52, accuracy: 0.01)
    }

    func testLearningFaces() {
        XCTAssertEqual(parse("learn my face"), .command(.runAction("behindMe.learn")))
        XCTAssertEqual(parse("learn the face of Alex"), .command(.setText("behindMe.person", "Alex")))
    }

    func testCameraView() {
        XCTAssertEqual(parse("show camera view"), .command(.runAction("behindMe.camera")))
    }

    // MARK: The others

    func testLimitsEveryTenMinutes() {
        type("re-read every 10 minutes")
        XCTAssertEqual(limits.minutes, 10)
    }

    func testReadingLimitsNow() {
        XCTAssertEqual(parse("refresh limits"), .command(.runAction("aiLimits.refresh")))
    }

    func testVolumeSentToThePhone() {
        type("volume sent 60%")
        XCTAssertEqual(audioSync.gain, 0.6, accuracy: 0.001)
    }

    func testGifsEvery20Seconds() {
        type("new gifs every 20 seconds")
        XCTAssertEqual(hub.gifs.rotationSeconds, 20)
    }

    func testAirMouseWindow() {
        XCTAssertEqual(parse("open the air mouse window"), .command(.runAction("airMouse.window")))
    }

    // MARK: Custom tools

    func testCustomToolSwitch() {
        type("turn on nag me")
        XCTAssertEqual(custom.values["nag"], .bool(true))
    }

    func testCustomToolChoice() {
        type("plants room bedroom")
        XCTAssertEqual(custom.values["room"], .string("Bedroom"))
    }

    func testCustomToolText() {
        type("set plants owner to Sean")
        XCTAssertEqual(custom.values["owner"], .string("Sean"))
    }

    func testCustomToolButton() {
        XCTAssertEqual(parse("plants water now"), .command(.runAction("custom.plants.button.water")))
    }

    func testPressingAButtonOfAStoppedToolSaysSo() {
        type("plants water now")
        XCTAssertEqual(hub.alert?.title, "Plants isn\u{2019}t running")
    }
}

/// Tools that need Accessibility say so instead of looking fine, and start working once it's given.
@MainActor
final class AccessibilityStatusTests: XCTestCase {
    func testAIUpdatesSaysWhatsMissing() {
        XCTAssertEqual(AIUpdatesTool(trusted: { false }).statusLine, "Claude needs Accessibility access")
        XCTAssertEqual(AIUpdatesTool(trusted: { true }).statusLine, "Watching chats")
    }

    func testSyncTypeSaysWhatsMissing() {
        XCTAssertEqual(SyncTypeTool(trusted: { false }).statusLine, "Needs Accessibility access")
        XCTAssertEqual(SyncTypeTool(trusted: { true }).statusLine, "Right \u{2318} + right \u{21E7}, double-tap left \u{2318}")
    }
}
