import XCTest
import SwiftUI
@testable import Island

/// The hub's rules for what the closed island shows, alerts, notifications and the Active rows.
/// (Opening the island isn't tested here: it starts reading Music and Spotify, which needs the real app.)
@MainActor
final class HubTests: XCTestCase {
    func testRestingIslandIsCollapsed() {
        let hub = IslandHub()
        XCTAssertEqual(hub.display, .collapsed)
    }

    func testAlertDropsOutAndCanBeDismissed() {
        let hub = IslandHub()
        hub.showAlert(IslandAlert(symbol: "bell", tint: .white, title: "Hello", subtitle: "There", seconds: 5))
        XCTAssertEqual(hub.display, .alert)
        XCTAssertEqual(hub.alert?.title, "Hello")
        hub.dismissAlert()
        XCTAssertEqual(hub.display, .collapsed)
    }

    func testAlertGoesAwayOnItsOwn() {
        let hub = IslandHub()
        hub.showAlert(IslandAlert(symbol: "bell", tint: .white, title: "Brief", subtitle: "", seconds: 0.1))
        let gone = expectation(description: "alert fades")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            XCTAssertNil(hub.alert)
            gone.fulfill()
        }
        wait(for: [gone], timeout: 2)
    }

    func testEveryAlertIsAlsoANotification() {
        let hub = IslandHub()
        hub.showAlert(IslandAlert(symbol: "bell", tint: .white, title: "Claude limit reset", subtitle: "Back to full", seconds: 1))
        XCTAssertEqual(hub.events.first?.text, "Claude limit reset \u{00B7} Back to full")
    }

    func testNotificationsKeepTheLatestTwenty() {
        let hub = IslandHub()
        for i in 0..<30 { hub.notify(symbol: "bell", tint: .white, text: "n\(i)") }
        XCTAssertEqual(hub.events.count, 20)
        XCTAssertEqual(hub.events.first?.text, "n29", "newest first")
    }

    func testOneActiveRowPerTool() {
        let hub = IslandHub()
        let a = IslandActivity(id: "t", symbol: "x", tint: .white, title: "Tool", detail: "one", isLive: true)
        hub.setActivity(a, for: "t")
        var b = a; b.detail = "two"
        hub.setActivity(b, for: "t")
        XCTAssertEqual(hub.activities.count, 1)
        XCTAssertEqual(hub.activities.first?.detail, "two")
        hub.setActivity(nil, for: "t")
        XCTAssertTrue(hub.activities.isEmpty)
    }
}
