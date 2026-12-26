import XCTest
import UIKit

@MainActor final class ProfileFormattingUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func open(_ kind: String, _ id: Int, large: Bool = false, headerPattern: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-profile-repairs", "--ui-profile-format=\(kind):\(id)"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        if headerPattern { app.launchArguments.append("--ui-profile-header-pattern") }
        app.launchEnvironment["TZ"] = "Asia/Kolkata"
        app.launch()
        let favourite = kind == "cast" ? "person-favourite" : kind == "voice" ? "voice-actor-favourite" : "character-favourite"
        XCTAssertTrue(app.buttons[favourite].waitForExistence(timeout: 15))
        XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
        return app
    }
    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    private func reveal(_ item: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<20 {
            let header = app.navigationBars.firstMatch.frame.maxY + 8
            let bottom = min(app.frame.maxY - 20, app.appTabBars.firstMatch.frame.minY - 10)
            if item.exists && item.isHittable && item.frame.minY >= header && (item.frame.maxY <= bottom || item.frame.height > bottom - header) { break }
            let upward = !item.exists || item.frame.minY >= header
            let distance: CGFloat
            if !item.exists { distance = app.frame.height * 0.3 }
            else { distance = min(app.frame.height * 0.4, max(45, upward ? item.frame.maxY - bottom + 12 : header - item.frame.minY + 12)) }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? 0.75 : 0.3))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: upward ? -distance : distance)),
                        withVelocity: .slow, thenHoldForDuration: 0.35)
        }
        XCTAssertTrue(item.exists, item.identifier)
        XCTAssertTrue(item.isHittable, item.identifier)
        XCTAssertGreaterThanOrEqual(item.frame.minX, 12)
        XCTAssertLessThanOrEqual(item.frame.maxX, app.frame.width - 12)
    }
    /// The photo viewer's ••• stays open over the photo. (iOS 26 made a full-screen cover's
    /// content again as a menu opened in JellySpace's player: the menu went and it started over.)
    func testThePhotoViewersMenuStaysOpen() {
        let (app, poster) = posterFullScreen()
        let menu = app.buttons["photo-menu"], save = app.buttons["photo-save"]
        menu.waitAndTap()
        XCTAssertTrue(save.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1.5)
        XCTAssertTrue(save.exists, "The menu closed by itself")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.8)).tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 4)); XCTAssertTrue(menu.exists, "Back on the photo")
        app.buttons["photo-close"].waitAndTap()
        XCTAssertTrue(poster.waitForExistence(timeout: 5))
    }
    /// Pulled down, the photo goes and the page it was opened from is there.
    func testAPhotoPulledDownCloses() {
        let (app, poster) = posterFullScreen()
        let menu = app.buttons["photo-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 1)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "Photo viewer"; shot.lifetime = .keepAlways; add(shot)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)))
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5)); XCTAssertTrue(poster.waitForExistence(timeout: 5) && poster.isHittable)
    }
    /// A title's poster, held and then opened full screen.
    private func posterFullScreen() -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--ui-design-data"]
        app.launch()
        app.appTabBars.buttons["Home"].waitAndTap(timeout: 30)
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'progress-title-'")).firstMatch.waitAndTap()
        let poster = element(app, "title-hero-poster")
        XCTAssertTrue(poster.waitForExistence(timeout: 10)); poster.press(forDuration: 1.2)
        app.buttons["View full screen"].waitAndTap()
        return (app, poster)
    }
    /// One page per person: the role shows under the name, with no TMDB / AniList logo beside it.
    private func noHeaderLogo(_ app: XCUIApplication, role: String) {
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", role, role + " · ")).firstMatch.exists)
        XCTAssertFalse(app.buttons["person-tmdb"].exists)
        XCTAssertFalse(app.buttons["voice-actor-tmdb"].exists)
    }
    /// Layout B: the facts share the card under the header; Age follows Born, label before value.
    private func factPair(_ app: XCUIApplication, first: String, second: String, expectedLabel: String = "Born") {
        let a = element(app, first), b = element(app, second)
        reveal(a, in: app)
        XCTAssertTrue(b.exists)
        XCTAssertTrue(b.frame.minY > a.frame.minY || b.frame.minX > a.frame.minX, "Age comes after Born")
        XCTAssertGreaterThanOrEqual(a.frame.minX, 12); XCTAssertLessThanOrEqual(a.frame.maxX, app.frame.width - 12)
        XCTAssertTrue(a.label.hasPrefix(expectedLabel), "Fact labels must precede their values")
        XCTAssertTrue(b.label.hasPrefix("Age"))
    }
    private func capture(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func assertPortraitIsSharpBehindToolbar(_ app: XCUIApplication) {
        let shot = app.screenshot().image
        guard let image = shot.cgImage else { XCTFail("Missing header screenshot"); return }
        let scale = CGFloat(image.width) / app.frame.width
        let y = app.navigationBars.firstMatch.frame.midY
        var values: [Int] = []
        // This clear area lies between Back and the hidden compact name. The
        // alternating 4-point stripes should remain sharp beneath the toolbar.
        for x in 96..<128 {
            guard let pixel = image.cropping(to: CGRect(x: CGFloat(x) * scale, y: y * scale, width: 1, height: 1)) else { XCTFail("Missing header pixel"); return }
            var bytes = [UInt8](repeating: 0, count: 4)
            let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1)); return true
            }
            XCTAssertTrue(rendered); values.append(Int(bytes[0]))
        }
        XCTAssertGreaterThan((values.max() ?? 0) - (values.min() ?? 0), 100,
            "Portrait detail must remain sharp under the toolbar; hiding its background alone leaves iOS's scroll-edge blur")
    }
    func testPortraitStaysClearBehindPinnedControlsBeforeTheNameCollapses() {
        // (An actor with a page to scroll: one with a few titles fits the screen.)
        for (kind, id, prefix) in [("cast", 990005, "person"), ("character", 70069, "character"), ("voice", 100250, "voice-actor")] {
            let app = open(kind, id, headerPattern: true)
            let heart = app.buttons[prefix + "-favourite"], heartY = heart.frame.midY
            capture("Header pattern \(kind) initial portrait", app: app)
            assertPortraitIsSharpBehindToolbar(app)
            let hero = app.staticTexts[prefix + "-name"], initialHeroY = hero.frame.minY
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: app.frame.midX, dy: app.navigationBars.firstMatch.frame.maxY + 56))
            // End with the finger held still. A quick release adds momentum and
            // can fling the hero into the compact phase before pixel sampling.
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -21)),
                        withVelocity: XCUIGestureVelocity(rawValue: 35), thenHoldForDuration: 1)
            capture("Header pattern \(kind) partly scrolled portrait", app: app)
            // UIKit can retain the hidden principal item's accessibility wrapper.
            // Check the visible hero's position and actual pixels, not AX existence.
            XCTAssertGreaterThan(initialHeroY - hero.frame.minY, 8, "The partial-scroll capture must actually move the portrait")
            // The artwork-free header starts only 16 pt below the bar. After a
            // real scroll the whole name must still clear it without overlapping.
            XCTAssertGreaterThanOrEqual(hero.frame.minY, app.navigationBars.firstMatch.frame.maxY,
                                        "The expanded name must stay entirely below the toolbar")
            assertPortraitIsSharpBehindToolbar(app)
            XCTAssertEqual(heart.frame.midY, heartY, accuracy: 2)
            XCTAssertTrue(heart.isHittable)
            XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            app.terminate()
        }
    }
    /// Under the name, beside the photo: short to see, whole to hear.
    private func assertLocation(_ item: XCUIElement, value: String, in app: XCUIApplication) {
        reveal(item, in: app)
        XCTAssertTrue(item.label.contains(value), item.label)
        XCTAssertEqual(item.frame.minX, 14 + (app.frame.width * 0.372).rounded() + 14, accuracy: 2)
        XCTAssertLessThanOrEqual(item.frame.maxX, app.frame.width - 12)
    }

    func testCastProfilesKeepLocationsContextAliasesAndAgeAtDeath() {
        executionTimeAllowance = 180
        let actors = [(974169, "Rancho Mirage, California, USA"), (1134684, "Songpa, Seoul, South Korea"),
                      (172069, "Anderson, South Carolina, USA"), (1116334, "Chiba, Japan"), (1254672, "Saitama, Japan")]
        for (id, birthplace) in actors {
            let app = open("cast", id)
            noHeaderLogo(app, role: "Actor")
            assertLocation(element(app, "person-birthplace"), value: birthplace, in: app)
            factPair(app, first: "person-birthday", second: "person-age")
            if id == 974169 { XCTAssertTrue(app.buttons["person-source-role"].exists) }
            if id == 172069 { XCTAssertTrue(element(app, "person-age").label.contains("43")); XCTAssertTrue(element(app, "person-deathday").exists) }
            capture("Cast \(id) compact borderless facts and full location", app: app)
            let bio = element(app, "profile-biography"); reveal(bio, in: app)
            // More opens the whole biography in a sheet (the page itself never grows and jumps).
            XCTAssertTrue(app.buttons["Read the whole biography"].exists)
            app.buttons["Read the whole biography"].tap()
            XCTAssertTrue(app.navigationBars["About"].waitForExistence(timeout: 5))
            app.navigationBars["About"].buttons["Done"].tap()
            XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            app.terminate()
        }
    }
    func testCharacterProfilesPreserveRangesYearOnlyDatesAndNativeRelationships() {
        executionTimeAllowance = 200
        for (id, age) in [(70069, "17 (physically)"), (176754, "1000+"), (138100, "6 (self asserted)"), (12, "14-15")] {
            let app = open("character", id)
            noHeaderLogo(app, role: "Character")
            if id == 70069 || id == 12 { factPair(app, first: "character-birthday", second: "character-age", expectedLabel: id == 12 ? "Birth year" : "Birthday") }
            // AniList's page is still one tap away, with their other sites under the facts.
            XCTAssertTrue(element(app, "profile-site-https://anilist.co/character/\(id)").exists)
            let value = element(app, "character-age"); reveal(value, in: app)
            XCTAssertTrue(value.label.contains(age))
            if id == 12 { XCTAssertTrue(element(app, "character-birthday").label.contains("1900")) }
            if id == 176754 { XCTAssertFalse(element(app, "character-birthday").exists) }
            capture("Character \(id) freeform age and optional facts", app: app)
            let bio = element(app, "profile-biography"); reveal(bio, in: app)
            if id == 176754 { XCTAssertFalse(app.buttons["Read the whole biography"].exists, "Short biographies have no empty More control") }
            // Relatives sit in the "Family and relations" highlight (labels may be shown in capitals).
            if id == 138100 {
                let relations = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Relatives' OR label ==[c] 'Family and relations'")).firstMatch
                for _ in 0..<6 where !relations.exists { app.swipeUp() }
                XCTAssertTrue(relations.exists)
            }
            XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            app.terminate()
        }
    }
    func testVoiceProfilesSeparateLinksFactsCareerAndBiography() {
        executionTimeAllowance = 180
        let actors = [(100250, "Chiba Prefecture, Japan"), (119331, "Koshigaya, Saitama Prefecture, Japan"),
                      (95065, "Omiya (Currently Saitama), Saitama Prefecture, Japan"), (106787, "Saitama, Japan")]
        for (id, hometown) in actors {
            let app = open("voice", id)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Voice actor'")).firstMatch.exists)
            XCTAssertFalse(app.buttons["voice-actor-tmdb"].exists, "TMDB merges into this page; no separate profile")
            XCTAssertTrue(app.descendants(matching: .any)["voice-actor-watched"].label.contains("15 anime"))
            assertLocation(element(app, "voice-actor-hometown"), value: hometown, in: app)
            factPair(app, first: "voice-actor-birthday", second: "voice-actor-age")
            capture("Voice \(id) compact borderless facts and complete hometown", app: app)
            let links = element(app, "profile-links-section"); reveal(links, in: app)
            let bio = element(app, "voice-actor-biography"); reveal(bio, in: app)
            // Their sites are round buttons under the facts; About follows (layout B, 25 Dec 2026).
            XCTAssertLessThan(links.frame.minY, bio.frame.minY)
            XCTAssertFalse(bio.label.contains("Agency:"))
            XCTAssertFalse(bio.label.contains("Height:"))
            capture("Voice \(id) links separated from prose", app: app)
            XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            app.terminate()
        }
    }
    func testLargeTextStacksFactsAndKeepsHeartsPinnedAcrossProfileTypes() {
        executionTimeAllowance = 240
        for (kind, id, prefix) in [("cast", 974169, "person"), ("character", 70069, "character"), ("voice", 95065, "voice-actor")] {
            let app = open(kind, id, large: true)
            let heart = app.buttons[prefix + "-favourite"], heartY = heart.frame.midY
            let first = element(app, prefix + "-birthday"); reveal(first, in: app)
            let age = element(app, prefix + "-age"); reveal(age, in: app)
            XCTAssertFalse(age.frame.insetBy(dx: 1, dy: 1).intersects(first.frame)); XCTAssertTrue(age.frame.minY >= first.frame.maxY - 1 || age.frame.minX >= first.frame.maxX - 1)
            XCTAssertEqual(heart.frame.midY, heartY, accuracy: 2)
            XCTAssertTrue(heart.isHittable)
            XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            capture("Large text \(kind) facts and pinned heart", app: app)
            if kind != "cast" {
                let watched = app.buttons["profile-watched-frieren"]; reveal(watched, in: app)
                XCTAssertEqual(watched.frame.width, app.frame.width - 28, accuracy: 2, "Large-text credits use readable rows rather than narrow poster captions")
                capture("Large text \(kind) readable watched credit row", app: app)
                // Hit the empty trailing edge, beyond the artwork/text bounds
                // that excluded 53 points of the row in the failed candidate.
                let trailing = app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: app.frame.width - 18, dy: watched.frame.minY + 24))
                trailing.tap()
                let title = app.staticTexts["title-hero-name"]
                XCTAssertTrue(title.waitForExistence(timeout: 5), "The whole watched row opens its title")
                XCTAssertTrue(title.label.contains("Frieren"))
                XCTAssertEqual(app.appTabBars.count, 1, "Profile details keep the tab bar")
            }
            app.terminate()
        }
    }
}

/// A person's photos: each grows out of its tile and goes back in (owner's recording, 26 Dec 2026).
@MainActor final class PhotoGridTests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    func testAPhotoComesFromItsTileAndGoesBack() {
        let app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--ui-profile-repairs", "--ui-profile-format=cast:990005", "-theme", "native"]; app.launch()
        app.buttons["person-photos"].waitAndTap(timeout: 30)
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo of' OR label BEGINSWITH 'Photo from'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 8)); Thread.sleep(forTimeInterval: 1); let place = tile.frame
        let cross = app.buttons["photo-close"], middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // With ✕; pulled down slowly and let go; flicked.
        for way in 0..<3 {
            tile.tap(); XCTAssertTrue(cross.waitForExistence(timeout: 5), "opened, way \(way)"); Thread.sleep(forTimeInterval: 1.2)
            switch way {
            case 0: cross.tap()
            case 1: middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.75)), withVelocity: .slow, thenHoldForDuration: 0.2)
            default: middle.press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)), withVelocity: .fast, thenHoldForDuration: 0)
            }
            XCTAssertTrue(cross.waitForNonExistence(timeout: 4), "closed, way \(way)"); Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(tile.isHittable); XCTAssertEqual(tile.frame.minY, place.minY, accuracy: 1, "The grid hasn't moved")
        }
        // A small pull lets the photo spring back; swiped on to the next, that one goes into its own tile.
        tile.tap(); XCTAssertTrue(cross.waitForExistence(timeout: 5)); Thread.sleep(forTimeInterval: 0.8)
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56)), withVelocity: .slow, thenHoldForDuration: 0.4)
        Thread.sleep(forTimeInterval: 0.8); XCTAssertTrue(cross.isHittable, "Still open")
        app.swipeLeft(); Thread.sleep(forTimeInterval: 0.8); XCTAssertTrue(app.staticTexts["Photo 2 of 2"].exists || app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Photo 2 of'")).firstMatch.exists)
        cross.tap(); XCTAssertTrue(cross.waitForNonExistence(timeout: 4)); Thread.sleep(forTimeInterval: 0.6)
        XCTAssertTrue(tile.isHittable)
    }
}
