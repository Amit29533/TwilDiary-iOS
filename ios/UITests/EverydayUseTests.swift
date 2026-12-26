import XCTest

/// An evening with the app, at the pace of a person, for a screen recording: what each step is called and when it began is
/// printed (`STEP home-scroll 1766…`), so the recording can be looked at step by step.
final class EverydayUseTests: PageTour {
    private func step(_ name: String, rest: TimeInterval = 1.3, _ body: () -> Void) {
        print("STEP \(name) \(Date.now.timeIntervalSince1970)"); body(); Thread.sleep(forTimeInterval: rest)
        XCTAssertEqual(app.state, .runningForeground, name)
    }
    private func button(_ start: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", start)).firstMatch }
    private func find(_ item: XCUIElement) { for _ in 0..<9 where !item.exists || !item.isHittable || item.frame.maxY > app.frame.height - 95 { drag(0.7, 0.4) } }

    func testAnEveningWithTheDiary() {
        open(["-theme", "native"], ["--ui-cines"])
        step("home-scroll") { app.swipeUp(); app.swipeUp(); app.swipeDown(); app.swipeDown(); app.swipeDown() }
        step("library") { app.appTabBars.buttons["Library"].tap() }
        step("library-shows") { app.buttons["category-shows"].tap() }
        step("library-list") { app.buttons["library-layout-list"].firstMatch.tap() }
        step("library-shelves") { app.buttons["library-layout-shelves"].firstMatch.tap() }
        step("library-grid") { app.buttons["library-layout"].firstMatch.tap(); app.buttons["category-all"].tap() }
        step("title-open", rest: 2) { button("title-").tap() }
        step("title-scroll") { app.swipeUp(); app.swipeUp(); app.swipeDown() }
        step("title-back") { if app.staticTexts["title-hero-name"].exists { back() } }
        step("glance") { app.appTabBars.buttons["Glance"].tap() }
        step("search") { app.appTabBars.buttons["Search"].tap() }
        step("search-scroll") { app.swipeUp(); app.swipeDown() }
        step("profile") { app.appTabBars.buttons["Profile"].tap() }
        step("statistics", rest: 2) { app.buttons["settings-statistics"].waitAndTap() }
        step("statistics-scroll") { app.swipeUp(); app.swipeUp(); app.swipeDown() }
        step("statistics-back") { back() }
        step("home") { app.appTabBars.buttons["Home"].tap() }
        let explore = app.buttons["explore-shortcut"], canvas = app.buttons["canvas-shortcut"], cines = app.buttons["cines-shortcut"]
        find(explore); step("explore", rest: 2.5) { explore.tap() }
        step("explore-scroll") { app.swipeUp(); app.swipeUp(); app.swipeUp(); app.swipeDown() }
        step("explore-back") { back() }
        step("canvas", rest: 2.5) { canvas.tap() }
        step("canvas-scroll") { app.swipeUp(); app.swipeUp() }
        step("canvas-back") { back() }
        step("cines", rest: 5) { cines.tap() }
        step("cines-next", rest: 3) { app.swipeUp() }
        step("cines-back") { app.buttons["cines-back"].firstMatch.tap() }
    }
    func testAnEveningInJellySpace() throws {
        try space(["-theme", "native"])
        step("js-home-scroll") { app.swipeUp(); app.swipeUp(); app.swipeDown(); app.swipeDown() }
        step("js-library", rest: 2) { app.appTabBars.buttons["Library"].tap() }
        step("js-library-scroll") { app.swipeUp(); app.swipeDown() }
        step("js-search") { search("Severance") }
        step("js-show", rest: 2.5) { button("jellyspace-title-").tap() }
        step("js-show-scroll") { app.swipeUp(); app.swipeUp(); app.swipeDown(); app.swipeDown() }
        step("js-play", rest: 7) { app.buttons["jellyspace-detail-play"].waitAndTap() }
        step("js-controls", rest: 2) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        step("js-close", rest: 2) {
            let cross = app.buttons["jellyspace-close"]
            for _ in 0..<5 where !app.buttons["jellyspace-detail-play"].exists {
                if !cross.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)).tap(); _ = cross.waitForExistence(timeout: 2) }
                if cross.exists { cross.tap() }
                _ = app.buttons["jellyspace-detail-play"].waitForExistence(timeout: 3)
            }
        }
        step("js-cast-search") { app.appTabBars.buttons["Search"].tap(); search("Song Kang-ho") }
        step("js-cast", rest: 2.5) { button("jellyspace-person-").tap() }
        step("js-cast-scroll") { app.swipeUp(); app.swipeDown() }
        step("js-full-profile", rest: 2.5) { app.buttons["jellyspace-person-profile"].firstMatch.waitAndTap() }
        step("js-full-profile-back") { back() }
        step("js-home") { app.appTabBars.buttons["Home"].tap() }
    }
    /// Pages opened from Search with the keyboard up: whole from the first moment, not cut where the keyboard was.
    func testOpenedOverTheKeyboardInJellySpace() throws {
        try space(["-theme", "native"])
        step("over-search") { search("Severance") }
        step("over-show", rest: 2) { button("jellyspace-title-").tap() }
        XCTAssertTrue(app.buttons["jellyspace-detail-play"].exists)
        step("over-back") { back() }
        step("over-search-person") { search("Song Kang-ho") }
        step("over-person", rest: 2) { button("jellyspace-person-").tap() }
        XCTAssertTrue(app.staticTexts["jellyspace-person-name"].exists)
    }
    func testOpenedOverTheKeyboardInTheDiary() {
        open(["-theme", "native"])
        step("diary-search") { app.appTabBars.buttons["Search"].tap() }
        let field = app.textFields.firstMatch
        step("diary-type", rest: 2.5) { field.waitAndTap(); field.typeText("frieren") }
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let found = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'frieren' AND NOT label CONTAINS[c] 'search'")).firstMatch
        step("diary-title", rest: 2) { found.waitAndTap() }
        XCTAssertTrue(app.staticTexts["title-hero-name"].exists)
    }
}
