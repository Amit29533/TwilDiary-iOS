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
        XCTAssertTrue(app.appTabBars.buttons["Home"].waitForExistence(timeout: 20))
    }
    private func shot(_ name: String) {
        Thread.sleep(forTimeInterval: 0.8)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }
    private func bar(_ place: String) { for name in ["Home", "Library", "Search"] { XCTAssertTrue(app.appTabBars.buttons[name].isHittable, "\(name) on \(place)") } }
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
        app.appTabBars.buttons["Home"].tap(); XCTAssertTrue(app.buttons["cines-shortcut"].firstMatch.waitForExistence(timeout: 6) || app.buttons["canvas-shortcut"].exists)
        app.appTabBars.buttons["Library"].tap(); XCTAssertTrue(app.buttons["awards-filter-all"].waitForExistence(timeout: 5), "The tab kept its place")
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

    /// The progress card's next episode with its Mark watched under it, then the episode's own page: a hidden one
    /// stays hidden until Reveal, a watched one says when.
    func testTheProgressCardAndTheEpisodePage() throws {
        launch("library")
        let show = app.buttons["title-again"], next = app.buttons["title-up-next"], mark = app.buttons["mark-title-watch"], mine = app.buttons["title-personal-rating"], everyone = app.buttons["title-community-rating"]
        XCTAssertTrue(show.waitForExistence(timeout: 10)); show.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 8)); shot("title-top")
        for _ in 0..<5 where !(mine.isHittable && mine.frame.maxY < app.frame.height * 0.8) { app.swipeUp(velocity: .slow) }
        shot("title-card")
        XCTAssertEqual(next.value as? String, "Hidden"); XCTAssertTrue(mark.label.contains("Mark E9 watched"), mark.label)
        XCTAssertLessThan(next.frame.maxY, mark.frame.minY); XCTAssertLessThan(mark.frame.maxY, mine.frame.minY); XCTAssertEqual(mine.frame.midY, everyone.frame.midY, accuracy: 2); XCTAssertTrue(everyone.isHittable)
        // The first tap shows it, the second opens it.
        next.tap(); expectation(for: NSPredicate(format: "value != 'Hidden'"), evaluatedWith: next); waitForExpectations(timeout: 5); shot("title-card-shown"); next.tap()
        let close = app.buttons["episode-sheet-close"], reveal = app.buttons["episode-sheet-reveal-10"], forward = app.buttons["Next episode"].firstMatch, back = app.buttons["Previous episode"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5)); shot("episode-page"); XCTAssertTrue(close.isHittable && app.buttons["Share episode"].firstMatch.isHittable && forward.isHittable && back.isHittable)
        // On to the tenth: still a secret, here and in the button that led to it.
        XCTAssertEqual(forward.value as? String, "Episode 10"); forward.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 4)); shot("episode-hidden"); XCTAssertTrue(reveal.isHittable); reveal.tap()
        XCTAssertTrue(reveal.waitForNonExistence(timeout: 4)); shot("episode-revealed")
        back.tap(); Thread.sleep(forTimeInterval: 0.8); back.tap(); Thread.sleep(forTimeInterval: 0.8)
        let watched = app.buttons.matching(identifier: "episode-sheet-watched").allElementsBoundByIndex.filter { $0.isHittable }
        XCTAssertEqual(watched.first?.label, "Watched"); XCTAssertTrue(app.buttons.matching(identifier: "episode-sheet-history").allElementsBoundByIndex.contains { $0.isHittable }); shot("episode-watched")
        close.tap(); XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        // The season is the heading; one button for list or cards; the way to all of them; then the tags.
        let all = app.buttons["title-all-episodes"], season = app.buttons["title-season"], layout = app.buttons["episodes-layout"]
        for _ in 0..<8 where !(all.isHittable && all.frame.maxY < app.frame.height * 0.82) { app.swipeUp(velocity: .slow) }
        // (On a busy Mac a slow swipe can go past the heading.)
        for _ in 0..<3 where !season.isHittable { app.swipeDown(velocity: .slow) }
        shot("title-episodes"); XCTAssertTrue(season.isHittable && layout.isHittable); XCTAssertEqual(season.frame.midY, layout.frame.midY, accuracy: 3)
        XCTAssertTrue(app.buttons["title-episode-9"].isHittable); layout.tap(); XCTAssertTrue(app.buttons["episode-thumbnail-9"].waitForExistence(timeout: 4)); shot("title-episodes-cards")
        layout.tap(); XCTAssertTrue(app.buttons["title-episode-9"].waitForExistence(timeout: 4))
        app.swipeUp(); shot("title-after-episodes"); app.swipeUp(); shot("title-further"); app.swipeUp(); shot("title-further-2")
    }

    /// The page of a title that isn't in your diary looks the same ("both pages should look similar"): the card with
    /// its one button and Community, the same episodes with nothing to tick, then the tags.
    func testAPreviewLooksTheSame() throws {
        launch("home")
        let show = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home-recommended-' AND identifier != 'home-recommended-more'")).firstMatch
        for _ in 0..<8 where !(show.exists && show.isHittable && show.frame.maxY < app.frame.height * 0.86) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(show.isHittable); show.tap()
        let add = app.buttons["catalog-add"], everyone = app.buttons["title-community-rating"]
        XCTAssertTrue(add.waitForExistence(timeout: 10)); shot("preview-top")
        for _ in 0..<4 where !(everyone.isHittable && everyone.frame.maxY < app.frame.height * 0.8) { app.swipeUp(velocity: .slow) }
        XCTAssertLessThan(add.frame.maxY, everyone.frame.minY); XCTAssertFalse(app.buttons["title-personal-rating"].exists, "Your own rating is for titles in your diary"); shot("preview-card")
        let all = app.buttons["catalog-all-episodes"], season = app.buttons["catalog-season"], layout = app.buttons["catalog-episodes-layout"], first = app.buttons["title-episode-1"]
        // Small steps: the whole section, heading to last line, is what's checked.
        for _ in 0..<24 where !(all.exists && all.isHittable && all.frame.maxY < app.frame.height * 0.86) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56)), withVelocity: .default, thenHoldForDuration: 0.1)
        }
        // A drag can carry on past the heading (it went off the top once): back to it, the last line still in view.
        for _ in 0..<8 where !season.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56)), withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        let tag = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-tag-'")).firstMatch
        if tag.exists { XCTAssertGreaterThan(tag.frame.minY, all.frame.maxY, "The tags come after the episodes") }
        shot("preview-episodes"); XCTAssertTrue(all.isHittable && season.isHittable && layout.isHittable); XCTAssertEqual(season.frame.midY, layout.frame.midY, accuracy: 3)
        XCTAssertTrue(first.isHittable); XCTAssertEqual((first.value as? String)?.hasPrefix("Hidden"), true); XCTAssertFalse(app.buttons["episode-watch-1"].exists, "Nothing to tick outside your diary")
        first.tap(); expectation(for: NSPredicate(format: "NOT (value BEGINSWITH 'Hidden')"), evaluatedWith: first); waitForExpectations(timeout: 5); first.tap()
        let close = app.buttons["episode-sheet-close"], reveal = app.buttons["episode-sheet-reveal-2"]
        XCTAssertTrue(close.waitForExistence(timeout: 5)); shot("preview-episode-page"); XCTAssertFalse(app.buttons["episode-sheet-watched"].exists)
        app.buttons["Next episode"].firstMatch.tap(); XCTAssertTrue(reveal.waitForExistence(timeout: 4)); shot("preview-episode-hidden"); reveal.tap(); XCTAssertTrue(reveal.waitForNonExistence(timeout: 5)); shot("preview-episode-revealed")
        close.tap(); XCTAssertTrue(close.waitForNonExistence(timeout: 4))
        layout.tap(); XCTAssertTrue(app.buttons["episode-thumbnail-1"].waitForExistence(timeout: 4)); shot("preview-episodes-cards"); layout.tap(); XCTAssertTrue(first.waitForExistence(timeout: 4))
        all.tap(); XCTAssertTrue(app.buttons["episodes-page-season"].waitForExistence(timeout: 6)); shot("preview-all-episodes")
    }

    /// From Home's cards and from a search, the same; tapping the tab again goes back to its first page.
    func testFromHomeAndSearch() throws {
        launch("home")
        let title = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'progress-title-'")).firstMatch, name = app.staticTexts["title-hero-name"]
        XCTAssertTrue(title.waitForExistence(timeout: 10)); title.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6)); bar("a title from Home"); shot("title-from-home")
        app.appTabBars.buttons["Home"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 4)); XCTAssertTrue(title.waitForExistence(timeout: 4)); shot("home-after")
        app.appTabBars.buttons["Search"].tap()
        let field = app.textFields["Search library and online"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText("Frieren\n")
        let result = app.buttons["search-library-frieren"]
        XCTAssertTrue(result.waitForExistence(timeout: 6)); Thread.sleep(forTimeInterval: 1); result.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 6)); bar("a title from Search"); shot("title-from-search")
        // An anime character's page: its heart on the bar's own glass.
        let character = app.buttons["anime-character-2"]
        // Clear of the tab bar: with its middle under the bar it still counts as hittable, and the tap was the bar's.
        let foot = app.appTabBars.firstMatch.frame.minY - 8
        for _ in 0..<24 where !(character.exists && character.isHittable && character.frame.maxY < foot) { app.swipeUp(velocity: .slow) }
        XCTAssertLessThan(character.frame.maxY, foot); character.tap(); XCTAssertTrue(app.buttons["character-favourite"].waitForExistence(timeout: 6)); bar("a character"); shot("character-heart")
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
        XCTAssertTrue(app.appTabBars.buttons["Home"].waitForExistence(timeout: 20))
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
        // (Each read once: they fade as it looks.)
        let place = full.frame, beside = play.frame, screen = app.frame, spot = CGVector(dx: place.midX / screen.width, dy: place.midY / screen.height)
        XCTAssertEqual(place.midY, beside.midY, accuracy: 1); XCTAssertEqual(place.height, beside.height, accuracy: 1); XCTAssertLessThan(place.maxX, beside.minX)
        // Both go after a few seconds, and a tap on the video brings them back.
        XCTAssertTrue(full.waitForNonExistence(timeout: 6)); XCTAssertFalse(play.exists)
        video.tap(); XCTAssertTrue(full.waitForExistence(timeout: 3)); shot("trailer-buttons")
        // (Tapped where it is: on a busy Mac it had faded while its place was looked up again.)
        if !full.exists { video.tap(); _ = full.waitForExistence(timeout: 3) }
        app.coordinate(withNormalizedOffset: spot).tap()
        // Opened by the button, with the phone upright: sideways, and it stays.
        let heading = app.descendants(matching: .any)["cines-turned-title"], arrow = app.buttons["cines-turned-back"]
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); shot("trailer-full"); XCTAssertEqual(heading.label, "Severance"); XCTAssertGreaterThan(app.frame.width, app.frame.height)
        Thread.sleep(forTimeInterval: 3.5); XCTAssertGreaterThan(app.frame.width, app.frame.height); shot("trailer-full-faded")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap(); XCTAssertTrue(arrow.waitForExistence(timeout: 3)); arrow.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 5)); XCTAssertTrue(full.waitForExistence(timeout: 4), "Back on the page, still playing"); XCTAssertLessThan(app.frame.width, app.frame.height); shot("trailer-back")
        XCTAssertTrue(app.appTabBars.buttons["Home"].isHittable)
        // Out and straight back in: it stays open (the one before was still being closed, and took this one
        // with it). Tapped where the button is, at once: looking for it first takes a second or more.
        // (Its arrow just brought back: tapped as it faded, that tap only brought it back.)
        func leave() {
            _ = arrow.waitForNonExistence(timeout: 5)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap(); XCTAssertTrue(arrow.waitForExistence(timeout: 3)); arrow.tap()
        }
        XCTAssertTrue(full.waitForNonExistence(timeout: 6)); video.tap(); XCTAssertTrue(full.waitForExistence(timeout: 3)); app.coordinate(withNormalizedOffset: spot).tap(); XCTAssertTrue(heading.waitForExistence(timeout: 5))
        leave()
        var again = false
        for _ in 0..<3 where !again { app.coordinate(withNormalizedOffset: spot).tap(); Thread.sleep(forTimeInterval: 0.4); again = heading.exists }
        XCTAssertTrue(again); Thread.sleep(forTimeInterval: 1.6); XCTAssertTrue(heading.exists, "Still open"); XCTAssertGreaterThan(app.frame.width, app.frame.height)
        leave(); XCTAssertTrue(name.waitForExistence(timeout: 5))
        // The phone turned, and back.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); XCTAssertGreaterThan(app.frame.width, app.frame.height); Thread.sleep(forTimeInterval: 0.8)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(name.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(app.frame.width, app.frame.height)
        // Watched to its end over the whole screen: back upright by itself, the cover shown again.
        XCTAssertTrue(full.waitForNonExistence(timeout: 6)); video.tap()
        XCTAssertTrue(full.waitForExistence(timeout: 4)); app.coordinate(withNormalizedOffset: spot).tap(); XCTAssertTrue(heading.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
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
        // A finished change is a row (a button); what needs you is a card with the title in it.
        func change(_ title: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "identifier == 'sync-change' AND label BEGINSWITH %@", title)).firstMatch }
        let done = change("Severance"), other = change("Frieren"), failed = app.staticTexts["Takopi’s Original Sin"], compared = app.staticTexts["Call of the Night"]
        XCTAssertTrue(done.waitForExistence(timeout: 6)); shot("sync-cards")
        func swipe(_ card: XCUIElement, by distance: CGFloat, velocity: XCUIGestureVelocity = .default) {
            let from = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.midX, dy: card.frame.midY))
            from.press(forDuration: 0.03, thenDragTo: from.withOffset(CGVector(dx: distance, dy: 0)), withVelocity: velocity, thenHoldForDuration: 0.1)
        }
        // A record goes at once, to the right without going back a page…
        swipe(compared, by: 170); XCTAssertTrue(compared.waitForNonExistence(timeout: 3)); XCTAssertTrue(failed.exists, "Still in Sync Centre"); Thread.sleep(forTimeInterval: 0.6)
        // …and to the left.
        swipe(done, by: -170); XCTAssertTrue(done.waitForNonExistence(timeout: 3)); XCTAssertFalse(app.alerts.firstMatch.exists); Thread.sleep(forTimeInterval: 0.6)
        // A short swipe rests on the bin; another card's closes it.
        swipe(other, by: -70, velocity: .slow); let bin = app.buttons["swipe-delete"]
        XCTAssertTrue(bin.waitForExistence(timeout: 2)); shot("sync-open"); XCTAssertTrue(other.exists)
        // One to be sent asks first: Cancel keeps it, Delete takes it.
        swipe(failed, by: 170); let ask = app.alerts["Delete this edit?"]
        XCTAssertTrue(ask.waitForExistence(timeout: 3)); shot("sync-asks"); ask.buttons["Cancel"].tap()
        XCTAssertTrue(ask.waitForNonExistence(timeout: 3)); XCTAssertTrue(failed.exists); Thread.sleep(forTimeInterval: 0.6)
        swipe(failed, by: -170); XCTAssertTrue(ask.waitForExistence(timeout: 3)); ask.buttons["Delete"].tap()
        XCTAssertTrue(failed.waitForNonExistence(timeout: 3)); XCTAssertTrue(other.exists); XCTAssertTrue(app.staticTexts["Control Z"].exists); Thread.sleep(forTimeInterval: 0.8)
        // The bin itself.
        swipe(other, by: -70, velocity: .slow); XCTAssertTrue(bin.waitForExistence(timeout: 2)); bin.tap(); XCTAssertTrue(other.waitForNonExistence(timeout: 3)); shot("sync-empty")
        // From the screen's edge it's still iOS's way back.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.buttons["diary-sync-status"].firstMatch.waitForExistence(timeout: 4))
    }

    /// One entry per change, opened to its trackers; a logo shows one tracker's; Clear all empties the page, asking
    /// first while something isn't sent (owner, 25 Dec 2026).
    func testSyncCentreIsOneEntryPerChangeAndClears() throws {
        let app = launch("more", ["--ui-sync-cards"])
        app.buttons["diary-sync-status"].firstMatch.tap()
        let rows = app.buttons.matching(identifier: "sync-change"), clear = app.buttons["sync-clear-all"], list = rows.matching(NSPredicate(format: "label BEGINSWITH 'Severance'")).firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 6)); XCTAssertEqual(rows.count, 2, "Nine sends, two changes")
        XCTAssertTrue(list.label.contains("List changed"), list.label); XCTAssertTrue(rows.element(boundBy: 1).label.contains("2 watches"), rows.element(boundBy: 1).label)
        XCTAssertTrue(app.descendants(matching: .any)["sync-summary"].firstMatch.label.contains("2 titles need you")); shot("sync-page")
        for _ in 0..<4 where !(list.isHittable && list.frame.maxY < app.frame.height - 220) { app.swipeUp(velocity: .slow) }
        list.tap(); let sent = app.descendants(matching: .any)["sync-sent-Simkl"].firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 3)); XCTAssertGreaterThan(sent.frame.minY, list.frame.minY); shot("sync-opened"); list.tap(); XCTAssertTrue(sent.waitForNonExistence(timeout: 3))
        for _ in 0..<3 { app.swipeDown() }
        // Only WeTrakr's: one change, and nothing that needs you.
        app.buttons["sync-filter-WeTrakr"].tap(); XCTAssertTrue(app.staticTexts["Call of the Night"].waitForNonExistence(timeout: 3)); XCTAssertEqual(rows.count, 1); shot("sync-one-tracker")
        app.buttons["sync-filter-all"].tap(); XCTAssertTrue(app.staticTexts["Call of the Night"].waitForExistence(timeout: 3))
        clear.tap(); let ask = app.alerts["Clear all?"]; XCTAssertTrue(ask.waitForExistence(timeout: 3)); shot("sync-clear-asks"); ask.buttons["Clear finished only"].tap()
        XCTAssertTrue(app.staticTexts["Frieren: Beyond Journey’s End"].waitForNonExistence(timeout: 3)); XCTAssertEqual(rows.count, 0)
        for (title, why) in [("Call of the Night", "Its rating waits for you"), ("Takopi’s Original Sin", "Not sent yet"), ("Control Z", "Not sent yet")] { XCTAssertTrue(app.staticTexts[title].exists, why) }
        XCTAssertTrue(app.descendants(matching: .any)["sync-summary"].firstMatch.label.contains("2 titles need you")); shot("sync-finished-cleared")
        clear.tap(); XCTAssertTrue(ask.waitForExistence(timeout: 3)); ask.buttons["Clear everything"].tap()
        XCTAssertTrue(app.staticTexts["Nothing here"].waitForExistence(timeout: 4)); XCTAssertFalse(clear.isEnabled); shot("sync-cleared")
    }

    /// Canvas has one title, with the underlined words under it.
    func testCanvasHasOneTitle() throws {
        let app = launch("home", [])
        let canvas = app.buttons["canvas-shortcut"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 10)); canvas.tap()
        let movies = app.buttons["canvas-tab-movies"], lists = app.buttons["canvas-tab-lists"]
        XCTAssertTrue(movies.waitForExistence(timeout: 6)); shot("canvas-switch")
        XCTAssertGreaterThanOrEqual(movies.frame.height, 44); XCTAssertEqual(movies.frame.midY, lists.frame.midY, accuracy: 1); XCTAssertLessThan(lists.frame.maxX, app.frame.width)
        XCTAssertTrue(movies.isSelected); XCTAssertFalse(lists.isSelected)
        app.buttons["canvas-tab-shows"].tap(); XCTAssertTrue(app.buttons["canvas-network"].waitForExistence(timeout: 4)); XCTAssertTrue(app.buttons["canvas-tab-shows"].isSelected); shot("canvas-switch-shows")
        lists.tap(); XCTAssertTrue(app.buttons["canvas-list-sort"].waitForExistence(timeout: 4)); shot("canvas-switch-lists")
    }
}
