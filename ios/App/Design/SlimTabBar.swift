import SwiftUI
import UIKit

/// How slim the bar is: 0 is the whole bar, 1 the slim one. It follows the page's scroll and eases
/// towards where that put it, so a fast flick doesn't make it jump.
struct SlimBarMotion: Equatable {
    /// How far a page scrolls to take the bar from whole to slim.
    static let travel: CGFloat = 90
    private(set) var goal: CGFloat = 0
    private(set) var shown: CGFloat = 0
    private var speed: CGFloat = 0
    /// Nothing left to move.
    var settled: Bool { shown == goal }
    /// It stopped at one of its two sizes, not in between.
    var resting: Bool { settled && (goal == 0 || goal == 1) }

    /// The page moved by `distance` (down the page is positive). At its top the bar is whole.
    mutating func scrolled(by distance: CGFloat, atTop: Bool) {
        goal = atTop ? 0 : min(1, max(0, goal + distance / Self.travel))
    }
    mutating func whole() { goal = 0 }
    /// The scroll ended part of the way: on to the nearer size.
    mutating func rest() { goal = goal > 0.5 ? 1 : 0 }
    /// One frame of `time` seconds, on a spring that never overshoots.
    mutating func step(_ time: CGFloat) { Self.spring(&shown, &speed, to: goal, rate: 17, time: time, close: 0.002) }

    static func spring(_ value: inout CGFloat, _ speed: inout CGFloat, to goal: CGFloat, rate: CGFloat, time: CGFloat, close: CGFloat) {
        let away = value - goal, push = speed + rate * away, fade = exp(-rate * time)
        value = goal + (away + push * time) * fade
        speed = (speed - rate * push * time) * fade
        if abs(value - goal) < close, abs(speed) < close * 20 { value = goal; speed = 0 }
    }
}

/// The bar's sizes, and where it sits.
enum SlimBarSize {
    static let height: CGFloat = 62, slimHeight: CGFloat = 46
    /// Between the bar and the bottom of the screen: over the home indicator, or a phone with a Home button
    /// (and the keyboard, which the bar sits on).
    static func gap(safeBottom: CGFloat) -> CGFloat { safeBottom > 0 ? 21 : 10 }
    /// What pages keep free at the bottom. Always the whole bar's, however slim it is: a page laid out again
    /// as the bar changed was the jerk.
    static func inset(safeBottom: CGFloat) -> CGFloat { height + gap(safeBottom: safeBottom) }
    static func frame(in bounds: CGRect, safeBottom: CGFloat, tabs: Int, slim: CGFloat) -> CGRect {
        let whole = min(420, bounds.width - 42), narrow = min(whole, CGFloat(max(1, tabs)) * 52 + 8)
        let size = CGSize(width: whole + (narrow - whole) * slim, height: height + (slimHeight - height) * slim)
        let gap = Self.gap(safeBottom: safeBottom)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.maxY - gap - size.height + min(4, gap / 2) * slim, width: size.width, height: size.height)
    }
}

/// The tab bar (owner, 25 Dec 2026): a glass pill that gets slimmer as the page scrolls down, its names
/// fading, and grows back as it scrolls up, in step with the finger. All the tabs stay on it. iOS's own
/// bar shrank to one button in a blink, and came back whole in a single frame after a pause.
@MainActor final class SlimTabBar: UIView, UIGestureRecognizerDelegate {
    /// A tab was tapped, or slid to along the bar.
    var onChoose: ((Int) -> Void)?
    private let glass = UIVisualEffectView()
    private let highlight = UIView()
    private var items: [SlimTabItem] = []
    private var tabs: [AppTab] = []
    private(set) var selected = 0
    private var motion = SlimBarMotion()
    /// Where the highlight is, in tabs from the left.
    private var place: CGFloat = 0, placeSpeed: CGFloat = 0, placeGoal: CGFloat = 0
    private var sliding = false
    private var area = CGRect.zero, safeBottom: CGFloat = 0
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0, lastScroll: CFTimeInterval = 0
    /// The page's list the finger is on, and how far down it is.
    private weak var list: UIScrollView?
    private var watching: NSKeyValueObservation?
    private var offset: CGFloat = 0
    /// Off in screen tests, which look for tabs by their place, unless one asks for the real behaviour.
    var follows = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityTraits = .tabBar
        accessibilityIdentifier = "tab-bar"
        shouldGroupAccessibilityChildren = true
        glass.effect = UIGlassEffect(style: .regular)
        glass.cornerConfiguration = .capsule()
        addSubview(glass)
        highlight.backgroundColor = UIColor { @Sendable traits in traits.userInterfaceStyle == .dark ? .white.withAlphaComponent(0.13) : .black.withAlphaComponent(0.08) }
        highlight.isUserInteractionEnabled = false
        glass.contentView.addSubview(highlight)
        let slide = UIPanGestureRecognizer(target: self, action: #selector(slide(_:)))
        slide.maximumNumberOfTouches = 1
        addGestureRecognizer(slide)
        // Held at the largest text sizes, a tab shows its name large, as iOS's own bar does.
        addInteraction(UILargeContentViewerInteraction())
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: Its tabs

    func show(_ tabs: [AppTab], selected index: Int) {
        guard tabs != self.tabs else { select(index); return }
        self.tabs = tabs
        for item in items { item.removeFromSuperview() }
        items = tabs.map { SlimTabItem(tab: $0) }
        for item in items {
            item.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            glass.contentView.addSubview(item)
        }
        accessibilityElements = items
        selected = min(max(0, index), max(0, items.count - 1))
        place = CGFloat(selected); placeGoal = place; placeSpeed = 0
        motion = SlimBarMotion()
        colour(selected); spin(); arrange()
    }
    func select(_ index: Int) {
        guard items.indices.contains(index), index != selected || !sliding && placeGoal != CGFloat(index) else { return }
        selected = index
        // The new tab's page starts with the whole bar.
        motion.whole()
        guard !sliding else { return }
        placeGoal = CGFloat(index)
        colour(index); run()
    }
    override func tintColorDidChange() { super.tintColorDidChange(); colour(selected) }
    private func colour(_ index: Int) { for (place, item) in items.enumerated() { item.set(chosen: place == index, tint: tintColor) } }
    /// Something is syncing: the Profile tab turns a ring.
    var syncing = false { didSet { if syncing != oldValue { spin() } } }
    private func spin() { items.first { $0.tab == .more }?.spin(syncing, tint: tintColor) }

    @objc private func tapped(_ item: SlimTabItem) {
        guard let index = items.firstIndex(of: item) else { return }
        onChoose?(index)
    }
    /// The highlight goes with a finger slid along the bar; the tab it's let go on opens.
    @objc private func slide(_ gesture: UIPanGestureRecognizer) {
        guard !items.isEmpty else { return }
        let at = (gesture.location(in: self).x - 4) / max(1, (bounds.width - 8) / CGFloat(items.count)) - 0.5
        let last = CGFloat(items.count - 1), nearest = Int(min(last, max(0, at)).rounded())
        switch gesture.state {
        case .began, .changed:
            sliding = true
            placeGoal = min(last + 0.1, max(-0.1, at))
            colour(nearest); run()
        case .ended:
            sliding = false
            placeGoal = CGFloat(nearest); run()
            if nearest != selected { onChoose?(nearest) }
        default:
            sliding = false
            placeGoal = CGFloat(selected); colour(selected); run()
        }
    }

    // MARK: Following the page

    /// Watches the list under a finger just put down on a page. It never claims, delays or cancels a touch.
    lazy var watcher: UIPanGestureRecognizer = {
        let gesture = UIPanGestureRecognizer()
        gesture.cancelsTouchesInView = false; gesture.delaysTouchesBegan = false; gesture.delaysTouchesEnded = false
        gesture.delegate = self
        return gesture
    }()
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === watcher, let page = watcher.view, let start = touch.view, !start.isDescendant(of: self) else { return false }
        var view: UIView? = start
        while let current = view, current !== page {
            if let list = current as? UIScrollView, Self.isPage(list, in: page.bounds.size) { watch(list); break }
            view = current.superview
        }
        // Only the touch's place was wanted.
        return false
    }
    /// A page's own list: about as large as the screen, with more than fits up and down.
    static func isPage(_ list: UIScrollView, in size: CGSize) -> Bool {
        list.bounds.height > size.height * 0.6 && list.bounds.width > size.width * 0.6
            && list.contentSize.height + list.adjustedContentInset.top + list.adjustedContentInset.bottom > list.bounds.height + 1
    }
    /// How far down its content a list is, without the bounce past either end.
    static func depth(of list: UIScrollView) -> CGFloat {
        let insets = list.adjustedContentInset
        let end = max(0, list.contentSize.height + insets.top + insets.bottom - list.bounds.height)
        return min(end, max(0, list.contentOffset.y + insets.top))
    }
    private func watch(_ list: UIScrollView) {
        guard list !== self.list || watching == nil else { return }
        self.list = list
        offset = Self.depth(of: list)
        watching = list.observe(\.contentOffset, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }
    private func moved() {
        guard follows, let list else { return }
        let now = Self.depth(of: list), distance = now - offset
        offset = now
        guard distance != 0 else { return }
        // Down only by hand: rows settling their heights move a page too. Up counts always (to the top
        // from a tap on its tab or the clock).
        guard distance < 0 || list.isTracking || list.isDragging || list.isDecelerating else { return }
        // Still with Reduce Motion on.
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        lastScroll = CACurrentMediaTime()
        motion.scrolled(by: distance, atTop: now < 4)
        run()
    }
    /// The whole bar again: a page just opened, or gone back to, that isn't scrolled down.
    func grow() { motion.whole(); run() }

    // MARK: Frames

    /// Where the bar may be. Called as the screen is laid out (turned, or with the keyboard up).
    func place(in area: CGRect, safeBottom: CGFloat) {
        guard area != self.area || safeBottom != self.safeBottom else { return }
        self.area = area; self.safeBottom = safeBottom
        arrange()
    }
    private func run() {
        guard window != nil else { finish(); return }
        guard link == nil else { return }
        lastFrame = 0
        let link = CADisplayLink(target: WeakTick(self), selector: #selector(WeakTick.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }
    /// Off screen there's nothing to see moving.
    private func finish() {
        motion.rest(); motion.step(10)
        place = placeGoal; placeSpeed = 0
        arrange()
    }
    fileprivate func tick(_ link: CADisplayLink) {
        // (A pause of the app isn't a frame.)
        let time = lastFrame == 0 ? link.targetTimestamp - link.timestamp : min(0.05, link.timestamp - lastFrame)
        lastFrame = link.timestamp
        if CACurrentMediaTime() - lastScroll > 0.11, list?.isTracking != true { motion.rest() }
        motion.step(time)
        SlimBarMotion.spring(&place, &placeSpeed, to: placeGoal, rate: 24, time: time, close: 0.002)
        arrange()
        if motion.resting, place == placeGoal, !sliding { link.invalidate(); self.link = nil }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { link?.invalidate(); link = nil; finish() }
    }
    /// Everything where this frame has it. Only the bar's own few views are touched.
    private func arrange() {
        guard area.width > 0, !items.isEmpty else { return }
        let slim = motion.shown
        frame = SlimBarSize.frame(in: area, safeBottom: safeBottom, tabs: items.count, slim: slim)
        glass.frame = bounds
        let width = (bounds.width - 8) / CGFloat(items.count), height = bounds.height
        highlight.frame = CGRect(x: 4 + place * width, y: 4, width: width, height: height - 8)
        highlight.layer.cornerRadius = (height - 8) / 2
        for (index, item) in items.enumerated() {
            item.frame = CGRect(x: 4 + CGFloat(index) * width, y: 0, width: width, height: height)
            item.arrange(slim: slim)
        }
        SlimTabShade.follow(slim)
    }

    /// A display link keeps hold of what it calls: this keeps hold of the bar only while it's there.
    @MainActor private final class WeakTick: NSObject {
        weak var bar: SlimTabBar?
        init(_ bar: SlimTabBar) { self.bar = bar }
        @objc func tick(_ link: CADisplayLink) {
            guard let bar else { link.invalidate(); return }
            bar.tick(link)
        }
    }
}

/// One tab: its icon over its name, only the icon when the bar is slim.
@MainActor final class SlimTabItem: UIControl {
    let tab: AppTab
    private let icon = UIView(), picture = UIImageView(), name = UILabel()
    private let whole: UIImage?
    init(tab: AppTab) {
        self.tab = tab
        whole = tab.icon?.applyingSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 18, weight: .medium, scale: .large)) ?? tab.icon
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = tab.label
        accessibilityIdentifier = "tab-" + tab.rawValue
        showsLargeContentViewer = true
        largeContentTitle = tab.label; largeContentImage = whole
        icon.isUserInteractionEnabled = false
        icon.bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        picture.contentMode = .center
        picture.frame = icon.bounds
        picture.image = whole
        name.text = tab.label
        name.font = .systemFont(ofSize: 10, weight: .semibold)
        name.textAlignment = .center
        name.adjustsFontSizeToFitWidth = true; name.minimumScaleFactor = 0.8
        icon.addSubview(picture); addSubview(icon); addSubview(name)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func set(chosen: Bool, tint: UIColor) {
        let colour = chosen ? tint : UIColor.label
        picture.tintColor = colour; name.textColor = colour
        accessibilityTraits = chosen ? [.button, .selected] : .button
        ring?.colour = tint
    }
    func arrange(slim: CGFloat) {
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        icon.center = CGPoint(x: middle.x, y: middle.y - 7 * (1 - slim))
        icon.transform = CGAffineTransform(scaleX: 1 - 0.08 * slim, y: 1 - 0.08 * slim)
        name.alpha = max(0, 1 - slim * 2.2)
        name.bounds = CGRect(x: 0, y: 0, width: bounds.width - 4, height: 13)
        name.center = CGPoint(x: middle.x, y: middle.y + 16.5 - 3 * slim)
    }

    // MARK: Syncing

    private var ring: TabSyncRing?
    /// Something is syncing: the icon gets smaller inside a turning ring (as Cinopsys shows it).
    func spin(_ on: Bool, tint: UIColor) {
        guard on != (ring != nil) else { return }
        accessibilityValue = on ? "Syncing" : nil
        if on {
            let ring = TabSyncRing(frame: icon.bounds)
            ring.colour = tint
            icon.addSubview(ring)
            self.ring = ring
            picture.image = UIImage(systemName: tab.systemIcon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        } else {
            ring?.removeFromSuperview(); ring = nil
            picture.image = whole
        }
    }
}

/// A faint ring with an arc going round it once a second. Core Animation turns it: nothing runs in the app.
@MainActor private final class TabSyncRing: UIView {
    private let track = CAShapeLayer(), arc = CAShapeLayer()
    var colour = UIColor.tintColor { didSet { paint() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let circle = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY), radius: 13.6, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        for layer in [track, arc] { layer.frame = bounds; layer.path = circle; layer.fillColor = nil; self.layer.addSublayer(layer) }
        track.lineWidth = 2
        arc.lineWidth = 2.4; arc.lineCap = .round; arc.strokeEnd = 0.3
        paint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (ring: TabSyncRing, _: UITraitCollection) in ring.paint() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        // (Taken off by iOS with the screen.)
        guard window != nil, arc.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0; turn.toValue = CGFloat.pi * 2; turn.duration = 1; turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        arc.add(turn, forKey: "turn")
    }
    private func paint() {
        track.strokeColor = UIColor.label.withAlphaComponent(0.22).resolvedColor(with: traitCollection).cgColor
        arc.strokeColor = colour.resolvedColor(with: traitCollection).cgColor
    }
}

/// The dark shade under the bar on a page: lighter as the bar gets slimmer, in the same frame.
/// (It stayed for most of a second after iOS's bar had shrunk, then went out.)
struct SlimTabShade: UIViewRepresentable {
    @MainActor private static let shades = NSHashTable<Shade>.weakObjects()
    @MainActor private static var slim: CGFloat = 0
    @MainActor fileprivate static func follow(_ slim: CGFloat) {
        guard slim != self.slim else { return }
        self.slim = slim
        for shade in shades.allObjects { shade.alpha = strength }
    }
    @MainActor private static var strength: CGFloat { 1 - 0.45 * slim }

    func makeUIView(context: Context) -> Shade {
        let shade = Shade()
        shade.alpha = Self.strength
        Self.shades.add(shade)
        return shade
    }
    func updateUIView(_ shade: Shade, context: Context) {}
    @MainActor final class Shade: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            guard let gradient = layer as? CAGradientLayer else { return }
            gradient.colors = [0, 0.62, 0.86].map { UIColor.black.withAlphaComponent($0).cgColor }
            gradient.locations = [0, 0.52, 1]
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
}
