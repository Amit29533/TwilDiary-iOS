import XCTest

/// JellySpace against a pretend Jellyfin server (`bash ios/tools/pretend-jellyfin/start.sh`: made-up libraries,
/// watch state in memory), on this Mac's port 8097, with the same server at 8098 and another at 8099.
/// Skipped when none is running.
@MainActor final class JellySpaceTests: XCTestCase {
    private var app: XCUIApplication!
    private static let server = ProcessInfo.processInfo.environment["JELLY_SERVER"] ?? "http://127.0.0.1:8097"
    override func setUpWithError() throws { continueAfterFailure = false }

    // MARK: Getting there

    /// (Waited for in place: a failed check can't stop an async test, which then hangs until its time is up.)
    private final class Answer: @unchecked Sendable { var data: Data? }
    private func ask(_ path: String, of server: String = JellySpaceTests.server) -> Data? {
        guard let url = URL(string: server + "/" + path) else { return nil }
        let answer = Answer(), told = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 6)) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { answer.data = data }
            told.signal()
        }.resume()
        _ = told.wait(timeout: .now() + 8)
        return answer.data
    }
    /// What's been watched, as the server knows it, by name ("Pilot Silo 1x1" for an episode).
    private func marks() throws -> [String: [String: Any]] {
        let data = ask("__state")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: [String: Any]])
    }
    private func id(_ kind: String, _ name: String) throws -> String {
        let asked = "Items?Recursive=true&IncludeItemTypes=\(kind)&Limit=1&api_key=test-key&SearchTerm=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name)
        let data = ask(asked)
        let page = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [String: Any])
        return try XCTUnwrap((page["Items"] as? [[String: Any]])?.first?["Id"] as? String, name)
    }
    private func open(_ extra: [String] = [], look: String = "dark") throws {
        let up = ask("__reset") != nil
        try XCTSkipUnless(up, "No pretend Jellyfin server at " + Self.server)
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "-theme", "native", "-nativeAppearance", look] + extra
        app.launch()
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 30))
        home.tap()
        app.buttons["random-pick-logo"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-settings"].waitForExistence(timeout: 10))
        if app.buttons["jellyspace-connect"].firstMatch.waitForExistence(timeout: 2) { try connect(Self.server, named: "Living Room") }
    }
    private func connect(_ address: String, named name: String) throws {
        connection()
        app.buttons["jellyspace-add-server"].waitAndTap()
        let field = app.textFields["jellyspace-new-address"], key = app.secureTextFields["jellyspace-new-key"]
        field.waitAndTap(); field.typeText(address)
        key.waitAndTap(); key.typeText("test-key")
        app.buttons["jellyspace-new-save"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-server-" + name].waitForExistence(timeout: 10))
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
        capture("Connection")
        back(); back()
        XCTAssertTrue(app.buttons["jellyspace-settings"].waitForExistence(timeout: 10))
    }
    private func connection() {
        app.buttons["jellyspace-settings"].waitAndTap()
        app.buttons["jellyspace-settings-connection"].waitAndTap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 5))
    }
    private func back() { app.navigationBars.buttons.element(boundBy: 0).tap(); rest(0.7) }
    private func tab(_ name: String) { app.tabBars.buttons[name].waitAndTap(); rest(0.6) }
    /// The player's ✕. (A tap as the controls fade only brings them back, so it's asked again.)
    private func close(backTo page: XCUIElement) {
        let cross = app.buttons["jellyspace-close"]
        for _ in 0..<5 {
            if !cross.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)).tap(); _ = cross.waitForExistence(timeout: 2) }
            if cross.exists { cross.tap() }
            if page.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(page.exists, "Closed, the page it was opened from is back"); rest(1)
    }
    /// Where the video is ("1:02"), in seconds.
    private func seconds(_ bar: XCUIElement) -> Int {
        ((bar.value as? String) ?? "").split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }
    private func rest(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "JS " + name; shot.lifetime = .keepAlways; add(shot)
    }
    /// A film's or show's poster or row, an episode's row, or a wide card.
    private func item(_ id: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier IN %@", ["jellyspace-title-" + id, "jellyspace-item-" + id])).firstMatch
    }
    /// Search's field, one tap to bring the keyboard up, then the words.
    private func search(_ words: String) {
        tab("Search")
        let field = app.textFields["Search Jellyfin"].firstMatch
        field.waitAndTap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12), "One tap brings the keyboard up")
        field.typeText(words); rest(1.5)
    }
    private func reveal(_ element: XCUIElement, most: Int = 12) {
        for _ in 0..<most { if element.exists && element.isHittable && element.frame.maxY < app.frame.height - 90 { return }; app.swipeUp(velocity: .slow) }
    }

    // MARK: Every page

    func testTheTabsAndTheirPages() throws {
        try open()
        rest(4); capture("Home 1")
        XCTAssertTrue(app.tabBars.buttons["My List"].exists); XCTAssertTrue(app.tabBars.buttons["Diary"].exists)
        XCTAssertFalse(app.tabBars.buttons["Glance"].exists, "The diary's tabs are away while JellySpace is open")
        for page in 2...6 { app.swipeUp(velocity: .slow); rest(1.2); capture("Home \(page)") }
        tab("Library"); rest(3); capture("Library")
        app.swipeUp(velocity: .slow); rest(1); capture("Library 2")
        app.swipeDown(velocity: .fast); rest(0.8)
        // Back at the top, every library's tile is there again (the first two once weren't).
        let films = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-library-tile-' AND label BEGINSWITH 'Films'")).firstMatch
        XCTAssertTrue(films.waitForExistence(timeout: 5), "Films, back at the top"); XCTAssertGreaterThan(films.frame.height, 60)
        films.waitAndTap(); rest(2.5); capture("Films")
        app.swipeUp(velocity: .slow); rest(1.2); capture("Films 2")
        let all = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-all-'")).firstMatch
        reveal(all); all.tap(); rest(2.5); capture("Films all")
        let letters = app.descendants(matching: .any)["jellyspace-letters"].firstMatch
        XCTAssertTrue(letters.waitForExistence(timeout: 5), "A–Z")
        letters.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7)).press(forDuration: 0.15, thenDragTo: letters.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        rest(2.5); capture("Films A-Z")
        back(); back()
        tab("My List"); rest(2.5); capture("My List")
        tab("Search"); rest(2); capture("Search")
        app.swipeUp(velocity: .slow); rest(1); capture("Search 2")
        app.swipeDown(velocity: .fast); rest(0.6)
        search("dun"); rest(1); capture("Search typed")
        app.textFields["Search Jellyfin"].firstMatch.typeText("\n"); rest(1.5); capture("Search results")
        tab("Diary")
        XCTAssertTrue(app.tabBars.buttons["Glance"].waitForExistence(timeout: 5), "Diary goes back to the diary's own tabs")
        capture("Back in the diary")
    }

    /// The same pages by day, and with the largest text: pictures to look at, and every tab still there to tap.
    func testLightModeAndLargeText() throws {
        for (name, look, extra) in [("Light", "light", [String]()), ("Large", "dark", ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])] {
            try open(extra, look: look)
            rest(3); capture(name + " Home")
            app.swipeUp(velocity: .slow); rest(1); capture(name + " Home 2")
            for page in ["Library", "My List", "Search"] { tab(page); rest(2.5); capture(name + " " + page) }
            let dune = try id("Movie", "Dune: Part Two")
            search("Dune\n"); capture(name + " Search results")
            reveal(item(dune)); item(dune).tap(); rest(2.5); capture(name + " Film")
            app.swipeUp(velocity: .slow); rest(1); capture(name + " Film 2")
            app.terminate()
        }
    }

    func testAFilmsPage() throws {
        try open()
        let dune = try id("Movie", "Dune: Part Two")
        search("Dune\n")
        item(dune).waitAndTap(); rest(3); capture("Film")
        app.swipeUp(velocity: .slow); rest(1); capture("Film 2")
        app.swipeUp(velocity: .slow); rest(1); capture("Film 3")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); rest(0.8)
        app.buttons["jellyspace-detail-rate"].waitAndTap(); rest(1); capture("Film rate")
        app.buttons["jellyspace-rate-done"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-rate-done"].waitForNonExistence(timeout: 5)); rest(0.5)
        let tracks = app.descendants(matching: .any)["jellyspace-detail-tracks"].firstMatch
        if tracks.exists { tracks.tap(); rest(1); capture("Film tracks"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap(); rest(0.6) }
        app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch.waitAndTap(); rest(0.8); capture("Film more")
        XCTAssertTrue(app.buttons["Download"].exists)
    }

    func testAShowsPage() throws {
        try open()
        let show = try id("Series", "Severance")
        search("Severance\n")
        item(show).waitAndTap(); rest(3); capture("Show")
        app.swipeUp(velocity: .slow); rest(1); capture("Show 2")
        app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch.waitAndTap(); rest(0.8); capture("Show more")
        XCTAssertTrue(app.buttons["Shuffle episodes"].exists); XCTAssertTrue(app.buttons["jellyspace-download-season"].exists)
    }

    // MARK: Playing

    func testPlayingSavesYourPlaceAndTheMenusOpen() throws {
        try open()
        let film = try id("Movie", "Whiplash")
        search("Whiplash\n")
        item(film).waitAndTap()
        app.buttons["jellyspace-detail-play"].waitAndTap()
        let more = app.buttons["jellyspace-settings"]
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "It never played")
        rest(3)
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3))
        let bar = app.otherElements["Position"].firstMatch
        // More while it plays: the menu opens over the video, which carries on where it is. (A tap as the
        // controls fade only brings them back, so it's asked again.)
        let row = app.buttons["Unlock rotation"].firstMatch
        var before = 0
        for _ in 0..<4 where !row.exists {
            if !more.exists || !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }
            before = seconds(bar)
            if more.exists { more.tap() }
            if row.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(row.exists, "More opens"); rest(1.5)
        XCTAssertTrue(row.exists, "The menu closed by itself"); capture("Player more")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.3)).tap(); rest(0.8)
        if !bar.exists { picture.tap(); rest(0.6) }
        XCTAssertGreaterThanOrEqual(seconds(bar), before, "Opening More started the video again")
        // Paused, the controls stay up.
        let pause = app.buttons["Pause"].firstMatch, play = app.buttons["Play"].firstMatch
        for _ in 0..<4 where !play.exists {
            if !pause.exists { picture.tap(); _ = pause.waitForExistence(timeout: 3) }
            if pause.exists { pause.tap() }
            if play.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(play.exists, "Pause"); capture("Player")
        XCTAssertTrue(app.staticTexts["jellyspace-ends"].firstMatch.exists, "When it ends")
        if !bar.exists { picture.tap(); rest(0.6) }
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        rest(2); capture("Player seek")
        // Away and back: your place is kept as you leave, and the player is where it was.
        func saved() throws -> Double { (try marks()["Whiplash"]?["PlaybackPositionTicks"] as? Double ?? 0) / 10_000_000 }
        XCUIDevice.shared.press(.home); rest(3)
        XCTAssertEqual(try saved(), 60, accuracy: 12, "Your place is kept as you leave the app")
        app.activate(); rest(2)
        if !bar.exists { picture.tap(); rest(0.6) }
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "The player is still open")
        XCTAssertEqual(Double(seconds(bar)), 60, accuracy: 12, "Coming back kept your place")
        close(backTo: app.buttons["jellyspace-detail-play"]); rest(2)
        XCTAssertEqual(try saved(), 60, accuracy: 12, "Your place is on the server")
        capture("Film after")
    }

    /// Two languages at once, the streaming quality, and the film's own "How was it?" in its credits.
    func testThePlayersOwnMenusAndTheRatingAtTheEnd() throws {
        try open()
        let film = try id("Movie", "Whiplash")
        search("Whiplash\n")
        item(film).waitAndTap()
        app.buttons["jellyspace-detail-play"].waitAndTap()
        let pause = app.buttons["Pause"].firstMatch, play = app.buttons["Play"].firstMatch
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)), away = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        let bar = app.otherElements["Position"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 25), "It never played"); rest(3)
        // Paused, the controls stay up.
        for _ in 0..<4 where !play.exists {
            if !pause.exists { picture.tap(); _ = pause.waitForExistence(timeout: 3) }
            if pause.exists { pause.tap() }
            if play.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(play.exists, "Pause")
        let tracks = app.buttons["jellyspace-tracks"]
        tracks.waitAndTap(); rest(1); capture("Player tracks")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'English' AND NOT label CONTAINS 'AAC' AND NOT label CONTAINS 'Stereo'")).firstMatch.waitAndTap(); rest(1.5)
        tracks.waitAndTap(); rest(0.6)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Second subtitles'")).firstMatch.waitAndTap(); rest(0.8); capture("Player second subtitles")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Spanish'")).firstMatch.waitAndTap(); rest(1.5)
        if !bar.exists { picture.tap(); rest(0.6) }
        play.waitAndTap(); rest(5)
        let second = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Guardé la carta'")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 8), "The second language's line"); capture("Player two languages")
        // Quality, under More.
        let more = app.buttons["jellyspace-settings"], quality = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quality'")).firstMatch
        for _ in 0..<4 where !quality.exists {
            if !more.exists || !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }
            if more.exists { more.tap() }
            if quality.waitForExistence(timeout: 3) { break }
        }
        quality.waitAndTap(); rest(0.8); capture("Player quality")
        for _ in 0..<2 { away.tap(); rest(0.8) }
        // The credits: how was it?
        if !bar.exists || !bar.isHittable { picture.tap(); _ = bar.waitForExistence(timeout: 3) }
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)))
        let card = app.descendants(matching: .any)["jellyspace-end-rate"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 25), "How was it?"); rest(0.8); capture("Player end card")
        let stars = app.descendants(matching: .any)["jellyspace-rate-stars"].firstMatch
        stars.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        // The sample diary saves nothing, and the card says so (saving is testStarsAreKeptInTheDiary).
        XCTAssertTrue(app.staticTexts["Couldn’t add it to your diary."].waitForExistence(timeout: 6), "What came of it")
        XCTAssertEqual(stars.value as? String, "8"); capture("Player end card rated")
        app.buttons["jellyspace-end-rate-close"].waitAndTap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 4))
    }

    /// A video chosen in a menu opens once the menu has gone, and closing it goes back to the page. (iOS
    /// opens nothing over a menu that's still closing.)
    func testMenusThatPlay() throws {
        try open()
        let film = try id("Movie", "Past Lives"), show = try id("Series", "Severance")
        tab("My List")
        XCTAssertTrue(item(film).waitForExistence(timeout: 10)); item(film).press(forDuration: 1.2)
        app.buttons["Play"].firstMatch.waitAndTap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "Play in a poster’s menu"); rest(1.5)
        close(backTo: app.tabBars.buttons["My List"]); capture("My List after playing")
        XCTAssertTrue(app.tabBars.buttons["My List"].isSelected)
        search("Severance\n")
        item(show).waitAndTap(); rest(2)
        let more = app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch
        more.waitAndTap(); app.buttons["Shuffle episodes"].waitAndTap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "Shuffle episodes"); rest(1.5)
        close(backTo: more)
    }

    // MARK: Servers, downloads

    /// The first time: Connect Jellyfin offers the servers on the Wi-Fi (here, on this computer), and the
    /// one picked is connected with only its key typed.
    func testServersOnTheWiFiAreFound() throws {
        let second = ask("__reset", of: "http://127.0.0.1:8099") != nil
        try XCTSkipUnless(second, "The second server isn’t running")
        let port = try XCTUnwrap(URL(string: Self.server)?.port)
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data", "-theme", "native", "-nativeAppearance", "dark", "--ui-jelly-ports=\(port),9,8099"]
        app.launch()
        app.tabBars.buttons["Home"].waitAndTap(timeout: 30)
        app.buttons["random-pick-logo"].waitAndTap()
        app.buttons["jellyspace-connect"].firstMatch.waitAndTap()
        let home = app.buttons["jellyspace-found-Living Room"], cabin = app.buttons["jellyspace-found-Cabin"]
        XCTAssertTrue(home.waitForExistence(timeout: 10)); XCTAssertTrue(cabin.waitForExistence(timeout: 5)); rest(0.6)
        capture("Servers found")
        home.tap()
        XCTAssertEqual(app.textFields["jellyspace-new-address"].value as? String, "http://127.0.0.1:\(port)")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12), "The key is next"); capture("Server picked")
        app.secureTextFields["jellyspace-new-key"].typeText("test-key")
        app.buttons["jellyspace-new-save"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-connect"].firstMatch.waitForNonExistence(timeout: 10), "Home fills in once it’s connected")
        rest(3); capture("Home once connected")
        // Adding another: the one you have says so.
        connection()
        app.buttons["jellyspace-add-server"].waitAndTap()
        XCTAssertTrue(home.waitForExistence(timeout: 10)); XCTAssertFalse(home.isEnabled, "Added already")
        XCTAssertTrue(cabin.isEnabled); capture("Servers found again")
    }
    /// Nothing there (or not allowed to look): it says so, and looks again when asked.
    func testNoServersOnTheWiFi() throws {
        try open()
        connection()
        app.buttons["jellyspace-add-server"].waitAndTap()
        XCTAssertTrue(app.staticTexts["No servers found on your Wi-Fi"].waitForExistence(timeout: 8)); capture("No servers found")
        app.buttons["jellyspace-look-again"].waitAndTap()
        XCTAssertTrue(app.staticTexts["No servers found on your Wi-Fi"].waitForExistence(timeout: 8))
    }

    func testServersSwitchAndTheAwayAddressIsCheckedFirst() throws {
        try open()
        let second = ask("__reset", of: "http://127.0.0.1:8099") != nil
        try XCTSkipUnless(second, "The second server isn’t running")
        connection()
        let away = app.textFields["jellyspace-away-address"]
        reveal(away)
        away.tap(); away.typeText("http://127.0.0.1:8099"); app.buttons["jellyspace-away-save"].waitAndTap()
        XCTAssertTrue(app.staticTexts["That’s a different Jellyfin server."].waitForExistence(timeout: 8))
        away.tap(); away.press(forDuration: 1.1); app.menuItems["Select All"].firstMatch.waitAndTap(); away.typeText("http://127.0.0.1:8098\n") // Return saves too
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved.'")).firstMatch.waitForExistence(timeout: 8))
        capture("Connection away")
        if !app.buttons["jellyspace-server-Cabin"].exists {
            app.swipeDown(velocity: .fast); back(); back()
            try connect("http://127.0.0.1:8099", named: "Cabin")
            connection()
        }
        app.buttons["jellyspace-server-Living Room"].waitAndTap(); rest(2)
        XCTAssertTrue(app.buttons["jellyspace-server-Living Room"].isSelected)
        capture("Connection two servers")
    }

    func testADownloadPlaysFromThePhone() throws {
        try open()
        let film = try id("Movie", "Gravity")
        search("Gravity\n")
        item(film).press(forDuration: 1.2); rest(0.8); capture("Film held")
        if app.buttons["Remove download"].exists { app.buttons["Remove download"].tap(); rest(1); item(film).press(forDuration: 1.2) }
        app.buttons["Download"].waitAndTap(); rest(1)
        tab("My List")
        app.descendants(matching: .any)["jellyspace-downloads"].firstMatch.waitAndTap(); rest(1); capture("Downloads")
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 40), "It never finished"); capture("Downloads done")
        play.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "It never played")
        rest(3); capture("Player from phone")
        let data = ask("__log")
        let log = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(data)) as? [[String]])
        let streams = log.filter { $0[1] == "Videos/\(film)/stream" }
        XCTAssertFalse(streams.isEmpty)
        XCTAssertTrue(streams.allSatisfy { $0[4] == "header" }, "Downloaded with the key in a header, then played with no stream from the server")
    }
}
