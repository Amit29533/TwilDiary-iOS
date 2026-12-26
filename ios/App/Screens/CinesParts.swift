import SwiftUI
import TwilDiaryCore

// The pieces of Cines' page (`CinesView`).

// MARK: Buttons

/// Back and •••: a glass circle.
struct CinesRound: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 40, height: 40).background(.white.opacity(0.08), in: Circle()).glassEffect(.regular, in: Circle())
            .contentShape(Circle())
    }
}

/// One of the buttons on the right: a glass circle, tinted for Plan, and its name.
struct CinesRailLabel: View {
    let title: String
    let symbol: String
    var tint: Color?
    var working = false
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .opacity(working ? 0 : 1)
                .overlay { if working { ProgressView().tint(.white) } }
                .frame(width: 46, height: 46)
                .background(tint ?? .white.opacity(0.08), in: Circle())
                .glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: Circle())
            Text(title).font(.app(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1).frame(height: 16)
        }
        .frame(minWidth: 60)
        .shadow(color: .black.opacity(0.3), radius: 3)
    }
}

/// Paused (YouTube's own pause screen is hidden).
struct CinesPlaySign: View {
    var body: some View {
        Image(systemName: "play.fill").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 64, height: 64).background(.black.opacity(0.5), in: Circle())
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A finger held on the video: 2×.
struct CinesFast: View {
    var body: some View {
        Text("2×").font(.app(size: 14, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 6).background(.black.opacity(0.55), in: Capsule())
            .allowsHitTesting(false).accessibilityIdentifier("cines-fast")
    }
}

/// Which of a title's clips this is.
struct CinesDots: View {
    let count: Int
    let at: Int
    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { index in
                Capsule().fill(.white.opacity(index == at ? 1 : 0.36)).frame(width: index == at ? 16 : 5, height: 5)
            }
        }
        .animation(.smooth(duration: 0.25), value: at)
        .allowsHitTesting(false)
        .accessibilityElement().accessibilityLabel("Clip \(at + 1) of \(count) for this title").accessibilityIdentifier("cines-dots")
    }
}

// MARK: The bar

/// The clip's progress along the bottom, which also seeks: drag along it (or touch a point) to move
/// through the clip; it thickens while held, with the time over the finger. A tall invisible strip
/// takes the finger. (It reads the player itself: the whole page was made again at every step.)
struct CinesSeekBar: View {
    let player: CinesPlayer
    /// Full white (the clip's buttons showing) or a little dimmer.
    let bright: Bool
    @Binding var scrubbing: Bool
    /// Where the finger is. Gone as soon as it's lifted, or a swipe up takes over from it.
    @GestureState private var finger: CGFloat?
    private var enabled: Bool { player.duration > 0 }

    static func time(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + "\(whole % 60)"
    }

    var body: some View {
        GeometryReader { line in
            let width = max(1, line.size.width)
            let held = enabled ? finger.map { min(1, max(0, $0 / width)) } : nil
            let shown = held ?? player.progress
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white.opacity(bright || held != nil ? 1 : 0.8)).frame(width: max(0, width * shown))
            }
            .frame(height: held == nil ? 3 : 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let held { bubble(held).position(x: min(width - 52, max(52, width * held)), y: -20) }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .updating($finger) { drag, finger, _ in finger = drag.location.x }
                .onEnded { drag in
                    guard enabled else { return }
                    player.seek(to: min(1, max(0, drag.location.x / width)))
                })
            .animation(.snappy(duration: 0.15), value: held == nil)
        }
        .frame(height: 24)
        .onChange(of: finger != nil) { _, down in scrubbing = down && enabled }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int((player.progress * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { player.seek(to: player.progress + 0.1) } else if direction == .decrement { player.seek(to: player.progress - 0.1) }
        }
        .accessibilityIdentifier("cines-seek")
    }
    private func bubble(_ held: Double) -> some View {
        Text(Self.time(held * player.duration) + " / " + Self.time(player.duration))
            .font(.app(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.white).fixedSize()
            .padding(.horizontal, 11).padding(.vertical, 5).background(Color(white: 0.16).opacity(0.95), in: Capsule())
            .allowsHitTesting(false).transition(.opacity)
    }
}

// MARK: Fingers

/// A finger held still for a moment, and its lifting. UIKit's own, beside the scrolling and the taps
/// (SwiftUI's says when a press is long enough, but not when it ends).
struct CinesHold: UIGestureRecognizerRepresentable {
    let changed: (Bool) -> Void
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let press = UILongPressGestureRecognizer()
        press.minimumPressDuration = 0.38; press.allowableMovement = 14
        press.cancelsTouchesInView = false; press.delaysTouchesEnded = false
        press.delegate = context.coordinator
        return press
    }
    func handleUIGestureRecognizerAction(_ press: UILongPressGestureRecognizer, context: Context) {
        switch press.state {
        case .began: changed(true)
        // A moment later, so that the tap this may also end as still finds it held.
        case .ended, .cancelled, .failed: Task { @MainActor in try? await Task.sleep(for: .milliseconds(60)); changed(false) }
        default: break
        }
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Planned by two taps: a green tick where they were.
struct CinesBurst: View {
    struct Spot: Equatable { let clip: String; let point: CGPoint; let at: Date }
    let spot: Spot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    private struct Look { var scale = 0.3; var opacity = 0.0; var rise = 0.0 }
    var body: some View {
        let calm = reduceMotion
        return Image(systemName: "checkmark").font(.system(size: 40, weight: .bold)).foregroundStyle(.white)
            .frame(width: 92, height: 92).background(Color(themed: "#30d158"), in: Circle())
            .keyframeAnimator(initialValue: Look(), trigger: shown) { view, look in
                view.scaleEffect(calm ? 1 : look.scale).opacity(look.opacity).offset(y: calm ? 0 : look.rise)
            } keyframes: { _ in
                KeyframeTrack(\.scale) { CubicKeyframe(1.06, duration: 0.2); CubicKeyframe(1, duration: 0.14); LinearKeyframe(1, duration: 0.2); CubicKeyframe(0.9, duration: 0.24) }
                KeyframeTrack(\.opacity) { LinearKeyframe(1, duration: 0.14); LinearKeyframe(1, duration: 0.42); LinearKeyframe(0, duration: 0.22) }
                KeyframeTrack(\.rise) { LinearKeyframe(0, duration: 0.54); CubicKeyframe(-26, duration: 0.24) }
            }
            .position(spot.point)
            .onAppear { shown = true }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// MARK: Pages without a clip

/// The shape of what's coming, with the video in its own place. It breathes, as the app's others do.
struct CinesSkeleton: View {
    let size: CGSize
    let insets: EdgeInsets
    let centre: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let fill = Color.white.opacity(0.1)
        ZStack(alignment: .bottom) {
            Color.black
            Rectangle().fill(fill).frame(width: size.width, height: size.width * 9 / 16).position(x: size.width / 2, y: centre)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Capsule().fill(fill).frame(width: 170, height: 13)
                    Capsule().fill(fill).frame(width: 220, height: 22)
                    Capsule().fill(fill).frame(width: 190, height: 13)
                    Capsule().fill(fill).frame(width: 250, height: 13)
                }
                Spacer(minLength: 0)
                VStack(spacing: 30) { ForEach(0..<3, id: \.self) { _ in Circle().fill(fill).frame(width: 46, height: 46) } }.padding(.trailing, 7).padding(.bottom, 20)
            }.padding(.horizontal, 14).padding(.bottom, insets.bottom + 18)
        }
        .transaction { @Sendable change in change.animation = nil }
        .phaseAnimator([1.0, 0.55]) { view, strength in view.opacity(strength) } animation: { _ in .easeInOut(duration: reduceMotion ? 1.6 : 0.9) }
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading clips").accessibilityIdentifier("cines-loading")
    }
}

/// Nothing left, or a problem.
struct CinesMessage: View {
    let title: String?
    let text: String
    let button: String
    let action: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            if let title { Text(title).font(.app(size: 21, weight: .semibold)).foregroundStyle(.white) }
            Text(text).font(.app(size: 15)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
            Button(action: action) {
                Text(button).font(.app(size: 16, weight: .semibold)).foregroundStyle(.white).padding(.horizontal, 24).frame(height: 46)
                    .background(.white.opacity(0.18), in: Capsule())
            }.buttonStyle(.springPress).padding(.top, 8).accessibilityIdentifier("cines-message-button")
        }.padding(.horizontal, 44)
    }
}

/// The synopsis: two lines, or all of it once tapped (scrolling, if it's longer than the room for it).
struct CinesSynopsis: View {
    let text: String
    let open: Bool
    let room: CGFloat
    let tap: () -> Void
    private var words: some View {
        Text(text).font(.app(size: 14)).lineSpacing(2).foregroundStyle(.white.opacity(0.88)).multilineTextAlignment(.leading)
    }
    var body: some View {
        Group {
            if open {
                ViewThatFits(in: .vertical) {
                    words.fixedSize(horizontal: false, vertical: true)
                    ScrollView(.vertical) { words.frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 14) }
                        .scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.82), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                }.frame(maxHeight: room, alignment: .bottom).fixedSize(horizontal: false, vertical: true)
            } else { words.lineLimit(2) }
        }
        .contentShape(Rectangle()).onTapGesture(perform: tap)
        .accessibilityElement(children: .ignore).accessibilityLabel(text).accessibilityAddTraits(.isButton)
        .accessibilityHint(open ? "Shows less" : "Shows more").accessibilityAction(.default, tap)
        .accessibilityIdentifier("cines-synopsis")
    }
}

/// "… won't come back", with Undo, for a few seconds.
struct CinesNotice: View {
    let name: String
    let undo: () -> Void
    let done: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Text(name).lineLimit(1)
                Text(" won’t come back").fixedSize()
            }.font(.app(size: 15)).foregroundStyle(.white)
            Spacer(minLength: 0)
            Button(action: undo) { Text("Undo").font(.app(size: 15, weight: .semibold)).foregroundStyle(ThemeStore.accent).padding(.horizontal, 14).frame(height: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain).accessibilityIdentifier("cines-undo")
        }
        .padding(.leading, 20).padding(.trailing, 6).frame(height: 52)
        .background(Color(white: 0.17).opacity(0.92), in: Capsule()).glassEffect(.regular, in: Capsule())
        .accessibilityElement(children: .contain).accessibilityIdentifier("cines-notice")
        .task {
            AccessibilityNotification.Announcement(name + " won’t come back").post()
            try? await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning || Self.slow ? 9 : 4.5))
            if !Task.isCancelled { done() }
        }
    }
    private static let slow: Bool = {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        false
        #endif
    }()
}

// MARK: •••

/// Hidden titles and Start fresh, from •••.
struct CinesSheets: ViewModifier {
    @Binding var showsHidden: Bool
    @Binding var asksFresh: Bool
    let startFresh: () -> Void
    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showsHidden) { CinesHiddenTitles() }
            .confirmationDialog("Start fresh?", isPresented: $asksFresh, titleVisibility: .visible) {
                Button("Start fresh", role: .destructive, action: startFresh)
            } message: { Text("Clips you’ve seen can come up again. Hidden titles stay hidden.") }
    }
}

/// The titles you said weren't for you, each with a way back.
private struct CinesHiddenTitles: View {
    @Environment(\.dismiss) private var dismiss
    @State private var titles = CinesMemory.shared.hiddenTitles
    var body: some View {
        NavigationStack {
            EdgeToEdgeScroll {
                LazyVStack(spacing: 0) {
                    if titles.isEmpty {
                        Text("Titles you mark Not for me are listed here.").font(.app(size: 15)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).padding(.top, 60).accessibilityIdentifier("cines-hidden-empty")
                    }
                    ForEach(titles) { title in
                        HStack(spacing: 12) {
                            Artwork(path: title.poster, title: title.name).frame(width: 40, height: 60).clipShape(RoundedRectangle(cornerRadius: Studio.corner(6), style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title.name).font(.app(size: 16, weight: .medium)).lineLimit(1)
                                Text(title.route.kind == .movie ? "Movie" : "Show").font(.app(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Button("Show again") {
                                CinesMemory.shared.unhide(title.route)
                                withAnimation(.smooth(duration: 0.3)) { titles.removeAll { $0.id == title.id } }
                            }.font(.app(size: 15, weight: .semibold)).foregroundStyle(ThemeStore.accent).buttonStyle(.plain).frame(minHeight: 44)
                                .accessibilityLabel("Show " + title.name + " again").accessibilityIdentifier("cines-unhide")
                        }.padding(.vertical, 8).transition(.opacity)
                    }
                }.padding(.horizontal, 16)
            }.navigationTitle("Hidden titles").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
}

// MARK: The page's changes

/// Everything `CinesView` answers to, in one place.
struct CinesChanges: ViewModifier {
    let player: CinesPlayer
    let current: String?
    let sides: [String: String]
    let tab: CinesTab
    let goesOn: Bool
    let count: Int
    let moved: (String?, String?) -> Void
    let sideways: ([String: String]) -> Void
    let tabbed: (CinesTab, CinesTab) -> Void
    let paused: () -> Void
    let refused: () -> Void
    let ended: () -> Void
    let looping: () -> Void
    let grew: (Int, Int) -> Void
    func body(content: Content) -> some View {
        content
            .onChange(of: current) { old, new in moved(old, new) }
            .onChange(of: sides) { old, _ in sideways(old) }
            .onChange(of: tab) { old, new in tabbed(old, new) }
            // A pause brings a Short's buttons back (and keeps them).
            .onChange(of: player.paused) { _, _ in paused() }
            .onChange(of: player.refused) { _, _ in refused() }
            .onChange(of: player.ended) { _, _ in ended() }
            .onChange(of: goesOn) { _, _ in looping() }
            .onChange(of: count) { old, new in grew(old, new) }
    }
}

// MARK: Sideways

/// Hears the phone being turned (nothing while its rotation is locked, as iOS then says nothing).
struct CinesTurnWatch: ViewModifier {
    let turned: (UIDeviceOrientation) -> Void
    func body(content: Content) -> some View {
        content
            .onAppear { UIDevice.current.beginGeneratingDeviceOrientationNotifications() }
            .onDisappear { UIDevice.current.endGeneratingDeviceOrientationNotifications() }
            .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in turned(UIDevice.current.orientation) }
    }
}

/// What's shown sideways, kept up by the page under it.
@MainActor @Observable final class CinesTurn {
    var clip: CinesClip?
    var source = ""
    /// Where the page under it has the video's middle: it starts and ends there.
    var centre: CGFloat = 0
    /// On its way back upright, and there.
    var closing = false
    var back = false
    /// The phone itself has been sideways since it opened: only then does holding it upright close it
    /// (opened by a button, the phone is upright already).
    @ObservationIgnored private var sideways = false

    /// About to be shown.
    func open(centre: CGFloat) {
        back = false
        self.centre = centre
        sideways = UIDevice.current.orientation.isLandscape
    }
    func phone(_ way: UIDeviceOrientation) {
        if way.isLandscape { sideways = true } else if way == .portrait, sideways { upright() }
    }
    /// The screen turns back first, the video in its own place by the end; then the page is there again.
    func upright() {
        guard !closing, !back else { return }
        closing = true
        OrientationLock.set(.portrait, turnTo: .portrait)
        Task {
            for _ in 0..<20 where OrientationLock.current != .portrait { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .milliseconds(380))
            // It closes itself: the page under it hears of nothing while it's covered.
            back = true
            closing = false
        }
    }
}

/// A wide clip over the whole screen, the phone turned (Cines, and a title page's trailer). The one
/// player comes along (`CinesPlayerHost`).
/// The title and the bar show for three seconds, or while it's paused; a tap brings them back.
struct CinesTurned: View {
    let player: CinesPlayer
    let turn: CinesTurn
    let tapped: () -> Void
    let hold: (Bool) -> Void
    let next: () -> Void
    let close: () -> Void
    @Environment(\.closeCover) private var closeCover
    @State private var shown = true
    @State private var fading: Task<Void, Never>?
    @State private var scrubbing = false

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets, side = max(insets.leading, insets.trailing, 24)
            let wide = outer.size.width > outer.size.height
            let all = CGSize(width: outer.size.width + insets.leading + insets.trailing, height: outer.size.height + insets.top + insets.bottom)
            ZStack {
                Color.black
                if let clip = turn.clip, player.pictured != .there {
                    Color.clear.aspectRatio(CGFloat(16) / 9, contentMode: .fit).overlay { Artwork(path: clip.still, title: clip.name, plainPlaceholder: true) }.clipped()
                }
                // Upright, it has the size it has in the page, so it only changes places.
                CinesPlayerHost(player: player, visits: true).frame(width: all.width, height: wide ? all.height : all.width * 9 / 16).opacity(player.pictured == .none ? 0 : 1)
                if player.paused { CinesPlaySign() } else if player.pictured == .none, !player.ended { ProgressView().tint(.white) }
            }
            .offset(y: wide || turn.centre == 0 ? 0 : turn.centre - all.height / 2)
            .frame(width: all.width, height: all.height)
            .contentShape(Rectangle())
            .onTapGesture { tap() }
            .gesture(CinesHold(changed: hold))
            .overlay { chrome(side: side, insets: insets).opacity(shown && wide && !turn.closing ? 1 : 0).allowsHitTesting(shown && wide) }
            .overlay(alignment: .top) { if player.fast { CinesFast().padding(.top, 16) } }
            .ignoresSafeArea()
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .statusBarHidden().persistentSystemOverlays(.hidden)
        .modifier(CinesTurnWatch { turn.phone($0) })
        .task {
            show()
            // Once it's up: asked while it's still being put there, iOS let the first try go and turned
            // the screen a second or two later.
            for wait in [40, 450, 700] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, !turn.closing, !turn.back, OrientationLock.current == .portrait else { return }
                OrientationLock.set(.landscape, turnTo: .landscape)
            }
            // iOS won't turn it: back to the page rather than stay here upright.
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, !turn.closing, !turn.back, OrientationLock.current == .portrait { close() }
        }
        // (Asked again until it's gone: turned back at once, it may only just be coming up.)
        .onChange(of: turn.back, initial: true) { _, back in
            guard back else { return }
            Task { for _ in 0..<20 { closeCover(); try? await Task.sleep(for: .milliseconds(50)) } }
        }
        .onChange(of: player.ended) { _, ended in if ended { next() } }
        // One YouTube won't play here after all.
        .onChange(of: player.refused) { _, refused in if let id = turn.clip?.id, refused.contains(id) { next() } }
        .onChange(of: player.paused) { _, _ in show() }
        .onChange(of: turn.clip) { _, _ in show() }
        .onChange(of: scrubbing) { _, _ in show() }
        .onDisappear { fading?.cancel() }
    }
    private func chrome(side: CGFloat, insets: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button(action: close) { CinesRound(symbol: "chevron.left") }.buttonStyle(.springPress).accessibilityLabel("Back").accessibilityIdentifier("cines-turned-back")
                VStack(alignment: .leading, spacing: 2) {
                    Text(turn.clip?.name ?? "").font(.app(size: 19, weight: .semibold)).lineLimit(1).accessibilityIdentifier("cines-turned-title")
                    Text(turn.source).font(.app(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }.foregroundStyle(.white).allowsHitTesting(false)
                Spacer(minLength: 0)
            }.padding(.horizontal, side).padding(.top, max(insets.top, 18))
            Spacer(minLength: 0)
            CinesSeekBar(player: player, bright: true, scrubbing: $scrubbing).padding(.horizontal, side).padding(.bottom, max(insets.bottom, 14) + 4)
        }
        .background {
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.34), .init(color: .clear, location: 0.66), .init(color: .black.opacity(0.6), location: 1)],
                           startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
        }
    }
    private func tap() {
        guard !player.fast else { return }
        if shown { tapped() }
        show()
    }
    private func show() {
        fading?.cancel()
        if !shown { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
        guard !player.paused, !scrubbing else { return }
        fading = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !player.paused, !scrubbing else { return }
            withAnimation(.easeOut(duration: 0.45)) { shown = false }
        }
    }
}
