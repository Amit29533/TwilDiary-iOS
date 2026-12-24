import SwiftUI
import UIKit

/// Own the public UIKit tab-controller delegate instead of replacing SwiftUI's
/// private delegate. Each hosted NavigationStack remains alive between tabs.
@MainActor struct NativeTabShell: UIViewControllerRepresentable {
    @Binding var selection: AppTab
    let accent: UIColor
    /// Something is syncing: the Profile tab's icon turns a ring (as Cinopsys shows it).
    var syncing = false
    /// Every value `page` captures besides the observed store and router. Pages observe
    /// those themselves, so the five roots are rebuilt only when this key changes.
    let pageKey: String
    let canPage: @MainActor (AppTab) -> Bool
    let onReselect: @MainActor (AppTab) -> Void
    /// Native's now-watching bar above the tab bar (iOS's tab accessory); nil for none.
    var accessory: AnyView? = nil
    /// The tabs, in your order (Settings → Customise; Glance can be left out).
    var tabs: [AppTab] = AppTab.allCases
    /// Where JellySpace opens from (the star on Home), when that's on screen.
    var star: @MainActor () -> CGPoint? = { nil }
    let page: @MainActor (AppTab) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection, canPage: canPage, onReselect: onReselect) }
    func makeUIViewController(context: Context) -> UITabBarController {
        let controller = UITabBarController()
        controller.view.backgroundColor = ThemeStore.current.followsSystemAppearance ? .systemBackground : .black
        // Scrolling down shrinks the tab bar into a small pill; scrolling up (or a tap) brings it back.
        // UI tests keep it open so they can reach every tab, unless they ask for the real behaviour.
        let arguments = ProcessInfo.processInfo.arguments
        controller.tabBarMinimizeBehavior = arguments.contains("--ui-testing") && !arguments.contains("--ui-tabbar-minimize") ? .never : .onScrollDown
        let coordinator = context.coordinator
        coordinator.tabs = tabs
        controller.viewControllers = tabs.map { coordinator.host(for: $0, key: pageKey, page: page) }
        coordinator.controller = controller
        // iOS shrinks the bar on scroll down but only brings it back at the end of a page;
        // this brings it back as soon as you scroll up.
        if controller.tabBarMinimizeBehavior == .onScrollDown { coordinator.scrollUp.attach(to: controller) }
        controller.delegate = coordinator
        // No content swipe between tabs: a sideways swipe belongs to the page (All, Movies, Shows, Anime).
        controller.selectedIndex = tabs.firstIndex(of: selection) ?? 0
        controller.tabBar.tintColor = accent
        coordinator.showAccessory(accessory, in: controller, animated: false)
        return controller
    }
    func updateUIViewController(_ controller: UITabBarController, context: Context) {
        let coordinator = context.coordinator
        coordinator.selection = $selection; coordinator.canPage = canPage
        coordinator.onReselect = onReselect
        controller.tabBar.tintColor = accent
        controller.view.backgroundColor = ThemeStore.current.followsSystemAppearance ? .systemBackground : .black
        coordinator.showSync(syncing, in: controller, accent: accent)
        coordinator.showAccessory(accessory, in: controller, animated: true)
        // Your tab order changed (Settings → Customise), or JellySpace opened or closed (its own tabs):
        // the same pages, kept alive, in the new order.
        if coordinator.tabs != tabs {
            let entering = tabs.first?.inJellySpace == true, leaving = coordinator.tabs.first?.inJellySpace == true
            coordinator.tabs = tabs
            let change = {
                // (Its names change with its icons: "Glance" was still fading out under My List's icon.)
                UIView.performWithoutAnimation {
                    controller.setViewControllers(tabs.map { coordinator.host(for: $0, key: pageKey, page: page) }, animated: false)
                    controller.tabBar.layoutIfNeeded()
                }
                if !tabs.contains(selection), let first = tabs.first { Task { @MainActor in coordinator.selection.wrappedValue = first } }
                controller.selectedIndex = tabs.firstIndex(of: selection) ?? 0
            }
            if entering != leaving {
                // Out of the star, and back into it when Home is where you return.
                coordinator.cross(controller, entering: entering, star: entering || selection == .home ? star() : nil, change: change)
            } else { change() }
        }
        // Reassigning a root re-diffs that whole tab. Doing all five on every root update
        // (opening Surprise me, any state the root body read) rebuilt every screen. The tabs off the
        // bar (the diary's, while JellySpace is open) are drawn again as they come back.
        for tab in tabs { coordinator.refresh(tab, key: pageKey, page: page) }
        guard coordinator.interaction == nil, let index = tabs.firstIndex(of: selection), controller.selectedIndex != index else { return }
        // Asked for while the last change is still fading: it follows as soon as that ends (it was
        // dropped, and the app then believed it was on a tab it wasn't showing).
        if let running = controller.transitionCoordinator {
            running.animate(alongsideTransition: nil) { [weak coordinator] _ in MainActor.assumeIsolated { coordinator?.catchUp() } }
            return
        }
        // Only a jump asked for from inside a page lands here (Home's Up next or Stats, Profile's
        // Watchlist, a stat opening Library, Search): a tap on the bar has already switched. A short
        // cross-fade instead of a cut (owner's request); none with Reduce Motion or off screen.
        guard controller.view.window != nil, !UIAccessibility.isReduceMotionEnabled else { controller.selectedIndex = index; return }
        // Taps reach the page during the fade (UIKit ignores them on an animating view otherwise: the
        // tab just opened didn't answer for its first 0.3 s).
        UIView.transition(with: controller.view, duration: 0.3, options: [.transitionCrossDissolve, .allowAnimatedContent, .beginFromCurrentState, .allowUserInteraction]) {
            controller.selectedIndex = index
        }
    }
    static func dismantleUIViewController(_ controller: UITabBarController, coordinator: Coordinator) {
        controller.view.removeGestureRecognizer(coordinator.pan)
        coordinator.scrollUp.detach(from: controller)
        coordinator.stopSpinner()
        controller.delegate = nil
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate, UIGestureRecognizerDelegate {
        /// The tabs on the bar, in order, and each tab's page (kept when the order changes).
        var tabs: [AppTab] = AppTab.allCases
        private var hosts: [AppTab: UIHostingController<AnyView>] = [:]
        /// The `pageKey` each tab's page was last drawn for.
        private var rendered: [AppTab: String] = [:]
        func host(for tab: AppTab, key: String, page: @MainActor (AppTab) -> AnyView) -> UIHostingController<AnyView> {
            if let host = hosts[tab] { refresh(tab, key: key, page: page); return host }
            let host = UIHostingController(rootView: page(tab))
            host.view.backgroundColor = .clear
            host.tabBarItem = UITabBarItem(title: tab.label, image: tab.icon, selectedImage: tab.icon)
            host.tabBarItem.accessibilityIdentifier = "tab-" + tab.rawValue
            hosts[tab] = host; rendered[tab] = key
            return host
        }
        func refresh(_ tab: AppTab, key: String, page: @MainActor (AppTab) -> AnyView) {
            guard let host = hosts[tab], rendered[tab] != key else { return }
            rendered[tab] = key
            host.rootView = page(tab)
        }

        // MARK: Into JellySpace and out

        private weak var leftBehind: UIView?
        /// The tabs change under a picture of the old ones. Going in, a hole opens in that picture from
        /// the star until the new page is all there is; coming back, the picture closes into the star. A
        /// plain fade with Reduce Motion, or when the star isn't on screen.
        func cross(_ controller: UITabBarController, entering: Bool, star: CGPoint?, change: () -> Void) {
            leftBehind?.removeFromSuperview()
            guard let view = controller.view, view.window != nil, let old = view.snapshotView(afterScreenUpdates: false) else { change(); return }
            change()
            // The new page drawn before the picture over it opens, not a frame later.
            view.layoutIfNeeded()
            old.frame = view.bounds
            old.isUserInteractionEnabled = false
            view.addSubview(old)
            leftBehind = old
            let point = star.map { view.convert($0, from: nil) }
            guard !UIAccessibility.isReduceMotionEnabled, let point, view.bounds.contains(point) else {
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }
                return
            }
            let bounds = view.bounds
            let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                           CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
            let far = (corners.map { hypot($0.x - point.x, $0.y - point.y) }.max() ?? bounds.height) + 8
            func circle(_ radius: CGFloat) -> CGPath {
                let path = UIBezierPath(arcCenter: point, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
                // Going in, everything but the circle stays (even-odd); coming back, only the circle does.
                if entering { path.append(UIBezierPath(rect: bounds)) }
                return path.cgPath
            }
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.fillRule = entering ? .evenOdd : .nonZero
            mask.path = circle(entering ? far : 1)
            old.layer.mask = mask
            let duration = entering ? 0.5 : 0.42
            let grow = CABasicAnimation(keyPath: "path")
            grow.fromValue = circle(entering ? 20 : far)
            grow.toValue = circle(entering ? far : 1)
            grow.duration = duration
            grow.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            mask.add(grow, forKey: "open")
            Task { @MainActor [weak old] in
                try? await Task.sleep(for: .seconds(duration))
                old?.removeFromSuperview()
            }
        }
        /// Shows the chosen tab if a change was asked for during another one.
        func catchUp() {
            guard let controller, let index = tabs.firstIndex(of: selection.wrappedValue), controller.selectedIndex != index else { return }
            controller.selectedIndex = index
        }
        // MARK: Now watching (Native)

        private var accessoryHost: UIHostingController<AnyView>?
        /// Shows, updates or removes the bar above the tab bar.
        func showAccessory(_ content: AnyView?, in controller: UITabBarController, animated: Bool) {
            guard let content else {
                if controller.bottomAccessory != nil { controller.setBottomAccessory(nil, animated: animated) }
                accessoryHost = nil
                return
            }
            if let host = accessoryHost, controller.bottomAccessory != nil { host.rootView = content; return }
            let host = UIHostingController(rootView: content)
            host.view.backgroundColor = .clear
            host.sizingOptions = []
            accessoryHost = host
            controller.setBottomAccessory(UITabAccessory(contentView: host.view), animated: animated)
        }

        // MARK: Syncing ring on the Profile tab

        private var spinLink: CADisplayLink?
        private var spinFrames: (normal: [UIImage], selected: [UIImage]) = ([], [])
        private var spinIndex = 0
        private var spinStarted = Date.distantPast
        private var spinAccent: UIColor?
        private var spinStop: Task<Void, Never>?
        private weak var spinItem: UITabBarItem?
        private static let spinSteps = 24

        /// On: the ring turns (once a second). Off: it stays a moment at least, so a quick sync
        /// doesn't flicker, then the plain icon comes back.
        func showSync(_ on: Bool, in controller: UITabBarController, accent: UIColor) {
            // Profile's own page, also while JellySpace's tabs are on the bar.
            guard let host = hosts[.more] else { return }
            if on {
                spinStop?.cancel(); spinStop = nil
                guard spinLink == nil || spinAccent != accent else { return }
                startSpinner(host.tabBarItem, bar: controller.tabBar, accent: accent)
            } else if spinLink != nil, spinStop == nil {
                let wait = max(0, 0.9 - Date.now.timeIntervalSince(spinStarted))
                spinStop = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    self?.stopSpinner()
                }
            }
        }
        private func startSpinner(_ item: UITabBarItem, bar: UITabBar, accent: UIColor) {
            spinLink?.invalidate()
            let icon = UIColor.label.resolvedColor(with: bar.traitCollection)
            spinFrames = (Self.ringFrames(icon: icon, ring: accent), Self.ringFrames(icon: accent, ring: accent))
            spinItem = item; spinAccent = accent; spinIndex = 0; spinStarted = .now
            item.accessibilityValue = "Syncing"
            let link = CADisplayLink(target: self, selector: #selector(spinTick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 24)
            link.add(to: .main, forMode: .common)
            spinLink = link
            spinTick()
        }
        @objc private func spinTick() {
            guard let item = spinItem, !spinFrames.normal.isEmpty else { stopSpinner(); return }
            // A turn a second, whatever the frame rate.
            let step = Int(Date.now.timeIntervalSince(spinStarted) * Double(Self.spinSteps)) % Self.spinSteps
            guard step != spinIndex || item.image !== spinFrames.normal[step] else { return }
            spinIndex = step
            item.image = spinFrames.normal[step]
            item.selectedImage = spinFrames.selected[step]
        }
        func stopSpinner() {
            spinStop?.cancel(); spinStop = nil
            spinLink?.invalidate(); spinLink = nil
            if let item = spinItem {
                item.image = UIImage(systemName: AppTab.more.systemIcon)
                item.selectedImage = UIImage(systemName: AppTab.more.systemIcon)
                item.accessibilityValue = nil
            }
            spinItem = nil; spinAccent = nil; spinFrames = ([], [])
        }
        /// The Profile icon inside a faint ring, with an arc in the accent at each step of a turn.
        private static func ringFrames(icon: UIColor, ring: UIColor) -> [UIImage] {
            let side: CGFloat = 30, radius: CGFloat = 13.6
            let glyph = UIImage(systemName: AppTab.more.systemIcon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))?
                .withTintColor(icon, renderingMode: .alwaysOriginal)
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
            let center = CGPoint(x: side / 2, y: side / 2)
            return (0..<spinSteps).map { step in
                renderer.image { _ in
                    let track = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
                    track.lineWidth = 2; icon.withAlphaComponent(0.22).setStroke(); track.stroke()
                    let start = CGFloat(step) / CGFloat(spinSteps) * .pi * 2 - .pi / 2
                    let arc = UIBezierPath(arcCenter: center, radius: radius, startAngle: start, endAngle: start + .pi * 0.6, clockwise: true)
                    arc.lineWidth = 2.4; arc.lineCapStyle = .round; ring.setStroke(); arc.stroke()
                    if let glyph {
                        let size = glyph.size
                        glyph.draw(in: CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
                    }
                }.withRenderingMode(.alwaysOriginal)
            }
        }

        var selection: Binding<AppTab>
        var canPage: @MainActor (AppTab) -> Bool
        var onReselect: @MainActor (AppTab) -> Void
        weak var controller: UITabBarController?
        let scrollUp = TabBarScrollUpRestorer()
        var interaction: UIPercentDrivenInteractiveTransition?
        private var origin = 0
        private var target = 0
        private var direction: CGFloat = 1
        /// Swiping past the first or last tab bounces the page instead of failing.
        /// A failed pan would let the touch fall through to a row or menu button.
        private weak var edgePage: UIView?
        lazy var pan: UIPanGestureRecognizer = {
            let gesture = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
            gesture.maximumNumberOfTouches = 1
            gesture.cancelsTouchesInView = true
            gesture.delegate = self
            return gesture
        }()
        init(selection: Binding<AppTab>, canPage: @escaping @MainActor (AppTab) -> Bool, onReselect: @escaping @MainActor (AppTab) -> Void) {
            self.selection = selection; self.canPage = canPage; self.onReselect = onReselect
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let controller, interaction == nil, controller.transitionCoordinator == nil,
                  controller.presentedViewController == nil, !UIAccessibility.isVoiceOverRunning,
                  tabs.indices.contains(controller.selectedIndex), canPage(tabs[controller.selectedIndex]) else { return false }
            // Claim every deliberate horizontal swipe on a root page, including one
            // past either end (it bounces). Declining it would hand the delayed
            // touch to the control underneath, e.g. open a picker's menu.
            let velocity = pan.velocity(in: controller.view)
            return abs(velocity.x) > abs(velocity.y) * 1.5
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var ancestor = touch.view
            while let view = ancestor {
                // Child carousels, text editing, sliders and the native tab bar
                // keep their own recognizers. Vertical lists may page sideways.
                if view is UITabBar || view is UISlider || view is UISwitch || view is UITextField || view is UITextView { return false }
                // Only a real horizontal scroller owns the touch. A vertical list whose
                // content is a few points wider than the screen (glass button padding,
                // rounding) must still page between tabs.
                if let scroll = view as? UIScrollView, Self.scrollsSideways(scroll) { return false }
                if view === controller?.view { break }
                ancestor = view.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // More's list is 0.2 pt wider than its frame, so UIKit treats it as able
            // to scroll sideways and its pan claimed every horizontal swipe first.
            // A vertical list's pan now waits for the pager to decline; the pager
            // declines any non-horizontal drag at its first movement.
            guard let scroll = other.view as? UIScrollView, other === scroll.panGestureRecognizer else { return false }
            return !Self.scrollsSideways(scroll)
        }
        private static func scrollsSideways(_ scroll: UIScrollView) -> Bool {
            RootTabSwipe.isHorizontalScroller(contentWidth: scroll.contentSize.width, boundsWidth: scroll.bounds.width,
                                              bouncesHorizontally: scroll.alwaysBounceHorizontal, bouncesVertically: scroll.alwaysBounceVertical)
        }
        @objc private func track(_ gesture: UIPanGestureRecognizer) {
            guard let controller else { return }
            let width = max(1, controller.view.bounds.width)
            switch gesture.state {
            case .began:
                origin = controller.selectedIndex
                direction = gesture.velocity(in: controller.view).x < 0 ? 1 : -1
                target = origin + Int(direction)
                guard tabs.indices.contains(target) else {
                    edgePage = controller.selectedViewController?.view
                    return
                }
                let driver = UIPercentDrivenInteractiveTransition()
                driver.completionCurve = .easeOut
                interaction = driver
                controller.selectedIndex = target
            case .changed:
                if let page = edgePage {
                    guard !UIAccessibility.isReduceMotionEnabled else { return }
                    page.transform = CGAffineTransform(translationX: RootTabSwipe.edgeOffset(gesture.translation(in: controller.view).x, width: width), y: 0)
                    return
                }
                interaction?.update(min(1, max(0, -gesture.translation(in: controller.view).x * direction / width)))
            case .ended, .cancelled, .failed:
                if let page = edgePage {
                    edgePage = nil
                    guard page.transform != .identity else { return }
                    UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0,
                                   options: [.allowUserInteraction, .beginFromCurrentState]) { page.transform = .identity }
                    return
                }
                guard gesture.state == .ended else { interaction?.cancel(); return }
                let progress = max(0, -gesture.translation(in: controller.view).x * direction / width)
                let velocity = -gesture.velocity(in: controller.view).x * direction
                if RootTabSwipe.shouldFinish(progress: progress, velocity: velocity) { interaction?.finish() }
                else { interaction?.cancel() }
            default: break
            }
        }
        func tabBarController(_ tabBarController: UITabBarController, animationControllerForTransitionFrom fromVC: UIViewController, to toVC: UIViewController) -> (any UIViewControllerAnimatedTransitioning)? {
            guard interaction != nil else { return nil }
            return TabPageAnimator(direction: direction) { [weak self] completed in
                guard let self else { return }
                self.interaction = nil
                let index = completed ? self.target : self.origin
                if self.tabs.indices.contains(index) { self.selection.wrappedValue = self.tabs[index] }
            }
        }
        func tabBarController(_ tabBarController: UITabBarController, interactionControllerFor animationController: any UIViewControllerAnimatedTransitioning) -> (any UIViewControllerInteractiveTransitioning)? { interaction }
        /// JellySpace's Diary isn't a page: tapping it goes back to the diary.
        func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            guard let index = tabBarController.viewControllers?.firstIndex(of: viewController), tabs.indices.contains(index),
                  tabs[index] == .jellyDiary else { return true }
            onReselect(.jellyDiary)
            return false
        }
        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            guard interaction == nil, tabs.indices.contains(tabBarController.selectedIndex) else { return }
            let tab = tabs[tabBarController.selectedIndex]
            if selection.wrappedValue == tab { onReselect(tab) }
            else { selection.wrappedValue = tab }
        }
    }
}

@MainActor private final class TabPageAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    let direction: CGFloat
    let completion: @MainActor (Bool) -> Void
    init(direction: CGFloat, completion: @escaping @MainActor (Bool) -> Void) { self.direction = direction; self.completion = completion }
    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval { UIAccessibility.isReduceMotionEnabled ? 0.16 : 0.3 }
    func animateTransition(using context: any UIViewControllerContextTransitioning) {
        guard let from = context.view(forKey: .from), let to = context.view(forKey: .to), let target = context.viewController(forKey: .to) else {
            context.completeTransition(false); completion(false); return
        }
        let container = context.containerView
        to.frame = context.finalFrame(for: target)
        container.addSubview(to)
        let distance = container.bounds.width * direction
        to.transform = CGAffineTransform(translationX: distance, y: 0)
        UIView.animate(withDuration: transitionDuration(using: context), delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            from.transform = CGAffineTransform(translationX: -distance, y: 0)
            to.transform = .identity
        } completion: { _ in
            let completed = !context.transitionWasCancelled
            from.transform = .identity; to.transform = .identity
            if !completed { to.removeFromSuperview() }
            context.completeTransition(completed)
            self.completion(completed)
        }
    }
}

/// Whether the tab bar is the small button now, for what's drawn under it. iOS doesn't say: it keeps both bars
/// and hides one, so that's what is watched.
@MainActor @Observable final class TabBarSize {
    static let shared = TabBarSize()
    private(set) var small = false
    @ObservationIgnored private weak var bar: UITabBar?
    @ObservationIgnored private var parts: [ObjectIdentifier] = []
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []

    func watch(_ bar: UITabBar) { self.bar = bar; look() }
    func look() {
        guard let bar else { return }
        let now = bar.subviews.map(ObjectIdentifier.init)
        if now != parts {
            parts = now
            watching = bar.subviews.map { part in
                part.layer.observe(\.isHidden, options: [.new]) { _, _ in MainActor.assumeIsolated { TabBarSize.shared.look() } }
            }
        }
        let small = TabBarScrollUpRestorer.isSmall(bar)
        if self.small != small { self.small = small }
    }
}

/// Brings a shrunken tab bar back as soon as a page is dragged upward (content scrolling back
/// toward the top). It only watches: it never claims, delays or cancels a touch.
@MainActor final class TabBarScrollUpRestorer: NSObject, UIGestureRecognizerDelegate {
    private weak var controller: UITabBarController?
    private var restored = false
    /// Whether the bar is the small pill now: what shows of it is far narrower than the bar's own strip.
    /// (It was guessed from the finger having moved up. A page too short to scroll, another tab or a page
    /// opened in between left the guess wrong, and the full-size bar dipped and popped for nothing.)
    static func isSmall(_ bar: UITabBar) -> Bool {
        isSmall(widths: bar.subviews.filter { !$0.isHidden && $0.alpha > 0.01 }.map(\.bounds.width), strip: bar.bounds.width)
    }
    static func isSmall(widths: [CGFloat], strip: CGFloat) -> Bool { widths.max().map { $0 > 0 && $0 < strip * 0.5 } ?? false }
    private lazy var watcher: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer(target: self, action: #selector(track(_:)))
        gesture.cancelsTouchesInView = false
        gesture.delaysTouchesBegan = false
        gesture.delaysTouchesEnded = false
        gesture.delegate = self
        return gesture
    }()
    func attach(to controller: UITabBarController) {
        self.controller = controller
        controller.view.addGestureRecognizer(watcher)
        TabBarSize.shared.watch(controller.tabBar)
    }
    func detach(from controller: UITabBarController) { controller.view.removeGestureRecognizer(watcher) }
    /// The small bar whole again, growing from where it is, as when it's tapped. There's no "expand" call:
    /// switching shrinking off expands the bar, and it's back on at once for the next scroll down. (It used to
    /// be moved, made smaller and dimmed first: it jumped aside before it grew.)
    static func bringBack(in controller: UITabBarController) {
        let bar = controller.tabBar
        guard controller.tabBarMinimizeBehavior == .onScrollDown, isSmall(bar) else { return }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.2 : 0.42, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState]) {
            controller.tabBarMinimizeBehavior = .never
            // Only the bar is laid out here: laying out the controller's whole view did every page
            // under it at once (all of Explore's rows), mid-drag, and froze the scroll for 70-150 ms
            // at each turn near the bottom of a page.
            bar.layoutIfNeeded()
        } completion: { [weak controller] _ in
            controller?.tabBarMinimizeBehavior = .onScrollDown
        }
    }
    @objc private func track(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began: restored = false; TabBarSize.shared.look()
        case .ended, .cancelled: TabBarSize.shared.look()
        case .changed:
            guard !restored, let controller, controller.tabBarMinimizeBehavior == .onScrollDown else { return }
            let moved = gesture.translation(in: controller.view)
            // A finger moving down the screen scrolls the page up: a small bar comes back, once.
            guard moved.y > 24, moved.y > abs(moved.x) * 1.5, Self.isSmall(controller.tabBar) else { return }
            restored = true
            Self.bringBack(in: controller)
        default: break
        }
    }
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { false }
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool { false }
}
