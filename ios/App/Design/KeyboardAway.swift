import SwiftUI

/// Pages opened from a search, its keyboard still up. All the tabs make room for the keyboard, and a page opened then was
/// made for that smaller place: below where the keyboard had been it stayed black until the opening had ended, most of a
/// second (seen on film, 26 Dec 2026). So the keyboard goes first, at once, and the page opens a frame or two later.
@MainActor final class KeyboardAway: NSObject {
    static let shared = KeyboardAway()
    private var up = false
    private var gone = ContinuousClock.now.advanced(by: .seconds(-1))
    /// Long enough for the tabs to have their place back.
    private static let settle = Duration.milliseconds(40)

    /// (Made as the app starts, to hear of the first keyboard.)
    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(shown), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(hidden), name: UIResponder.keyboardWillHideNotification, object: nil)
    }
    @objc private func shown() { up = true }
    @objc private func hidden() { up = false; gone = .now }

    /// Away without its slide: a page is about to take its place.
    func hide() { UIView.performWithoutAnimation { _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) } }
    /// Opens a page: at once without a keyboard, else as soon as it has gone.
    func then(_ open: @escaping @MainActor () -> Void) {
        let was = up
        if was { hide() }
        guard was || ContinuousClock.now - gone < Self.settle else { open(); return }
        Task { @MainActor in try? await Task.sleep(for: Self.settle); open() }
    }
}

/// A link among search results. (iOS follows a `NavigationLink` the moment it's tapped, the keyboard still there.)
struct SearchLink<Value: Hashable, Label: View>: View {
    let value: Value
    @ViewBuilder var label: Label
    @Environment(AppRouter.self) private var router
    var body: some View { Button { router.push(value, tab: router.selectedTab) } label: { label } }
}
