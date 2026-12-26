import XCTest
import SwiftUI
@testable import TwilDiary

/// A page opened from a search waits for the keyboard to have gone (it was cut where the keyboard had been, 26 Dec 2026).
@MainActor final class KeyboardAwayTests: XCTestCase {
    private func says(_ name: Notification.Name) { NotificationCenter.default.post(name: name, object: nil) }

    func testAPageOpensAtOnceWithoutAKeyboard() {
        let keyboard = KeyboardAway(); var opened = false
        keyboard.then { opened = true }
        XCTAssertTrue(opened)
    }
    func testAPageWaitsForTheKeyboardToHaveGone() async throws {
        let keyboard = KeyboardAway(); var opened = 0
        says(UIResponder.keyboardWillShowNotification)
        keyboard.then { opened += 1 }
        XCTAssertEqual(opened, 0, "the tabs still make room for it")
        try await Task.sleep(for: .milliseconds(400)); XCTAssertEqual(opened, 1)
        // Put away a moment before by the row itself.
        says(UIResponder.keyboardWillHideNotification); keyboard.then { opened += 1 }
        XCTAssertEqual(opened, 1); try await Task.sleep(for: .milliseconds(400)); XCTAssertEqual(opened, 2)
        keyboard.then { opened += 1 }; XCTAssertEqual(opened, 3, "long gone")
    }
    func testAPagePushedFromASearchWaitsToo() async throws {
        defer { says(UIResponder.keyboardWillHideNotification) }
        let router = AppRouter(); router.selectedTab = .search
        router.push("one", tab: .search); XCTAssertEqual(router.paths[.search]?.count, 1)
        _ = KeyboardAway.shared; says(UIResponder.keyboardWillShowNotification)
        router.push("two", tab: .search); XCTAssertEqual(router.paths[.search]?.count, 1)
        try await Task.sleep(for: .milliseconds(400)); XCTAssertEqual(router.paths[.search]?.count, 2)
        XCTAssertTrue(router.goBack(tab: .search)); XCTAssertEqual(router.paths[.search]?.count, 1, "Back never waits")
    }
}
