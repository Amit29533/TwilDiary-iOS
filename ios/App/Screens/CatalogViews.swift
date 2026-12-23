import SwiftUI
import UIKit
import TwilDiaryCore

struct CatalogGrid: View {
    @Environment(DiaryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("catalogGrid") private var grid = true
    let items: [CatalogItem]
    var showsLayoutToggle = true
    var forceGrid = false
    private var useGrid: Bool { forceGrid || grid }
    @PosterSizing private var posterSize
    private var columns: Int { useGrid ? (forceGrid && typeSize.isAccessibilitySize ? 2 : posterSize.columns) : 1 }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsLayoutToggle { HStack { Spacer(); CollectionLayoutToggle(grid: $grid, collection: "catalog") } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: columns), alignment: .leading, spacing: useGrid ? Gap.gridRow : 10) {
                ForEach(items, id: \.displayKey) { item in
                    Group {
                        if let saved = store.libraryIdentity(item) { CardLink(value: saved) { card(item) } }
                        else { CardLink(value: item.route) { card(item) } }
                    }.buttonStyle(.springPress).accessibilityIdentifier("catalog-" + item.displayKey)
                }
            }
        }
    }
    @ViewBuilder private func card(_ item: CatalogItem) -> some View {
        if useGrid { CatalogPoster(item: item, profileTypography: forceGrid && typeSize.isAccessibilitySize) }
        else {
            HStack(spacing: 12) {
                Artwork(path: item.artwork, title: item.name, initialsOnly: false).frame(width: posterSize.row, height: posterSize.rowHeight).clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    Text((item.year.map(String.init) ?? "Year unknown") + (item.inLibraryId == nil ? "" : " · In library")).font(.app(size: 12)).foregroundStyle(.secondary)
                    if let score = item.rating, score > 0 { Label(score.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill").font(.app(size: 12)).foregroundStyle(.yellow) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                DiaryIcon(name: "chevron-right", size: 16).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
    }
}

struct CatalogPoster: View {
    let item: CatalogItem
    var profileTypography = false
    /// The person's role on this title, joined to the year line.
    var role: String? = nil
    @Environment(DiaryStore.self) private var store
    private var showsCaption: Bool { TilePrefs.shared.posterCaptions }
    var body: some View {
        let score = PosterScores.score(for: item, store: store)
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if item.artwork == nil && !showsCaption {
                    // No poster: the name on a grey tile the size of one, not a placeholder that looks broken.
                    Text(item.name).font(.app(size: 14, weight: .semibold)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .lineLimit(4).minimumScaleFactor(0.8).padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .tertiarySystemFill))
                        .posterAspect().posterArtwork()
                } else {
                    Artwork(path: item.artwork, title: item.name, initialsOnly: false, posterScore: score)
                        .posterAspect()
                }
            }
                .overlay(alignment: Studio.badgeCorner(.topLeading)) { if item.artwork == nil, !showsCaption, let score { PosterScoreBadge(score: score) } }
                .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                .wantsPosterScore(item, known: score, store: store)
            if !showsCaption {
                EmptyView()
            } else if profileTypography {
                ProfileCardCaption(title: item.name).padding(.top, 8)
                if let year = item.year { ProfileCardCaption(title: String(year), secondary: true).padding(.top, 4) }
            } else {
                Text.shelfTitle(item.name).posterTitle()
                Text(details).posterMetadata()
            }
        }.accessibilityElement(children: .combine)
    }
    /// "2008 · Marcus Pike", or the year alone.
    private var details: String {
        let details = [item.year.map(String.init), ProfileText.line(role), item.inLibraryId == nil || role != nil ? nil : "In library"].compactMap { $0 }.joined(separator: " · ")
        return details.isEmpty ? " " : details
    }
}

struct CatalogSearchView: View {
    @PosterSizing private var posterSize
    var universal = false
    @Environment(\.dynamicTypeSize) private var typeSize
    /// Grows as its symbol does (iPhone's largest sizes made a circle that filled the row).
    private var addControlHeight: CGFloat { 44 * max(1, TextScale.current) }
    @State private var libraryExpanded = false
    @State private var onlineExpanded = false
    @AppStorage("recentSearches.v1") private var recentJSON = "[]"
    /// The search bar's AI pill: search by description with Gemini. Off again each time the app
    /// opens, so searches don't keep going to Gemini unnoticed.
    @State private var aiSearch = false
    /// What AI search asks Gemini: set when you press Search (or turn AI on with text typed),
    /// never while you type, so each description is one request.
    @State private var aiQuery = ""
    var onLibraryChoose: ((String) -> Void)? = nil
    var onCatalogChoose: ((CatalogRoute) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @State private var query = ""
    @State private var identified: [SearchLibraryTitle] = []
    @State private var results: [CatalogItem] = []
    @State private var loading = false
    @State private var failure: String?
    @State private var failedPage: Int?
    @State private var dismissKeyboard = 0
    @AppStorage("searchGrid") private var grid = false
    @State private var page = 1
    @State private var totalPages = 0
    @State private var libraryLimit = 20
    @State private var generation = UUID()
    private struct SearchScope: Hashable { let query: String; let session: UUID }
    @State private var activeScope: SearchScope?
    @State private var completedScope: SearchScope?
    @State private var pageTask: Task<Void, Never>?
    /// Search's kind chips (design): All, Movies, Shows, Anime, People.
    enum Kind: String, CaseIterable {
        case all = "All", movies = "Movies", shows = "Shows", anime = "Anime", people = "People"

        static func title(_ type: MediaKind, anime: Bool) -> Self {
            if anime { return .anime }
            return type == .movie ? .movies : .shows
        }

        func includes(_ type: MediaKind, anime: Bool) -> Bool {
            self == .all || self == Self.title(type, anime: anime)
        }
    }
    @State private var kind = Kind.all
    @State private var mixedPeople: [SearchPerson]?
    @State private var peopleMatch: (scope: SearchScope, count: Int)?
    @State private var adding = Set<String>()
    @State private var addFailures: [String: String] = [:]
    /// A Planned result whose removal is being asked about (its library id).
    @State private var removingPlanned: String?
    @AppStorage("confirmDeletions") private var confirmDeletions = true
    var body: some View {
        let scope = searchScope
        let ranked = universal && ready ? allResults : []
        let counts = Dictionary(grouping: ranked, by: \.kind).mapValues { $0.count }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                SearchField(placeholder: universal ? "Titles or people" : "Title or IMDb ID…", text: $query, label: "Search library and online", autoFocus: !universal, focusRevision: universal ? router.searchFocusRevision : 0, dismissRevision: dismissKeyboard,
                            ai: universal ? $aiSearch : nil, onSearch: {
                                if aiSearch && ready { aiQuery = normalized }
                            })
                if universal {
                    NavigationLink(value: SearchLabRoute()) {
                        Image(systemName: "flask").frame(minWidth: 28, minHeight: 32)
                    }.dynamicTypeSize(...DynamicTypeSize.xLarge).buttonStyle(.glass).buttonBorderShape(.circle).accessibilityLabel("Search Lab").accessibilityHint("Open advanced filters").accessibilityIdentifier("search-browse-lab")
                }
                if let onClose { Button(action: onClose) { RoundTool(icon: "x") }.buttonStyle(.plain).accessibilityLabel("Close search") }
            }
            if universal { kindChips(counts: counts, total: ranked.count) }
            if !ready {
                if universal { SearchLandingView(kind: kind, recent: recent, choose: { query = $0 }, clear: { recentJSON = "[]" }, remove: { forget($0) }).id(kind) }
                else { Text("Find a title, or paste an IMDb ID.").font(.app(size: 14)).foregroundStyle(.secondary) }
            }
            // Nothing found: the closest spelling ("breking bad" → Breaking Bad).
            if universal && ready && !aiSearch && !isIMDbLookup && kind != .people && completedScope == scope && failure == nil && !loading && ranked.isEmpty
                && (kind != .all || (peopleMatch?.scope == scope && peopleMatch?.count == 0)) {
                DidYouMeanView(query: scope.query) { query = $0 }
            }
            if universal && ready { universalResults(ranked) }
            // Studios and franchises named like the search, under the titles.
            if universal && ready && !isIMDbLookup && kind != .people {
                SearchStudiosAndFranchises(query: scope.query, kind: kind, onChoose: { rememberQuery(); dismissKeyboard += 1 })
            }
            if ready && !universal {
                // In your library (only when something matches).
                if !localMatches.isEmpty {
                    HStack { Text("In Library · \(localMatches.count)").font(.app(size: 15, weight: .semibold)); Spacer(); CollectionLayoutToggle(grid: $grid, collection: "search") }
                    CollectionLayout(grid: grid, columns: 3) { ForEach(localMatches.prefix(libraryShown)) { title in
                        PosterButton { chooseLibrary(title.id, source: $0) } label: { searchRow(title) }.buttonStyle(.plain)
                            .accessibilityIdentifier((onLibraryChoose == nil ? "search-library-" : "match-title-") + title.id)
                    } }
                    if localMatches.count > libraryShown { Button("More library matches") { if universal && !libraryExpanded { libraryExpanded = true } else { libraryLimit += 20 } }.font(.app(size: 13)).frame(minHeight: 44) }
                }
                // Online (TMDB): only while it's loading, has results, or failed.
                if (loading && results.isEmpty) || !visibleOnline.isEmpty || failure != nil {
                if !universal || !visibleOnline.isEmpty || failure != nil { Text(universal ? "Movies & shows" : "Not in library").font(.app(size: 15, weight: .semibold)) }
                if loading && results.isEmpty { DiaryLoadingPlaceholder(label: "Searching online", layout: .list(rows: 5)) }
                if let failure { HStack { Text(failure).font(.app(size: 13)).foregroundStyle(.secondary); Spacer(minLength: 0); Button("Retry") { requestPage(page) }.font(.app(size: 13)) } }
                CollectionLayout(grid: grid, columns: 3) { ForEach(Array(visibleOnline.prefix(onlineShown)), id: \.key) { item in
                    PosterButton { chooseCatalog(item.route, source: $0) } label: { onlineRow(item) }
                        .buttonStyle(.plain).accessibilityIdentifier("search-" + item.key)
                } }
                if visibleOnline.count > onlineShown {
                    Button("More movies and shows") { onlineExpanded = true }.font(.app(size: 13)).foregroundStyle(.primary).frame(minHeight: 44)
                }
                }
                if totalPages > 1 && (!universal || onlineExpanded) {
                    HStack { Button("Previous") { requestPage(page - 1) }.disabled(page <= 1 || loading); Spacer(); Text("Page \(page) of \(totalPages)").font(.app(size: 13)).foregroundStyle(.secondary); Spacer(); Button("Next") { requestPage(page + 1) }.disabled(page >= min(500, totalPages) || loading) }.font(.app(size: 13))
                }
            }
            if universal && ready && !isIMDbLookup && ((kind == .all && !aiSearch) || kind == .people) {
                SearchPeopleView(query: scope.query, limit: kind == .people ? 40 : 6,
                                 mixed: kind == .all && activeScope == scope ? mixedPeople : nil,
                                 usePreview: kind == .all && !store.isPreview && TMDBDirect.token(store) != nil
                                     && !(activeScope == scope && mixedPeople == nil && (failure != nil || completedScope == scope)),
                                 onChoose: {
                    rememberQuery()
                    dismissKeyboard += 1
                },
                                 onCount: { count in
                    if scope == searchScope { peopleMatch = (scope, count) }
                }).id(scope).id(kind == .people)
            }
            if universal && ready && kind != .people { SearchJellyfinView(query: normalized, kind: kind) }
            // Watch history: when a library title matches (its watches are the ones to find).
            if universal && ready && kind != .people && localMatches.contains(where: { includesCategory($0.category) }) {
                NavigationLink(value: HistoryRoute(query: normalized)) {
                    HStack { Label("Watch history matches", systemImage: "clock.arrow.circlepath"); Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary) }.frame(minHeight: 44)
                }.simultaneousGesture(TapGesture().onEnded { rememberQuery() }).foregroundStyle(.primary).accessibilityIdentifier("search-history-matches")
            }
        }.padding(.horizontal, 14).padding(.bottom, 12)
            .task(id: kind == .people ? nil : Optional(scope)) { if kind != .people && completedScope != scope { await search(number: 1, reset: true) } }
            .onChange(of: aiSearch) { _, on in aiQuery = on && ready ? normalized : "" }
            .onChange(of: normalized) { _, value in if value != aiQuery { aiQuery = "" } }
            .onDisappear { pageTask?.cancel(); generation = UUID(); loading = false }
    }
    // MARK: Universal results (owner's design): kind chips, SHOWS & MOVIES as cards, PEOPLE

    @ViewBuilder private func kindChips(counts: [Kind: Int], total: Int) -> some View {
        if ThemeStore.current.native && !typeSize.isAccessibilitySize {
            NativeSegmentedControl(segments: Kind.allCases.map { item in
                NativeSegment(value: item, title: item.rawValue + (ready ? count(item, counts: counts, total: total).map { " \($0)" } ?? "" : ""), id: "search-kind-" + item.rawValue.lowercased(),
                              dimmed: ready && count(item, counts: counts, total: total) == 0)
            }, selection: $kind)
        } else {
            classicKindChips(counts: counts, total: total)
        }
    }
    private func classicKindChips(counts: [Kind: Int], total: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Kind.allCases, id: \.self) { item in
                    let on = kind == item
                    // A kind with no results reads dimmer (it still opens).
                    let empty = !on && ready && count(item, counts: counts, total: total) == 0
                    Button { kind = item } label: {
                        HStack(spacing: 6) {
                            Text(item.rawValue)
                            if ready, let count = count(item, counts: counts, total: total) {
                                Text(count.formatted()).foregroundStyle(on ? ThemeStore.current.chipInk.opacity(0.7) : HomeStyle.secondary).monospacedDigit()
                            }
                        }.font(.app(size: 15, weight: .semibold))
                            .foregroundStyle(on ? ThemeStore.current.chipInk : empty ? HomeStyle.muted : HomeStyle.primary)
                            .padding(.horizontal, 15).padding(.vertical, typeSize.isAccessibilitySize ? 8 : 0).frame(minHeight: 40)
                            .background(on ? HomeStyle.chipText : HomeStyle.round, in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? .clear : HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("search-kind-" + item.rawValue.lowercased())
                }
            }
        }.scrollIndicators(.hidden)
    }
    /// One result: a library match or an online title, with its kind.
    private struct Result: Identifiable {
        let id: String
        let name: String
        let poster: String?
        let detail: String
        let kind: Kind
        let libraryID: String?
        let route: CatalogRoute?
        var alias: String? = nil
    }
    private static func key(_ route: CatalogRoute) -> String { route.kind.rawValue + ":" + String(route.id) }
    private var allResults: [Result] {
        let local = localMatches
        let library = local.map { title in
            Result(id: "library:" + title.id, name: title.name, poster: title.artwork,
                   detail: [title.category == "movie" ? "Movie" : title.category == "anime-movie" ? "Anime · Movie" : title.category == "anime" ? "Anime · Series" : "Show",
                            title.year.map(String.init)].compactMap { $0 }.joined(separator: " · "),
                   kind: title.category.hasPrefix("anime") ? .anime : title.category == "movie" ? .movies : .shows, libraryID: title.id, route: nil, alias: title.matchedName.flatMap { $0.localizedCaseInsensitiveCompare(title.name) == .orderedSame ? nil : $0 })
        }
        let saved = Set(local.map(\.id))
        let jellyfin = Set(JellyfinShelf.shared.entries.compactMap { entry in
            entry.tmdb.map { CatalogRoute(kind: entry.movie ? .movie : .tv, id: $0) }
        })
        let online = visibleOnline.compactMap { item -> Result? in
            let owned = store.libraryIdentity(item)
            if let owned, saved.contains(owned) { return nil }
            let anime = item.isAnime == true
            let type = item.mediaType == .tv ? "Series" : "Movie"
            return Result(id: "online:" + item.key, name: item.name, poster: item.artwork,
                          detail: [anime ? "Anime · " + type : item.mediaType == .tv ? "Show" : "Movie", item.year.map(String.init), jellyfin.contains(item.route) ? "On Jellyfin" : nil].compactMap { $0 }.joined(separator: " · "),
                          kind: Kind.title(item.mediaType, anime: anime), libraryID: owned, route: item.route)
        }
        let needle = normalized.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        var exact: [Result] = [], prefix: [Result] = [], other: [Result] = []
        for row in library + online {
            let names = [row.name, row.alias].compactMap { $0?.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current) }
            if names.contains(needle) { exact.append(row) }
            else if names.contains(where: { $0.hasPrefix(needle) }) { prefix.append(row) }
            else { other.append(row) }
        }
        return exact + prefix + other
    }
    private func count(_ item: Kind, counts: [Kind: Int], total: Int) -> Int? {
        guard !aiSearch else { return nil }
        let peopleCount = peopleMatch.flatMap { $0.scope == searchScope ? $0.count : nil }
        return switch item {
        case .all: total + (peopleCount ?? 0)
        case .people: peopleCount
        default: counts[item, default: 0]
        }
    }
    @ViewBuilder private func universalResults(_ ranked: [Result]) -> some View {
        let shown = ranked.filter { kind == .all || $0.kind == kind }
        // AI on: Gemini's matches for the description first, then the usual results.
        if aiSearch && kind != .people { SemanticSearchSection(query: aiQuery, kind: kind) }
        if kind != .people {
            if !shown.isEmpty || loading || failure != nil {
                Text("Titles").font(.app(size: 17, weight: .semibold)).foregroundStyle(.primary).padding(.top, 6)
            }
            if loading && shown.isEmpty { DiaryLoadingPlaceholder(label: "Searching online", layout: .list(rows: 5)) }
            if let failure, activeScope == searchScope {
                if let failedPage { RetryNotice(message: failure) { requestPage(failedPage) } }
                else { Text(failure).font(.app(size: 15)).foregroundStyle(.secondary) }
            }
            // One card, a row per result with a hairline between; posters keep their full 78 by 117
            // size (owner's call, 25 Nov 2026: they had been shrunk without asking).
            let rows = onlineExpanded && activeScope == searchScope ? shown : Array(shown.prefix(8))
            if !rows.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, result in
                        if index > 0 { Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, 24 + posterSize.row) }
                        resultRow(result)
                    }
                }.mediaSurface()
            }
            if !loading && failure == nil && (hasMore || (!onlineExpanded && shown.count > 8)) {
                Button {
                    if onlineExpanded || shown.count <= 8 { requestPage(page + 1) }
                    onlineExpanded = true
                } label: {
                    Text(onlineExpanded || shown.count <= 8 ? "Load more titles" : hasMore ? "Show more titles" : "Show all \(shown.count)")
                        .font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                        .frame(maxWidth: .infinity, minHeight: 50).background(HomeStyle.card, in: Capsule()).overlay(Capsule().strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                }.buttonStyle(.springPress).accessibilityIdentifier("search-show-all")
            }
            if loading && !shown.isEmpty { ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel("Searching online") }
            if !aiSearch && !loading && shown.isEmpty && failure == nil && completedScope == searchScope && !hasMore {
                Text("No \(kind == .all ? "titles" : kind.rawValue.lowercased()) match “\(normalized)”.").font(.app(size: 14)).foregroundStyle(.secondary)
            }
        }
    }
    /// One result: its poster, the name, "Anime · Series" (or why adding failed), and at the
    /// right what it is to your diary: + to add it to Planned, a filled tick while it's Planned (a tap
    /// takes it out), "Watched", or its other state (Watching, Paused, Dropped).
    private func resultRow(_ result: Result) -> some View {
        let addRoute = result.libraryID == nil ? result.route : nil
        let plannedID = result.libraryID.flatMap { id in store.title(id)?.status == "planned" ? id : nil }
        let failure = addRoute.flatMap { addFailures[Self.key($0)] }
        return HStack(spacing: 12) {
            PosterButton { source in
                if let id = result.libraryID { chooseLibrary(id, source: source) } else if let route = result.route { chooseCatalog(route, source: source) }
            } label: {
                HStack(spacing: 12) {
                    Artwork(path: result.poster, title: result.name, initialsOnly: false)
                        .frame(width: posterSize.row, height: posterSize.rowHeight).clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 3) {
                        Text.shelfTitle(result.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                            .lineLimit(1).fixedSize(horizontal: false, vertical: true)
                        Text(failure ?? result.detail).font(.app(size: 13)).foregroundStyle(failure == nil ? HomeStyle.secondary : Color.orange)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        if plannedID == nil, let id = result.libraryID { stateLabel(store.title(id)?.status) }
                        if let alias = result.alias { Text("Also known as " + alias).font(.app(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityIdentifier(result.libraryID.map { "search-library-" + $0 } ?? "search-" + (result.route.map(Self.key) ?? result.id))
            if let route = addRoute { addButton(route, title: result.name) }
            else if let id = plannedID { plannedButton(id, title: result.name) }
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// A round button at the row's end: the symbol in a tinted circle, a spinner while it works.
    private func roundControl(_ symbol: String, busy: Bool, ink: Color, fill: Color) -> some View {
        Image(systemName: symbol).font(.app(size: 15, weight: .bold)).foregroundStyle(ink)
            .opacity(busy ? 0 : 1)
            .overlay { if busy { ProgressView().controlSize(.small).tint(ink) } }
            .frame(width: addControlHeight * 0.78, height: addControlHeight * 0.78)
            .background(fill, in: Circle())
            .frame(width: addControlHeight, height: addControlHeight).contentShape(Circle())
    }

    /// + adds the title to Planned; after a failure, an orange retry (the reason is in the row).
    private func addButton(_ route: CatalogRoute, title: String) -> some View {
        let key = Self.key(route)
        let busy = adding.contains(key)
        let retry = addFailures[key] != nil
        return Button { Task { await add(route) } } label: {
            roundControl(retry ? "arrow.clockwise" : "plus", busy: busy,
                         ink: retry ? .orange : HomeStyle.chipText, fill: retry ? Color.orange.opacity(0.16) : HomeStyle.chip)
        }.buttonStyle(.springPress).disabled(busy || !store.canMutate)
            .accessibilityLabel((retry ? "Retry adding " : "Add ") + title)
            .accessibilityIdentifier("search-add-" + key)
    }
    /// A filled tick while it's Planned: tapping it asks, then takes the title back out of Planned
    /// (into Trash).
    private func plannedButton(_ id: String, title: String) -> some View {
        let busy = adding.contains(id)
        return Button { if confirmDeletions { removingPlanned = id } else { Task { await removePlanned(id) } } } label: {
            roundControl("checkmark", busy: busy, ink: .white, fill: HomeStyle.chipText)
        }.buttonStyle(.springPress).disabled(busy || !store.canMutate)
            .confirmationDialog("Remove \(title) from Planned?", isPresented: Binding(get: { removingPlanned == id }, set: { if !$0 { removingPlanned = nil } }),
                                titleVisibility: .visible) {
                Button("Remove from Planned", role: .destructive) { Task { await removePlanned(id) } }
            } message: { Text("It moves to Trash.") }
            .accessibilityLabel("Planned. Remove " + title + " from Planned")
            .accessibilityIdentifier("search-planned-" + id)
    }
    /// A title already in the diary, not Planned: "Watched" in green, any other state in grey.
    private func stateLabel(_ status: String?) -> some View {
        let watched = status == "completed"
        let name = switch status ?? "" {
        case "completed": "Watched"
        case "watching": "Watching"
        case "paused", "on_hold": "Paused"
        case "dropped": "Dropped"
        default: "In library"
        }
        let green = Color(themed: "#7fe0b5")
        return Text(name).font(.app(size: 12, weight: .semibold)).foregroundStyle(watched ? green : HomeStyle.secondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(watched ? green.opacity(0.16) : Color(uiColor: .tertiarySystemFill), in: Capsule())
            .fixedSize()
    }
    private func removePlanned(_ id: String) async {
        guard let title = store.title(id), title.status == "planned", adding.insert(id).inserted else { return }
        defer { adding.remove(id) }
        if await store.trash(title) { Haptics.play(.light) }
    }
    /// + Add: the title joins your library as Planned (its full details are read first).
    private func add(_ route: CatalogRoute) async {
        rememberQuery()
        let key = Self.key(route)
        guard adding.insert(key).inserted else { return }
        defer { adding.remove(key) }
        addFailures[key] = nil
        do {
            let browse = try await store.browse(route)
            if await store.importTitle(browse.details, category: browse.details.suggestedCategory) == nil {
                addFailures[key] = store.error ?? "This title couldn’t be added."
            }
        } catch {
            addFailures[key] = FriendlyError.message(error)
        }
    }

    private func onlineRow(_ item: CatalogItem) -> some View {
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            resultPoster(Artwork(path: item.artwork, title: item.name, initialsOnly: false))
            resultCaption(item.name, detail: [item.year.map(String.init), item.mediaType == .tv ? "Show" : "Movie"].compactMap { $0 }.joined(separator: " · "))
            if !grid { Spacer(minLength: 0); DiaryIcon(name: "arrow-up-right", size: 18).foregroundStyle(.tint) }
        }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).foregroundStyle(.primary)
    }
    /// A true 2:3 poster in both layouts: the column's width in the grid (not a fixed height,
    /// which squashed posters to squares), 72 by 108 in the list.
    @ViewBuilder private func resultPoster(_ artwork: Artwork) -> some View {
        if grid { artwork.posterAspect().clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner))) }
        else { artwork.frame(width: 72, height: 108).clipShape(RoundedRectangle(cornerRadius: 8)) }
    }
    /// Grid captions keep two lines of room, so a row of posters stays level whatever the names.
    private func resultCaption(_ name: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: grid ? 2 : 4) {
            Text.shelfTitle(name).font(.app(size: grid ? 14 : 15, weight: .semibold))
            Text(detail).font(.app(size: grid ? 12 : 13)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
    private var normalized: String { DiarySearchTools.normalize(query) }
    private var searchScope: SearchScope { SearchScope(query: normalized, session: store.sessionRevision) }
    private var ready: Bool { DiarySearchTools.ready(normalized) }
    private var isIMDbLookup: Bool { normalized.range(of: #"^tt[0-9]{7,10}$"#, options: .regularExpression) != nil }
    private var hasMore: Bool { activeScope == searchScope && completedScope == searchScope && page < min(500, totalPages) }
    private func includesCategory(_ category: String) -> Bool {
        kind.includes(category == "movie" || category == "anime-movie" ? .movie : .tv, anime: category.hasPrefix("anime"))
    }
    /// Once per query and diary change: read five times a draw (the count, the grid, More, the
    /// categories), each read went through every title in the library again as you typed.
    private var localMatches: [SearchLibraryTitle] {
        let query = normalized
        let found = store.memoized("search.local:" + query) { DiarySearchTools.matches(store.workspace, query: query) }
        return DiarySearchTools.merging(found, activeScope == searchScope ? identified : [])
    }
    private var visibleOnline: [CatalogItem] { activeScope == searchScope ? results : [] }
    /// The universal search starts with a few of each; "More" expands in place.
    private var libraryShown: Int { universal && !libraryExpanded ? 4 : libraryLimit }
    private var onlineShown: Int { universal && !onlineExpanded ? 4 : 100 }
    private var recent: [String] { recentJSON.data(using: .utf8).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [] }
    private func forget(_ value: String) {
        let values = recent.filter { $0 != value }
        if let data = try? JSONEncoder().encode(values), let json = String(data: data, encoding: .utf8) { recentJSON = json }
    }
    private func rememberQuery() {
        guard universal, ready else { return }
        let value = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        let values = [value] + recent.filter { $0.localizedCaseInsensitiveCompare(value) != .orderedSame }
        if let data = try? JSONEncoder().encode(Array(values.prefix(6))), let json = String(data: data, encoding: .utf8) { recentJSON = json }
    }
    private func searchRow(_ title: SearchLibraryTitle) -> some View {
        let layout = grid ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            resultPoster(Artwork(path: title.artwork, title: title.name))
            resultCaption(title.name, detail: [title.year.map(String.init), title.category == "anime-movie" ? "Anime movie" : title.category.capitalized].compactMap { $0 }.joined(separator: " · "))
            if !grid { Spacer(minLength: 0); DiaryIcon(name: "arrow-up-right", size: 18).foregroundStyle(.tint) }
        }.padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).foregroundStyle(.primary)
    }
    private func chooseLibrary(_ id: String, source: Namespace.ID) {
        // Not kept as a recent search: the title shows in Recently viewed (once, not twice).
        dismissKeyboard += 1
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Task {
            if store.title(id) == nil { await store.refresh() }
            guard store.title(id) != nil else { failure = "This title is no longer available. Refresh your library and try again."; return }
            if let onLibraryChoose { onLibraryChoose(id) }
            else { router.openFromPoster(id, source: source) }
        }
    }
    private func chooseCatalog(_ route: CatalogRoute, source: Namespace.ID) {
        // Not kept as a recent search: the title shows in Recently viewed (once, not twice).
        dismissKeyboard += 1
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if let onCatalogChoose { onCatalogChoose(route) }
        else { router.openFromPoster(route, source: source) }
    }
    private func requestPage(_ number: Int) { pageTask?.cancel(); pageTask = Task { await search(number: number) } }
    private func search(number: Int, reset: Bool = false) async {
        let scope = searchScope
        let request = UUID(); generation = request
        if reset {
            pageTask?.cancel()
            mixedPeople = nil
            activeScope = scope; completedScope = nil; results = []; identified = []
            page = 1; totalPages = 0; libraryLimit = 20; libraryExpanded = false; onlineExpanded = false
        }
        failure = nil
        failedPage = nil
        guard ready else { loading = false; return }
        let value = normalized; loading = true
        defer { if generation == request { loading = false } }
        do {
            if reset { try await Task.sleep(for: .milliseconds(300)) }
            let response = try await store.searchDiary(value, page: number) { people in
                if !Task.isCancelled, request == generation, scope == searchScope { mixedPeople = people }
            }
            guard !Task.isCancelled, request == generation, scope == searchScope else { return }
            if !response.onlineError.isEmpty { throw APIError.message(response.onlineError) }
            guard response.page == number else { throw APIError.message("Search returned an unexpected page. Please retry.") }
            completedScope = scope
            identified = DiarySearchTools.merging(identified, response.library)
            results = universal && number > 1 ? CatalogTools.merging(results, response.online) : response.online
            page = response.page; totalPages = response.totalPages
        } catch is CancellationError { }
        catch {
            if !Task.isCancelled, request == generation, scope == searchScope {
                failure = FriendlyError.message(error); failedPage = number
            }
        }
    }
}

struct CatalogDetailView: View {
    let route: CatalogRoute
    var onImported: ((String) -> Void)? = nil
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @State private var details: CatalogBrowse?
    @State private var failure: String?
    @State private var loading = false
    /// The cover's trailer is showing (the cover under it is drawn blurred).
    @State private var trailerShowing = false
    @State private var showOverview = false
    @State private var showInformation = false
    @State private var showAddToList = false
    @State private var showCineMind = false
    @State private var showFiles = false
    @State private var headerState = CompactHeaderState()
    /// The sections under the first screen: built just after the page arrives (or as soon as you
    /// scroll), so its answer landing mid-slide doesn't hold the opening animation.
    @State private var showsRest = false
    @State private var resolvedScores: [MDBListSyncEngine.SourceScore]?
    private var criticScores: [MDBListSyncEngine.SourceScore] { resolvedScores ?? [] }
    /// Tags, companies, status and network from TMDB, as on a saved title's page.
    @State private var extras: TitleExtras?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                catalogContent(geometry, proxy: proxy)
            }
        }
    }

    private func catalogContent(_ geometry: GeometryProxy, proxy: ScrollViewProxy) -> some View {
        ScrollView {
            // The same page as a saved title (owner's Show page design), minus your own progress.
            VStack(alignment: .leading, spacing: Gap.section) {
                if let details {
                    let anime = details.details.suggestedCategory.hasPrefix("anime")
                    let animated = anime || details.details.genres.contains("Animation") || extras?.genres.contains(where: { $0.id == 16 }) == true
                    VStack(alignment: .leading, spacing: 22) {
                        TitleHero(name: details.details.name, poster: CatalogTools.image(details.details.posterPath), backdrop: CatalogTools.image(details.details.backdropPath, size: "w780"), genres: details.details.genres, year: details.details.year, category: details.details.suggestedCategory == "anime-movie" ? "Anime movie" : details.details.suggestedCategory.capitalized, runtime: details.details.runtimeMinutes, series: route.kind == .tv, summary: details.details.overview, expanded: $showOverview, extras: extras, ratingsBelow: true, coverStrip: TitleCover.strip(width: geometry.size.width, safeTop: geometry.safeAreaInsets.top), tmdbID: route.id, onNameScrolled: { headerState.update($0) }, onGuide: {
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                                proxy.scrollTo("parental-guide", anchor: .center)
                            }
                        }) {
                            RatingBoxes(scores: criticScores, tmdbFallback: details.details.communityScore,
                                        representedSource: savedTitle == nil && details.libraryTitle?.trashed != true
                                            ? communitySource(details.details) : nil,
                                        loading: resolvedScores == nil && CriticScores.canLoad(store))
                        }
                        // On your Jellyfin: play it here, as from a Library title's page (hidden otherwise).
                        JellyPlayButton(route: route, titleID: details.libraryTitle?.id)
                        if details.libraryTitle?.trashed == true, let trashed = store.phoneTrashed(route) {
                            // In the phone's Trash (opened from Trash, say): restored here, with its rating.
                            Button { Task { if await store.restore(trashed) { await store.waitForTitle(trashed.id); await load() } } } label: {
                                primaryLabel(store.busy ? "Restoring…" : "Restore", icon: "arrow.uturn.backward")
                            }.buttonStyle(.springPress).disabled(store.busy || store.writesBlocked).accessibilityIdentifier("catalog-restore")
                        } else if details.libraryTitle?.trashed == true {
                            NavigationLink(value: AppDestination.trash) { primaryLabel("Restore from Trash", icon: "arrow.uturn.backward") }.buttonStyle(.springPress)
                        } else if let saved = savedTitle {
                            Button { accepted(saved.id) } label: { primaryLabel("Open in Library", icon: "books.vertical") }.buttonStyle(.springPress)
                        } else {
                            HStack(spacing: 10) {
                                RatingCircles(mine: nil, community: communityAverage(details.details), onRate: {}, onCommunity: { showInformation = true }, showsMine: false)
                                Button { Task { if let id = await store.importTitle(details.details, category: details.details.suggestedCategory) { Haptics.play(.success); await store.waitForTitle(id); accepted(id) } } } label: {
                                    primaryLabel(store.busy ? "Adding…" : "Add to Planned", icon: "plus")
                                }.buttonStyle(.springPress).disabled(store.busy || !store.canMutate).accessibilityIdentifier("catalog-add")
                            }
                        }
                    }
                    if let extras, !extras.keywords.isEmpty { TitleTagsSection(keywords: extras.keywords, kind: route.kind) }
                    if route.kind == .tv { CatalogSeasonPreview(route: route, details: details.details, imdbID: details.details.imdbId ?? extras?.imdbId, store: store) }
                    if showsRest {
                        CastAndRelated(route: route, sourceTitle: details.details.name, awardsIMDbID: details.details.imdbId ?? extras?.imdbId,
                                       characters: animated ? (details.details.year, route.kind == .movie) : nil,
                                       originalLanguage: extras?.originalLanguage,
                                       relatedAnime: anime ? (details.details.year, route.kind == .movie) : nil,
                                       seeAll: .cast(route, title: details.details.name, anime: animated, year: details.details.year, originalLanguage: extras?.originalLanguage))
                        if let extras { CompaniesSection(route: route, title: details.details.name, extras: extras, animated: animated) }
                        InListsSection(route: route, title: details.details.name)
                        RelatedCollectionsSection(route: route, title: details.details.name, anime: anime, genres: details.details.genres)
                        ParentalGuideSection(extras: extras, imdbID: details.details.imdbId).id("parental-guide")
                    }
                } else if loading {
                    // Shaped as the page that's coming (a grey block, then the cover, poster and
                    // ratings all appeared at once).
                    DiaryLoadingPlaceholder(label: "Loading title", layout: .titlePage(coverStrip: TitleCover.strip(width: geometry.size.width, safeTop: geometry.safeAreaInsets.top)))
                }
                if let failure { RetryNotice(message: failure) { Task { await load() } } }
            }.padding(.horizontal, 16).padding(.bottom, 32)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: extras == nil)
                .background(alignment: .top) {
                    if let details { TitleArtworkBackdrop(path: CatalogTools.image(details.details.backdropPath, size: "w780"), name: details.details.name, topExtension: geometry.safeAreaInsets.top, softened: trailerShowing) }
                }
                .onPreferenceChange(TitleTrailerShowing.self) { showing in trailerShowing = showing }
        }.scrollClipDisabled().diaryScreenBackground(path: details.flatMap { CatalogTools.image($0.details.backdropPath, size: "w780") }, name: details?.details.name ?? "").navigationTitle("").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            .overlay(alignment: .top) { CompactHeaderBackdrop(state: headerState, topInset: geometry.safeAreaInsets.top) }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let details { CompactTitleNavigation(name: details.details.name, poster: CatalogTools.image(details.details.posterPath), state: headerState, pageWidth: geometry.size.width) }
                }
                // The same ••• button as a saved title (owner's design), replacing ⓘ.
                ToolbarItem(placement: .topBarTrailing) {
                    let saved = savedTitle
                    Menu {
                        Button("Community", systemImage: "info.circle") { showInformation = true }.accessibilityIdentifier("catalog-information")
                        Button("Ask CineMind", systemImage: "sparkle") { showCineMind = true }.disabled(details == nil).accessibilityIdentifier("catalog-cinemind")
                        // Community, File locations and Share only read; the library edits need write access.
                        let canEdit = store.canMutate && !store.busy && !applyingEdit && details?.libraryTitle?.trashed != true
                        Button("Favourite", systemImage: saved?.favorite == true ? "heart.fill" : "heart") {
                            if saved == nil && importedID == nil { plannedAction = .favourite }
                            else { Task { await libraryAction(["favorite": saved?.favorite != true]) } }
                        }.disabled(!canEdit).accessibilityIdentifier("catalog-favorite")
                        Button(saved?.queued == true ? "Remove from Queue" : "Add to Queue", systemImage: saved?.queued == true ? "text.badge.minus" : "play.rectangle") {
                            if saved == nil && importedID == nil { plannedAction = .queue }
                            else { Task { await libraryAction(["queued": saved?.queued != true]) } }
                        }.disabled(!canEdit).accessibilityIdentifier("catalog-queue")
                        Button("Add to list", systemImage: "text.badge.plus") { showAddToList = true }.accessibilityIdentifier("catalog-add-to-list")
                        Button("File locations", systemImage: "folder") { showFiles = true }.accessibilityIdentifier("catalog-files")
                        TitleShareItem(name: details?.details.name ?? "Title", kind: route.kind, id: route.id)
                    } label: { TitleMoreButtonLabel() }
                        .disabled(details == nil)
                        .accessibilityLabel("More options for " + (details?.details.name ?? "this title")).accessibilityIdentifier("catalog-more")
                }
            }
            // Native: the whole page, header and toolbar included, is the dark artwork page (sheets aren't).
            .nativeArtworkPage()
            .alert("Add to Planned?", isPresented: Binding(get: { plannedAction != nil }, set: { if !$0 { plannedAction = nil } }), presenting: plannedAction) { action in
                Button(action.label) { Task { await libraryAction([action.key: true]) } }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(isPresented: $showFiles) {
                TitleFileSheet(presented: $showFiles) {
                    JellyfinLocationStatus(tmdb: route.id, movie: route.kind == .movie)
                }
            }
            .cineMind(isPresented: $showCineMind, title: savedTitle ?? details.map { TraktDiary.catalogTitle($0.details) })
            .sheet(isPresented: $showAddToList) {
                if let details { AddToListSheet(item: CatalogItem(id: route.id, mediaType: route.kind, name: details.details.name, year: details.details.year, posterPath: details.details.posterPath)) }
            }
            .sheet(isPresented: $showInformation) {
                CommunityInformationSheet(name: details?.details.name ?? "Title", artwork: details.flatMap { CatalogTools.image($0.details.backdropPath, size: "w780") ?? CatalogTools.image($0.details.posterPath) }, identity: CommunityIdentity(kind: route.kind, id: route.id))
            }
            .onScrollPhaseChange { _, phase in if phase != .idle, details != nil, !showsRest { showsRest = true } }
            .task(id: details == nil) {
                guard details != nil, !showsRest else { return }
                try? await Task.sleep(for: .milliseconds(420))
                if !Task.isCancelled { showsRest = true }
            }
            .task(id: route) { await load() }
            .task(id: route) { extras = try? await TitleExtrasCache.load(store: store, route: route) }
            .task(id: route) {
                // MDBList's ratings, when it's connected; otherwise TMDB's score stands alone.
                resolvedScores = nil
                let scores = await CriticScores.load(store: store, tmdbId: route.id, isSeries: route.kind == .tv)
                guard !Task.isCancelled else { return }
                resolvedScores = scores
            }
    }
    private func accepted(_ id: String) { if let onImported { onImported(id) } else { router.replaceTitle(id, tab: router.selectedTab) } }
    /// This title in your library, when it's there.
    @State private var importedID: String?
    private enum PlannedAction: String, Identifiable {
        case favourite, queue
        var id: String { rawValue }
        var key: String { self == .favourite ? "favorite" : "queued" }
        var label: String { self == .favourite ? "Add & favourite" : "Add & queue" }
    }
    @State private var plannedAction: PlannedAction?
    @State private var applyingEdit = false
    private var savedTitle: MediaTitle? { (importedID ?? details?.libraryTitle?.id).flatMap { store.title($0) } }
    /// Favourite and Queue belong to library titles: a title not there yet is added (as Planned)
    /// first, then changed, and its saved page opens.
    private func libraryAction(_ values: [String: Any]) async {
        guard let details, !applyingEdit else { return }
        applyingEdit = true
        defer { applyingEdit = false }
        if importedID == nil, let saved = savedTitle {
            if await store.patch(saved, values: values) { Haptics.play(.success) }
            return
        }
        if importedID == nil {
            importedID = await store.importTitle(details.details, category: details.details.suggestedCategory)
        }
        guard let id = importedID else { return }
        await store.waitForTitle(id)
        guard let title = store.title(id) else {
            store.error = "Title added. Wait for your library to refresh, then retry the edit."
            return
        }
        guard await store.patch(title, values: values) else {
            if store.error == nil { store.error = "Title added, but the edit couldn’t be saved. Try again." }
            return
        }
        Haptics.play(.success)
        accepted(id)
    }
    /// Trakt's average when MDBList has it, otherwise TMDB's (as on a saved title's page).
    private func communitySource(_ details: CatalogDetails) -> String? {
        guard communityAverage(details) != nil else { return nil }
        let trakt = criticScores.first { RatingsStrip<EmptyView>.canonical($0.source) == "trakt" }
        return (trakt?.value ?? trakt?.score ?? 0) > 0 ? "trakt" : "tmdb"
    }
    private func communityAverage(_ details: CatalogDetails) -> Double? {
        if let trakt = criticScores.first(where: { RatingsStrip<EmptyView>.canonical($0.source) == "trakt" }), let value = trakt.value ?? trakt.score, value > 0 {
            return value > 10 ? value / 10 : value
        }
        return details.communityScore.flatMap { $0 > 0 ? $0 : nil }
    }
    /// The page's main action, in the same colours as a saved title's "Watching" pill (#cdbbff on #2a2440).
    private func primaryLabel(_ text: String, icon: String) -> some View {
        HStack(spacing: 8) { Image(systemName: icon).font(.app(size: 14, weight: .bold)); Text(text).font(.app(size: 15, weight: .bold)) }
            .foregroundStyle(HomeStyle.chipText).frame(maxWidth: .infinity).frame(height: 48)
            .background(HomeStyle.chip, in: Capsule())
            .contentShape(Capsule())
    }
    private func load() async {
        guard details == nil else { return }
        loading = true; failure = nil; defer { loading = false }
        do {
            let response = try await store.browse(route); try Task.checkCancellation()
            if let saved = response.libraryTitle, !saved.trashed {
                if store.title(saved.id) == nil { await store.refresh() }
                try Task.checkCancellation()
                if store.title(saved.id) != nil { accepted(saved.id); return }
            }
            details = response
            if !store.isPreview {
                RecentlyViewed.record(RecentlyViewedTitle(name: response.details.name, poster: CatalogTools.image(response.details.posterPath),
                                                          libraryID: nil, movie: route.kind == .movie, tmdb: route.id))
            }
        } catch is CancellationError { }
        catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

private struct CatalogSeasonPreview: View {
    @Environment(DiaryStore.self) private var diary
    let route: CatalogRoute
    let imdbID: String?
    let details: CatalogDetails
    @Environment(AppRouter.self) private var router
    @AppStorage("hideSpoilers") private var hideSpoilers = true
    @State private var controller: CatalogEpisodeController
    @State private var selected: Int
    @State private var showAll = false
    @AppStorage("episodesGrid") private var episodesGrid = false
    @State private var revealed = Set<Int>()
    /// The episode whose details sheet is open (the same sheet as a saved title's episodes).
    @State private var selectedEpisode: Int?
    @State private var swipeForward = true
    @State private var sheetEpisode: Int?
    init(route: CatalogRoute, details: CatalogDetails, imdbID: String?, store: DiaryStore) {
        self.route = route; self.details = details; self.imdbID = imdbID
        _selected = State(initialValue: details.seasons?.first(where: { $0.number > 0 })?.number ?? details.seasons?.first?.number ?? 1)
        _controller = State(initialValue: CatalogEpisodeController { season, reveal in try await store.catalogEpisodes(route, season: season, reveal: reveal) })
    }
    @State private var airedOnly = false
    private func aired(_ episode: CatalogEpisode) -> Bool { episode.airedOn.map { SeasonAdjustment.validDay($0) && $0 <= EpisodeToday.day(diary.now) } == true }
    /// As on the title page: three rows (a sideways row of nine cards in grid), all of them on "Show all".
    private var shown: [CatalogEpisode] {
        let pool = airedOnly ? items.filter(aired) : items
        return Array(pool.prefix(episodesGrid ? 9 : 3))
    }
    private var items: [CatalogEpisode] { controller.items(for: selected) }
    private func retry() { Task { await controller.retry(selected) } }
    private func hidden(_ episode: CatalogEpisode) -> Bool { hideSpoilers && !revealed.contains(episode.number) }
    private func state(_ episode: CatalogEpisode) -> EpisodeRowState { aired(episode) ? .notWatched : .notAired }
    private func artwork(_ episode: CatalogEpisode) -> String? { CatalogTools.image(episode.stillPath) ?? CatalogTools.image(details.backdropPath, size: "w780") }
    private func name(_ episode: CatalogEpisode) -> String { hidden(episode) ? "A story for later" : episode.name.isEmpty ? "Episode \(episode.number)" : episode.name }
    var body: some View {
        VStack(alignment: .leading, spacing: Gap.section) {
            // Seasons, as on a diary show's page; a tile picks the season shown below.
            SeasonCardsSection(preview: details, selected: $selected)
            VStack(alignment: .leading, spacing: 12) {
                // The title page's arrangement: the heading and count, the season and layout, then the filters.
                HStack(spacing: 10) {
                    Text("Episodes").shelfHeading()
                    if !items.isEmpty { CountPill(count: items.count) }
                    Spacer(minLength: 0)
                }
                HStack {
                    Menu {
                        Picker("Season", selection: $selected) {
                            ForEach(details.seasons ?? [], id: \.number) { season in Text(season.number == 0 ? "Specials" : "Season \(season.number)").tag(season.number) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(selected == 0 ? "Specials" : "Season \(selected)").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                            if (details.seasons ?? []).count > 1 { DiaryIcon(name: "chevron-down", size: 13).foregroundStyle(HomeStyle.secondary) }
                        }.padding(.horizontal, 18).frame(height: 44)
                            .pillSurface(border: HomeStyle.dateChipBorder)
                    }.disabled((details.seasons ?? []).count < 2).accessibilityLabel("Season").accessibilityValue(selected == 0 ? "Specials" : "Season \(selected)").accessibilityIdentifier("catalog-season")
                    Spacer(minLength: 0)
                    layoutSwitch
                }
                if !items.isEmpty {
                    let airedCount = items.filter(aired).count
                    NativeSegmentedControl(segments: [
                        NativeSegment(value: false, title: "All \(items.count)", id: "catalog-filter-all"),
                        NativeSegment(value: true, title: "Aired \(airedCount)", id: "catalog-filter-aired", dimmed: airedCount == 0)
                    ], selection: $airedOnly)
                }
                if let error = controller.error(for: selected) { RetryNotice(message: error, retry: retry) }
                switch controller.phase(for: selected) {
                case .loading: DiaryLoadingPlaceholder(label: "Loading season", layout: .list(rows: 3))
                case .empty: EpisodeListNote("No episodes yet")
                case .loaded: if shown.isEmpty { EpisodeListNote("None aired yet") }
                case .failed: EmptyView()
                }
                if shown.isEmpty {
                    EmptyView()
                } else if episodesGrid {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(shown) { episode in
                                EpisodeGridCard(number: episode.number, name: name(episode), artwork: artwork(episode), hidden: hidden(episode),
                                                state: state(episode), airedOn: episode.airedOn, runtime: episode.runtimeMinutes,
                                                score: episode.communityScore, onOpen: { open(episode) }, onToggle: {}, showsTick: false)
                                    .accessibilityIdentifier("catalog-episode-\(episode.number)")
                            }
                        }
                    }.scrollIndicators(.hidden).scrollClipDisabled()
                        // A new season or filter starts at its first card, not the old row's offset.
                        .id("\(selected)-\(airedOnly)")
                        .transition(.identity)
                } else {
                    VStack(spacing: 9) {
                        ForEach(shown) { episode in
                            EpisodeCardRow(number: episode.number, name: name(episode), artwork: artwork(episode), hidden: hidden(episode),
                                           state: state(episode), runtime: episode.runtimeMinutes, score: episode.communityScore, canToggle: false,
                                           onOpen: { open(episode) }, onToggle: {}, showsTick: false)
                                .accessibilityIdentifier("catalog-episode-\(episode.number)")
                        }
                    }.transition(.identity)
                }
                if !items.isEmpty {
                    // As on the title page: the season's own Episodes page.
                    Button { router.push(ShowPageRoute.catalogEpisodes(route, season: selected), tab: router.selectedTab) } label: {
                        HStack(spacing: 6) { Text("Show all \(items.count) episodes"); DiaryIcon(name: "chevron-right", size: 14) }
                            .font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                            .frame(maxWidth: .infinity).frame(height: 48)
                            .pillSurface(border: HomeStyle.shortcutBorder)
                    }.buttonStyle(.springPress).accessibilityIdentifier("catalog-all-episodes")
                }
            }
            if route.kind == .tv {
                SeriesRatingCard(show: route.id, imdbID: imdbID).id(route.id)
            }
        }.task(id: selected) { await controller.load(selected, reveal: !hideSpoilers || !revealed.isEmpty) }
            .onChange(of: selected) { _, _ in showAll = false; revealed = []; selectedEpisode = nil }
            .sheet(isPresented: Binding(get: { selectedEpisode != nil }, set: { if !$0 { selectedEpisode = nil } })) {
                // The title page's episode sheet; the last episode stays while it slides away.
                if let number = selectedEpisode ?? sheetEpisode { episodeSheet(number) }
            }
            .onChange(of: selectedEpisode) { _, number in if let number { sheetEpisode = number } }
            .onChange(of: hideSpoilers) { _, hidden in if !hidden { Task { await controller.load(selected, reveal: true) } } }
    }
    /// As on the title page: a spoiler-hidden episode is revealed by the first tap, then opens.
    private func open(_ episode: CatalogEpisode) {
        if hidden(episode) {
            revealed.insert(episode.number)
            Task { await controller.load(selected, reveal: true) }
        } else { selectedEpisode = episode.number }
    }
    private var layoutSwitch: some View {
        StudioLayoutSwitch(grid: $episodesGrid, identifier: "catalog-episodes-layout", shelfIcon: true)
    }

    // MARK: The title page's episode sheet

    private var sheetTitle: MediaTitle? { PreviewDiaryModels.title(route, details: details) }
    private var sheetEpisodes: [Episode] { PreviewDiaryModels.episodes(items, route: route, season: selected, artwork: artwork) }
    @ViewBuilder private func episodeSheet(_ number: Int) -> some View {
        if let title = sheetTitle, let source = items.first(where: { $0.number == number }),
           let episode = sheetEpisodes.first(where: { $0.number == number }) {
            EpisodeInfoSheet(title: title, season: selected, episodes: sheetEpisodes, episode: episode,
                             page: { item in
                                 let source = items.first { $0.number == item.number } ?? source
                                 return .init(name: source.name.isEmpty ? "Episode \(item.number)" : source.name,
                                              summary: source.overview.isEmpty ? EpisodeInfoSheet.noSummary : source.overview,
                                              artwork: artwork(source), hidden: false, runtime: source.runtimeMinutes, tmdbScore: source.communityScore,
                                              traktScore: TraktTitleReads.cachedRatings(show: route.id, season: selected)[item.number], watched: false,
                                              loading: !controller.revealed && controller.loading,
                                              error: controller.revealed ? nil : controller.error, retry: retry)
                             },
                             onToggleWatched: { _ in }, onNeighbour: { showNeighbour(of: number, forward: $0) },
                             onNote: {}, onClose: { selectedEpisode = nil }, inDiary: false)
                .presentationDetents([.large]).presentationDragIndicator(.visible)
        } else {
            EpisodeSheetStatus(phase: controller.phase(for: selected), retry: retry) { selectedEpisode = nil }
        }
    }
    /// The next or previous episode in the open sheet (a deliberate choice, so a hidden one is revealed).
    private func showNeighbour(of number: Int, forward: Bool) {
        guard let index = items.firstIndex(where: { $0.number == number }), items.indices.contains(index + (forward ? 1 : -1)) else { return }
        let next = items[index + (forward ? 1 : -1)]
        revealed.insert(next.number)
        swipeForward = forward
        Task { await controller.load(selected, reveal: true) }
        // The sheet has already slid to it; animating this too re-animated the whole page behind.
        selectedEpisode = next.number
    }
}

/// A row of 111-wide tiles (a photo or poster, a name and a line) in grey, while it loads: the cast and
/// More like this rows' own sizes, so they land where it was.
struct TilesPlaceholder: View {
    let height: CGFloat
    let label: String
    /// The tiles' width: the cast's 111, or the shelf card size for title rows.
    var width: CGFloat = 111
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<4, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 0) {
                    RoundedRectangle(cornerRadius: 18).fill(Color(uiColor: .tertiarySystemFill)).frame(width: width, height: height)
                    Text("A name here").font(.app(size: 14, weight: .semibold)).padding(.top, 11)
                    Text("A line").font(.app(size: 12)).padding(.top, 3)
                }.frame(width: width, alignment: .leading)
            }
        }
        .redacted(reason: .placeholder)
        // minWidth 0: four tiles are wider than the phone, and without it the frame took their width, so
        // the whole page grew wider than the screen (the summary and buttons ran off its edge) until the
        // real row came. Now it's the page's width, the tiles cut off at the edge.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped()
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
    }
}

struct CastAndRelated: View {
    @PosterSizing private var posterSize
    let route: CatalogRoute
    var sourceTitle: String? = nil
    var awardsIMDbID: String? = nil
    /// Anime show their characters (AniList) above the cast.
    var characters: (year: Int?, movie: Bool)? = nil
    var originalLanguage: String? = nil
    /// Anime show Related (AniList) above More like this.
    var relatedAnime: (year: Int?, movie: Bool)? = nil
    /// The show page's "See all" (its Cast and crew page).
    var seeAll: ShowPageRoute? = nil
    @Environment(AppRouter.self) private var router
    @Environment(DiaryStore.self) private var store
    @State private var awardHistoryRoute: CatalogRoute?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cast: [CastPerson] = []
    @State private var related: [CatalogItem] = []
    @State private var failure: String?
    /// The title whose cast, and whose More like this, have been read (with or without any).
    @State private var castRead: CatalogRoute?
    @State private var relatedRead: CatalogRoute?
    var body: some View {
        // Sections the app's one gap apart, 22 pt headings, 111 pt tiles 12 pt apart.
        VStack(alignment: .leading, spacing: Gap.section) {
            if let characters, let sourceTitle { AnimeCharactersRow(title: sourceTitle, year: characters.year, movie: characters.movie, tmdbID: route.id, originalLanguage: originalLanguage, seeAll: seeAll.map { _ in .cast(route, title: sourceTitle, anime: true, year: characters.year, originalLanguage: originalLanguage, voices: true) }) }
            if !cast.isEmpty {
              VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Cast").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary)
                    Spacer(minLength: 8)
                    if let seeAll { SeeAllLink(value: seeAll, destination: "cast", identifier: "title-cast-all") }
                }.frame(minHeight: 44)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(cast) { person in
                            NavigationLink(value: PersonRoute(id: person.id, sourceTitle: sourceTitle, sourceRole: person.character)) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Artwork(path: CatalogTools.image(person.profilePath, size: "w185"), title: person.name).frame(width: 111, height: 148).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                                        // Press and hold to peek at the photo; a tap still opens the person.
                                        .fullScreenArtwork(CatalogTools.image(person.profilePath, size: "w185"), title: person.name) {
                                            router.push(PersonRoute(id: person.id, sourceTitle: sourceTitle, sourceRole: person.character), tab: router.selectedTab)
                                        }
                                    Text(person.name.replacingOccurrences(of: "-", with: "\u{2011}"))
                                        .font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.85)
                                        .accessibilityLabel(person.name).padding(.top, 11)
                                    Text(person.character).font(.app(size: 12)).foregroundStyle(HomeStyle.secondary).lineLimit(2).padding(.top, 3)
                                }.frame(width: 111, alignment: .leading).multilineTextAlignment(.leading)
                            }.buttonStyle(.plain).accessibilityIdentifier("cast-person-" + String(person.id))
                        }
                    }
                }.scrollIndicators(.hidden).scrollClipDisabled()
              }
            } else if castRead != route {
                // While it loads: the row's shapes where it will land (it took no room, then pushed the page down).
                VStack(alignment: .leading, spacing: 8) {
                    Text("Cast").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary).frame(minHeight: 44)
                    TilesPlaceholder(height: 148, label: "Loading the cast")
                }
            }
            if awardHistoryRoute == route, let sourceTitle {
                TitleAwardsSection(route: route, title: sourceTitle, imdbID: awardsIMDbID)
            }
            // Anime: its sequels, side stories and the like (AniList), just above More like this.
            if let info = relatedAnime, let sourceTitle { AnimeRelatedRow(title: sourceTitle, year: info.year, movie: info.movie) }
            if !related.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("More like this").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary)
                        Spacer(minLength: 8)
                        SeeAllLink(value: ShowPageRoute.related(route, title: sourceTitle ?? ""), destination: "similar titles", identifier: "title-related-all")
                    }.frame(minHeight: 44)
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(related.prefix(12), id: \.key) { item in relatedLink(item) }
                        }
                    }.scrollIndicators(.hidden).scrollClipDisabled().accessibilityIdentifier("related-titles-shelf")
                }
            } else if relatedRead != route {
                VStack(alignment: .leading, spacing: 8) {
                    Text("More like this").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary).frame(minHeight: 44)
                    TilesPlaceholder(height: posterSize.shelfHeight, label: "Loading titles like this", width: posterSize.shelf)
                }
            }
            if let failure { RetryNotice(message: failure) { Task { await load() } } }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: cast.isEmpty)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: related.isEmpty)
        // A stand-in going (nothing to show after all) closes smoothly too.
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: castRead)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: relatedRead)
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: awardHistoryRoute)
        .task(id: route) { await load() }
        .task(id: "\(route.kind.rawValue):\(route.id):\(awardsIMDbID ?? "")") {
            guard sourceTitle != nil, awardHistoryRoute != route else { return }
            let history = TitleAwardHistory.shared
            let local = try? await history.titleRecords(route)
            guard !Task.isCancelled else { return }
            if local?.isEmpty == false {
                awardHistoryRoute = route
                if !store.isPreview { _ = try? await history.peopleRecords(route, imdbID: awardsIMDbID) }
            } else if !store.isPreview {
                let credits = try? await history.peopleRecords(route, imdbID: awardsIMDbID)
                if !Task.isCancelled, credits?.isEmpty == false { awardHistoryRoute = route }
            }
        }
    }
    @ViewBuilder private func relatedLink(_ item: CatalogItem) -> some View {
        if let saved = CatalogTools.libraryIdentity(item, in: store.workspace) {
            CardLink(value: saved) { relatedPoster(item) }.buttonStyle(.springPress)
        } else {
            CardLink(value: item.route) { relatedPoster(item) }.buttonStyle(.springPress)
        }
    }
    /// Design: a 111 x 167 poster, the name in 14 pt semibold and the year under it.
    private func relatedPoster(_ item: CatalogItem) -> some View {
        let score = PosterScores.score(for: item, store: store)
        return VStack(alignment: .leading, spacing: 0) {
            Artwork(path: item.artwork, title: item.name, initialsOnly: false, posterScore: score).frame(width: posterSize.shelf, height: posterSize.shelfHeight)
                .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                .wantsPosterScore(item, known: score, store: store)
            Text(item.name).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary).shelfNameLines().padding(.top, 10)
            Text(item.year.map(String.init) ?? "").font(.app(size: 12)).foregroundStyle(HomeStyle.secondary).padding(.top, 3)
        }.frame(width: posterSize.shelf, alignment: .leading).accessibilityElement(children: .combine)
    }
    private func load() async {
        failure = nil
        do { cast = try await store.cast(route).cast } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
        castRead = route
        // Never suggest the title you're looking at.
        do { related = try await store.related(route).items.filter { $0.route != route } } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
        relatedRead = route
    }
}

struct RetryNotice: View {
    let message: String
    let retry: () -> Void
    var body: some View { VStack(alignment: .leading, spacing: 10) { Text(message).font(.app(size: 15)).foregroundStyle(.secondary); Button("Retry", action: retry).buttonStyle(.glass) }.frame(maxWidth: .infinity, alignment: .leading).diaryPanel() }
}
