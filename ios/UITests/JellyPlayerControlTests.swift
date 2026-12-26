import XCTest

/// The player's controls, used over and over. They need a video: `sample.mp4` served on this Mac's
/// port 8971 (or `JELLY_SAMPLE`), and are skipped without one.
@MainActor final class JellyPlayerControlTests: XCTestCase {
    private var app: XCUIApplication!
    override func setUp() async throws { continueAfterFailure = false }

    private func open(mpv: Bool = false, _ more: [String] = []) async throws {
        let address = ProcessInfo.processInfo.environment["JELLY_SAMPLE"] ?? "http://127.0.0.1:8971/sample.mp4"
        var request = URLRequest(url: try XCTUnwrap(URL(string: address)), timeoutInterval: 4)
        request.httpMethod = "HEAD"
        let answer = try? await URLSession.shared.data(for: request).1 as? HTTPURLResponse
        try XCTSkipUnless(answer?.statusCode == 200, "No sample video at " + address)
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--jellyspace-perf", address] + (mpv ? ["--jellyspace-perf-mpv"] : []) + more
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
    private func openMore(times: Int) {
        let more = app.buttons["jellyspace-settings"], first = app.moreRow("Size")
        let before = place
        for turn in 1...times {
            XCTAssertTrue(more.waitForExistence(timeout: 4), "More is missing, turn \(turn)")
            more.tap()
            XCTAssertTrue(first.waitForExistence(timeout: 4), "More didn’t open, turn \(turn)")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)).tap()
            XCTAssertTrue(first.waitForNonExistence(timeout: 4))
        }
        XCTAssertEqual(place, before, "Opening More moved the video")
    }

    func testLockAndUnlockTenTimes() async throws { try await open(); pause(); lockAndUnlock(times: 10) }
    func testLockAndUnlockOnMPV() async throws { try await open(mpv: true); pause(); lockAndUnlock(times: 5) }
    func testMoreOpensTenTimes() async throws { try await open(); pause(); openMore(times: 10) }
    func testMoreOpensOnMPV() async throws { try await open(mpv: true); pause(); openMore(times: 5) }

    /// Every setting works one way: what it's set to in its row, and a tap opens its choices, On and Off too.
    func testEverySettingInMoreOpensItsChoices() async throws {
        try await open(); pause()
        let more = app.buttons["jellyspace-settings"]
        func shot(_ name: String) { let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture) }
        for name in ["Ambient glow", "Night mode", "Playback info"] {
            for (choice, before) in [("On", "Off"), ("Off", "On")] {
                more.waitAndTap()
                let row = app.reachMoreRow(name)
                XCTAssertEqual(row.label, name + " (" + before + ")")
                if choice == "On" { shot("More " + name) }
                row.tap()
                XCTAssertTrue(app.buttons["On"].firstMatch.waitForExistence(timeout: 3), name); XCTAssertTrue(app.buttons["Off"].firstMatch.exists, name)
                if choice == "On" { settle(0.5); shot("More " + name + " choices") }
                app.buttons[choice].firstMatch.tap(); settle(0.8)
            }
        }
        more.waitAndTap()
        for name in ["Size (Fit)", "Upscaling (", "Dialogue boost (Off)", "Volume boost (Off)", "Decoder (", "Sleep timer (Off)", "Rotation lock (On)"] {
            XCTAssertTrue(app.reachMoreRow(name.components(separatedBy: " (")[0]).label.hasPrefix(name), name)
        }
        XCTAssertFalse(app.buttons["Unlock rotation"].exists)
    }

    /// The phone held upright, once rotation is unlocked: the same controls, laid out again.
    func testControlsWorkUpright() async throws {
        try await open(); pause()
        app.buttons["jellyspace-settings"].tap()
        XCTAssertTrue(app.moreRow("Size").waitForExistence(timeout: 4)); app.choose("Off", for: "Rotation lock")
        XCUIDevice.shared.orientation = .landscapeLeft
        XCUIDevice.shared.orientation = .portrait
        let upright = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in MainActor.assumeIsolated { app.frame.height > app.frame.width } }, object: nil)
        await fulfillment(of: [upright], timeout: 8)
        settle(1)
        if !app.buttons["jellyspace-lock-screen"].exists { picture.tap() }
        lockAndUnlock(times: 5)
        openMore(times: 5)
    }

    /// What's changing the picture, in small signs under the title. (They sat on it, sideways.)
    func testTheSignsHangUnderTheTitle() async throws {
        try await open(mpv: true, ["-jellyspace.mpvSmoothRate", "60", "-jellyspace.mpvSuperResolution", "fsr"])
        pause()
        let signs = app.descendants(matching: .any)["jellyspace-signs"].firstMatch, title = app.staticTexts["Performance run"].firstMatch
        XCTAssertTrue(signs.waitForExistence(timeout: 8)); XCTAssertTrue(title.exists)
        XCTAssertGreaterThanOrEqual(signs.frame.minY, title.frame.maxY, "\(signs.frame) under \(title.frame)"); XCTAssertEqual(signs.frame.minX, title.frame.minX, accuracy: 2)
        XCTAssertGreaterThan(signs.frame.width, 60); XCTAssertLessThan(signs.frame.maxY, title.frame.maxY + 40)
    }
    /// Away and back on mpv: the video still plays and its picture is there (it can go black while the sound goes on).
    func testComingBackKeepsThePictureOnMPV() async throws {
        try await open(mpv: true)
        XCTAssertGreaterThan(colours(), 40, "The sample's picture")
        for turn in 1...2 {
            XCUIDevice.shared.press(.home); settle(3)
            app.activate(); settle(3)
            XCTAssertGreaterThan(colours(), 40, "Black after coming back, turn \(turn)")
        }
    }
    /// Back from Picture in Picture's window by its own button, the picture is there and moves on. (iPhone simulators
    /// have no Picture in Picture; an iPad's has, set to full-screen apps.)
    func testBackFromThePictureInPictureWindowOnMPV() async throws {
        for turn in 1...3 {
            try await open(mpv: true); settle(2)
            let button = app.buttons["jellyspace-pip"]
            if !button.exists { picture.tap(); settle(0.7) }
            try XCTSkipUnless(button.exists, "No Picture in Picture here"); button.tap(); settle(2.5)
            XCUIDevice.shared.press(.home); settle(2.5)
            let board = XCUIApplication(bundleIdentifier: "com.apple.springboard"), restore = board.buttons["Restore fullscreen"].firstMatch
            // Its buttons are there once the window (at the top right) is tapped.
            if !restore.exists { board.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: board.frame.width - 192, dy: 126)).tap() }
            try XCTSkipUnless(restore.waitForExistence(timeout: 4), "No window: the iPad isn't set to full-screen apps")
            restore.tap(); settle(3)
            XCTAssertGreaterThan(colours(), 40, "Black after the window, turn \(turn)"); XCTAssertFalse(app.staticTexts["The video stopped: The stream ended early."].exists)
        }
    }
    /// How different the picture's middle is from one flat colour, 0 to 255.
    private func colours() -> Int {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return 0 }
        let side = 40
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        let area = CGRect(x: image.width / 4, y: image.height / 4, width: image.width / 2, height: image.height / 2)
        guard let middle = image.cropping(to: area) else { return 0 }
        context.draw(middle, in: CGRect(x: 0, y: 0, width: side, height: side))
        let red = stride(from: 0, to: pixels.count, by: 4).map { Int(pixels[$0]) }.sorted(), blue = stride(from: 2, to: pixels.count, by: 4).map { Int(pixels[$0]) }.sorted()
        // (Without the brightest and darkest, which the controls' own signs could be.)
        func spread(_ values: [Int]) -> Int { values[values.count * 85 / 100] - values[values.count * 15 / 100] }
        return max(spread(red), spread(blue))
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
            let more = app.buttons["jellyspace-settings"], first = app.moreRow("Size")
            let last = app.buttons["Advanced options"].firstMatch
            // The video plays on, so the controls may have faded: the touch that finds none brings them back.
            for _ in 0..<4 where !first.exists { more.tap(); _ = first.waitForExistence(timeout: 2.5) }
            XCTAssertTrue(first.exists, "More didn’t open, launch \(launch)")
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
