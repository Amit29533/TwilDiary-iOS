import SwiftUI
import XCTest
@testable import TwilDiary

@MainActor final class JellyTouchTests: XCTestCase {
    func testAVerticalSwipeOnTheBarDoesNotSeek() {
        XCTAssertTrue(JellyTouch.leftBar(CGSize(width: 0, height: -215)))
        XCTAssertTrue(JellyTouch.leftBar(CGSize(width: 12, height: 60)))
    }
    func testTapsAndScrubsOnTheBarStillSeek() {
        XCTAssertFalse(JellyTouch.leftBar(.zero))
        XCTAssertFalse(JellyTouch.leftBar(CGSize(width: 3, height: 9)))
        XCTAssertFalse(JellyTouch.leftBar(CGSize(width: 200, height: -60)))
        XCTAssertFalse(JellyTouch.leftBar(CGSize(width: -90, height: 45)))
    }
    func testTheSecondTapOfADoubleTapDoesNotTurnTheLockBack() {
        XCTAssertTrue(JellyTouch.mayTurn(nil, at: 100))
        XCTAssertFalse(JellyTouch.mayTurn(100, at: 100.12))
        XCTAssertTrue(JellyTouch.mayTurn(100, at: 100.45))
    }
    /// The picture was busy: the second tap landed 0.12 s after the first and was handled a second later.
    func testATapHandledLateStillCountsFromWhenItLanded() {
        let late = JellyTouch.moment(touch: 100.12, used: 100, now: 101.2)
        XCTAssertEqual(late, 100.12)
        XCTAssertFalse(JellyTouch.mayTurn(100, at: late))
    }
    /// VoiceOver presses a button without touching it: that press counts from now, not from an old touch.
    func testAPressWithoutATouchCountsFromNow() {
        XCTAssertEqual(JellyTouch.moment(touch: 100, used: 100, now: 130), 130)
        XCTAssertEqual(JellyTouch.moment(touch: nil, used: nil, now: 130), 130)
        XCTAssertTrue(JellyTouch.mayTurn(100, at: 130))
    }
    func testTheWatchFollowsItsWindowAndTakesNothing() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let view = JellyTouchView(), window = UIWindow(windowScene: scene)
        window.addSubview(view)
        XCTAssertTrue(view.watch.view === window)
        XCTAssertFalse(view.watch.cancelsTouchesInView)
        XCTAssertFalse(view.watch.canPrevent(UITapGestureRecognizer()))
        XCTAssertFalse(view.watch.canBePrevented(by: UIPanGestureRecognizer()))
        view.removeFromSuperview()
        XCTAssertNil(view.watch.view)
    }

    /// The player redraws every second: a menu whose choices are the same isn't drawn again, from the
    /// first moment (SwiftUI's own check only starts to hold a while after a launch).
    func testAMenuIsOnlyDrawnAgainWhenItChanges() async throws {
        let ticks = SteadyTicks(), drawn = SteadyCount()
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: SteadyHost(ticks: ticks, drawn: drawn))
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawn.values, [0])
        for _ in 1...12 { ticks.tick += 1; window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertGreaterThanOrEqual(drawn.hosts, 12, "The host has to redraw for this to mean anything")
        XCTAssertEqual(drawn.values, [0])
        ticks.choice = 1; window.layoutIfNeeded(); try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(drawn.values, [0, 1], "A real change shows")
    }
}

@MainActor @Observable private final class SteadyTicks { var tick = 0; var choice = 0 }
@MainActor private final class SteadyCount { var values: [Int] = []; var hosts = 0 }
private struct SteadyHost: View {
    let ticks: SteadyTicks, drawn: SteadyCount
    var body: some View {
        let tick = ticks.tick
        let _ = drawn.hosts += 1
        SteadyProbe(choice: ticks.choice, drawn: drawn, pick: { _ = tick }).steady()
    }
}
private struct SteadyProbe: View, Equatable {
    let choice: Int, drawn: SteadyCount, pick: () -> Void
    nonisolated static func == (lhs: SteadyProbe, rhs: SteadyProbe) -> Bool { lhs.choice == rhs.choice }
    var body: some View {
        let _ = drawn.values.append(choice)
        Text(String(choice))
    }
}
