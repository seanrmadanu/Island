import XCTest
@testable import Island

/// Who Behind Me warns about, when, and in what words. People are placed by their distance from the camera; you sit
/// 0.6 m from it unless someone is marked as at the desk.
final class BehindMeRulesTests: XCTestCase {
    typealias Someone = BehindMeRules.Someone
    let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
    var rules = BehindMeRules()
    var settings = BehindMeRules.Settings(range: 0, useFeet: false, showKnown: true)

    let me = Someone(distance: 0.6, identity: .owner, atDesk: true)
    func stranger(_ metresBehindMe: Double, speed: Double = 0) -> Someone {
        Someone(distance: 0.6 + metresBehindMe, speed: speed, identity: .unknown)
    }
    func friend(_ name: String, _ metresBehindMe: Double) -> Someone {
        Someone(distance: 0.6 + metresBehindMe, identity: .known(name))
    }
    func see(_ people: [Someone], after seconds: TimeInterval = 0, muted: Bool = false) -> BehindMeRules.Outcome {
        rules.see(people, settings: settings, muted: muted, now: t0 + seconds)
    }

    func testNobodyThereIsAllClear() {
        let o = see([me])
        XCTAssertEqual(o.level, .none)
        XCTAssertEqual(o.status, "Watching · all clear")
        XCTAssertNil(o.warning)
    }

    func testStrangerAcrossTheRoom() {
        let o = see([me, stranger(4)])
        XCTAssertEqual(o.level, .far)
        XCTAssertEqual(o.warning?.title, "Unknown person in the room")
        XCTAssertEqual(o.warning?.subtitle, "About 4.0 m away")
    }

    func testStrangerWithinTwoAndAHalfMetresIsNear() {
        XCTAssertEqual(see([me, stranger(2)]).level, .near)
    }

    func testStrangerWithinAMetreIsClose() {
        let o = see([me, stranger(0.8)])
        XCTAssertEqual(o.level, .close)
        XCTAssertEqual(o.warning?.title, "Unknown person right behind you")
    }

    func testSomeoneRushingInIsFlaggedBeforeTheyArrive() {
        // 1.6 m away, but at 2 m a second they'll be within a metre in half a second.
        let o = see([me, stranger(1.6, speed: 2)])
        XCTAssertEqual(o.level, .close)
        XCTAssertEqual(o.warning?.subtitle, "About 1.6 m away · coming fast")
    }

    func testWarnsOncePerApproachNotEveryFrame() {
        XCTAssertNotNil(see([me, stranger(2)]).warning)
        XCTAssertNil(see([me, stranger(2)], after: 1).warning)
        XCTAssertNil(see([me, stranger(2)], after: 20).warning)
    }

    func testLeavingAndComingStraightBackIsntRepeated() {
        _ = see([me, stranger(2)])
        _ = see([me], after: 1)
        XCTAssertNil(see([me, stranger(2)], after: 2).warning)
    }

    func testComingRightUpBehindYouAlwaysWarns() {
        _ = see([me, stranger(2)])
        XCTAssertNotNil(see([me, stranger(0.5)], after: 1).warning)
    }

    func testHoveringAtTheBoundaryDoesntFlicker() {
        _ = see([me, stranger(0.9)])
        XCTAssertEqual(see([me, stranger(1.1)], after: 1).level, .close)
        XCTAssertEqual(see([me, stranger(1.5)], after: 2).level, .near)
    }

    func testRangeIgnoresStrangersFurtherAway() {
        settings.range = 2
        XCTAssertEqual(see([me, stranger(3)]).level, .none)
        XCTAssertEqual(see([me, stranger(1.5)], after: 1).level, .near)
    }

    func testTwoStrangersAreCounted() {
        XCTAssertEqual(see([me, stranger(2), stranger(4)]).warning?.title, "2 unknown people behind you")
    }

    func testFriendGetsACalmNoteOnce() {
        XCTAssertEqual(see([me, friend("Alex", 2)]).greetings, [.init(name: "Alex", subtitle: "About 2.0 m away")])
        XCTAssertEqual(see([me, friend("Alex", 2)], after: 1).greetings, [])
        XCTAssertEqual(see([me, friend("Alex", 2)], after: 2).level, .none)
    }

    func testFriendWhoLeftAndCameBackIsNotedAgain() {
        _ = see([me, friend("Alex", 2)])
        _ = see([me], after: 1)
        XCTAssertEqual(see([me, friend("Alex", 2)], after: 2).greetings.map(\.name), ["Alex"])
    }

    func testFriendNotesCanBeTurnedOff() {
        settings.showKnown = false
        XCTAssertEqual(see([me, friend("Alex", 2)]).greetings, [])
    }

    func testFeet() {
        settings.useFeet = true
        let w = see([me, stranger(2)]).warning
        XCTAssertEqual(w?.subtitle, "About 7 ft away")
        XCTAssertEqual(w?.spoken, "Unknown person behind you, about 7 feet")
    }

    func testNoWarningsWhileLearningAFace() {
        XCTAssertNil(see([me, stranger(0.5)], muted: true).warning)
    }

    func testDistanceIsFromYouNotFromTheCamera() {
        // You're leaning back, 1 m from the camera: someone 1.8 m from it is 0.8 m behind you.
        let leaningBack = Someone(distance: 1, identity: .owner, atDesk: true)
        XCTAssertEqual(see([leaningBack, Someone(distance: 1.8, identity: .unknown)]).level, .close)
    }
}
