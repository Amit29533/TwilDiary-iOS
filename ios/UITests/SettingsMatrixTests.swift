import XCTest

/// The pages redrawn in December 2026 with your own settings at their ends: poster sizes, ratings and names off, the Text
/// size slider, Design Lab's corners, badges and choices, other themes, JellySpace's poster choices and layouts.
/// (Owner, 25 Dec 2026: "there can be customization against those which can break".) Nothing may leave the screen, and
/// every page is photographed.
final class SettingsMatrixTests: PageTour {
    /// (As the app stores them: numbers and switches, not words.)
    private static func on(_ key: String, _ value: Bool) -> [String] { ["-" + key, value ? "<true/>" : "<false/>"] }
    private static func number(_ key: String, _ value: Double) -> [String] { ["-" + key, "<real>\(value)</real>"] }
    private static func whole(_ key: String, _ value: Int) -> [String] { ["-" + key, "<integer>\(value)</integer>"] }
    private static func text(_ scale: Double) -> [String] { on("textScale.followsSystem", false) + number("textScale.custom", scale) }
    private static func posters(shelf: Double, row: Double, small: Double, grid: Int) -> [String] {
        number("customise.posters.shelf", shelf) + number("customise.posters.row", row) + number("customise.posters.small", small) + whole("customise.posters.grid", grid)
    }
    private static func lab(_ badge: String, _ corners: String, _ match: String, _ on: String = "()") -> [String] { ["-designLab.badge", badge, "-designLab.corners", corners, "-designLab.match", match, "-designLab.on", on] }
    /// Everything as small, or as large, as the sliders go.
    static let smallest = ["-theme", "native"] + posters(shelf: 85, row: 55, small: 34, grid: 5) + text(0.8) + lab("hidden", "squarer", "hidden") + on("customise.posters.rating", false) + on("customise.posters.caption", false)
        + on("jellyspace.posters.counts", false) + on("jellyspace.posters.ticks", false) + on("jellyspace.posters.captions", false)
    static let largest = ["-theme", "native"] + posters(shelf: 180, row: 115, small: 72, grid: 2) + text(1.4)
        + lab("bottomLeft", "rounder", "inCaption", "(homeHeaderLeft, heroTrack, groupedRecent, lastWatchedTrack, glanceRows, parentalSeverity, personHero)")
    static let light = ["-theme", "native", "-nativeAppearance", "light"] + posters(shelf: 150, row: 100, small: 60, grid: 4) + text(1.2) + lab("topLeft", "rounder", "onPoster")

    /// The diary: Home, Library (both ways), Glance, a title and its episodes, Search, Statistics, Favourites.
    private func diary(_ mode: String, _ settings: [String]) {
        open(settings)
        app.appTabBars.buttons["Home"].tap(); look(mode + "-home-0"); for page in 1...4 { drag(); look(mode + "-home-\(page)") }
        app.appTabBars.buttons["Library"].tap(); Thread.sleep(forTimeInterval: 1); look(mode + "-library-0")
        let layout = app.buttons["library-layout"]; if layout.exists { layout.tap(); Thread.sleep(forTimeInterval: 0.8); look(mode + "-library-1"); layout.tap(); Thread.sleep(forTimeInterval: 0.6) }
        let title = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'title-'")).firstMatch
        if title.waitForExistence(timeout: 5) {
            title.tap(); XCTAssertTrue(app.staticTexts["title-hero-name"].waitForExistence(timeout: 8)); Thread.sleep(forTimeInterval: 1); look(mode + "-title-0")
            for page in 1...4 { drag(); look(mode + "-title-\(page)") }
            back()
        }
        app.appTabBars.buttons["Glance"].tap(); Thread.sleep(forTimeInterval: 1); look(mode + "-glance-0"); drag(); look(mode + "-glance-1")
    }
    private func diaryMore(_ mode: String, _ settings: [String]) {
        open(settings, ["--ui-sync-cards"])
        app.appTabBars.buttons["Search"].tap(); Thread.sleep(forTimeInterval: 1.2); look(mode + "-search-0"); drag(); look(mode + "-search-1"); drag(0.2, 0.9)
        let field = app.textFields["Search library and online"]
        if field.waitForExistence(timeout: 5) { field.tap(); field.typeText("Frieren\n"); Thread.sleep(forTimeInterval: 2); look(mode + "-search-2") }
        app.appTabBars.buttons["Profile"].tap(); Thread.sleep(forTimeInterval: 1); look(mode + "-profile")
        app.buttons["diary-sync-status"].firstMatch.waitAndTap(); Thread.sleep(forTimeInterval: 1); look(mode + "-sync-0"); drag(); look(mode + "-sync-1"); back()
        if !app.buttons["settings-statistics"].waitForExistence(timeout: 6) { back() }
        for _ in 0..<4 where !app.buttons["settings-statistics"].exists || !app.buttons["settings-statistics"].isHittable { app.swipeDown() }
        app.buttons["settings-statistics"].waitAndTap(); Thread.sleep(forTimeInterval: 1.2); look(mode + "-stats-0")
        for tab in ["overview", "habits", "taste", "library"] {
            let word = app.buttons.matching(NSPredicate(format: "identifier CONTAINS[c] 'stats' AND label ==[c] %@", tab)).firstMatch
            if word.exists, word.isHittable { word.tap(); Thread.sleep(forTimeInterval: 0.8); look(mode + "-stats-" + tab); drag(); look(mode + "-stats-" + tab + "-2"); drag(0.2, 0.9) }
        }
    }
    func testDiarySmallest() { diary("small", Self.smallest) }
    func testDiaryLargest() { diary("large", Self.largest) }
    func testDiaryLight() { diary("light", Self.light) }
    func testDiaryMoreSmallest() { diaryMore("small", Self.smallest) }
    func testDiaryMoreLargest() { diaryMore("large", Self.largest) }
    func testDiaryMoreLight() { diaryMore("light", Self.light) }

    /// A person, a voice actor and a character.
    func testPeopleSmallest() { people([("small", Self.smallest)]) }
    func testPeopleLargest() { people([("large", Self.largest)]) }
    func testPeopleLight() { people([("light", Self.light)]) }
    func testPeopleInOtherThemes() { people([("premiere", ["-theme", "premiere"]), ("jade", ["-theme", "jade"])]) }
    private func people(_ modes: [(String, [String])]) {
        for (mode, settings) in modes {
            for (kind, id) in [("cast", 990_005), ("voice", 991_001), ("character", 992_001)] where id != 992_001 || mode.count == 5 {
                app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--ui-profile-repairs", "--ui-profile-format=\(kind):\(id)"] + settings; app.launch()
                XCTAssertTrue(app.staticTexts[(kind == "cast" ? "person" : kind == "voice" ? "voice-actor" : "character") + "-name"].waitForExistence(timeout: 20), "\(mode) \(id)"); Thread.sleep(forTimeInterval: 1)
                look("\(mode)-\(id)-0"); drag(); look("\(mode)-\(id)-1"); drag(); look("\(mode)-\(id)-2")
            }
        }
    }

    // MARK: JellySpace (against the pretend server)

    private func jelly(_ mode: String, _ settings: [String]) throws {
        try space(settings)
        look(mode + "-js-home-0"); for page in 1...3 { drag(); look(mode + "-js-home-\(page)") }
        app.appTabBars.buttons["Library"].tap(); Thread.sleep(forTimeInterval: 2); look(mode + "-js-library")
        app.appTabBars.buttons["My List"].tap(); Thread.sleep(forTimeInterval: 1.5); look(mode + "-js-list")
        search("Severance"); look(mode + "-js-search")
        let show = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-title-' OR identifier BEGINSWITH 'jellyspace-item-'")).firstMatch
        show.waitAndTap(); Thread.sleep(forTimeInterval: 2.5); look(mode + "-js-show-0"); for page in 1...2 { drag(); look(mode + "-js-show-\(page)") }
    }
    func testJellySpaceSmallest() throws { try jelly("small", Self.smallest) }
    func testJellySpaceLargest() throws { try jelly("large", Self.largest) }
    func testJellySpaceLight() throws { try jelly("light", Self.light) }

    /// JellySpace's cast page: with everything, with long words, with only a name; and each layout of its titles.
    private func people(_ mode: String, _ settings: [String], _ names: [String]) throws {
        try space(settings)
        for (index, name) in names.enumerated() {
            if index > 0 { app.appTabBars.buttons["Search"].tap(); Thread.sleep(forTimeInterval: 0.5); app.appTabBars.buttons["Search"].tap() }
            search(name)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-person-' AND label CONTAINS %@", name)).firstMatch
            for _ in 0..<6 where !(row.exists && row.isHittable) { drag(0.6, 0.3) }
            row.waitAndTap()
            let heading = app.staticTexts["jellyspace-person-name"]
            XCTAssertTrue(heading.waitForExistence(timeout: 8), name); XCTAssertEqual(heading.label, name); Thread.sleep(forTimeInterval: 2)
            look("\(mode)-js-cast\(index)-0"); drag(); look("\(mode)-js-cast\(index)-1")
            XCTAssertTrue(app.descendants(matching: .any)["jellyspace-person-titles"].firstMatch.exists, name)
            back()
        }
    }
    func testJellySpaceCastPages() throws { try people("dark", ["-theme", "native"], ["Song Kang-ho", "Cillian Murphy", "Ana de Armas"]) }
    func testJellySpaceCastPagesSmallest() throws { try people("small", Self.smallest, ["Song Kang-ho", "Cillian Murphy"]) }
    func testJellySpaceCastPagesLargest() throws { try people("large", Self.largest, ["Song Kang-ho", "Cillian Murphy"]) }
    func testJellySpaceCastPagesLight() throws { try people("light", Self.light, ["Song Kang-ho"]) }

    /// The button still opens the diary's page of them, as the photo does; the bookmark and ••• are still there.
    func testFullProfileOpensTheDiarysPage() throws {
        try space(["-theme", "native"])
        var opened = false
        for name in ["Song Kang-ho", "Cillian Murphy", "Ana de Armas", "Zendaya"] where !opened {
            search(name)
            let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'jellyspace-person-' AND label CONTAINS %@", name)).firstMatch
            guard row.waitForExistence(timeout: 3) else { app.appTabBars.buttons["Search"].tap(); continue }
            row.tap(); XCTAssertTrue(app.staticTexts["jellyspace-person-name"].waitForExistence(timeout: 8)); Thread.sleep(forTimeInterval: 1.5)
            XCTAssertTrue(app.buttons["jellyspace-sort"].firstMatch.exists, "••• stays")
            let button = app.buttons["jellyspace-person-profile"]
            guard button.exists else { back(); app.appTabBars.buttons["Search"].tap(); continue }
            XCTAssertTrue(button.isHittable); XCTAssertEqual(button.label, "Full profile"); XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            button.tap(); XCTAssertTrue(app.staticTexts["person-name"].waitForExistence(timeout: 10), "The diary's page"); look("dark-js-profile"); back()
            XCTAssertTrue(app.staticTexts["jellyspace-person-name"].waitForExistence(timeout: 5)); app.buttons["jellyspace-person-photo"].tap()
            XCTAssertTrue(app.staticTexts["person-name"].waitForExistence(timeout: 10), "The photo opens it too"); opened = true
        }
        XCTAssertTrue(opened, "Someone on the server has a TMDB id")
    }
}
