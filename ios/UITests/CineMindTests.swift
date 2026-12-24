import XCTest

/// CineMind's chat and its icon, on the screen, with a ready answer in place of an AI service.
@MainActor final class CineMindTests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }
    private func launch(_ tab: String = "home", _ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "--ui-keep-launch-tab", "-theme", "native", "-launchTab", tab, "--ui-cinemind-reply"] + more
        app.launch()
        return app
    }
    private func openChat(_ more: [String] = []) throws -> XCUIApplication {
        let app = launch("home", more)
        let title = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'progress-title-'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15)); title.tap()
        let menu = app.buttons["title-more"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10)); menu.tap()
        let ask = app.buttons["title-cinemind"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5)); ask.tap()
        XCTAssertTrue(app.buttons["cinemind-suggestion"].firstMatch.waitForExistence(timeout: 6))
        return app
    }
    private func any(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    /// A question from the welcome to its answer: the sharing step, the thinking, the words, the titles
    /// and what to ask next.
    func testAQuestionAndItsAnswer() throws {
        let app = try openChat()
        XCTAssertTrue(any(app, "cinemind-welcome").exists); XCTAssertEqual(app.buttons.matching(identifier: "cinemind-suggestion").count, 3)
        Thread.sleep(forTimeInterval: 1); shot(app, "chat-half")
        app.swipeUp(); Thread.sleep(forTimeInterval: 1); shot(app, "chat-full")

        // The first question asks before anything is sent; Cancel gives it back.
        app.buttons["Recommend similar titles"].tap()
        XCTAssertTrue(app.buttons["cinemind-share-send"].waitForExistence(timeout: 3)); XCTAssertTrue(any(app, "cinemind-share-fallback").exists)
        Thread.sleep(forTimeInterval: 0.6); shot(app, "chat-share")
        app.buttons["cinemind-share-cancel"].tap()
        XCTAssertTrue(app.buttons["cinemind-send"].waitForExistence(timeout: 3)); XCTAssertEqual(any(app, "cinemind-field").value as? String, "Recommend similar titles")
        app.buttons["cinemind-send"].tap()
        XCTAssertTrue(app.buttons["cinemind-share-send"].waitForExistence(timeout: 3)); app.buttons["cinemind-share-send"].tap()

        XCTAssertTrue(app.buttons["cinemind-stop"].waitForExistence(timeout: 2)); XCTAssertTrue(any(app, "cinemind-status").label.hasPrefix("Thinking about"))
        shot(app, "chat-thinking")
        XCTAssertTrue(app.buttons["Copy answer"].waitForExistence(timeout: 8)); XCTAssertTrue(app.buttons["cinemind-next"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["A Quiet Orbit"].exists || app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'A Quiet Orbit'")).firstMatch.exists)
        Thread.sleep(forTimeInterval: 1.5); shot(app, "chat-answer")
        XCTAssertTrue(app.buttons["cinemind-send"].exists); XCTAssertEqual(app.buttons.matching(identifier: "cinemind-next").count, 3)

        // Asked once: the next question goes straight off.
        app.buttons.matching(identifier: "cinemind-next").element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["cinemind-stop"].waitForExistence(timeout: 2)); XCTAssertFalse(app.buttons["cinemind-share-send"].exists)
        XCTAssertTrue(app.buttons["cinemind-next"].firstMatch.waitForExistence(timeout: 8))
        app.buttons["cinemind-new"].tap()
        XCTAssertTrue(app.buttons["cinemind-suggestion"].firstMatch.waitForExistence(timeout: 4))
    }

    /// Stop keeps the question and offers it again.
    func testStopKeepsTheQuestion() throws {
        let app = try openChat(["--ui-cinemind-slow"])
        app.buttons["Who is the main cast?"].tap()
        XCTAssertTrue(app.buttons["cinemind-share-send"].waitForExistence(timeout: 3)); app.buttons["cinemind-share-send"].tap()
        XCTAssertTrue(app.buttons["cinemind-stop"].waitForExistence(timeout: 2)); app.buttons["cinemind-stop"].tap()
        XCTAssertTrue(app.staticTexts["Stopped."].waitForExistence(timeout: 3)); shot(app, "chat-stopped")
        app.buttons["cinemind-try-again"].tap()
        XCTAssertTrue(app.buttons["cinemind-stop"].waitForExistence(timeout: 3)); XCTAssertFalse(app.staticTexts["Stopped."].exists)
        XCTAssertTrue(app.buttons["Copy answer"].waitForExistence(timeout: 25))
    }
    /// An answer that can't come says why, and can be asked for again.
    func testAProblemSaysWhy() throws {
        let app = try openChat()
        let about = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'What is this'")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 4)); about.tap()
        XCTAssertTrue(app.buttons["cinemind-share-send"].waitForExistence(timeout: 3)); app.buttons["cinemind-share-send"].tap()
        XCTAssertTrue(app.staticTexts["You’re offline."].waitForExistence(timeout: 6)); XCTAssertTrue(app.buttons["cinemind-try-again"].exists)
        shot(app, "chat-problem")
    }

    func testSpoilerSafeSaysUpToWhere() throws {
        let app = try openChat()
        let safe = app.buttons["cinemind-spoiler-safe"]
        XCTAssertTrue(safe.exists); XCTAssertTrue((safe.value as? String ?? "").hasPrefix("On, up to")); safe.tap()
        XCTAssertEqual(safe.value as? String, "Off"); shot(app, "chat-spoilers")
    }

    /// The keyboard up at half height: the welcome makes room, the picture stays whole.
    func testTyping() throws {
        let app = try openChat()
        any(app, "cinemind-field").tap(); Thread.sleep(forTimeInterval: 1.2); shot(app, "chat-typing")
        XCTAssertTrue(app.buttons["cinemind-hide-keyboard"].exists); app.typeText("Is it sad?")
        XCTAssertTrue(app.buttons["cinemind-send"].isEnabled); app.buttons["cinemind-hide-keyboard"].tap()
        XCTAssertTrue(any(app, "cinemind-welcome").waitForExistence(timeout: 4))
    }
    func testTheChatInLightAndLargeText() throws {
        let app = try openChat(["-nativeAppearance", "light", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        Thread.sleep(forTimeInterval: 1); shot(app, "chat-light-large")
        app.buttons.matching(identifier: "cinemind-suggestion").element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["cinemind-share-send"].waitForExistence(timeout: 3)); Thread.sleep(forTimeInterval: 0.6); shot(app, "chat-light-share")
        XCTAssertTrue(app.buttons["cinemind-share-send"].isHittable)
    }

    /// Each icon in Design Lab, chosen, shows in Explore and is still chosen the next time.
    func testTheIconIsChosenInDesignLab() throws {
        let app = launch("more")
        let lab = app.buttons["settings-design-lab"]
        for _ in 0..<6 where !(lab.exists && lab.isHittable) { app.swipeUp() }
        XCTAssertTrue(lab.waitForExistence(timeout: 5)); lab.tap()
        let spark = app.buttons["design-lab-cinemind-spark"]
        for _ in 0..<4 where !(spark.exists && spark.isHittable) { app.swipeUp() }
        XCTAssertTrue(spark.waitForExistence(timeout: 5)); spark.tap()
        XCTAssertTrue(spark.isSelected)
        Thread.sleep(forTimeInterval: 0.6); shot(app, "lab-icons")
        for name in ["original", "play", "lens"] {
            app.buttons["design-lab-cinemind-" + name].tap()
            XCTAssertTrue(app.buttons["design-lab-cinemind-" + name].isSelected); XCTAssertFalse(spark.isSelected)
        }
        shot(app, "lab-icons-lens")
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-design-data", "--ui-keep-launch-tab", "-theme", "native", "-launchTab", "home", "--ui-cinemind-reply"]; app.launch()
        let explore = app.buttons["explore-shortcut"]
        XCTAssertTrue(explore.waitForExistence(timeout: 15)); explore.tap(); Thread.sleep(forTimeInterval: 2)
        let heading = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Ask CineMind'")).firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); shot(app, "explore-lens")
    }
}
