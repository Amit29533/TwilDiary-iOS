import SwiftUI
import TwilDiaryCore

struct SearchTagsShelf: View {
    let shows: [CatalogItem]
    let animeFirst: Bool
    @Environment(DiaryStore.self) private var store
    /// Grows as the tags' own text does (iPhone's largest sizes left wide gaps between the rows).
    static var tagRowHeight: CGFloat { 44 * max(1, TextScale.current) }
    @State private var popular: [SearchBrowseTag] = []
    @State private var loadedKeys: [String] = []
    private static var kept: [[String]: [SearchBrowseTag]] = [:]
    init(shows: [CatalogItem], animeFirst: Bool) {
        self.shows = shows; self.animeFirst = animeFirst
        let keys = shows.prefix(5).map(\.key)
        if let saved = Self.kept[keys] { _popular = State(initialValue: saved); _loadedKeys = State(initialValue: keys) }
    }

    private var tags: [SearchBrowseTag] {
        let names = Set(popular.map(\.id))
        return popular + SearchBrowseTag.suggestions.filter { !names.contains($0.id) }
    }

    /// The suggested tags: fixed lists only, so nothing in view changes when the trending tags
    /// arrive (they're kept apart at the strip's end).
    private var featured: [SearchBrowseTag] {
        let anime = SearchBrowseTag.animeSuggestions.filter { anime in
            !SearchBrowseTag.suggestions.prefix(16).contains { $0.name.caseInsensitiveCompare(anime.name) == .orderedSame }
        }
        let curated = Array(SearchBrowseTag.suggestions.prefix(8))
        return animeFirst ? Array(anime.prefix(12)) + curated : curated + Array(anime.prefix(8))
    }

    /// The one strip under the heading (owner's call, no subheadings): the suggested tags, then the
    /// tags from trending titles at the end, where they arrive out of sight (no loading row, and
    /// nothing in view moves when they come). A tag in both shows once.
    private var strip: [SearchBrowseTag] {
        let shown = featured
        let trending = popular.prefix(6).filter { tag in
            !shown.contains { $0.id == tag.id || $0.name.caseInsensitiveCompare(tag.name) == .orderedSame }
        }
        return shown + trending
    }

    var body: some View {
        let keys = shows.prefix(5).map(\.key)
        VStack(alignment: .leading, spacing: 8) {
            SearchBrowseHeading(shelf: .tags, destination: .tags(tags, artwork: ExploreBrowseHeader.artwork(in: shows)))
            ScrollView(.horizontal) {
                let rows = Array(repeating: GridItem(.fixed(Self.tagRowHeight), spacing: 4, alignment: .leading), count: 2)
                LazyHGrid(rows: rows, alignment: .top, spacing: 8) {
                    ForEach(strip) { SearchTagLink(tag: $0) }
                }.padding(.horizontal, 14)
            }.padding(.horizontal, -14).scrollIndicators(.hidden)
        }.task(id: keys) {
            guard !keys.isEmpty, keys != loadedKeys else { return }
            if let saved = Self.kept[keys] { popular = saved; loadedKeys = keys; return }
            let found = await SearchBrowseTag.popular(from: shows, store: store)
            guard !Task.isCancelled else { return }
            popular = found
            loadedKeys = keys
            if Self.kept.count >= 8 { Self.kept.removeAll() }
            Self.kept[keys] = found
        }
    }
}

struct SearchTagsPage: View {
    let tags: [SearchBrowseTag]
    let artwork: String?
    @Environment(DiaryStore.self) private var store
    @State private var text = ""
    @State private var anime = false
    @State private var animeTags: [SearchBrowseTag] = SearchBrowseTag.animeSuggestions
    @State private var animeTagLimit = 60
    @State private var loadedAnime = false
    @State private var animeFailure: String?
    @State private var matches: [SearchBrowseTag] = []
    @State private var completed: String?
    @State private var failure: String?
    private var query: String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }
    private var animeMatches: [SearchBrowseTag] {
        query.isEmpty ? animeTags : animeTags.filter { $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        ExploreBrowsePage(title: "Find tags", symbol: "tag", artwork: artwork) {
            VStack(alignment: .leading, spacing: 12) {
                SearchField(placeholder: "Find tags", text: $text, label: "Find tags")
                SearchBrowseFilterStrip {
                    Menu {
                        Picker("Catalog", selection: $anime) {
                            Text("Film and TV · TMDB").tag(false)
                            Text("Anime · AniList").tag(true)
                        }
                    } label: {
                        ExplorePill(label: anime ? "Anime · AniList" : "Film and TV · TMDB", icon: "tag", tinted: anime)
                    }.accessibilityIdentifier("search-tag-catalog")
                }
                if anime {
                    InlineFlowLayout { ForEach(animeMatches.prefix(animeTagLimit)) { SearchTagLink(tag: $0) } }
                    if let animeFailure {
                        RetryNotice(message: animeFailure) { Task { await loadAnimeTags() } }
                    } else if loadedAnime, animeMatches.isEmpty {
                        Text("No anime tags match “\(query)”.").font(.app(size: 15)).foregroundStyle(.secondary)
                    } else if animeMatches.count > animeTagLimit {
                        Button("Show more tags") { animeTagLimit += 60 }
                            .font(.app(size: 17, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                            .cardSurface(14).foregroundStyle(ThemeStore.accent).buttonStyle(.springPress)
                    }
                } else if query.count < 2 {
                    InlineFlowLayout { ForEach(tags) { SearchTagLink(tag: $0) } }
                } else if completed != query {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel("Finding tags")
                } else if let failure {
                    RetryNotice(message: failure) { Task { await find(query) } }
                } else if matches.isEmpty {
                    Text("No tags match “\(query)”.").font(.app(size: 15)).foregroundStyle(.secondary)
                } else {
                    InlineFlowLayout { ForEach(matches) { SearchTagLink(tag: $0) } }
                }
            }.padding(14)
        }.scrollDismissesKeyboard(.interactively)
            .task(id: anime ? "" : query) {
                guard !anime, query.count >= 2, completed != query else { return }
                let requested = query
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                await find(requested)
            }
            .task(id: anime) {
                if anime && !loadedAnime { await loadAnimeTags() }
            }
    }

    private func loadAnimeTags() async {
        animeFailure = nil
        do {
            let names = store.isPreview ? SearchBrowseTag.animeSuggestions.map(\.name)
                : try await AniListClient.shared.searchBrowseTags()
            try Task.checkCancellation()
            animeTags = names.map { SearchBrowseTag(name: $0, anilist: true) }
            loadedAnime = true
        } catch is CancellationError { }
        catch { if !Task.isCancelled { animeFailure = FriendlyError.message(error) } }
    }

    private func find(_ requested: String) async {
        guard requested == query else { return }
        completed = nil; failure = nil
        do {
            let found = try await SearchBrowseTag.find(requested, store: store)
            guard !Task.isCancelled, requested == query else { return }
            matches = found; completed = requested
        } catch {
            guard !Task.isCancelled, requested == query else { return }
            failure = FriendlyError.message(error); completed = requested
        }
    }
}

private struct SearchTagLink: View {
    let tag: SearchBrowseTag

    var body: some View {
        SearchLink(value: SearchBrowseRoute.tag(tag)) {
            HStack(spacing: 6) {
                Text(tag.emoji).accessibilityHidden(true)
                Text(tag.name.prefix(1).uppercased() + tag.name.dropFirst()).lineLimit(1)
                if tag.anilist {
                    Image(systemName: "sparkles").font(.app(size: 11)).foregroundStyle(ThemeStore.accent)
                        .accessibilityLabel("Anime")
                }
            }.font(.app(size: 15, weight: .medium)).foregroundStyle(HomeStyle.primary)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(HomeStyle.round, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.springPress).accessibilityIdentifier("search-tag-" + tag.id)
    }
}

struct SearchTagTitlesPage: View {
    let tag: SearchBrowseTag
    @Environment(DiaryStore.self) private var store
    @State private var category: SearchBrowseCategory?
    @State private var failure: String?

    var body: some View {
        if let category {
            SearchBrowseTitlesPage(category: category, store: store, tag: tag)
        } else {
            ExploreBrowsePage(title: tag.displayName ?? tag.name.capitalizedTag, symbol: "tag", emoji: tag.emoji, subtitle: "Tag") {
                VStack(alignment: .leading, spacing: 14) {
                    if let failure {
                        RetryNotice(message: failure) { Task { await load() } }.padding(.horizontal, 14)
                    } else {
                        DiaryLoadingPlaceholder(label: "Finding tag", layout: .posterGrid(columns: 3, rows: 2)).padding(.horizontal, 14)
                    }
                }.padding(.top, 14)
            }
                .task { await load() }
        }
    }

    private func load() async {
        failure = nil
        do { category = try await tag.resolve(store: store) }
        catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

struct SearchAnimeTagTitlesPage: View {
    @PosterSizing private var posterSize
    let tag: SearchBrowseTag
    var fromTopic = false
    @Environment(DiaryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    private enum Order: String, CaseIterable, Identifiable {
        case popular = "POPULARITY_DESC", rating = "SCORE_DESC", newest = "START_DATE_DESC"
        var id: Self { self }
        var label: String {
            switch self { case .popular: "Popular"; case .rating: "Highest rated"; case .newest: "Newest" }
        }
    }
    private struct Filters: Hashable {
        var order = Order.popular
        var minimum: Int?
        var period: Int?
    }
    @State private var filters = Filters()
    @State private var requested: Filters?
    @State private var items: [AniAppearance] = []
    @State private var page = 0
    @State private var hasNext = false
    @State private var requestID: UUID?
    @State private var failure: String?

    var body: some View {
        ExploreBrowsePage(title: tag.displayName ?? tag.name.capitalizedTag, symbol: "sparkles",
                          emoji: fromTopic ? nil : tag.emoji,
                          subtitle: AniListClient.browseGenres.contains(tag.name) ? "Anime genre" : "Anime tag",
                          artwork: items.lazy.compactMap(\.banner).first ?? items.lazy.compactMap(\.cover).first) {
            VStack(alignment: .leading, spacing: 14) {
                filterStrip
                if requested != filters || requestID != nil && items.isEmpty {
                    DiaryLoadingPlaceholder(label: "Loading anime", layout: .posterGrid(columns: 3, rows: 2))
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                              count: typeSize.isAccessibilitySize ? 2 : posterSize.columns), spacing: Gap.gridRow) {
                        ForEach(items) { item in
                            AnimeAppearanceButton(appearance: item) {
                                VStack(alignment: .leading, spacing: 0) {
                                    Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                                        .overlay { Artwork(path: item.cover, title: item.title) }
                                        .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                                        .overlay(alignment: Studio.badgeCorner(.topLeading)) {
                                            if let rating = item.rating, rating > 0 { PosterScoreBadge(score: rating) }
                                        }
                                    PosterCaption(name: item.title, detail: item.year.map(String.init) ?? " ")
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.springPress)
                        }
                    }
                    if let failure {
                        RetryNotice(message: failure) { Task { await load(filters, page: page + 1) } }
                    } else if hasNext {
                        ScrollLoadTrigger(token: page, loading: requestID != nil) {
                            Task { await load(filters, page: page + 1) }
                        }
                    } else if items.isEmpty {
                        ContentUnavailableView("No anime found", systemImage: "film")
                    }
                }
            }.padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 46)
        }
            .task(id: filters) {
                if requested != filters || page == 0 && failure == nil { await load(filters, page: 1) }
            }
    }

    private var filterStrip: some View {
        SearchBrowseFilterStrip {
            Menu {
                Picker("Sort", selection: $filters.order) {
                    ForEach(Order.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                ExplorePill(label: filters.order.label, icon: "arrow.up.arrow.down", tinted: filters.order != .popular)
            }
            Menu {
                Picker("Rating", selection: $filters.minimum) {
                    Text("Any rating").tag(nil as Int?)
                    ForEach(5...9, id: \.self) { Text("\($0)+").tag(Optional($0)) }
                }
            } label: {
                ExplorePill(label: filters.minimum.map { "\($0)+" } ?? "Rating", icon: "star", tinted: filters.minimum != nil)
            }
            Menu {
                Picker("Period", selection: $filters.period) {
                    Text("Any period").tag(nil as Int?)
                    ForEach(Array(stride(from: Calendar.current.component(.year, from: .now) / 10 * 10,
                                         through: 1960, by: -10)), id: \.self) { Text("\($0)s").tag(Optional($0)) }
                }
            } label: {
                ExplorePill(label: filters.period.map { "\($0)s" } ?? "Period", icon: "calendar", tinted: filters.period != nil)
            }
            if filters != Filters() {
                Button("Reset") { filters = Filters() }
                    .font(.app(size: 15, weight: .semibold)).tint(ThemeStore.accent).frame(minHeight: 44)
            }
        }
    }

    private func load(_ selection: Filters, page number: Int) async {
        guard selection == filters, number == 1 || requestID == nil && page + 1 == number && requested == selection else { return }
        let id = UUID()
        requestID = id
        if number == 1 { items = []; page = 0; hasNext = false; requested = selection }
        failure = nil
        defer { if id == requestID { requestID = nil } }
        do {
            #if DEBUG
            if store.isPreview {
                items = AniListPreview.detail(2).appearances
                page = number
                hasNext = false
                return
            }
            #endif
            let result = try await AniListClient.shared.browseTag(tag.name, page: number, sort: selection.order.rawValue,
                                                                 minimum: selection.minimum, period: selection.period)
            guard !Task.isCancelled, id == requestID, selection == filters else { return }
            var ids = Set(items.map(\.id))
            items += result.items.filter { ids.insert($0.id).inserted }
            page = number
            hasNext = result.hasNext
        } catch {
            if !Task.isCancelled, id == requestID, selection == filters { failure = FriendlyError.message(error) }
        }
    }
}

struct SearchThemesShelf: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let largeType = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 8) {
            SearchBrowseHeading(shelf: .themes, icon: "square.grid.2x2")
            ScrollView(.horizontal) {
                LazyHStack(spacing: Gap.item) {
                    ForEach(SearchBrowseTheme.allCases) { theme in
                        SearchThemeCard(theme: theme)
                            .containerRelativeFrame(.horizontal) { @Sendable [largeType] width, _ in
                                largeType ? min(280, width * 0.8) : min(194, width * 0.39)
                            }
                    }
                }.padding(.horizontal, 14)
            }.scrollIndicators(.hidden).padding(.horizontal, -14)
        }
    }
}

struct SearchThemesGrid: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ExploreBrowsePage(title: SearchBrowseShelf.themes.title, symbol: SearchBrowseShelf.themes.browseSymbol) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2),
                      spacing: 12) {
                ForEach(SearchBrowseTheme.allCases) { SearchThemeCard(theme: $0) }
            }.padding(14).padding(.bottom, 32)
        }
    }
}

private struct SearchThemeCard: View {
    let theme: SearchBrowseTheme

    var body: some View {
        SearchCategoryLink(category: theme.category, destination: .theme(theme),
                           identifier: "search-theme-" + theme.rawValue)
    }
}

/// Popular actors and directors in one row: its heading is the switch between them (owner, 25 Dec 2026; they were two).
struct SearchPeopleShelf: View {
    @Environment(DiaryStore.self) private var store
    @State private var shelf: SearchBrowseShelf
    @State private var popular: [SearchBrowseShelf: [SearchBrowsePerson]]
    @State private var loaded: [SearchBrowseShelf: UUID]
    /// The one looked at last and what was read, while the app is open.
    private static var chosen = SearchBrowseShelf.actors
    private static var kept: [SearchBrowseShelf: (revision: UUID, people: [SearchBrowsePerson])] = [:]
    init() {
        _shelf = State(initialValue: Self.chosen)
        _popular = State(initialValue: Self.kept.mapValues(\.people))
        _loaded = State(initialValue: Self.kept.mapValues(\.revision))
    }

    private var people: [SearchBrowsePerson] {
        let found = popular[shelf] ?? [], ids = Set(found.map(\.id))
        return found + SearchBrowsePerson.selections(for: shelf).filter { !ids.contains($0.id) }.prefix(max(0, 12 - found.count))
    }
    private struct Read: Equatable { let shelf: SearchBrowseShelf; let revision: UUID }

    var body: some View {
        let people = people
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                name(.actors, "Actors")
                name(.directors, "Directors")
                Spacer(minLength: 0)
                SectionMoreLink(label: "See all " + shelf.title, value: SearchBrowseRoute.people(shelf, people), identifier: "search-browse-more-" + shelf.rawValue)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Gap.item) {
                    ForEach(people.prefix(12)) { person in
                        SearchBrowsePersonLink(person: person, nameOnly: true)
                            .containerRelativeFrame(.horizontal) { @Sendable width, _ in min(130, width * 0.27) }
                    }
                }.padding(.horizontal, 14)
            }.padding(.horizontal, -14).scrollIndicators(.hidden)
                // Each from its own first person.
                .id(shelf).transition(.opacity)
        }.task(id: Read(shelf: shelf, revision: store.discoveryRevision)) {
            let revision = store.discoveryRevision, shelf = shelf
            guard revision != loaded[shelf] else { return }
            popular[shelf] = []
            if let result = try? await SearchBrowsePerson.popular(for: shelf, store: store),
               !Task.isCancelled, revision == store.discoveryRevision {
                var seen = Set<Int>()
                let found = result.people.filter { seen.insert($0.id).inserted }
                popular[shelf] = found
                loaded[shelf] = revision
                Self.kept[shelf] = (revision, found)
            }
        }
    }
    private func name(_ choice: SearchBrowseShelf, _ title: String) -> some View {
        Button { withAnimation(.smooth(duration: 0.25)) { shelf = choice; Self.chosen = choice } } label: {
            Text(title).font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(shelf == choice ? HomeStyle.primary : HomeStyle.secondary.opacity(0.65))
                .lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(shelf == choice ? [.isHeader, .isSelected] : .isHeader).accessibilityIdentifier("search-people-" + choice.rawValue)
    }
}

struct SearchPeopleGrid: View {
    let shelf: SearchBrowseShelf
    let people: [SearchBrowsePerson]
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(DiaryStore.self) private var store
    @State private var online: [SearchBrowsePerson] = []
    @State private var nextPage: Int? = 1
    @State private var loading = false
    @State private var failure: String?
    @State private var alphabetical = false
    @State private var text = ""

    private var matching: [SearchBrowsePerson] {
        var seen = Set<Int>()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = people + online + SearchBrowsePerson.selections(for: shelf)
        let entries = source.filter {
            seen.insert($0.id).inserted && (query.isEmpty || $0.name.localizedStandardContains(query))
        }
        return alphabetical ? entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : entries
    }

    var body: some View {
        ExploreBrowsePage(title: shelf.title, symbol: shelf.browseSymbol, artwork: matching.lazy.compactMap(\.image).first) {
            VStack(alignment: .leading, spacing: 12) {
                SearchField(placeholder: "Filter by name", text: $text, label: "Filter by name")
                SearchBrowseFilterStrip {
                    Menu {
                        Picker("Order", selection: $alphabetical) {
                            Text("Popular").tag(false)
                            Text("Name A–Z").tag(true)
                        }
                    } label: {
                        ExplorePill(label: alphabetical ? "Name A–Z" : "Popular",
                                    icon: "arrow.up.arrow.down", tinted: alphabetical)
                    }
                }
                if matching.isEmpty {
                    ContentUnavailableView("No matching names", systemImage: "person")
                } else {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                              count: typeSize.isAccessibilitySize ? 2 : 3), spacing: Gap.gridRow) {
                        ForEach(matching) { SearchBrowsePersonLink(person: $0) }
                    }
                }
                if loading {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 44).accessibilityLabel("Loading more people")
                } else if let failure {
                    RetryNotice(message: failure) { Task { await loadMore() } }
                } else if nextPage != nil {
                    Button("Load more") { Task { await loadMore() } }
                        .font(.app(size: 17, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                        .cardSurface(14).foregroundStyle(ThemeStore.accent).buttonStyle(.springPress)
                        .accessibilityIdentifier("search-browse-more-people")
                }
            }.padding(14).padding(.bottom, 32)
        }.scrollDismissesKeyboard(.interactively)
            .task { if nextPage == 1 && failure == nil { await loadMore(initial: true) } }
    }

    private func loadMore(initial: Bool = false) async {
        guard nextPage != nil, !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        // A few pages often contain only actors. Bound each request from the Directors screen.
        let limit = initial || shelf == .actors ? 1 : 4
        do {
            var seen = Set(online.map(\.id))
            for _ in 0..<limit {
                guard let page = nextPage else { break }
                let reply = try await SearchBrowsePerson.popular(for: shelf, page: page, store: store)
                try Task.checkCancellation()
                let new = reply.people.filter { seen.insert($0.id).inserted }
                online += new
                nextPage = reply.next
                if !new.isEmpty { break }
            }
        } catch is CancellationError { }
        catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

private struct SearchBrowsePersonLink: View {
    let person: SearchBrowsePerson
    /// Search's own row: the whole name, on two lines when it needs them. (The full page has Known for too.)
    var nameOnly = false
    @Environment(DiaryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var image: String?
    private static var photos: [Int: String] = [:]
    init(person: SearchBrowsePerson, nameOnly: Bool = false) {
        self.person = person
        self.nameOnly = nameOnly
        _image = State(initialValue: Self.photos[person.id])
    }

    var body: some View {
        SearchLink(value: PersonRoute(id: person.id)) {
            VStack(spacing: 6) {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { Artwork(path: person.image ?? image, title: person.name, alignment: .top) }
                    .clipShape(Circle())
                // Two lines kept for the name and two for Known for, on every card: the shelf grew
                // when the popular people (with Known for) replaced the first picks, and its height
                // changed as taller cards scrolled into view.
                if typeSize.isAccessibilitySize {
                    ProfileCardCaption(title: person.name).multilineTextAlignment(.center)
                } else if nameOnly {
                    Text(person.name).font(.app(size: 14, weight: .semibold)).foregroundStyle(Color.primary)
                        .lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                } else {
                    Text(person.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(Color.primary)
                        .lineLimit(1).multilineTextAlignment(.center)
                    Text(person.knownFor ?? " ").font(.app(size: 13)).foregroundStyle(.secondary)
                        .lineLimit(1).multilineTextAlignment(.center)
                        .accessibilityLabel(person.knownFor.map { "Known for " + $0 } ?? "")
                        .accessibilityHidden(person.knownFor == nil)
                }
            }.frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.springPress)
            .preference(key: BrowseCoverPreference.self, value: person.image ?? image)
            .task {
                guard person.image == nil, image == nil, !store.isPreview, let token = TMDBDirect.token(store) else { return }
                if let reply = try? await TMDBDirect.object("person/\(person.id)", query: [:], token: token), !Task.isCancelled {
                    image = CatalogTools.image(reply["profile_path"] as? String, size: "w185")
                    if let image { Self.photos[person.id] = image }
                }
            }
    }
}
