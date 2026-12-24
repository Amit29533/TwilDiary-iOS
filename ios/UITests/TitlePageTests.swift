import XCTest

/// Title pages open inside their tab: the tab bar stays, each tab keeps its place, and the buttons at the
/// top are iOS's own glass (owner, 24 December 2026).
@MainActor final class TitlePageTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }
    private var app: XCUIApplication!
    private func launch(_ tab: String) {
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "--ui-keep-launch-tab", "-theme", "native", "-nativeAppearance", "dark", "-launchTab", tab]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20))
    }
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }
    private func bar(_ place: String) { for name in ["Home", "Library", "Search"] { XCTAssertTrue(app.tabBars.buttons[name].isHittable, "\(name) on \(place)") } }
    private func back() { app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.9) }

    func testTheTabBarStaysAndEachTabKeepsItsPlace() throws {
        launch("library")
        let show = app.buttons["title-severance"], name = app.staticTexts["title-hero-name"]
        XCTAssertTrue(show.waitForExistence(timeout: 10)); show.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6)); shot("title-in-tab"); bar("a title")
        XCTAssertEqual(app.navigationBars.buttons.element(boundBy: 0).frame.midY, app.buttons["title-more"].frame.midY, accuracy: 2); XCTAssertFalse(app.buttons["title-cover-back"].exists)
        // Its awards, and their page.
        let awards = app.buttons["title-awards-all"]
        for _ in 0..<16 where !(awards.exists && awards.isHittable && awards.frame.maxY < app.frame.height * 0.82) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(awards.isHittable, "Severance has awards"); shot("title-awards"); awards.tap()
        XCTAssertTrue(app.staticTexts["Awards and nominations"].firstMatch.waitForExistence(timeout: 5)); shot("awards-page"); bar("its awards")
        app.swipeUp(); shot("awards-page-down")
        // Another tab, and back: the awards are still there.
        app.tabBars.buttons["Home"].tap(); XCTAssertTrue(app.buttons["cines-shortcut"].firstMatch.waitForExistence(timeout: 6) || app.buttons["canvas-shortcut"].exists)
        app.tabBars.buttons["Library"].tap(); XCTAssertTrue(app.buttons["awards-filter-all"].waitForExistence(timeout: 5), "The tab kept its place")
        back(); XCTAssertTrue(awards.waitForExistence(timeout: 3)); back()
        XCTAssertTrue(show.waitForExistence(timeout: 4)); XCTAssertTrue(show.isHittable); bar("Library again")
        // A swipe across the page goes back too, into the poster.
        show.tap(); XCTAssertTrue(name.waitForExistence(timeout: 6)); Thread.sleep(forTimeInterval: 0.8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(name.waitForNonExistence(timeout: 4)); XCTAssertTrue(show.isHittable); shot("library-after-swipe"); bar("Library after a swipe")
    }

    /// Opened and closed quickly: the bar's buttons are there each time, and gone on the tab's first page.
    func testOpenedAndClosedQuickly() throws {
        launch("library")
        let show = app.buttons["title-severance"], other = app.buttons["title-frieren"], more = app.buttons["title-more"]
        XCTAssertTrue(show.waitForExistence(timeout: 10))
        for title in [show, other, show] {
            title.tap(); XCTAssertTrue(more.waitForExistence(timeout: 5)); XCTAssertTrue(more.isHittable)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(more.waitForNonExistence(timeout: 3)); XCTAssertTrue(title.waitForExistence(timeout: 3))
        }
        shot("library-after-three")
        // A swipe let go early stays on the page, its buttons with it.
        show.tap(); XCTAssertTrue(more.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.5)), withVelocity: .slow, thenHoldForDuration: 0.6)
        shot("swipe-let-go"); XCTAssertTrue(more.exists && more.isHittable)
    }

    /// From Home's cards and from a search, the same; tapping the tab again goes back to its first page.
    func testFromHomeAndSearch() throws {
        launch("home")
        let title = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'progress-title-'")).firstMatch, name = app.staticTexts["title-hero-name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6)); bar("a title from Home"); shot("title-from-home")
        app.tabBars.buttons["Home"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 4)); XCTAssertTrue(title.waitForExistence(timeout: 4)); shot("home-after")
        app.tabBars.buttons["Search"].tap()
        let field = app.textFields["Search library and online"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("Frieren\n")
        let result = app.buttons["search-library-frieren"]
        XCTAssertTrue(result.waitForExistence(timeout: 6)); Thread.sleep(forTimeInterval: 1); result.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6)); bar("a title from Search"); shot("title-from-search")
        // An anime character's page: its heart on the bar's own glass.
        let character = app.buttons["anime-character-2"]
        for _ in 0..<12 where !(character.exists && character.isHittable) { app.swipeUp() }
        character.tap(); XCTAssertTrue(app.buttons["character-favourite"].waitForExistence(timeout: 6)); bar("a character"); shot("character-heart")
        app.buttons["character-favourite"].tap(); shot("character-heart-on"); app.buttons["character-favourite"].tap()
        // (Scrolled down: the title's name is in the bar by now.)
        back(); XCTAssertTrue(character.waitForExistence(timeout: 3)); back(); XCTAssertEqual(field.value as? String, "Frieren")
    }
}

/// The trailer's full screen, and a card swiped out of Sync Centre (owner's drawings, 24 December 2026).
@MainActor final class SwipeAndTrailerTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false; XCUIDevice.shared.orientation = .portrait }
    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }
    private func launch(_ tab: String, _ more: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "--ui-keep-launch-tab", "-theme", "native", "-nativeAppearance", "dark", "-launchTab", tab] + more
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20))
        return app
    }
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.6)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }

    func testTheTrailerInFullScreen() throws {
        let app = launch("library", ["--ui-trailer"])
        let show = app.buttons["title-severance"]
        XCTAssertTrue(show.waitForExistence(timeout: 10)); show.tap()
        let play = app.buttons["title-trailer"], full = app.buttons["title-trailer-full"], name = app.staticTexts["title-hero-name"]
        XCTAssertTrue(play.waitForExistence(timeout: 6)); XCTAssertFalse(full.exists, "Only while it plays"); Thread.sleep(forTimeInterval: 1); play.tap()
        // (They're gone three seconds after it starts, sooner than a slow Mac may look: a tap on the video, as you would.)
        let video = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.17)), limit = Date.now.addingTimeInterval(40)
        while !full.exists, Date.now < limit { if !play.exists { video.tap() }; _ = full.waitForExistence(timeout: 1.5) }
        XCTAssertTrue(full.exists, "While it plays, a button for the full screen")
        XCTAssertEqual(full.frame.midY, play.frame.midY, accuracy: 1); XCTAssertEqual(full.frame.height, play.frame.height, accuracy: 1); XCTAssertLessThan(full.frame.maxX, play.frame.minX)
        // Both go after a few seconds, and a tap on the video brings them back.
        XCTAssertTrue(full.waitForNonExistence(timeout: 6)); XCTAssertFalse(play.exists)
        video.tap(); shot("trailer-buttons"); XCTAssertTrue(full.waitForExistence(timeout: 3)); full.tap()
        // Opened by the button, with the phone upright: sideways, and it stays.
        let heading = app.descendants(matching: .any)["cines-turned-title"], arrow = app.buttons["cines-turned-back"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); shot("trailer-full"); XCTAssertEqual(heading.label, "Severance"); XCTAssertGreaterThan(app.frame.width, app.frame.height)
        Thread.sleep(forTimeInterval: 3.5); XCTAssertGreaterThan(app.frame.width, app.frame.height); shot("trailer-full-faded")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap(); XCTAssertTrue(arrow.waitForExistence(timeout: 3)); arrow.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5)); XCTAssertTrue(full.waitForExistence(timeout: 4), "Back on the page, still playing"); XCTAssertLessThan(app.frame.width, app.frame.height); shot("trailer-back")
        XCTAssertTrue(app.tabBars.buttons["Home"].isHittable)
        // The phone turned, and back.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); XCTAssertGreaterThan(app.frame.width, app.frame.height); Thread.sleep(forTimeInterval: 0.8)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(name.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(app.frame.width, app.frame.height)
        // Watched to its end over the whole screen: back upright by itself, the cover shown again.
        XCTAssertTrue(full.waitForNonExistence(timeout: 6)); video.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 4)); full.tap(); XCTAssertTrue(heading.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        // (Paused, its bar stays up to be dragged.)
        let bar = app.descendants(matching: .any)["cines-seek"].firstMatch, middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for _ in 0..<4 {
            middle.tap(); guard bar.waitForExistence(timeout: 2) else { continue }
            let before = bar.value as? String; Thread.sleep(forTimeInterval: 1.8)
            if bar.exists, bar.value as? String == before { break }
        }
        XCTAssertTrue(bar.exists)
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5))); shot("trailer-near-end"); middle.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 12)); XCTAssertTrue(play.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(play.label, "Play trailer"); XCTAssertFalse(full.exists); XCTAssertLessThan(app.frame.width, app.frame.height); shot("trailer-ended")
    }

    func testCardsAreSwipedAway() throws {
        let app = launch("more", ["--ui-sync-cards"])
        app.buttons["diary-sync-status"].firstMatch.tap()
        let done = app.staticTexts["Severance"], failed = app.staticTexts["Takopi’s Original Sin"], compared = app.staticTexts["Call of the Night"], other = app.staticTexts["Frieren: Beyond Journey’s End"]
        XCTAssertTrue(done.waitForExistence(timeout: 6)); shot("sync-cards")
        func swipe(_ card: XCUIElement, by distance: CGFloat, velocity: XCUIGestureVelocity = .default) {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: card.frame.midY))
            from.press(forDuration: 0.03, thenDragTo: from.withOffset(CGVector(dx: distance, dy: 0)), withVelocity: velocity, thenHoldForDuration: 0.1)
        }
        // A record goes at once, to the left…
        swipe(done, by: -170); XCTAssertTrue(done.waitForNonExistence(timeout: 3)); XCTAssertFalse(app.alerts.firstMatch.exists)
        // …and to the right, without going back a page.
        swipe(compared, by: 170); XCTAssertTrue(compared.waitForNonExistence(timeout: 3)); XCTAssertTrue(failed.exists, "Still in Sync Centre")
        // A short swipe rests on the bin; another card's closes it.
        swipe(other, by: -70, velocity: .slow); let bin = app.buttons["swipe-delete"]
        XCTAssertTrue(bin.waitForExistence(timeout: 2)); shot("sync-open"); XCTAssertTrue(other.exists)
        // One to be sent asks first: Cancel keeps it, Delete takes it.
        swipe(failed, by: 170); let ask = app.alerts["Delete this edit?"]
        XCTAssertTrue(ask.waitForExistence(timeout: 3)); shot("sync-asks"); ask.buttons["Cancel"].tap()
        XCTAssertTrue(ask.waitForNonExistence(timeout: 3)); XCTAssertTrue(failed.exists); Thread.sleep(forTimeInterval: 0.6)
        swipe(failed, by: -170); XCTAssertTrue(ask.waitForExistence(timeout: 3)); ask.buttons["Delete"].tap()
        XCTAssertTrue(failed.waitForNonExistence(timeout: 3)); XCTAssertTrue(other.exists); Thread.sleep(forTimeInterval: 0.8)
        // The bin itself.
        swipe(other, by: -70, velocity: .slow); XCTAssertTrue(bin.waitForExistence(timeout: 2)); bin.tap(); XCTAssertTrue(other.waitForNonExistence(timeout: 3)); shot("sync-empty")
        // From the screen's edge it's still iOS's way back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.buttons["diary-sync-status"].firstMatch.waitForExistence(timeout: 4))
    }

    /// Canvas has one title, with Library's switch under it.
    func testCanvasHasOneTitle() throws {
        let app = launch("home", [])
        let canvas = app.buttons["canvas-shortcut"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 10)); canvas.tap()
        let movies = app.buttons["canvas-tab-movies"], lists = app.buttons["canvas-tab-lists"]
        XCTAssertTrue(movies.waitForExistence(timeout: 6)); shot("canvas-switch")
        XCTAssertGreaterThan(movies.frame.width, app.frame.width * 0.25); XCTAssertEqual(movies.frame.width, lists.frame.width, accuracy: 2)
        app.buttons["canvas-tab-shows"].tap(); XCTAssertTrue(app.buttons["canvas-network"].waitForExistence(timeout: 4)); XCTAssertTrue(app.buttons["canvas-tab-shows"].isSelected); shot("canvas-switch-shows")
        lists.tap(); XCTAssertTrue(app.buttons["canvas-list-sort"].waitForExistence(timeout: 4)); shot("canvas-switch-lists")
    }
}
