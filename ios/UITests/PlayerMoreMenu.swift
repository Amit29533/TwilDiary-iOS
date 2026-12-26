import XCTest

/// The player's More menu, open: its rows are "Size (Fit)", "Upscaling (Auto)", and each opens its choices.
@MainActor extension XCUIApplication {
    func moreRow(_ name: String) -> XCUIElement { buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + " (")).firstMatch }
    /// Sideways the menu is longer than the screen: scrolled until the row is there to tap.
    func reachMoreRow(_ name: String) -> XCUIElement {
        let row = moreRow(name)
        for _ in 0..<5 {
            if row.waitForExistence(timeout: 1), row.isHittable, row.frame.maxY < frame.height - 24 { break }
            let start = coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.72))
            start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -130)), withVelocity: .slow, thenHoldForDuration: 0.15)
            Thread.sleep(forTimeInterval: 0.7)
        }
        return row
    }
    func choose(_ choice: String, for name: String) {
        reachMoreRow(name).tap()
        buttons[choice].firstMatch.waitAndTap()
    }
}
