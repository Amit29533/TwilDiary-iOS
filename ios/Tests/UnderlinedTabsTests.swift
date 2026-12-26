import SwiftUI
import XCTest
@testable import TwilDiary

/// The underlined words every page chooses with (owner, 25 Dec 2026).
@MainActor final class UnderlinedTabsTests: XCTestCase {
    private func tabs(_ names: [(String, Int?)]) -> UnderlinedTabs<String> {
        UnderlinedTabs(tabs: names.map { NativeSegment(value: $0.0, title: $0.0, id: $0.0, count: $0.1) }, selection: .constant(names[0].0))
    }
    private func width(_ names: [(String, Int?)], size: CGFloat, gap: CGFloat) -> CGFloat {
        UIHostingController(rootView: tabs(names).row(size: size, gap: gap)).sizeThatFits(in: CGSize(width: 5000, height: 500)).width
    }
    /// Nothing to scroll at the standard text size on a 393 pt wide phone.
    func testEveryPagesWordsFitAPhone() {
        let plain: [(String, [String], CGFloat)] = [
            ("Library", ["All", "Movies", "Shows", "Anime"], 365), ("Search", ["All", "Movies", "Shows", "Anime", "People"], 365), ("Canvas", ["Movies", "Shows", "Lists"], 365),
            ("Statistics", ["Overview", "Habits", "Taste", "Library"], 361), ("Favourites", ["Titles", "Cast", "Characters", "Voice actors"], 361), ("Calendar", ["Upcoming", "Missed", "Following", "Global"], 361)
        ]
        for (page, words, room) in plain { XCTAssertLessThanOrEqual(width(words.map { ($0, nil) }, size: 17, gap: 24), room, page) }
        XCTAssertLessThanOrEqual(width([("All", 54), ("Movies", 0), ("Shows", 10), ("Anime", 44)], size: 17, gap: 24), 365, "Glance")
        XCTAssertLessThanOrEqual(width(["Today", "Week", "Month", "90D", "Year", "All"].map { ($0, nil) }, size: 15, gap: 20), 325, "Watch time, inside its card")
        XCTAssertLessThanOrEqual(width([("All", 112), ("Watched", 100), ("To watch", 12)], size: 15, gap: 20), 361, "A season's episodes")
        XCTAssertLessThanOrEqual(width([("All", 42), ("Movies", 18), ("Shows", 12), ("Anime", 6), ("People", 12)], size: 15, gap: 14), 365, "Search with its counts")
    }
    /// A word is easy to hit (44 pt high at least, with the room around it) and its row starts at the page's margin.
    func testEachWordIsEasyToHit() {
        let row = tabs([("All", nil), ("Movies", nil)])
        let page = UIHostingController(rootView: row), small = UIHostingController(rootView: UnderlinedTabs(tabs: row.tabs, selection: .constant("All"), small: true))
        for host in [page.sizeThatFits(in: CGSize(width: 393, height: 500)), small.sizeThatFits(in: CGSize(width: 393, height: 500))] {
            XCTAssertEqual(host.width, 393, accuracy: 1, "As wide as its page, the words at the start"); XCTAssertGreaterThanOrEqual(host.height, 44); XCTAssertLessThan(host.height, 52)
        }
    }
    /// The shortest word inside a page still takes a tap in 44 points; something small does too, in the room it's drawn in.
    func testSmallThingsTakeATapInFortyFourPoints() {
        XCTAssertGreaterThanOrEqual(width([("All", nil)], size: 15, gap: 20) + 20, 44)
        for (across, down) in [(26.0, 32.0), (32, 32), (36, 36), (38, 38), (60, 50)] {
            let size = UIHostingController(rootView: Color.clear.frame(width: across, height: down).tapArea(across, down)).sizeThatFits(in: CGSize(width: 300, height: 300))
            XCTAssertEqual(size.width, across, accuracy: 0.5); XCTAssertEqual(size.height, down, accuracy: 0.5)
        }
    }
    /// White writing on a white cover, and black on a black one, read through JellySpace's shade: 4.5 to 1 at least.
    func testTheCoversShadeKeepsTheClockReadable() {
        func light(_ value: Double) -> Double { value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        let shaded = light(1 - JellyCoverShade.strength), lit = light(JellyCoverShade.strength)
        XCTAssertGreaterThanOrEqual(1.05 / (shaded + 0.05), 4.5, "Dark mode, a white cover"); XCTAssertGreaterThanOrEqual((lit + 0.05) / 0.05, 4.5, "Light mode, a black cover")
    }
    /// Too many or too large to fit: they scroll, no higher than they were.
    func testARowThatDoesNotFitScrolls() {
        let long = UIHostingController(rootView: tabs((1...12).map { number in ("Season " + String(number), Optional(number)) }))
        let size = long.sizeThatFits(in: CGSize(width: 393, height: 500))
        XCTAssertLessThanOrEqual(size.width, 393.5); XCTAssertGreaterThanOrEqual(size.height, 44); XCTAssertLessThan(size.height, 52)
    }
}
