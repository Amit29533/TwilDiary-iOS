import XCTest

/// What each page costs: standing still (it should be next to nothing), then scrolled. The Mac reads the app's processor and
/// memory use between the times printed here (`PAGE home still 1766…`), on a simulator with nothing else running.
final class QuietPagesTests: PageTour {
    private func span(_ name: String, _ what: String, _ body: () -> Void) {
        let start = Date.now.timeIntervalSince1970; body(); print("PAGE \(name) \(what) \(start) \(Date.now.timeIntervalSince1970)")
    }
    private func weigh(_ name: String, scrolls: Bool = true) {
        Thread.sleep(forTimeInterval: 2.5); span(name, "still") { Thread.sleep(forTimeInterval: 4) }
        guard scrolls else { return }
        span(name, "scrolled") { for _ in 0..<3 { app.swipeUp(velocity: .fast) }; for _ in 0..<3 { app.swipeDown(velocity: .fast) } }
    }
    /// Back, unless the page went back into its poster already: one that grew out of it closes when it's pulled down at its top (iOS's own).
    private func leave() { let bar = app.navigationBars.buttons.element(boundBy: 0); if bar.waitForExistence(timeout: 1), app.buttons["title-more"].exists || app.buttons["jellyspace-detail-play"].exists || app.staticTexts["title-hero-name"].exists { back() } }
    func testTheDiarysPages() {
        open(["-theme", "native"])
        for tab in ["Home", "Library", "Glance", "Search", "Profile"] { app.appTabBars.buttons[tab].tap(); weigh(tab.lowercased()) }
        app.buttons["settings-statistics"].waitAndTap(); weigh("statistics"); back()
        app.appTabBars.buttons["Library"].tap(); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch.waitAndTap(); weigh("title"); leave()
        app.appTabBars.buttons["Home"].tap()
        for place in ["explore-shortcut", "canvas-shortcut"] {
            for _ in 0..<8 where !app.buttons[place].isHittable { drag(0.7, 0.45) }
            app.buttons[place].tap(); weigh(place); back()
        }
        // The same page opened again and again: memory comes back down.
        app.appTabBars.buttons["Library"].tap(); let titles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'"))
        for round in 1...6 {
            for index in 0..<3 { titles.element(boundBy: index).waitAndTap(); Thread.sleep(forTimeInterval: 1); drag(); back() }
            span("titles-round-\(round)", "still") { Thread.sleep(forTimeInterval: 1.5) }
        }
    }
    func testAPersonsPage() {
        for (kind, id) in [("cast", 990_005), ("voice", 991_001), ("character", 992_001)] {
            app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--ui-profile-repairs", "--ui-profile-format=\(kind):\(id)", "-theme", "native"]; recordStalls(); app.launch()
            XCTAssertTrue(app.appTabBars.buttons["Home"].waitForExistence(timeout: 20)); weigh("person-\(kind)")
        }
    }
    /// The usual ways about, each timed: opening a page, going back, changing tab, typing in Search.
    func testGoingAbout() {
        open(["-theme", "native"]); Thread.sleep(forTimeInterval: 3)
        let titles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'"))
        for tab in ["Library", "Glance", "Search", "Profile", "Home"] { span("go-" + tab.lowercased(), "tab") { app.appTabBars.buttons[tab].tap(); Thread.sleep(forTimeInterval: 1.2) } }
        app.appTabBars.buttons["Library"].tap(); Thread.sleep(forTimeInterval: 1)
        for index in 0..<4 {
            span("go-title-\(index)", "open") { titles.element(boundBy: index).tap(); Thread.sleep(forTimeInterval: 1.6) }
            span("go-title-\(index)", "back") { app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 1.2) }
        }
        for word in ["movies", "shows", "anime", "all"] { span("go-library-" + word, "choose") { app.buttons["category-" + word].tap(); Thread.sleep(forTimeInterval: 0.9) } }
        app.appTabBars.buttons["Search"].tap(); Thread.sleep(forTimeInterval: 1)
        let field = app.textFields.firstMatch
        if field.waitForExistence(timeout: 3) { field.tap(); Thread.sleep(forTimeInterval: 1.5); span("go-typing", "typed") { field.typeText("frieren"); Thread.sleep(forTimeInterval: 1.5) } }
        app.appTabBars.buttons["Profile"].tap(); Thread.sleep(forTimeInterval: 1)
        span("go-statistics", "open") { app.buttons["settings-statistics"].waitAndTap(); Thread.sleep(forTimeInterval: 1.8) }
        span("go-statistics", "back") { back() }
    }
    func testJellySpacesPages() throws {
        try space(["-theme", "native"]); weigh("js-home")
        // (Its first minute is loading: what it costs once everything is there.)
        for part in 1...3 { span("js-home-rest-\(part)", "still") { Thread.sleep(forTimeInterval: 6) } }
        for tab in ["Library", "My List", "Search"] { app.appTabBars.buttons[tab].tap(); weigh("js-" + tab.lowercased().replacingOccurrences(of: " ", with: "-")) }
        search("Severance"); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-title-'")).firstMatch.waitAndTap(); weigh("js-show"); leave()
        app.appTabBars.buttons["Search"].tap(); search("Song Kang-ho"); app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-person-'")).firstMatch.waitAndTap(); weigh("js-cast")
    }
}
