import SwiftUI
import XCTest
@testable import TwilDiary

/// The tab on screen is always the tab the app thinks it is on, however quickly it's changed.
@MainActor final class NativeTabShellTests: XCTestCase {
    @Observable final class Choice { var tab = AppTab.home }
    private struct Shell: View {
        @Bindable var choice: Choice
        var body: some View {
            NativeTabShell(selection: $choice.tab, accent: .systemBlue, pageKey: "test", canPage: { _ in false }, onReselect: { _ in }) { tab in
                AnyView(Text(tab.label))
            }
        }
    }
    private func tabs(in view: UIView) -> UITabBarController? {
        var responder: UIResponder? = view
        while let current = responder { if let found = current as? UITabBarController { return found }; responder = current.next }
        for child in view.subviews { if let found = tabs(in: child) { return found } }
        return nil
    }
    func testQuickTabChangesEndOnTheLastOne() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let choice = Choice(), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Shell(choice: choice))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(400))
        let controller = try XCTUnwrap(tabs(in: window))
        for gap in [0, 30, 120, 250] {
            for tab in [AppTab.library, .search, .home, .glance] {
                choice.tab = tab
                try await Task.sleep(for: .milliseconds(gap))
            }
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertEqual(controller.selectedIndex, AppTab.allCases.firstIndex(of: .glance), "changes \(gap) ms apart")
            choice.tab = .home
            try await Task.sleep(for: .milliseconds(700))
            XCTAssertEqual(controller.selectedIndex, AppTab.allCases.firstIndex(of: .home))
        }
    }

    /// The bar follows the page's scroll, never jumps, and ends whole or slim (owner's recording, 25 Dec
    /// 2026: iOS's shrank in a blink and came back in one frame).
    func testTheBarFollowsTheScroll() {
        func frames(_ motion: inout SlimBarMotion, _ count: Int) -> [CGFloat] { (0..<count).map { _ in motion.step(1 / 60); return motion.shown } }
        // A slow scroll: in step with it.
        var slow = SlimBarMotion(), biggest: CGFloat = 0, last: CGFloat = 0
        for _ in 0..<45 { slow.scrolled(by: 2, atTop: false); slow.step(1 / 60); biggest = max(biggest, slow.shown - last); last = slow.shown }
        XCTAssertGreaterThan(last, 0.7); XCTAssertLessThan(biggest, 0.06)
        // A hard flick, a whole screen in a frame: it still takes its time, and never goes past slim.
        var flick = SlimBarMotion(); flick.scrolled(by: 800, atTop: false)
        let down = frames(&flick, 60)
        XCTAssertLessThan(down[0], 0.1); XCTAssertLessThan(zip(down, [0] + down).map { $0 - $1 }.max() ?? 1, 0.12)
        XCTAssertEqual(down, down.sorted(), "it never goes back on itself"); XCTAssertEqual(down.last, 1); XCTAssertTrue(flick.resting)
        // Back up, the same.
        flick.scrolled(by: -800, atTop: false)
        let up = frames(&flick, 60)
        XCTAssertGreaterThan(up[0], 0.9); XCTAssertEqual(up, up.sorted(by: >)); XCTAssertEqual(up.last, 0)
        // At the page's top it's whole, however it got there.
        flick.scrolled(by: 60, atTop: false); flick.scrolled(by: -1, atTop: true); XCTAssertEqual(flick.goal, 0)
        // Let go part of the way: the nearer size.
        var part = SlimBarMotion(); part.scrolled(by: 30, atTop: false); XCTAssertFalse(part.goal == 0); part.rest(); XCTAssertEqual(part.goal, 0)
        part.scrolled(by: 60, atTop: false); part.rest(); XCTAssertEqual(part.goal, 1)
        // A frame that comes late lands in the same place.
        var late = SlimBarMotion(), steady = SlimBarMotion(); late.scrolled(by: 90, atTop: false); steady.scrolled(by: 90, atTop: false)
        late.step(0.05); for _ in 0..<5 { steady.step(0.01) }
        XCTAssertEqual(late.shown, steady.shown, accuracy: 0.001)
    }

    /// iOS's bar kept 83 points free at the bottom; so does this one, whole or slim.
    func testTheBarsSizes() {
        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        XCTAssertEqual(SlimBarSize.inset(safeBottom: 34), 83)
        XCTAssertEqual(SlimBarSize.frame(in: screen, safeBottom: 34, tabs: 5, slim: 0), CGRect(x: 21, y: 791, width: 360, height: 62))
        XCTAssertEqual(SlimBarSize.frame(in: screen, safeBottom: 34, tabs: 5, slim: 1), CGRect(x: 67, y: 811, width: 268, height: 46))
        // A small phone with a Home button, and four tabs (Glance hidden).
        let small = SlimBarSize.frame(in: CGRect(x: 0, y: 0, width: 375, height: 667), safeBottom: 0, tabs: 4, slim: 0)
        XCTAssertEqual(small, CGRect(x: 21, y: 595, width: 333, height: 62))
        for slim in [0, 0.5, 1] as [CGFloat] { XCTAssertGreaterThanOrEqual((SlimBarSize.frame(in: screen, safeBottom: 34, tabs: 5, slim: slim).width - 8) / 5, 44, "each tab is still easy to tap") }
    }

    /// Pages keep the same room at the bottom, iOS's bar stays away, and the app's says what iOS's did.
    func testTheAppsBarIsTheOnlyOne() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let choice = Choice(), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Shell(choice: choice))
        window.isHidden = false
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(400))
        let controller = try XCTUnwrap(tabs(in: window) as? DiaryTabController), bar = controller.bar
        XCTAssertTrue(controller.isTabBarHidden)
        controller.setTabBarHidden(false, animated: false); XCTAssertTrue(controller.isTabBarHidden, "nothing brings iOS's back")
        let safe = controller.view.safeAreaInsets.bottom
        XCTAssertEqual(try XCTUnwrap(controller.selectedViewController).view.safeAreaInsets.bottom, SlimBarSize.inset(safeBottom: safe), accuracy: 0.5)
        XCTAssertTrue(controller.view.subviews.last === bar)
        let items = try XCTUnwrap(bar.accessibilityElements as? [SlimTabItem])
        XCTAssertEqual(items.map(\.accessibilityLabel), ["Home", "Library", "Glance", "Search", "Profile"])
        XCTAssertEqual(bar.accessibilityTraits, .tabBar)
        items[1].sendActions(for: .touchUpInside)
        XCTAssertEqual(choice.tab, .library); XCTAssertEqual(controller.selectedIndex, 1)
        XCTAssertTrue(items[1].accessibilityTraits.contains(.selected)); XCTAssertFalse(items[0].accessibilityTraits.contains(.selected))
        bar.syncing = true; XCTAssertEqual(items[4].accessibilityValue, "Syncing")
        bar.syncing = false; XCTAssertNil(items[4].accessibilityValue)
    }

    /// Only a page's own list moves the bar, by how far down its content it is.
    func testWhichListMovesTheBar() {
        let list = UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 874)), screen = CGSize(width: 402, height: 874)
        list.contentInsetAdjustmentBehavior = .never
        XCTAssertFalse(SlimTabBar.isPage(list, in: screen), "nothing to scroll")
        list.contentSize = CGSize(width: 402, height: 2_000); XCTAssertTrue(SlimTabBar.isPage(list, in: screen))
        XCTAssertFalse(SlimTabBar.isPage(UIScrollView(frame: CGRect(x: 0, y: 0, width: 402, height: 200)), in: screen), "a shelf")
        list.contentOffset.y = 300; XCTAssertEqual(SlimTabBar.depth(of: list), 300)
        list.contentOffset.y = -80; XCTAssertEqual(SlimTabBar.depth(of: list), 0, "pulled down past its top")
        list.contentOffset.y = 1_300; XCTAssertEqual(SlimTabBar.depth(of: list), 1_126, "bouncing at its end")
    }

    /// Back on a page at its top, the whole bar; on one that's scrolled down it stays as it was.
    func testAPageAtItsTopIsKnown() {
        let page = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874)), list = UIScrollView(frame: page.bounds), row = UIScrollView(frame: CGRect(x: 0, y: 100, width: 402, height: 200))
        XCTAssertTrue(NativeNavigationAppearance.Controller.atTop(page), "nothing to scroll")
        list.contentSize = CGSize(width: 402, height: 3_000); page.addSubview(list); list.addSubview(row)
        XCTAssertTrue(NativeNavigationAppearance.Controller.atTop(page))
        row.contentOffset.y = 90; XCTAssertTrue(NativeNavigationAppearance.Controller.atTop(page), "a row in it doesn't count")
        list.contentOffset.y = 400; XCTAssertFalse(NativeNavigationAppearance.Controller.atTop(page))
    }
}
