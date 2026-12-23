import SwiftUI
import TwilDiaryCore

/// Library (approved design): header with Search, category pills, status chips
/// with live counts, a sort row with the filter sheet and a Grid → List → Shelves toggle,
/// then posters, rows or genre shelves. Select mode swaps the header for Cancel · N selected · All
/// and shows a glass action bar.
struct LibraryView: View {
    @PosterSizing private var posterSize
    enum Layout: String { case grid, list, shelves }
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(AppRouter.self) private var router
    @AppStorage("publicRatingSource") private var ratingSource = PublicRatingSource.tmdb
    @SceneStorage("library.category") private var categoryRaw = LibraryCategory.all.rawValue
    @SceneStorage("library.status") private var status = "all"
    @SceneStorage("library.genres") private var genresRaw = ""
    @SceneStorage("library.tag") private var tag = ""
    @SceneStorage("library.drive") private var drive = ""
    @SceneStorage("library.favorites") private var favoritesOnly = false
    /// "Your rating": only titles you rated at least this (0: any).
    @SceneStorage("library.minScore") private var minScore = 0
    @State private var namingShelf = false
    @State private var shelfName = ""
    @State private var showFilters = false
    @State private var showAllGenres = false
    /// The overview's "See all" shows the whole grid until the filters change.
    @State private var expandedAll = false
    /// The status chips scroll sideways, so a drag that starts on them never changes the category.
    @State private var chipRow = CGRect.null
    /// The visible height of the scroll view, so a short category still fills it and takes the swipe.
    @State private var viewport: CGFloat = 0
    @AppStorage("confirmDeletions") private var confirmDeletions = true
    @AppStorage("library.list") private var list = false
    @AppStorage("library.genreRows") private var genreRows = false
    @AppStorage("library.sort") private var sort = LibraryQuery.Sort.added
    @State private var initializedStorage = false
    private var category: LibraryCategory {
        get { LibraryCategory(rawValue: categoryRaw) ?? .all }
        nonmutating set { categoryRaw = newValue.rawValue }
    }
    private var genres: Set<String> {
        get { Set(genresRaw.split(separator: "\n").map(String.init)) }
        nonmutating set { genresRaw = newValue.sorted().joined(separator: "\n") }
    }
    private var layout: Layout { genreRows ? .shelves : list ? .list : .grid }
    @State private var appliedShortcutRevision = 0
    @State private var visibleLimit = 48
    @State private var selecting = false
    @State private var selected = Set<String>()
    @State private var review: CollectionReview?
    @State private var addingToList: ListTarget?
    private struct ListTarget: Identifiable { let item: CatalogItem; var id: String { item.key } }
    @State private var jellyfin = JellyfinShelf.shared
    var body: some View {
        VStack(spacing: 0) {
            if selecting { selectionHeader }
            collectionContent
        }
        .background(ThemeStore.current.native ? ThemeStore.current.canvas : Color(themed: "#0e0d13")).diaryScreenBackground()
            .safeAreaInset(edge: .bottom) { if selecting { selectionBar.padding(.horizontal, 16).padding(.bottom, 8) } }
            // The titles' ids joined once per diary change (they were sorted and joined on every draw).
            .task(id: store.memoized("library.ratingIDs") { collection.map(\.id).sorted().joined(separator: ",") } + ratingSource.rawValue + String(store.communityRatings.retryRound)) { await store.loadPublicRatings(collection, source: ratingSource) }
            .onChange(of: router.libraryRevision) { _, _ in applyShortcut() }
            .onAppear { initializeStorage(); applyShortcut() }
            // At home, the Jellyfin list is read again now and then; away, the saved one stays.
            .task { await jellyfin.refreshQuietly(store: store) }
            .onChange(of: filterScope) { _, _ in selected.formIntersection(filtered.map(\.id)); visibleLimit = 48 }
            .onChange(of: filtered.map(\.id)) { _, ids in selected.formIntersection(ids) }
            // Opens at half height; pulling it up by its top brings the whole board.
            .sheet(isPresented: $showFilters) { filterSheet.presentationDetents([.fraction(0.68), .large]).presentationContentInteraction(.resizes).presentationDragIndicator(.visible) }
            .sheet(item: $review) { value in CollectionReviewView(review: value) { selecting = false; selected = [] } }
            .sheet(item: $addingToList) { target in AddToListSheet(item: target.item) }
    }

    // MARK: Header, chips and sort row

    private var selectionHeader: some View {
        HStack {
            Button("Cancel") { selecting = false; selected = [] }.accessibilityIdentifier("selection-cancel")
            Spacer(minLength: 8)
            Text("\(selected.count) selected").font(.app(size: 17, weight: .semibold)).foregroundStyle(Color(themed: "#f3f0f7")).accessibilityIdentifier("selection-count")
            Spacer(minLength: 8)
            CollectionBatchPicker(titles: filtered, selected: $selected).accessibilityIdentifier("selection-all")
        }.font(.app(size: 16, weight: .semibold)).tint(theme.accent).padding(.horizontal, 18).frame(height: 54)
    }
    /// Jellyfin keeps the titles on the owner's Jellyfin server; every other filter still applies.
    private static let statuses = [("all", "All"), ("watching", "Watching"), ("planned", "Planned"), ("completed", "Completed"), ("dropped", "Dropped"), ("jellyfin", "Jellyfin"), ("queue", "Queue")]
    private var statusChips: some View {
        let counts = statusCounts
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(Self.statuses.filter { $0.0 != "all" }, id: \.0) { key, name in
                    let on = status == key
                    // A status with nothing in it reads dimmer (it still opens).
                    let empty = !on && (counts[key] ?? 0) == 0
                    Button { status = on ? "all" : key } label: {
                        HStack(spacing: 7) {
                            Circle().fill(on ? theme.ink : Self.statusDot(key)).frame(width: 8, height: 8).opacity(empty ? 0.4 : 1)
                            Text(name).font(.app(size: 15, weight: .semibold)).foregroundStyle(on ? theme.ink : empty ? HomeStyle.secondary : HomeStyle.primary)
                            Text("\(counts[key] ?? 0)").font(.app(size: 13, weight: .semibold)).monospacedDigit()
                                .foregroundStyle(on ? theme.ink : HomeStyle.secondary)
                        }.padding(.horizontal, 14).frame(minHeight: 44)
                            .background(on ? Studio.actionFill : HomeStyle.round, in: Capsule())
                            .overlay(Capsule().strokeBorder(on ? HomeStyle.chipText.opacity(0.5) : HomeStyle.dateChipBorder, lineWidth: on ? 1 : HomeStyle.hairline))
                            .contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityLabel(name).accessibilityValue((counts[key] ?? 0).counted("title", "titles"))
                        .accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("library-status-" + key)
                }
                // Lists: the ones you saved from anywhere and yours on Trakt.
                NavigationLink(value: YourListsRoute()) {
                    HStack(spacing: 7) {
                        Image(systemName: "list.bullet").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                        Text("Lists").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                        if !SavedLists.shared.all.isEmpty {
                            Text("\(SavedLists.shared.all.count)").font(.app(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(HomeStyle.secondary)
                        }
                    }.padding(.horizontal, 14).frame(minHeight: 44)
                        .background(HomeStyle.round, in: Capsule())
                        .overlay(Capsule().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
                        .contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("library-lists")
            }.padding(.horizontal, 14)
        }.scrollIndicators(.hidden).padding(.vertical, 6)
            // The same tick as the category pills above.
            .haptic(.selection, trigger: status)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Motion.swipeSpace)) } action: { chipRow = $0 }
    }
    /// Watching in the accent, Planned grey, Completed green (design), Dropped red.
    static func statusDot(_ key: String) -> Color {
        switch key {
        case "watching": HomeStyle.chipText
        case "planned": Color(themed: "#8e8e9c")
        case "completed": Color(themed: "#5fd48a")
        case "dropped": Color(themed: "#ff8a80")
        case "jellyfin": Color(themed: "#00a4dc")
        default: Color(themed: "#f5c26b")
        }
    }
    private var sortRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { sortMenu.fixedSize(); Spacer(minLength: 0); layoutTools }
            VStack(alignment: .leading, spacing: 8) {
                sortMenu
                HStack { layoutTools; Spacer(minLength: 0) }
            }
        }.padding(.horizontal, Gap.gutter).padding(.bottom, 6)
    }

    private var sortMenu: some View {
        Group {
            Menu {
                Picker("Order", selection: $sort) {
                    Text("Recently added").tag(LibraryQuery.Sort.added); Text("Library order").tag(LibraryQuery.Sort.library)
                    Text("Title A–Z").tag(LibraryQuery.Sort.title); Text("Newest year").tag(LibraryQuery.Sort.year)
                    Text("Highest rating").tag(LibraryQuery.Sort.score)
                }
            } label: {
                FilterPill(label: sortLabel, icon: "arrow-down-up", compact: true)
            }.accessibilityLabel("Sort").accessibilityValue(sortLabel).accessibilityIdentifier("library-order")
        }
    }
    @ViewBuilder private var layoutTools: some View {
            Button { showFilters = true } label: {
                roundTool("sliders-horizontal").overlay(alignment: .topTrailing) {
                    if activeFilterCount > 0 {
                        Text("\(activeFilterCount)").font(.app(size: 11, weight: .bold)).foregroundStyle(theme.ink)
                            .frame(minWidth: 18, minHeight: 18).background(Studio.actionFill, in: Circle()).offset(x: 3, y: -3)
                    }
                }
            }.buttonStyle(.plain).accessibilityLabel("Filters").accessibilityValue(activeFilterCount == 0 ? "None" : "\(activeFilterCount) active").accessibilityIdentifier("library-filters")
            if !selecting {
                StudioLayoutSwitch(grid: Binding(get: { layout == .grid }, set: { list = !$0 && !genreRows }),
                                   identifier: "library-layout", shelves: $genreRows)
            }
    }
    private func roundTool(_ icon: String) -> some View {
        DiaryIcon(name: icon, size: 19).foregroundStyle(Color(themed: "#c5c0cf")).frame(width: 44, height: 44)
            .background(Color.primary.opacity(0.08), in: Circle()).contentShape(Circle())
    }
    /// The toggle names what it switches to: Grid → List → Shelves → Grid.
    private var sortLabel: String {
        switch sort { case .added: "Recently added"; case .title: "Title A–Z"; case .year: "Newest year"; case .score: "Highest rating"; case .library: "Library order" }
    }

    // MARK: Content

    /// True full screen: the whole header (logo, title, Select) scrolls with the collection.
    private var libraryHeader: some View {
        let total = collection.count
        let scope = category != .all || status != "all" || activeFilterCount > 0
        let count = scope ? "\(filtered.count.formatted()) of \(total.formatted())" : total.formatted()
        return PageHeader(name: "Library", count: status == "jellyfin"
            ? "\(visibleResultCount) on Jellyfin"
            : count + (total == 1 ? " title" : " titles"), height: 54)
    }
    private var collectionContent: some View {
        EdgeToEdgeScroll {
            VStack(spacing: 0) {
                if !selecting { libraryHeader }
                let picker = CategoryPicker(selection: Binding(get: { category }, set: { category = $0 }))
                ViewThatFits(in: .horizontal) {
                    if ThemeStore.current.native {
                        picker
                    } else {
                        picker.fixedSize(horizontal: true, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ScrollView(.horizontal) { picker }.scrollIndicators(.hidden)
                }
                statusChips
                sortRow
                if activeFilterCount > 0 && !selecting {
                    HStack {
                        Text(activeFilterNames.joined(separator: " · ")).font(.subheadline)
                            .foregroundStyle(HomeStyle.secondary).lineLimit(2)
                        Spacer(minLength: 8)
                        Button("Reset") { clearFilters() }.font(.subheadline.bold())
                            .frame(minHeight: 44).accessibilityLabel("Reset all library filters")
                    }.padding(.horizontal, 14)
                }
                if ratingSource == .trakt || ratingSource == .mdblist {
                    if store.communityRatings.loading { ratingStatus("Loading community ratings…") }
                    else if store.communityRatings.unavailable {
                        HStack(spacing: 8) {
                            Text("Some \(ratingSource.label) ratings are unavailable.").font(.subheadline).foregroundStyle(HomeStyle.primary).frame(maxWidth: .infinity, alignment: .leading)
                            Button("Retry") { Task { await store.loadPublicRatings(collection, source: ratingSource, retry: true) } }.font(.subheadline.bold()).frame(minHeight: 44).accessibilityIdentifier("ratings-retry")
                        }.padding(.horizontal, 14).padding(.bottom, 10)
                    }
                }
                if !store.hasLoadedWorkspace && collection.isEmpty { skeleton }
                else if collection.isEmpty { DiaryEmptyState(title: "Nothing here just yet", description: "Add a movie or show to start your library.").padding(.horizontal, 14).padding(.top, 20) }
                else if filtered.isEmpty && jellyfinExtras.isEmpty { noMatches }
                else {
                    if status == "jellyfin", !filtered.isEmpty, !selecting {
                        HStack {
                            Text("In your diary").font(.app(size: 22, weight: .bold))
                            CountPill(count: filtered.count)
                            Spacer()
                        }.padding(.horizontal, 14).padding(.bottom, 10)
                    }
                    if !filtered.isEmpty { diaryTitles.layoutFade(layout.rawValue) }
                    jellyfinSection
                }
            }.padding(.bottom, selecting ? 90 : 24)
                // On the content, whose coordinates don't move while scrolling (so the chip row's frame
                // only changes with layout, not every scroll frame), at least as tall as the visible area
                // so a short category's empty space still takes the swipe.
                // Genre shelves scroll sideways themselves, so they keep the swipe.
                .frame(minHeight: viewport, alignment: .top)
                .categorySwipe(Binding(get: { category }, set: { category = $0 }), enabled: layout != .shelves && !selecting, ignoring: chipRow)
        }
        .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.top - $0.contentInsets.bottom } action: { _, height in viewport = max(0, height) }
        .refreshable { await store.refresh(); await store.loadPublicRatings(collection, source: ratingSource) }
    }
    /// Jellyfin chip: what's on Jellyfin but not in the diary, under the diary titles, through the
    /// filters that apply (category, genre, drive). Each opens its TMDB page, where it can be added.
    @ViewBuilder private var jellyfinSection: some View {
        let extras = jellyfinExtras
        if !extras.isEmpty {
            VStack(alignment: .leading, spacing: Gap.heading) {
                HStack(spacing: 10) {
                    Text("Not in your diary").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary)
                    CountPill(count: extras.count)
                }.frame(minHeight: Gap.headingRow).accessibilityElement(children: .combine).accessibilityIdentifier("library-jellyfin-extras")
                Text(extras.contains(where: { $0.tmdb == nil }) ? "Open a title to add it or match it to your diary." : "On your Jellyfin. Open one to add it.").font(.app(size: 13)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.item, alignment: .top), count: posterSize.columns), alignment: .leading, spacing: Gap.gridRow) {
                    ForEach(extras) { JellyfinEntryCard(entry: $0) }
                }
            }.padding(.horizontal, 14).padding(.top, filtered.isEmpty ? 4 : 26)
        }
    }
    @ViewBuilder private var diaryTitles: some View {
                    switch selecting ? (layout == .shelves ? .grid : layout) : layout {
                    case .shelves:
                        LazyVStack(alignment: .leading, spacing: Gap.section) {
                            ForEach(shelves) { shelf in
                                VStack(alignment: .leading, spacing: Gap.heading) {
                                    HStack(spacing: 10) {
                                        Text(shelf.genre).font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary).lineLimit(1).truncationMode(.tail)
                                        CountPill(count: shelf.titles.count)
                                        Spacer()
                                        if shelf.genre != "Without a genre" {
                                            SectionMoreButton(label: "See all \(shelf.genre) titles", identifier: "library-genre-" + shelf.genre) { genres = [shelf.genre]; genreRows = false; list = false }
                                        }
                                    }.frame(minHeight: Gap.headingRow)
                                    ScrollView(.horizontal) { LazyHStack(alignment: .top, spacing: Gap.item) { ForEach(shelf.titles) { title in poster(title).frame(width: posterSize.homeWidth * 0.875) } } }
                                        .scrollIndicators(.hidden).scrollClipDisabled()
                                }
                            }
                        }.padding(.horizontal, 14)
                    case .list:
                        LazyVStack(spacing: 8) { ForEach(shown) { title in poster(title, row: true).onAppear { revealMore(after: title) } } }.padding(.horizontal, 14)
                    case .grid:
                        if showsOverview { overview }
                        else {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.item, alignment: .top), count: posterSize.columns), alignment: .leading, spacing: Gap.gridRow) {
                                ForEach(shown) { title in poster(title).onAppear { revealMore(after: title) } }
                            }.padding(.horizontal, 14)
                        }
                    }
    }
    /// With no filters, the grid opens as an overview: two rows of titles and a "See all N titles"
    /// button, then the genres in one card, each opening that genre.
    private var showsOverview: Bool {
        !expandedAll && !selecting && status == "all" && genres.isEmpty && tag.isEmpty && drive.isEmpty && !favoritesOnly && minScore == 0 && filtered.count > overviewCount
    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: Gap.section) {
          VStack(alignment: .leading, spacing: Gap.heading) {
            HStack(spacing: 10) {
                Text(category == .all ? "All titles" : category.rawValue).font(.app(size: 22, weight: .bold)).tracking(-0.22)
                Spacer()
            }.frame(minHeight: Gap.headingRow)
            VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.item, alignment: .top), count: posterSize.columns), alignment: .leading, spacing: Gap.gridRow) {
                ForEach(filtered.prefix(overviewCount)) { title in poster(title) }
            }
            // A full-width button under the posters, as Glance's Show all (a "+344" tile among the
            // posters read as one more title).
            Button { expandedAll = true } label: {
                Text("See all \(filtered.count.formatted()) titles").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 54).background(HomeStyle.card, in: Capsule())
                    .overlay(Capsule().strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline)).contentShape(Capsule())
            }.buttonStyle(.springPress).accessibilityIdentifier("library-see-all")
            }
          }
          VStack(alignment: .leading, spacing: Gap.heading) {
            HStack {
                Text("Browse by genre").font(.app(size: 22, weight: .bold)).tracking(-0.22).lineLimit(1)
                Spacer()
                SectionMoreButton(label: "All genres", identifier: "library-all-genres") { genreRows = true; list = false }
            }.frame(minHeight: Gap.headingRow)
            // One card, a row per genre divided by inset hairlines (a card each read as separate buttons).
            let rows = shelves.filter { $0.genre != "Without a genre" }
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, shelf in
                    if index > 0 { Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, 16) }
                    Button { genres = [shelf.genre] } label: {
                        HStack {
                            Text(shelf.genre).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            Spacer()
                            Text(shelf.titles.count.formatted()).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).monospacedDigit()
                            DiaryIcon(name: "chevron-right", size: 13).foregroundStyle(.secondary)
                        }.padding(.horizontal, 16).frame(minHeight: 54).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("library-genre-row-" + shelf.genre)
                }
            }.background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(HomeStyle.outline(0.08)))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
          }
        }.padding(.horizontal, 14)
    }
    private func ratingStatus(_ message: String) -> some View {
        Text(message).font(.app(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 10)
    }
    /// Names the filters that hide everything and clears them in one tap.
    private var noMatches: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.app(size: 30)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text("No titles match").font(.app(size: 17, weight: .semibold)).foregroundStyle(Color(themed: "#f3f0f7"))
            Text(activeFilterNames.joined(separator: " · ")).font(.app(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Clear filters") { clearFilters() }.font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                .padding(.horizontal, 18).frame(minHeight: 44).background(HomeStyle.chip, in: Capsule()).buttonStyle(.plain).padding(.top, 6)
        }.frame(maxWidth: .infinity).padding(.vertical, 40).padding(.horizontal, 24)
    }
    private var skeleton: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Gap.item, alignment: .top), count: posterSize.columns), spacing: Gap.gridRow) {
            ForEach(0..<9, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)).fill(Color.primary.opacity(0.06)).posterAspect()
                    Capsule().fill(Color.primary.opacity(0.06)).frame(height: 8)
                }
            }
        }.padding(.horizontal, 14).accessibilityLabel("Loading your library")
    }
    @ViewBuilder private func poster(_ title: MediaTitle, row: Bool = false) -> some View {
        if selecting {
            let on = selected.contains(title.id)
            Button { if on { selected.remove(title.id) } else if selected.count < CollectionRequest.limit { selected.insert(title.id) } } label: {
                Group {
                    if row { LibraryListRow(title: title, selected: on) }
                    else { LibraryPosterCard(title: title, selecting: true).overlay(alignment: .topTrailing) { checkCircle(on).padding(6) } }
                }
            }.buttonStyle(.plain).disabled(store.busy || (!on && selected.count >= CollectionRequest.limit))
                .accessibilityIdentifier("select-title-" + title.id).accessibilityAddTraits(on ? .isSelected : [])
        } else {
            CardLink(value: title.id) { Group { if row { LibraryListRow(title: title) } else { LibraryPosterCard(title: title) } } }
                .buttonStyle(.springPress).contentShape(Rectangle()).accessibilityIdentifier("title-" + title.id)
                .contextMenu {
                    Button("Select", systemImage: "checkmark.circle") { selecting = true; selected = [title.id] }
                    Button(title.favorite ? "Remove favourite" : "Favourite", systemImage: title.favorite ? "heart.slash" : "heart") { review = CollectionReview(titles: [title], change: .favorite(!title.favorite)) }
                    Button(title.queued == true ? "Remove from Queue" : "Add to Queue", systemImage: "text.badge.plus") { review = CollectionReview(titles: [title], change: .queue(title.queued != true)) }
                    if title.tmdbId != nil { Button("Add to list", systemImage: "list.bullet.rectangle") { addingToList = ListTarget(item: DiscoveryTools.item(title)) } }
                    Button("Move to Trash", systemImage: "trash", role: .destructive) {
                        // Several selected are always reviewed; one follows Confirm deletions.
                        if confirmDeletions { review = CollectionReview(titles: [title], change: .trash) }
                        else { Task { await store.manage([title], change: .trash) } }
                    }
                }
        }
    }
    private func checkCircle(_ on: Bool) -> some View {
        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.app(size: 22)).contentTransition(ThemeStore.current.native ? .symbolEffect(.replace) : .identity)
            .foregroundStyle(on ? theme.accent : .white)
            // A dark disc behind it, not a blurred shadow (a render pass per poster while selecting).
            .background(Circle().fill(Color.black.opacity(0.4)).padding(1))
    }

    // MARK: Select mode

    /// Favorite · Queue · Status · Trash; each opens the existing review and confirmation.
    private var selectionBar: some View {
        let chosen = filtered.filter { selected.contains($0.id) }
        return GlassEffectContainer {
            HStack(spacing: 0) {
                barButton("Favourite", icon: "heart", identifier: "selection-favorite") { prepareReview(.favorite(!chosen.allSatisfy(\.favorite))) }
                barButton("Queue", icon: "download", identifier: "selection-queue") { prepareReview(.queue(!chosen.allSatisfy { $0.queued == true })) }
                Menu {
                    ForEach(["planned", "watching", "completed", "dropped"], id: \.self) { value in Button(value.capitalized) { prepareReview(.status(value)) } }
                } label: { barLabel("Status", icon: "circle-check", color: theme.accent) }
                    .frame(maxWidth: .infinity).accessibilityIdentifier("selection-status")
                barButton("Trash", icon: "trash-2", identifier: "selection-trash", color: Color(themed: "#ff8a8a")) { prepareReview(.trash) }
            }.padding(.vertical, 6).glassEffect(.regular, in: Capsule())
        }.disabled(selected.isEmpty || store.busy)
    }
    private func barButton(_ name: String, icon: String, identifier: String, color: Color = Color(themed: "#c5c0cf"), action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(name, icon: icon, color: color) }.buttonStyle(.plain).frame(maxWidth: .infinity).accessibilityIdentifier(identifier)
    }
    private func barLabel(_ name: String, icon: String, color: Color) -> some View {
        VStack(spacing: 3) { DiaryIcon(name: icon, size: 20); Text(name).font(.app(size: 12, weight: .medium)) }
            .foregroundStyle(color).frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
    }
    private func prepareReview(_ change: CollectionChange) { let titles = filtered.filter { selected.contains($0.id) }; if !titles.isEmpty { review = CollectionReview(titles: titles, change: change) } }

    // MARK: Filter sheet

    private var filterSheet: some View {
        filterSheetContent
            .alert("Save as a Home shelf", isPresented: $namingShelf) {
                TextField("Name", text: $shelfName)
                Button("Save") { saveShelf() }
                Button("Cancel", role: .cancel) { }
            } message: { Text("These filters become a shelf on Home, one tap from these titles.") }
    }
    private var filterSheetContent: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Filters apply as you choose them. Closing keeps your changes.")
                        .font(.app(size: 14)).foregroundStyle(HomeStyle.soft)
                        .fixedSize(horizontal: false, vertical: true).padding(.bottom, 12)
                    sheetLabel("Genre", detail: genres.isEmpty ? nil : "\(genres.count) selected")
                    let allGenres = genreCounts
                    // The six most common, then "N more" for the rest (any chosen one always shows).
                    let visible = showAllGenres ? allGenres : allGenres.enumerated().filter { $0.offset < 6 || genres.contains($0.element.0) }.map(\.element)
                    InlineFlowLayout(spacing: 8, rowSpacing: 8) {
                        ForEach(visible, id: \.0) { name, count in
                            let on = genres.contains(name)
                            sheetChip(name, count: count, on: on) { var value = genres; if on { value.remove(name) } else { value.insert(name) }; genres = value }
                                .accessibilityLabel(name).accessibilityValue(count.counted("title", "titles")).accessibilityIdentifier("filter-genre-" + name)
                        }
                        if allGenres.count > visible.count || showAllGenres && allGenres.count > 6 {
                            Button { withAnimation(.smooth(duration: 0.25)) { showAllGenres.toggle() } } label: {
                                HStack(spacing: 6) {
                                    Text(showAllGenres ? "Fewer" : "\(allGenres.count - visible.count) more")
                                    Image(systemName: showAllGenres ? "chevron.up" : "chevron.down").contentTransition(.symbolEffect(.replace)).font(.app(size: 11, weight: .bold))
                                }.font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                                    .padding(.horizontal, 16).frame(minHeight: 44)
                                    .overlay(Capsule().strokeBorder(HomeStyle.chipText.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                            }.buttonStyle(.plain).accessibilityIdentifier("filter-genre-more")
                        }
                    }
                    if !collectionTags.isEmpty || !tag.isEmpty {
                        sheetLabel("Collection")
                        InlineFlowLayout(spacing: 8, rowSpacing: 8) {
                            sheetChip("All collections", on: tag.isEmpty) { tag = "" }
                            ForEach(collectionTags, id: \.self) { value in
                                sheetChip(value, on: tag == value) { tag = value }.accessibilityIdentifier("filter-tag-" + value)
                            }
                        }
                    }
                    sheetLabel("Availability")
                    InlineFlowLayout(spacing: 8, rowSpacing: 8) {
                        sheetChip("Any", on: drive.isEmpty) { drive = "" }.accessibilityIdentifier("filter-disk-any")
                        sheetChip("On disk", on: drive == "mapped") { drive = "mapped" }.accessibilityIdentifier("filter-disk-mapped")
                        sheetChip("Not on disk", on: drive == "unmapped") { drive = "unmapped" }.accessibilityIdentifier("filter-disk-unmapped")
                        ForEach(HomeDiskShortcut.all) { disk in sheetChip(disk.label, icon: "internaldrive", on: drive == disk.key) { drive = disk.key } }
                        ForEach(extraDisks) { disk in sheetChip(disk.deviceName + " · " + disk.letters.joined(separator: " / "), icon: "internaldrive", on: drive == disk.key) { drive = disk.key } }
                    }
                    sheetLabel("Your rating")
                    InlineFlowLayout(spacing: 8, rowSpacing: 8) {
                        sheetChip("Any", on: minScore == 0) { minScore = 0 }.accessibilityIdentifier("filter-rating-any")
                        ForEach([6, 7, 8, 9], id: \.self) { least in
                            sheetChip("\(least)+", on: minScore == least) { minScore = least }.accessibilityIdentifier("filter-rating-\(least)")
                        }
                    }
                    sheetLabel("Options")
                    VStack(spacing: 0) {
                        Button { shelfName = activeFilterNames.joined(separator: " · "); namingShelf = true } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.stack.badge.plus").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                                Text("Save as a Home shelf").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                Spacer()
                            }.padding(.horizontal, 16).frame(minHeight: 58).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(activeFilterNames.isEmpty).opacity(activeFilterNames.isEmpty ? 0.45 : 1)
                            .accessibilityIdentifier("filter-save-shelf")
                        SettingsDivider()
                        Toggle(isOn: $favoritesOnly) { Text("Favourites only").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary).frame(maxWidth: .infinity, alignment: .leading) }
                            .toggleStyle(SettingsToggleStyle()).padding(.horizontal, 16).frame(minHeight: 58).accessibilityIdentifier("filter-favorites")
                        SettingsDivider()
                        Button { showFilters = false; openTrash() } label: {
                            HStack(spacing: 12) {
                                DiaryIcon(name: "trash-2", size: 17).foregroundStyle(HomeStyle.secondary)
                                Text("Trash").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                Spacer()
                                Text(trashCount.counted("title", "titles")).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                            }.padding(.horizontal, 16).frame(minHeight: 58).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Open Trash")
                    }.modifier(SettingsCard())
                }.padding(.horizontal, 20).padding(.bottom, 20)
            }
            // The result button stays pinned while the filters scroll.
            .safeAreaInset(edge: .bottom) {
                Button { showFilters = false } label: { Text("Show " + visibleResultCount.counted("title", "titles")) }
                    .buttonStyle(LabShowButtonStyle()).padding(.horizontal, 20).padding(.vertical, 12).accessibilityIdentifier("filter-show")
                    .filterFooter(Color(themed: "#111116"))
            }
            .navigationTitle("Filters").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(themed: "#111116"), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showFilters = false } label: {
                        Image(systemName: "xmark").font(.app(size: 15, weight: .semibold))
                    }.accessibilityLabel("Close")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { clearFilters() } label: { Text("Reset").lineLimit(1).fixedSize() }
                        .font(.app(size: 15, weight: .semibold)).disabled(activeFilterCount == 0)
                }
            }
        }.presentationBackground(Color(themed: "#111116"))
    }
    private func sheetLabel(_ text: String, detail: String? = nil) -> some View {
        HStack {
            Text(text.uppercased()).font(.app(size: 13, weight: .bold)).tracking(1.2).foregroundStyle(HomeStyle.secondary)
            Spacer()
            if let detail { Text(detail).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.chipText) }
        }.padding(.top, 22).padding(.bottom, 10)
    }
    /// A filter chip (design): name and count on a dark pill; chosen, the accent with dark text.
    private func sheetChip(_ label: String, count: Int? = nil, icon: String? = nil, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let icon { Image(systemName: icon).font(.app(size: 13)).foregroundStyle(on ? ThemeStore.current.accentInk : HomeStyle.secondary) }
                Text(label).font(.app(size: 15, weight: .semibold)).foregroundStyle(on ? ThemeStore.current.accentInk : HomeStyle.primary).lineLimit(1)
                if let count { Text(count.formatted()).font(.app(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(on ? ThemeStore.current.accentInk.opacity(0.7) : HomeStyle.secondary) }
            }.padding(.horizontal, 16).frame(minHeight: 44)
                .pillSurface(chosen: on ? Studio.actionFill : nil)
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// The sheet sits outside the navigation stack, so Trash is pushed onto Library's path.
    private func openTrash() { router.paths[.library, default: NavigationPath()].append(AppDestination.trash) }

    // MARK: Data

    private func applyShortcut() {
        guard router.libraryRevision > appliedShortcutRevision else { return }
        appliedShortcutRevision = router.libraryRevision
        category = .all; genres = router.libraryGenreShortcut.isEmpty ? [] : [router.libraryGenreShortcut]; drive = router.libraryDiskShortcut; status = "all"; tag = ""; favoritesOnly = false
        minScore = 0
        switch router.libraryShortcut { case "queue": status = "queue"; case "planned", "watching", "completed", "dropped": status = router.libraryShortcut ?? "all"; case "disk": drive = HomeDiskShortcut.all.first?.key ?? ""; case "add": router.search(); default: break }
        // A Home shelf's ›: its saved filter, all of it.
        if let saved = router.librarySavedShortcut {
            category = LibraryCategory(rawValue: saved.category) ?? .all; status = saved.status; genres = Set(saved.genres)
            tag = saved.tag; drive = saved.drive; favoritesOnly = saved.favorites; minScore = saved.minScore ?? 0
            if let order = LibraryQuery.Sort(rawValue: saved.sort) { sort = order }
        }
    }
    private var filterScope: String { [category.rawValue, status, genresRaw, tag, drive, String(favoritesOnly), String(minScore), sort.rawValue].joined(separator: "\n") }
    private var collectionTags: [String] { Array(Set(collection.flatMap { $0.tags ?? [] })).sorted() }
    private var collection: [MediaTitle] { store.activeTitles }
    private var trashCount: Int { store.phoneOnly ? PhoneTrash.shared.titles.count : store.workspace.titles.count { $0.deletedAt != nil } }
    private var activeFilterCount: Int { activeFilterNames.count }
    private var activeFilterNames: [String] {
        var names: [String] = []
        if category != .all { names.append(category.rawValue) }
        if status != "all" { names.append(status.capitalized) }
        names += genres.sorted()
        if !tag.isEmpty { names.append(tag) }
        if !drive.isEmpty { names.append(driveLabel) }
        if favoritesOnly { names.append("Favourites") }
        if minScore > 0 { names.append("Rated \(minScore)+") }
        return names
    }
    private func clearFilters() { category = .all; status = "all"; genres = []; tag = ""; drive = ""; favoritesOnly = false; minScore = 0 }
    /// Saves what's chosen now (category, status, genres, collection, disk, favourites, rating and
    /// order) as a shelf on Home.
    private func saveShelf() {
        let name = shelfName.trimmingCharacters(in: .whitespacesAndNewlines)
        SavedFilters.shared.add(SavedFilter(name: name.isEmpty ? activeFilterNames.joined(separator: " · ") : name, category: category.rawValue,
                                            status: status, genres: genres.sorted(), tag: tag, drive: drive, favorites: favoritesOnly,
                                            minScore: minScore > 0 ? minScore : nil, sort: sort.rawValue))
    }
    /// Genres in the current category and status, most common first.
    private var genreCounts: [(String, Int)] {
        let diary = store.libraryShelves(libraryQuery(status: status, genres: [], drive: "", favorites: false), source: ratingSource).filter { $0.genre != "Without a genre" }.map { ($0.genre, $0.titles.count) }
        guard status == "jellyfin" else { return diary }
        // The Jellyfin chip also counts the Jellyfin titles not in the diary.
        var counts = Dictionary(diary, uniquingKeysWith: +)
        for entry in extras(genres: [], drive: "", favorites: false) { for genre in Set(entry.genres ?? []) { counts[genre, default: 0] += 1 } }
        return counts.sorted { $0.value == $1.value ? $0.key.localizedStandardCompare($1.key) == .orderedAscending : $0.value > $1.value }.map { ($0.key, $0.value) }
    }
    /// Jellyfin titles not in the diary, shown under the Jellyfin chip (not while selecting:
    /// only diary titles can be changed together).
    private var visibleResultCount: Int { filtered.count + jellyfinExtras.count }
    private var jellyfinExtras: [JellyfinEntry] {
        status == "jellyfin" && !selecting ? extras(genres: genres, drive: drive, favorites: favoritesOnly) : []
    }
    /// Matched against the whole Jellyfin list once per change of either list (and these filters): it
    /// was matched on every draw, twice with the Jellyfin chip chosen (its count and its titles).
    private func extras(genres: Set<String>, drive: String, favorites: Bool) -> [JellyfinEntry] {
        guard tag.isEmpty, minScore == 0 else { return [] }
        let disk = diskKey(drive), category = categoryKey, order = sort
        let key = ["library.jellyfin", String(jellyfin.revision), category, genres.sorted().joined(separator: ","), disk, String(favorites), String(describing: order)]
            .joined(separator: "|")
        return store.memoized(key) { jellyfin.extras(diary: collection, category: category, genres: genres, disk: disk, favorites: favorites, sort: order) }
    }
    /// Two rows of the grid, the last place kept for "See all".
    private var overviewCount: Int { posterSize.columns * 2 }
    private var categoryKey: String { category == .movies ? "movie" : category == .shows ? "show" : category == .anime ? "anime" : "all" }
    private func diskKey(_ drive: String) -> String {
        drive.isEmpty ? "all" : ["mapped", "unmapped"].contains(drive) || drive.hasPrefix("[") || drive.hasPrefix("drive:") ? drive : "drive:" + drive.uppercased()
    }
    /// Each status chip counts the titles every other filter leaves.
    private var statusCounts: [String: Int] {
        let base = query(status: "all", genres: genres, drive: drive, favorites: favoritesOnly)
        var counts = Dictionary(grouping: base, by: \.status).mapValues(\.count)
        counts["all"] = base.count; counts["queue"] = base.count { $0.queued == true }
        counts["jellyfin"] = query(status: "jellyfin", genres: genres, drive: drive, favorites: favoritesOnly).count
            + extras(genres: genres, drive: drive, favorites: favoritesOnly).count
        return counts
    }
    private var disks: [DiskSummary] { let ids = Set(collection.map(\.id)); return DiskSummary.make(store.workspace.locations.filter { ids.contains($0.titleId) }) }
    private var extraDisks: [DiskSummary] { disks.filter { disk in disk.letters.allSatisfy { letter in !HomeDiskShortcut.all.contains { $0.key == "drive:" + letter.uppercased() } } } }
    private var driveLabel: String { if drive.isEmpty { return "Any disk" }; if drive == "mapped" { return "On disk" }; if drive == "unmapped" { return "Not on disk" }; if let shortcut = HomeDiskShortcut.all.first(where: { $0.key == drive }) { return shortcut.label }; return disks.first { $0.key == drive }?.letters.joined(separator: " / ") ?? "Selected disk" }
    private var shown: [MediaTitle] { Array(filtered.prefix(visibleLimit)) }
    /// The last created cell of the lazy grid or list asks for the next 48.
    private func revealMore(after title: MediaTitle) {
        let titles = filtered
        guard visibleLimit < titles.count, title.id == titles[visibleLimit - 1].id else { return }
        visibleLimit += 48
    }
    private var filtered: [MediaTitle] { query(status: status, genres: genres, drive: drive, favorites: favoritesOnly) }
    /// The current list grouped by genre, from the store's cache (not regrouped on each redraw).
    private var shelves: [LibraryShelf] { store.libraryShelves(libraryQuery(status: status, genres: genres, drive: drive, favorites: favoritesOnly), source: ratingSource) }
    private func query(status: String, genres: Set<String>, drive: String, favorites: Bool) -> [MediaTitle] {
        store.libraryTitles(libraryQuery(status: status, genres: genres, drive: drive, favorites: favorites), source: ratingSource)
    }
    private func libraryQuery(status: String, genres: Set<String>, drive: String, favorites: Bool) -> LibraryQuery {
        var query = LibraryQuery()
        query.category = categoryKey
        query.tag = tag
        query.status = ["queue", "jellyfin"].contains(status) ? "all" : status; query.queued = status == "queue"; query.genres = genres; query.favorites = favorites
        // The saved Jellyfin list (JellyfinShelf) works away from home and after sign-out.
        query.jellyfin = status == "jellyfin"; query.jellyfinTitles = status == "jellyfin" ? jellyfin.titleIDs(diary: collection) : []
        query.disk = diskKey(drive)
        query.minScore = minScore > 0 ? Double(minScore) : nil
        query.sort = sort
        return query
    }
    private func initializeStorage() {
        guard !initializedStorage else { return }
        initializedStorage = true
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--ui-keep-library-preferences") {
            categoryRaw = LibraryCategory.all.rawValue; status = "all"; genresRaw = ""; tag = ""; drive = ""; favoritesOnly = false
        }
        #endif
    }
}

/// A Library poster: rating badge top-left, one state icon top-right (favorite, on disk,
/// completed, queued), a thin progress bar for shows being watched, then name and "2024 · Movie".
struct LibraryPosterCard: View {
    let title: MediaTitle
    /// Select mode puts its check circle where the state icon sits.
    var selecting = false
    @Environment(DiaryStore.self) private var store
    private var ratingSource: PublicRatingSource { TilePrefs.shared.ratingSource }
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    private var showsCaption: Bool { TilePrefs.shared.posterCaptions }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(path: title.poster, title: title.name, initialsOnly: false, posterScore: score, scoreCorner: .topLeading).posterAspect()
                .overlay(alignment: .topTrailing) {
                    if !selecting, let icon = stateIcon { DiaryIcon(name: icon, size: 14).foregroundStyle(.white).frame(width: 24, height: 24).background(.black.opacity(0.6), in: Circle()).padding(6) }
                }
                .overlay(alignment: .bottom) {
                    if title.isSeries && title.status == "watching" && progress > 0 {
                        Capsule().fill(.black.opacity(0.55)).frame(height: 4).overlay(alignment: .leading) { GeometryReader { proxy in Capsule().fill(theme.accent).frame(width: proxy.size.width * progress) } }
                            .padding(.horizontal, 7).padding(.bottom, 7)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                .overlay(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)).strokeBorder(HomeStyle.outline(0.08)))
            if showsCaption {
                Text(title.name).posterTitle()
                PosterYearAndKind(year: title.year, kind: title.categoryName)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .ignore).accessibilityLabel(title.name)
            .accessibilityValue(Self.details(title, score: score, progress: progress, present: present))
    }
    private var score: Double? { store.publicScore(title, source: ratingSource) }
    private var progress: Double { store.libraryProgress(title) }
    private var present: Bool { store.hasPresentLocation(title.id) }
    private var stateIcon: String? {
        if title.favorite { return "heart" }
        if present { return "monitor" }
        if title.status == "completed" { return "check" }
        if title.queued == true { return "download" }
        return nil
    }
    /// Category, status, rating, progress and state, read by VoiceOver and the UI tests.
    static func details(_ title: MediaTitle, score: Double?, progress: Double, present: Bool) -> String {
        [title.categoryName, title.status.capitalized, score.map { "Rating " + $0.formatted(.number.precision(.fractionLength(1))) },
         title.status != "completed" && progress > 0 ? "\(Int((progress * 100).rounded())) percent watched" : nil,
         title.favorite ? "Favourite" : nil, title.queued == true ? "In Queue" : nil, present ? "On your PC" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

/// A Library row: poster, name, "2023 · Movie · Drama", the status chip and rating; a check
/// circle in select mode.
struct LibraryListRow: View {
    @PosterSizing private var posterSize
    let title: MediaTitle
    var selected: Bool?
    @Environment(DiaryStore.self) private var store
    private var ratingSource: PublicRatingSource { TilePrefs.shared.ratingSource }
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let score = store.publicScore(title, source: ratingSource)
        HStack(spacing: 12) {
            Artwork(path: title.poster, title: title.name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 4) {
                Text(title.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(Color(themed: "#f3f0f7")).lineLimit(1)
                Text(([title.year.map(String.init), title.categoryName, title.genres.first]).compactMap { $0 }.joined(separator: " · ")).font(.app(size: 12)).foregroundStyle(Color(themed: "#a09aa9")).lineLimit(1)
                HStack(spacing: 6) {
                    Text(title.status.capitalized).font(.app(size: 12, weight: .medium)).foregroundStyle(Color(themed: "#c5c0cf"))
                        .padding(.horizontal, 8).frame(minHeight: 24).overlay(Capsule().strokeBorder(HomeStyle.outline(0.16)))
                    if let score {
                        Label("\(ratingSource.label) \(score.formatted(.number.precision(.fractionLength(1))))", systemImage: "star.fill")
                            .font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.primary)
                    }
                }.padding(.top, 2)
            }
            Spacer(minLength: 0)
            if let selected {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.app(size: 22)).contentTransition(ThemeStore.current.native ? .symbolEffect(.replace) : .identity).foregroundStyle(selected ? theme.accent : Color(themed: "#a09aa9"))
            } else { DiaryIcon(name: "chevron-right", size: 15).foregroundStyle(Color(themed: "#a09aa9")) }
        }.padding(10).mediaSurface(highlight: selected == true ? theme.accent : nil)
            .contentShape(Rectangle()).accessibilityElement(children: .ignore).accessibilityLabel(title.name)
            .accessibilityValue(LibraryPosterCard.details(title, score: score, progress: store.libraryProgress(title), present: store.hasPresentLocation(title.id)))
    }
}

struct GlanceView: View {
    @AppStorage("glanceGrid") private var grid = false
    @AppStorage("glanceSort") private var sortRaw = GlanceSort.recentlyUpdated.rawValue
    @Environment(DiaryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Remembered between visits, like the layout and sort.
    @AppStorage("glanceCategory") private var category = LibraryCategory.all
    @State private var showAll = false
    private func glanceHeading(_ name: String, _ count: Int) -> some View {
        HStack(spacing: 10) {
            Text(name).font(.app(size: 22, weight: .bold)).tracking(-0.22)
            CountPill(count: count)
            Spacer()
        }.frame(minHeight: Gap.headingRow).padding(.horizontal, 8).padding(.top, 14).padding(.bottom, 2)
    }
    var body: some View {
        // One pass over the library per update instead of three.
        let watching = store.activeTitles.filter { $0.status == "watching" }
        let titles = watching.filter { category.includes($0) }
        let ordered = order(titles)
        // True full screen: the header and filters scroll with the cards; nothing stays pinned.
        let header = PageHeader(name: "Glance", count: "\(watching.count) watching")
        EdgeToEdgeScroll {
                VStack(spacing: 0) {
                    header

                    let categoryCounts = Dictionary(uniqueKeysWithValues: LibraryCategory.allCases.map { item in (item, watching.filter { item.includes($0) }.count) })
                    if ThemeStore.current.native {
                        // Native: a segmented control as wide as the screen; a sideways scroll would shrink it to its labels.
                        CategoryPicker(selection: $category, counts: categoryCounts)
                    } else {
                        ScrollView(.horizontal) { CategoryPicker(selection: $category, counts: categoryCounts) }.scrollIndicators(.hidden)
                    }
                    HStack(spacing: 10) {
                        Menu {
                            Picker("Order", selection: sort) { ForEach(GlanceSort.allCases, id: \.self) { Text($0.label).tag($0) } }
                        } label: {
                            HStack(spacing: 6) { Text(sort.wrappedValue.label); Image(systemName: "chevron.down").font(.app(size: 11, weight: .bold)) }
                                .font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                .padding(.horizontal, 14).frame(minHeight: 44).pillSurface(border: nil)
                                .overlay(Capsule().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
                        }.accessibilityLabel("Order").accessibilityValue(sort.wrappedValue.label).accessibilityIdentifier("glance-sort")
                        Spacer(minLength: 0)
                        // One grey two-part switch; the chosen side is lighter, never blue.
                        StudioLayoutSwitch(grid: $grid, identifier: "glance-layout")
                    }.padding(.horizontal, 14).padding(.top, 6)
                }
                // The title you logged last (or first in the chosen order) gets the large card; the rest
                // split into Continue (started) and Not started, each with its count.
                let started = store.memoized("glance.started") { Set(store.activeEvents.map(\.titleId)) }
                let rest = Array(ordered.dropFirst())
                let startedTitles = rest.filter { started.contains($0.id) }, fresh = rest.filter { !started.contains($0.id) }
                // A show whose season is done has nothing to continue; it moves to Caught up.
                let caught = startedTitles.filter { seasonDone($0) }
                let caughtIDs = Set(caught.map(\.id))
                let continuing = caughtIDs.isEmpty ? startedTitles : startedTitles.filter { !caughtIDs.contains($0.id) }
                VStack(alignment: .leading, spacing: 8) {
                    if let first = ordered.first { ProgressCard(title: first, hero: true, heroLabel: heroLabel) }
                    if !continuing.isEmpty {
                        glanceHeading("Continue", continuing.count)
                        rows(showAll ? continuing : Array(continuing.prefix(8)))
                    }
                    if !fresh.isEmpty && (showAll || continuing.count <= 8) {
                        glanceHeading("Not started", fresh.count)
                        rows(fresh)
                    }
                    if !caught.isEmpty && (showAll || continuing.count <= 8) {
                        glanceHeading("Caught up", caught.count)
                        rows(caught)
                    }
                    if !showAll && continuing.count > 8 {
                        Button { showAll = true } label: {
                            Text("Show all \(titles.count)").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                                .frame(maxWidth: .infinity, minHeight: 54).background(HomeStyle.card, in: Capsule()).overlay(Capsule().strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                        }.buttonStyle(.springPress).padding(.top, 6).accessibilityIdentifier("glance-show-all")
                    }
                    if titles.isEmpty {
                        Group {
                            if watching.isEmpty { DiaryEmptyState(title: "Nothing on the go", description: "Start a show or a movie and it shows up here.") }
                            else { DiaryEmptyState(title: "A clear little corner", description: "No current watches match these filters. Try another category.") }
                        }.padding(.horizontal, 6).padding(.top, 14)
                    }
                }.padding(.horizontal, 8).padding(.top, 6).padding(.bottom, 100)
                    // Marking a season's last episode moves the row out of Continue and into Caught up,
                    // the rows below closing the gap, instead of jumping.
                    .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: caughtIDs)
            }.categorySwipe($category).accessibilityIdentifier("glance-content").refreshable { await store.refresh() }
            .onChange(of: category) { _, _ in showAll = false }
            .haptic(.selection, trigger: sortRaw)
    }
    private var heroLabel: String {
        switch sort.wrappedValue { case .recentlyUpdated: "LAST WATCHED"; case .almostDone: "ALMOST DONE"; case .title: "WATCHING" }
    }
    /// A list of cards. Design Lab's compact rows share one card, divided by inset hairlines. A
    /// list/grid switch fades the rows into the new layout.
    private func rows(_ items: [MediaTitle]) -> some View { rowsBody(items).layoutFade(grid) }
    @ViewBuilder private func rowsBody(_ items: [MediaTitle]) -> some View {
        if Studio.on(.glanceRows) && !grid {
            LazyVStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, title in
                    if index > 0 { Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, 76) }
                    ProgressCard(title: title, grid: false)
                }
            }.background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            CollectionLayout(grid: grid, spacing: 8) { ForEach(items) { ProgressCard(title: $0, grid: grid) } }
        }
    }
    /// A show whose current season is fully watched, with nothing aired left to mark.
    private func seasonDone(_ title: MediaTitle) -> Bool {
        guard title.isSeries else { return false }
        guard let card = store.cachedCard(title) ?? (store.diarySource != "server" ? store.localCard(title) : nil),
              card.progress.total > 0 else { return false }
        return card.next == nil && card.progress.watched >= card.progress.total
    }
    /// One side of the list | grid switch: the chosen one sits on the accent tint.
    private var sort: Binding<GlanceSort> {
        Binding(get: { GlanceSort(rawValue: sortRaw) ?? .recentlyUpdated }, set: { sortRaw = $0.rawValue })
    }
    private func order(_ titles: [MediaTitle]) -> [MediaTitle] {
        let chosen = sort.wrappedValue
        let progress = chosen == .almostDone ? Dictionary(uniqueKeysWithValues: titles.map { ($0.id, store.libraryProgress($0)) }) : [:]
        let activity = chosen == .recentlyUpdated ? store.glanceActivity : [:]
        return GlanceOverview.order(titles, sort: chosen, lastActivity: activity, progress: progress)
    }
}

/// Large selections replace the current selection with a single server-sized batch.
struct CollectionBatchPicker: View {
    let titles: [MediaTitle]
    @Binding var selected: Set<String>
    private let limit = CollectionRequest.limit

    var body: some View {
        if titles.count <= limit {
            let ids = Set(titles.map(\.id))
            let clear = !ids.isEmpty && selected == ids
            Button(clear ? "Select none" : "Select all") { selected = clear ? [] : ids }
                .disabled(ids.isEmpty)
        } else {
            Menu("Batches") {
                ForEach(0..<((titles.count + limit - 1) / limit), id: \.self) { index in
                    let first = index * limit
                    let end = min(first + limit, titles.count)
                    Button("Select \(first + 1)–\(end)") {
                        selected = Set(titles[first..<end].map(\.id))
                    }
                }
                Button("Select none") { selected = [] }
            }
        }
    }
}
