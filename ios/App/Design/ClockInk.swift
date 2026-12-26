import SwiftUI
import UIKit

/// The clock and battery, white on the pages that are dark in light mode too: a title's or a person's page, and Home while
/// its cover is at the top. (They were black there, on black.) The pages live in the app's own tabs, where SwiftUI's way of
/// saying so (`toolbarColorScheme`) never reaches the window: iOS asks only the window's first controller, SwiftUI's own,
/// and that one asks none of its children. So it's made to ask the tabs, which answer for the page on screen.
@MainActor enum ClockInk {
    private static let marks = NSHashTable<ClockMarkView>.weakObjects()
    /// A page on screen asks for white.
    private(set) static var white = false
    /// The tabs, once they're in a window.
    private static weak var asked: UIViewController?
    private static var listening: ObjectIdentifier?

    /// The window's first controller asks `tabs` for the clock's colour from now on. (With no tabs in its window it
    /// asks nobody, as before.)
    static func answer(for tabs: UIViewController) {
        asked = tabs
        guard let first = tabs.viewIfLoaded?.window?.rootViewController, first !== tabs, let kind = object_getClass(first), listening != ObjectIdentifier(kind) else { return }
        listening = ObjectIdentifier(kind)
        let ask: @convention(block) (UIViewController) -> UIViewController? = { asking in
            MainActor.assumeIsolated { asked.flatMap { $0.viewIfLoaded?.window?.rootViewController === asking ? $0 : nil } }
        }
        class_replaceMethod(kind, #selector(getter: UIViewController.childForStatusBarStyle), imp_implementationWithBlock(ask), "@@:")
        first.setNeedsStatusBarAppearanceUpdate()
    }

    /// Back, the heart and ••• belong to a bar the pages share: dark glass over a dark page, not white signs on pale glass.
    /// Told as a page comes in (`NativeNavigationAppearance`), and by a mark that comes later than its page.
    static func dress(_ bar: UINavigationBar, for page: UIView) {
        let style: UIUserInterfaceStyle = marks.allObjects.contains { $0.wanted && $0.isDescendant(of: page) } ? .dark : .unspecified
        if bar.overrideUserInterfaceStyle != style { bar.overrideUserInterfaceStyle = style }
    }

    fileprivate static func settle(_ mark: ClockMarkView) {
        if mark.window == nil { marks.remove(mark) } else { marks.add(mark) }
        if mark.window != nil, let navigation = mark.navigation, let page = navigation.topViewController?.viewIfLoaded, mark.isDescendant(of: page) {
            dress(navigation.navigationBar, for: page)
        }
        let now = marks.allObjects.contains { $0.wanted && $0.window != nil }
        guard now != white else { return }
        white = now
        UIView.animate(withDuration: 0.2) { asked?.setNeedsStatusBarAppearanceUpdate() }
    }
}

/// Put behind a page: while it's on screen and `white`, so are the clock and battery.
struct ClockMark: UIViewRepresentable {
    let white: Bool
    func makeUIView(context: Context) -> ClockMarkView { let view = ClockMarkView(); view.wanted = white; return view }
    func updateUIView(_ view: ClockMarkView, context: Context) { if view.wanted != white { view.wanted = white } }
}

final class ClockMarkView: UIView {
    fileprivate var wanted = false { didSet { ClockInk.settle(self) } }
    init() { super.init(frame: .zero); isUserInteractionEnabled = false; isAccessibilityElement = false }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func didMoveToWindow() { super.didMoveToWindow(); ClockInk.settle(self) }
    fileprivate var navigation: UINavigationController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let navigation = (current as? UIViewController)?.navigationController { return navigation }
            responder = current.next
        }
        return nil
    }
}
