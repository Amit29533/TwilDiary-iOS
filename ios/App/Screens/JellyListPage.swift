import SwiftUI
import TwilDiaryCore

/// A list across the libraries: a person's films and shows, a genre or studio, your favourites, or
/// collections. A genre or studio opened from a library's Genres or Studios keeps to that library.
struct JellyListRoute: Hashable {
    enum Kind: String, Hashable { case person, genre, favourites, collections, artist, studio, tag }
    let kind: Kind
    var id: String? = nil
    let name: String
    var library: String? = nil
}

/// One JellyListRoute as a poster grid, with Sort and Unwatched; a person's page starts as the diary's does
/// (cover, name and photo, facts, a few lines about them), then what you have of theirs.
struct JellyListPage: View {
    let route: JellyListRoute
    /// Posters, landscape cards or Canvas, remembered for this list (a genre, a person, favourites).
    @AppStorage private var layout: JellyGridLayout
    /// Sort, order and the watched filter, remembered for this list.
    @AppStorage private var optionsRaw: String
    init(route: JellyListRoute) {
        self.route = route
        let section = "list." + route.kind.rawValue + "." + (route.id ?? (route.kind == .genre ? route.name : "")) + (route.library.map { "." + $0 } ?? "")
        _layout = JellyLayout.storage(section)
        _optionsRaw = AppStorage(wrappedValue: "", JellyBrowseOptions.key(section))
    }
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    private var optionsBinding: Binding<JellyBrowseOptions> {
        Binding(get: { JellyBrowseOptions.decode(optionsRaw) }, set: { optionsRaw = $0.encoded })
    }
    @State private var items: [JellyfinClient.Item] = []
    @State private var person: JellyfinClient.Detail?
    @State private var loading = true
    @State private var failure: String?
    @State private var playing: JellyPlayback?
    /// The same person on TMDB (what they do, and what the server doesn't know), when the server has their id.
    @State private var profile: PersonDetails?
    /// The cover behind a person's header: the first of their titles' with one, kept as the list is sorted.
    @State private var cover: URL?
    @State private var header = CompactHeaderState()
    @Environment(DiaryStore.self) private var store
    /// What the list asks the server for, and how far it has read: the rest comes as you scroll.
    @State private var request: JellyListRequest?
    @State private var fetched = 0
    @State private var total = 0
    @State private var loadingMore = false
    /// Counts each read from the start: a next page asked for before it (another sort chosen
    /// meanwhile) is dropped rather than added to the new list.
    @State private var listRun = 0

    var body: some View {
        Group { if route.kind == .person { personPage } else { listPage } }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { SaveListButton(list: .jellyfin(route), inBar: true) }
            ToolbarItem(placement: .topBarTrailing) { JellyBrowseMenu(options: optionsBinding, layout: $layout) }
        }
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        .task(id: optionsRaw + hiddenRaw) { await load(fresh: true) }
        .steadyCover(item: $playing, onDismiss: { Task { await load(fresh: false) } }) { JellyPlayerView(playback: $0) }
    }

    private var listPage: some View {
        EdgeToEdgeScroll(frosted: true) {
            VStack(alignment: .leading, spacing: 14) {
                if let client = JellySpace.client { list(client) }
            }.padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 110)
        }
        .diaryScreenBackground()
        .jellyFaceLock()
        .jellyPage()
        .navigationTitle(route.name).navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
    }
    @ViewBuilder private func list(_ client: JellyfinClient) -> some View {
        if let failure { RetryNotice(message: failure) { Task { await load(fresh: true) } } }
        else if loading && items.isEmpty { DiaryLoadingPlaceholder(label: "Loading", layout: .posterGrid(columns: 3, rows: 3)) }
        else if items.isEmpty && !loadingMore {
            Text(JellyBrowseOptions.decode(optionsRaw).filtering ? "Nothing matches these filters." : "Nothing here.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        if JellyBrowseOptions.decode(optionsRaw).filtering { JellyFilterChips(options: optionsBinding).padding(.horizontal, 4) }
        JellyGrid(items: items, client: client, playing: $playing, layout: layout) { Task { await loadMore() } }
        if loadingMore { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8) }
    }

    // MARK: A person

    /// The diary's page of them (their whole career, awards, photos, what you've watched), when the server knows their TMDB id.
    private var fullProfile: PersonRoute? {
        person?.ProviderIds?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) }.map { PersonRoute(id: $0) }
    }
    /// As the diary's page of a person (owner's choice, 25 Dec 2026), with their titles here under it.
    private var personPage: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, topInset = geometry.safeAreaInsets.top, facts = personFacts
            let name = ProfileText.line(person?.Name) ?? ProfileText.line(route.name) ?? "Unknown"
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    PersonHero(width: width, topInset: topInset, name: name, identifier: "jellyspace-person",
                               role: profile.flatMap { PersonRole.text(voice: false, department: $0.department, tmdbGender: $0.gender, aniListGender: nil) },
                               place: ProfileFact(id: "jellyspace-person-birthplace", icon: "mappin", label: "Birthplace", value: person?.ProductionLocations?.first ?? profile?.birthplace),
                               onlyFact: facts.count == 1 ? facts.first : nil, header: header) { personPhoto($0, name: name) } cover: { fit in
                        personCover(width: width, topInset: topInset, fit: fit)
                    } below: {
                        // The button it always had (owner's pick over a blue line).
                        if let fullProfile {
                            NavigationLink(value: fullProfile) {
                                Label("Full profile", systemImage: "person.text.rectangle").font(.app(size: 15, weight: .semibold)).lineLimit(1).fixedSize()
                                    .foregroundStyle(HomeStyle.primary).padding(.horizontal, 14).frame(minHeight: 38).background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                                    .padding(.top, 10).padding(.bottom, 3).contentShape(Rectangle())
                            }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-person-profile")
                        }
                    }
                    if facts.count > 1 { PersonFactsCard(facts: facts, width: width - Gap.gutter * 2).padding(.top, 16).frame(maxWidth: .infinity) }
                    VStack(alignment: .leading, spacing: Gap.section) {
                        let bio = person?.Overview.map(JellySpace.plainText) ?? ""
                        if !bio.isEmpty { ProfileAbout(about: PersonAboutText(prose: AttributedString(bio)), biographyID: "jellyspace-person-biography") }
                        if let client = JellySpace.client {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(spacing: 10) {
                                    Text("On your server").shelfHeading()
                                    if total > 0 { CountPill(count: total) }
                                }.accessibilityElement(children: .combine).accessibilityIdentifier("jellyspace-person-titles")
                                list(client)
                            }
                        }
                    }.padding(.horizontal, Gap.gutter).padding(.top, 26)
                }.padding(.bottom, 110)
            }.coordinateSpace(name: "profile-scroll")
                .ignoresSafeArea(.container, edges: .top)
                .scrollEdgeEffectHidden(true, for: .top)
                .background(ThemeStore.current.canvas)
                .overlay(alignment: .top) { FeatheredHeaderBackdrop(state: header, height: topInset).offset(y: -topInset) }
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        PersonCompactName(name: name, state: header) {
                            ZStack { Rectangle().fill(HomeStyle.chip); Image(systemName: "person.fill").font(.system(size: 12)).foregroundStyle(HomeStyle.secondary); JellyImage(url: photoURL(width: 120)) }
                        }
                    }
                }
        }
        .jellyFaceLock()
        .jellyPage()
        .navigationTitle("").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .nativeArtworkPage()
        .task(id: fullProfile?.id) {
            guard let fullProfile, profile == nil else { return }
            let found = try? await store.person(fullProfile.id).person
            guard !Task.isCancelled else { return }
            withAnimation(.smooth) { profile = found }
        }
    }
    private func photoURL(width: Int) -> URL? {
        guard let client = JellySpace.client, let person else { return nil }
        return person.ImageTags?["Primary"].flatMap { JellyfinClient.imageURL(base: client.base, item: person.Id, type: "Primary", tag: $0, width: width) }
    }
    @ViewBuilder private func personPhoto(_ fit: PersonHeroFit, name: String) -> some View {
        let picture = ZStack {
            Rectangle().fill(HomeStyle.card)
            Image(systemName: "person.fill").font(.app(size: 40)).foregroundStyle(HomeStyle.muted)
            JellyImage(url: photoURL(width: 600)).frame(width: fit.photoWidth, height: fit.photoHeight, alignment: .top)
        }.frame(width: fit.photoWidth, height: fit.photoHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(22), style: .continuous))
        if let fullProfile {
            NavigationLink(value: fullProfile) { picture }.buttonStyle(.springPress).accessibilityLabel("Open " + name + "'s profile").accessibilityIdentifier("jellyspace-person-photo")
        } else { picture.accessibilityHidden(true) }
    }
    private func personCover(width: CGFloat, topInset: CGFloat, fit: PersonHeroFit) -> some View {
        ZStack(alignment: .top) {
            if let cover {
                JellyImage(url: cover).frame(width: width, height: TitleCover.artworkHeight(width: width)).clipped()
                PersonCoverShade(width: width, photoTop: topInset + fit.photoTop, fit: fit)
            } else {
                RadialGradient(colors: [ThemeStore.accent.opacity(0.28), .clear], center: .top, startRadius: 0, endRadius: width * 0.9).frame(height: topInset + 320)
            }
        }.frame(width: width, alignment: .top).allowsHitTesting(false).accessibilityHidden(true)
    }
    /// Born, died and age: the server's, else TMDB's.
    private var personFacts: [ProfileFact] {
        func day(_ value: String?) -> String? { ProfileText.line(value).map { String($0.prefix(10)) } }
        let born = day(person?.PremiereDate) ?? profile?.birthday, died = day(person?.EndDate) ?? profile?.deathday
        let end = died.map { DiaryDate.parse($0 + "T00:00:00Z") } ?? store.now
        return [
            ProfileFact(id: "jellyspace-person-birthday", icon: "calendar", label: "Born", value: born.map(ProfileDate.short)),
            ProfileFact(id: "jellyspace-person-deathday", icon: "calendar", label: "Died", value: died.map(ProfileDate.short)),
            ProfileFact(id: "jellyspace-person-age", icon: "person", label: died == nil ? "Age" : "Age at death", value: end.flatMap { ProfileDate.age(birthday: born, until: $0) }.map(String.init))
        ].compactMap { $0 }
    }

    /// `fresh`: another order or filter, shown as it comes. Else (a video closed) the list on the page is
    /// brought up to date where it is.
    private func load(fresh: Bool) async {
        guard let client = JellySpace.client else { return }
        let options = JellyBrowseOptions.decode(optionsRaw)
        // A random list read again is another list: it stays as it was drawn.
        if !fresh, options.sort == .random { return }
        listRun += 1
        loading = true; failure = nil
        defer { if !Task.isCancelled { loading = false } }
        let user = await JellyfinUser.id(client)
        let titles = URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series")
        var extra: [URLQueryItem] = []
        var filters = options.showFilter.map { [$0] } ?? []
        switch route.kind {
        case .person:
            extra = [titles, URLQueryItem(name: "PersonIds", value: route.id)]
            if person == nil, let id = route.id { person = try? await client.detail(id, user: user) }
        // By its id, or (a genre tile, which knows only the name) by name.
        case .genre: extra = [titles, route.id.map { URLQueryItem(name: "GenreIds", value: $0) } ?? URLQueryItem(name: "Genres", value: route.name)]
        case .studio: extra = [titles, URLQueryItem(name: "StudioIds", value: route.id)]
        case .favourites:
            extra = [URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,Episode")]
            filters.append("IsFavorite")
        case .collections: extra = [URLQueryItem(name: "IncludeItemTypes", value: "BoxSet")]
        case .artist: extra = [URLQueryItem(name: "IncludeItemTypes", value: "MusicAlbum"), URLQueryItem(name: "AlbumArtistIds", value: route.id)]
        // A tag: its films, shows and videos (as the Tags row counts them).
        case .tag: extra = [URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,Video"), URLQueryItem(name: "Tags", value: route.name)]
        }
        // From a library's Genres or Studios: that library only.
        if let library = route.library { extra.append(URLQueryItem(name: "ParentId", value: library)) }
        do {
            let hidden = JellyHidden.decode(hiddenRaw)
            // A tag's titles come from every library: those in a library you hid are left out, as in the row.
            var inHiddenLibraries = Set<String>()
            if route.kind == .tag, let index = await JellyIndexStore.index(client: client, user: user) {
                inHiddenLibraries = Set(index.entries.filter { hidden[$0.library] != nil }.map(\.item.Id))
            }
            // The first page now, the rest as you scroll to them (every page used to be fetched in a row,
            // and again after each film played). Read again after playing, it asks once for as many as
            // were shown. A random order is one page: every request shuffles again.
            let next = JellyListRequest(extra: extra, filters: Array(Set(filters)), hiddenLibraries: inHiddenLibraries)
            let page = try await client.itemsPage(next.extra, filters: next.filters, user: user, sort: options.sort,
                                                  ascending: options.isAscending, start: 0, limit: fresh ? 300 : max(300, fetched))
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            items = page.Items.filter { hidden[$0.Id] == nil && !next.hiddenLibraries.contains($0.Id) && seen.insert($0.Id).inserted }
            request = next
            fetched = page.Items.count
            total = options.sort == .random ? fetched : page.TotalRecordCount
            if route.kind == .person, cover == nil, let first = items.first(where: { $0.BackdropImageTags?.isEmpty == false }), let tag = first.BackdropImageTags?.first {
                cover = JellyfinClient.imageURL(base: client.base, item: first.Id, type: "Backdrop", tag: tag, width: 1100)
            }
            // Every title of the first page hidden: the next ones now (with no poster on screen,
            // nothing asked for them and the list said "Nothing here").
            if items.isEmpty, fetched < total {
                loading = false
                await loadMore()
            }
        } catch {
            if !Task.isCancelled { failure = FriendlyError.message(error) }
        }
    }

    /// The next page, as the last poster comes on screen.
    private func loadMore() async {
        guard !loadingMore, !loading, fetched < total, let request, let client = JellySpace.client else { return }
        loadingMore = true
        defer { loadingMore = false }
        let options = JellyBrowseOptions.decode(optionsRaw)
        let run = listRun
        let user = await JellyfinUser.id(client)
        let hidden = JellyHidden.decode(hiddenRaw)
        // Pages until one adds something to show (a page of only hidden titles added nothing, and with no
        // new last poster to come on screen the list stopped there).
        while fetched < total {
            guard let page = try? await client.itemsPage(request.extra, filters: request.filters, user: user, sort: options.sort,
                                                         ascending: options.isAscending, start: fetched),
                  !Task.isCancelled, run == listRun else { return }
            fetched += page.Items.count
            total = page.Items.isEmpty ? fetched : page.TotalRecordCount
            let known = Set(items.map(\.Id))
            let added = page.Items.filter { hidden[$0.Id] == nil && !request.hiddenLibraries.contains($0.Id) && !known.contains($0.Id) }
            items += added
            if !added.isEmpty { return }
        }
    }
}

/// What a JellySpace list asks the server for (kept for its next pages).
private struct JellyListRequest {
    let extra: [URLQueryItem]
    let filters: [String]
    let hiddenLibraries: Set<String>
}
