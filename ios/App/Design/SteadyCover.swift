import SwiftUI
import UIKit

/// A full-screen cover whose content is made once and stays until it closes.
///
/// `fullScreenCover` from a page in the app's tabs keeps its controller but makes what's in it again when
/// the screen turns, or when a menu opens in it (iOS 26). For JellySpace's player that meant a black
/// screen and the video from the start, with the menu gone. UIKit presents this one, so nothing makes
/// it again. The same slide up, `dismiss` and `onDismiss` as the system's. `still`: no slide either way
/// and the page stays in sight under it, for one that comes and goes by itself (the photo viewer).
/// `slides: false`: it's there at once, for one whose own turn sideways is the movement (Cines).
extension View {
    func steadyCover<Item: Identifiable, Cover: View>(item: Binding<Item?>, still: Bool = false, slides: Bool = true, onDismiss: @escaping () -> Void = {},
                                                      @ViewBuilder content: @escaping (Item) -> Cover) -> some View {
        modifier(SteadyCover(item: item, still: still, slides: slides && !still, onDismiss: onDismiss, cover: content))
    }
    func steadyCover<Cover: View>(isPresented: Binding<Bool>, still: Bool = false, slides: Bool = true, @ViewBuilder content: @escaping () -> Cover) -> some View {
        steadyCover(item: Binding<SteadyCoverShown?>(get: { isPresented.wrappedValue ? SteadyCoverShown() : nil },
                                                     set: { if $0 == nil { isPresented.wrappedValue = false } }), still: still, slides: slides) { _ in content() }
    }
}
extension EnvironmentValues {
    /// Closes a cover that doesn't slide, at once (`dismiss` slides it down whatever it's asked for).
    @Entry var closeCover: @MainActor () -> Void = {}
}
private struct SteadyCoverShown: Identifiable { let id = 0 }

private struct SteadyCover<Item: Identifiable, Cover: View>: ViewModifier {
    @Binding var item: Item?
    let still: Bool
    let slides: Bool
    let onDismiss: () -> Void
    let cover: (Item) -> Cover
    // What a page gets from the app around it, handed on: UIKit doesn't.
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var stage = SteadyCoverStage()

    func body(content: Content) -> some View {
        content.onChange(of: item?.id, initial: true) { _, _ in
            guard let item else { stage.close(); return }
            // This opening's own: one that was closing went on asking for a second, and closed the next too.
            let ticket = UUID(), place = SteadyCoverPlace()
            stage.open(AnyView(SteadyCoverScene(place: place) { cover(item) }
                .environment(store).environment(router).environment(\.locale, locale).dynamicTypeSize(textSize)
                .environment(\.closeCover, { [weak stage] in stage?.leave(ticket) })
                .tint(ThemeStore.accent).buttonBorderShape(.capsule)),
                ticket: ticket, place: place, still: still, slides: slides, closing: { self.item = nil }, closed: onDismiss)
        }
    }
}

/// The scene a cover is shown in (known once it's presented).
@MainActor final class SteadyCoverPlace {
    weak var scene: AnyObject?
    /// Picture in Picture's window is a scene of the app's too, and says it goes to the background as it closes.
    /// Taken for the app leaving, that turned mpv's picture off for good, its sound playing on (owner's recording,
    /// 25 Dec 2026).
    func isOwn(_ note: Notification) -> Bool { scene == nil || (note.object as? NSObject) === scene }
}

/// The app's coming and going, which a controller presented by UIKit isn't told as `scenePhase`.
struct SteadyCoverScene<Content: View>: View {
    let place: SteadyCoverPlace
    var center = NotificationCenter.default
    @ViewBuilder let content: () -> Content
    @State private var phase = ScenePhase.active
    var body: some View {
        content().environment(\.scenePhase, phase)
            .onReceive(center.publisher(for: UIScene.didActivateNotification)) { if place.isOwn($0) { phase = .active } }
            .onReceive(center.publisher(for: UIScene.willDeactivateNotification)) { if place.isOwn($0) { phase = .inactive } }
            .onReceive(center.publisher(for: UIScene.didEnterBackgroundNotification)) { if place.isOwn($0) { phase = .background } }
            .onReceive(center.publisher(for: UIScene.willEnterForegroundNotification)) { if place.isOwn($0) { phase = .inactive } }
    }
}

@MainActor private final class SteadyCoverStage {
    private weak var shown: SteadyCoverController?
    private var waiting: Task<Void, Never>?
    private var ticket: UUID?

    func open(_ content: AnyView, ticket: UUID, place: SteadyCoverPlace, still: Bool, slides: Bool, closing: @escaping () -> Void, closed: @escaping () -> Void) {
        waiting?.cancel()
        let next = SteadyCoverController(rootView: content)
        next.still = still
        next.slides = slides
        next.modalPresentationStyle = still ? .overFullScreen : .fullScreen
        next.modalPresentationCapturesStatusBarAppearance = true
        next.view.backgroundColor = still ? .clear : .black
        next.closing = closing
        next.closed = closed
        // Another one in its place: the first closes without a word to the page.
        if let shown { shown.closing = {}; shown.closed = {}; shown.dismiss(animated: false) }
        shown = next
        self.ticket = ticket
        // Just after SwiftUI's own update, not inside it; or, chosen in a menu or sheet that's still
        // closing, once that has gone (UIKit presents nothing over it).
        waiting = Task { [weak self] in
            for _ in 0..<120 {
                guard !Task.isCancelled, let self, self.shown === next else { return }
                if Self.present(next, place: place) { return }
                try? await Task.sleep(for: .milliseconds(25))
            }
            next.closing(); next.closed()
        }
    }
    /// Closed from inside, at once.
    func leave(_ ticket: UUID) {
        guard ticket == self.ticket, let shown, shown.presentingViewController != nil, !shown.isBeingDismissed else { return }
        shown.dismiss(animated: false)
    }
    /// The page let go of it (closed from inside, it's on its way already).
    func close() {
        waiting?.cancel()
        guard let shown, shown.presentingViewController != nil, !shown.isBeingDismissed else { return }
        shown.dismiss(animated: true)
    }
    private static func present(_ next: SteadyCoverController, place: SteadyCoverPlace) -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.windows.first(where: \.isKeyWindow)
        guard var top = window?.rootViewController else { return false }
        while let over = top.presentedViewController {
            // An open menu is a controller too, and takes what's over it along as it closes.
            guard !over.isBeingDismissed, !String(describing: type(of: over)).contains("ContextMenu") else { return false }
            top = over
        }
        guard !top.isBeingPresented else { return false }
        place.scene = window?.windowScene
        top.present(next, animated: next.slides)
        return true
    }
}

private final class SteadyCoverController: UIHostingController<AnyView> {
    var still = false
    var slides = true
    var closing: () -> Void = {}
    var closed: () -> Void = {}
    /// Going for good, and not only out of sight under something it opened.
    private var leaving: Bool { isBeingDismissed || presentingViewController == nil }

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        // Its own closing, not that of something it opened. The pages under it are all upright.
        if presentedViewController == nil { OrientationLock.leaving() }
        super.dismiss(animated: flag && (slides || presentedViewController != nil), completion: completion)
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if leaving { OrientationLock.leaving(); closing(); closing = {} }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard leaving else { return }
        closing(); closing = {}
        closed(); closed = {}
    }
}
