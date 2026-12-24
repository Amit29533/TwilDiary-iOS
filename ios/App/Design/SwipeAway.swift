import SwiftUI
import UIKit

/// A card swiped left or right to delete it (owner's drawing, 24 December 2026): red with a bin behind it.
/// Let go past about a third of its width, or flicked, it goes; a shorter swipe rests open on the bin.
/// `asks`: it waits there while the page asks first. The cards sit in a plain stack, not a List, so this is
/// its own; a swipe from the screen's edge still goes back a page.
struct SwipeAway: ViewModifier {
    let id: String
    var corner: CGFloat = 26
    var enabled = true
    let asks: Bool
    /// The card resting open: one at a time.
    @Binding var open: String?
    let delete: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var from: CGFloat = 0
    @State private var width: CGFloat = 360
    private static let rest: CGFloat = 84

    enum End: Equatable { case close, rest, delete }
    /// What letting go does.
    static func end(offset: CGFloat, velocity: CGFloat, width: CGFloat) -> End {
        let flicked = abs(velocity) > 900 && velocity * offset > 0 && abs(offset) > 40
        if abs(offset) > max(110, width * 0.34) || flicked { return .delete }
        return abs(offset) > 44 && velocity * offset > -40_000 ? .rest : .close
    }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background { if offset != 0 { behind } }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(SwipeAwayPan(enabled: enabled) { state in
                switch state {
                case .began: from = offset; if open != id { open = nil }
                case .moved(let x): offset = from + x
                case .ended(let velocity): letGo(velocity)
                case .cancelled: settle(open == id ? (offset < 0 ? -Self.rest : Self.rest) : 0)
                }
            })
            .onChange(of: open) { _, now in if now != id, offset != 0 { settle(0) } }
            .accessibilityAction(named: "Delete") { if enabled { delete() } }
    }
    private var behind: some View {
        let ready = Self.end(offset: offset, velocity: 0, width: width) == .delete
        return RoundedRectangle(cornerRadius: corner, style: .continuous).fill(Color(uiColor: .systemRed))
            .overlay(alignment: offset > 0 ? .leading : .trailing) {
                // Only what shows of the red: under the card itself it isn't a button.
                Button { go() } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill").font(.app(size: 19, weight: .semibold))
                        Text("Delete").font(.app(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white).scaleEffect(ready && !reduceMotion ? 1.14 : 1).animation(.snappy(duration: 0.2), value: ready)
                    .frame(width: Self.rest).frame(maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!enabled).accessibilityHidden(open != id).accessibilityLabel("Delete").accessibilityIdentifier("swipe-delete")
            }
    }
    private func settle(_ value: CGFloat) { withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { offset = value } }
    private func letGo(_ velocity: CGFloat) {
        switch Self.end(offset: offset, velocity: velocity, width: width) {
        case .delete: go()
        case .rest: open = id; settle(offset < 0 ? -Self.rest : Self.rest)
        case .close: if open == id { open = nil }; settle(0)
        }
    }
    private func go() {
        if asks { open = id; settle(offset < 0 ? -Self.rest : Self.rest); delete(); return }
        let away = (offset < 0 ? -1 : 1) * (width + 40)
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.18)) { offset = away } completion: {
            delete()
            // Still here after all (it couldn't be deleted): the card comes back.
            Task { try? await Task.sleep(for: .milliseconds(700)); if offset == away { settle(0) } }
        }
    }
}

/// A sideways pan on one card. Up and down stay the page's; a swipe that starts at the screen's edge stays
/// iOS's way back, and any other on the card is the card's (iOS's swipe back across a page waits for it).
private struct SwipeAwayPan: UIGestureRecognizerRepresentable {
    enum State { case began, moved(CGFloat), ended(CGFloat), cancelled }
    let enabled: Bool
    let changed: (State) -> Void
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }
    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { context.coordinator.enabled = enabled }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began: changed(.began)
        case .changed: changed(.moved(pan.translation(in: pan.view).x))
        case .ended: changed(.ended(pan.velocity(in: pan.view).x))
        case .cancelled, .failed: changed(.cancelled)
        default: break
        }
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var enabled = true
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard enabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            guard abs(velocity.x) > abs(velocity.y) * 1.4 else { return false }
            return pan.location(in: nil).x - pan.translation(in: nil).x > 24
        }
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            var responder: UIResponder? = recognizer.view
            while let current = responder {
                if let navigation = (current as? UINavigationController) ?? (current as? UIViewController)?.navigationController {
                    return other === navigation.interactiveContentPopGestureRecognizer
                }
                responder = current.next
            }
            return false
        }
    }
}
