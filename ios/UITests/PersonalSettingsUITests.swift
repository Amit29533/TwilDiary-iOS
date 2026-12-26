import XCTest

@MainActor final class PersonalSettingsUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func launch(reset: Bool = true, large: Bool = false, searchRegression: Bool = false) -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing"]
        if reset { app.launchArguments.append("--ui-personal-profile-reset") }
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if searchRegression { app.launchArguments.append("--ui-search-regression") }
        app.launchEnvironment["TZ"] = "Asia/Kolkata"; app.launch()
        XCTAssertTrue(app.appTabBars.buttons["Profile"].waitForExistence(timeout: 15)); return app
    }
    func testUnifiedSearchOpensSyncCentre() {
        let app = launch()
        app.appTabBars.buttons["Profile"].tap()
        let search = app.textFields["settings-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("sync center")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sync Centre")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        capture("Settings search for Sync Centre", app)
        result.tap()
        XCTAssertTrue(app.descendants(matching: .any)["sync-summary"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sync-clear-all"].exists)
        capture("Unified Sync Centre", app)
    }
    /// A fast swipe can leave a row moving after XCTest reports it hittable.
    /// Hold the drag before release and keep the tap clear of the floating bars.
    private func reveal(_ row: XCUIElement, in app: XCUIApplication, towardTop: Bool = false) {
        for _ in 0..<16 {
            let visible = row.exists
            let above = visible ? row.frame.midY < app.frame.height * 0.13 : towardTop
            if visible && !above && row.frame.midY <= app.frame.height * 0.84 && row.isHittable { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.27 : 0.77))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: above ? 0.77 : 0.27))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(row.isHittable, row.identifier)
    }

    private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
    func testSearchRevealsStyledSubtitleControlBelowTheFold() {
        let app = launch()
        app.appTabBars.buttons["Profile"].tap()
        let search = app.textFields["settings-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let name = "Styled subtitle rendering"
        search.typeText(name)
        let result = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        result.tap()
        XCTAssertTrue(app.navigationBars["Subtitles"].waitForExistence(timeout: 5))
        let control = app.buttons[name].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        capture("Preview Subtitles", app)
        XCTAssertTrue(control.isHittable, "Search should reveal the actual setting without another swipe")
        XCTAssertGreaterThan(control.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        XCTAssertLessThan(control.frame.maxY, app.appTabBars.firstMatch.frame.minY)
    }
    func testTheTVDBOpensFromKeysBelowTMDB() {
        let app = launch()
        app.appTabBars.buttons["Profile"].tap()
        let connections = app.buttons["settings-connections"]
        reveal(connections, in: app)
        connections.tap()
        XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 5))
        let tvdb = app.buttons["settings-tvdb"]
        reveal(tvdb, in: app)
        XCTAssertTrue(tvdb.isHittable)
        XCTAssertLessThan(app.buttons["settings-tmdb"].frame.minY, tvdb.frame.minY)
        XCTAssertLessThan(tvdb.frame.minY, app.buttons["settings-apis"].frame.minY)
        tvdb.tap()
        XCTAssertTrue(app.navigationBars["TheTVDB"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tvdb-check-connection"].exists)
        let toggle = app.buttons["tvdb-api-toggle"]
        XCTAssertTrue(toggle.isEnabled)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Hide", app.debugDescription)
        XCTAssertTrue(app.secureTextFields["tvdb-api-key-field"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["tvdb-api-save"].isEnabled)
    }
    func testProfileMenuOrderPersonalPageAvatarAndMilestones() {
        let app = launch(); app.appTabBars.buttons["Profile"].tap()
        XCTAssertEqual(app.appTabBars.buttons.count, 5)
        XCTAssertFalse(app.appTabBars.buttons["More"].exists); XCTAssertFalse(app.appTabBars.buttons["Stats"].exists)
        let personal = app.buttons["settings-personal-profile"], statistics = app.buttons["settings-statistics"], diary = app.buttons["settings-refresh-diary"]
        // Settings design: your profile first, then Your diary, with Statistics as that card's last row.
        XCTAssertTrue(personal.waitForExistence(timeout: 5)); XCTAssertLessThan(personal.frame.minY, diary.frame.minY)
        XCTAssertLessThan(diary.frame.minY, statistics.frame.minY)
        XCTAssertFalse(app.buttons["search-profile"].exists); XCTAssertFalse(app.staticTexts["Milestones"].exists)
        capture("Profile menu identity then Statistics then Your diary", app)
        personal.tap()
        let avatar = app.buttons["profile-avatar"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 5)); XCTAssertEqual(app.appTabBars.count, 1)
        // Profile redesign: characters and your own photo are chosen from the avatar picker (tap the picture).
        XCTAssertFalse(app.buttons["profile-custom-photo"].exists, "Custom photo is reached by tapping the picture")
        capture("Personal profile before avatar selection", app)
        avatar.tap(); XCTAssertTrue(app.buttons["profile-custom-photo"].waitForExistence(timeout: 5))
        let frieren = app.buttons["profile-character-176754"]
        XCTAssertTrue(frieren.waitForExistence(timeout: 5)); frieren.tap(); XCTAssertEqual(frieren.value as? String, "Selected")
        capture("Avatar tap presents custom photo and character picker", app)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["profile-custom-photo"].waitForNonExistence(timeout: 5))
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
        back.tap()
        XCTAssertTrue(app.buttons["settings-statistics"].waitForExistence(timeout: 5))
    }
    func testNameAndCharacterPersistAcrossRelaunch() {
        var app = launch(); app.appTabBars.buttons["Profile"].tap(); app.buttons["settings-personal-profile"].tap()
        // Edit profile: pick a character and change the name, then Save.
        let edit = app.buttons["profile-edit-name"]; XCTAssertTrue(edit.waitForExistence(timeout: 5)); edit.tap()
        let choice = app.buttons["profile-character-176754"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5)); choice.tap()
        let field = app.textFields["Name"]; XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap()
        let old = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + "Amit Test")
        app.buttons["profile-save"].tap(); app.terminate()
        app = launch(reset: false); app.appTabBars.buttons["Profile"].tap()
        // The name is part of the profile row's combined label.
        let row = app.buttons["settings-personal-profile"]
        XCTAssertTrue(row.waitForExistence(timeout: 5)); XCTAssertTrue(row.label.contains("Amit Test"), row.label)
        app.buttons["settings-personal-profile"].tap()
        let avatar = app.buttons["profile-avatar"]; XCTAssertTrue(avatar.waitForExistence(timeout: 5)); avatar.tap()
        let chosen = app.buttons["profile-character-176754"]; XCTAssertTrue(chosen.waitForExistence(timeout: 5))
        XCTAssertEqual(chosen.value as? String, "Selected")
        capture("Personal name and character avatar survive relaunch", app)
    }
    func testStatisticsIsNestedAndFunFactsAreRemoved() {
        let app = launch(); app.appTabBars.buttons["Profile"].tap(); app.buttons["settings-statistics"].tap()
        XCTAssertTrue(app.navigationBars["Statistics"].waitForExistence(timeout: 5))
        app.selectStatisticsOverview()
        let ranges = app.descendants(matching: .any)["stats-range"].buttons
        XCTAssertTrue(ranges["Week"].waitForExistence(timeout: 5))
        XCTAssertTrue(ranges["Year"].exists)
        XCTAssertFalse(app.buttons["search-stats"].exists)
        for _ in 0..<6 { XCTAssertFalse(app.staticTexts["Fun facts"].exists); app.swipeUp() }
        XCTAssertFalse(app.otherElements["stats-fun-facts"].exists)
        capture("Statistics without Fun facts", app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["settings-personal-profile"].waitForExistence(timeout: 5))
        app.appTabBars.buttons["Home"].tap()
        let shortcut = app.buttons["home-stats"]
        for _ in 0..<8 { if shortcut.isHittable { break }; app.swipeUp() }
        shortcut.tap(); XCTAssertTrue(app.navigationBars["Statistics"].waitForExistence(timeout: 5))
    }
    func testUniversalSearchTrendingLocalMatchAndReturnToSearch() {
        let app = launch(); app.appTabBars.buttons["Search"].tap()
        XCTAssertTrue(app.staticTexts["Top 10 shows today"].waitForExistence(timeout: 5))
        // Each poster beside its number, a whole poster and a half to the screen at least.
        let first = app.descendants(matching: .any)["trending-show-1"].firstMatch, second = app.descendants(matching: .any)["trending-show-2"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5)); XCTAssertTrue(first.label.hasPrefix("Number 1, "), first.label); XCTAssertGreaterThan(first.frame.width, 130)
        XCTAssertLessThan(second.frame.minX, app.frame.width - 40); XCTAssertEqual(first.frame.height, second.frame.height, accuracy: 1); capture("Search Top 10", app)
        app.buttons["search-kind-movies"].tap()
        XCTAssertTrue(app.staticTexts["Top 10 movies today"].waitForExistence(timeout: 5))
        app.buttons["search-kind-people"].tap()
        XCTAssertTrue(app.buttons["search-browse-more-actors"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Top 10 movies today"].exists)
        // One row for both, its heading the switch.
        let actors = app.buttons["search-people-actors"], directors = app.buttons["search-people-directors"]
        XCTAssertTrue(actors.isSelected); XCTAssertFalse(directors.isSelected); XCTAssertEqual(actors.frame.midY, directors.frame.midY, accuracy: 1); capture("Search actors", app)
        directors.tap(); XCTAssertTrue(app.buttons["search-browse-more-directors"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons["search-browse-more-actors"].exists); capture("Search directors", app)
        app.buttons["search-browse-more-directors"].tap(); XCTAssertTrue(app.navigationBars["Popular directors"].waitForExistence(timeout: 5)); app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(directors.waitForExistence(timeout: 5)); XCTAssertTrue(directors.isSelected, "Still on directors"); actors.tap(); XCTAssertTrue(app.buttons["search-browse-more-actors"].waitForExistence(timeout: 5))
        app.buttons["search-kind-all"].tap()
        capture("Universal Search with weekly TMDB trends", app)
        let field = app.textFields["Search library and online"]
        XCTAssertTrue(field.exists); field.tap(); field.typeText("Frieren\n")
        let result = app.buttons["search-library-frieren"]
        XCTAssertTrue(result.waitForExistence(timeout: 10)); result.tap()
        XCTAssertTrue(app.buttons["title-personal-rating"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5)); XCTAssertEqual(field.value as? String, "Frieren")
        capture("Universal Search preserves query on return", app)
        app.appTabBars.buttons["Library"].tap(); XCTAssertFalse(app.buttons["Search library"].exists)
        app.appTabBars.buttons["Glance"].tap(); XCTAssertFalse(app.buttons["search-glance"].exists)
        app.appTabBars.buttons["Home"].tap(); XCTAssertFalse(app.buttons["search-twildiary"].exists)
    }
    func testSearchBrowseScrollsBelowTheChartAndOpensAwards() {
        let app = launch(); app.appTabBars.buttons["Search"].tap()
        let chart = app.staticTexts["Top 10 shows today"]
        let field = app.textFields["Search library and online"]
        XCTAssertTrue(chart.waitForExistence(timeout: 5))
        XCTAssertTrue(field.exists)

        let awards = app.buttons["search-browse-more-awards"]
        reveal(awards, in: app)
        XCTAssertTrue(awards.isHittable)
        XCTAssertFalse(field.isHittable)
        XCTAssertFalse(app.staticTexts["Trending movies"].exists)
        XCTAssertFalse(app.staticTexts["Trending anime"].exists)
        capture("Search collections below the weekly chart", app)

        awards.tap()
        XCTAssertTrue(app.navigationBars["Awards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search-award-ceremony-1"].exists)
        let emmys = app.buttons["search-award-ceremony-5"]
        XCTAssertTrue(emmys.waitForExistence(timeout: 5)); emmys.tap()
        XCTAssertTrue(app.navigationBars["Primetime Emmy Awards"].waitForExistence(timeout: 5))
        let year = app.buttons["search-award-year-filter"]
        XCTAssertTrue(year.exists)
        let filters = app.buttons["search-award-filters"]
        XCTAssertTrue(filters.exists)
        XCTAssertFalse(app.buttons["search-award-year-2004"].exists)
        year.tap()
        app.buttons["1999"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Primetime Emmy Awards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search-award-nominee-4"].exists)
        year.tap()
        app.buttons["2004"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Primetime Emmy Awards"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Outstanding Drama Series"].waitForExistence(timeout: 5))
        let winner = app.buttons["search-award-nominee-1"]
        let nominee = app.buttons["search-award-nominee-2"]
        // The winner first, the nominees beside it in the same row of posters.
        XCTAssertTrue(winner.exists)
        XCTAssertTrue(nominee.exists)
        XCTAssertLessThan(winner.frame.minX, nominee.frame.minX)
        filters.tap()
        app.buttons["Winners only"].firstMatch.tap()
        XCTAssertTrue(winner.exists)
        XCTAssertFalse(nominee.exists)
        filters.tap()
        app.buttons["Type"].firstMatch.tap()
        app.buttons["Acting"].firstMatch.tap()
        XCTAssertTrue(app.buttons["search-award-nominee-5"].exists)
        XCTAssertFalse(winner.exists)
        filters.tap()
        app.buttons["Type"].firstMatch.tap()
        app.buttons["All"].firstMatch.tap()
        XCTAssertTrue(winner.waitForExistence(timeout: 5)); winner.tap()
        XCTAssertTrue(app.buttons["catalog-more"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Open title"].exists)
    }

    func testSearchLoadsLaterPagesAndKeepsAnimeFilmsInAnime() {
        let app = launch(searchRegression: true)
        app.appTabBars.buttons["Search"].tap()
        let field = app.textFields["Search library and online"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Animation sample\n")
        app.buttons["search-kind-anime"].tap()
        let film = app.buttons["search-movie:901001"]
        XCTAssertTrue(film.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["search-tv:901002"].exists)
        XCTAssertTrue(app.buttons["search-add-movie:901001"].exists)
        app.buttons["search-show-all"].tap()
        XCTAssertTrue(app.buttons["search-tv:901003"].waitForExistence(timeout: 5))
        XCTAssertTrue(film.exists)
    }

    func testPeopleSearchLoadsLaterPagesThenShowsAnEmptyStateForANewQuery() {
        let app = launch(searchRegression: true)
        app.appTabBars.buttons["Search"].tap()
        app.buttons["search-kind-people"].tap()
        let field = app.textFields["Search library and online"]
        field.tap(); field.typeText("Reference\n")
        XCTAssertTrue(app.buttons["search-person-cast:525"].waitForExistence(timeout: 5))
        app.buttons["search-people-more"].tap()
        XCTAssertTrue(app.buttons["search-person-cast:526"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search-person-cast:525"].exists)
        app.buttons["Clear search"].tap()
        field.typeText("No matching person\n")
        XCTAssertTrue(app.staticTexts["search-people-empty"].waitForExistence(timeout: 5))
    }

    func testSearchOffersTagSearchAndSearchLabBelowTheChart() {
        let app = launch()
        app.appTabBars.buttons["Search"].tap()
        let find = app.buttons["search-browse-more-tags"]
        reveal(find, in: app)
        XCTAssertTrue(find.isHittable); find.tap()
        let field = app.textFields["Find tags"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("Time trav\n")
        let tag = app.buttons["search-tag-time travel"]
        XCTAssertTrue(tag.waitForExistence(timeout: 5))
        tag.tap()
        XCTAssertTrue(app.staticTexts["tag-results-title"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["search-browse-sort"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let lab = app.buttons["search-browse-lab"]
        for _ in 0..<6 { if lab.isHittable { break }; app.swipeDown() }
        XCTAssertTrue(lab.isHittable); lab.tap()
        XCTAssertTrue(app.navigationBars["Search Lab"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["search-lab-keyword"].waitForExistence(timeout: 5))
        capture("Search Lab", app)
        app.navigationBars["Search Lab"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(lab.waitForExistence(timeout: 5))
    }
    func testSearchLabLoadsOnPastAnEmptyFilteredPage() {
        let app = launch(searchRegression: true)
        app.appTabBars.buttons["Search"].tap()
        let lab = app.buttons["search-browse-lab"]
        for _ in 0..<6 { if lab.isHittable { break }; app.swipeDown() }
        XCTAssertTrue(lab.isHittable); lab.tap()
        let keyword = app.textFields["search-lab-keyword"]
        XCTAssertTrue(keyword.waitForExistence(timeout: 5))
        keyword.tap(); keyword.typeText("Library filter sample\n")
        let inLibrary = app.buttons["In library"]
        reveal(inLibrary, in: app)
        XCTAssertTrue(inLibrary.isHittable); inLibrary.tap()
        XCTAssertTrue(inLibrary.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.buttons["search-lab-show"].tap()
        // An empty filtered page loads the next one by itself (no button to tap).
        XCTAssertTrue(app.buttons["search-lab-title-tv:990102"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["search-lab-title-tv:990101"].exists)
        XCTAssertFalse(app.buttons["search-lab-load-more"].exists)
    }
    func testPopularFranchisesOpensTwilDiaryPosterGrid() {
        let app = launch(); app.appTabBars.buttons["Search"].tap()
        let all = app.buttons["search-browse-more-franchises"]
        reveal(all, in: app)
        XCTAssertTrue(all.isHittable)
        all.tap()
        XCTAssertTrue(app.navigationBars["Featured franchises"].waitForExistence(timeout: 5))
        app.buttons["search-tvdb-list-4"].tap()
        XCTAssertTrue(app.navigationBars["Marvel Cinematic Universe"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["catalog-movie:900001"].waitForExistence(timeout: 5))
    }
    func testSearchThemesOpensFilteredBrowsePage() {
        let app = launch(); app.appTabBars.buttons["Search"].tap()
        let more = app.buttons["search-browse-more-themes"]
        reveal(more, in: app)
        XCTAssertTrue(more.isHittable)
        more.tap()
        XCTAssertTrue(app.navigationBars["Themes"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["explore-browse-title"].label, "Themes")
        app.buttons["search-theme-sitcoms"].tap()
        XCTAssertTrue(app.navigationBars["Sitcoms"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["explore-browse-title"].label, "Sitcoms")
        XCTAssertTrue(app.buttons["search-browse-sort"].exists)
        XCTAssertTrue(app.buttons["search-browse-rating"].exists)
        XCTAssertTrue(app.buttons["search-browse-studio"].exists)
        XCTAssertTrue(app.buttons["search-browse-period"].exists)
    }
    func testSearchCastCharactersAndVoiceActorsOpenNativeProfiles() {
        executionTimeAllowance = 240
        let app = launch(); app.appTabBars.buttons["Search"].tap()
        let field = app.textFields["Search library and online"]
        for (scope, query, result, heart) in [("Cast", "Reference", "cast:525", "person-favourite"), ("Characters", "Fern", "character:2", "character-favourite"), ("Voice actors", "Kana", "voice:12", "voice-actor-favourite")] {
            field.tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String ?? "").count) + query + "\n")
            // One results page: people show under the titles (no category chips).
            let choice = app.buttons["search-person-" + result]
            XCTAssertTrue(choice.waitForExistence(timeout: 8))
            for _ in 0..<8 { if choice.isHittable { break }; app.swipeUp() }
            choice.tap()
            XCTAssertTrue(app.buttons[heart].waitForExistence(timeout: 8)); XCTAssertEqual(app.webViews.count, 0)
            capture(scope + " search opens the native profile", app)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5)); XCTAssertEqual(field.value as? String, query)
        }
    }
    func testEveryRootScrollsUnderTheTopAreaAndStatisticsUsesTheSameViewport() {
        executionTimeAllowance = 240
        let app = launch()
        for tab in ["Home", "Library", "Glance", "Search", "Profile"] {
            app.appTabBars.buttons[tab].tap()
            let page = app.scrollViews.firstMatch
            XCTAssertTrue(page.waitForExistence(timeout: 5))
            app.swipeUp()
            XCTAssertLessThanOrEqual(page.frame.minY, 1, tab + " content reaches the top edge while scrolling")
            XCTAssertGreaterThanOrEqual(page.frame.maxY, app.frame.maxY - 2, tab + " content extends behind floating tabs")
            capture(tab + " edge-to-edge scroll with Cast-style feathered top blur", app)
        }
        // Profile is already selected. A second tab tap races the scroll to the top.
        let statistics = app.buttons["settings-statistics"]
        reveal(statistics, in: app, towardTop: true)
        XCTAssertTrue(statistics.isHittable)
        statistics.tap(); XCTAssertTrue(app.navigationBars["Statistics"].waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertLessThanOrEqual(app.scrollViews.firstMatch.frame.minY, 1)
        capture("Statistics edge-to-edge scrolling with feathered top blur", app)
    }
    func testLargeTextPersonalProfileKeepsAvatarAndSectionsReadable() {
        let app = launch(large: true); app.appTabBars.buttons["Profile"].tap()
        app.buttons["settings-personal-profile"].tap()
        XCTAssertTrue(app.buttons["profile-avatar"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.appTabBars.count, 1)
        for _ in 0..<3 { app.swipeUp() }
        capture("Large text personal profile minimal milestones", app)
        XCTAssertFalse(app.buttons["profile-custom-photo"].exists)
    }
}
