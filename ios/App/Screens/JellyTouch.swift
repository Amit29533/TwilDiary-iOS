import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// What the player makes of a touch, apart from its views so it can be tested.
enum JellyTouch {
    /// A touch on the progress bar that went up or down rather than along it: a swipe that began on the
    /// bar by accident, or one taken back. It doesn't move the video.
    static func leftBar(_ moved: CGSize) -> Bool {
        let down = abs(moved.height), along = abs(moved.width)
        return down > 28 && down > along * 1.5
    }
    /// Lock and Unlock share one spot, so the second tap of a quick double tap landed on the other and
    /// undid the first. The other takes taps after this long, counted from when the fingers landed: a
    /// tap handled late (the picture busy) still belongs to its double tap.
    static let lockGap: TimeInterval = 0.45
    static func mayTurn(_ last: TimeInterval?, at moment: TimeInterval) -> Bool {
        guard let last else { return true }
        return moment - last >= lockGap
    }
    /// When a press was made: when its finger landed, or now for one without a new touch (VoiceOver).
    static func moment(touch: TimeInterval?, used: TimeInterval?, now: TimeInterval) -> TimeInterval {
        guard let touch, touch != used else { return now }
        return min(touch, now)
    }
}

/// Knows whether a finger is on the screen, buttons and bars included, and takes nothing from them: it
/// never recognizes. The controls stay put while one is down.
final class JellyFingerWatch: UIGestureRecognizer {
    /// `at`: when the touch landed or left, by the system's clock (`ProcessInfo.systemUptime`).
    var changed: ((_ down: Bool, _ at: TimeInterval) -> Void)?
    private var fingers: Set<UITouch> = []

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        let first = fingers.isEmpty
        fingers.formUnion(touches)
        if first { changed?(true, touches.map(\.timestamp).min() ?? ProcessInfo.processInfo.systemUptime) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches) }
    override func reset() { super.reset(); lifted(fingers) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    private func lifted(_ touches: Set<UITouch>) {
        guard !fingers.isEmpty else { return }
        fingers.subtract(touches)
        guard fingers.isEmpty else { return }
        changed?(false, touches.map(\.timestamp).max() ?? ProcessInfo.processInfo.systemUptime)
        if state == .possible { state = .failed }
    }
}

/// The player's touch area: the finger watch covers its whole window while it's on screen.
final class JellyTouchView: UIView {
    let watch = JellyFingerWatch()
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard watch.view !== window else { return }
        watch.view?.removeGestureRecognizer(watch)
        window?.addGestureRecognizer(watch)
    }
}
