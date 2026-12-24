import XCTest

/// Cines on the screen, with clips of its own and a pretend player in YouTube's place (`CinesSample`).
@MainActor final class CinesTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false; XCUIDevice.shared.orientation = .portrait }
    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    private func shot(_ app: XCUIApplication, _ name: String) {
        // (The whole screen: a picture of the app alone comes out cut while it's sideways.)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }
    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func open(_ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "--ui-keep-launch-tab", "-theme", "native", "-launchTab", "home"] + (more.contains("--ui-cines-live") ? [] : ["--ui-cines"]) + more
        app.launch()
        let shortcut = app.buttons["cines-shortcut"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 20))
        XCTAssertTrue(shortcut.isHittable, "All three fit"); XCTAssertEqual(shortcut.frame.width, app.buttons["explore-shortcut"].frame.width, accuracy: 1)
        shortcut.tap()
        return app
    }
    /// The clip on screen, by its line of kind and channel (the pages above and below are there too).
    private func title(_ app: XCUIApplication, _ name: String, timeout: Double = 8) -> Bool {
        let end = Date.now.addingTimeInterval(timeout)
        let words = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name))
        repeat {
            if words.allElementsBoundByIndex.contains(where: { $0.frame.midY > app.frame.height * 0.5 && $0.frame.midY < app.frame.height && $0.frame.height < 200 }) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        } while Date.now < end
        return false
    }
    private func percent(_ app: XCUIApplication) -> Int { Int((app.descendants(matching: .any)["cines-seek"].value as? String ?? "").replacingOccurrences(of: " percent", with: "")) ?? -1 }
    private func plays(_ app: XCUIApplication, timeout: Double = 50) -> Bool {
        let end = Date.now.addingTimeInterval(timeout)
        while Date.now < end { if any(app, "cines-seek").exists, percent(app) > 0 { return true }; Thread.sleep(forTimeInterval: 0.2) }
        return false
    }
    private func video(_ app: XCUIApplication) -> CGRect {
        app.descendants(matching: .any).matching(identifier: "cines-video").allElementsBoundByIndex.map(\.frame).min { abs($0.midY - app.frame.midY) < abs($1.midY - app.frame.midY) } ?? .zero
    }

    /// Where the page has always put a wide clip: the middle of the screen, or 8 pt clear of the buttons
    /// when they reach that far up (they do, just, above the tab bar).
    private func place(_ app: XCUIApplication) -> CGFloat {
        let plan = app.buttons.matching(NSPredicate(format: "identifier IN {'cines-plan', 'cines-planned', 'cines-state'}")).allElementsBoundByIndex.map(\.frame.minY).filter { $0 > app.frame.midY && $0 < app.frame.maxY }.min() ?? 0
        return min(app.frame.midY, plan - 8 - app.frame.width * 9 / 32)
    }

    /// The video in the middle of the screen, with why it's here, its score, a synopsis that opens without
    /// reaching the video, and the line that says what it is.
    func testAWideClipAndItsWords() throws {
        let app = open()
        XCTAssertTrue(plays(app)); Thread.sleep(forTimeInterval: 2); shot(app, "cines-wide")
        let box = video(app)
        XCTAssertEqual(box.midY, place(app), accuracy: 1.5, "the owner's place for it"); XCTAssertEqual(box.midY, app.frame.midY, accuracy: 16)
        XCTAssertEqual(box.width, app.frame.width, accuracy: 1); XCTAssertEqual(box.height, box.width * 9 / 16, accuracy: 1)
        XCTAssertTrue(title(app, "Because you loved Severance")); XCTAssertTrue(title(app, "8.8")); XCTAssertTrue(title(app, "Official trailer · Studio channel"))
        let synopsis = app.buttons["cines-synopsis"].firstMatch, closed = synopsis.frame.height
        synopsis.tap(); Thread.sleep(forTimeInterval: 0.8); shot(app, "cines-synopsis")
        XCTAssertGreaterThan(synopsis.frame.height, closed + 20)
        XCTAssertGreaterThan(synopsis.frame.height, closed * 2, "nearly as far as the video"); XCTAssertGreaterThan(synopsis.frame.minY - 60, box.maxY, "but it stays under it")
        for id in ["cines-details", "cines-sound", "cines-options", "cines-back"] { XCTAssertTrue(app.buttons[id].firstMatch.isHittable, id) }
        XCTAssertGreaterThan(app.buttons.matching(NSPredicate(format: "identifier IN {'cines-plan', 'cines-planned', 'cines-state'}")).firstMatch.frame.minY, box.maxY, "nothing over the video")
        app.swipeUp(); XCTAssertTrue(title(app, "On your Planned list")); XCTAssertTrue(plays(app)); Thread.sleep(forTimeInterval: 1); shot(app, "cines-second")
        XCTAssertEqual(video(app).midY, box.midY, accuracy: 1)
    }

    /// More of the same title sits sideways, and swiping back returns to its own clip.
    func testMoreOfATitleSideways() throws {
        let app = open()
        XCTAssertTrue(plays(app))
        let dots = any(app, "cines-dots")
        XCTAssertTrue(dots.waitForExistence(timeout: 6)); XCTAssertEqual(dots.label, "Clip 1 of 3 for this title")
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)), left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        middle.press(forDuration: 0.02, thenDragTo: left); Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(dots.label, "Clip 2 of 3 for this title"); XCTAssertTrue(title(app, "Clip · Studio channel")); XCTAssertTrue(plays(app)); shot(app, "cines-sideways")
        left.press(forDuration: 0.02, thenDragTo: middle); Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(dots.label, "Clip 1 of 3 for this title"); XCTAssertTrue(title(app, "Official trailer · Studio channel")); XCTAssertTrue(plays(app))
    }

    /// One tap pauses, two plan the title, and a held finger plays at twice the speed without pausing.
    func testTapsAndAHeldFinger() throws {
        let app = open()
        XCTAssertTrue(plays(app))
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.tap(); Thread.sleep(forTimeInterval: 1)
        let paused = percent(app); Thread.sleep(forTimeInterval: 1.5); XCTAssertEqual(percent(app), paused, "paused"); shot(app, "cines-paused")
        middle.tap(); Thread.sleep(forTimeInterval: 1.5); XCTAssertGreaterThan(percent(app), paused)
        let before = percent(app), at = Date.now
        middle.press(forDuration: 2.5)
        let plain = Date.now.timeIntervalSince(at) / 20 * 100, gained = Double(percent(app) - before)
        XCTAssertGreaterThan(gained, plain + 6, "2.5 s of it at twice the speed")
        Thread.sleep(forTimeInterval: 1); let after = percent(app); Thread.sleep(forTimeInterval: 1.2); XCTAssertNotEqual(percent(app), after, "it plays on")
        // (The sample diary can't be changed, so only the tick shows; adding is what Plan's button does.)
        XCTAssertTrue(app.buttons["cines-plan"].firstMatch.exists)
        middle.doubleTap(); shot(app, "cines-planned-burst")
        let now = percent(app); Thread.sleep(forTimeInterval: 1.5); XCTAssertNotEqual(percent(app), now, "two taps don't pause it")
    }

    /// The time over the finger, then the next clip by itself; a Short starts again; and it can be switched off.
    func testTheBarAndTheNextClip() throws {
        let app = open()
        XCTAssertTrue(plays(app))
        let bar = any(app, "cines-seek")
        func to(_ part: CGFloat) { bar.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).press(forDuration: 0.3, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: part, dy: 0.5))) }
        to(0.5); XCTAssertGreaterThan(percent(app), 45)
        to(0.93); XCTAssertTrue(title(app, "On your Planned list", timeout: 6), "the next one came by itself"); XCTAssertTrue(plays(app))
        app.buttons["cines-options"].tap(); shot(app, "cines-menu")
        let next = app.buttons["cines-next"].exists ? app.buttons["cines-next"] : app.switches["cines-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 3)); next.tap(); Thread.sleep(forTimeInterval: 1)
        to(0.93); Thread.sleep(forTimeInterval: 3.5); XCTAssertTrue(title(app, "On your Planned list")); XCTAssertLessThan(percent(app), 60, "it started again")
    }

    /// Not for me: the clip goes, Undo brings it back; hidden for good, it's in Hidden titles.
    func testNotForMe() throws {
        let app = open()
        XCTAssertTrue(plays(app))
        app.buttons["cines-options"].tap(); app.buttons["cines-not-for-me"].tap()
        XCTAssertTrue(any(app, "cines-notice").waitForExistence(timeout: 3)); XCTAssertTrue(title(app, "On your Planned list")); shot(app, "cines-not-for-me")
        app.buttons["cines-undo"].tap(); XCTAssertTrue(title(app, "Because you loved Severance")); XCTAssertTrue(plays(app)); XCTAssertFalse(any(app, "cines-notice").exists)
        app.buttons["cines-options"].tap(); app.buttons["cines-not-for-me"].tap(); XCTAssertTrue(title(app, "On your Planned list")); XCTAssertTrue(plays(app))
        app.buttons["cines-options"].tap(); app.buttons["cines-hidden"].tap()
        let again = app.buttons["cines-unhide"]
        XCTAssertTrue(again.waitForExistence(timeout: 4)); Thread.sleep(forTimeInterval: 0.8); shot(app, "cines-hidden")
        again.tap(); XCTAssertTrue(any(app, "cines-hidden-empty").waitForExistence(timeout: 3)); app.buttons["Done"].tap()
        XCTAssertTrue(plays(app))
    }

    /// Turned, a wide clip fills the screen and goes on from where it was; upright again, it's in its own place.
    func testTurnedSideways() throws {
        let app = open()
        XCTAssertTrue(plays(app)); Thread.sleep(forTimeInterval: 1)
        let before = percent(app), box = video(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        let name = any(app, "cines-turned-title")
        XCTAssertTrue(name.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8); shot(app, "cines-turned")
        XCTAssertGreaterThan(app.frame.width, app.frame.height); XCTAssertTrue(name.label.hasPrefix("Frieren")); XCTAssertGreaterThanOrEqual(percent(app), before)
        Thread.sleep(forTimeInterval: 3.5); shot(app, "cines-turned-faded")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["cines-options"].waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1.2); shot(app, "cines-upright")
        XCTAssertLessThan(app.frame.width, app.frame.height); XCTAssertTrue(title(app, "Because you loved Severance")); XCTAssertEqual(video(app).midY, box.midY, accuracy: 1)
        let now = percent(app); Thread.sleep(forTimeInterval: 1.5); XCTAssertNotEqual(percent(app), now, "still playing")
        // At its end the next wide clip comes, sideways too, and it's the one in its place upright.
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(name.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.6)
        // (Paused, the bar stays for the finger.)
        let bar = any(app, "cines-seek"), middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for _ in 0..<3 where !any(app, "cines-turned-back").exists { middle.tap(); Thread.sleep(forTimeInterval: 0.4) }
        XCTAssertTrue(bar.waitForExistence(timeout: 2))
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).press(forDuration: 0.3, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)))
        let next = Date.now.addingTimeInterval(8); while Date.now < next, !(name.exists && name.label == "Severance") { Thread.sleep(forTimeInterval: 0.2) }
        shot(app, "cines-turned-next"); XCTAssertEqual(name.label, "Severance"); XCTAssertTrue(plays(app))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["cines-options"].waitForExistence(timeout: 5)); XCTAssertTrue(title(app, "On your Planned list")); XCTAssertTrue(plays(app)); XCTAssertEqual(video(app).midY, box.midY, accuracy: 1); shot(app, "cines-upright-next")
        // And by the button, with the phone still sideways.
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(app.buttons["cines-turned-back"].waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        // (It fades after three seconds: tapped later than that by a slow Mac, the first tap only brings it back.)
        for _ in 0..<3 {
            if app.buttons["cines-turned-back"].exists { app.buttons["cines-turned-back"].tap() } else { middle.tap() }
            if app.buttons["cines-options"].waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(app.buttons["cines-options"].exists); Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(app.frame.width, app.frame.height)
    }

    /// A Short fills the screen, its buttons fade and a tap brings them back; at its end it starts again.
    func testAShort() throws {
        let app = open()
        XCTAssertTrue(plays(app)); app.swipeUp(); XCTAssertTrue(title(app, "On your Planned list")); app.swipeUp()
        XCTAssertTrue(title(app, "Short · Studio channel")); XCTAssertTrue(plays(app)); shot(app, "cines-short")
        Thread.sleep(forTimeInterval: 4); shot(app, "cines-short-faded"); XCTAssertFalse(app.buttons["cines-options"].isHittable)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).tap(); Thread.sleep(forTimeInterval: 0.9); XCTAssertTrue(app.buttons["cines-options"].isHittable)
        XCUIDevice.shared.orientation = .landscapeLeft; Thread.sleep(forTimeInterval: 1.5); XCTAssertLessThan(app.frame.width, app.frame.height, "a Short stays upright"); XCUIDevice.shared.orientation = .portrait
    }

    /// Its shape while it loads, and a page that says so when there's nothing left.
    func testLoadingAndNothingLeft() throws {
        let app = open(["--ui-cines-slow"])
        XCTAssertTrue(any(app, "cines-loading").waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.6); shot(app, "cines-loading")
        XCTAssertTrue(plays(app, timeout: 25))
        app.buttons["cines-tab-anime"].tap(); XCTAssertTrue(app.staticTexts["That’s everything for now"].waitForExistence(timeout: 14)); Thread.sleep(forTimeInterval: 0.6); shot(app, "cines-nothing-left")
        app.buttons["cines-message-button"].firstMatch.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Start fresh' AND identifier != 'cines-message-button'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3)); shot(app, "cines-start-fresh"); confirm.tap()
        // What you've had comes again, from the first.
        Thread.sleep(forTimeInterval: 1); app.buttons["cines-tab-forYou"].tap()
        XCTAssertTrue(title(app, "Because you loved Severance", timeout: 14)); XCTAssertTrue(plays(app))
    }

    /// Turned and straight back, before the turn is done: the page is there, and playing.
    func testTurnedAndStraightBack() throws {
        let app = open()
        XCTAssertTrue(plays(app)); Thread.sleep(forTimeInterval: 1)
        for _ in 0..<2 {
            XCUIDevice.shared.orientation = .landscapeLeft; XCUIDevice.shared.orientation = .portrait
            XCTAssertTrue(app.buttons["cines-options"].waitForExistence(timeout: 6)); Thread.sleep(forTimeInterval: 1.5)
            XCTAssertLessThan(app.frame.width, app.frame.height); XCTAssertTrue(app.buttons["cines-options"].isHittable)
            let now = percent(app); Thread.sleep(forTimeInterval: 1.2); XCTAssertNotEqual(percent(app), now, "still playing")
        }
        shot(app, "cines-straight-back")
        // Start fresh while a clip plays: its first clip again.
        app.swipeUp(); XCTAssertTrue(title(app, "On your Planned list")); XCTAssertTrue(plays(app))
        app.buttons["cines-options"].tap(); app.buttons["cines-fresh"].tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == 'Start fresh'")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3)); confirm.tap()
        XCTAssertTrue(title(app, "Because you loved Severance", timeout: 12)); XCTAssertTrue(plays(app))
    }

    /// YouTube's own player, when asked for (it needs the network): it plays, goes to 2× and has sound.
    func testYouTubeItself() throws {
        guard ProcessInfo.processInfo.environment["CINES_LIVE"] != nil else { throw XCTSkip("Only when asked for") }
        let app = open(["--ui-cines-live"])
        let started = plays(app, timeout: 40); Thread.sleep(forTimeInterval: 2); shot(app, "live-1"); XCTAssertTrue(started)
        app.buttons["cines-sound"].firstMatch.tap(); Thread.sleep(forTimeInterval: 2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 3); shot(app, "live-2")
        app.swipeUp(); Thread.sleep(forTimeInterval: 6); shot(app, "live-3")
        XCUIDevice.shared.orientation = .landscapeLeft; Thread.sleep(forTimeInterval: 2.5); shot(app, "live-4")
        XCUIDevice.shared.orientation = .portrait; Thread.sleep(forTimeInterval: 2); shot(app, "live-5")
    }
}
