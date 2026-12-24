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

    /// The bar is brought back only when it's the small pill (a full-size one dipped and popped).
    func testOnlyASmallBarIsBroughtBack() {
        XCTAssertTrue(TabBarScrollUpRestorer.isSmall(widths: [48], strip: 402)); XCTAssertFalse(TabBarScrollUpRestorer.isSmall(widths: [360], strip: 402))
        XCTAssertFalse(TabBarScrollUpRestorer.isSmall(widths: [360, 48], strip: 402)); XCTAssertFalse(TabBarScrollUpRestorer.isSmall(widths: [], strip: 402)); XCTAssertFalse(TabBarScrollUpRestorer.isSmall(widths: [0], strip: 402))
        let bar = UITabBar(frame: CGRect(x: 0, y: 0, width: 402, height: 83)), full = UIView(frame: CGRect(x: 21, y: 0, width: 360, height: 62)), pill = UIView(frame: CGRect(x: 28, y: 7, width: 48, height: 48))
        for view in bar.subviews { view.isHidden = true }
        bar.addSubview(full); bar.addSubview(pill); pill.isHidden = true
        XCTAssertFalse(TabBarScrollUpRestorer.isSmall(bar)); full.isHidden = true; pill.isHidden = false; XCTAssertTrue(TabBarScrollUpRestorer.isSmall(bar))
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
