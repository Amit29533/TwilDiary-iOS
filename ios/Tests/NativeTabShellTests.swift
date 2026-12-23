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
}
