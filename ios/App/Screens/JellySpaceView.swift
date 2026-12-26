import SwiftUI
import TwilDiaryCore

/// A library, folder, show or season to open in JellySpace.
struct JellyFolderRoute: Hashable {
    let id: String
    let name: String
    let kind: String
    /// A library's type ("music" shows Albums, Artists and Folders).
    var type: String? = nil
}

/// The home's last load, kept while the app runs: JellySpace opens on it at once and refreshes
/// behind it (at most once a minute, and after watching something).
@MainActor enum JellyHomeCache {
    /// The server and user they were loaded for.
    static var server: String?
    static var at: Date?
    static var libraries: [JellyfinLibrary] = []
    static var resume: [JellyfinClient.Item] = []
    static var favourites: [JellyfinClient.Item] = []
    static var collections: [JellyfinClient.Item] = []
    static var latest: [String: [JellyfinClient.Item]] = [:]
    static var nextUp: [JellyfinClient.Item] = []
    static var forYou: JellyForYou?
    /// How many titles each library holds, once asked.
    static var counts: [String: Int] = [:]
    /// Discover's shelves, and the server, user and hidden libraries they were drawn for.
    static var discover: JellyDiscover?
    static var discoverKey: String?
    /// Another server: nothing of the last one's.
    static func forget() {
        server = nil; at = nil; libraries = []; resume = []; favourites = []; collections = []
        latest = [:]; nextUp = []; forYou = nil; counts = [:]; discover = nil; discoverKey = nil
    }
}

/// JellySpace's Home tab: your Jellyfin server, played by AetherEngine straight from the file (Jellyfin's
/// static stream, nothing converted). For You (the top poster, Continue Watching, the rows picked from
/// your diary, what's newest); a library's own rows behind its chip; every genre behind Categories. Any
/// library or folder opens in JellyFolderPage. JellySpace opens from the TwilDiary logo on the diary's
/// Home, with tabs of its own. The player is JellyPlayerView.
struct JellySpaceView: View {
    @PosterSizing private var posterSize
    /// Names under posters (Settings → JellySpace → Home → Posters → Titles); off is the Netflix look:
    /// bigger posters, close together, with small corners.
    @AppStorage(JellyPrefs.captionsKey) private var captions = true
    @AppStorage(JellyPrefs.rowsKey) private var rowsRaw = ""
    /// My Media's order (Settings → JellySpace → My Media).
    @AppStorage(JellyPrefs.mediaOrderKey) private var mediaOrderRaw = ""
    @AppStorage(JellyPrefs.hiddenRowsKey) private var hiddenRowsRaw = ""
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    /// Libraries switched off for recommendations (Settings → JellySpace → Home → My Media).
    @AppStorage(JellyRecommendOff.key) private var recommendOffRaw = ""
    @State private var resume: [JellyfinClient.Item] = []
    @State private var libraries: [JellyfinLibrary] = []
    @State private var latest: [String: [JellyfinClient.Item]] = [:]
    @State private var favourites: [JellyfinClient.Item] = []
    @State private var collections: [JellyfinClient.Item] = []
    /// The next episode of each show you're following (after Continue Watching's own).
    @State private var nextUp: [JellyfinClient.Item] = []
    /// Jellyfin's picks from what you've watched.
    @State private var forYou: JellyForYou?
    /// "Recommendations for Rain", "Random picks for Dance", "Must watch Parks" (JellyRecommender.themes).
    @State private var themes: [JellyTheme] = []
    /// Your Jellyfin tags (JellyTagCircle), for the Tags row.
    @State private var tagCircles: [JellyTagCircle] = []
    /// How many of them (Settings → JellySpace → Home → Dynamic recommendations).
    @AppStorage(JellyPrefs.themeCountKey) private var themeCount = 3
    /// Discover: genres, the Top 10, hidden gems, tonight's genre, and every library's random shelf.
    @State private var discover: JellyDiscover?
    /// The page chosen: For You, one library, or Categories.
    @State private var page = Page.forYou
    @State private var rowsRequest = UUID()
    @State private var rowsOwner: String?
    @State private var loading = false
    @State private var loaded = false
    @State private var failure: String?
    @State private var playing: JellyPlayback?
    /// The status bar and top bar's height: the pages' names sit just under the bar's row.
    @State private var topInset: CGFloat = 0
    /// The top card on show (its colours light the top of the page).
    @State private var hero = JellyHeroSelection()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum Page: Hashable { case forYou, library(String), categories }

    /// The home, with the hooks added later kept apart from its long body (which the compiler checks
    /// in one go).
    var body: some View {
        home
            .jellyFaceLock()
            .jellyPicks()
            .task(id: discoverID) { await loadDiscover() }
            // A library switched on or off for recommending: For you and the dynamic rows again.
            .onChange(of: recommendOffRaw) { _, _ in forYou = nil; Task { await loadRows() } }
            // A library or title hidden or shown again: the tags without it, or with it.
            .onChange(of: hiddenRaw) { _, _ in Task { await loadTags() } }
    }
    /// What Discover's rows depend on: what's hidden, what's switched off for recommending, and the user.
    private var discoverID: String { [hiddenRaw, hiddenRowsRaw, recommendOffRaw, watchingAs, signedInAs].joined(separator: "|") }
    /// Who you watch as (Settings → JellySpace), or are signed in as: another user draws Discover again
    /// (it stayed the last user's while JellySpace was open behind Settings).
    @AppStorage("jellyspace.userID") private var watchingAs = ""
    @AppStorage("jellyspace.account.user") private var signedInAs = ""

    /// The chosen page, or For You once its library has gone (hidden, or not on this server).
    private var showing: Page {
        if case .library(let id) = page, !visibleLibraries.contains(where: { $0.id == id }) { return .forYou }
        return page
    }
    @ViewBuilder private var home: some View {
        let showing = showing
        JellyTabScroll(tab: .jellyHome, artworkUnderBar: true) {
            VStack(alignment: .leading, spacing: 22) {
                if let client = JellySpace.client {
                    let picks = showing != .forYou || JellyHomeRow.hidden(hiddenRowsRaw).contains(.hero) ? [] : heroPicks
                    // The first load: the page's own shape (the top poster, its title and Play, the first
                    // rows) under the bar, instead of a shelf of blanks behind the top buttons.
                    let firstLoad = loading && !loaded && failure == nil
                    // The pages' names on the page, under the bar's row; then the poster as a card; the poster's
                    // colours glowing behind them.
                    VStack(alignment: .leading, spacing: 14) {
                        homeHeader()
                        if firstLoad { JellyHomeSkeleton() }
                        else if !picks.isEmpty {
                            JellyHeroCarousel(items: picks, client: client, playing: $playing, selection: hero).transition(rising)
                        }
                    }
                    .background(alignment: .top) { JellyHeroGlow(picks: picks, client: client, selection: hero, topInset: topInset) }
                    if let failure { RetryNotice(message: failure) { Task { await loadHome() } }.padding(.horizontal, 14) }
                    if !firstLoad { pageRows(showing, client: client) }
                } else {
                    JellyConnectRow().padding(.horizontal, 14).padding(.top, topInset + 14)
                }
            }.padding(.bottom, 110)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .diaryScreenBackground()
        .jellyTabTitle { JellySpaceBarTitle() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AppDestination.jellyspaceSettings) {
                    Image(systemName: "slider.horizontal.3").font(.app(size: 17, weight: .medium)).foregroundStyle(HomeStyle.primary)
                }.accessibilityLabel("JellySpace settings").accessibilityIdentifier("jellyspace-settings")
            }
        }
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        .task(id: watchingAs + "|" + signedInAs + "|\(JellyServers.shared.turn)|\(JellyRoute.shared.away)") { await appear() }
        // A new number of Dynamic recommendations rows: made again from the kept index (no network).
        .onChange(of: themeCount) { _, _ in Task { await loadThemes() } }
        .refreshable {
            await loadHome()
            await loadDiscover(force: true)
        }
        .steadyCover(item: $playing, onDismiss: { Task { await loadRows() } }) { JellyPlayerView(playback: $0) }
    }
    /// A page's rows come in with a short rise; what they replace goes at once.
    private var rising: AnyTransition {
        .asymmetric(insertion: reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)), removal: .identity)
    }
    /// Under the names: your rows, a library's own, or every genre.
    @ViewBuilder private func pageRows(_ page: Page, client: JellyfinClient) -> some View {
        Group {
            switch page {
            case .forYou:
                VStack(alignment: .leading, spacing: 22) {
                    // Each section in your order (Settings → JellySpace), each library's rows on their own.
                    let off = JellyHomeRow.hiddenSections(hiddenRowsRaw, libraries: visibleLibraries)
                    ForEach(JellyHomeRow.sections(rowsRaw, libraries: visibleLibraries).filter { !off.contains($0.id) }) { section in
                        homeSection(section, client: client)
                    }
                }
            case .library(let id):
                if let library = visibleLibraries.first(where: { $0.id == id }) {
                    JellyLibraryHome(library: library, client: client, playing: $playing)
                }
            case .categories:
                VStack(alignment: .leading, spacing: 14) {
                    Text("Categories").font(.app(size: 28, weight: .bold)).tracking(-0.4).foregroundStyle(HomeStyle.primary).accessibilityAddTraits(.isHeader)
                    JellyGenreTiles(tiles: genreTiles, client: client)
                }
            }
        }
        .padding(.horizontal, 14)
        .id(page).transition(rising)
    }
    /// Every genre: from your picks (the ones you like most first, each with a picture), or by name until they're ready.
    private var genreTiles: [JellyGenreTile] {
        let picked = JellyPickStore.shared.home.genres
        return picked.isEmpty ? (discover?.genres ?? []).compactMap { genre in genre.Name.map { JellyGenreTile(name: $0, cover: nil) } } : picked
    }

    private var hidden: [String: String] { JellyHidden.decode(hiddenRaw) }
    private var visibleLibraries: [JellyfinLibrary] { libraries.filter { hidden[$0.id] == nil } }
    /// The libraries recommendations come from: shown, and not switched off for recommending.
    private var recommendLibraries: [JellyfinLibrary] {
        let off = JellyRecommendOff.ids(recommendOffRaw)
        return visibleLibraries.filter { !off.contains($0.id) }
    }
    /// Without what you hid (a film, a show, or an episode of a hidden show).
    private func shown(_ items: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = hidden, edits = JellyServerEdits.shared
        return items.filter { hidden[$0.Id] == nil && ($0.SeriesId.map { hidden[$0] == nil } ?? true) && !edits.isDeleted($0) }
    }

    /// One section: a fixed row, a library's Recently added row, or its Random row.
    @ViewBuilder private func homeSection(_ section: JellyHomeSection, client: JellyfinClient) -> some View {
        switch section.kind {
        case .fixed(let row):
            homeRow(row, client: client)
        case .latest(let id):
            if let library = visibleLibraries.first(where: { $0.id == id }) {
                let items = shown(latest[id] ?? [])
                if !items.isEmpty {
                    tileRow("Recently added · " + library.name, items: items, client: client,
                            more: JellyFolderRoute(id: library.id, name: library.name, kind: "CollectionFolder", type: library.type))
                }
            }
        case .random(let id):
            if let shelf = discover?.random.first(where: { $0.library?.id == id }), !shown(shelf.items).isEmpty {
                shuffledRow(shelf, client: client, wide: shelf.wide)
            }
        }
    }
    @ViewBuilder private func homeRow(_ row: JellyHomeRow, client: JellyfinClient) -> some View {
        switch row {
        // The poster and My Media's names are at the top, not among the rows.
        case .hero, .media: EmptyView()
        case .resume: if !continueItems.isEmpty { continueRow(client) }
        // Picked from your diary (JellyPicker).
        case .because: if let row = JellyPickStore.shared.home.because { JellyPickRowView(row: row, client: client, playing: $playing) }
        case .planned:
            if let row = JellyPickStore.shared.home.planned { JellyPickRowView(row: row, client: client, playing: $playing) }
        case .almost:
            if let row = JellyPickStore.shared.home.almost {
                JellyPickRowView(row: row, client: client, playing: $playing, lines: JellyRowLines.seasons(row.items))
            }
        case .favourites:
            let items = shown(favourites)
            if !items.isEmpty { tileRow("Favourites", items: items, client: client, more: JellyListRoute(kind: .favourites, name: "Favourites")) }
        case .libraries:
            ForEach(visibleLibraries) { library in
                let items = shown(latest[library.id] ?? [])
                if !items.isEmpty {
                    tileRow("Recently added · " + library.name, items: items, client: client,
                            more: JellyFolderRoute(id: library.id, name: library.name, kind: "CollectionFolder", type: library.type))
                }
            }
        case .forYou:
            if let forYou, !shown(forYou.items).isEmpty { forYouRow(forYou, client: client) }
        case .themes:
            ForEach(themes) { theme in
                let items = shown(theme.items)
                if items.count >= 3 {
                    VStack(alignment: .leading, spacing: 10) {
                        headingWithAll(theme.title, ids: (theme.all.isEmpty ? theme.items : theme.all).map(\.Id), identifier: "theme-" + theme.id)
                        mixedShelf(items, client: client)
                    }
                }
            }
        case .genres:
            if let genres = discover?.genres, !genres.isEmpty { genreChips(genres) }
        case .tags:
            if !tagCircles.isEmpty { tagsRow(tagCircles, client: client) }
        case .top10:
            if let top = discover?.top, !shown(top.items).isEmpty { topTenRow(top, client: client) }
        case .gems:
            let gems = gemItems
            if !gems.isEmpty { gemsRow(gems, client: client) }
        case .tonight:
            if let tonight = discover?.tonight, !shown(tonight.items).isEmpty { tonightRow(tonight, client: client) }
        case .random:
            ForEach(discover?.random ?? []) { shelf in
                if !shown(shelf.items).isEmpty { shuffledRow(shelf, client: client, wide: shelf.wide) }
            }
        case .collections:
            let items = shown(collections)
            if !items.isEmpty { tileRow("Collections", items: items, client: client, more: JellyListRoute(kind: .collections, name: "Collections")) }
        }
    }

    /// Up to eight for the top poster: the newest and your top picks (hidden gems until those are known),
    /// taking turns, each with a backdrop.
    private var heroPicks: [JellyfinClient.Item] {
        let newest = newestPicks
        let best = JellyPickStore.shared.home.top.map { Array($0.items.prefix(8)) } ?? discover?.gems ?? []
        let spotlight = shown(best).filter { !($0.BackdropImageTags ?? []).isEmpty }
        var picks: [JellyfinClient.Item] = [], seen = Set<String>()
        for index in 0..<max(newest.count, spotlight.count) where picks.count < 8 {
            for item in [index < newest.count ? newest[index] : nil, index < spotlight.count ? spotlight[index] : nil].compactMap({ $0 })
            where picks.count < 8 && seen.insert(item.Id).inserted {
                picks.append(item)
            }
        }
        return picks
    }
    /// The newest films and shows with a backdrop, taking turns between libraries.
    private var newestPicks: [JellyfinClient.Item] {
        let rows = recommendLibraries.compactMap { latest[$0.id].map(shown) }
        var picks: [JellyfinClient.Item] = []
        var index = 0
        while picks.count < 8, rows.contains(where: { $0.count > index }) {
            for row in rows where row.count > index && picks.count < 8 {
                let item = row[index]
                if item.kind == "Movie" || item.kind == "Series", item.BackdropImageTags?.isEmpty == false { picks.append(item) }
            }
            index += 1
        }
        return picks
    }

    private func heading(_ text: String) -> some View {
        Text(text).lineLimit(1).minimumScaleFactor(0.72).shelfHeading()
    }

    /// The pages under the bar: For You, each library in your order (Settings → JellySpace → My Media),
    /// and Categories. Each changes the page in place.
    private func homeHeader() -> some View {
        let libraries = JellyHomeRow.hidden(hiddenRowsRaw).contains(.media) ? [] : JellyMediaOrder.sorted(visibleLibraries, mediaOrderRaw)
        let chosen = Binding<Page>(get: { showing }, set: { next in withAnimation(.easeOut(duration: 0.24)) { page = next } })
        return VStack(alignment: .leading, spacing: 8) {
            if !libraries.isEmpty {
                UnderlinedTabs(tabs: pageNames(libraries), selection: chosen, onPicture: true, held: { hideLibrary($0, among: libraries) })
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Just under the bar's row.
        .padding(.top, topInset + 6)
    }
    private func pageNames(_ libraries: [JellyfinLibrary]) -> [NativeSegment<Page>] {
        var names = [NativeSegment(value: Page.forYou, title: "For You", id: "jellyspace-for-you")]
        for library in libraries { names.append(NativeSegment(value: Page.library(library.id), title: library.name, id: "jellyspace-library-" + library.id)) }
        if !genreTiles.isEmpty { names.append(NativeSegment(value: Page.categories, title: "Categories", id: "jellyspace-categories")) }
        return names
    }
    /// A library's name, held, can be hidden.
    private func hideLibrary(_ held: Page, among libraries: [JellyfinLibrary]) -> UnderlinedTabAction? {
        guard case .library(let id) = held, let library = libraries.first(where: { $0.id == id }) else { return nil }
        return UnderlinedTabAction(title: "Hide library", symbol: "eye.slash") { JellyHidden.hide(library.id, name: library.name) }
    }

    /// Continue Watching: what you stopped partway through, then the next episode of each show you're
    /// following (marked Next up); wide cards whose picture plays at once and whose name opens the page.
    private func continueRow(_ client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            headingWithAll("Continue Watching", ids: continueItems.map(\.item.Id), identifier: "continue")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: shelfGap) {
                    ForEach(continueItems, id: \.id) { entry in
                        JellyWideCard(item: entry.item, client: client, playing: $playing, nextUp: entry.nextUp, large: true,
                                      pictureOnly: !captions, onRemove: entry.nextUp ? nil : { removeFromResume(entry.item) }, page: JellySpace.page(entry.item))
                            .containerRelativeFrame(.horizontal, count: captions ? 4 : 2, span: captions ? 3 : 1, spacing: shelfGap)
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    /// Started first; then next episodes, leaving out any show already there.
    private var continueItems: [JellyContinueEntry] {
        let started = shown(resume)
        let following = shown(nextUp).filter { next in
            !started.contains { $0.Id == next.Id || ($0.SeriesId != nil && $0.SeriesId == next.SeriesId) }
        }
        return started.map { JellyContinueEntry(item: $0, nextUp: false) } + following.map { JellyContinueEntry(item: $0, nextUp: true) }
    }

    /// A row's heading with the round › to its whole list on a page of its own.
    private func headingWithAll(_ title: String, ids: [String], identifier: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            heading(title)
            Spacer(minLength: 8)
            SectionMoreLink(label: "View more " + title, value: JellyShelfRoute(title: title, ids: ids), identifier: "jellyspace-more-" + identifier)
        }
    }
    /// A row of posters (a library's newest, your favourites, collections), with the app's round ›
    /// to the whole list.
    private func tileRow<Route: Hashable>(_ title: String, items: [JellyfinClient.Item], client: JellyfinClient, more: Route) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                heading(title)
                Spacer(minLength: 8)
                SectionMoreLink(label: "View more " + title, value: more, identifier: "jellyspace-more-" + title)
            }
            posterShelf(items, client: client)
        }
    }
    /// "Because you watched Your Name": Jellyfin's own picks from what you've watched or liked.
    private func forYouRow(_ picks: JellyForYou, client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            headingWithAll(picks.title, ids: shown(picks.items).map(\.Id), identifier: "for-you")
            posterShelf(shown(picks.items), client: client)
        }
    }
    private func posterShelf(_ items: [JellyfinClient.Item], client: JellyfinClient) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: shelfGap) {
                ForEach(items, id: \.Id) { item in
                    JellyTile(item: item, client: client, playing: $playing, home: true).frame(width: shelfWidth)
                }
            }
        }.scrollIndicators(.hidden).scrollClipDisabled()
    }
    /// Posters, with a title whose poster is landscape (a cover scan, a video frame) as a landscape
    /// card of the same height, so it isn't cut (the Dynamic recommendations rows).
    private func mixedShelf(_ items: [JellyfinClient.Item], client: JellyfinClient) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: shelfGap) {
                ForEach(items, id: \.Id) { item in
                    if item.landscapePoster {
                        JellyTile(item: item, client: client, playing: $playing, wide: true, home: true, wideRatio: 1.5).frame(width: shelfWidth * 2.25)
                    } else {
                        JellyTile(item: item, client: client, playing: $playing, home: true).frame(width: shelfWidth)
                    }
                }
            }
        }.scrollIndicators(.hidden).scrollClipDisabled()
    }
    /// The gap between a row's cards: close together without names (the Netflix look).
    private var shelfGap: CGFloat { captions ? 12 : 6 }
    /// A row's poster width: a fifth bigger without names.
    private var shelfWidth: CGFloat { posterSize.homeWidth * (captions ? 1 : 1.2) }

    // MARK: Discover rows

    /// The genres as pills; each opens its list.
    private func genreChips(_ genres: [JellyfinClient.Item]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(genres, id: \.Id) { genre in
                    NavigationLink(value: JellyListRoute(kind: .genre, id: genre.Id, name: genre.Name ?? "Genre")) {
                        Text(genre.Name ?? "").font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary).shelfNameLines()
                            .padding(.horizontal, 14).frame(height: 34).background(Color.primary.opacity(0.09), in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-genre-" + genre.Id)
                }
            }
        }.scrollIndicators(.hidden).scrollClipDisabled()
    }
    /// Your Jellyfin tags as wide tiles, the most used first: a title with the tag (its wide picture), and
    /// over it the tag on up to two lines and how many titles have it. Each opens its titles. (Circles
    /// cropped the posters and cut long tags like "based on novel or book".)
    private func tagsRow(_ tags: [JellyTagCircle], client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading("Tags")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Gap.item) {
                    ForEach(tags) { tag in
                        let shape = RoundedRectangle(cornerRadius: Studio.corner(14))
                        NavigationLink(value: JellyListRoute(kind: .tag, id: tag.id, name: tag.name)) {
                            ZStack(alignment: .bottomLeading) {
                                Color.clear.overlay {
                                    let fallback = Artwork(path: nil, title: tag.name, initialsOnly: false)
                                    if let url = JellySpace.wideImage(tag.cover, base: client.base) { JellyfinPoster(url: url) { fallback } } else { fallback }
                                }
                                LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .bottom, endPoint: .center)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(tag.title).font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                    Text("\(tag.count) " + (tag.count == 1 ? "title" : "titles")).font(.app(size: 13, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                                .padding(10)
                            }
                            .frame(width: 168, height: 96).clipShape(shape)
                            .overlay(shape.strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline))
                            .contentShape(shape)
                        }
                        .buttonStyle(.springPress)
                        .accessibilityLabel(tag.name + ", \(tag.count) " + (tag.count == 1 ? "title" : "titles"))
                        .accessibilityIdentifier("jellyspace-tag-" + tag.id)
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    /// "Top 10 in Movies": the posters with their place in big numbers behind them.
    private func topTenRow(_ shelf: JellyShelf, client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(shelf.title)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(shown(shelf.items).prefix(10).enumerated()), id: \.element.Id) { index, item in
                        CardLink(value: JellyDetailRoute(id: item.Id, name: item.Name ?? "")) {
                            HStack(alignment: .bottom, spacing: -20) {
                                Text("\(index + 1)").font(.app(size: 104, weight: .black)).tracking(-6)
                                    .foregroundStyle(HomeStyle.primary.opacity(0.18)).fixedSize().offset(y: 16)
                                JellyPosterImage(item: item, client: client)
                                    .frame(width: posterSize.homeWidth, height: posterSize.homeWidth * 1.5)
                                    .clipShape(RoundedRectangle(cornerRadius: Studio.corner(16)))
                                    .overlay(RoundedRectangle(cornerRadius: Studio.corner(16)).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline)).posterArtwork()
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.springPress).accessibilityLabel("Number \(index + 1): " + (item.Name ?? ""))
                        .accessibilityIdentifier("jellyspace-top-\(index + 1)")
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    /// Hidden gems: big posters with their rating, unwatched and rated 7.5 or more.
    private func gemsRow(_ items: [JellyfinClient.Item], client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                heading("Hidden gems")
                Spacer(minLength: 8)
                Text("Unwatched · 7.5+").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1).fixedSize()
                SectionMoreLink(label: "View more Hidden gems", value: JellyShelfRoute(title: "Hidden gems", ids: items.map(\.Id)),
                                identifier: "jellyspace-more-gems")
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: shelfGap) {
                    ForEach(items, id: \.Id) { item in
                        JellyTile(item: item, client: client, playing: $playing, home: true)
                            .overlay(alignment: Studio.badgeCorner(.topLeading)) { if let score = item.CommunityRating, score > 0 { PosterScoreBadge(score: score) } }
                            .frame(width: posterSize.homeWidth * 1.4)
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
    /// "Tonight: Romance": wide cards from one genre, with the app's round › to the whole genre.
    private func tonightRow(_ shelf: JellyShelf, client: JellyfinClient) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                heading(shelf.title)
                Spacer(minLength: 8)
                if let genre = shelf.genre {
                    SectionMoreLink(label: "View more " + genre, value: JellyListRoute(kind: .genre, id: String(shelf.id.dropFirst("tonight-".count)), name: genre),
                                    identifier: "jellyspace-tonight-all")
                }
            }
            wideShelf(shown(shelf.items), client: client, width: posterSize.homeWidth * 2.1)
        }
    }
    /// A shelf with its own shuffle button: a library's random posters, or (a plain library) its
    /// videos as wide frames.
    private func shuffledRow(_ shelf: JellyShelf, client: JellyfinClient, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                heading(shelf.title)
                Spacer(minLength: 8)
                Button { reshuffle(shelf) } label: {
                    Image(systemName: "shuffle").font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                        .tapArea(36, 36)
                }.buttonStyle(.plain).accessibilityLabel("Shuffle " + shelf.title).accessibilityIdentifier("jellyspace-shuffle-" + shelf.id)
                if let library = shelf.library {
                    SectionMoreLink(label: "Open " + library.name, value: JellyFolderRoute(id: library.id, name: library.name, kind: "CollectionFolder", type: library.type),
                                    identifier: "jellyspace-more-" + shelf.id)
                }
            }
            if wide { wideShelf(shown(shelf.items), client: client, width: posterSize.homeWidth * 1.6) } else { posterShelf(shown(shelf.items), client: client) }
        }
    }
    private func wideShelf(_ items: [JellyfinClient.Item], client: JellyfinClient, width: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: shelfGap) {
                ForEach(items, id: \.Id) { item in
                    JellyTile(item: item, client: client, playing: $playing, wide: true, home: true).frame(width: width)
                }
            }
        }.scrollIndicators(.hidden).scrollClipDisabled()
    }
    /// Hidden gems not already on the top poster.
    private var gemItems: [JellyfinClient.Item] {
        let onPoster = JellyHomeRow.hidden(hiddenRowsRaw).contains(.hero) ? [] : Set(heroPicks.map(\.Id))
        return shown(discover?.gems ?? []).filter { !onPoster.contains($0.Id) }
    }
    /// One shelf drawn again from its library.
    private func reshuffle(_ shelf: JellyShelf) {
        guard let client = JellySpace.client, let library = shelf.library else { return }
        Task {
            let user = await JellyfinUser.id(client)
            let items = await JellyDiscover.random(client: client, user: user, library: library)
            guard !items.isEmpty, var current = discover else { return }
            if let index = current.random.firstIndex(where: { $0.id == shelf.id }) { current.random[index].items = items }
            withAnimation(.smooth(duration: 0.3)) { discover = current }
            JellyHomeCache.discover = current
        }
    }
    /// Discover's shelves: kept for the session (the same server, user and hidden libraries), drawn
    /// afresh on a pull to refresh. Skipped while none of them, nor the top poster, is shown.
    private func loadDiscover(force: Bool = false) async {
        let off = JellyHomeRow.hidden(hiddenRowsRaw)
        guard !off.contains(.hero) || !JellyHomeRow.discoverRows.isSubset(of: off) else { return }
        guard let client = JellySpace.client, let user = await JellyfinUser.id(client) else { return }
        let key = client.place + "|" + user + "|" + hiddenRaw + "|" + recommendOffRaw
        if !force, JellyHomeCache.discoverKey == key, let cached = JellyHomeCache.discover {
            discover = cached
            return
        }
        // Just launched: the shelves drawn last time (within half a day), so the page opens whole and
        // the rows don't change under you as it loads.
        if !force, JellyHomeCache.discover == nil, let saved = await JellyDiskCache.load(JellyDiscoverSnapshot.self, name: "discover"),
           saved.key == key, Date.now.timeIntervalSince(saved.at) < 12 * 3600 {
            discover = saved.discover
            JellyHomeCache.discover = saved.discover
            JellyHomeCache.discoverKey = key
            return
        }
        let all = libraries.isEmpty ? ((try? await client.libraries(user: user)) ?? []) : libraries
        let hiddenIDs = self.hidden
        let defaults = UserDefaults.standard, turn = defaults.integer(forKey: "jellyspace.discover.turn")
        defaults.set(turn + 1, forKey: "jellyspace.discover.turn")
        let switchedOff = JellyRecommendOff.ids(recommendOffRaw)
        let found = await JellyDiscover.load(client: client, user: user, libraries: all.filter { hiddenIDs[$0.id] == nil && !switchedOff.contains($0.id) }, turn: turn)
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.3)) { discover = found }
        JellyHomeCache.discover = found
        JellyHomeCache.discoverKey = key
        JellyDiskCache.save(JellyDiscoverSnapshot(key: key, at: .now, discover: found), name: "discover")
    }

    /// Off Continue Watching: its place is cleared in Jellyfin (it starts from the beginning next time).
    private func removeFromResume(_ item: JellyfinClient.Item) {
        withAnimation { resume.removeAll { $0.Id == item.Id } }
        JellyHomeCache.resume = resume
        guard let client = JellySpace.client else { return }
        let id = item.Id
        Task {
            guard let user = await JellyfinUser.id(client) else { return }
            JellyPlaybackWrites().save(client, id: id, user: user, position: 0, duration: 0)
        }
    }

    /// What was loaded last time shows at once; it's fetched again when it's over a minute old.
    private func appear() async {
        guard let client = JellySpace.client else { return }
        // The rows from the library index (Dynamic recommendations, Tags) alongside the rest, from the index
        // kept in memory or on disk: waiting for the server's rows first, they came in late and pushed the
        // rows under them down.
        if themes.isEmpty || tagCircles.isEmpty { Task { await loadThemes() } }
        // The rows were loaded for a server and a user: another user (or server) loads afresh.
        let server = client.place + "|" + (await JellyfinUser.id(client) ?? "")
        guard !Task.isCancelled else { return }
        if let rowsOwner, rowsOwner != server {
            rowsRequest = UUID()
            libraries = []; resume = []; nextUp = []; favourites = []; collections = []
            latest = [:]; forYou = nil; themes = []; tagCircles = []; loaded = false
        }
        if libraries.isEmpty, JellyHomeCache.server == server, JellyHomeCache.at != nil {
            rowsOwner = server
            libraries = JellyHomeCache.libraries; resume = JellyHomeCache.resume; favourites = JellyHomeCache.favourites
            collections = JellyHomeCache.collections; latest = JellyHomeCache.latest
            nextUp = JellyHomeCache.nextUp; forYou = JellyHomeCache.forYou; loaded = true
        }
        // Just launched: the rows saved last time, at once (no blank page while the server answers);
        // they're refreshed in place below.
        if libraries.isEmpty, JellyHomeCache.at == nil, let saved = await JellyDiskCache.load(JellyHomeSnapshot.self, name: "home"),
           saved.server == server, libraries.isEmpty, !Task.isCancelled {
            rowsOwner = server
            libraries = saved.libraries; resume = saved.resume; nextUp = saved.nextUp; favourites = saved.favourites
            collections = saved.collections; latest = saved.latest; forYou = saved.forYou; loaded = true
        }
        if rowsOwner == server, JellyHomeCache.server == server, let at = JellyHomeCache.at, Date.now.timeIntervalSince(at) < 60, !libraries.isEmpty { return }
        await loadHome()
    }
    private func loadHome() async {
        guard JellySpace.client != nil else { return }
        loading = libraries.isEmpty; failure = nil
        defer { loading = false; loaded = true }
        await loadRows(listLibraries: true)
    }
    /// Continue Watching, favourites, each library's newest and collections (they change after each watch).
    /// Every row asked at once (they took turns: Recently added waited for Because you watched, the
    /// slowest), shown as each arrives in the page's order, Because you watched last. With
    /// `listLibraries` the library list is asked again too, beside the rows that don't need it.
    /// A row whose request fails (the server off, or away from home) keeps what it had: no answer isn't
    /// an empty one, and the empty rows replaced the good ones, on screen and in what's kept.
    private func loadRows(listLibraries: Bool = false) async {
        guard !Task.isCancelled, let client = JellySpace.client else { return }
        let request = UUID()
        rowsRequest = request
        let viewer = (watchingAs, signedInAs)
        func active() -> Bool {
            !Task.isCancelled && rowsRequest == request && viewer == (watchingAs, signedInAs)
                && JellySpace.client?.base == client.base
        }
        guard let user = await JellyfinUser.id(client), active() else { return }
        let owner = client.place + "|" + user
        if rowsOwner != owner {
            libraries = []; resume = []; nextUp = []; favourites = []; collections = []
            latest = [:]; forYou = nil; themes = []
            rowsOwner = owner
        }
        var complete = true
        JellyIndexStore.warm(client: client, user: user)
        Task { await JellyServerEdits.shared.check(client: client) }
        async let started = client.resume(user: user)
        async let following = client.nextUp(user: user)
        async let liked = client.items([URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,Episode")], filters: ["IsFavorite"], user: user, sort: .added, limit: 20)
        async let sets = client.items([URLQueryItem(name: "IncludeItemTypes", value: "BoxSet")], user: user, limit: 20)
        if listLibraries || libraries.isEmpty {
            do {
                let found = try await client.libraries(user: user)
                guard active() else { return }
                if found != libraries { libraries = found }
            } catch {
                guard active() else { return }
                complete = false
                if libraries.isEmpty { failure = FriendlyError.message(error); return }
            }
        }
        // Only the film libraries shown on the home (a hidden library's titles mustn't turn up here).
        let filmLibraries = recommendLibraries.filter { $0.type == "movies" }.map(\.id)
        async let newest = Self.newest(client: client, user: user, libraries: libraries.map(\.id))
        async let picks = JellyForYou.load(client: client, user: user, libraries: filmLibraries)
        // Each row as it comes, faded in when it's new (in place when it was there: no jump).
        let nowResume = try? await started, nowNext = try? await following
        guard active() else { return }
        withAnimation(.smooth(duration: 0.25)) {
            if let nowResume { resume = nowResume }
            if let nowNext { nextUp = nowNext }
        }
        if nowResume != nil, !listLibraries { failure = nil }
        let nowLatest = await newest
        guard active() else { return }
        let libraryIDs = Set(libraries.map(\.id))
        withAnimation(.smooth(duration: 0.25)) {
            latest = latest.filter { libraryIDs.contains($0.key) }.merging(nowLatest) { _, fresh in fresh }
        }
        let nowFavourites = try? await liked, nowSets = try? await sets
        guard active() else { return }
        withAnimation(.smooth(duration: 0.25)) {
            if let nowFavourites { favourites = nowFavourites }
            if let nowSets { collections = nowSets }
            // The first time on a server the page is here now: the rows picked from the whole library follow
            // (it waited for them behind its loading shape, long with a large library).
            if !latest.isEmpty || !resume.isEmpty || !nextUp.isEmpty { loaded = true }
        }
        let nowPicks = await picks
        guard active() else { return }
        if nowPicks.complete || nowPicks.value != nil {
            withAnimation(.smooth(duration: 0.25)) { forYou = nowPicks.value }
        }
        complete = complete && nowResume != nil && nowNext != nil && nowFavourites != nil
            && nowSets != nil && nowLatest.count == libraryIDs.count && nowPicks.complete
        guard nowResume != nil || !nowLatest.isEmpty || nowNext != nil || nowFavourites != nil || nowSets != nil else {
            await loadThemes()
            return
        }
        JellyNewEpisodes.note(latest.values.flatMap { $0 } + favourites)
        JellyHomeCache.server = owner
        JellyHomeCache.at = complete ? .now : .distantPast
        JellyHomeCache.libraries = libraries; JellyHomeCache.resume = resume; JellyHomeCache.favourites = favourites
        JellyHomeCache.collections = collections; JellyHomeCache.latest = latest
        JellyHomeCache.nextUp = nextUp; JellyHomeCache.forYou = forYou
        // Kept for the next launch.
        JellyDiskCache.save(JellyHomeSnapshot(server: client.place + "|" + user, libraries: libraries, resume: resume, nextUp: nextUp,
                                              favourites: favourites, collections: collections, latest: latest, forYou: forYou), name: "home")
        await loadThemes()
    }
    /// Each library's Recently added, all at once (a library that couldn't be read is left out).
    nonisolated private static func newest(client: JellyfinClient, user: String, libraries: [String]) async -> [String: [JellyfinClient.Item]] {
        await withTaskGroup(of: (String, [JellyfinClient.Item]?).self) { group in
            for id in libraries {
                group.addTask { (id, try? await client.latest(in: id, user: user)) }
            }
            var newest: [String: [JellyfinClient.Item]] = [:]
            for await (id, items) in group { if let items { newest[id] = items } }
            return newest
        }
    }
    /// The Dynamic recommendations rows across the whole server, from the library index (built once in
    /// the background), as many as the setting says.
    private func loadThemes() async {
        guard let client = JellySpace.client, let user = await JellyfinUser.id(client),
              let index = await JellyIndexStore.index(client: client, user: user) else { return }
        let count = min(5, max(1, themeCount)), excluded = JellyRecommendOff.ids(recommendOffRaw)
        let found = await Task.detached(priority: .utility) { JellyRecommender.themes(in: index, count: count, excluded: excluded) }.value
        withAnimation(.smooth) { themes = found }
        await loadTags()
    }
    /// The Tags row from the same index (read once and kept), without what you hid.
    private func loadTags() async {
        guard let client = JellySpace.client, let user = await JellyfinUser.id(client),
              let index = await JellyIndexStore.index(client: client, user: user) else { return }
        let hiddenIDs = Set(hidden.keys)
        let found = await Task.detached(priority: .utility) { JellyTagCircle.circles(in: index, hidden: hiddenIDs) }.value
        func shape(_ circles: [JellyTagCircle]) -> [String] { circles.map { $0.id + "|\($0.count)|" + $0.cover.Id } }
        // Unchanged (the home opened again): the row isn't drawn again.
        guard shape(found) != shape(tagCircles) else { return }
        withAnimation(.smooth) { tagCircles = found }
    }
}

/// Which top poster is on show. Only the poster row and the glow behind it read it, so the poster
/// changing every five seconds doesn't redraw the whole home (which sent an open Categories menu,
/// or a long-press menu, back to its top).
@MainActor @Observable final class JellyHeroSelection {
    var id: String?
}

/// The top card's picture, blurred and faded, behind the title, the chips and the card (as Netflix
/// tints its home with the poster's colours); it changes with the card.
private struct JellyHeroGlow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let picks: [JellyfinClient.Item]
    let client: JellyfinClient
    let selection: JellyHeroSelection
    let topInset: CGFloat

    var body: some View {
        if let item = picks.first(where: { $0.Id == selection.id }) ?? picks.first, let url = JellyHero.cardImage(item, base: client.base) {
            // Blurred at an eighth of its size and flattened once, then scaled up: the same glow, with the blur
            // on 1/64 of the pixels instead of the whole picture again on every frame of a scroll.
            GeometryReader { proxy in
                JellyImage(url: url)
                    .frame(width: proxy.size.width / 8, height: 780 / 8).clipped()
                    .blur(radius: 60 / 8)
                    .drawingGroup()
                    .scaleEffect(8)
                    .frame(width: proxy.size.width, height: 780)
            }
                .frame(maxWidth: .infinity).frame(height: 780).clipped()
                .opacity(0.55)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.45), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .padding(.top, -topInset)
                .id(item.Id).transition(.opacity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: item.Id)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// JellySpace's top poster, as Explore's: the newest films and shows, a new one every five seconds
/// while it's on screen, swipeable; a tap opens its page.
private struct JellyHeroCarousel: View {
    let items: [JellyfinClient.Item]
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    @Bindable var selection: JellyHeroSelection
    @State private var shown = false
    @State private var scrolledInto = true
    @State private var swiping = false
    @State private var idle = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var selected: String? {
        get { selection.id }
        nonmutating set { selection.id = newValue }
    }

    var body: some View {
        let current = items.firstIndex { $0.Id == selected } ?? 0
        VStack(spacing: 12) {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items, id: \.Id) { item in
                    JellyHero(item: item, client: client, playing: $playing)
                        .padding(.horizontal, 16)
                        .containerRelativeFrame(.horizontal).id(item.Id)
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $selection.id)
        .onScrollPhaseChange { _, phase in
            idle = phase == .idle
            swiping = phase == .interacting || phase == .decelerating
        }
        .haptic(.selection, trigger: selected) { _, _ in swiping }
            if items.count > 1 {
                HStack(spacing: 5) {
                    ForEach(items.indices, id: \.self) { position in
                        Capsule().fill(HomeStyle.primary.opacity(position == current ? 0.9 : 0.3))
                            .frame(width: position == current ? 14 : 5, height: 5)
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: current)
                .accessibilityHidden(true)
            }
        }
        .onAppear {
            shown = true; if selected == nil { selected = items.first?.Id }
            JellyHeroWarmup.remember(items.prefix(2), base: client.base)
        }
        .onChange(of: items.first?.Id) { _, _ in JellyHeroWarmup.remember(items.prefix(2), base: client.base) }
        .onDisappear { shown = false }
        .onScrollVisibilityChange(threshold: 0.25) { scrolledInto = $0 }
        .modifier(HeroRotation(ids: items.map(\.Id), selected: $selection.id, visible: shown && scrolledInto, idle: idle))
    }
}

/// The top posters' pictures made ready before JellySpace opens. On the first open after a launch the
/// card (and the glow behind it) were black as the page slid in and popped in once it had: the pictures
/// came from the disk cache only then. The carousel notes the first two posters' addresses; soon after
/// the app starts they're loaded into memory, so the page slides in drawn (as it does on a second open).
@MainActor enum JellyHeroWarmup {
    private static let key = "jellyspace.heroPictures"
    static func remember(_ items: some Collection<JellyfinClient.Item>, base: URL) {
        let urls = items.flatMap { item in
            [JellyHero.posterImage(item, base: base), JellyHero.cardImage(item, base: base)].compactMap { $0?.absoluteString }
        }
        guard !urls.isEmpty, urls != UserDefaults.standard.stringArray(forKey: key) else { return }
        UserDefaults.standard.set(urls, forKey: key)
    }
    static func warm() async {
        guard JellySpace.client != nil else { return }
        for url in (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(URL.init(string:)) {
            _ = await JellyfinPosterCache.shared.image(url)
        }
    }
}

/// One top poster: the backdrop fading into the page, the title's logo (or its name) centred on the
/// fade with its year, genres and rating, then Play (Resume, or a show's next episode) and Favourite,
/// side by side. A tap anywhere else on the poster opens its page.
private struct JellyHero: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var height: CGFloat = 470
    @State private var starting = false
    /// Set once you've tapped Favourite here (until then, what the server said).
    @State private var favourite: Bool?
    /// Whether the poster has the title written on it (read once on the phone; nil until then).
    @State private var posterTitled: Bool?
    private var isFavourite: Bool { favourite ?? item.UserData?.IsFavorite ?? false }

    private var route: JellyDetailRoute { JellyDetailRoute(id: item.Id, name: item.Name ?? "") }
    /// "Film" or "Series", first on the facts line (as Netflix's "Series · …").
    private var kindName: String? {
        switch item.kind {
        case "Movie": "Film"
        case "Series": "Series"
        default: nil
        }
    }
    /// "2023 · Anime · Drama".
    private var facts: String {
        ([item.ProductionYear.map(String.init)].compactMap { $0 } + (item.Genres ?? []).prefix(2)).joined(separator: " · ")
    }
    /// Resume for a film you've started; Play Film, Play Show; else Play.
    private var playLabel: String {
        switch item.kind {
        case "Movie": (item.UserData?.PlayedPercentage ?? 0) > 0 ? "Resume" : "Play Film"
        case "Series": "Play Show"
        default: "Play"
        }
    }
    /// Upright the card shows the poster whole; sideways, the backdrop.
    private var showsPoster: Bool { verticalSizeClass != .compact && item.ImageTags?["Primary"] != nil }
    /// The logo (or name) over the picture: always on the backdrop; on a poster only when its title
    /// isn't written on it already (so it never shows twice).
    private var showsTitle: Bool { !showsPoster || (posterTitled ?? JellyPosterText.known(item)) == false }

    var body: some View {
        VStack(spacing: 9) {
            if showsTitle { CardLink(value: route) { titleMark }.buttonStyle(.plain).transition(.opacity) }
            HStack(spacing: 5) {
                if let kindName {
                    Text(kindName).fontWeight(.bold)
                    if !facts.isEmpty { Text("·") }
                }
                if !facts.isEmpty { Text(facts) }
                if let score = item.CommunityRating, score > 0 {
                    if !facts.isEmpty { Text("·") }
                    Image(systemName: "star.fill").foregroundStyle(Color(themed: "#f5c451")).accessibilityLabel("Rating")
                    Text(String(format: "%.1f", score))
                }
            }
            .font(.app(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            HStack(spacing: 10) {
                playButton
                favouriteButton
            }.padding(.top, 4)
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        // The poster's own shape upright, so it fits whole; a wide card sideways.
        .aspectRatio(verticalSizeClass == .compact ? 16 / 9 : 2 / 3, contentMode: .fit)
        .background {
            // The picture itself opens the title's page.
            CardLink(value: route) { cardArt }
                .buttonStyle(.plain)
                .accessibilityLabel("About " + (item.Name ?? "this title")).accessibilityIdentifier("jellyspace-hero-" + item.Id)
        }
        .clipShape(RoundedRectangle(cornerRadius: Studio.corner(18), style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: Studio.corner(18), style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        // Read the poster once for its written title (kept, so only a new poster is read again).
        .task(id: item.Id) {
            guard posterTitled == nil, JellyPosterText.known(item) == nil, let poster = Self.posterImage(item, base: client.base) else { return }
            let titled = await JellyPosterText.hasTitle(item, poster: poster)
            withAnimation(.smooth(duration: 0.3)) { posterTitled = titled }
        }
    }

    /// Play: white with black writing, as Netflix's.
    private var playButton: some View {
        Button { Task { await play() } } label: {
            HStack(spacing: 7) {
                if starting { ProgressView().controlSize(.small).tint(.black) } else { Image(systemName: "play.fill") }
                Text(playLabel).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.app(size: 15, weight: .bold)).foregroundStyle(.black)
            .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 42)
            .background(.white, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.springPress).disabled(starting)
        .accessibilityLabel(playLabel + " " + (item.Name ?? "")).accessibilityIdentifier("jellyspace-hero-play-" + item.Id)
    }
    /// Favourite, on glass beside Play.
    private var favouriteButton: some View {
        let symbol = isFavourite ? "heart.fill" : "heart"
        return Button { toggleFavourite() } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol).contentTransition(.symbolEffect(.replace)).jellyHop(on: isFavourite)
                Text("Favourite").lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 42)
            .background(.ultraThinMaterial, in: Capsule())
            .background(.white.opacity(0.12), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.springPress)
        .haptic(.selection, trigger: isFavourite)
        .accessibilityLabel(favouriteLabel)
        .accessibilityIdentifier("jellyspace-hero-favourite-" + item.Id)
    }
    private var favouriteLabel: String {
        let name = item.Name ?? "this title"
        return isFavourite ? "Remove \(name) from favourites" : "Add \(name) to favourites"
    }

    private func toggleFavourite() {
        let now = !isFavourite
        withAnimation(.snappy(duration: 0.2)) { favourite = now }
        let id = item.Id
        Task {
            guard let user = await JellyfinUser.id(client) else { return }
            do { try await client.setFavourite(id, user: user, now) } catch { favourite = !now }
        }
    }

    @ViewBuilder private var titleMark: some View {
        if let logo = item.ImageTags?["Logo"] {
            JellyImage(url: JellyfinClient.imageURL(base: client.base, item: item.Id, type: "Logo", tag: logo, width: 700), mode: .fit)
                .frame(maxWidth: 260, maxHeight: 96).shadow(color: .black.opacity(0.4), radius: 10)
                .accessibilityElement().accessibilityLabel(item.Name ?? "").accessibilityAddTraits(.isHeader)
        } else {
            Text(item.Name ?? "").font(.app(size: 30, weight: .bold)).tracking(-0.4).foregroundStyle(.white)
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
        }
    }

    /// The card's picture: the poster upright, the backdrop sideways, darkening toward the foot where
    /// the buttons sit.
    private var cardArt: some View {
        Color.clear
            .overlay { JellyImage(url: showsPoster ? Self.posterImage(item, base: client.base) : Self.cardImage(item, base: client.base)) }
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .black.opacity(0.55), location: 0.7),
                                       .init(color: .black.opacity(0.88), location: 1)], startPoint: .top, endPoint: .bottom)
            }
            .clipped()
    }
    /// The poster at card size.
    static func posterImage(_ item: JellyfinClient.Item, base: URL) -> URL? {
        item.ImageTags?["Primary"].flatMap { JellyfinClient.imageURL(base: base, item: item.Id, type: "Primary", tag: $0, width: 900) }
    }
    /// The backdrop at card size; the poster when there's none.
    static func cardImage(_ item: JellyfinClient.Item, base: URL) -> URL? {
        if let tag = item.BackdropImageTags?.first { return JellyfinClient.imageURL(base: base, item: item.Id, type: "Backdrop", tag: tag, width: 1280) }
        return item.ImageTags?["Primary"].flatMap { JellyfinClient.imageURL(base: base, item: item.Id, type: "Primary", tag: $0, width: 900) }
    }

    /// A film plays at once (from where you stopped); a show plays its next episode (its first when
    /// you haven't started it).
    private func play() async {
        if item.kind != "Series" {
            playing = JellySpace.playback(item, client: client)
            return
        }
        starting = true
        defer { starting = false }
        guard let user = await JellyfinUser.id(client), let next = try? await client.nextUp(series: item.Id, user: user) else { return }
        playing = JellySpace.playback(next, client: client)
    }
}

/// "JellySpace" at the top of its Home: Jellyfin's own logo (the app's jellyfin-mark, as BrandLogo
/// shows it) and the name.
private struct JellySpaceBarTitle: View {
    var body: some View {
        HStack(spacing: 8) {
            Image("jellyfin-mark").resizable().scaledToFit().frame(width: 28, height: 28)
                .accessibilityHidden(true)
            Text("JellySpace").font(.app(size: 24, weight: .bold)).tracking(-0.3).lineLimit(1)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// The home while it first loads, in the shape it's about to take: the top poster fading into the
/// page with the title, details, Play and Favourite placed where they'll be, then Continue Watching's
/// cards. It breathes gently (still with Reduce Motion).
private struct JellyHomeSkeleton: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill = Color.primary.opacity(0.1)
        VStack(alignment: .leading, spacing: 22) {
            // The poster card's own shape and place, so nothing moves as it comes in.
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: Studio.corner(18), style: .continuous).fill(Color.primary.opacity(0.08))
                VStack(spacing: 10) {
                    Capsule().fill(fill).frame(width: 210, height: 30)
                    Capsule().fill(fill).frame(width: 150, height: 12)
                    HStack(spacing: 10) {
                        Capsule().fill(fill).frame(height: 44)
                        Capsule().fill(fill).frame(height: 44)
                    }.padding(.top, 5).padding(.horizontal, 16)
                }.padding(.bottom, 16)
            }
            .aspectRatio(verticalSizeClass == .compact ? 16 / 9 : 2 / 3, contentMode: .fit).padding(.horizontal, 16)
            VStack(alignment: .leading, spacing: 10) {
                Capsule().fill(fill).frame(width: 170, height: 18)
                HStack(spacing: 12) {
                    ForEach(0..<2, id: \.self) { _ in
                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: Studio.corner(8)).fill(fill).aspectRatio(16 / 9, contentMode: .fit)
                            Capsule().fill(fill).frame(width: 110, height: 12)
                            Capsule().fill(fill).frame(width: 70, height: 10)
                        }
                    }
                }
            }.padding(.horizontal, 14)
        }
        // The breathing is the whole skeleton's opacity, and only that animates: an endless animation
        // started as it appeared also carried the skeleton's own settling into place, so its shapes
        // could keep drifting with each breath.
        .transaction { @Sendable change in change.animation = nil }
        .phaseAnimator([1.0, 0.6]) { view, strength in view.opacity(strength) } animation: { _ in .easeInOut(duration: reduceMotion ? 1.6 : 0.9) }
        .accessibilityElement(children: .ignore).accessibilityLabel("Loading Jellyfin")
    }
}

/// One card in Continue Watching: the item, and whether it's a show's next episode rather than one
/// you've started.
struct JellyContinueEntry {
    let item: JellyfinClient.Item
    let nextUp: Bool
    var id: String { item.Id }
}

/// The For you row: its heading ("Because you watched Your Name") and Jellyfin's picks.
struct JellyForYou: Sendable, Codable {
    let title: String
    let items: [JellyfinClient.Item]

    /// Every library asked at once (in turn, it took the sum of them); then, in the libraries' order,
    /// the first with picks "because you watched" something, else the first with any picks at all.
    static func load(client: JellyfinClient, user: String, libraries: [String]) async -> (value: JellyForYou?, complete: Bool) {
        let answers = await withTaskGroup(of: (Int, [JellyfinClient.Recommendation]?).self) { group in
            for (offset, library) in libraries.enumerated() {
                group.addTask { (offset, try? await client.recommendations(user: user, library: library)) }
            }
            var found: [(Int, [JellyfinClient.Recommendation])] = []
            for await (offset, answer) in group { if let answer { found.append((offset, answer)) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        let complete = answers.count == libraries.count
        var fallback: JellyForYou?
        for groups in answers {
            if groups.contains(where: { ($0.RecommendationType ?? "").hasPrefix("SimilarTo") && !($0.Items ?? []).isEmpty }) { return (pick(groups), complete) }
            if fallback == nil { fallback = pick(groups) }
        }
        return (fallback, complete)
    }
    /// The first of Jellyfin's recommendation groups that has anything, with a heading for its kind.
    static func pick(_ groups: [JellyfinClient.Recommendation]) -> JellyForYou? {
        let usable = groups.filter { !($0.Items ?? []).isEmpty }
        guard let group = usable.first(where: { ($0.RecommendationType ?? "").hasPrefix("SimilarTo") }) ?? usable.first else { return nil }
        let name = group.BaselineItemName ?? ""
        let title: String = switch group.RecommendationType ?? "" {
        case "SimilarToRecentlyPlayed" where !name.isEmpty: "Because you watched " + name
        case "SimilarToLikedItem" where !name.isEmpty: "Because you liked " + name
        case let kind where kind.hasPrefix("Has") && !name.isEmpty: "More with " + name
        default: "For you"
        }
        return JellyForYou(title: title, items: group.Items ?? [])
    }
}

/// "3 new" on a show's poster: how many more unwatched episodes it has than when you last saw it in
/// JellySpace (its page opened, or first seen on the home). Watching some lowers the mark with it.
@MainActor enum JellyNewEpisodes {
    private static let key = "jellyspace.seenUnwatched"
    private static var marks: [String: Int] = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]

    static func count(_ item: JellyfinClient.Item) -> Int? {
        guard item.kind == "Series", let left = item.UserData?.UnplayedItemCount, let mark = marks[item.Id], left > mark else { return nil }
        return left - mark
    }
    /// After the home loads: a show seen for the first time sets its mark; one with fewer unwatched
    /// than its mark (you watched some) lowers it.
    static func note(_ items: [JellyfinClient.Item]) {
        var changed = false
        for item in items where item.kind == "Series" {
            guard let left = item.UserData?.UnplayedItemCount else { continue }
            if let mark = marks[item.Id], mark <= left { continue }
            marks[item.Id] = left
            changed = true
        }
        if changed { save() }
    }
    /// A show's page opened: what's new there now has been seen.
    static func seen(_ id: String, unwatched: Int) {
        guard marks[id] != unwatched else { return }
        marks[id] = unwatched
        save()
    }
    private static func save() { UserDefaults.standard.set(marks, forKey: key) }
}

/// A library, folder, show or season: folders and shows open deeper, a show lists its seasons, a
/// season its episodes, and films, episodes and videos play. Sort and Unwatched sit in the ••• menu.
struct JellyFolderPage: View {
    let route: JellyFolderRoute
    /// Posters, landscape cards or Canvas, remembered for this library or folder.
    @AppStorage private var layout: JellyGridLayout
    /// Library, Folder, Genres or Studios, remembered for this one.
    @AppStorage private var browse: JellyBrowse
    /// Sort, order and filters (JellyBrowseOptions as JSON), remembered for this one.
    @AppStorage private var optionsRaw: String
    init(route: JellyFolderRoute) {
        self.route = route
        _layout = JellyLayout.storage(route.id)
        _browse = AppStorage(wrappedValue: .library, JellyLayout.browseKey(route.id))
        _optionsRaw = AppStorage(wrappedValue: "", JellyBrowseOptions.key(route.id))
    }
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @AppStorage("jellyspace.music.view") private var musicView = "Albums"
    @State private var items: [JellyfinClient.Item] = []
    /// Genres or Studios: their tiles.
    @State private var tiles: [JellyfinClient.Item] = []
    /// The genres in here, for the Filter menu.
    @State private var genreNames: [String] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var playing: JellyPlayback?
    /// How many the server has, and how many came so far (a big folder loads 200 at a time).
    @State private var total = 0
    @State private var fetched = 0
    @State private var loadingMore = false
    /// Counts each read from the start: a next page asked for before it (another sort or view
    /// chosen meanwhile) is dropped rather than added to the new list.
    @State private var loadRun = 0
    /// Everything in here, whatever the filters ("86 of 412 films").
    @State private var allCount: Int?
    /// The letter being gone to while more loads.
    @State private var letterRun: Task<Void, Never>?
    /// Choosing several titles (nil: not).
    @State private var chosen: Set<String>?
    private let pageSize = 200
    private var music: Bool { route.type == "music" }
    private var options: JellyBrowseOptions { JellyBrowseOptions.decode(optionsRaw) }
    private var optionsBinding: Binding<JellyBrowseOptions> {
        Binding(get: { JellyBrowseOptions.decode(optionsRaw) }, set: { optionsRaw = $0.encoded })
    }
    /// Genres or Studios shown as tiles (in a library or folder that can be browsed so).
    private var showsTiles: Bool { browsable && !browse.listsTitles }
    /// Everything in a library, by title: counted, and (sorted by name) with the letters beside it.
    private var listsAll: Bool { browsable && browse == .library }
    private var lettered: Bool { listsAll && options.sort == .name && options.isAscending && layout != .canvas && total >= 40 && chosen == nil }

    var body: some View {
        ScrollViewReader { proxy in
            list.overlay(alignment: .trailing) {
                if lettered {
                    JellyLetterStrip { letter in go(to: letter, proxy: proxy) }.padding(.trailing, 2).padding(.bottom, 60).transition(.opacity)
                }
            }.animation(.smooth(duration: 0.25), value: lettered)
        }
        .diaryScreenBackground()
        .jellyFaceLock()
        .jellyPage()
        .navigationTitle(route.name).navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .toolbar {
            if sortable {
                ToolbarItem(placement: .topBarTrailing) {
                    JellyBrowseMenu(options: optionsBinding, layout: $layout, content: browsable ? $browse : nil,
                                    genres: listsAll ? genreNames : nil, choose: showsTiles || music || items.isEmpty ? nil : { withAnimation(.smooth(duration: 0.25)) { chosen = [] } })
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let chosen {
                JellySelectionBar(chosen: chosen, items: items, finished: { Task { await load() } }, close: { withAnimation(.smooth(duration: 0.25)) { self.chosen = nil } })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else { JellyMiniPlayer().padding(.bottom, 4) }
        }
        .task(id: optionsRaw + hiddenRaw + musicView + browse.rawValue) { await load() }
        .task(id: browse.rawValue) { await loadGenreNames() }
        .task(id: listsAll) { await loadCount() }
        .onDisappear { letterRun?.cancel() }
        .steadyCover(item: $playing, onDismiss: { Task { await load() } }) { JellyPlayerView(playback: $0) }
    }
    private var list: some View {
        EdgeToEdgeScroll(frosted: true) {
            VStack(alignment: .leading, spacing: 14) {
                if let client = JellySpace.client {
                    if sortable, !showsTiles, options.filtering { JellyFilterChips(options: optionsBinding).padding(.horizontal, 4) }
                    if listsAll, !items.isEmpty {
                        Text(JellyGridCount.line(shown: total, all: allCount, type: route.type, options: options)).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                            .contentTransition(.numericText()).padding(.horizontal, 4).accessibilityIdentifier("jellyspace-grid-count")
                    }
                    if music {
                        UnderlinedTabs(tabs: ["Albums", "Artists", "Folders"].map { NativeSegment(value: $0, title: $0, id: "jellyspace-music-" + $0.lowercased()) }, selection: $musicView)
                            .padding(.horizontal, 4).accessibilityElement(children: .contain).accessibilityLabel("View").accessibilityIdentifier("jellyspace-music-view")
                    }
                    if let failure { RetryNotice(message: failure) { Task { await load() } } }
                    else if loading && items.isEmpty && tiles.isEmpty { DiaryLoadingPlaceholder(label: "Loading", layout: .posterGrid(columns: 3, rows: 3)) }
                    else if showsTiles ? tiles.isEmpty : items.isEmpty {
                        Text(options.filtering && !showsTiles ? "Nothing matches these filters." : "Nothing in here.").font(.subheadline).foregroundStyle(.secondary)
                    }
                    if showsTiles {
                        // Each genre or studio of this library, opening its titles here.
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                            ForEach(tiles, id: \.Id) { tile in
                                NavigationLink(value: JellyListRoute(kind: browse == .studios ? .studio : .genre, id: tile.Id, name: tile.Name ?? "", library: route.id)) {
                                    JellyNameTile(item: tile, client: client)
                                }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-tile-" + tile.Id)
                            }
                        }
                    } else if route.kind == "Season" {
                        LazyVStack(spacing: 8) { ForEach(items, id: \.Id) { JellyEpisodeRow(item: $0, client: client, playing: $playing) } }
                    } else {
                        // Albums, videos and the rest as posters; photos as a grid of squares, songs as a
                        // list, after them.
                        let photos = items.filter { $0.kind == "Photo" }, songs = items.filter { $0.kind == "Audio" }
                        let rest = items.filter { $0.kind != "Photo" && $0.kind != "Audio" }
                        if !rest.isEmpty { JellyGrid(items: rest, client: client, playing: $playing, layout: layout, reachedEnd: { Task { await loadMore() } },
                                                       chosen: chosen == nil ? nil : Binding(get: { chosen ?? [] }, set: { chosen = $0 })) }
                        if !photos.isEmpty { JellyPhotoGrid(photos: photos, client: client) { Task { await loadMore() } } }
                        if loadingMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8) }
                        if !songs.isEmpty { JellyTrackList(tracks: songs) }
                    }
                    // A season's episodes and a folder of songs have no posters to say they've reached the
                    // end: this does, so episode 201 and song 201 come too.
                    if !showsTiles, fetched < total, route.kind == "Season" || items.allSatisfy({ $0.kind == "Audio" }) {
                        Color.clear.frame(height: 1)
                            .onScrollVisibilityChange(threshold: 0.01) { visible in if visible { Task { await loadMore() } } }
                    }
                    if loadingMore, route.kind == "Season" { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8) }
                }
            }.padding(.leading, route.kind == "Season" ? 16 : 10).padding(.trailing, route.kind == "Season" ? 16 : lettered ? 10 + JellyLetterStrip.width : 10)
                .padding(.top, 8).padding(.bottom, 110)
        }
    }

    /// To the first title at a letter: at once when it's here, else once the pages up to it are in (one
    /// request, however far down it is).
    private func go(to letter: String, proxy: ScrollViewProxy) {
        letterRun?.cancel()
        func scroll() -> Bool {
            guard let place = JellyLetterStrip.first(at: letter, in: items) else { return false }
            proxy.scrollTo(items[place].Id, anchor: .top)
            return true
        }
        if scroll() { return }
        guard fetched < total, let client = JellySpace.client else { if let last = items.last { proxy.scrollTo(last.Id, anchor: .bottom) }; return }
        letterRun = Task {
            // Slid past on the way to another letter: nothing asked for it.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let run = loadRun, user = await JellyfinUser.id(client)
            // How many come before it, counted by the server; the letter's own first row or two with them.
            let before = (try? await client.libraryPage(of: route.id, libraryType: route.type, user: user,
                                                        order: options.query(attributes: true) + [URLQueryItem(name: "NameLessThan", value: letter.lowercased())],
                                                        start: 0, limit: 0).TotalRecordCount) ?? total
            guard !Task.isCancelled, run == loadRun else { return }
            await loadMore(upTo: min(total, before + 60))
            guard !Task.isCancelled, run == loadRun else { return }
            // The grid lays its new rows out first.
            try? await Task.sleep(for: .milliseconds(30))
            if !Task.isCancelled, !scroll(), let last = items.last { proxy.scrollTo(last.Id, anchor: .bottom) }
        }
    }
    private func loadCount() async {
        guard listsAll, let client = JellySpace.client else { return }
        if allCount == nil { allCount = JellyHomeCache.counts[route.id] }
        guard let count = try? await client.libraryCount(route.id, type: route.type, user: JellyfinUser.id(client)), !Task.isCancelled else { return }
        allCount = count
        if route.kind == "CollectionFolder" { JellyHomeCache.counts[route.id] = count }
    }

    /// Seasons, a show's season list and an album keep their own order.
    private var sortable: Bool { !["Season", "Series", "MusicAlbum"].contains(route.kind) }
    /// A library or a folder in one (not music, which has its own Albums, Artists and Folders, nor a
    /// collection): it can be browsed as a whole, folder by folder, or by genre or studio.
    private var browsable: Bool { sortable && !music && route.kind != "BoxSet" }
    /// One page: everything under it (Library, with every filter) or its own level (Folder, with the
    /// sort and the watched filter: genres and the like would hide its folders).
    private func page(_ client: JellyfinClient, user: String?, start: Int, limit: Int? = nil) async throws -> JellyfinClient.Page {
        let limit = limit ?? pageSize
        if browsable, browse == .library {
            return try await client.libraryPage(of: route.id, libraryType: route.type, user: user, order: options.query(attributes: true),
                                                start: start, limit: limit)
        }
        if sortable {
            return try await client.folderPage(of: route.id, user: user, order: options.query(attributes: false), start: start, limit: limit)
        }
        return try await client.childrenPage(of: route.id, user: user, sort: nil, unwatched: false, start: start, limit: limit)
    }

    private func load() async {
        guard let client = JellySpace.client else { return }
        loadRun += 1
        loading = true; failure = nil
        defer { loading = false }
        do {
            let user = await JellyfinUser.id(client)
            if showsTiles {
                let found = browse == .studios ? try await client.studios(in: route.id, user: user) : try await client.genres(in: route.id, user: user)
                tiles = found.filter { !($0.Name ?? "").isEmpty }
                items = []; total = 0; fetched = 0
                return
            }
            tiles = []
            if music, musicView != "Folders" {
                // A music library by album or by artist (the whole library, not its folders).
                let found: [JellyfinClient.Item]
                if musicView == "Artists" {
                    found = try await client.artists(in: route.id, user: user)
                } else {
                    let options = options
                    found = try await client.items([URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"), URLQueryItem(name: "ParentId", value: route.id)],
                                                   filters: options.showFilter.map { [$0] } ?? [], user: user, sort: options.sort,
                                                   ascending: options.isAscending, limit: 2000)
                }
                total = found.count; fetched = found.count
                items = arrange(found)
                return
            }
            let first = try await page(client, user: user, start: 0)
            total = first.TotalRecordCount; fetched = first.Items.count
            items = arrange(first.Items)
        } catch {
            if !Task.isCancelled { failure = FriendlyError.message(error) }
        }
    }
    /// The genres in here, for the Filter menu (the Library view only).
    private func loadGenreNames() async {
        guard browsable, browse == .library, genreNames.isEmpty, let client = JellySpace.client else { return }
        let user = await JellyfinUser.id(client)
        genreNames = ((try? await client.genres(in: route.id, user: user)) ?? []).compactMap(\.Name)
    }
    /// The next 200, when you near the end; or (a letter chosen) everything up to a place further down.
    private func loadMore(upTo place: Int? = nil) async {
        guard !loadingMore, !loading, !showsTiles, fetched < total, !(music && musicView != "Folders"), let client = JellySpace.client else { return }
        loadingMore = true
        defer { loadingMore = false }
        let run = loadRun
        let user = await JellyfinUser.id(client)
        let limit = max(pageSize, (place ?? 0) - fetched)
        guard let next = try? await page(client, user: user, start: fetched, limit: limit), run == loadRun else { return }
        fetched += next.Items.count
        total = next.TotalRecordCount
        let known = Set(items.map(\.Id))
        items = arrange(items + next.Items.filter { !known.contains($0.Id) })
    }
    /// Without what you hid; folders first.
    private func arrange(_ found: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = JellyHidden.decode(hiddenRaw)
        let kept = found.filter { hidden[$0.Id] == nil }
        return kept.filter { JellySpace.opens($0) } + kept.filter { !JellySpace.opens($0) }
    }
}

/// While choosing several, a poster takes a tick instead of opening.
private struct JellyChoosable: ViewModifier {
    let id: String
    let name: String
    let chosen: Binding<Set<String>>?
    func body(content: Content) -> some View {
        let on = chosen?.wrappedValue.contains(id) == true
        content.allowsHitTesting(chosen == nil)
            .scaleEffect(on ? 0.94 : 1)
            .overlay(alignment: .topTrailing) {
                if chosen != nil {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.app(size: 24, weight: .medium)).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, on ? ThemeStore.accent : .black.opacity(0.35)).contentTransition(.symbolEffect(.replace))
                        .shadow(color: .black.opacity(0.4), radius: 3).padding(7).transition(.scale.combined(with: .opacity))
                }
            }
            .overlay {
                if let chosen {
                    Button { if on { chosen.wrappedValue.remove(id) } else { chosen.wrappedValue.insert(id) } } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
                        .accessibilityIdentifier("jellyspace-choose-" + id)
                }
            }
            .animation(.snappy(duration: 0.2), value: on)
    }
}

/// Less like this, and back again (its own view, so the list is only read as the menu opens).
private struct JellyLessLikeButton: View {
    let item: JellyfinClient.Item
    var body: some View {
        let less = JellyLessLike.current[item.Id] != nil
        Button(less ? "Undo less like this" : "Less like this", systemImage: less ? "arrow.uturn.backward" : "hand.thumbsdown") {
            withAnimation(.smooth(duration: 0.3)) {
                if less { JellyLessLike.remove(item.Id) } else { JellyLessLike.add(item.Id, name: item.Name ?? "Title") }
            }
        }
    }
}

/// Posters three across.
struct JellyGrid: View {
    let items: [JellyfinClient.Item]
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    var layout = JellyGridLayout.posters
    /// Called as the last poster comes on screen (to load more).
    var reachedEnd: (() -> Void)? = nil
    /// A short line under a poster, by item id (why More like this picked it).
    var notes: [String: String] = [:]
    /// Choosing several (nil: not): a tap ticks a poster instead of opening it.
    var chosen: Binding<Set<String>>? = nil
    @State private var width: CGFloat = 0
    /// Without names under the posters, the grid closes up (the Netflix look).
    @AppStorage(JellyPrefs.captionsKey) private var captions = true
    /// Without what was deleted from the server here (its place closes up, not left blank).
    private var live: [JellyfinClient.Item] {
        let edits = JellyServerEdits.shared
        return edits.deleted.isEmpty ? items : items.filter { !edits.isDeleted($0) }
    }
    var body: some View {
        if layout == .canvas {
            canvas
        } else {
            let columns = Array(repeating: GridItem(.flexible(), spacing: captions ? 12 : 6, alignment: .top), count: layout == .landscape ? 2 : 3)
            // Worked out once a redraw: each poster coming on screen asked for `live` again, filtering
            // the whole list once anything had been deleted (scrolling stuttered in a big library).
            let shown = live
            let lastID = shown.last?.Id
            LazyVGrid(columns: columns, alignment: .leading, spacing: captions ? 18 : 6) {
                ForEach(shown, id: \.Id) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        JellyTile(item: item, client: client, playing: $playing, wide: layout == .landscape)
                        if let note = notes[item.Id], !note.isEmpty {
                            Text(note).font(.app(size: 12, weight: .medium)).foregroundStyle(ThemeStore.accent).lineLimit(1)
                                .accessibilityLabel("Why: " + note)
                        }
                    }
                    .modifier(JellyChoosable(id: item.Id, name: item.Name ?? "", chosen: chosen))
                    .onAppear { if item.Id == lastID { reachedEnd?() } }
                }
            }
        }
    }
    /// Canvas: rows of three across, as posters, a wide card beside a poster, or one card the full
    /// width, in the titles' own order.
    private var canvas: some View {
        let column = max(0, (width - 24) / 3), tall = column * 1.5
        let rows = JellyCanvas.rows(live)
        return LazyVStack(spacing: 12) {
            ForEach(rows) { row in
                HStack(spacing: 12) {
                    ForEach(row.cells) { cell in
                        JellyTile(item: cell.item, client: client, playing: $playing, canvas: cell.shape)
                            .frame(width: cell.shape == .poster ? column : cell.shape == .wide ? column * 2 + 12 : width,
                                   height: cell.shape == .full ? width * 9 / 16 : tall)
                    }
                    Spacer(minLength: 0)
                }
                .onAppear { if row.id == rows.last?.id { reachedEnd?() } }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// A title's shape on the Canvas.
enum JellyCanvasShape: Hashable { case poster, wide, full }

/// The Canvas's rows. A rhythm of row shapes (three posters; a wide card and a poster; three
/// posters; a poster and a wide card; three posters; one full-width card) is followed in the titles'
/// own order: a title goes wide only when it has a landscape picture (a backdrop, Jellyfin's "Thumb"
/// art, or an episode's or video's own frame), and a row that doesn't fit falls back to three posters.
enum JellyCanvas {
    struct Cell: Identifiable {
        let item: JellyfinClient.Item
        let shape: JellyCanvasShape
        var id: String { item.Id }
    }
    struct Row: Identifiable {
        let id: Int
        let cells: [Cell]
    }
    private enum Pattern { case three, wideLeft, wideRight, full }
    private static let rhythm: [Pattern] = [.three, .wideLeft, .three, .wideRight, .three, .full]

    static func rows(_ items: [JellyfinClient.Item]) -> [Row] {
        var rows: [Row] = [], index = 0, beat = 0
        while index < items.count {
            let here = items[index], next = index + 1 < items.count ? items[index + 1] : nil
            var cells: [Cell]
            switch rhythm[beat % rhythm.count] {
            case .full where landscape(here):
                cells = [Cell(item: here, shape: .full)]
            case .wideLeft where landscape(here) && next != nil:
                cells = [Cell(item: here, shape: .wide), Cell(item: next!, shape: .poster)]
            case .wideRight where next.map(landscape) == true:
                cells = [Cell(item: here, shape: .poster), Cell(item: next!, shape: .wide)]
            case .wideRight where landscape(here) && next != nil:
                cells = [Cell(item: here, shape: .wide), Cell(item: next!, shape: .poster)]
            default:
                cells = items[index..<min(items.count, index + 3)].map { Cell(item: $0, shape: .poster) }
            }
            rows.append(Row(id: rows.count, cells: cells))
            index += cells.count
            beat += 1
        }
        return rows
    }
    /// Whether a title has a picture that suits a wide card.
    static func landscape(_ item: JellyfinClient.Item) -> Bool {
        !(item.BackdropImageTags ?? []).isEmpty || item.ImageTags?["Thumb"] != nil || item.landscapePoster
            || ["Episode", "Video", "MusicVideo"].contains(item.kind)
    }
}

/// One item: a folder, show or season opens; anything playable plays. Its poster, name and line,
/// with your progress as a thin bar and a tick once watched.
struct JellyTile: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    /// How many lines the name may take under the poster (two where names get cut short).
    /// A landscape card (16:9: the backdrop, an episode's still or a video's frame) instead of a poster.
    var wide = false
    /// The app's own home poster (as the diary's rows draw it): rounder corners, a 14-point name on
    /// two lines kept for every card so a row's cards line up.
    var home = false
    /// On the Canvas: just the picture, filling the frame it's given (a poster, or a wide or
    /// full-width card with the title's logo or name on it).
    var canvas: JellyCanvasShape? = nil
    /// A landscape card's shape (16:9; 3:2 beside posters in a Dynamic row).
    var wideRatio: CGFloat = 16 / 9
    /// A badge in place of the count or tick ("2 left"), your own rating of it, and a line under the
    /// name in place of the year.
    var badge: String? = nil
    var ownRating: Double? = nil
    var line: String? = nil
    @State private var played: Bool?
    @State private var favourite: Bool?
    @State private var photo: JellyPhotoSelection?
    // From the shared copy (TilePrefs), not three settings observers per tile.
    private var counts: Bool { TilePrefs.shared.jellyCounts }
    private var ticks: Bool { TilePrefs.shared.jellyTicks }
    private var captions: Bool { TilePrefs.shared.jellyCaptions }
    private var square: Bool { ["MusicAlbum", "MusicArtist", "Audio", "Playlist"].contains(item.kind) }
    /// Small corners without names (the Netflix look); the app's own otherwise.
    private var corner: CGFloat { Studio.corner(captions ? Gap.posterCorner : 5) }
    var body: some View {
        let tile = link.modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite,
                                               play: item.kind == "Movie" ? { playing = JellySpace.playback(item, client: client) } : nil))
        // Only a photo opens full screen from its tile (a cover on every poster was one more presenter
        // built per tile as rows scrolled in).
        if item.kind == "Photo" {
            tile.fullScreenCover(item: $photo) { _ in JellyPhotoViewer(photos: [item], client: client, start: 0) }
        } else {
            tile
        }
    }
    @ViewBuilder private var link: some View {
        if item.kind == "Audio" {
            Button { JellyMusic.shared.play([item], from: 0) } label: { face }
                .buttonStyle(.springPress).accessibilityLabel("Play " + (item.Name ?? "song")).accessibilityIdentifier("jellyspace-song-" + item.Id)
        } else if item.kind == "Photo" {
            Button { photo = JellyPhotoSelection(index: 0) } label: { face }
                .buttonStyle(.springPress).accessibilityLabel(item.Name ?? "Photo").accessibilityIdentifier("jellyspace-photo-" + item.Id)
        } else if item.kind == "MusicArtist" {
            NavigationLink(value: JellyListRoute(kind: .artist, id: item.Id, name: item.Name ?? "Artist")) { face }
                .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-artist-" + item.Id)
        } else if item.kind == "Movie" || item.kind == "Series" {
            CardLink(value: JellyDetailRoute(id: item.Id, name: item.Name ?? "")) { face }
                .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-title-" + item.Id)
        } else if JellySpace.opens(item) {
            NavigationLink(value: JellyFolderRoute(id: item.Id, name: item.Name ?? "Folder", kind: item.kind)) { face }
                .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-folder-" + item.Id)
        } else {
            Button { playing = JellySpace.playback(item, client: client) } label: { face }
                .buttonStyle(.springPress).accessibilityLabel("Play " + JellySpace.name(item)).accessibilityIdentifier("jellyspace-item-" + item.Id)
        }
    }
    @ViewBuilder private var face: some View {
        if let canvas { canvasFace(canvas) } else { cardFace }
    }
    private func canvasFace(_ shape: JellyCanvasShape) -> some View {
        Color.clear
            .overlay {
                let fallback = Artwork(path: nil, title: item.Name ?? "", initialsOnly: false)
                // By shape: a poster cell shows a cover scan's front; a wide or full card the first
                // landscape picture (a portrait "backdrop" is passed over).
                let urls = shape == .poster ? (JellySpace.poster(item, base: client.base).map { [$0] } ?? [])
                    : JellySpace.widePictures(item, base: client.base)
                if urls.isEmpty { fallback } else { JellyArt(urls: urls, shape: shape == .poster ? .portrait : .landscape) { fallback } }
            }
            .overlay(alignment: .bottomLeading) {
                if shape != .poster {
                    ZStack(alignment: .bottomLeading) {
                        LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.7), location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                        if let logo = item.ImageTags?["Logo"] {
                            JellyImage(url: JellyfinClient.imageURL(base: client.base, item: item.Id, type: "Logo", tag: logo, width: 600), mode: .fit)
                                .frame(maxWidth: shape == .full ? 240 : 160, maxHeight: shape == .full ? 84 : 60, alignment: .bottomLeading)
                                .padding(16)
                        } else {
                            Text(item.kind == "Episode" ? (item.SeriesName ?? item.Name ?? "") : JellyNames.title(item))
                                .font(.app(size: shape == .full ? 28 : 22, weight: .bold)).tracking(-0.3).foregroundStyle(.white)
                                .lineLimit(2).multilineTextAlignment(.leading).shadow(color: .black.opacity(0.4), radius: 6).padding(16)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
            .overlay(alignment: .topTrailing) { cornerBadge }
            .clipShape(RoundedRectangle(cornerRadius: Studio.corner(16))).posterArtwork()
            .overlay(RoundedRectangle(cornerRadius: Studio.corner(16)).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline))
            .contentShape(Rectangle())
            .accessibilityLabel(JellySpace.name(item))
    }
    /// New episodes, the unwatched count, or the watched tick, on the top corner.
    @ViewBuilder private var cornerBadge: some View {
        if let badge, played != true {
            Text(badge).font(.app(size: 11, weight: .bold)).foregroundStyle(ThemeStore.current.accentInk)
                .padding(.horizontal, 8).frame(minHeight: 22).background(ThemeStore.accent, in: Capsule()).padding(5)
        } else if played != true, let fresh = JellyNewEpisodes.count(item) {
            Text("\(fresh) new").font(.app(size: 11, weight: .bold)).foregroundStyle(ThemeStore.current.accentInk)
                .padding(.horizontal, 7).frame(minHeight: 22).background(ThemeStore.accent, in: Capsule()).padding(5)
                .accessibilityLabel("\(fresh) new episodes")
        } else if counts, item.kind == "Series", played != true, let left = item.UserData?.UnplayedItemCount, left > 0 {
            Text("\(left)").font(.app(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                .padding(.horizontal, 5).frame(minWidth: 22, minHeight: 22).background(ThemeStore.accent, in: Capsule()).padding(5)
        } else if ticks { JellyWatchedMark(item: item, played: played) }
    }
    private var cardFace: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Jellyfin's own posters come from its home-network address, which the public artwork
            // loader refuses (it takes TMDB's and AniList's only): JellyfinPoster loads and keeps them.
            Color.clear.aspectRatio(square ? 1 : wide ? wideRatio : 2 / 3, contentMode: .fit)
                .overlay {
                    let fallback = ZStack {
                        Artwork(path: nil, title: item.Name ?? "", initialsOnly: false)
                        if item.IsFolder == true && item.kind != "Series" && item.kind != "Season" {
                            Image(systemName: "folder.fill").font(.app(size: 30)).foregroundStyle(HomeStyle.chipText)
                        }
                    }
                    // By shape: never cut off (a cover scan's front in a poster, the first landscape
                    // picture on a wide card, else the whole picture over a blur).
                    let urls = wide && !square ? JellySpace.widePictures(item, base: client.base)
                        : (JellySpace.poster(item, base: client.base).map { [$0] } ?? [])
                    if urls.isEmpty { fallback } else { JellyArt(urls: urls, shape: square ? nil : wide ? .landscape : .portrait) { fallback } }
                }
                .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
                .overlay(alignment: .topTrailing) { cornerBadge }
                .overlay(alignment: .topLeading) {
                    if let ownRating {
                        // (One text with the picture in it: joined with +, it printed the picture's name.)
                        Text("\(Image(systemName: "star.fill")) \(ownRating.formatted(.number.precision(.fractionLength(0...1))))")
                            .font(.app(size: 12, weight: .bold)).foregroundStyle(Color(themed: "#f5c451"))
                            .padding(.horizontal, 6).padding(.vertical, 2).background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 7)).padding(6)
                            .accessibilityLabel("You rated it " + ownRating.formatted(.number.precision(.fractionLength(0...1))))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: corner)).posterArtwork()
                .overlay { if home { RoundedRectangle(cornerRadius: corner).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline) } }
            if captions {
                Text(item.kind == "Episode" ? (item.SeriesName ?? item.Name ?? "") : (item.Name ?? ""))
                    .posterTitle()
                Text(line ?? JellySpace.detail(item)).posterMetadata()
            }
        }.contentShape(Rectangle())
    }
}

/// One of search's Recommended for you: the wide picture (your progress along its foot), the name,
/// "Film · 2022", and a play circle (a film from where you stopped, a show's next episode). The rest
/// of the row opens the title's page.
struct JellySuggestionRow: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    @State private var played: Bool?
    @State private var favourite: Bool?
    @State private var starting = false

    private var line: String {
        let kind = item.kind == "Movie" ? "Film" : "Series"
        let started = item.kind == "Movie" && (item.UserData?.PlayedPercentage ?? 0) > 0
        return ([kind, item.ProductionYear.map(String.init)].compactMap { $0 } + (started ? ["Resume"] : [])).joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 12) {
            CardLink(value: JellyDetailRoute(id: item.Id, name: item.Name ?? "")) {
                HStack(spacing: 12) {
                    Color.clear.frame(width: 128, height: 72)
                        .overlay {
                            ZStack {
                                Rectangle().fill(HomeStyle.card)
                                JellyArt(urls: JellySpace.widePictures(item, base: client.base), shape: .landscape) { Color.clear }
                            }
                        }
                        .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
                        .clipShape(RoundedRectangle(cornerRadius: Studio.corner(6))).posterArtwork()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.Name ?? "").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        Text(line).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-suggestion-" + item.Id)
            Button { Task { await play() } } label: {
                ZStack {
                    Circle().strokeBorder(HomeStyle.primary, lineWidth: 2)
                    if starting { ProgressView().controlSize(.small) } else {
                        Image(systemName: "play.fill").font(.app(size: 14, weight: .bold)).foregroundStyle(HomeStyle.primary).offset(x: 1)
                    }
                }.frame(width: 38, height: 38).tapArea(38, 38)
            }
            .buttonStyle(.springPress).disabled(starting)
            .accessibilityLabel("Play " + (item.Name ?? "")).accessibilityIdentifier("jellyspace-suggestion-play-" + item.Id)
        }
        .modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite, play: nil))
    }

    /// A film plays from where you stopped; a show plays its next episode (its first if not started).
    private func play() async {
        if item.kind != "Series" {
            playing = JellySpace.playback(item, client: client)
            return
        }
        starting = true
        defer { starting = false }
        guard let user = await JellyfinUser.id(client), let next = try? await client.nextUp(series: item.Id, user: user) else { return }
        playing = JellySpace.playback(next, client: client)
    }
}

/// A season's episode: its still (a ✓ on it once watched, your progress along its foot), "3. Name"
/// on up to two lines, and the length with "Watched" or when it aired. The next one to watch sits on
/// a light card with Up next, a play sign and two lines of its story.
struct JellyEpisodeRow: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    var upNext = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var changingWatch = false
    @State private var played: Bool?
    @State private var favourite: Bool?
    @Environment(DiaryStore.self) private var store
    @AppStorage(JellyPrefs.diaryKey) private var diaryOn = true
    var body: some View {
        row.modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite, play: nil, changeWatch: toggleWatched))
            .disabled(changingWatch)
    }
    private var watched: Bool { played ?? (item.UserData?.Played == true) }
    /// Netflix's way: the still with a play sign (the red line as far as you've watched), the name and
    /// length beside it (a green tick once watched), its download at the right, and the story under it all.
    private var row: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Button { playing = JellySpace.playback(item, client: client) } label: {
                    HStack(alignment: .center, spacing: 12) {
                        still
                        VStack(alignment: .leading, spacing: 3) {
                            Text([item.IndexNumber.map { "\($0)." }, item.Name].compactMap { $0 }.joined(separator: " "))
                                .font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                .lineLimit(2).multilineTextAlignment(.leading)
                            HStack(spacing: 5) {
                                if watched { Image(systemName: "checkmark").font(.app(size: 10, weight: .heavy)).foregroundStyle(Color(themed: "#3fbf6f")).transition(.scale.combined(with: .opacity)) }
                                if !meta.isEmpty { Text(meta).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1).contentTransition(.numericText()) }
                            }
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.springPress).accessibilityLabel("Play " + JellySpace.name(item))
                .accessibilityIdentifier("jellyspace-episode-" + item.Id)
                // (Watched is in the menu a long press opens: owner's choice, 24 Dec 2026.)
                JellyEpisodeDownload(item: item)
            }
            if let overview = item.Overview.map(JellySpace.plainText), !overview.isEmpty {
                Text(overview).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 8)
    }
    private func toggleWatched() {
        guard !changingWatch else { return }
        changingWatch = true
        let previous = played, now = !watched, session = store.sessionRevision
        withAnimation(.snappy(duration: 0.2)) { played = now }
        let episode = item, toDiary = diaryOn
        Task {
            defer { changingWatch = false }
            guard let user = await JellyfinUser.id(client), session == store.sessionRevision else {
                played = previous
                if session == store.sessionRevision { store.error = "Sign in to Jellyfin to change watch status." }
                return
            }
            do { try await client.setPlayed(episode.Id, user: user, now) }
            catch {
                played = previous
                if session == store.sessionRevision { store.error = FriendlyError.message(error) }
                return
            }
            guard session == store.sessionRevision else { return }
            // Watched: in the diary too, once Jellyfin has it, as the long-press menu and finishing it in
            // the player do; un-marked, the watch that logged is taken back.
            if toDiary { JellyDiary.follow(now, episode, client: client, store: store) }
        }
    }
    private var still: some View {
        Color.clear.frame(width: 130, height: 73)
            .overlay {
                let fallback = Artwork(path: nil, title: item.Name ?? "", initialsOnly: false)
                if let url = JellyfinClient.posterURL(base: client.base, item: item.Id, tag: item.ImageTags?["Primary"]) ?? JellySpace.poster(item, base: client.base) {
                    JellyfinPoster(url: url) { fallback }
                } else { fallback }
            }
            .overlay {
                Image(systemName: "play.fill").font(.app(size: 13, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 32, height: 32).background(.black.opacity(0.45), in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            }
            .overlay(alignment: .bottomLeading) {
                // Red as far as you've watched (all the way once it's watched).
                let done = watched ? 1 : (item.UserData?.PlayedPercentage ?? 0) / 100
                if done > 0 {
                    GeometryReader { proxy in
                        Rectangle().fill(Color(red: 0.9, green: 0.04, blue: 0.08)).frame(width: proxy.size.width * min(1, done), height: 3)
                            .frame(maxHeight: .infinity, alignment: .bottom).animation(reduceMotion ? nil : .smooth(duration: 0.6), value: done)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Studio.corner(8), style: .continuous))
    }
    /// "52m", "52m · 31m left" once started, "49m · 28 Nov 2026" for one you haven't.
    private var meta: String {
        var parts: [String] = []
        let minutes = item.RunTimeTicks.map { Int($0 / 600_000_000) } ?? 0
        if watched { parts.append("Watched") }
        if minutes > 0 { parts.append(DiaryDate.duration(minutes)) }
        // Its download, while it comes.
        if let entry = JellyDownloads.shared.entry(item.Id), entry.state != .done {
            parts.append(entry.state == .paused ? "Paused" : entry.state == .failed ? "Download stopped" : entry.share > 0 ? "\(Int(entry.share * 100))%" : "Waiting")
            return parts.joined(separator: " · ")
        }
        if !watched, let percent = item.UserData?.PlayedPercentage, percent > 0, minutes > 0 {
            parts.append(DiaryDate.duration(max(1, Int(Double(minutes) * (1 - percent / 100)))) + " left")
        } else if !watched, let aired = Self.aired(item.PremiereDate) {
            parts.append(aired)
        }
        return parts.joined(separator: " · ")
    }
    /// "11 Oct 2024". Jellyfin keeps an air date as the server's local midnight in UTC
    /// ("2024-10-10T18:30:00Z" for 11 October in India), so it's read as a moment and shown in the
    /// phone's own time zone, not cut to its first ten characters.
    static func aired(_ text: String?) -> String? {
        guard let text, text.count >= 19 else { return nil }
        guard let date = DateParsers.utcSeconds.date(from: String(text.prefix(19))) else { return nil }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// How far into it you are, as a thin bar along the bottom (nothing when unstarted or watched).
struct JellyProgress: View {
    let item: JellyfinClient.Item
    var played: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        if let percent = item.UserData?.PlayedPercentage, percent > 0, !(played ?? (item.UserData?.Played == true)) {
            GeometryReader { proxy in
                Rectangle().fill(.black.opacity(0.55))
                    .overlay(alignment: .leading) { Rectangle().fill(ThemeStore.accent).frame(width: proxy.size.width * min(1, percent / 100)) }
            }.frame(height: 4)
            // Back from the player, it runs on to where you got to.
            .animation(reduceMotion ? nil : .smooth(duration: 0.6), value: percent)
        }
    }
}

struct JellyWatchedMark: View {
    let item: JellyfinClient.Item
    var played: Bool? = nil
    var body: some View {
        let on = played ?? (item.UserData?.Played == true) && item.IsFolder != true
        ZStack {
            if on {
                Image(systemName: "checkmark").font(.app(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 22, height: 22).background(.black.opacity(0.65), in: Circle()).padding(6)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }.animation(.snappy(duration: 0.25), value: on)
    }
}

/// Continue watching and Next up: a wide card (the episode's still or the film's backdrop). Its picture plays
/// at once; its name opens the film's or show's page (owner, 25 Dec 2026).
struct JellyWideCard: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    /// A show's next episode (not one you've started): tagged Next up.
    var nextUp = false
    /// Continue Watching's big card: a play circle on the picture, rounder corners, a larger title.
    var large = false
    /// Just the picture and the progress bar, smaller corners (Continue Watching with Titles off).
    var pictureOnly = false
    var onRemove: (() -> Void)? = nil
    /// Where its name and line lead (Continue Watching: the film's page, or an episode's show's). They
    /// play too, as the picture does, when there's no page.
    var page: JellyDetailRoute? = nil
    @State private var played: Bool?
    @State private var favourite: Bool?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: play) { picture }
                .buttonStyle(.springPress).accessibilityLabel("Play " + JellySpace.name(item)).accessibilityIdentifier("jellyspace-wide-" + item.Id)
            if !pictureOnly {
                if let page {
                    NavigationLink(value: page) { words }.buttonStyle(.springPress)
                        .accessibilityLabel("Open " + title).accessibilityIdentifier("jellyspace-wide-page-" + item.Id)
                } else {
                    // The same as the picture: said once.
                    Button(action: play) { words }.buttonStyle(.springPress).accessibilityHidden(true)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite, play: nil, remove: onRemove))
    }
    private func play() { playing = JellySpace.playback(item, client: client) }
    private var title: String { item.kind == "Episode" ? (item.SeriesName ?? item.Name ?? "") : (item.Name ?? "") }
    private var picture: some View {
        Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                ZStack {
                    Rectangle().fill(HomeStyle.card)
                    JellyArt(urls: JellySpace.widePictures(item, base: client.base), shape: .landscape) { Color.clear }
                }
            }
            .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
            .overlay(alignment: .topTrailing) { JellyWatchedMark(item: item, played: played) }
            .overlay(alignment: .topLeading) {
                if nextUp {
                    Text("NEXT UP").font(.app(size: 12, weight: .bold)).tracking(0.3).foregroundStyle(.white)
                        .padding(.horizontal, 7).frame(height: 20).background(.black.opacity(0.6), in: Capsule()).padding(large ? 10 : 7)
                }
            }
            .overlay {
                if large {
                    let circle: CGFloat = pictureOnly ? 40 : 58
                    Image(systemName: "play.fill").font(.app(size: pictureOnly ? 16 : 22, weight: .bold)).foregroundStyle(.white).offset(x: 2)
                        .frame(width: circle, height: circle).background(.black.opacity(0.28), in: Circle())
                        .overlay(Circle().strokeBorder(.white, lineWidth: pictureOnly ? 2 : 3)).shadow(color: .black.opacity(0.3), radius: 8)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Studio.corner(pictureOnly ? 5 : large ? 16 : 8))).contentShape(Rectangle())
    }
    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.app(size: large ? 16 : 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).shelfNameLines().padding(.top, large ? 12 : 10)
            Text(large ? JellySpace.cardLine(item) : nextUp || (item.UserData?.PlayedPercentage ?? 0) > 0 ? JellySpace.continueLine(item) : JellySpace.detail(item))
                .font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1).padding(.top, large ? 3 : 2)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

/// A long press on a poster or row: play (a film), watched or unwatched, favourite, and an episode's show.
struct JellyItemMenu: ViewModifier {
    let item: JellyfinClient.Item
    @Binding var played: Bool?
    @Binding var favourite: Bool?
    let play: (() -> Void)?
    var remove: (() -> Void)? = nil
    var changeWatch: (() -> Void)? = nil
    @Environment(AppRouter.self) private var router
    @Environment(DiaryStore.self) private var store
    /// Read when a watch is marked (a settings observer per poster otherwise).
    private var diaryOn: Bool { UserDefaults.standard.object(forKey: JellyPrefs.diaryKey) as? Bool ?? true }
    @State private var confirmDelete = false
    @State private var deleteFailure: String?
    @ViewBuilder func body(content: Content) -> some View {
        if JellyServerEdits.shared.isDeleted(item) {
            // Deleted from the server here: gone from every row at once.
            EmptyView()
        } else if ["CollectionFolder", "Photo", "PhotoAlbum"].contains(item.kind) {
            content
        } else {
            content.contextMenu {
                if let play { Button("Play", systemImage: "play.fill", action: play) }
                let isPlayed = played ?? (item.UserData?.Played == true)
                Button(isPlayed ? "Mark as unwatched" : "Mark as watched", systemImage: isPlayed ? "eye.slash" : "checkmark.circle") {
                    if let changeWatch { changeWatch(); return }
                    played = !isPlayed
                    let id = item.Id, now = !isPlayed, watched = item
                    let toDiary = diaryOn && ["Movie", "Episode"].contains(item.kind)
                    send({ client, user in try await client.setPlayed(id, user: user, now) }, done: {
                        // Watched: in the diary too (as finishing it in the player does), once Jellyfin has it;
                        // un-marked, the watch that logged is taken back.
                        if toDiary, let client = JellySpace.client { JellyDiary.follow(now, watched, client: client, store: store) }
                    }, undo: { played = isPlayed })
                }
                if let remove { Button("Remove from Continue Watching", systemImage: "minus.circle", action: remove) }
                let isFavourite = favourite ?? (item.UserData?.IsFavorite == true)
                Button(isFavourite ? "Remove from favourites" : "Add to favourites", systemImage: isFavourite ? "heart.slash" : "heart") {
                    favourite = !isFavourite
                    let id = item.Id, now = !isFavourite
                    send({ client, user in try await client.setFavourite(id, user: user, now) }, undo: { favourite = isFavourite })
                }
                if let listed = JellyMyList.listed(item) {
                    let isListed = JellyMyList.shared.has(listed)
                    Button(isListed ? "Remove from My List" : "Add to My List", systemImage: isListed ? "minus" : "plus") { JellyMyList.shared.change(listed, store: store) }
                }
                if item.kind == "Episode", let series = item.SeriesId {
                    Button("Go to show", systemImage: "tv") {
                        router.push(JellyDetailRoute(id: series, name: item.SeriesName ?? ""), tab: router.selectedTab)
                    }
                }
                if JellyDiaryLink.offers(item) {
                    Button("View in Diary", systemImage: "book") { openDiary() }
                }
                JellyDownloadButton(item: item)
                if ["Movie", "Episode", "Video"].contains(item.kind), let url = JellySpace.client?.streamURL(item.Id) {
                    Button("Open in Infuse", systemImage: "arrow.up.forward.app") { JellySpace.open(url, in: "Infuse") }
                }
                if item.kind == "Movie" || item.kind == "Series" { JellyLessLikeButton(item: item) }
                Button("Hide", systemImage: "eye.slash") { JellyHidden.hide(item.Id, name: item.Name ?? "Item") }
                if JellyServerEdits.shared.canDelete, JellyServerEdits.deletable(item) {
                    Divider()
                    Button("Delete from server", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            }
            // The two alerts on a view made only while one is up: on every poster they were two more
            // presenters built for each tile as rows scrolled in (the stutter of a fast scroll).
            .background {
                if confirmDelete || deleteFailure != nil {
                    Color.clear
                        .alert("Delete “\(JellySpace.name(item))”?", isPresented: $confirmDelete) {
                            Button("Delete from server", role: .destructive) { delete() }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text(JellyServerEdits.warning(kind: item.kind)) }
                        .alert("Couldn't delete", isPresented: Binding(get: { deleteFailure != nil }, set: { if !$0 { deleteFailure = nil } })) {
                            Button("OK", role: .cancel) {}
                        } message: { Text(deleteFailure ?? "") }
                }
            }
        }
    }
    /// View in Diary: the film's or show's page in the diary (an episode's or season's show's).
    private func openDiary() {
        let item = item, tab = router.selectedTab
        Task {
            guard let client = JellySpace.client, let route = await JellyDiaryLink.route(for: item, client: client) else { return }
            router.push(route, tab: tab)
        }
    }
    /// Deletes it from the server; it leaves the rows once the server says it's done.
    private func delete() {
        let id = item.Id
        Task {
            guard let client = JellySpace.client else { return }
            do {
                try await client.delete(id)
                withAnimation(.smooth) { _ = JellyServerEdits.shared.deleted.insert(id) }
            } catch {
                deleteFailure = FriendlyError.message(error)
            }
        }
    }
    /// Sends a change to Jellyfin; if it's refused (or there's no server or user), the tick or heart
    /// shown goes back, so it never looks saved when it isn't.
    private func send(_ change: @escaping @Sendable (JellyfinClient, String) async throws -> Void,
                      done: @escaping @MainActor () -> Void = {}, undo: @escaping @MainActor () -> Void) {
        Task {
            guard let client = JellySpace.client, let user = await JellyfinUser.id(client) else { undo(); return }
            do {
                try await change(client, user)
                done()
            } catch {
                withAnimation(.snappy(duration: 0.2)) { undo() }
            }
        }
    }
}

/// The ••• menu over a folder or list: Sort (name, date added, year, rating) and Unwatched only.
/// How a library or folder is browsed: Library, everything in it on one page however deep its
/// folders go (the default); Folder, one level at a time as the folders are on disk; or its Genres
/// or Studios as tiles, each opening its titles in this library.
enum JellyBrowse: String, CaseIterable {
    case library, folder, genres, studios
    var title: String {
        switch self {
        case .library: "Library"
        case .folder: "Folder"
        case .genres: "Genres"
        case .studios: "Studios"
        }
    }
    var symbol: String {
        switch self {
        case .library: "square.stack"
        case .folder: "folder"
        case .genres: "theatermasks"
        case .studios: "building.2"
        }
    }
    /// Library and Folder list titles (so they sort and filter); Genres and Studios list tiles.
    var listsTitles: Bool { self == .library || self == .folder }
}

/// How a library, folder or list lays its titles out: posters three across, landscape cards two
/// across, or Canvas (a mosaic of posters, wide and full-width cards, each title in the shape its
/// pictures suit). Remembered for each one.
enum JellyGridLayout: String, CaseIterable {
    case posters, landscape, canvas
    var title: String {
        switch self {
        case .posters: "Posters"
        case .landscape: "Landscape"
        case .canvas: "Canvas"
        }
    }
    var symbol: String {
        switch self {
        case .posters: "rectangle.portrait"
        case .landscape: "rectangle"
        case .canvas: "square.grid.3x3.square"
        }
    }
}

@MainActor enum JellyLayout {
    /// The first version kept only Landscape on or off, under this key.
    static func key(_ section: String) -> String { "jellyspace.layout." + section }
    static func modeKey(_ section: String) -> String { "jellyspace.layoutMode." + section }
    static func browseKey(_ section: String) -> String { "jellyspace.browse." + section }
    /// A section's layout setting, starting from its old Landscape switch.
    static func storage(_ section: String) -> AppStorage<JellyGridLayout> {
        AppStorage(wrappedValue: UserDefaults.standard.bool(forKey: key(section)) ? .landscape : .posters, modeKey(section))
    }
}

/// What JellySpace's pages share: the client, posters, names and which items open or play.
@MainActor enum JellySpace {
    static var client: JellyfinClient? {
        // A user you signed in as (Settings → JellySpace) stands in for the server's API key. Both
        // are read from the Keychain once and kept (pages ask for the client on every redraw).
        guard let base = JellyfinSettings.address else { return nil }
        // A key that isn't there is asked for again: started on a locked iPhone, JellySpace had none
        // until the app was closed.
        if keyCache == nil { keyCache = JellyAccount.token ?? JellyfinSettings.apiKey }
        guard let key = keyCache else { return nil }
        return JellyfinClient(base: base, key: key)
    }
    private static var keyCache: String?
    /// After the key changes: a new server key, a sign-in, a sign-out.
    static func resetKey() { keyCache = nil }
    /// Jellyseerr, when its address and key are set (Settings → JellySpace).
    static var seerr: JellySeerr? {
        guard let text = UserDefaults.standard.string(forKey: JellyPrefs.seerrAddressKey), let base = JellyfinSettings.normalized(text),
              let key = JellySecrets.read("seerr-key"), !key.isEmpty else { return nil }
        return JellySeerr(base: base, key: key)
    }
    /// The player a video can be handed to: Infuse, which opens the stream by its link.
    static let otherPlayers = ["Infuse"]
    static func open(_ url: URL, in app: String) {
        let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        if let target = URL(string: "infuse://x-callback-url/play?url=" + encoded) { UIApplication.shared.open(target) }
    }
    /// Folders, shows and seasons open; films, episodes and videos play.
    static func opens(_ item: JellyfinClient.Item) -> Bool { item.IsFolder == true || ["Folder", "CollectionFolder", "Series", "Season", "BoxSet"].contains(item.kind) }
    static func playback(_ item: JellyfinClient.Item, client: JellyfinClient, source: String? = nil) -> JellyPlayback? {
        // Downloaded, it plays from the phone.
        if let file = JellyDownloads.shared.file(item.Id, at: client.place, source: source) {
            return JellyPlayback(id: item.Id, url: file, title: name(item), item: item, client: client, source: source)
        }
        guard let url = client.streamURL(item.Id, source: source) else { return nil }
        return JellyPlayback(id: item.Id, url: url, title: name(item), item: item, client: client, source: source)
    }
    /// An episode by its show's poster; anything else by its own.
    static func poster(_ item: JellyfinClient.Item, base: URL) -> URL? {
        if item.kind == "Episode", let series = item.SeriesId, let tag = item.SeriesPrimaryImageTag { return JellyfinClient.posterURL(base: base, item: series, tag: tag) }
        return JellyfinClient.posterURL(base: base, item: item.Id, tag: item.ImageTags?["Primary"])
    }
    static func wideImage(_ item: JellyfinClient.Item, base: URL) -> URL? {
        if item.kind == "Episode", let still = item.ImageTags?["Primary"] {
            return JellyfinClient.imageURL(base: base, item: item.Id, type: "Primary", tag: still)
        }
        if let tag = item.BackdropImageTags?.first { return JellyfinClient.imageURL(base: base, item: item.Id, type: "Backdrop", tag: tag) }
        if let parent = item.ParentBackdropItemId, let tag = item.ParentBackdropImageTags?.first {
            return JellyfinClient.imageURL(base: base, item: parent, type: "Backdrop", tag: tag)
        }
        return poster(item, base: base)
    }
    /// "S1 E4 · Name" for an episode, the year for a film, what a folder is.
    static func detail(_ item: JellyfinClient.Item) -> String {
        if item.kind == "Video", let path = item.Path, !path.isEmpty {
            return path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        }
        switch item.kind {
        case "Episode":
            let place = [item.ParentIndexNumber.map { "S\($0)" }, item.IndexNumber.map { "E\($0)" }].compactMap { $0 }.joined(separator: ":")
            return [place.isEmpty ? nil : place, item.Name].compactMap { $0 }.joined(separator: " - ")
        case "Series": return item.ProductionYear.map(String.init) ?? "Show"
        case "Season": return "Season"
        case "Movie": return item.ProductionYear.map(String.init) ?? "Movie"
        case "PhotoAlbum": return "Album"
        case "MusicAlbum": return item.AlbumArtist ?? item.ProductionYear.map(String.init) ?? "Album"
        case "MusicArtist": return "Artist"
        case "Audio": return JellyMusic.artist(item) ?? "Song"
        case "BoxSet": return item.ChildCount.map { $0.counted("title", "titles") } ?? "Collection"
        default: return item.IsFolder == true ? "Folder" : (item.ProductionYear.map(String.init) ?? "Video")
        }
    }
    static func name(_ item: JellyfinClient.Item) -> String {
        guard item.kind == "Episode", let show = item.SeriesName else { return JellyNames.title(item) }
        return show + " · " + detail(item)
    }
    /// Jellyfin's overviews carry HTML (<br>, <i>): shown as plain text.
    static func plainText(_ html: String) -> String {
        html.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// The page of a film, or of an episode's show. (A video of your own has none.)
    static func page(_ item: JellyfinClient.Item) -> JellyDetailRoute? {
        switch item.kind {
        case "Movie": JellyDetailRoute(id: item.Id, name: item.Name ?? "")
        case "Episode": item.SeriesId.map { JellyDetailRoute(id: $0, name: item.SeriesName ?? "") }
        default: nil
        }
    }
    /// Continue Watching's big card: an episode's "S1 · E2 - Name", a film's "2023 · 1h 2m left".
    static func cardLine(_ item: JellyfinClient.Item) -> String {
        if item.kind == "Episode" {
            let place = [item.ParentIndexNumber.map { "S\($0)" }, item.IndexNumber.map { "E\($0)" }].compactMap { $0 }.joined(separator: " · ")
            return [place.isEmpty ? nil : place, item.Name].compactMap { $0 }.joined(separator: " - ")
        }
        return continueLine(item)
    }
    /// "S2:E5 · 14m left", a film's "2023 · 1h 2m left": a Continue Watching card's line.
    static func continueLine(_ item: JellyfinClient.Item) -> String {
        var parts: [String] = []
        if item.kind == "Episode" {
            let place = [item.ParentIndexNumber.map { "S\($0)" }, item.IndexNumber.map { "E\($0)" }].compactMap { $0 }.joined(separator: ":")
            if !place.isEmpty { parts.append(place) }
        } else if let year = item.ProductionYear {
            parts.append(String(year))
        }
        if let percent = item.UserData?.PlayedPercentage, percent > 0, let ticks = item.RunTimeTicks, ticks > 0 {
            parts.append(DiaryDate.duration(max(1, Int(Double(ticks) / 600_000_000 * (1 - percent / 100)))) + " left")
        }
        return parts.joined(separator: " · ")
    }
    /// A wide card's picture: the backdrop, else Jellyfin's landscape "Thumb" art, else a wide frame.
    static func canvasImage(_ item: JellyfinClient.Item, base: URL) -> URL? {
        if let tag = item.BackdropImageTags?.first { return JellyfinClient.imageURL(base: base, item: item.Id, type: "Backdrop", tag: tag) }
        if let thumb = item.ImageTags?["Thumb"] { return JellyfinClient.imageURL(base: base, item: item.Id, type: "Thumb", tag: thumb) }
        return wideImage(item, base: base)
    }
    static func symbol(_ libraryType: String?) -> String {
        switch libraryType {
        case "movies": "film"
        case "tvshows": "tv"
        case "homevideos": "video"
        case "photos": "photo.on.rectangle"
        case "music": "music.note"
        case "musicvideos": "music.note.tv"
        default: "folder"
        }
    }
}
