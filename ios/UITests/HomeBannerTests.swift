import XCTest

/// Home's banner: in light mode its picture melts into the white page and its words are dark on it (it ended in a
/// black block with round corners); in dark mode it goes into black, as it always has.
@MainActor final class HomeBannerTests: PageTour {
    private var bannerFrame: CGRect { app.descendants(matching: .any)["continue-carousel"].firstMatch.frame }
    /// How light each point of a small patch of the screen is, 0 to 1, darkest first.
    private func patch(_ area: CGRect) -> [Double] {
        guard let image = XCUIScreen.main.screenshot().image.cgImage else { return [] }
        let scale = CGFloat(image.width) / app.frame.width, side = 24
        guard let part = image.cropping(to: CGRect(x: area.minX * scale, y: area.minY * scale, width: area.width * scale, height: area.height * scale)) else { return [] }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.interpolationQuality = .none
        context.draw(part, in: CGRect(x: 0, y: 0, width: side, height: side))
        var light: [Double] = []
        for at in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[at]) * 0.2126, green = Double(pixels[at + 1]) * 0.7152, blue = Double(pixels[at + 2]) * 0.0722
            light.append((red + green + blue) / 255)
        }
        return light.sorted()
    }
    private func check(_ label: String, light: Bool) {
        Thread.sleep(forTimeInterval: 1.2); look(label)
        let banner = bannerFrame, name = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'progress-title-'")).allElementsBoundByIndex.first { $0.isHittable }
        // Its last lines, at the screen's side, where the round corner was, and in the middle.
        let sides: [CGFloat] = [2, app.frame.midX - 60]
        for x in sides {
            let end = patch(CGRect(x: x, y: banner.maxY - 5, width: 6, height: 4)), below = patch(CGRect(x: x, y: banner.maxY + 6, width: 6, height: 4))
            guard let first = end.first, let last = end.last, let page = below.first else { XCTFail(label); return }
            if light { XCTAssertGreaterThan(first, 0.97, "\(label): white to its end at \(x)"); XCTAssertGreaterThan(page, 0.97, label) } else if x > 40 { XCTAssertLessThan(last, 0.04, "\(label): black to its end") }
        }
        guard let name else { XCTFail(label + ": no title"); return }
        let words = patch(name.frame)
        guard let ink = light ? words.first : words.last else { XCTFail(label); return }
        if light { XCTAssertLessThan(ink, 0.2, label + ": dark words"); XCTAssertGreaterThan(words[words.count / 2], 0.7, label + ": on a light ground") }
        else { XCTAssertGreaterThan(ink, 0.8, label + ": light words"); XCTAssertLessThan(words[words.count / 2], 0.3, label + ": on a dark ground") }
    }
    private func next() {
        let banner = bannerFrame, y = banner.midY / app.frame.height
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: y)).press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: y)))
    }
    private func home(light: Bool, _ settings: [String] = []) {
        open(["-theme", "native", "-nativeAppearance", light ? "light" : "dark"] + settings)
        app.appTabBars.buttons["Home"].tap(); XCTAssertTrue(app.descendants(matching: .any)["continue-carousel"].firstMatch.waitForExistence(timeout: 8))
    }
    private func walk(_ label: String, light: Bool, _ settings: [String] = []) {
        home(light: light, settings); check(label, light: light)
        for page in 2...4 { next(); check("\(label)-\(page)", light: light) }
    }
    func testInLightItMeltsIntoThePage() { walk("banner-light", light: true) }
    func testInDarkItIsAsItWas() { walk("banner-dark", light: false) }
    func testInLightWithTheLargestText() { walk("banner-light-large", light: true, ["-textScale.followsSystem", "<false/>", "-textScale.custom", "<real>1.4</real>"]) }
    /// Scrolled, pulled and come back to.
    func testInLightWhileItMoves() {
        home(light: true); Thread.sleep(forTimeInterval: 1.2)
        drag(0.75, 0.55); look("banner-light-scrolled"); drag(0.3, 0.7); drag(0.35, 0.75); check("banner-light-back", light: true)
        app.appTabBars.buttons["Library"].tap(); Thread.sleep(forTimeInterval: 0.6); app.appTabBars.buttons["Home"].tap(); check("banner-light-again", light: true)
    }
}
