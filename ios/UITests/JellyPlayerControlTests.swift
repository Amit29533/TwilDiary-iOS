import XCTest

/// The player's controls, used over and over. They need a video: `sample.mp4` served on this Mac's
/// port 8971 (or `JELLY_SAMPLE`), and are skipped without one.
@MainActor final class JellyPlayerControlTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() async throws { continueAfterFailure = false }

    private func open(mpv: Bool = false) async throws {
        let address = ProcessInfo.processInfo.environment["JELLY_SAMPLE"] ?? "http://127.0.0.1:8971/sample.mp4"
        var request = URLRequest(url: try XCTUnwrap(URL(string: address)), timeoutInterval: 4)
        request.httpMethod = "HEAD"
        let answer = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
        try XCTSkipUnless(answer?.statusCode == 200, "No sample video at " + address)
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--jellyspace-perf", address] + (mpv ? ["--jellyspace-perf-mpv"] : [])
        app.launch()
        XCTAssertTrue(app.buttons["jellyspace-settings"].waitForExistence(timeout: 25))
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "The video never played")
    }
    /// Paused, the controls stay up: what's tested then is the control, not a race with the fade.
    private func pause() {
        let pause = app.buttons["Pause"].firstMatch, play = app.buttons["Play"].firstMatch
        // On a busy Mac the controls can fade between finding Pause and touching it: that touch only
        // brings them back, so it's asked again. The checks themselves are never repeated.
        for _ in 0..<4 where !play.exists {
            if !pause.exists { picture.tap(); _ = pause.waitForExistence(timeout: 3) }
            if pause.exists { pause.tap() }
            if play.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(play.exists)
    }
    private func settle(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    private var picture: XCUICoordinate { app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)) }
    private var place: String { app.otherElements["Position"].firstMatch.value as? String ?? "" }

    private func lockAndUnlock(times: Int) {
        let lock = app.buttons["jellyspace-lock-screen"], unlock = app.buttons["jellyspace-unlock"]
        for turn in 1...times {
            XCTAssertTrue(lock.waitForExistence(timeout: 4), "Lock is missing, turn \(turn)")
            lock.tap()
            XCTAssertTrue(unlock.waitForExistence(timeout: 3), "Lock did nothing, turn \(turn)")
            XCTAssertFalse(app.buttons["jellyspace-settings"].exists)
            settle(0.5)
            unlock.tap()
            XCTAssertTrue(lock.waitForExistence(timeout: 3), "Unlock did nothing, turn \(turn)")
            settle(0.5)
        }
    }
    private func openMore(times: Int, holding row: String = "Unlock rotation") {
        let more = app.buttons["jellyspace-settings"], rotation = app.buttons[row].firstMatch
        let before = place
        for turn in 1...times {
            XCTAssertTrue(more.waitForExistence(timeout: 4), "More is missing, turn \(turn)")
            more.tap()
            XCTAssertTrue(rotation.waitForExistence(timeout: 4), "More didn’t open, turn \(turn)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)).tap()
            XCTAssertTrue(rotation.waitForNonExistence(timeout: 4))
        }
        XCTAssertEqual(place, before, "Opening More moved the video")
    }

    func testLockAndUnlockTenTimes() async throws { try await open(); pause(); lockAndUnlock(times: 10) }
    func testLockAndUnlockOnMPV() async throws { try await open(mpv: true); pause(); lockAndUnlock(times: 5) }
    func testMoreOpensTenTimes() async throws { try await open(); pause(); openMore(times: 10) }
    func testMoreOpensOnMPV() async throws { try await open(mpv: true); pause(); openMore(times: 5) }

    /// The phone held upright, once rotation is unlocked: the same controls, laid out again.
    func testControlsWorkUpright() async throws {
        try await open(); pause()
        app.buttons["jellyspace-settings"].tap()
        let turn = app.buttons["Unlock rotation"].firstMatch
        XCTAssertTrue(turn.waitForExistence(timeout: 4)); turn.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCUIDevice.shared.orientation = .portrait
        let upright = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in MainActor.assumeIsolated { app.frame.height > app.frame.width } }, object: nil)
        await fulfillment(of: [upright], timeout: 8)
        settle(1)
        if !app.buttons["jellyspace-lock-screen"].exists { picture.tap() }
        lockAndUnlock(times: 5)
        openMore(times: 5, holding: "Lock rotation")
    }

    func testADoubleTapOnLockStaysLocked() async throws {
        try await open(); pause()
        app.buttons["jellyspace-lock-screen"].doubleTap()
        let unlock = app.buttons["jellyspace-unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 3))
        settle(0.6)
        XCTAssertTrue(unlock.exists)
        XCTAssertFalse(app.buttons["jellyspace-lock-screen"].exists)
    }
    func testAVerticalSwipeOnTheBarKeepsThePlace() async throws {
        try await open(); pause()
        let bar = app.otherElements["Position"].firstMatch, before = place
        XCTAssertTrue(bar.waitForExistence(timeout: 4))
        for _ in 0..<5 {
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
            start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -200)), withVelocity: .fast, thenHoldForDuration: 0.1)
        }
        settle(0.6)
        XCTAssertEqual(place, before)
    }
    /// Scrolled to its end, More stays there. In the first seconds of a video it was rebuilt every
    /// second, and jumped back to the top.
    func testMoreStaysWhereItsScrolled() async throws {
        for launch in 1...4 {
            try await open()
            let more = app.buttons["jellyspace-settings"], rotation = app.buttons["Unlock rotation"].firstMatch
            let last = app.buttons["Advanced options"].firstMatch
            // The video plays on, so the controls may have faded: the touch that finds none brings them back.
            for _ in 0..<4 where !rotation.exists { more.tap(); _ = rotation.waitForExistence(timeout: 2.5) }
            XCTAssertTrue(rotation.exists, "More didn’t open, launch \(launch)")
            settle(0.4)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.398, dy: 0.77))
            for turn in 1...3 {
                start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -215)), withVelocity: .fast, thenHoldForDuration: 0.12)
                settle(1.6)
                XCTAssertTrue(last.exists && last.isHittable, "More jumped back, launch \(launch), turn \(turn)")
            }
        }
    }
    func testDraggingAlongTheBarSeeks() async throws {
        try await open(); pause()
        let bar = app.otherElements["Position"].firstMatch, before = place
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.5)))
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in MainActor.assumeIsolated { place != before } }, object: nil)
        await fulfillment(of: [moved], timeout: 6)
    }
    /// Held past the four seconds the controls stay for, a button is still there to let go of.
    func testAHeldButtonOutlastsTheFade() async throws {
        try await open()
        let lock = app.buttons["jellyspace-lock-screen"]
        // Gone on their own, then asked for: their four seconds start now, not at some earlier touch.
        // XCTest finds faded controls too (they stay built), so the fade is waited out, not looked for.
        // Where the lock is gets worked out first: on a busy Mac, finding it after the tap took longer
        // than those four seconds, and the press began on controls that had already gone.
        settle(6)
        XCTAssertTrue(lock.waitForExistence(timeout: 4))
        let spot = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: lock.frame.midX, dy: lock.frame.midY))
        picture.tap()
        // A tap waits a third of a second in case it's a double one: the controls are up after that.
        settle(0.8)
        spot.press(forDuration: 5)
        XCTAssertTrue(app.buttons["jellyspace-unlock"].waitForExistence(timeout: 3))
    }
}
