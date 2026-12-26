import XCTest

/// Layout B on people and characters made to break it (`PersonCases`): everything too long, missing, odd or in another
/// script, in the usual size, the largest text, light mode and another theme. (Owner, 25 Dec 2026: "test against long
/// name, long hometown, long dates etc, other cases too".)
@MainActor final class PersonPageUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = true; executionTimeAllowance = 400 }

    private struct Case {
        let kind: String, id: Int, name: String, role: String
        /// The facts, by the end of their identifiers, in order; one alone is a line under the name.
        var facts: [String] = []
        var place: String? = nil
        var source: String? = nil
        var prefix: String { kind == "cast" ? "person" : kind == "voice" ? "voice-actor" : "character" }
        func fact(_ end: String) -> String { end == "watched" ? "voice-actor-watched" : prefix + "-" + end }
    }
    private static let cast: [Case] = [
        Case(kind: "cast", id: 990_001, name: "Krungthep Bovornsathit-Wannaphongphaisansakul na Ayutthaya", role: "Actress", facts: ["birthday", "deathday", "age"], place: "Isle of Anglesey", source: "Dr. Strangelove"),
        Case(kind: "cast", id: 990_002, name: "Cher", role: "Actress"),
        Case(kind: "cast", id: 990_003, name: "L", role: "Actor", facts: ["birthday", "age"], source: "Appears in Up"),
        Case(kind: "cast", id: 990_004, name: "Wolfeschlegelsteinhausenbergerdorffwelchevoralternwaren", role: "Actor", facts: ["birthday"], place: "Bergedorf"),
        Case(kind: "cast", id: 990_005, name: "Ben Kingsley", role: "Actor", facts: ["birthday", "age"], place: "Snainton, North Riding of Yorkshire, England, UK", source: "Voice of Snatcher in The Boxtrolls"),
        Case(kind: "cast", id: 990_006, name: "Helena Bonham Carter-Nolan Jr.", role: "Visual Effects Supervision", facts: ["birthday", "deathday", "age"], place: "London", source: "Director · Inception"),
        Case(kind: "cast", id: 990_007, name: "Arnold Schwarzenegger", role: "Actor", facts: ["birthday", "age"], place: "Donaudampfschifffahrtsgesellschaft", source: "Donaudampf"),
        Case(kind: "cast", id: 990_008, name: "محمد عبد الرحمن الشريف", role: "Actor", facts: ["birthday", "deathday", "age"], place: "مصر", source: "الرسالة")
    ]
    private static let anime: [Case] = [
        Case(kind: "voice", id: 991_001, name: "Karen Miyama", role: "Voice actress · 美山加恋", facts: ["birthday", "age", "career", "favourites", "height", "watched"], place: "Higashimurayama"),
        Case(kind: "voice", id: 991_002, name: "ศิริลักษณ์ ผ่องโชค-วิจิตรวาทการ", role: "Voice actor", facts: ["career", "favourites"], place: "Omiya (Currently Saitama)"),
        Case(kind: "voice", id: 991_003, name: "X", role: "Voice actor"),
        Case(kind: "voice", id: 991_004, name: "花澤香菜", role: "Voice actress", facts: ["birthday", "age", "career", "favourites"], place: "東京都"),
        Case(kind: "character", id: 992_001, name: "Sasuke Uchiha", role: "Character · うちはサスケ", facts: ["birthday", "age", "gender", "favourites", "height", "blood-type"], source: "From Boruto"),
        Case(kind: "character", id: 992_002, name: "Monkey D. Luffy", role: "Character"),
        Case(kind: "character", id: 992_003, name: "フリーレン・ザ・スレイヤー・オブ・デーモンズ", role: "Character", facts: ["gender"]),
        Case(kind: "character", id: 992_004, name: "Rudeus Greyrat of the Superd Village of the Demon Continent", role: "Character · ルーデウス・グレイラット", facts: ["birthday", "age", "gender", "favourites"]),
        Case(kind: "character", id: 992_005, name: "Momo Miyaura", role: "Character · 宮浦もも", facts: ["favourites"], source: "From A Letter to Momo")
    ]

    private func open(_ one: Case, _ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-profile-repairs", "--ui-profile-format=\(one.kind):\(one.id)"] + extra
        app.launch()
        XCTAssertTrue(app.buttons[one.prefix + "-favourite"].waitForExistence(timeout: 20), one.name)
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    private func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = name; picture.lifetime = .keepAlways; add(picture)
    }
    private func drag(_ app: XCUIApplication, _ from: CGFloat, _ to: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: from)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: to)), withVelocity: .fast, thenHoldForDuration: 0.2)
    }

    /// Everything is there, inside the page, under what comes before it, and nothing lies over anything else.
    private func check(_ one: Case, _ mode: String, large: Bool = false, extra: [String], pages: Int) {
        let app = open(one, extra), width = app.frame.width, what = "\(mode) \(one.id)"
        Thread.sleep(forTimeInterval: 0.6); shot("pp-\(mode)-\(one.id)-0")
        let photo = min(220, max(116, (width * 0.372).rounded())), left = large ? 12 : 14 + photo + 10, right = width - 12
        var lowest: CGFloat = 0
        func below(_ item: XCUIElement, _ part: String, limit: CGFloat) {
            guard item.exists else { XCTFail("\(what): no \(part)"); return }
            let frame = item.frame
            XCTAssertGreaterThanOrEqual(frame.minX, left, "\(what): \(part) beside the photo"); XCTAssertLessThanOrEqual(frame.maxX, limit, "\(what): \(part)")
            XCTAssertGreaterThanOrEqual(frame.minY, lowest - 9, "\(what): \(part) lies over what's above it"); XCTAssertGreaterThan(frame.height, 8, "\(what): \(part)")
            lowest = max(lowest, frame.maxY)
        }
        let name = app.staticTexts[one.prefix + "-name"], role = element(app, one.prefix + "-role")
        XCTAssertEqual(name.label, one.name, what); below(name, "name", limit: right)
        XCTAssertGreaterThan(name.frame.minY, app.buttons[one.prefix + "-favourite"].frame.maxY, "\(what): the name clears the bar")
        XCTAssertEqual(role.label, one.role, what); below(role, "role", limit: right)
        if let place = one.place {
            let item = element(app, one.prefix + (one.kind == "voice" && one.id != 991_001 ? "-hometown" : "-birthplace"))
            below(item, "place", limit: right); XCTAssertTrue(item.label.contains(place), "\(what): the whole place is read out: \(item.label)")
        } else { XCTAssertFalse(element(app, one.prefix + "-birthplace").exists || element(app, one.prefix + "-hometown").exists, what) }
        if one.facts.count == 1 { below(element(app, one.fact(one.facts[0])), "only fact", limit: right) }
        let source = app.buttons[one.kind == "cast" ? "person-source-role" : "character-source"]
        if let text = one.source {
            below(source, "source", limit: right + 1); XCTAssertTrue(source.label.contains(text), "\(what): \(source.label)"); XCTAssertGreaterThanOrEqual(source.frame.height, 43.5, "\(what): room for a finger")
        } else { XCTAssertFalse(source.exists, what) }
        if one.facts.count > 1 {
            // (With the largest text the card starts below the screen.)
            for _ in 0..<4 where !(element(app, one.fact(one.facts.last!)).isHittable) { drag(app, 0.7, 0.45) }
            let head = role.frame.maxY, frames = one.facts.map { element(app, one.fact($0)).frame }
            for (index, frame) in frames.enumerated() {
                let part = one.facts[index]
                XCTAssertTrue(element(app, one.fact(part)).exists, "\(what): no \(part)"); XCTAssertGreaterThan(frame.minY, head, "\(what): \(part)")
                XCTAssertGreaterThanOrEqual(frame.minX, 12, "\(what): \(part)"); XCTAssertLessThanOrEqual(frame.maxX, width - 12, "\(what): \(part)")
                for other in (index + 1)..<max(index + 1, frames.count) { XCTAssertFalse(frame.insetBy(dx: 1, dy: 1).intersects(frames[other]), "\(what): \(part) over \(one.facts[other])") }
            }
        } else if one.facts.isEmpty { XCTAssertFalse(element(app, one.fact("birthday")).exists || element(app, one.fact("favourites")).exists, what) }
        // No heading over nothing.
        XCTAssertFalse(app.staticTexts["No watches from these credits yet."].exists, what)
        for page in 1...max(1, pages) { drag(app, 0.82, 0.16); Thread.sleep(forTimeInterval: 0.5); shot("pp-\(mode)-\(one.id)-\(page)") }
        XCTAssertEqual(app.state, .runningForeground, what); XCTAssertTrue(app.buttons[one.prefix + "-favourite"].isHittable, "\(what): the heart stays")
        app.terminate()
    }
    private let native = ["-theme", "native"], largest = ["-theme", "native", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]

    func testCastFirstHalf() { for one in Self.cast.prefix(4) { check(one, "dark", extra: native, pages: one.id == 990_001 ? 3 : 1) } }
    func testCastSecondHalf() { for one in Self.cast.suffix(4) { check(one, "dark", extra: native, pages: one.id == 990_005 ? 3 : 1) } }
    func testVoiceActors() { for one in Self.anime.prefix(4) { check(one, "dark", extra: native, pages: one.id == 991_001 ? 4 : 1) } }
    func testCharacters() { for one in Self.anime.suffix(5) { check(one, "dark", extra: native, pages: one.id == 992_001 ? 3 : 1) } }
    func testLargestTextCast() { for one in Self.cast.prefix(5) { check(one, "large", large: true, extra: largest, pages: 2) } }
    func testLargestTextAnime() { for one in Self.anime where [991_001, 991_002, 992_001, 992_004, 992_005].contains(one.id) { check(one, "large", large: true, extra: largest, pages: 2) } }
    func testLightModeAndAnotherTheme() {
        for one in [Self.cast[4], Self.anime[0]] { check(one, "light", extra: native + ["-nativeAppearance", "light"], pages: 2) }
        for one in [Self.cast[0], Self.anime[4]] { check(one, "classic", extra: ["-theme", "twilight"], pages: 2) }
        // iPhone's text size a step up, short of the accessibility ones.
        for one in [Self.cast[4], Self.anime[4]] { check(one, "xxxl", extra: native + ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"], pages: 1) }
    }

    /// What can be tapped does what it says: More, the other names, the words, the arrow, Photos, and the line back.
    func testEverythingOnThePageOpens() {
        let app = open(Self.cast[4], native)
        func into(_ item: XCUIElement) {
            for _ in 0..<12 where !(item.exists && item.isHittable && item.frame.maxY < app.frame.height * 0.8) { drag(app, 0.7, 0.45) }
            XCTAssertTrue(item.isHittable, item.identifier)
        }
        let photos = app.buttons["person-photos"]; XCTAssertTrue(photos.isHittable); photos.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo of' OR label BEGINSWITH 'Photo from'")).firstMatch.waitForExistence(timeout: 5)); shot("pp-photos")
        app.navigationBars.buttons.element(boundBy: 0).tap(); XCTAssertTrue(app.buttons["person-favourite"].waitForExistence(timeout: 5))
        let more = app.buttons["Read the whole biography"]; into(more)
        XCTAssertGreaterThan(more.frame.minX, app.frame.width / 2, "At the end of the last line")
        more.tap(); XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5)); shot("pp-about"); app.navigationBars["About"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["About"].waitForNonExistence(timeout: 5))
        // Only the name the text above doesn't have; the awards in one line; the film on the server.
        let names = element(app, "profile-aliases"); XCTAssertTrue(names.exists); XCTAssertTrue(names.label.contains("Krishna")); XCTAssertFalse(names.label.contains("Sir"))
        let awards = element(app, "profile-awards"); XCTAssertEqual(awards.label, "Awards: Academy Award, Golden Globe, Emmy, BAFTA, Grammy")
        let server = app.buttons["person-jellyspace"]; into(server); XCTAssertTrue(server.label.contains("Schindler’s List") && server.label.contains("On your JellySpace server"), server.label)
        // Films first (there are more), then shows; the arrow follows the word, and the word is still chosen after it.
        let films = app.buttons["person-tab-movies"], shows = app.buttons["person-tab-shows"]; into(shows)
        XCTAssertTrue(films.isSelected); XCTAssertLessThan(films.frame.minX, shows.frame.minX); XCTAssertEqual(films.label, "Movies 151"); XCTAssertTrue(app.buttons["person-more-movies"].exists)
        shows.tap(); XCTAssertTrue(shows.isSelected); XCTAssertTrue(app.buttons["person-more-shows"].waitForExistence(timeout: 3)); XCTAssertFalse(app.buttons["person-more-movies"].exists); shot("pp-shows")
        app.buttons["person-more-shows"].tap(); XCTAssertTrue(app.staticTexts["person-filmography-heading"].waitForExistence(timeout: 8)); XCTAssertEqual(app.staticTexts["person-filmography-heading"].label, "Shows")
        app.navigationBars.buttons.element(boundBy: 0).tap(); XCTAssertTrue(shows.waitForExistence(timeout: 5)); XCTAssertTrue(shows.isSelected)
        // Back at the top: the heart, then the blue line leaves for where the page was opened.
        let heart = app.buttons["person-favourite"], source = app.buttons["person-source-role"]
        for _ in 0..<12 where !(source.isHittable) { drag(app, 0.3, 0.8) }
        let before = heart.label; heart.tap(); XCTAssertNotEqual(heart.label, before); heart.tap()
        source.tap(); XCTAssertTrue(heart.waitForNonExistence(timeout: 5), "The line goes back")
    }
    /// A voice actor's: sites in the middle of the page, each once, and characters first.
    func testAVoiceActorsSitesAndCharacters() {
        let app = open(Self.anime[0], native)
        let row = element(app, "profile-links-section"); XCTAssertTrue(row.waitForExistence(timeout: 5))
        for _ in 0..<4 where !(row.isHittable && row.frame.maxY < app.frame.height * 0.85) { drag(app, 0.7, 0.5) }
        let sites = app.links.matching(NSPredicate(format: "identifier BEGINSWITH 'profile-site-'")).allElementsBoundByIndex + app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'profile-site-'")).allElementsBoundByIndex
        XCTAssertEqual(sites.count, 14); let frames = sites.map(\.frame)
        for (index, frame) in frames.enumerated() {
            XCTAssertGreaterThanOrEqual(frame.minX, 12); XCTAssertLessThanOrEqual(frame.maxX, app.frame.width - 12); XCTAssertGreaterThanOrEqual(frame.width, 43.5); XCTAssertGreaterThanOrEqual(frame.height, 43.5)
            for other in frames[(index + 1)...] { XCTAssertFalse(frame.insetBy(dx: 1, dy: 1).intersects(other)) }
        }
        for (_, line) in Dictionary(grouping: frames, by: { $0.midY.rounded() }) {
            XCTAssertEqual((line.map(\.minX).min()! + line.map(\.maxX).max()!) / 2, app.frame.midX, accuracy: 1.5, "Each row in the middle")
        }
        let characters = app.buttons["person-tab-characters"]
        for _ in 0..<25 where !(characters.exists && characters.isHittable && characters.frame.maxY < app.frame.height * 0.8) { drag(app, 0.75, 0.35) }
        XCTAssertTrue(characters.isSelected); XCTAssertEqual(characters.label, "Characters 30"); XCTAssertTrue(app.buttons["voice-actor-characters-more"].exists)
        app.buttons["person-tab-movies"].tap(); XCTAssertTrue(app.buttons["person-more-movies"].waitForExistence(timeout: 3)); shot("pp-voice-movies")
    }
}
