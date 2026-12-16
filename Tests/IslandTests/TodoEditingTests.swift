import XCTest
@testable import Island

final class TodoEditingTests: XCTestCase {
    @MainActor
    func testRenameKeepsOrderCompletionAndIdentity() throws {
        let suite = "TodoTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TodoStore(defaults: defaults)
        store.add("First")
        store.add("Second")
        let id = try XCTUnwrap(store.items.first?.id)
        store.toggle(id)
        store.rename(id, to: " Updated ")
        store.rename(id, to: " ")
        let saved = TodoStore(defaults: defaults)
        XCTAssertEqual(saved.items.map(\.text), ["Updated", "Second"])
        XCTAssertEqual(saved.items.first?.id, id)
        XCTAssertEqual(saved.items.first?.done, true)
    }
}
