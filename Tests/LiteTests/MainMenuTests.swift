import AppKit
import XCTest
@testable import Lite

@MainActor
final class MainMenuTests: XCTestCase {
    /// The keys a text field needs, with the actions AppKit's field editor answers.
    func testEditingShortcutsReachTheFocusedField() throws {
        let main = MainMenu.make(target: nil, openSettings: Selector(("openSettings")))
        let items = main.items.compactMap(\.submenu).flatMap(\.items)
        let expected: [(String, NSEvent.ModifierFlags, String)] = [
            ("x", .command, "cut:"), ("c", .command, "copy:"), ("v", .command, "paste:"),
            ("a", .command, "selectAll:"), ("z", .command, "undo:"), ("z", [.command, .shift], "redo:"),
        ]
        for (key, modifiers, action) in expected {
            let item = try XCTUnwrap(items.first { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers }, action)
            XCTAssertEqual(item.action.map(NSStringFromSelector), action)
            XCTAssertNil(item.target, "A fixed target would bypass the focused field")
        }
    }

    func testShortcutsAreUnique() {
        let main = MainMenu.make(target: nil, openSettings: Selector(("openSettings")))
        let keys = main.items.compactMap(\.submenu).flatMap(\.items).filter { !$0.keyEquivalent.isEmpty }
            .map { "\($0.keyEquivalentModifierMask.rawValue)-\($0.keyEquivalent)" }
        XCTAssertEqual(Set(keys).count, keys.count)
    }
}
