import SwiftUI
import XCTest
@testable import TwilDiary

/// A cover (the player) follows the scene it's in, and no other: Picture in Picture's window closing isn't the app
/// leaving. (It was taken for that, and mpv's picture stayed black. Owner, 25 Dec 2026.)
@MainActor final class SteadyCoverSceneTests: XCTestCase {
    private final class Heard { var phases: [ScenePhase] = [] }
    private struct Listener: View {
        let heard: Heard
        @Environment(\.scenePhase) private var phase
        var body: some View { Color.clear.onChange(of: phase, initial: true) { heard.phases.append(phase) } }
    }
    func testOnlyItsOwnSceneCounts() async throws {
        let center = NotificationCenter(), own = NSObject(), small = NSObject(), place = SteadyCoverPlace(), heard = Heard()
        place.scene = own
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene); window.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        window.rootViewController = UIHostingController(rootView: SteadyCoverScene(place: place, center: center) { Listener(heard: heard) }); window.isHidden = false
        defer { window.isHidden = true }
        func wait(for count: Int) async { for _ in 0..<100 where heard.phases.count < count { try? await Task.sleep(for: .milliseconds(20)) } }
        await wait(for: 1); XCTAssertEqual(heard.phases, [.active])
        for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] { center.post(name: name, object: small) }
        try await Task.sleep(for: .milliseconds(300)); XCTAssertEqual(heard.phases, [.active], "The small window closed")
        center.post(name: UIScene.didEnterBackgroundNotification, object: own); await wait(for: 2); XCTAssertEqual(heard.phases, [.active, .background], "The app left")
        center.post(name: UIScene.didActivateNotification, object: own); await wait(for: 3); XCTAssertEqual(heard.phases, [.active, .background, .active], "And came back")
    }
}
