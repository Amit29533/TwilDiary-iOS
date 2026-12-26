import SwiftUI
import UIKit
import TwilDiaryCore

/// The app's motion, on Apple's own named springs (owner's request: "follow Apple native animations"):
/// `.snappy` for things that move into place, a quick spring for a press, `.smooth` for content.
enum Motion {
    static var spring: Animation { .snappy }
    static var press: Animation { .spring(duration: 0.3, bounce: 0.25) }
    /// A press, going down or coming back up: a quick sink and a settle without bounce (a press
    /// isn't a flick, so it shouldn't overshoot). Owner's choice, now standard.
    static func pressMotion(pressed: Bool) -> Animation? {
        pressed ? .easeOut(duration: 0.15) : .spring(duration: 0.25, bounce: 0)
    }
    /// How far a press sinks.
    static func pressScale(_ scale: CGFloat) -> CGFloat { scale }
    /// `nil` under Reduce Motion, so changes simply appear.
    static func spring(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : spring }
    /// Apple's "smooth" curve (no bounce) for content that arrives or changes: a list replacing its
    /// loading placeholder, a merged profile section, a count ticking over.
    static var smooth: Animation { .smooth(duration: 0.35) }
    /// The coordinate space a category swipe measures in; rows that scroll sideways report their frame in it.
    static let swipeSpace = "category-swipe"
}

/// Sheet heights that follow their content: short text gets a short sheet, long text a tall one.
/// Capped below full screen, so the sheet stays on the system glass (the opaque full-height sheet
/// is what made text colours jump); longer content scrolls inside.
enum SheetFit {
    @MainActor static var maxHeight: CGFloat {
        // Closer to the top than about 110 points, iOS takes a sheet's glass away for one solid colour (a long
        // Community sheet came out green while a short one was see-through: owner's screenshot).
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.bounds.height ?? 800
        return min(screen * 0.88, screen - 130)
    }
    /// The room iOS adds under a sheet's asked-for height by itself (the home bar's): for a sheet whose content
    /// runs down into it.
    @MainActor static var foot: CGFloat { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow?.safeAreaInsets.bottom ?? 0 }
    /// `content` is the measured scroll content; `chrome` the title bar and bottom inset around it.
    @MainActor static func detent(_ content: CGFloat, chrome: CGFloat) -> PresentationDetent {
        .height(min(max(content, 160) + chrome, maxHeight))
    }
}

/// Changes to the content animate with `Motion.smooth` when `value` changes (never under Reduce Motion).
private struct SmoothChange<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View { content.animation(reduceMotion ? nil : Motion.smooth, value: value) }
}

/// A list/grid switch: the new layout fades in quickly instead of every card morphing from one
/// layout to the other (a morph of a whole collection read as busy, and it's tapped often). The
/// cards keep their identity, so loaded artwork and details stay.
private struct LayoutFade<Value: Equatable & Sendable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        if reduceMotion {
            content.transaction(value: value) { @Sendable change in change.animation = nil }
        } else {
            content.transaction(value: value) { @Sendable change in change.animation = nil }
                .keyframeAnimator(initialValue: 1.0, trigger: value) { view, opacity in view.opacity(opacity) } keyframes: { _ in
                    KeyframeTrack {
                        MoveKeyframe(0.2)
                        CubicKeyframe(1, duration: 0.22)
                    }
                }
        }
    }
}

/// Sideways shelves: cards ease in slightly as they scroll into view, as in Apple's own apps.
private struct ShelfTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        if reduceMotion { content } else {
            content.scrollTransition(.interactive, axis: .horizontal) { view, phase in
                view.scaleEffect(phase.isIdentity ? 1 : 0.94).opacity(phase.isIdentity ? 1 : 0.7)
            }
        }
    }
}

extension View {
    /// Animates this content's changes smoothly whenever `value` changes. Key it on a coarse state
    /// (loaded or not), not on every appended item, so long lists don't re-animate as they grow.
    func smoothChange<V: Equatable>(of value: V) -> some View { modifier(SmoothChange(value: value)) }
    /// For items in a sideways shelf.
    func shelfTransition() -> some View { modifier(ShelfTransition()) }
    /// For a collection a list/grid switch changes: it fades into the new layout when `value` changes.
    func layoutFade<V: Equatable & Sendable>(_ value: V) -> some View { modifier(LayoutFade(value: value)) }
    /// A sideways swipe moves between All, Movies, Shows and Anime; it never changes app tabs.
    /// `ignoring` is a sideways-scrolling row (in `Motion.swipeSpace`): drags that start there scroll it instead.
    func categorySwipe(_ selection: Binding<LibraryCategory>, enabled: Bool = true, ignoring exempt: CGRect = .null) -> some View {
        modifier(CategorySwipe(selection: selection, enabled: enabled, exempt: exempt))
    }
}

/// Cards and posters sink slightly under the finger and spring back.
struct SpringPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Pressed(configuration: configuration) }
    private struct Pressed: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            configuration.label.scaleEffect(configuration.isPressed && !reduceMotion ? Motion.pressScale(0.965) : 1)
                .animation(reduceMotion ? nil : Motion.pressMotion(pressed: configuration.isPressed), value: configuration.isPressed)
        }
    }
}
extension ButtonStyle where Self == SpringPressStyle {
    static var springPress: SpringPressStyle { SpringPressStyle() }
}

/// A side swipe moves to the next category. The page itself stays still (no rubber band, no
/// bounce): the cards swap in place and only the category pill slides, as a segmented control does.
private struct CategorySwipe: ViewModifier {
    @Binding var selection: LibraryCategory
    let enabled: Bool
    let exempt: CGRect
    func body(content: Content) -> some View {
        // The whole area takes the swipe, including the gaps around a short category's cards.
        content.contentShape(Rectangle()).coordinateSpace(.named(Motion.swipeSpace))
            .gesture(SidePan(enabled: enabled, exempt: exempt) { forward in
                if let next = neighbour(forward ? 1 : -1) { selection = next }
            })
    }
    private func neighbour(_ step: Int) -> LibraryCategory? {
        let all = LibraryCategory.allCases
        guard let index = all.firstIndex(of: selection), all.indices.contains(index + step) else { return nil }
        return all[index + step]
    }
}

/// A UIKit pan for side swipes. SwiftUI's drag gesture inside a scroll view competed with scrolling,
/// so a scroll could end as a tap on a poster. This one only begins when the finger moves
/// sideways; a vertical drag fails it at once and the scroll view keeps the touch, and it never
/// cancels or delays touches meant for the cards.
private struct SidePan: UIGestureRecognizerRepresentable {
    let enabled: Bool
    let exempt: CGRect
    let onSwipe: (_ forward: Bool) -> Void
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false; pan.delaysTouchesBegan = false; pan.delaysTouchesEnded = false
        return pan
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.enabled = enabled
    }
    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view)
        switch recognizer.state {
        case .began:
            // Where the finger first went down, in the same space as the exempt row's frame.
            let now = context.converter.location(in: .named(Motion.swipeSpace))
            context.coordinator.start = CGPoint(x: now.x - translation.x, y: now.y - translation.y)
        case .ended:
            guard abs(translation.x) > 64, abs(translation.x) > abs(translation.y) * 1.6,
                  !exempt.contains(context.coordinator.start) else { return }
            onSwipe(translation.x < 0)
        default: break
        }
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true
        var start = CGPoint.zero
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y) * 1.6
        }
        // Side by side with the scroll view and the cards' own buttons.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Shared by the cast gallery and JellySpace. Panning a zoomed image
/// or paging horizontally must never start a dismissal.
enum PhotoMotion {
    static let controls = Animation.easeInOut(duration: 0.2)
    static func opacity(_ progress: CGFloat) -> Double { 1 - Double(progress) * 0.8 }
    static func canBegin(zoom: CGFloat, minimum: CGFloat, velocity: CGPoint) -> Bool {
        zoom <= minimum + 0.01 && velocity.y > abs(velocity.x) * 1.3
    }
    static func shouldClose(distance: CGFloat, velocity: CGFloat) -> Bool {
        distance > 110 || (distance > 0 && velocity > 900)
    }
    /// `flies`: let go, it goes on down by itself. (Not in the viewer, which puts the photo back in its tile.)
    @MainActor static func pull(_ pan: UIPanGestureRecognizer, in scroll: UIScrollView,
                                target: UIView, flies: Bool = true, progress: (CGFloat) -> Void, close: () -> Void) {
        let delta = pan.translation(in: scroll.superview)
        let down = max(0, delta.y)
        let share = min(1, down / 320)
        let reduced = UIAccessibility.isReduceMotionEnabled
        switch pan.state {
        case .changed:
            let scale = reduced ? 1 : 1 - share * 0.12
            target.transform = CGAffineTransform(translationX: reduced ? 0 : delta.x * 0.4, y: down)
                .scaledBy(x: scale, y: scale)
            progress(share)
        case .ended, .cancelled, .failed:
            if pan.state == .ended, shouldClose(distance: down, velocity: pan.velocity(in: scroll.superview).y) {
                if flies, !reduced {
                    UIView.animate(withDuration: 0.2, delay: 0, options: .curveEaseIn) {
                        target.transform = CGAffineTransform(translationX: delta.x * 0.4, y: scroll.bounds.height)
                            .scaledBy(x: 0.88, y: 0.88)
                    }
                }
                close()
            } else {
                UIView.animate(withDuration: reduced ? 0 : 0.3, delay: 0, usingSpringWithDamping: 0.85,
                               initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    target.transform = .identity
                }
                progress(0)
            }
        default: break
        }
    }
}
