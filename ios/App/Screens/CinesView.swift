import SwiftUI
import TwilDiaryCore

/// Cines (Home → Cines; owner's drawings, 25 Nov and 24 Dec 2026): trailers, scenes and Shorts, one a
/// screen, swiped up as reels are.
/// - A wide clip plays centred on the screen (as near the centre as clears the buttons: the owner kept
///   this place when the rest was redrawn), the player just the size of the video, over a soft glow of
///   its own picture. A swipe sideways on the video goes to more of the same title. Turning the phone
///   fills the screen with it (`CinesTurned`).
/// - A Short fills the screen. Its tabs, buttons and words show when it starts and fade after three
///   seconds (owner's call: a personal app); a tap brings them back, and they stay while it's paused.
/// - No YouTube controls or buttons over the video (`CinesPlayer`, after youtube_player_flutter): a tap
///   pauses or plays, two plan the title, and a held finger plays at 2×.
/// - On the right: Plan (a green tick once Planned; a tap takes it out again), Details and Sound (Share
///   was taken out, owner's call). Bottom left: why it's here, the title, its score, year and genres, a
///   synopsis that opens with a tap, and what the clip is and whose.
/// - At the top: back, For you, Shows, Movies and Anime as plain text tabs, and •••: Not for me, Next
///   clip by itself, Hidden titles and Start fresh.
struct CinesView: View {
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set to close the page (see `PageDismiss`).
    @State private var leaving = false
    @AppStorage("confirmDeletions") private var confirmDeletions = true
    // Kept for the session (back to Cines later, you're where you were): the tab, its clips, and
    // the clip you were on in each.
    private static var lastTab = CinesTab.forYou
    private static let sharedFeeds = Dictionary(uniqueKeysWithValues: CinesTab.allCases.map { ($0, CinesFeed(tab: $0)) })
    private static var lastPositions: [CinesTab: String] = [:]
    @State private var tab = CinesView.lastTab
    @State private var feeds = CinesView.sharedFeeds
    @State private var positions = CinesView.lastPositions
    /// The video a little enlarged, its edges cut (a pinch out; a pinch in puts it back).
    @AppStorage("cines.zoomed") private var zoomed = false
    /// A trailer that ends goes on to the next clip (a Short always starts again).
    @AppStorage("cines.next") private var goesOn = true
    @AppStorage("cines.sound") private var sound = false
    /// The clip on screen, or `tail`.
    @State private var current: String?
    /// The clip of the same title you've swiped to sideways.
    @State private var sides: [String: String] = [:]
    @State private var player = CinesView.makePlayer()
    @State private var busy = Set<String>()
    @State private var failures: [String: String] = [:]
    @State private var removing: CinesClip?
    /// The clip whose synopsis is open.
    @State private var reading: String?
    @State private var scrubbing = false
    @State private var burst: CinesBurst.Spot?
    /// Not for me: the clip on its way out, and the one Undo brings back.
    @State private var going: String?
    @State private var hidden: CinesClip?
    @State private var hiddenCount = 0
    @State private var showsHidden = false
    @State private var asksFresh = false
    /// Sideways, over the whole screen.
    @State private var turned = false
    @State private var turn = CinesTurn()
    /// Where the video's middle is on this phone's screen.
    @State private var videoCentre: CGFloat = 0
    /// This page is the one in front.
    @State private var inFront = false
    /// A Short's tabs, buttons and title: shown, or faded away.
    @State private var chromeShown = true
    @State private var fading: Task<Void, Never>?
    /// When the clip came on screen, and when a held finger was last lifted.
    @State private var arrived = Date.now
    @State private var lifted = Date.distantPast
    @Namespace private var underline
    private var memory: CinesMemory { .shared }
    /// The page after the last clip: more on their way, a problem, or nothing left.
    private static let tail = "cines-tail"

    private var feed: CinesFeed { feeds[tab]! }
    private var currentClip: CinesClip? { current.flatMap { id in feed.clips.first { $0.id == id } } }
    /// Whether the tabs show: always, except over a Short once its buttons have faded.
    private var topShown: Bool { currentClip?.short != true || chromeShown }
    /// A clip, or the one of its title you've swiped to.
    private func side(of clip: CinesClip) -> CinesClip {
        guard let id = sides[clip.id], id != clip.id else { return clip }
        return feed.sides[clip.id]?.first { $0.id == id } ?? clip
    }
    private static func makePlayer() -> CinesPlayer {
        let player = CinesPlayer()
        #if DEBUG
        // (A busy test Mac takes long over its first web page.)
        if CinesSample.on, !CinesSample.live { player.page = { CinesSample.page }; player.patience = [60] }
        #endif
        return player
    }

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            let size = CGSize(width: outer.size.width, height: outer.size.height + insets.top + insets.bottom)
            ZStack(alignment: .top) {
                clips(size: size, insets: insets)
                topBar
                    .padding(.top, insets.top + 4).padding(.horizontal, 14)
                    .opacity(topShown ? 1 : 0).allowsHitTesting(topShown)
                if player.fast { CinesFast().padding(.top, insets.top + 58).transition(.opacity) }
                if let hidden {
                    CinesNotice(name: hidden.name, undo: { bringBack(hidden) }, done: { withAnimation(.smooth(duration: 0.25)) { self.hidden = nil } })
                        .id(hidden.id)
                        .padding(.horizontal, 14).padding(.bottom, insets.bottom + 8)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.18), value: player.fast)
            .ignoresSafeArea()
            .onChange(of: size, initial: true) { _, size in
                if size.height > size.width { videoCentre = Self.centre(size: size, insets: insets, height: size.width * 9 / 16 * (zoomed ? Self.zoom : 1)) }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
        .dismisses(when: $leaving)
        .toolbar(.hidden, for: .navigationBar)
        // The bar is hidden, so UIKit's back swipes need turning back on (as Explore does).
        .background(EdgeSwipeBack().frame(width: 0, height: 0))
        .modifier(CinesTurnWatch(turned: turnedWith))
        // As it goes, the player is back in its own place already.
        .steadyCover(isPresented: Binding(get: { turned }, set: { on in if !on { player.goHome() }; turned = on }), slides: false) {
            CinesTurned(player: player, turn: turn, tapped: { player.toggle() }, hold: { hold($0) }, next: { goOn() }, close: { upright() })
        }
        .task { await open(tab) }
        .modifier(changes)
        .onAppear { appear() }
        .onDisappear { disappear() }
        .confirmationDialog("Remove \(removing?.name ?? "this title") from Planned?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { clip in
            Button("Remove from Planned", role: .destructive) { Task { await removePlanned(clip) } }
        } message: { _ in Text("It moves to Trash.") }
        .modifier(CinesSheets(showsHidden: $showsHidden, asksFresh: $asksFresh, startFresh: startFresh))
        .onChange(of: showsHidden) { _, shown in
            hiddenCount = memory.hiddenTitles.count
            if shown { player.leave() } else { player.back() }
        }
    }

    /// What the page does as things change (apart from `body`, which the compiler finds long enough).
    private var changes: CinesChanges {
        CinesChanges(player: player, current: current, sides: sides, tab: tab, goesOn: goesOn, count: feed.clips.count,
            moved: { old, id in
                leave(old)
                settle(on: id); showChrome()
                if let id, id != Self.tail { positions[tab] = id; Self.lastPositions[tab] = id }
            },
            sideways: { old in
                guard let clip = currentClip, (old[clip.id] ?? clip.id) != (sides[clip.id] ?? clip.id) else { return }
                if let before = old[clip.id].flatMap({ id in feed.sides[clip.id]?.first { $0.id == id } }) ?? Optional(clip) { left(before) }
                begin(side(of: clip))
            },
            tabbed: { old, new in
                positions[old] = current == Self.tail ? nil : current
                if let id = current, let clip = feeds[old]?.clips.first(where: { $0.id == id }) { left(clip) }
                Self.lastTab = new
                player.stop()
                Task { await open(new) }
            },
            paused: showChrome,
            refused: refused,
            ended: { if !turned, player.ended { goOn() } },
            looping: { if let clip = currentClip { player.loops = loops(side(of: clip)) } },
            // On the last page as more came: on to the first of them.
            grew: { old, new in
                if current == Self.tail, new > old, feed.clips.indices.contains(old), player.current == nil { current = feed.clips[old].id }
            })
    }

    // MARK: The feed

    private func clips(size: CGSize, insets: EdgeInsets) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(feed.clips) { clip in
                    page(clip, size: size, insets: insets).frame(width: size.width, height: size.height).id(clip.id)
                }
                status(size: size, insets: insets).frame(width: size.width, height: size.height).id(Self.tail)
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
    }

    /// After the last clip.
    @ViewBuilder private func status(size: CGSize, insets: EdgeInsets) -> some View {
        if let failure = feed.failure {
            CinesMessage(title: nil, text: failure, button: "Try again") { Task { if feed.clips.isEmpty { await open(tab) } else { await feed.loadMore(store) } } }
        } else if feed.dry, !feed.loading {
            CinesMessage(title: "That’s everything for now", text: "New clips come every day. You can also bring back the ones you’ve seen.", button: "Start fresh") { asksFresh = true }
        } else {
            CinesSkeleton(size: size, insets: insets, centre: Self.centre(size: size, insets: insets, height: size.width * 9 / 16))
        }
    }

    // MARK: Top

    /// Back, the tabs as plain text (the one you're on white, a line under it that slides), and •••.
    private var topBar: some View {
        HStack(spacing: 12) {
            Button { leaving = true } label: { CinesRound(symbol: "chevron.left") }
                .buttonStyle(.springPress).accessibilityLabel("Back").accessibilityIdentifier("cines-back")
            HStack(spacing: 0) {
                ForEach(CinesTab.allCases) { item in
                    if item != CinesTab.allCases.first { Spacer(minLength: 6).frame(maxWidth: 18) }
                    tabButton(item)
                }
            }
            Spacer(minLength: 0)
            menu
        }
        .shadow(color: .black.opacity(0.35), radius: 6)
    }
    private func tabButton(_ item: CinesTab) -> some View {
        Button {
            guard tab != item else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) { tab = item }
        } label: {
            Text(item.name).font(.app(size: 17, weight: tab == item ? .semibold : .medium)).lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(tab == item ? Color.white : Color.white.opacity(0.62))
                .padding(.bottom, 4)
                .overlay(alignment: .bottom) { if tab == item { Capsule().fill(.white).frame(height: 2).matchedGeometryEffect(id: "tab", in: underline) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(tab == item ? .isSelected : [])
            .accessibilityIdentifier("cines-tab-" + item.rawValue)
    }
    private var menu: some View {
        Menu {
            if let clip = currentClip {
                if hiddenCount > 0, memory.hidden(clip.route) {
                    Button("Show it again", systemImage: "eye") { bringBack(clip) }.accessibilityIdentifier("cines-show-again")
                } else {
                    Button("Not for me", systemImage: "nosign") { notForMe(clip) }.accessibilityIdentifier("cines-not-for-me")
                }
            }
            Toggle("Next clip by itself", isOn: $goesOn).accessibilityIdentifier("cines-next")
            Button { showsHidden = true } label: {
                Text("Hidden titles")
                if hiddenCount > 0 { Text("\(hiddenCount)") }
            }.accessibilityIdentifier("cines-hidden")
            Button("Start fresh", role: .destructive) { asksFresh = true }.accessibilityIdentifier("cines-fresh")
        } label: { CinesRound(symbol: "ellipsis") }
            .accessibilityLabel("Options").accessibilityIdentifier("cines-options")
    }

    // MARK: A clip

    /// How much smaller the backdrop's wash is drawn than it shows.
    private static let washScale: CGFloat = 8
    /// How much bigger a pinch makes the video's box (its sides are cut by the screen).
    private static let zoom: CGFloat = 1.25
    /// The right-hand buttons' height (three 46 pt circles with their names, 10 pt apart).
    private static let railHeight: CGFloat = 3 * (46 + 4 + 16) + 2 * 10
    private static func bottom(_ insets: EdgeInsets) -> CGFloat { insets.bottom + 18 }

    /// Where a wide clip's middle is: the middle of the screen (owner's call, 25 Nov 2026, and again on
    /// 24 Dec), or as near to it as clears the buttons.
    static func centre(size: CGSize, insets: EdgeInsets, height: CGFloat) -> CGFloat {
        let railTop = size.height - bottom(insets) - railHeight
        return max(insets.top + 56 + height / 2, min(size.height / 2, railTop - 8 - height / 2))
    }

    private func page(_ clip: CinesClip, size: CGSize, insets: EdgeInsets) -> some View {
        let active = clip.id == current
        let shown = !clip.short || !active || chromeShown
        // Zoomed (a pinch out): the box itself a quarter bigger, so the video is drawn taller and its
        // sides go past the screen's edges (scaling the picture inside the box left it the same size).
        let height = size.width * 9 / 16 * (zoomed ? Self.zoom : 1)
        let centre = Self.centre(size: size, insets: insets, height: height)
        // Between the video and the buttons' foot.
        let room = size.height - Self.bottom(insets) - centre - height / 2 - 24
        return ZStack(alignment: .bottom) {
            scene(clip, active: active, size: size, height: height, centre: centre)
            Group {
                if clip.short { shades(insets) }
                HStack(alignment: .bottom, spacing: 12) {
                    info(clip, room: clip.short ? size.height * 0.4 : room)
                    Spacer(minLength: 0)
                    rail(clip)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, Self.bottom(insets))
            }
            .opacity(shown ? (scrubbing && active ? 0.25 : 1) : 0)
            .animation(.easeOut(duration: 0.18), value: scrubbing)
            .allowsHitTesting(shown)
            if active {
                // Drag along it to move through the clip (it thickens while held).
                CinesSeekBar(player: player, bright: shown, scrubbing: $scrubbing)
                    .padding(.bottom, max(0, insets.bottom - 9)).padding(.horizontal, 14)
            }
        }
        .clipped()
        .overlay { if let burst, burst.clip == clip.id { CinesBurst(spot: burst).id(burst.at) } }
        .opacity(going == clip.id ? 0 : 1)
        .scaleEffect(going == clip.id && !reduceMotion ? 0.92 : 1)
    }

    /// Over a Short, soft shades so the tabs and the title read.
    private func shades(_ insets: EdgeInsets) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).frame(height: insets.top + 90)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom).frame(height: 300)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    /// The video and what's behind it, which take the taps, the held finger and the pinch.
    private func scene(_ clip: CinesClip, active: Bool, size: CGSize, height: CGFloat, centre: CGFloat) -> some View {
        let shown = side(of: clip)
        return ZStack {
            Color.black
            if clip.short {
                let scale = zoomed ? Self.zoom : 1
                stage(clip, active: active).frame(width: size.width * scale, height: size.height * scale)
                    .frame(width: size.width, height: size.height)
            } else {
                wash(clip, size: size)
                glow(shown, width: size.width, height: height).position(x: size.width / 2, y: centre)
                wide(clip, width: size.width, height: height).position(x: size.width / 2, y: centre)
                if let more = feed.sides[clip.id], !more.isEmpty {
                    CinesDots(count: more.count + 1, at: more.firstIndex { $0.id == shown.id }.map { $0 + 1 } ?? 0)
                        .position(x: size.width / 2, y: centre + height / 2 + 14)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture(count: 2).onEnded { tappedTwice(clip, at: $0.location) }
            .exclusively(before: SpatialTapGesture().onEnded { _ in tapped(clip) }))
        .gesture(CinesHold { if active { hold($0) } })
        // Pinch out: the video a little enlarged, its edges cut; pinch in: the whole picture again.
        .simultaneousGesture(MagnifyGesture().onEnded { value in
            let next = value.magnification > 1.06 ? true : value.magnification < 0.94 ? false : zoomed
            guard next != zoomed else { return }
            withAnimation(.smooth(duration: 0.3)) { zoomed = next }
            Haptics.play(.light)
        })
    }

    /// The backdrop as a soft wash: drawn at an eighth of the screen, blurred there and flattened, then
    /// scaled up (a full-screen blur on every page, two or three of them on screen while swiping, cost
    /// the most of anything in the app).
    private func wash(_ clip: CinesClip, size: CGSize) -> some View {
        Artwork(path: clip.backdrop ?? clip.poster, title: clip.name, initialsOnly: false)
            .frame(width: size.width / Self.washScale, height: size.height / Self.washScale)
            .blur(radius: 36 / Self.washScale, opaque: true).drawingGroup()
            .scaleEffect(Self.washScale)
            .frame(width: size.width, height: size.height).clipped().opacity(0.5)
            .overlay(LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
    }
    /// The clip's own picture round the video's edges, drawn small as the wash is.
    private func glow(_ clip: CinesClip, width: CGFloat, height: CGFloat) -> some View {
        Artwork(path: clip.still, title: clip.name, plainPlaceholder: true)
            .frame(width: (width + 28) / Self.washScale, height: (height + 28) / Self.washScale)
            .saturation(1.5).blur(radius: 30 / Self.washScale).padding(12).drawingGroup()
            .scaleEffect(Self.washScale)
            .frame(width: width, height: height).opacity(0.75)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    /// A wide clip, and more of its title sideways from it.
    private func wide(_ clip: CinesClip, width: CGFloat, height: CGFloat) -> some View {
        let all = [clip] + (feed.sides[clip.id] ?? []), shown = side(of: clip).id
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(all) { side in
                    stage(side, active: clip.id == current && side.id == shown)
                        .frame(width: zoomed ? width * Self.zoom : width, height: height)
                        .frame(width: width, height: height).clipped().id(side.id)
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: Binding<String?>(get: { sides[clip.id] ?? clip.id }, set: { if let id = $0, id != sides[clip.id] ?? clip.id { sides[clip.id] = id } }))
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain).accessibilityIdentifier("cines-video")
    }

    /// The player, with the clip's own still in the video's place until it plays. YouTube centres
    /// the video in the player (a Short is tall, a trailer wide), so the still is placed the same way.
    private func stage(_ clip: CinesClip, active: Bool) -> some View {
        let refused = player.refused.contains(clip.id)
        let own = active && !refused && player.playing && player.current == clip.id
        let showing = own && player.pictured != .none
        return ZStack {
            if !clip.short { Color.clear } else { Color.black }
            // (Under the video's first moments too: its page is clear until the first frames are drawn.)
            if !showing || player.pictured != .there {
                Color.clear.aspectRatio(clip.short ? CGFloat(9) / 16 : CGFloat(16) / 9, contentMode: .fit)
                    .overlay {
                        // Through the app's picture cache (decoded at the screen's size and kept): the
                        // system loader kept nothing, so a clip swiped back to loaded and flashed again.
                        Artwork(path: clip.still, title: clip.name, plainPlaceholder: true)
                            .background(Color.black)
                    }
                    .clipped()
                    .allowsHitTesting(false)
            }
            // (Turned sideways, the page over this one takes the player.)
            if active, !refused { CinesPlayerHost(player: player, holds: !turned).opacity(showing ? 1 : 0) }
            if refused {
                VStack(spacing: 10) {
                    Text("This clip can't play in the app.").font(.app(size: 14, weight: .semibold))
                    Button("Watch on YouTube") { openURL(clip.watchURL) }.buttonStyle(.bordered).tint(.white)
                }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.6))
            } else if active, player.paused {
                CinesPlaySign()
            } else if active, !showing {
                ProgressView().tint(.white).allowsHitTesting(false)
            }
        }
        .clipped()
        .accessibilityElement(children: active && showing ? .contain : .ignore)
        .accessibilityLabel(clip.kind + ", " + clip.name)
    }

    private func info(_ clip: CinesClip, room: CGFloat) -> some View {
        let shown = side(of: clip)
        let source = [shown.kind, feed.channels[shown.id]].compactMap { $0 }.joined(separator: " · ")
        // What's left for the synopsis once open: it never reaches the video.
        let height = max(40, room - 102)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if let why = clip.why {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle").font(.system(size: 12, weight: .bold)).foregroundStyle(Color(themed: "#b9a4ff"))
                        Text(why).font(.app(size: 13, weight: .semibold)).lineLimit(1)
                    }.padding(.bottom, 4)
                }
                Text(clip.name).font(.app(size: 21, weight: .semibold)).lineLimit(1)
                detail(clip)
            }.allowsHitTesting(false).accessibilityElement(children: .combine)
            if !clip.overview.isEmpty {
                CinesSynopsis(text: clip.overview, open: reading == clip.id, room: height) {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.34)) { reading = reading == clip.id ? nil : clip.id }
                    showChrome()
                }.padding(.top, 7)
            }
            Text(source).font(.app(size: 13)).foregroundStyle(.white.opacity(0.75)).lineLimit(1).padding(.top, 7)
                .allowsHitTesting(false).accessibilityIdentifier("cines-source")
            if let failure = failures[clip.id] {
                Text(failure).font(.app(size: 14)).foregroundStyle(.orange).lineLimit(2).padding(.top, 4).allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(clip.short ? 0.4 : 0), radius: 4)
    }
    /// "★ 8.4 · Show · 2022 · Drama, Mystery"
    private func detail(_ clip: CinesClip) -> some View {
        var words = AttributedString(clip.detail)
        words.foregroundColor = .white.opacity(0.75)
        if let rating = clip.rating {
            var score = AttributedString("★ " + rating.formatted(.number.precision(.fractionLength(1))))
            score.foregroundColor = Color(themed: "#ffd479"); score.font = .app(size: 15, weight: .semibold)
            var dot = AttributedString(" · ")
            dot.foregroundColor = .white.opacity(0.75)
            words = score + dot + words
        }
        return Text(words).font(.app(size: 15)).lineLimit(1)
    }

    // MARK: The buttons

    private func rail(_ clip: CinesClip) -> some View {
        let on = !player.muted || player.unmutesOnStart
        return VStack(spacing: 10) {
            planButton(clip)
            railButton("Details", symbol: "info.circle") { details(clip) }.accessibilityIdentifier("cines-details")
            railButton("Sound", symbol: on ? "speaker.wave.2.fill" : "speaker.slash.fill") { setSound(!on); showChrome() }
                .accessibilityLabel(on ? "Sound on. Turn sound off" : "Sound off. Turn sound on")
                .accessibilityIdentifier("cines-sound")
        }
    }

    /// Plan: + adds the title to Planned; a green tick while it's Planned (a tap takes it out); a
    /// title you've watched or are watching says so instead.
    @ViewBuilder private func planButton(_ clip: CinesClip) -> some View {
        let status = libraryID(clip).flatMap { store.title($0)?.status }
        let working = busy.contains(Self.key(clip))
        if let status, status != "planned" {
            CinesRailLabel(title: Self.stateName(status), symbol: status == "completed" ? "eye.fill" : "play.fill")
                .accessibilityElement(children: .combine).accessibilityIdentifier("cines-state")
        } else if status == "planned" {
            railButton("Planned", symbol: "checkmark", tint: Color(themed: "#30d158"), working: working) {
                if confirmDeletions { removing = clip } else { Task { await removePlanned(clip) } }
            }
            .accessibilityLabel("Planned. Remove " + clip.name + " from Planned")
            .accessibilityIdentifier("cines-planned")
        } else {
            let retry = failures[clip.id] != nil
            railButton(retry ? "Retry" : "Plan", symbol: retry ? "arrow.clockwise" : "plus", tint: retry ? .orange : .accentColor, working: working) {
                Task { await add(clip) }
            }
            .accessibilityLabel("Add " + clip.name + " to Planned")
            .accessibilityIdentifier("cines-plan")
        }
    }
    private func railButton(_ title: String, symbol: String, tint: Color? = nil, working: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { CinesRailLabel(title: title, symbol: symbol, tint: tint, working: working) }
            .buttonStyle(.springPress).disabled(working)
    }

    private static func stateName(_ status: String) -> String {
        switch status {
        case "completed": "Watched"
        case "watching": "Watching"
        case "paused", "on_hold": "Paused"
        case "dropped": "Dropped"
        default: "In library"
        }
    }
    private static func key(_ clip: CinesClip) -> String { CinesPicks.key(clip.route) }

    // MARK: Taps and fading

    /// A tap: over a Short whose buttons have faded, they come back; otherwise it pauses or plays
    /// (YouTube's player doesn't take taps).
    private func tapped(_ clip: CinesClip) {
        // The end of a held finger isn't a tap.
        guard clip.id == current, !player.fast, Date.now.timeIntervalSince(lifted) > 0.7 else { return }
        if clip.short, !chromeShown { showChrome(); return }
        player.toggle()
        showChrome()
    }
    /// Two taps plan the title, with a tick where the finger was; one that's planned stays so.
    private func tappedTwice(_ clip: CinesClip, at point: CGPoint) {
        guard clip.id == current else { return }
        showChrome()
        let status = libraryID(clip).flatMap { store.title($0)?.status }
        // No tick for one it can't add: watched already, or the diary is busy with something else.
        guard status == "planned" || status == nil && canPlan else { return }
        let spot = CinesBurst.Spot(clip: clip.id, point: point, at: .now)
        burst = spot
        Task {
            try? await Task.sleep(for: .seconds(0.9))
            if burst == spot { burst = nil }
        }
        if status == nil { Task { await add(clip) } }
    }
    private var canPlan: Bool {
        #if DEBUG
        if CinesSample.on { return true }
        #endif
        return store.canMutate
    }
    private func hold(_ on: Bool) {
        if on { guard player.playing, !player.paused else { return } } else if player.fast { lifted = .now }
        player.fast = on
    }

    /// Shows a Short's tabs, buttons and title, and fades them again three seconds later (not
    /// while it's paused or its synopsis is open). Wide clips keep theirs.
    private func showChrome() {
        fading?.cancel()
        if !chromeShown { withAnimation(.easeOut(duration: 0.2)) { chromeShown = true } }
        guard currentClip?.short == true, !player.paused, reading == nil else { return }
        fading = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, currentClip?.short == true, !player.paused, reading == nil else { return }
            withAnimation(.easeOut(duration: 0.45)) { chromeShown = false }
        }
    }

    // MARK: Turning the phone

    /// The phone was turned: a wide clip goes over the whole screen, and back as it's upright again.
    private func turnedWith(_ way: UIDeviceOrientation) {
        if way.isLandscape, !turned, inFront, let clip = currentClip, !clip.short, !player.refused.contains(side(of: clip).id),
           removing == nil, !showsHidden, !asksFresh {
            turn.open(centre: videoCentre)
            follow(clip)
            turned = true
        } else if turned { turn.phone(way) }
    }
    private func upright() { if turned { turn.upright() } }
    /// What the page over this one shows.
    private func follow(_ clip: CinesClip) {
        let shown = side(of: clip)
        turn.clip = shown
        turn.source = [shown.kind, feed.channels[shown.id]].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Coming and going

    private func appear() {
        if !inFront { arrived = .now }
        inFront = true
        hiddenCount = memory.hiddenTitles.count
        player.back(); showChrome()
    }
    private func disappear() {
        // Under the clip turned sideways, this page is still the one in use.
        guard !turned else { return }
        inFront = false
        leave(current); player.leave(); fading?.cancel()
    }

    /// A tab's clips. Back to a tab, the clip you were on comes back at once (it used to wait for
    /// YouTube to answer about the tab's first three clips, so one slow answer held it up). New to a
    /// tab, only the first clip is waited for, checked with YouTube before it plays (one it won't play
    /// here leaves the feed, and the next is checked); the next two are checked alongside.
    private func open(_ tab: CinesTab) async {
        // A new visit starts on new clips, not on the one you left an hour or a day ago.
        if current == nil || current == Self.tail, memory.visit() {
            for feed in feeds.values { feed.startAfresh() }
            positions = [:]; Self.lastPositions = [:]
        }
        let feed = feeds[tab]!
        feed.refresh(keeping: [current, positions[tab]].compactMap { $0 }.first { id in feed.clips.contains { $0.id == id } })
        if feed.clips.isEmpty {
            await feed.loadMore(store)
            // Being loaded already (the page after the last asks too): those are the ones to open on.
            while feed.loading, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(80)) }
        }
        // The clip on screen when you come back (from a title's page: this ran again and went to the
        // tab's first clip), else where you were in this tab.
        let saved = [current, positions[tab]].compactMap { $0 }.first { saved in feed.clips.contains { $0.id == saved } }
        if saved == nil {
            let others = feed.clips.prefix(3).dropFirst().map(\.id)
            Task {
                await withTaskGroup(of: Void.self) { group in
                    for id in others { group.addTask { _ = await feed.check(id) } }
                }
            }
            for _ in 0..<5 {
                guard let first = feed.clips.first?.id, !(await feed.check(first)) else { break }
            }
        }
        guard self.tab == tab, let id = saved ?? feed.clips.first?.id else { return }
        if current == id { settle(on: id); showChrome() } else { current = id }
    }

    /// A clip came on screen: play it, check the next few with YouTube, and load more near the end.
    private func settle(on id: String?) {
        reading = nil
        let feed = feed
        guard let id, let index = feed.clips.firstIndex(where: { $0.id == id }) else {
            // The page after the last: look again for more.
            if id == Self.tail { player.stop(); Task { await feed.loadMore(store) } }
            return
        }
        let clip = feed.clips[index]
        begin(side(of: clip))
        memory.stay()
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            if current == id { await feed.loadSides(of: clip, store) }
        }
        let ahead = feed.clips.dropFirst(index + 1).prefix(3).map(\.id)
        Task { for next in ahead { _ = await feed.check(next) } }
        if index >= feed.clips.count - 4 { Task { await feed.loadMore(store) } }
    }
    /// Plays a clip, the feed's or one sideways from it.
    private func begin(_ clip: CinesClip) {
        player.loops = loops(clip)
        // YouTube starts muted, and has its sound turned on as it plays.
        if sound, player.muted { player.unmutesOnStart = true }
        player.play(clip.id)
        arrived = .now
        // It played for a moment, not just passed on the way: it won't come again. (One that was still loading
        // when you moved on counted too, and was never seen.)
        Task {
            for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(200))
                guard player.current == clip.id else { return }
                if player.playing, player.watched * player.duration >= 0.8 { memory.shown(clip); return }
            }
        }
    }
    /// Shorts start again; a trailer does when the next clip doesn't come by itself (nor with
    /// VoiceOver, which would lose its place).
    private func loops(_ clip: CinesClip) -> Bool { clip.short || !goesOn || UIAccessibility.isVoiceOverRunning }

    /// A trailer played to its end: on to the next clip (sideways, the next wide one).
    private func goOn() {
        guard let current, let index = feed.clips.firstIndex(where: { $0.id == current }), inFront, removing == nil, !showsHidden, !asksFresh, !scrubbing, reading == nil,
              let next = feed.clips.dropFirst(index + 1).first(where: { !turned || !$0.short }) else { if inFront { player.replay() }; return }
        guard turned else { withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) { self.current = next.id }; return }
        // Covered, this page doesn't hear of the change until it's back: the next clip starts from here.
        leave(current)
        self.current = next.id
        begin(side(of: next)); follow(next)
        if index >= feed.clips.count - 5 { Task { await feed.loadMore(store) } }
    }
    /// YouTube wouldn't play the clip after all (a region block, say): on to the next one, or back from
    /// one sideways to the title's own.
    private func refused() {
        guard let current, let index = feed.clips.firstIndex(where: { $0.id == current }), player.refused.contains(side(of: feed.clips[index]).id) else { return }
        let next = side(of: feed.clips[index]).id == current ? feed.clips.dropFirst(index + 1).first?.id : nil
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard self.current == current else { return }
            withAnimation(.smooth) { if let next { self.current = next } else { sides[current] = nil } }
        }
    }

    /// What you made of a clip, from how long you stayed.
    private func leave(_ id: String?) {
        guard let id, let clip = feed.clips.first(where: { $0.id == id }) else { return }
        left(side(of: clip))
    }
    private func left(_ clip: CinesClip) {
        // One that never played says nothing, nor one you've just hidden.
        guard player.current == clip.id, !player.refused.contains(clip.id), player.duration > 0, !memory.hidden(clip.route) else { return }
        // The time it played, not that it lay paused, or the app was away.
        let stayed = Date.now.timeIntervalSince(arrived), played = player.watched * player.duration
        memory.left(clip, share: player.watched, seconds: stayed < 3 ? stayed : min(stayed, max(3, played)))
    }

    // MARK: Actions

    private func setSound(_ on: Bool) {
        sound = on
        if !on { player.unmutesOnStart = false; player.muted = true }
        else if player.playing { player.muted = false }
        else { player.unmutesOnStart = true }
    }

    /// Not for me: the clip goes, the next comes, and Undo is there for a moment.
    private func notForMe(_ clip: CinesClip) {
        guard let index = feed.clips.firstIndex(where: { $0.id == clip.id }) else { return }
        memory.hide(clip)
        hiddenCount = memory.hiddenTitles.count
        let next = feed.clips.dropFirst(index + 1).first { $0.route != clip.route }?.id ?? Self.tail
        withAnimation(.smooth(duration: 0.28)) { going = clip.id; hidden = clip }
        Task {
            try? await Task.sleep(for: .seconds(0.26))
            for other in feeds.values { other.drop(clip.route, below: other.tab == tab ? clip.id : nil) }
            if current == clip.id { withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { current = next } }
            try? await Task.sleep(for: .seconds(0.6))
            if going == clip.id { going = nil }
        }
    }
    private func bringBack(_ clip: CinesClip) {
        memory.unhide(clip.route)
        hiddenCount = memory.hiddenTitles.count
        going = nil
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { hidden = nil; if feed.clips.contains(where: { $0.id == clip.id }) { current = clip.id } }
    }
    /// What you've seen can come again, in every tab.
    private func startFresh() {
        memory.startFresh()
        for each in feeds.values { each.reset() }
        positions = [:]; Self.lastPositions = [:]; sides = [:]; hidden = nil
        player.stop()
        current = nil
        Task { await open(tab) }
    }

    private func libraryID(_ clip: CinesClip) -> String? {
        store.libraryIdentity(CatalogItem(id: clip.route.id, mediaType: clip.route.kind, name: clip.name))
    }

    private func details(_ clip: CinesClip) {
        memory.opened(clip)
        if let id = libraryID(clip), store.title(id) != nil { router.openTitle(id, tab: router.selectedTab) }
        else { router.push(clip.route, tab: router.selectedTab) }
    }

    /// Plan: the title joins the diary as Planned, as Search's + does (its full details read first).
    private func add(_ clip: CinesClip) async {
        let key = Self.key(clip)
        guard store.canMutate, busy.insert(key).inserted else { return }
        defer { busy.remove(key) }
        failures[clip.id] = nil
        do {
            let browse = try await store.browse(clip.route)
            if await store.importTitle(browse.details, category: browse.details.suggestedCategory) == nil {
                failures[clip.id] = store.error ?? "This title couldn't be added."
            } else { memory.planned(clip); Haptics.play(.light) }
        } catch {
            failures[clip.id] = FriendlyError.message(error)
        }
    }

    private func removePlanned(_ clip: CinesClip) async {
        let key = Self.key(clip)
        guard let id = libraryID(clip), let title = store.title(id), title.status == "planned", busy.insert(key).inserted else { return }
        defer { busy.remove(key) }
        if await store.trash(title) { Haptics.play(.light) }
    }
}
