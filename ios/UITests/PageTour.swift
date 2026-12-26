import XCTest

/// Opens the app and JellySpace, scrolls, and looks at a page: a picture of it, and nothing past the screen's sides.
@MainActor class PageTour: XCTestCase {
    var app: XCUIApplication!
    override func setUpWithError() throws { continueAfterFailure = true; executionTimeAllowance = 420 }

    func open(_ settings: [String], _ extra: [String] = []) {
        app = XCUIApplication(); app.launchArguments = ["--ui-testing", "--ui-design-data"] + settings + extra; recordStalls(); app.launch()
        XCTAssertTrue(app.appTabBars.buttons["Home"].waitForExistence(timeout: 30)); Thread.sleep(forTimeInterval: 1.5)
    }
    /// When it's asked for (STALL_LOG), the app notes each time its main thread took over 16 ms to answer.
    func recordStalls() {
        guard let log = ProcessInfo.processInfo.environment["STALL_LOG"], !log.isEmpty else { return }
        app.launchArguments.append("--ui-nav-timing"); app.launchEnvironment["STALL_LOG"] = log
    }
    func drag(_ from: CGFloat = 0.8, _ to: CGFloat = 0.2) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: from)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: to)), withVelocity: .fast, thenHoldForDuration: 0.2)
        Thread.sleep(forTimeInterval: 0.6)
    }
    func back() { app.navigationBars.buttons.element(boundBy: 0).tap(); Thread.sleep(forTimeInterval: 0.8) }

    /// A picture, and: no words or buttons past the screen's sides, unless they're in a row that goes sideways.
    func look(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picture.name = "sm-" + name; picture.lifetime = .keepAlways; add(picture)
        guard let page = try? app.snapshot() else { XCTFail(name + ": the app is gone"); return }
        let width = page.frame.width, height = page.frame.height
        var out: [String] = [], checked = 0
        func walk(_ item: any XCUIElementSnapshot, sideways: Bool) {
            let frame = item.frame, kind = item.elementType
            // A shelf: a scroll view (or its lazy row) far shorter than the page, or wider than it.
            let row = sideways || kind == .scrollView && frame.height < height * 0.62 || frame.width > width * 1.3
            if !row, kind == .staticText || kind == .button, !item.label.isEmpty, frame.width > 0, frame.height > 0, frame.maxY > 60, frame.minY < height - 20 {
                checked += 1
                if frame.minX < -1.5 || frame.maxX > width + 1.5 { out.append("“\(item.label.prefix(40))” \(Int(frame.minX))…\(Int(frame.maxX)) of \(Int(width))") }
            }
            for child in item.children { walk(child, sideways: row) }
        }
        walk(page, sideways: false)
        XCTAssertTrue(out.isEmpty, name + " leaves the screen: " + out.prefix(6).joined(separator: "; ")); XCTAssertGreaterThan(checked, 3, name)
    }


    // MARK: JellySpace (against the pretend server)

    static let server = ProcessInfo.processInfo.environment["JELLY_SERVER"] ?? "http://127.0.0.1:8097"
    func space(_ settings: [String]) throws {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var up = false
        URLSession.shared.dataTask(with: URLRequest(url: URL(string: Self.server + "/__reset")!, timeoutInterval: 6)) { _, response, _ in up = (response as? HTTPURLResponse)?.statusCode == 200; answer.signal() }.resume()
        _ = answer.wait(timeout: .now() + 8); try XCTSkipUnless(up, "No pretend Jellyfin server at " + Self.server)
        open(settings); app.appTabBars.buttons["Home"].tap(); app.buttons["random-pick-logo"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-settings"].waitForExistence(timeout: 10))
        guard app.buttons["jellyspace-connect"].firstMatch.waitForExistence(timeout: 2) else { Thread.sleep(forTimeInterval: 2); return }
        app.buttons["jellyspace-settings"].waitAndTap(); app.buttons["jellyspace-settings-connection"].waitAndTap(); app.buttons["jellyspace-add-server"].waitAndTap()
        let field = app.textFields["jellyspace-new-address"], key = app.secureTextFields["jellyspace-new-key"]
        field.waitAndTap(); field.typeText(Self.server); key.waitAndTap(); key.typeText("test-key"); app.buttons["jellyspace-new-save"].waitAndTap()
        XCTAssertTrue(app.buttons["jellyspace-server-Living Room"].waitForExistence(timeout: 10)); Thread.sleep(forTimeInterval: 1); back(); back(); Thread.sleep(forTimeInterval: 3)
    }
    func search(_ words: String) {
        app.appTabBars.buttons["Search"].waitAndTap(); let field = app.textFields["Search Jellyfin"].firstMatch
        field.waitAndTap(); XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 12))
        // (What was looked for before goes first.)
        let clear = app.buttons["Clear search"].firstMatch; if clear.exists { clear.tap() }
        field.typeText(words); Thread.sleep(forTimeInterval: 2)
    }
}
