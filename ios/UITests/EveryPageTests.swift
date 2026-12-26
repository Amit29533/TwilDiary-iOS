import XCTest

/// The app as anyone would go through it: every page of Settings, each switch turned and turned back, then Explore,
/// Canvas, Cines, the calendar, lists, history and the rest, looked at top to bottom (owner, 25 Dec 2026).
final class EveryPageTests: PageTour {
    /// Down the page, a picture for each screenful, until it stops moving.
    private func through(_ name: String, most: Int = 5) {
        look(name + "-0"); var before = XCUIScreen.main.screenshot().pngRepresentation.count
        for page in 1...most {
            drag(); let now = XCUIScreen.main.screenshot().pngRepresentation.count
            if abs(now - before) < 400 { break }
            look(name + "-\(page)"); before = now
        }
    }
    private struct Knob { let label: String; let on: String; let at: CGPoint }
    /// The switches on screen, from one look at the page (asking each by itself took minutes a page).
    private func knobs() -> [Knob] {
        guard let page = try? app.snapshot() else { return [] }
        var found: [Knob] = []
        func walk(_ item: any XCUIElementSnapshot) {
            if item.elementType == .switch, item.isEnabled, item.frame.minY > 110, item.frame.maxY < page.frame.height - 100, item.frame.width > 20 {
                // (A row's own switch is at its right end; a switch inside such a row is the same one.)
                let wide = item.frame.width > 120, at = CGPoint(x: wide ? item.frame.maxX - 32 : item.frame.midX, y: item.frame.midY)
                if !found.contains(where: { abs($0.at.y - at.y) < 14 }) { found.append(Knob(label: item.label, on: item.value.map { "\($0)" } ?? "", at: at)) }
            }
            for child in item.children { walk(child) }
        }
        walk(page); return found
    }
    private func tap(_ at: CGPoint) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: at.x, dy: at.y)).tap(); Thread.sleep(forTimeInterval: 0.7) }
    /// Every switch on the page answers a tap, and goes back.
    private func turnSwitches(_ name: String) {
        var turned = Set<String>()
        for _ in 0..<7 {
            // (Face ID lock asks for your face to be turned off again.)
            for one in knobs() where one.label != "Face ID lock" && turned.insert(one.label).inserted {
                tap(one.at)
                // iOS asks first (alerts, a sign-in): allowed for alerts; a sign-in is always cancelled.
                let board = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
                if board.exists { (board.buttons["Cancel"].exists ? board.buttons["Cancel"] : board.buttons["Allow"]).tap(); Thread.sleep(forTimeInterval: 1); continue }
                if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.4); continue }
                // (Turned on, a switch can bring more rows with it, or move.)
                guard let now = knobs().first(where: { $0.label == one.label }) else { continue }
                XCTAssertNotEqual(now.on, one.on, "\(name): “\(one.label)” didn't turn")
                guard now.on != one.on else { continue }
                tap(now.at)
                if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.element(boundBy: 0).tap(); continue }
                if let back = knobs().first(where: { $0.label == one.label }) { XCTAssertEqual(back.on, one.on, "\(name): “\(one.label)” didn't turn back") }
            }
            let before = XCUIScreen.main.screenshot().pngRepresentation.count; drag(0.75, 0.35)
            if abs(XCUIScreen.main.screenshot().pngRepresentation.count - before) < 400 { break }
        }
        print("SWITCHES \(name): \(turned.sorted().joined(separator: ", "))")
    }
    private func reach(_ item: XCUIElement) -> Bool {
        for _ in 0..<14 { if item.exists, item.isHittable, item.frame.maxY < app.frame.height - 95, item.frame.minY > 100 { return true }; drag(0.75, 0.45) }
        return item.exists && item.isHittable
    }
    private func toTop() {
        var before = 0
        for _ in 0..<8 {
            drag(0.2, 0.94); let now = XCUIScreen.main.screenshot().pngRepresentation.count
            if abs(now - before) < 400 { break }
            before = now
        }
    }

    /// (In another theme only looked at: the switches are the same ones.)
    private func settings(_ rows: [String], theme: String = "native") {
        let native = theme == "native", name = native ? "set-" : theme + "-"
        open(["-theme", theme], ["--ui-sync-cards"])
        for row in rows {
            app.appTabBars.buttons["Profile"].tap(); Thread.sleep(forTimeInterval: 0.5); toTop()
            let item = app.buttons["settings-" + row]
            guard reach(item) else { XCTFail("No row " + row); continue }
            item.tap(); Thread.sleep(forTimeInterval: 1.2)
            through(name + row, most: native ? 4 : 2); if native { toTop(); turnSwitches(row) }
            XCTAssertEqual(app.state, .runningForeground, row)
            app.appTabBars.buttons["Home"].tap(); app.appTabBars.buttons["Profile"].tap(); if app.navigationBars.buttons.element(boundBy: 0).exists, !app.buttons["settings-personal-profile"].exists { back() }
            for _ in 0..<3 where !app.buttons["settings-personal-profile"].exists && !app.textFields["settings-search"].exists { app.appTabBars.buttons["Profile"].tap(); Thread.sleep(forTimeInterval: 0.5) }
        }
    }
    func testSettingsLook() { settings(["personal-profile", "theme", "design-lab"]) }
    func testSettingsLayout() { settings(["customise", "posters", "text-size"]) }
    func testSettingsDiary() { settings(["files", "history", "calendar"]) }
    func testSettingsSync() { settings(["sync-centre", "connections", "backups"]) }
    func testSettingsGeneral() { settings(["notifications", "language-region", "about", "statistics"]) }
    func testSettingsInTwilight() { settings(["personal-profile", "theme", "design-lab", "customise", "posters", "text-size", "files"], theme: "twilight") }
    func testMoreSettingsInTwilight() { settings(["history", "calendar", "sync-centre", "backups", "notifications", "language-region", "statistics"], theme: "twilight") }

    func testJellySpacesSettingsFirstHalf() throws { try jellySettings { $0 % 2 == 0 } }
    func testJellySpacesSettingsSecondHalf() throws { try jellySettings { $0 % 2 == 1 } }
    func testJellySpacesSettingsInTwilight() throws { try jellySettings(theme: "twilight") { _ in true } }
    private func jellySettings(theme: String = "native", _ mine: (Int) -> Bool) throws {
        let native = theme == "native"
        try space(["-theme", theme])
        app.buttons["jellyspace-settings"].waitAndTap(); Thread.sleep(forTimeInterval: 1); look("jset")
        var rows: [String] = []
        for _ in 0..<5 {
            for item in app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-settings-'")).allElementsBoundByIndex where !rows.contains(item.identifier) { rows.append(item.identifier) }
            drag(0.75, 0.35)
        }
        XCTAssertGreaterThan(rows.count, 8, "Settings' pages")
        for (index, row) in rows.enumerated() where mine(index) {
            toTop(); let item = app.buttons[row]
            guard reach(item) else { XCTFail("No row " + row); continue }
            item.tap(); Thread.sleep(forTimeInterval: 1)
            through((native ? "j" : theme + "-j") + row.replacingOccurrences(of: "jellyspace-", with: ""), most: native ? 3 : 1); if native { toTop(); turnSwitches(row) }; XCTAssertEqual(app.state, .runningForeground, row)
            if app.alerts.firstMatch.exists { app.alerts.firstMatch.buttons.element(boundBy: 0).tap() }
            back()
        }
    }

    private func fromHome(_ shortcut: String) {
        app.appTabBars.buttons["Home"].tap(); app.appTabBars.buttons["Home"].tap(); Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(reach(app.buttons[shortcut]), shortcut); app.buttons[shortcut].tap(); Thread.sleep(forTimeInterval: 1.5)
    }
    func testExploreAndCanvas() {
        open(["-theme", "native"])
        fromHome("explore-shortcut"); through("explore", most: 8)
        for more in ["explore-more-trending", "explore-more-loved", "explore-more-seasonal"] {
            toTop(); let arrow = app.buttons[more].firstMatch; guard reach(arrow) else { continue }
            arrow.tap(); Thread.sleep(forTimeInterval: 1.2); through(more, most: 1); back()
        }
        back(); fromHome("canvas-shortcut"); through("canvas", most: 3)
        for tab in ["shows", "lists"] { toTop(); let word = app.buttons["canvas-tab-" + tab]; if word.exists, word.isHittable { word.tap(); Thread.sleep(forTimeInterval: 1); through("canvas-" + tab, most: 2) } }
    }
    func testListsCalendarAndFavourites() {
        open(["-theme", "native"])
        app.appTabBars.buttons["Library"].tap(); Thread.sleep(forTimeInterval: 1)
        for word in ["movies", "shows", "anime"] { app.buttons["category-" + word].tap(); Thread.sleep(forTimeInterval: 0.6); look("lib-" + word) }
        app.buttons["category-all"].tap()
        let filters = app.buttons["library-filters"]; if filters.waitForExistence(timeout: 3) { filters.tap(); Thread.sleep(forTimeInterval: 1); look("lib-filters"); app.swipeDown(velocity: .fast); Thread.sleep(forTimeInterval: 0.8) }
        app.appTabBars.buttons["Home"].tap(); let hearts = app.buttons["All favourites"]
        if reach(hearts) {
            hearts.tap(); Thread.sleep(forTimeInterval: 1)
            for tab in ["shows", "cast", "character", "voice"] { let word = app.buttons["favourites-tab-" + tab]; if word.exists { word.tap(); Thread.sleep(forTimeInterval: 0.9); look("fav-" + tab) } }
            back()
        }
        app.appTabBars.buttons["Glance"].tap(); Thread.sleep(forTimeInterval: 0.8)
        for word in ["movies", "shows", "anime"] { app.buttons["category-" + word].firstMatch.tap(); Thread.sleep(forTimeInterval: 0.6); look("glance-" + word) }
    }
}
