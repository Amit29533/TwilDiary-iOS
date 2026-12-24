import SwiftUI
import UIKit
import OSLog

/// SwiftUI onAppear can run during an interactive transition. Publish shell
/// visibility only once UIKit finishes presenting the owning destination.
@MainActor struct NativeNavigationAppearance: UIViewControllerRepresentable {
    let onPresented: @MainActor () -> Void
    let detail: Bool
    /// The tab's first page has no navigation bar (all but JellySpace's).
    let bareRoot: Bool
    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onPresented = onPresented
        controller.detail = detail
        controller.bareRoot = bareRoot
        return controller
    }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onPresented = onPresented
        controller.detail = detail
        controller.publishWhenAttached()
    }
    final class Controller: UIViewController {
        var onPresented: (@MainActor () -> Void)?
        var detail = false
        var bareRoot = true
        /// The tab bar stays on every page, title and profile pages included (owner's request:
        /// one navigation everywhere). `detail` now only fades the navigation bar in and out.
        private let hidesTabBar = false
        private var publishing: Task<Void, Never>?
        private var transitionPending = false
        private var observing = [UIGestureRecognizer]()
        private var observedKinds = [ObjectIdentifier: String]()
        private let logger = Logger(subsystem: "com.amit29533.TwilDiary.navigation", category: "presentation")
        override func loadView() {
            let surface = UIView()
            surface.backgroundColor = .clear
            surface.isUserInteractionEnabled = false
            surface.isAccessibilityElement = false
            view = surface
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // Settle the bar if appearance ran before this page was attached.
            applyTabBarVisibility(animated: false)
            publishWhenAttached()
        }
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            // A page opened just as another closed: the bar is wanted again at once.
            if let navigation = owningNavigation(), navigation.navigationBar.layer.mask != nil,
               navigation.transitionCoordinator?.viewController(forKey: .to) !== navigation.viewControllers.first { navigation.navigationBar.layer.mask = nil }
            if animated, !detail, !UIAccessibility.isReduceMotionEnabled,
               let navigation = owningNavigation(), let coordinator = navigation.transitionCoordinator,
               !coordinator.isInteractive, let root = navigation.viewControllers.first,
               coordinator.viewController(forKey: .from) === root {
                // The root has its own large title. Let it move clear of the
                // fixed Back button before the navigation bar becomes visible.
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 0, 1]
                fade.keyTimes = [0, 0.55, 1]
                fade.duration = min(0.32, coordinator.transitionDuration)
                navigation.navigationBar.layer.add(fade, forKey: "diaryRootPush")
            }
            fadeNavigationBar(appearing: true)
            // viewWillAppear runs before the page is in the hierarchy, so the old
            // containment check there often failed and title pages kept the tab bar.
            // viewIsAppearing has the attached view and still runs alongside the
            // native push/pop, including a cancelled interactive Back.
            applyTabBarVisibility(animated: animated)
            wholeTabBar()
        }
        /// A page shown from its top has the whole tab bar: one just opened, or gone back to that isn't
        /// scrolled down (it stayed the small pill there, with nothing to scroll to bring it back).
        private func wholeTabBar() {
            guard let tabs = tabBarController ?? owningNavigation()?.tabBarController, let navigation = owningNavigation(),
                  let coordinator = navigation.transitionCoordinator, let from = coordinator.viewController(forKey: .from) else { return }
            let opened = navigation.viewControllers.contains(from)
            guard opened || coordinator.viewController(forKey: .to).map({ Self.atTop($0.view) }) ?? false else { return }
            TabBarScrollUpRestorer.bringBack(in: tabs)
        }
        /// Whether the page's own list (its largest that scrolls up and down) is at its start.
        static func atTop(_ page: UIView) -> Bool {
            var lists: [UIScrollView] = [], next = [page]
            while let view = next.popLast() {
                if let list = view as? UIScrollView, list.bounds.height > page.bounds.height * 0.6, list.bounds.width > page.bounds.width * 0.6 { lists.append(list); continue }
                next.append(contentsOf: view.subviews)
            }
            guard let list = lists.max(by: { $0.bounds.height < $1.bounds.height }) else { return true }
            return list.contentOffset.y + list.adjustedContentInset.top < 24
        }
        private func applyTabBarVisibility(animated: Bool) {
            // The cheap check first: the bar is almost always already right, and walking the view
            // tree on every page update (it runs while scrolling) showed up in the profile.
            guard let tabs = tabBarController, tabs.isTabBarHidden != hidesTabBar, let selected = tabs.selectedViewController,
                  view.isDescendant(of: selected.view) else { return }
            let previous = tabs.isTabBarHidden
            tabs.setTabBarHidden(hidesTabBar, animated: animated)
            _ = transitionCoordinator?.animate(alongsideTransition: nil) { context in
                guard context.isCancelled else { return }
                // Completion runs on the main thread: restore in the same frame.
                MainActor.assumeIsolated { tabs.setTabBarHidden(previous, animated: false) }
            }
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            fadeNavigationBar(appearing: false)
        }
        /// Main tabs hide the navigation bar and title pages show it, but UIKit shows it before the
        /// zoom in and hides it only after the zoom out, so a title page's buttons sat over the main
        /// tab's header. In, the bar fades with the transition. Out, its buttons go as the page starts to
        /// shrink: UIKit slides the bar away to the right meanwhile, at an opacity of its own, and the
        /// Back arrow drifted across the header (a mask, which UIKit leaves alone; it comes off if the
        /// swipe back is cancelled). JellySpace's first pages have a bar themselves: UIKit changes one into
        /// the other.
        private func fadeNavigationBar(appearing: Bool) {
            guard detail, bareRoot, let navigation = owningNavigation(), let coordinator = navigation.transitionCoordinator,
                  let root = navigation.viewControllers.first,
                  coordinator.viewController(forKey: appearing ? .from : .to) === root else { return }
            let bar = navigation.navigationBar
            #if DEBUG
            if appearing { NavigationTiming.pushStarted() } else { NavigationTiming.popStarted() }
            #endif
            if appearing {
                bar.layer.mask = nil
                bar.alpha = 0
                coordinator.animate(alongsideTransition: { _ in
                    MainActor.assumeIsolated { bar.alpha = 1 }
                }, completion: { _ in
                    MainActor.assumeIsolated {
                        #if DEBUG
                        NavigationTiming.pushEnded()
                        #endif
                        bar.alpha = 1
                    }
                })
                return
            }
            let veil = CALayer()
            veil.backgroundColor = UIColor.black.cgColor
            veil.frame = bar.bounds.insetBy(dx: -bar.bounds.width, dy: -300)
            veil.opacity = 0
            bar.layer.mask = veil
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.1
            veil.add(fade, forKey: "fade")
            coordinator.animate(alongsideTransition: nil) { context in
                MainActor.assumeIsolated {
                    #if DEBUG
                    NavigationTiming.popEnded(cancelled: context.isCancelled)
                    #endif
                    if context.isCancelled { if bar.layer.mask === veil { bar.layer.mask = nil }; return }
                    // Off again for the next page, once UIKit has put the bar away.
                    Task { @MainActor in
                        // (At once when a page is opened meanwhile: Settings' plainer ones had no Back button
                        // for a second.)
                        var away = 0
                        for _ in 0..<32 where navigation.viewControllers.count < 2 && bar.layer.mask === veil {
                            if navigation.isNavigationBarHidden { away += 1; if away > 12 { break } }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        if bar.layer.mask === veil { bar.layer.mask = nil }
                    }
                }
            }
        }
        private func owningNavigation() -> UINavigationController? {
            if let navigationController { return navigationController }
            var responder: UIResponder? = view
            while let current = responder {
                if let controller = current as? UIViewController, let navigation = controller.navigationController { return navigation }
                responder = current.next
            }
            return nil
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent != nil { publishWhenAttached() }
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            publishing?.cancel()
            #if DEBUG
            for gesture in observing { gesture.removeTarget(self, action: #selector(observePop(_:))) }
            observing.removeAll()
            observedKinds.removeAll()
            #endif
        }
        func publishWhenAttached() {
            publishing?.cancel()
            publishing = Task { @MainActor [weak self] in
                // A representable's controller ancestry can still be changing in
                // didAppear. Its attached view is the source of containment truth.
                await Task.yield()
                guard !Task.isCancelled, let self, self.viewIfLoaded?.window != nil else { return }
                self.publish()
            }
        }
        private func publish() {
            var responder: UIResponder? = view
            var owner = navigationController
            while owner == nil, let current = responder {
                if let controller = current as? UIViewController { owner = controller.navigationController }
                responder = current.next
            }
            guard let navigation = owner, let top = navigation.topViewController,
                  view.isDescendant(of: top.view) else { return }
            if let transition = navigation.transitionCoordinator {
                guard !transitionPending else { return }
                transitionPending = true
                let registered = transition.animate(alongsideTransition: nil) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.transitionPending = false
                        self?.publishWhenAttached()
                    }
                }
                if registered { return }
                transitionPending = false
            }
            // Scrolling/toolbar updates can make UIKit reveal the tab bar again.
            // Only the attached top destination may reassert its ownership.
            top.hidesBottomBarWhenPushed = hidesTabBar
            applyTabBarVisibility(animated: false)
            onPresented?()
            #if DEBUG
            let gestures: [(UIGestureRecognizer?, String)] = [(navigation.interactivePopGestureRecognizer, "edge"), (navigation.interactiveContentPopGestureRecognizer, "content")]
            if observing.isEmpty {
                for (candidate, kind) in gestures {
                    guard let gesture = candidate else { continue }
                    observing.append(gesture); observedKinds[ObjectIdentifier(gesture)] = kind
                    gesture.addTarget(self, action: #selector(observePop(_:)))
                }
            }
            logger.notice("presented depth=\(navigation.viewControllers.count) barHidden=\(navigation.isNavigationBarHidden) edgeEnabled=\(navigation.interactivePopGestureRecognizer?.isEnabled ?? false) contentEnabled=\(navigation.interactiveContentPopGestureRecognizer?.isEnabled ?? false)")
            #endif
            // UIKit owns recognition/delegates and deliberate slider tracking.
            // Updating unrelated state must never re-enable a protected gesture.
        }
        #if DEBUG
        @objc private func observePop(_ gesture: UIGestureRecognizer) {
            guard gesture.state != .changed else { return }
            let pan = gesture as? UIPanGestureRecognizer
            let distance = Double(pan?.translation(in: gesture.view).x ?? 0)
            let velocity = Double(pan?.velocity(in: gesture.view).x ?? 0)
            let kind = observedKinds[ObjectIdentifier(gesture)] ?? "unknown"
            logger.notice("nativePop kind=\(kind, privacy: .public) state=\(gesture.state.rawValue) enabled=\(gesture.isEnabled) translationX=\(distance) velocityX=\(velocity)")
        }
        #endif
    }
}

extension View {
    @MainActor func diaryNavigationAppearance(tab: AppTab, detail: Bool, router: AppRouter) -> some View {
        background(NativeNavigationAppearance(onPresented: { router.setDetailVisibility(detail, tab: tab) }, detail: detail, bareRoot: !tab.inJellySpace).frame(width: 0, height: 0))
    }
}
