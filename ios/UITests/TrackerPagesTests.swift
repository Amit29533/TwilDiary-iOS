import XCTest

/// Trakt, MDBList, WeTrakr, Simkl and AniList: each page signed out and signed in (made-up accounts), top to bottom.
@MainActor final class TrackerPagesTests: PageTour {
    private static let trackers = [("trakt", "Trakt"), ("mdblist", "MDBList"), ("wetrakr", "WeTrakr"), ("simkl", "Simkl"), ("anilist", "AniList")]
    private func connections() {
        app.appTabBars.buttons["Profile"].tap(); Thread.sleep(forTimeInterval: 0.8)
        let row = app.buttons["settings-connections"]
        for _ in 0..<12 where !row.isHittable { drag() }
        row.tap(); XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 6)); Thread.sleep(forTimeInterval: 0.6)
    }
    private func enter(_ id: String, _ name: String) {
        let row = app.buttons["settings-" + id]
        for _ in 0..<5 where !row.isHittable { drag(0.7, 0.4) }
        for _ in 0..<5 where !row.isHittable { drag(0.4, 0.8) }
        row.tap(); XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 6), name); Thread.sleep(forTimeInterval: 0.8)
    }
    /// The page's parts are in the same order on each: the account, how it compares, the options, signing out.
    private func inOrder(_ name: String) {
        guard let page = try? app.snapshot() else { XCTFail(name); return }
        var words: [(String, CGFloat)] = []
        func walk(_ item: any XCUIElementSnapshot) { if item.elementType == .staticText || item.elementType == .button, !item.label.isEmpty { words.append((item.label, item.frame.minY)) }; item.children.forEach(walk) }
        walk(page)
        func top(_ label: String) -> CGFloat? { words.first { $0.0.uppercased() == label.uppercased() }?.1 }
        let compared = top("Compared with your diary") ?? top("Sync"), options = top("Options"), out = top("Sign out of " + name)
        XCTAssertNotNil(compared, name + " says how it compares"); XCTAssertNotNil(options, name + " has options"); XCTAssertNotNil(out, name + " signs out")
        if let compared, let options, let out { XCTAssertLessThan(compared, options, name); XCTAssertLessThan(options, out, name) }
    }
    private func walk(_ label: String, _ settings: [String]) {
        open(settings, ["--ui-trackers"]); connections(); look(label + "-connections")
        for (id, name) in Self.trackers {
            enter(id, name); look("\(label)-\(id)"); inOrder(name)
            let kind = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Only in the diary, ' OR label BEGINSWITH 'Ratings, ' OR label BEGINSWITH 'Progress, status, score, '")).firstMatch
            if id == "wetrakr" || id == "anilist", kind.exists, kind.isHittable { kind.tap(); Thread.sleep(forTimeInterval: 0.6); look("\(label)-\(id)-opened"); kind.tap(); Thread.sleep(forTimeInterval: 0.4) }
            drag(0.8, 0.25); look("\(label)-\(id)-lower"); drag(0.8, 0.1); look("\(label)-\(id)-end"); back()
        }
    }
    func testSignedIn() { walk("tk", ["-theme", "native"]) }
    func testSignedInLight() { walk("tk-light", ["-theme", "native", "-nativeAppearance", "light"]) }
    func testSignedInLargest() { walk("tk-large", ["-theme", "native", "-textScale.followsSystem", "<false/>", "-textScale.custom", "<real>1.4</real>"]) }
    func testSignedInTwilight() { walk("tk-twilight", ["-theme", "twilight"]) }
    func testSignedOut() {
        open(["-theme", "native"]); connections(); look("tk-out-connections")
        for (id, name) in Self.trackers {
            enter(id, name); look("tk-out-" + id)
            XCTAssertTrue(app.staticTexts["Not signed in"].exists, name); XCTAssertTrue(app.buttons["Sign in"].firstMatch.isHittable, name)
            XCTAssertFalse(app.staticTexts["OPTIONS"].exists, name + ": nothing to choose before signing in")
            back()
        }
    }
    /// Switches turn and stay turned; the limits open; signing out asks first and leaves the page signed out.
    func testOptionsAndSigningOut() {
        open(["-theme", "native"], ["--ui-trackers"]); connections()
        for (id, name, toggle, out) in [("mdblist", "MDBList", "mdblist-enable-toggle", "mdblist-sign-out"), ("simkl", "Simkl", "simkl-saving", "simkl-remove"), ("anilist", "AniList", "anilist-sync-saving", "anilist-sync-remove")] {
            enter(id, name)
            let sends = app.switches[toggle].firstMatch
            for _ in 0..<4 where !sends.isHittable { drag(0.7, 0.4) }
            XCTAssertEqual(sends.value as? String, "1", name)
            sends.switches.firstMatch.exists ? sends.switches.firstMatch.tap() : sends.tap(); Thread.sleep(forTimeInterval: 0.6)
            XCTAssertEqual(sends.value as? String, "0", name + " stops sending")
            let leave = app.buttons[out]
            // (Clear of the tab bar: half under it, the tap is the bar's.)
            for _ in 0..<8 where !leave.isHittable || leave.frame.maxY > app.frame.height - 110 { drag(0.7, 0.4) }
            leave.tap(); let sure = app.buttons["Sign out"].firstMatch; XCTAssertTrue(sure.waitForExistence(timeout: 4), name + " asks first")
            // (Behind a question the page can't be read, only photographed.)
            let asked = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); asked.name = "sm-tk-leave-" + id; asked.lifetime = .keepAlways; add(asked)
            sure.tap(); XCTAssertTrue(app.staticTexts["Not signed in"].waitForExistence(timeout: 5), name + " is signed out"); look("tk-left-" + id)
            back()
        }
    }
}
