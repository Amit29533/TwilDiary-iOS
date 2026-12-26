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
        let asked = "Items?Recursive=true&IncludeItemTypes=\(kind)&Limit=1&ApiKey=test-key&SearchTerm=" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name)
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
        let home = app.appTabBars.buttons["Home"]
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
    private func tab(_ name: String) { app.appTabBars.buttons[name].waitAndTap(); rest(0.6) }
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
        XCTAssertTrue(app.appTabBars.buttons["My List"].exists); XCTAssertTrue(app.appTabBars.buttons["Diary"].exists)
        XCTAssertFalse(app.appTabBars.buttons["Glance"].exists, "The diary's tabs are away while JellySpace is open")
        for page in 2...6 { app.swipeUp(velocity: .slow); rest(1.2); capture("Home \(page)") }
        tab("Library"); rest(3); capture("Library")
        app.swipeUp(velocity: .slow); rest(1); capture("Library 2")
        app.swipeDown(velocity: .fast); rest(0.8)
        // Back at the top, every library's tile is there again (the first two once weren't).
        let films = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-library-tile-' AND label BEGINSWITH 'Films'")).firstMatch
        XCTAssertTrue(films.waitForExistence(timeout: 5), "Films, back at the top"); XCTAssertGreaterThan(films.frame.height, 60)
        films.waitAndTap(); rest(2.5); capture("Films")
        app.swipeUp(velocity: .slow); rest(1.2); capture("Films 2")
        XCTAssertTrue(app.descendants(matching: .any)["jellyspace-more-All Films"].firstMatch.exists, "All of it, a row like the others")
        let all = app.descendants(matching: .any)["jellyspace-more-Recently added"].firstMatch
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
        XCTAssertTrue(app.appTabBars.buttons["Glance"].waitForExistence(timeout: 5), "Diary goes back to the diary's own tabs")
        capture("Back in the diary")
    }

    /// A library behind its chip starts with "All Shows", a row like the others, whose arrow opens all of them (owner, 25 Dec 2026).
    func testALibraryStartsWithAllOfIt() throws {
        try open(); rest(3)
        // The pages' names, as the diary's: the chosen one lit, each easy to hit; a library's, held, can be hidden.
        let first = app.buttons["jellyspace-for-you"], shows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-library-' AND label == 'Shows'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10)); XCTAssertTrue(first.isSelected); XCTAssertFalse(shows.isSelected); capture("Home names")
        for name in [first, shows] { XCTAssertGreaterThanOrEqual(name.frame.height, 44); XCTAssertGreaterThanOrEqual(name.frame.width, 44) }
        shows.press(forDuration: 1); XCTAssertTrue(app.buttons["Hide library"].waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap(); XCTAssertTrue(app.buttons["Hide library"].waitForNonExistence(timeout: 3)); rest(0.6)
        shows.waitAndTap(); XCTAssertTrue(shows.isSelected); XCTAssertFalse(first.isSelected)
        let all = app.descendants(matching: .any)["jellyspace-more-All Shows"].firstMatch, top = app.staticTexts["Top picks in Shows"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10)); XCTAssertEqual(all.label, "View all Shows")
        XCTAssertTrue(app.staticTexts["All Shows"].exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-all-'")).firstMatch.exists, "The blue link has gone")
        XCTAssertTrue(top.waitForExistence(timeout: 20)); XCTAssertGreaterThan(top.frame.minY, all.frame.maxY + 150, "Posters between them")
        rest(2); capture("All row"); app.swipeUp(velocity: .slow); rest(1); capture("All row 2"); app.swipeDown(velocity: .fast); rest(0.8)
        all.tap()
        XCTAssertTrue(app.staticTexts["jellyspace-grid-count"].waitForExistence(timeout: 10), "How many there are, on the page it opens"); rest(1.5); capture("All row opened")
        back(); XCTAssertTrue(all.waitForExistence(timeout: 5))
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
        // One line of facts, then Play with what's beside it on one row, and the file's picture and sound under it.
        let facts = app.descendants(matching: .any)["jellyspace-detail-facts"].firstMatch, play = app.buttons["jellyspace-detail-play"], list = app.buttons["jellyspace-detail-my-list"]
        XCTAssertTrue(facts.waitForExistence(timeout: 5)); XCTAssertTrue(facts.label.hasPrefix("2024 · "), facts.label); XCTAssertTrue(facts.label.contains("Science Fiction"), facts.label)
        XCTAssertEqual(play.frame.midY, list.frame.midY, accuracy: 1); XCTAssertGreaterThan(play.frame.width, 200); XCTAssertLessThan(play.frame.maxX, list.frame.minX)
        let trailer = app.buttons["jellyspace-detail-trailer"]
        if trailer.exists { XCTAssertEqual(trailer.frame.midY, play.frame.midY, accuracy: 1); XCTAssertGreaterThanOrEqual(trailer.frame.width, 44) }
        let sound = app.descendants(matching: .any)["jellyspace-detail-tracks"].firstMatch
        XCTAssertTrue((sound.value as? String ?? "").hasPrefix("720p · "), "\(sound.value ?? "")"); XCTAssertLessThan(sound.frame.minY - play.frame.maxY, 24)
        app.swipeUp(velocity: .slow); rest(1); capture("Film 2")
        app.swipeUp(velocity: .slow); rest(1); capture("Film 3")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); rest(0.8)
        app.buttons["jellyspace-detail-rate"].waitAndTap(); rest(1); capture("Film rate")
        app.buttons["jellyspace-rate-done"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-rate-done"].waitForNonExistence(timeout: 5)); rest(0.5)
        let tracks = app.descendants(matching: .any)["jellyspace-detail-tracks"].firstMatch
        if tracks.exists { tracks.tap(); rest(1); capture("Film tracks"); app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap(); rest(0.6) }
        app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch.waitAndTap(); rest(0.8); capture("Film more")
        XCTAssertTrue(app.buttons["Share"].exists)
    }

    func testAShowsPage() throws {
        try open()
        let show = try id("Series", "Severance")
        search("Severance\n")
        item(show).waitAndTap(); rest(3); capture("Show")
        app.swipeUp(velocity: .slow); rest(1); capture("Show 2")
        app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch.waitAndTap(); rest(0.8); capture("Show more")
        XCTAssertTrue(app.buttons["Shuffle episodes"].exists); XCTAssertTrue(app.buttons["Share"].exists)
    }

    /// In Continue Watching the picture plays, and the name under it opens the show's or film's page (owner, 25 Dec 2026).
    func testContinueWatchingPlaysOrOpensThePage() throws {
        try open(); rest(3)
        let show = app.buttons["Open Silo"].firstMatch
        reveal(show); XCTAssertTrue(show.waitForExistence(timeout: 10)); capture("Continue watching")
        let picture = app.buttons[show.identifier.replacingOccurrences(of: "jellyspace-wide-page-", with: "jellyspace-wide-")]
        XCTAssertTrue(picture.label.hasPrefix("Play "), picture.label); XCTAssertGreaterThanOrEqual(show.frame.minY, picture.frame.maxY - 1); XCTAssertGreaterThanOrEqual(show.frame.height, 44)
        show.tap()
        XCTAssertTrue(app.buttons["jellyspace-detail-play"].waitForExistence(timeout: 10), "The show's page"); XCTAssertFalse(app.buttons["jellyspace-close"].exists, "Nothing plays"); rest(1.5); capture("Opened from its name")
        back(); XCTAssertTrue(picture.waitForExistence(timeout: 5))
        picture.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "It plays"); rest(1)
        close(backTo: picture)
        // Held, either part has the menu.
        show.press(forDuration: 1.2); XCTAssertTrue(app.buttons["Remove from Continue Watching"].waitForExistence(timeout: 4)); capture("Continue watching held")
    }

    /// My List takes titles you add: + beside Play on a title's page, or a held poster (owner, 25 Dec 2026).
    func testATitleYouAddIsInMyList() throws {
        try open()
        let film = try id("Movie", "Past Lives"), row = app.descendants(matching: .any)["jellyspace-more-Added by you"].firstMatch
        search("Past Lives\n"); item(film).waitAndTap()
        let add = app.buttons["jellyspace-detail-my-list"], play = app.buttons["jellyspace-detail-play"]
        XCTAssertTrue(add.waitForExistence(timeout: 10)); rest(1.5)
        // What an earlier run left.
        if add.label.hasPrefix("Remove") { add.tap(); rest(0.6) }
        XCTAssertEqual(add.label, "Add Past Lives to My List"); XCTAssertEqual(add.frame.height, play.frame.height, accuracy: 1); XCTAssertEqual(add.frame.midY, play.frame.midY, accuracy: 1)
        XCTAssertGreaterThan(add.frame.minX, play.frame.maxX); XCTAssertGreaterThanOrEqual(add.frame.width, 44); capture("My List add")
        add.tap(); rest(0.5); XCTAssertEqual(add.label, "Remove Past Lives from My List"); capture("My List added")
        tab("My List")
        XCTAssertTrue(row.waitForExistence(timeout: 10)); rest(1.5); capture("My List with yours")
        // Its poster in the row under the heading (it can be in Favourites below too).
        func yours() -> XCUIElement? { app.buttons.matching(identifier: "jellyspace-title-" + film).allElementsBoundByIndex.first { $0.exists && $0.frame.minY > row.frame.minY && $0.frame.minY < row.frame.maxY + 60 } }
        let poster = try XCTUnwrap(yours(), "The film is in the row")
        poster.press(forDuration: 1.2); XCTAssertTrue(app.buttons["Remove from My List"].waitForExistence(timeout: 4)); capture("My List held")
        app.buttons["Remove from My List"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 6), "The last one taken off, the row goes")
        // An episode's card adds its show.
        tab("Home"); rest(2)
        let show = app.buttons["Open Silo"].firstMatch
        reveal(show); show.press(forDuration: 1.2); app.buttons["Add to My List"].firstMatch.waitAndTap(); rest(1)
        tab("My List"); XCTAssertTrue(row.waitForExistence(timeout: 10)); rest(1); capture("My List with a show")
        row.tap(); rest(2); capture("My List yours opened")
        let opened = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-title-'")).firstMatch
        opened.press(forDuration: 1.2); app.buttons["Remove from My List"].firstMatch.waitAndTap(); rest(1)
        back(); XCTAssertTrue(row.waitForNonExistence(timeout: 6))
    }

    /// Download is under the story where Share was: a film at a tap, a show asks what.
    func testTheDownloadButtonOnATitlesPage() throws {
        try open()
        let film = try id("Movie", "Past Lives"), show = try id("Series", "Severance")
        let download = app.descendants(matching: .any)["jellyspace-detail-download"].firstMatch
        func starts(_ words: String) -> NSPredicate { NSPredicate(format: "label BEGINSWITH %@", words) }
        search("Past Lives\n"); item(film).waitAndTap(); rest(3); reveal(download)
        // What an earlier run left.
        if download.label.hasPrefix("Downloaded") { download.tap(); app.buttons["Remove download"].firstMatch.waitAndTap(); rest(1) }
        XCTAssertEqual(download.label, "Download Past Lives"); XCTAssertFalse(app.buttons["Share Past Lives"].exists); capture("Film download")
        download.tap(); rest(0.4); capture("Film downloading")
        expectation(for: starts("Downloaded"), evaluatedWith: download); waitForExpectations(timeout: 60); rest(0.6); capture("Film downloaded")
        download.tap(); rest(0.6); capture("Film downloaded menu"); app.buttons["Remove download"].firstMatch.waitAndTap()
        expectation(for: NSPredicate(format: "label == 'Download Past Lives'"), evaluatedWith: download); waitForExpectations(timeout: 6)
        back()
        app.textFields["Search Jellyfin"].firstMatch.waitAndTap(); if app.buttons["Clear search"].exists { app.buttons["Clear search"].tap() }
        app.textFields["Search Jellyfin"].firstMatch.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Severance\n"); rest(1.5)
        item(show).waitAndTap(); rest(3); reveal(download)
        download.tap(); let next = app.buttons["jellyspace-download-next"], season = app.buttons["jellyspace-download-season"], remove = app.buttons["Remove season’s downloads"]
        XCTAssertTrue(next.waitForExistence(timeout: 4) || remove.exists); capture("Show download")
        if remove.exists { remove.tap(); rest(1); download.tap(); XCTAssertTrue(next.waitForExistence(timeout: 4)) }
        XCTAssertTrue(season.exists); next.tap()
        expectation(for: NSPredicate(format: "value BEGINSWITH '1 of '"), evaluatedWith: download); waitForExpectations(timeout: 60); rest(0.6); capture("Show one downloaded")
        download.tap(); XCTAssertFalse(next.waitForExistence(timeout: 1.5), "It's here already"); remove.waitAndTap(); rest(0.8)
        XCTAssertEqual(download.label, "Download Severance"); XCTAssertEqual(download.value as? String ?? "", "")
    }

    // MARK: Playing

    /// An episode is downloaded, and removed again, by the button at its right; watched is in its menu.
    func testAnEpisodesDownloadButton() throws {
        try open()
        let show = try id("Series", "Severance"), log = { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(self.ask("__log"))) as? [[String]]) }
        search("Severance\n")
        item(show).waitAndTap(); rest(3)
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-episode-download-'"))
        reveal(buttons.firstMatch)
        let button = buttons.firstMatch, name = button.identifier
        XCTAssertTrue(button.label.hasPrefix("Download "), button.label); XCTAssertGreaterThanOrEqual(button.frame.width, 44); capture("Episode downloads")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == 'Mark watched' OR label == 'Mark unwatched'")).allElementsBoundByIndex.contains { abs($0.frame.midX - button.frame.midX) < 30 }, "No circle beside it any more")
        button.tap()
        let done = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label ENDSWITH ', downloaded'", name)).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 40), "It never finished"); rest(0.6); capture("Episode downloaded")
        XCTAssertTrue(try log().contains { $0[1].hasPrefix("Videos/") && $0[4] == "header" })
        // A tap asks first.
        done.tap(); app.buttons["Remove download"].firstMatch.waitAndTap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5)); XCTAssertTrue(app.buttons[name].label.hasPrefix("Download "))
        // Watched, by holding it.
        let row = app.buttons["jellyspace-episode-" + name.dropFirst("jellyspace-episode-download-".count)]
        row.press(forDuration: 1.2); capture("Episode held")
        XCTAssertTrue(app.buttons["Mark as watched"].exists || app.buttons["Mark as unwatched"].exists)
    }
    /// A folder of your own videos has rows of its own, named after their words.
    func testAFolderOfYourOwnVideosHasSuggestions() throws {
        try open(); tab("Library"); rest(3)
        let folder = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-library-tile-' AND label BEGINSWITH 'Home Videos'")).firstMatch
        reveal(folder); folder.waitAndTap(); rest(3); capture("Own videos")
        let rows = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Top picks from ' OR label BEGINSWITH 'Must watch from ' OR label BEGINSWITH 'Random suggestions from '"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), "Only Recently added")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label ENDSWITH ' unwatched'")).firstMatch.exists)
        let recent = app.staticTexts["Recently added"].firstMatch
        reveal(recent); XCTAssertTrue(recent.exists); capture("Own videos 2")
    }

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
        let row = app.moreRow("Size")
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
        // A row each, with what's on: the subtitles' own tracks are behind theirs, without the audio's.
        tracks.waitAndTap(); rest(1); capture("Player tracks")
        XCTAssertTrue(app.moreRow("Subtitles").exists); XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'AAC' OR label CONTAINS 'Stereo'")).firstMatch.exists, "No track beside the rows")
        app.moreRow("Subtitles").tap(); rest(0.8); capture("Player subtitles")
        XCTAssertTrue(app.buttons["Off"].firstMatch.exists); XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Stereo'")).firstMatch.exists)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'English'")).firstMatch.waitAndTap(); rest(1.5)
        tracks.waitAndTap(); rest(0.6)
        XCTAssertTrue(app.moreRow("Subtitles").label.hasPrefix("Subtitles (English"), app.moreRow("Subtitles").label)
        app.moreRow("Second subtitles").tap(); rest(0.8); capture("Player second subtitles")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Spanish'")).firstMatch.waitAndTap(); rest(1.5)
        if !bar.exists { picture.tap(); rest(0.6) }
        play.waitAndTap(); rest(5)
        let second = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Guardé la carta'")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 8), "The second language's line"); capture("Player two languages")
        // Quality, under More.
        let more = app.buttons["jellyspace-settings"], size = app.moreRow("Size")
        for _ in 0..<4 where !size.exists {
            if !more.exists || !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }
            if more.exists { more.tap() }
            if size.waitForExistence(timeout: 3) { break }
        }
        app.reachMoreRow("Quality").tap(); rest(0.8); capture("Player quality")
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

    /// Quality at 480p: the server's smaller version plays on from the same place (a new Jellyfin refused it).
    func testASmallerVersionPlays() throws {
        try open()
        let film = try id("Movie", "Whiplash")
        search("Whiplash\n")
        item(film).waitAndTap()
        app.buttons["jellyspace-detail-play"].waitAndTap()
        let pause = app.buttons["Pause"].firstMatch, picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)), away = app.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5))
        XCTAssertTrue(pause.waitForExistence(timeout: 25), "It never played"); rest(4)
        let more = app.buttons["jellyspace-settings"], size = app.moreRow("Size")
        for _ in 0..<5 where !size.exists {
            if !more.exists || !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }
            if more.exists { more.tap() }
            if size.waitForExistence(timeout: 3) { break }
        }
        // 1080p is more than this 720p video has: it plays on as it is, not opened again.
        let bar = app.otherElements["Position"].firstMatch
        func streams() throws -> Int { try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ask("__log"))) as? [[String]]).filter { $0[1].hasSuffix("PlaybackInfo") || $0[1].hasSuffix("master.m3u8") }.count }
        let opened = try streams()
        app.reachMoreRow("Quality").tap(); app.buttons.matching(NSPredicate(format: "label BEGINSWITH '1080p'")).firstMatch.waitAndTap(); rest(2); away.tap(); rest(1)
        XCTAssertEqual(try streams(), opened, "Nothing was opened again")
        // On to the middle; at 480p it goes on from there, and keeps going.
        func up() { for _ in 0..<4 where !bar.exists || !bar.isHittable { picture.tap(); if bar.waitForExistence(timeout: 2) { break } } }
        up(); bar.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))); rest(2)
        up(); let before = seconds(bar); XCTAssertGreaterThan(before, 45)
        for _ in 0..<5 where !size.exists {
            if !more.exists || !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }
            if more.exists { more.tap() }
            if size.waitForExistence(timeout: 3) { break }
        }
        app.reachMoreRow("Quality").tap(); app.buttons.matching(NSPredicate(format: "label BEGINSWITH '480p'")).firstMatch.waitAndTap(); rest(6)
        let stopped = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'stopped'")).firstMatch
        capture("Player at 480p"); XCTAssertFalse(stopped.exists, stopped.exists ? stopped.label : "")
        away.tap()
        // Its pieces were asked for with the key, and more of them as it plays.
        func pieces() throws -> [[String]] {
            let log = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ask("__log"))) as? [[String]])
            return log.filter { $0[1].contains("/hls/") || $0[1].hasSuffix("master.m3u8") }
        }
        let first = try pieces()
        XCTAssertTrue(first.contains { $0[1].hasSuffix("master.m3u8") }); XCTAssertTrue(first.contains { $0[1].contains("/hls/") }); XCTAssertTrue(first.allSatisfy { $0[4] != "none" })
        up(); let after = seconds(bar); XCTAssertGreaterThanOrEqual(after, before - 6, "From where it was"); XCTAssertLessThan(after, before + 40)
        rest(5); up(); XCTAssertGreaterThan(seconds(bar), after, "And on it goes")
        XCTAssertFalse(stopped.exists)
        for _ in 0..<4 where !pause.exists { picture.tap(); if pause.waitForExistence(timeout: 2) { break } }
        XCTAssertTrue(pause.exists, "Still playing")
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
        close(backTo: app.appTabBars.buttons["My List"]); capture("My List after playing")
        XCTAssertTrue(app.appTabBars.buttons["My List"].isSelected)
        search("Severance\n")
        item(show).waitAndTap(); rest(2)
        let more = app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch
        more.waitAndTap(); app.buttons["Shuffle episodes"].waitAndTap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25), "Shuffle episodes"); rest(1.5)
        close(backTo: more)
    }

    /// Played from a list, which has no picture size: sideways at once. Upright (rotation unlocked), every
    /// control is on the screen (they were pushed off both sides), and sideways again their names are back.
    func testThePlayersControlsFitUpright() throws {
        try open()
        let show = try id("Series", "Severance")
        search("Severance\n")
        item(show).waitAndTap(); rest(2)
        app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch.waitAndTap(); app.buttons["Shuffle episodes"].waitAndTap()
        let turned = Date.now.addingTimeInterval(4)
        while Date.now < turned, app.frame.width < app.frame.height { rest(0.1) }
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "Sideways as it opens")
        let pause = app.buttons["Pause"].firstMatch, play = app.buttons["Play"].firstMatch, more = app.buttons["jellyspace-settings"], size = app.moreRow("Size")
        let picture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3))
        XCTAssertTrue(pause.waitForExistence(timeout: 25), "It never played"); rest(3)
        for _ in 0..<4 where !play.exists {
            if !pause.exists { picture.tap(); _ = pause.waitForExistence(timeout: 3) }
            if pause.exists { pause.tap() }
            if play.waitForExistence(timeout: 3) { break }
        }
        XCTAssertTrue(play.exists, "Pause")
        let tracks = app.buttons["jellyspace-tracks"], wide = tracks.frame.width; capture("Player sideways")
        // Brightness in the middle of the left edge, volume of the right, clear of the buttons.
        let light = app.descendants(matching: .any)["jellyspace-brightness"].firstMatch, sound = app.descendants(matching: .any)["jellyspace-volume"].firstMatch
        let less = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Back '")).firstMatch, further = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Forward '")).firstMatch
        let skip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Skip'")).firstMatch
        func levels(_ way: String) {
            XCTAssertTrue(light.exists && sound.exists, way)
            XCTAssertLessThanOrEqual(light.frame.maxX, less.frame.minX + 1, way); XCTAssertGreaterThanOrEqual(sound.frame.minX, further.frame.maxX - 1, way)
            XCTAssertEqual(light.frame.midY, sound.frame.midY, accuracy: 3, way); XCTAssertEqual(light.frame.minX, app.frame.width - sound.frame.maxX, accuracy: 2, way)
            if skip.exists { XCTAssertLessThan(sound.frame.maxY, skip.frame.minY, "Clear of Skip Intro, " + way) }
        }
        levels("sideways")
        more.waitAndTap(); app.choose("Off", for: "Rotation lock"); rest(1)
        XCUIDevice.shared.orientation = .landscapeLeft; rest(1); XCUIDevice.shared.orientation = .portrait; rest(1.5)
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertLessThan(app.frame.width, app.frame.height); capture("Player upright"); levels("upright")
        XCTAssertEqual(light.frame.midY, less.frame.midY, accuracy: 3, "Level with the buttons in the middle")
        for bar in [light, sound] {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).press(forDuration: 0.1, thenDragTo: bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)))
            let value = Int((bar.value as? String ?? "").split(separator: " ").first ?? "") ?? -1
            XCTAssertGreaterThan(value, 60, bar.identifier + " \(value)")
        }
        capture("Player levels")
        for name in ["jellyspace-close", "jellyspace-lock-screen", "jellyspace-settings", "jellyspace-episodes", "jellyspace-tracks", "jellyspace-time-left", "jellyspace-time-elapsed"] {
            let control = app.descendants(matching: .any)[name].firstMatch
            XCTAssertTrue(control.exists, name)
            XCTAssertGreaterThanOrEqual(control.frame.minX, 0, name); XCTAssertLessThanOrEqual(control.frame.maxX, app.frame.width, name)
        }
        // Locked upright, another quality (another size of picture) leaves it upright.
        func menu(_ row: XCUIElement) { for _ in 0..<4 where !row.exists { if !more.isHittable { picture.tap(); _ = more.waitForExistence(timeout: 3) }; more.tap(); if row.waitForExistence(timeout: 3) { break } } }
        menu(size); app.choose("On", for: "Rotation lock"); rest(1); menu(size); app.reachMoreRow("Quality").tap(); app.buttons.matching(NSPredicate(format: "label BEGINSWITH '480p'")).firstMatch.waitAndTap(); rest(7)
        XCTAssertLessThan(app.frame.width, app.frame.height, "Locked stays locked"); capture("Player locked upright")
        menu(size); app.choose("Off", for: "Rotation lock"); rest(1)
        XCUIDevice.shared.orientation = .landscapeLeft; rest(1.5)
        XCTAssertGreaterThan(app.frame.width, app.frame.height); XCTAssertEqual(tracks.frame.width, wide, accuracy: 2, "Named again"); capture("Player sideways again")
        XCUIDevice.shared.orientation = .portrait; rest(1)
        close(backTo: app.descendants(matching: .any)["jellyspace-detail-more"].firstMatch)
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
        app.appTabBars.buttons["Home"].waitAndTap(timeout: 30)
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

    /// Downloads in My List (owner's drawing, 24 December 2026): one poster a title, its page of all of them,
    /// a show's own page of episodes, and removing them.
    func testDownloadsAreARowOfPosters() throws {
        try open()
        let show = try id("Series", "Severance"), film = try id("Movie", "Past Lives")
        tab("My List")
        // What an earlier run left.
        if app.buttons["jellyspace-downloads"].waitForExistence(timeout: 3) {
            app.buttons["jellyspace-downloads"].tap(); app.buttons["More"].firstMatch.waitAndTap(); app.buttons["Remove all"].firstMatch.waitAndTap(); rest(0.8)
            app.buttons["Remove all"].firstMatch.waitAndTap(); XCTAssertTrue(app.staticTexts["No downloads"].waitForExistence(timeout: 4)); capture("Downloads none"); back()
        }
        XCTAssertFalse(app.staticTexts["Downloads"].exists, "Nothing downloaded, no row")
        // Both from My List's favourites: a season from its show's page, a film from its poster's menu.
        reveal(item(show)); item(show).tap(); rest(2)
        let download = app.descendants(matching: .any)["jellyspace-detail-download"].firstMatch
        reveal(download); download.waitAndTap(); app.buttons["jellyspace-download-season"].waitAndTap(); rest(1); back()
        // (On a busy Mac a long press can come out as a tap, and opens the film.)
        reveal(item(film))
        for _ in 0..<3 {
            item(film).press(forDuration: 1.4)
            if app.buttons["Download"].waitForExistence(timeout: 4) { break }
            if app.buttons["jellyspace-detail-play"].exists { back() }
        }
        app.buttons["Download"].waitAndTap(); rest(0.6)
        app.swipeDown(); rest(0.5)
        let heading = app.staticTexts["Downloads"].firstMatch, playShow = app.buttons["Play Severance"].firstMatch, playFilm = app.buttons["Play Past Lives"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 5)); capture("Downloads coming")
        XCTAssertTrue(playFilm.waitForExistence(timeout: 60)); XCTAssertTrue(playShow.waitForExistence(timeout: 90)); rest(0.6); capture("Downloads row")
        // The size and place of the other rows' posters.
        let tile = app.descendants(matching: .any)["jellyspace-download-" + film].firstMatch
        let other = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-title-'")).firstMatch
        XCTAssertEqual(tile.frame.width, other.frame.width, accuracy: 1); XCTAssertEqual(playFilm.frame.maxX, tile.frame.maxX, accuracy: 2)
        // All of them, then the show's episodes.
        app.buttons["jellyspace-downloads"].waitAndTap()
        XCTAssertTrue(app.staticTexts["jellyspace-downloads-total"].waitForExistence(timeout: 4)); XCTAssertTrue(app.staticTexts["jellyspace-downloads-total"].label.hasPrefix("2 titles")); rest(0.8); capture("Downloads page")
        let severance = app.descendants(matching: .any)["jellyspace-download-show-" + show].firstMatch
        severance.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45)).tap()
        XCTAssertTrue(app.navigationBars["Severance"].waitForExistence(timeout: 4)); rest(0.8); capture("Downloads show")
        let episodes = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play '")), before = episodes.count
        XCTAssertGreaterThan(before, 1)
        // Swiped away.
        let first = episodes.firstMatch, name = first.label
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width * 0.75, dy: first.frame.midY))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -110, dy: 0))); capture("Downloads episode swiped")
        app.buttons["Remove"].firstMatch.waitAndTap(); XCTAssertTrue(app.buttons[name].waitForNonExistence(timeout: 4))
        // Played from the phone, and back here.
        episodes.firstMatch.tap(); XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 25)); rest(1.5)
        close(backTo: app.navigationBars["Severance"])
        app.buttons["jellyspace-downloaded-show"].waitAndTap(); XCTAssertTrue(app.buttons["jellyspace-detail-play"].waitForExistence(timeout: 8)); back(); back()
        // Held: removed.
        tile.press(forDuration: 1.2); rest(0.5); capture("Downloads held"); app.buttons["Remove download"].waitAndTap()
        XCTAssertTrue(playFilm.waitForNonExistence(timeout: 4)); back()
        XCTAssertTrue(playShow.waitForExistence(timeout: 4)); XCTAssertFalse(playFilm.exists); capture("Downloads row after")
    }
    func testADownloadPlaysFromThePhone() throws {
        try open()
        let film = try id("Movie", "Gravity")
        search("Gravity\n")
        item(film).press(forDuration: 1.2); rest(0.8); capture("Film held")
        if app.buttons["Remove download"].exists { app.buttons["Remove download"].tap(); rest(1); item(film).press(forDuration: 1.2) }
        app.buttons["Download"].waitAndTap(); rest(1)
        // My List's own row of them, like the others.
        tab("My List"); XCTAssertTrue(app.staticTexts["Downloads"].firstMatch.waitForExistence(timeout: 5)); capture("Downloads")
        let play = app.buttons["Play Gravity"].firstMatch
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
