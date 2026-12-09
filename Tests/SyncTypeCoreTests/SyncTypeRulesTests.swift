import XCTest
@testable import SyncTypeCore

final class ChordDetectorTests: XCTestCase {
    let held = ChordDetector.rightCommand | ChordDetector.rightShift
    let left = ChordDetector.leftCommand
    let code = ChordDetector.leftCommandKeyCode

    func testDoubleTapWhileHoldingFires() {
        var d = ChordDetector()
        XCTAssertFalse(d.handle(flags: held | left, keyCode: code, time: 0.0))   // tap 1 down
        XCTAssertFalse(d.handle(flags: held, keyCode: code, time: 0.1))          // up
        XCTAssertTrue(d.handle(flags: held | left, keyCode: code, time: 0.25))   // tap 2 down
    }

    func testTapsTooFarApartDontFire() {
        var d = ChordDetector(window: 0.45)
        _ = d.handle(flags: held | left, keyCode: code, time: 0.0)
        _ = d.handle(flags: held, keyCode: code, time: 0.1)
        XCTAssertFalse(d.handle(flags: held | left, keyCode: code, time: 0.9))
        _ = d.handle(flags: held, keyCode: code, time: 1.0)
        XCTAssertTrue(d.handle(flags: held | left, keyCode: code, time: 1.2))    // second pair counts
    }

    func testNeedsBothRightKeysHeld() {
        var d = ChordDetector()
        let onlyCmd = ChordDetector.rightCommand
        _ = d.handle(flags: onlyCmd | left, keyCode: code, time: 0.0)
        _ = d.handle(flags: onlyCmd, keyCode: code, time: 0.1)
        XCTAssertFalse(d.handle(flags: onlyCmd | left, keyCode: code, time: 0.2))
    }

    func testLettingGoResetsTheCount() {
        var d = ChordDetector()
        _ = d.handle(flags: held | left, keyCode: code, time: 0.0)
        _ = d.handle(flags: 0, keyCode: 54, time: 0.05)                          // let go of right ⌘
        _ = d.handle(flags: held, keyCode: 54, time: 0.1)                         // hold again
        XCTAssertFalse(d.handle(flags: held | left, keyCode: code, time: 0.2))
    }

    func testOtherKeysDontCountAsTaps() {
        var d = ChordDetector()
        _ = d.handle(flags: held | left, keyCode: code, time: 0.0)
        _ = d.handle(flags: held, keyCode: code, time: 0.1)
        XCTAssertFalse(d.handle(flags: held | 0x01, keyCode: 59, time: 0.2))      // left control
    }
}

final class FieldRulesTests: XCTestCase {
    func testTextRoles() {
        XCTAssertTrue(FieldRules.isTypable(role: "AXTextField", subrole: nil))
        XCTAssertTrue(FieldRules.isTypable(role: "AXTextArea", subrole: nil))
        XCTAssertTrue(FieldRules.isTypable(role: "AXComboBox", subrole: nil))
    }

    func testPasswordsAndOthersAreNot() {
        XCTAssertFalse(FieldRules.isTypable(role: "AXTextField", subrole: "AXSecureTextField"))
        XCTAssertFalse(FieldRules.isTypable(role: "AXSecureTextField", subrole: nil))
        XCTAssertFalse(FieldRules.isTypable(role: "AXButton", subrole: nil))
        XCTAssertFalse(FieldRules.isTypable(role: nil, subrole: nil))
    }
}

final class SelectionTests: XCTestCase {
    func testNumbersFollowClickOrderAndToggleOff() {
        var s = FieldSelection<String>()
        XCTAssertTrue(s.toggle("a"))
        XCTAssertTrue(s.toggle("b"))
        XCTAssertTrue(s.toggle("c"))
        XCTAssertEqual(s.number(of: "b"), 2)
        XCTAssertFalse(s.toggle("a"))                  // click again: dropped
        XCTAssertEqual(s.number(of: "b"), 1)
        XCTAssertEqual(s.number(of: "c"), 2)
        XCTAssertNil(s.number(of: "a"))
        XCTAssertEqual(s.count, 2)
    }

    func testTypedTextIsAddedAfterWhatWasThere() {
        XCTAssertEqual(SyncedField(original: "Hi ").text(typed: "Sean"), "Hi Sean")
        XCTAssertEqual(SyncedField(original: "").text(typed: ""), "")
    }
}

final class ShortcutTests: XCTestCase {
    func testCommandU() {
        XCTAssertTrue(SyncTypeShortcuts.isAttachFiles(characters: "u", command: true, otherModifiers: false))
        XCTAssertTrue(SyncTypeShortcuts.isAttachFiles(characters: "U", command: true, otherModifiers: false))
        XCTAssertFalse(SyncTypeShortcuts.isAttachFiles(characters: "u", command: false, otherModifiers: false))
        XCTAssertFalse(SyncTypeShortcuts.isAttachFiles(characters: "u", command: true, otherModifiers: true))
        XCTAssertFalse(SyncTypeShortcuts.isAttachFiles(characters: "v", command: true, otherModifiers: false))
    }
}
