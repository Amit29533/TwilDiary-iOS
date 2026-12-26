import SwiftUI
import UIKit
import TwilDiaryCore

/// Owner's Home design: a full-bleed Continue watching backdrop behind the header, a wide
/// Explore button, This week, Up next posters, New episodes and Recently watched.
struct HomeView: View {
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @State private var clock = Date.now
    @State private var upcomingLimit = 3
    @State private var visibleArtwork = ""
    /// Changes only when vertical scrolling starts or settles, never per frame.
    @State private var scrolling = false
    @SceneStorage("home.continue.title") private var continueSelection = ""
    @AppStorage("homeHistoryGrid") private var historyGrid = false
    @AppStorage("upcomingGrid") private var upcomingGrid = true
    /// Settings → Customise: Home's sections in your order, and Continue watching at the top.
    @AppStorage(HomeSection.key) private var homeLayout = ""
    @AppStorage(HomeSection.continueKey) private var showContinue = true
    var body: some View {
        let now = store.isPreview ? store.now : clock
        let request = store.homeProjectionRequest(at: now)
        ZStack {
            // A missing projection is still loading. Only a loaded diary with no
            // watching titles should show the shorter Home header.
            if let projection = store.homeProjection {
                dashboard(projection, now: now)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    header(overArtwork: false)
                    VStack(spacing: 16) {
                        if showContinue { RoundedRectangle(cornerRadius: 20).frame(height: 200) }
                        HStack(spacing: 10) {
                            ForEach(0..<3, id: \.self) { _ in RoundedRectangle(cornerRadius: 18).frame(height: 80) }
                        }
                        RoundedRectangle(cornerRadius: 20).frame(height: 168)
                            .overlay { ProgressView().accessibilityLabel("Opening your diary") }
                    }.foregroundStyle(HomeStyle.card).padding(.horizontal, 16)
                    Spacer(minLength: 0)
                }
            }
        }
        .task(id: request) { await store.prepareHomeProjection(request) }
        // Favourites are kept on the server; one small read per session brings them up to date.
        .onChange(of: scenePhase) { _, phase in if phase == .active { clock = store.now } }
        .task {
            clock = store.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                clock = store.now
            }
        }
    }
    private func dashboard(_ projection: DiaryStore.HomeProjection, now: Date) -> some View {
        let overview = projection.overview
        let watching = projection.watching
        let recent = projection.recent
        return ScrollViewReader { reader in
            EdgeToEdgeScroll(darkTop: !watching.isEmpty && showContinue) {
            VStack(alignment: .leading, spacing: 0) {
                if watching.isEmpty || !showContinue { header(overArtwork: false) } else { continueSection(watching) }
                HomeShelfStack {
                    // Your order and choice of sections (Settings → Customise).
                    ForEach(HomeSection.layout(homeLayout).visible.compactMap(HomeSection.init(rawValue:))) { section in
                        homeSection(section, overview: overview, recent: recent, now: now)
                            .id(section)
                            .modifier(RevealChangedShelf(reader: reader, section: section,
                                layout: section == .recent ? historyGrid : section == .newEpisodes && upcomingGrid))
                    }
                }
                .padding(.horizontal, 16).padding(.top, watching.isEmpty || !showContinue ? 8 : 30).padding(.bottom, 24)
            }
        }
        .contentMargins(.bottom, 90, for: .scrollContent)
        .onScrollPhaseChange { _, phase in
            // The automatic carousel step must not animate mid-fling under the finger.
            let active = phase != .idle
            if scrolling != active { scrolling = active }
        }
        .refreshable { clock = store.now; await store.refresh() }
        }
    }
    private func plannedSubtitle(_ title: MediaTitle) -> String {
        title.isSeries ? title.categoryName : ([title.category == "anime-movie" ? "Anime movie" : "Movie"] + [title.runtimeMinutes.map(DiaryDate.duration)].compactMap { $0 }).joined(separator: " · ")
    }
    /// One of Home's sections (Settings → Customise orders them and hides any but the shortcuts).
    @ViewBuilder private func homeSection(_ section: HomeSection, overview: HomeOverview, recent: [HistoryEntry], now: Date) -> some View {
        switch section {
        case .shortcuts:
                // Explore is systematic discovery; Canvas is for browsing artwork at random; Cines is
                // trailers and clips, swiped as reels are. All three across the screen (owner's choice, 24 Dec
                // 2026: two fitted, and Cines waited off to the side).
                let pictures = ShortcutPictures.today(store, now: now)
                HStack(spacing: 10) {
                    NavigationLink(value: AppDestination.explore) { HomeShortcut(name: "Explore", icon: "compass", pictures: pictures.explore) }.buttonStyle(.springPress).accessibilityIdentifier("explore-shortcut")
                    NavigationLink(value: AppDestination.canvas) { HomeShortcut(name: "Canvas", icon: "layout-grid", pictures: pictures.canvas) }.buttonStyle(.springPress).accessibilityIdentifier("canvas-shortcut")
                    NavigationLink(value: AppDestination.cines) { HomeShortcut(name: "Cines", icon: "clapperboard", pictures: pictures.cines, plays: true) }.buttonStyle(.springPress).accessibilityIdentifier("cines-shortcut")
                }
        case .week:
                VStack(alignment: .leading, spacing: Gap.heading) {
                    HomeSectionHeader(title: "This week") {
                        Button { router.statsWeek() } label: { HomeRoundIcon() }.buttonStyle(SectionMoreStyle()).accessibilityLabel("This week’s statistics").accessibilityIdentifier("home-stats")
                    }
                    HomeWeekCard(overview: overview, now: now)
                }
        case .upNext:
                if !overview.planned.isEmpty {
                    VStack(alignment: .leading, spacing: Gap.heading) {
                        HomeSectionHeader(title: "Up next") {
                            Button { router.library("planned") } label: { HomeRoundIcon() }.buttonStyle(SectionMoreStyle()).accessibilityLabel("Planned").accessibilityIdentifier("home-upnext-more")
                        }
                        if overview.planned.count == 1, let title = overview.planned.first {
                    CardLink(value: title.id) {
                        PlannedTitleRow(title: title, subtitle: plannedSubtitle(title))
                    }.buttonStyle(.springPress).accessibilityIdentifier("home-planned-" + title.id)
                } else {
                    ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(overview.planned.prefix(12)) { title in
                                        CardLink(value: title.id) {
                                            HomePoster(artwork: title.poster, name: title.name,
                                                       subtitle: plannedSubtitle(title),
                                                       score: title.communityScore)
                                        }.buttonStyle(.springPress).accessibilityIdentifier("home-planned-" + title.id).shelfTransition()
                                    }
                                }.scrollTargetLayout()
                            }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
                }
                    }
                }
        case .saved:
                // Your saved Library filters, each a shelf.
                if !SavedFilters.shared.all.isEmpty { HomeSavedShelves() }
        case .recommended:
                let seeds = Self.recommendationSeeds(recent)
                if !seeds.isEmpty { HomeRecommendedShelf(seeds: seeds) }
        case .favourites:
                // Recently hearted cast and characters together, right under Up next; › opens them by kind.
                let favourites = FavouritesStore.shared.items
                let favouriteShows = store.favouriteTitles
                if !favourites.isEmpty || !favouriteShows.isEmpty {
                    VStack(alignment: .leading, spacing: Gap.heading) {
                        HomeSectionHeader(title: "Favourites", icon: "heart.fill") {
                            NavigationLink(value: AppDestination.favourites) { HomeRoundIcon() }.buttonStyle(SectionMoreStyle()).accessibilityLabel("All favourites").accessibilityIdentifier("home-favourites")
                        }
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(favouriteShows.prefix(6)) { show in
                                    CardLink(value: show.id) {
                                        HomeFavouriteCircle(artwork: show.poster, name: show.name,
                                                            detail: [show.year.map(String.init), show.category == "anime" ? "Anime" : show.category == "anime-movie" ? "Anime movie" : show.isSeries ? "Show" : "Movie"].compactMap { $0 }.joined(separator: ", "))
                                    }.buttonStyle(.springPress).accessibilityIdentifier("home-favourite-show-" + show.id).shelfTransition()
                                }
                                ForEach(favourites.prefix(12)) { item in FavouriteLink(item: item, homeCard: true).shelfTransition() }
                            }.scrollTargetLayout()
                        }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
                    }
                }
        case .newEpisodes:
                VStack(alignment: .leading, spacing: Gap.heading) {
                    HomeSectionHeader(title: "New episodes") {
                        StudioLayoutSwitch(grid: $upcomingGrid, identifier: "upcoming-layout", gridTitle: "Cards")
                        NavigationLink(value: AppDestination.calendar) { HomeRoundIcon() }.buttonStyle(SectionMoreStyle()).accessibilityLabel("Airing calendar").accessibilityIdentifier("home-calendar-more")
                    }
                    VStack(alignment: .leading, spacing: Gap.heading) {
                        if overview.upcoming.isEmpty {
                            Text("No upcoming air dates in your library for the next 30 days.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                                .cardSurface(20)
                                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                        } else if upcomingGrid {
                            ScrollView(.horizontal) {
                                LazyHStack(alignment: .top, spacing: 12) {
                                    ForEach(overview.upcoming.prefix(12)) { item in
                                        CardLink(value: SavedTitleRoute(id: item.title.id, season: item.episode.season, focusEpisodes: false)) { HomeNewEpisodeCard(item: item) }
                                            .buttonStyle(.springPress).accessibilityIdentifier("home-upcoming-" + item.title.id)
                                    }
                                }.scrollTargetLayout()
                            }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
                        } else {
                            VStack(spacing: 10) {
                                ForEach(overview.upcoming.prefix(upcomingLimit)) { item in
                                    CardLink(value: SavedTitleRoute(id: item.title.id, season: item.episode.season, focusEpisodes: false)) { HomeNewEpisodeRow(item: item) }
                                        .buttonStyle(.plain).accessibilityIdentifier("home-upcoming-" + item.title.id)
                                }
                                if overview.upcoming.count > upcomingLimit { Button("Show more episodes") { upcomingLimit += 5 }.font(.app(size: 14, weight: .semibold)) }
                            }
                        }
                    }
                    .layoutFade(upcomingGrid)
                    .modifier(EpisodeShelfHeight(cards: upcomingGrid))
                }
        case .recent:
                let groups = RecentWatchGroup.make(recent, limit: 3)
                if !groups.isEmpty {
                    VStack(alignment: .leading, spacing: Gap.heading) {
                        HomeSectionHeader(title: "Recently watched") {
                            StudioLayoutSwitch(grid: $historyGrid, identifier: "home-history-layout", gridTitle: "Cards")
                            NavigationLink(value: AppDestination.history) { HomeRoundIcon() }.buttonStyle(SectionMoreStyle()).accessibilityLabel("All history").accessibilityIdentifier("home-history-more")
                        }
                        VStack(alignment: .leading, spacing: Gap.heading) {
                            if historyGrid {
                                ScrollView(.horizontal) {
                                    LazyHStack(alignment: .top, spacing: 12) {
                                        ForEach(groups) { group in
                                            CardLink(value: group.title.id) { HomeRecentCard(group: group, now: store.now) }.buttonStyle(.springPress).accessibilityIdentifier("home-history-event-" + group.id)
                                        }
                                    }
                                }.scrollIndicators(.hidden).scrollClipDisabled()
                            } else if Studio.on(.groupedRecent) {
                                // Studio: one card, rows divided by an inset hairline, smaller stills.
                                VStack(spacing: 0) {
                                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                                        if index > 0 { Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, 94) }
                                        CardLink(value: group.title.id) { StudioRecentRow(group: group, now: store.now) }
                                            .buttonStyle(.plain).accessibilityIdentifier("home-history-event-" + group.id)
                                    }
                                }.background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            } else {
                                VStack(spacing: 10) {
                                    ForEach(groups) { group in
                                        CardLink(value: group.title.id) {
                                            HomeRow(artwork: group.title.backdrop ?? group.title.poster, name: group.title.name, chip: group.episodeText,
                                                    detail: nil, date: group.day(now: store.now))
                                        }.buttonStyle(.plain).accessibilityIdentifier("home-history-event-" + group.id)
                                    }
                                }
                            }
                        }.layoutFade(historyGrid)
                    }
                }
        }
    }
    /// The titles a swipe either way reaches from this one (the carousel goes round).
    private static func neighbours(of current: MediaTitle, in titles: [MediaTitle]) -> [MediaTitle] {
        guard titles.count > 1, let at = titles.firstIndex(where: { $0.id == current.id }) else { return [] }
        let next = titles[(at + 1) % titles.count], previous = titles[(at - 1 + titles.count) % titles.count]
        return next.id == previous.id ? [next] : [next, previous]
    }
    /// True full screen: the whole header scrolls away with the artwork.
    private func header(overArtwork: Bool) -> some View { PageHeader(name: "TwilDiary", overArtwork: overArtwork) }
    /// The shade over the backdrop: darker at the top (the title and status bar), then into the page from
    /// the middle down. Into black it reads as the page in dark mode, and was a heavy black block on a
    /// white one: in light mode it goes into white, and the words on it are dark (owner's pick A, 26 Dec 2026).
    static func shade(light: Bool, page: Color) -> [Gradient.Stop] {
        guard light else {
            return [.init(color: .black.opacity(0.74), location: 0), .init(color: .black.opacity(0.48), location: 0.18), .init(color: .black.opacity(0.08), location: 0.38),
                    .init(color: .black.opacity(0.72), location: 0.55), .init(color: .black.opacity(0.93), location: 0.78), .init(color: .black, location: 1)]
        }
        return [.init(color: .black.opacity(0.66), location: 0), .init(color: .black.opacity(0.44), location: 0.18), .init(color: .black.opacity(0), location: 0.4),
                .init(color: page.opacity(0), location: 0.4), .init(color: page.opacity(0.6), location: 0.55), .init(color: page.opacity(0.92), location: 0.67), .init(color: page, location: 0.82)]
    }
    /// The selected title's backdrop fills the top of the page, under the status bar and header,
    /// and fades into the page so the text below it stays readable.
    private func continueSection(_ titles: [MediaTitle]) -> some View {
        let current = titles.first { $0.id == visibleArtwork } ?? titles.first { $0.id == continueSelection } ?? titles[0]
        let light = scheme == .light && ThemeStore.current.native
        return VStack(alignment: .leading, spacing: 0) {
            // White on the picture's dark top in both.
            PageHeader(name: "TwilDiary", overArtwork: true, titleShadow: light).environment(\.colorScheme, light ? .dark : scheme)
            Spacer(minLength: 72)
            // "CONTINUE WATCHING" sits inside each page, right above its title.
            ContinueWatchingCarousel(titles: titles, selection: $continueSelection, visibleArtwork: $visibleArtwork, automaticAllowed: !scrolling).padding(.horizontal, 8)
        }.background(alignment: .top) {
            // The art fills the section and reaches just under the status bar. It used to reach 140 pt
            // higher, which enlarged a 16:9 backdrop about 2x and cut off half of it; with only the
            // status bar's height it is enlarged about 1.7x, so more of the picture shows.
            GeometryReader { proxy in
            PullStretchArt(content: ZStack {
                Artwork(path: heroArtwork(current), title: current.name).id(current.id)
                    .transition(reduceMotion ? .identity : .opacity)
            }.animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: current.id).overlay {
                    LinearGradient(stops: Self.shade(light: light, page: ThemeStore.current.canvas), startPoint: .top, endPoint: .bottom)
                })
                // The backdrops either side of the one showing (a swipe either way), ready ahead; again as you
                // swipe. Every watching title's was decoded at once: thirty full-width pictures, more than
                // the picture cache holds, so it kept pushing out its own.
                .task(id: Self.neighbours(of: current, in: titles).map { heroArtwork($0) ?? "" } + [String(Int(proxy.size.width))]) {
                    // The same size Artwork asks for (its frame here), so each is already decoded.
                    let pixels = Double(max(proxy.size.width, proxy.size.height + Self.artLift) * displayScale)
                    for title in Self.neighbours(of: current, in: titles) {
                        guard !Task.isCancelled else { return }
                        if let request = PublicArtworkRequest(path: heroArtwork(title), pixels: pixels) {
                            _ = await PublicArtworkCache.shared.image(request)
                        }
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height + Self.artLift)
                .offset(y: -Self.artLift).id(current.id).transition(.opacity)
            }
            // On the container (outside the art's identity), so switching titles cross-fades
            // instead of cutting from one picture to the next.
            .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: current.id)
            .allowsHitTesting(false).accessibilityHidden(true)
        }.nativeHero(melts: light)
    }
    /// Recently watched titles that TMDB knows, newest first, each once.
    private static func recommendationSeeds(_ recent: [HistoryEntry]) -> [MediaTitle] {
        var seen = Set<String>(), seeds: [MediaTitle] = []
        for entry in recent where entry.title.tmdbId != nil && seen.insert(entry.title.id).inserted { seeds.append(entry.title) }
        return seeds
    }
    /// The picture Home's hero shows for a title: the first backdrop it showed this session.
    /// Each refresh rebuilds the diary, and a title could come back for a moment without its
    /// backdrop (the poster then filled in) or with another copy of it: the hero flashed.
    private func heroArtwork(_ title: MediaTitle) -> String? {
        // Kept per TMDB entry too: a title fixed to another entry shows its new backdrop at once.
        let key = title.id + "|" + (title.tmdbId.map(String.init) ?? "")
        if let kept = Self.heroArt[key] { return kept }
        guard let backdrop = title.backdrop else { return title.poster }
        Self.heroArt[key] = backdrop
        return backdrop
    }
    @MainActor private static var heroArt: [String: String] = [:]
    /// Just enough to reach under the status bar; pulling down stretches the art instead of revealing a gap.
    private static let artLift: CGFloat = 64
}

/// Home's hero art. Pulling the page down to refresh zooms it from its bottom edge by exactly the
/// gap that opens above it, so its top stays at the top of the screen.
///
/// The zoom is set by UIKit, from the scroll view itself, in the same moment the scroll view moves:
/// SwiftUI-side versions (a remembered resting position, the scroll geometry, the drawn position)
/// could be a frame early or late when a refresh starts (the haptic, as the spinner's room is added),
/// and the poster flashed at the wrong zoom for that frame.
private struct PullStretchArt<Content: View>: UIViewRepresentable {
    let content: Content
    func makeUIView(context: Context) -> PullStretchHost<Content> { PullStretchHost(content) }
    func updateUIView(_ view: PullStretchHost<Content>, context: Context) { view.host.rootView = content }
}

/// The host, weakly, for UIKit's observation callback (which Swift sees as able to run anywhere;
/// UIKit calls it on the main thread, and the host is only touched there).
private final class WeakHost<Host: AnyObject>: @unchecked Sendable {
    weak var value: Host?
    init(_ value: Host) { self.value = value }
}

private final class PullStretchHost<Content: View>: UIView {
    let host: UIHostingController<Content>
    private var observation: NSKeyValueObservation?
    private weak var scrollView: UIScrollView?
    init(_ content: Content) {
        host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(host.view)
    }
    required init?(coder: NSCoder) { nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        observation = nil; scrollView = nil
        var view = superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        guard window != nil, let scroll = view as? UIScrollView else { return }
        scrollView = scroll
        // Called by UIKit on the main thread, inside the same change that moves the page.
        let target = WeakHost(self)
        observation = scroll.observe(\.contentOffset, options: [.new]) { _, _ in
            MainActor.assumeIsolated { target.value?.stretch() }
        }
        stretch()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        host.view.bounds = CGRect(origin: .zero, size: bounds.size)
        host.view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        stretch()
    }
    private func stretch() {
        guard let window, let scrollView, bounds.height > 0 else { return }
        let top = convert(CGPoint.zero, to: window).y
        let edge = scrollView.superview?.convert(scrollView.frame, to: window).minY ?? 0
        let gap = max(0, top - edge)
        let scale = 1 + gap / bounds.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // Scaled about the middle, then raised by half the growth: the bottom edge stays put.
        host.view.transform = CGAffineTransform(translationX: 0, y: -gap / 2).scaledBy(x: scale, y: scale)
        CATransaction.commit()
    }
}


/// Measure the new layout at its natural height, but reveal it only as fast
/// as the following shelf moves. Preserve horizontal edge-to-edge scrolling.
private struct EpisodeShelfHeight: ViewModifier {
    let cards: Bool
    @State private var height: CGFloat?
    @State private var measuredLayout: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                let switching = measuredLayout != nil && measuredLayout != cards
                measuredLayout = cards
                withAnimation(switching && !reduceMotion ? .smooth(duration: 0.22) : nil) {
                    height = newHeight
                }
            }
            .frame(height: height, alignment: .top)
            .padding(.horizontal, 16).clipped().padding(.horizontal, -16)
    }
}

private struct RevealChangedShelf: ViewModifier {
    let reader: ScrollViewProxy
    let section: HomeSection
    let layout: Bool
    @State private var needsRoom = false
    @State private var previousHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        // At the end of the scroll range a shorter shelf would clamp the offset.
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if section == .recent, !layout, height > 0 { previousHeight = height }
            }
            .frame(minHeight: section == .recent && layout ? previousHeight : nil, alignment: .top)
            .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)) else { return false }
            // Only reveal a shelf when even its header and first row would be obscured.
            return viewport.maxY > 0 && viewport.maxY < 120
        } action: { needsRoom = $0 }
        .onChange(of: layout) { _, _ in
            guard needsRoom else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                reader.scrollTo(section, anchor: .bottom)
            }
        }
    }
}

/// Only visible shelves contribute spacing. Saved filters and recommendations
/// can be empty even when the corresponding section is enabled.
private struct HomeShelfStack: Layout {
    private func measure(_ proposal: ProposedViewSize, _ subviews: Subviews, at origin: CGPoint? = nil) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let offered = ProposedViewSize(width: width, height: nil)
        var height: CGFloat = 0
        for shelf in subviews {
            let size = shelf.sizeThatFits(offered)
            if size.height > 0 && height > 0 { height += Gap.section }
            if let origin {
                shelf.place(at: CGPoint(x: origin.x, y: origin.y + height), anchor: .topLeading, proposal: offered)
            }
            height += max(0, size.height)
        }
        return CGSize(width: width, height: height)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        measure(proposal, subviews)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = measure(ProposedViewSize(width: bounds.width, height: nil), subviews, at: bounds.origin)
    }
}
