import SwiftUI
import XCTest
@testable import TwilDiary

/// The clock on pages that are dark in light mode too: the window's first controller asks the tabs, and they answer white
/// while such a page is on screen (found 26 Dec 2026: black on black on a title's and a person's page).
@MainActor final class ClockInkTests: XCTestCase {
    func testTheFirstControllerAsksTheTabs() async throws {
        let tabs = DiaryTabController(), first = UIHostingController(rootView: Color.clear)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene); window.rootViewController = first; window.isHidden = false
        defer { window.isHidden = true }
        XCTAssertNil(first.childForStatusBarStyle, "SwiftUI's own asks nobody")
        first.addChild(tabs); first.view.addSubview(tabs.view); tabs.view.frame = first.view.bounds; tabs.didMove(toParent: first)
        ClockInk.answer(for: tabs)
        XCTAssertTrue(first.childForStatusBarStyle === tabs)
        XCTAssertEqual(tabs.preferredStatusBarStyle, .default)

        let page = UIHostingController(rootView: AnyView(ClockMark(white: true).frame(width: 40, height: 40)))
        tabs.addChild(page); tabs.view.addSubview(page.view); page.view.frame = tabs.view.bounds; page.didMove(toParent: tabs); page.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tabs.preferredStatusBarStyle, .lightContent, "A dark page on screen")
        page.rootView = AnyView(ClockMark(white: false).frame(width: 40, height: 40)); page.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(tabs.preferredStatusBarStyle, .default, "Its cover has scrolled away")
        page.rootView = AnyView(ClockMark(white: true).frame(width: 40, height: 40)); page.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200)); XCTAssertEqual(tabs.preferredStatusBarStyle, .lightContent)
        page.willMove(toParent: nil); page.view.removeFromSuperview(); page.removeFromParent()
        XCTAssertEqual(tabs.preferredStatusBarStyle, .default, "Gone")
        tabs.willMove(toParent: nil); tabs.view.removeFromSuperview(); tabs.removeFromParent()
        XCTAssertNil(first.childForStatusBarStyle, "No tabs in its window: nobody, as before")
    }
}
