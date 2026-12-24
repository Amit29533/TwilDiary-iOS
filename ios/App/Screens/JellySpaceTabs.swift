import SwiftUI
import TwilDiaryCore

/// One library's own page (from its tile in Library): its picks, genres and newest, and the way to
/// everything in it.
struct JellyLibraryRoute: Hashable { let library: JellyfinLibrary }
/// Every genre, as tiles: one library's, or the whole server's.
struct JellyGenresRoute: Hashable { var library: JellyfinLibrary? = nil }

// MARK: Library

/// JellySpace's Library tab: every library with how much it holds, in My Media's order; then
/// collections, genres and tags.
struct JellyLibraryTab: View {
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @AppStorage(JellyPrefs.mediaOrderKey) private var mediaOrderRaw = ""
    @AppStorage("jellyspace.userID") private var watchingAs = ""
    @AppStorage("jellyspace.account.user") private var signedInAs = ""
    @State private var libraries = JellyHomeCache.libraries
    @State private var counts = JellyHomeCache.counts
    @State private var newest = JellyHomeCache.latest
    @State private var collections: [JellyfinClient.Item] = []
    @State private var tags: [JellyTagCircle] = []
    @State private var failure: String?
    @State private var playing: JellyPlayback?

    private var picks: JellyPickStore { .shared }
    private var shown: [JellyfinLibrary] {
        let hidden = JellyHidden.decode(hiddenRaw)
        return JellyMediaOrder.sorted(libraries.filter { hidden[$0.id] == nil }, mediaOrderRaw)
    }

    var body: some View {
        JellyTabScroll(tab: .jellyLibrary) {
            VStack(alignment: .leading, spacing: 22) {
                if let client = JellySpace.client {
                    if let failure, libraries.isEmpty { RetryNotice(message: failure) { Task { await load() } } }
                    else if libraries.isEmpty { DiaryLoadingPlaceholder(height: 240, label: "Loading") }
                    JellyTwoColumns {
                        ForEach(shown) { library in tile(library, client: client) }
                    }
                    let sets = visible(collections)
                    if !sets.isEmpty {
                        JellyPosterRow(title: "Collections", items: sets, client: client, playing: $playing, more: JellyListRoute(kind: .collections, name: "Collections"))
                    }
                    if !picks.home.genres.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            JellyRowHeading(title: "Genres") {
                                SectionMoreLink(label: "View all genres", value: JellyGenresRoute(), identifier: "jellyspace-more-genres")
                            }
                            JellyGenreTiles(tiles: Array(picks.home.genres.prefix(4)), client: client)
                        }
                    }
                    if !tags.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            JellyRowHeading(title: "Tags")
                            InlineFlowLayout(spacing: 8, rowSpacing: 8) {
                                ForEach(tags) { tag in
                                    NavigationLink(value: JellyListRoute(kind: .tag, id: tag.id, name: tag.name)) { JellyChip(text: Text(tag.title)) }
                                        .buttonStyle(.springPress)
                                        .accessibilityLabel(tag.name + ", " + tag.count.counted("title", "titles"))
                                        .accessibilityIdentifier("jellyspace-library-tag-" + tag.id)
                                }
                            }
                        }
                    }
                } else { JellyConnectRow() }
            }.padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 110)
        }
        .diaryScreenBackground()
        .jellyTabTitle("Library")
        .jellyFaceLock().jellyPicks()
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        .task(id: watchingAs + "|" + signedInAs + "|\(JellyServers.shared.turn)|\(JellyRoute.shared.away)") { await load() }
        .task(id: hiddenRaw + String(JellyIndexStore.Signal.shared.count)) { await loadTags() }
        .refreshable { await load() }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }

    @ViewBuilder private func tile(_ library: JellyfinLibrary, client: JellyfinClient) -> some View {
        let pictured = library.type == "movies" || library.type == "tvshows"
        let cover = pictured ? ((picks.libraries[library.id]?.top?.items ?? []) + (newest[library.id] ?? [])).first { !($0.BackdropImageTags ?? []).isEmpty } : nil
        let face = JellyPictureTile(title: library.name, detail: count(library), item: cover, symbol: JellySpace.symbol(library.type), client: client)
        Group {
            if JellyDiscover.holdsVideo(library) {
                NavigationLink(value: JellyLibraryRoute(library: library)) { face }
            } else {
                NavigationLink(value: JellyFolderRoute(id: library.id, name: library.name, kind: "CollectionFolder", type: library.type)) { face }
            }
        }
        .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-library-tile-" + library.id)
        .contextMenu { Button("Hide library", systemImage: "eye.slash") { JellyHidden.hide(library.id, name: library.name) } }
    }
    private func count(_ library: JellyfinLibrary) -> String? {
        guard let count = counts[library.id] else { return nil }
        return library.type == "music" ? count.counted("album", "albums") : count.formatted()
    }
    private func visible(_ items: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = JellyHidden.decode(hiddenRaw)
        return items.filter { hidden[$0.Id] == nil && !JellyServerEdits.shared.isDeleted($0) }
    }

    private func load() async {
        guard let client = JellySpace.client else { return }
        let user = await JellyfinUser.id(client)
        do {
            let found = try await client.libraries(user: user)
            guard !Task.isCancelled else { return }
            failure = nil
            if found != libraries { libraries = found }
        } catch {
            if !Task.isCancelled { failure = FriendlyError.message(error) }
            return
        }
        let all = libraries, missing = all.filter { newest[$0.id] == nil && ["movies", "tvshows"].contains($0.type ?? "") }
        async let sets = client.collections(user: user)
        let found = await withTaskGroup(of: (String, Int?).self) { group in
            for library in all { group.addTask { (library.id, try? await client.libraryCount(library.id, type: library.type, user: user)) } }
            var found: [String: Int] = [:]
            for await (id, count) in group { if let count { found[id] = count } }
            return found
        }
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.25)) { counts.merge(found) { $1 } }
        JellyHomeCache.counts = counts
        if let sets = try? await sets, !Task.isCancelled { withAnimation(.smooth(duration: 0.25)) { collections = sets } }
        guard let user else { return }
        for library in missing {
            if let items = try? await client.latest(in: library.id, user: user), !Task.isCancelled { newest[library.id] = items }
        }
    }
    private func loadTags() async {
        guard let client = JellySpace.client, let index = await JellyIndexStore.index(client: client, user: JellyfinUser.id(client)) else { return }
        let hidden = Set(JellyHidden.decode(hiddenRaw).keys)
        let found = await Task.detached(priority: .utility) { JellyTagCircle.circles(in: index, hidden: hidden, limit: 24) }.value
        guard !Task.isCancelled, found.map(\.id) != tags.map(\.id) else { return }
        withAnimation(.smooth(duration: 0.25)) { tags = found }
    }
}

/// Before a server is connected: the servers on this Wi-Fi, or an address typed in.
struct JellyConnectRow: View {
    @State private var adding = false
    var body: some View {
        Button { adding = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "server.rack").font(.app(size: 18, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                Text("Connect Jellyfin").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.app(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }.padding(.horizontal, 14).frame(minHeight: 50).diaryPanel(padding: 0, radius: 14).contentShape(Rectangle())
        }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-connect")
            .sheet(isPresented: $adding) { JellyAddServerSheet() }
    }
}

// MARK: One library's page

/// A library's rows: on Home behind its chip, or on a page of their own (`pushed`, whose bar already
/// has the name). A film or show library's come from your diary; any other's from its names, folders
/// and dates.
struct JellyLibraryHome: View {
    let library: JellyfinLibrary
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    var pushed = false
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @State private var newest: [JellyfinClient.Item] = []
    @State private var total: Int?
    @State private var themes: [JellyTheme] = []
    @State private var loaded = false
    @State private var failure: String?

    private var picks: JellyPicks? { JellyPickStore.shared.libraries[library.id] }
    private var grid: JellyFolderRoute { JellyFolderRoute(id: library.id, name: library.name, kind: "CollectionFolder", type: library.type) }
    /// Films and shows Jellyfin knows: their rows are picked from the diary.
    private var known: Bool { library.type == "movies" || library.type == "tvshows" }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // (Its own page has the name in the bar, and starts with its rows: "17 unwatched · All 17" on a line
            // of its own looked odd there, owner's screenshots. Recently added's › opens everything.)
            if !pushed {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(library.name).font(.app(size: 28, weight: .bold)).tracking(-0.4).foregroundStyle(HomeStyle.primary).lineLimit(1).minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    NavigationLink(value: grid) {
                        HStack(spacing: 4) {
                            Text("All" + (total.map { " " + $0.formatted() } ?? "")).contentTransition(.numericText())
                            Image(systemName: "chevron.right").font(.app(size: 12, weight: .bold))
                        }.font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText).frame(minHeight: 36).contentShape(Rectangle())
                    }.buttonStyle(.springPress).accessibilityLabel("Everything in " + library.name).accessibilityIdentifier("jellyspace-all-" + library.id)
                }.padding(.bottom, -8)
            }
            if let failure { RetryNotice(message: failure) { Task { await load() } } }
            if known, let picks {
                if let top = picks.top { JellyPickRowView(row: top, title: "Top picks in " + library.name, client: client, playing: $playing) }
                if let planned = picks.planned { JellyPickRowView(row: planned, client: client, playing: $playing) }
                if let because = picks.because { JellyPickRowView(row: because, client: client, playing: $playing) }
                if !picks.genres.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        JellyRowHeading(title: "Genres") {
                            SectionMoreLink(label: "View all genres", value: JellyGenresRoute(library: library), identifier: "jellyspace-more-genres-" + library.id)
                        }
                        JellyGenreTiles(tiles: Array(picks.genres.prefix(4)), client: client, library: library.id)
                    }
                }
                if library.type == "movies", let short = picks.short {
                    JellyPickRowView(row: short, client: client, playing: $playing, lines: JellyRowLines.lengths(short.items))
                }
                if library.type == "tvshows", let almost = picks.almost {
                    JellyPickRowView(row: almost, client: client, playing: $playing, lines: JellyRowLines.seasons(almost.items))
                }
            }
            if !themes.isEmpty {
                ForEach(themes) { theme in
                    let items = visible(theme.items)
                    if items.count >= 3 || theme.id == "folder-keep" && !items.isEmpty {
                        JellyPosterRow(title: theme.title, items: items, client: client, playing: $playing,
                                       more: JellyShelfRoute(title: theme.title, ids: (theme.all.isEmpty ? theme.items : theme.all).map(\.Id)))
                    }
                }
            }
            let recent = visible(newest)
            if !recent.isEmpty {
                JellyPosterRow(title: "Recently added", items: recent, client: client, playing: $playing, more: grid)
            } else if !loaded { DiaryLoadingPlaceholder(height: 220, label: "Loading") }
            else if failure == nil, picks?.top == nil, themes.isEmpty { Text("Nothing in here yet.").font(.subheadline).foregroundStyle(.secondary) }
        }
        .task(id: library.id + String(JellyIndexStore.Signal.shared.count)) { await load() }
        .onChange(of: playing?.id) { _, now in if now == nil { Task { await load() } } }
    }
    private func visible(_ items: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = JellyHidden.decode(hiddenRaw)
        return items.filter { hidden[$0.Id] == nil && !JellyServerEdits.shared.isDeleted($0) }
    }

    private func load() async {
        if newest.isEmpty { newest = JellyHomeCache.latest[library.id] ?? [] }
        if total == nil { total = JellyHomeCache.counts[library.id] }
        defer { if !Task.isCancelled { loaded = true } }
        guard let user = await JellyfinUser.id(client) else { return }
        let id = library.id
        async let all = pushed ? nil : client.libraryCount(id, type: library.type, user: user)
        do {
            let items = try await client.latest(in: id, user: user)
            guard !Task.isCancelled else { return }
            failure = nil
            withAnimation(.smooth(duration: 0.25)) { newest = items }
        } catch {
            if !Task.isCancelled, newest.isEmpty { failure = FriendlyError.message(error) }
        }
        let nowAll = try? await all
        guard !Task.isCancelled else { return }
        if let nowAll { withAnimation(.smooth(duration: 0.25)) { total = nowAll }; JellyHomeCache.counts[id] = nowAll }
        guard let index = await JellyIndexStore.index(client: client, user: user) else { return }
        // (Your own videos in a library set up as films too: Jellyfin knows none of them, so the diary has no
        // rows for it, and only Recently added was left.)
        let known = known, name = library.name
        let found = await Task.detached(priority: .utility) {
            known && !JellyRecommender.isOwn(id, in: index) ? [] : JellyRecommender.folder(id, name: name, in: index)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.25)) { themes = found }
    }
}

struct JellyLibraryPage: View {
    let route: JellyLibraryRoute
    @State private var playing: JellyPlayback?
    var body: some View {
        EdgeToEdgeScroll(frosted: true) {
            Group {
                if let client = JellySpace.client { JellyLibraryHome(library: route.library, client: client, playing: $playing, pushed: true) }
            }.padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 110)
        }
        .diaryScreenBackground()
        .jellyFaceLock().jellyPage().jellyPicks()
        .navigationTitle(route.library.name).navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }
}

/// Every genre as a picture tile, the ones you like most first.
struct JellyGenresPage: View {
    let route: JellyGenresRoute
    var body: some View {
        let store = JellyPickStore.shared
        let tiles = route.library.flatMap { store.libraries[$0.id]?.genres } ?? store.home.genres
        EdgeToEdgeScroll(frosted: true) {
            VStack(alignment: .leading, spacing: 14) {
                if let client = JellySpace.client {
                    if tiles.isEmpty {
                        if store.ready { Text("No genres yet.").font(.subheadline).foregroundStyle(.secondary) } else { DiaryLoadingPlaceholder(label: "Loading") }
                    }
                    JellyGenreTiles(tiles: tiles, client: client, library: route.library?.id)
                }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 110)
        }
        .diaryScreenBackground()
        .jellyFaceLock().jellyPage().jellyPicks()
        .navigationTitle(route.library.map { $0.name + " genres" } ?? "Genres").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
    }
}

// MARK: My List

/// My List with nothing in it (a view of its own: it follows the downloads, which move twice a second).
private struct JellyNothingListed: View {
    var body: some View {
        if JellyDownloads.shared.list.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "bookmark").font(.app(size: 34, weight: .light)).foregroundStyle(HomeStyle.secondary)
                Text("Nothing here yet").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                Text("Titles you plan or favourite show up here.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.top, 120)
        }
    }
}

/// JellySpace's My List tab: what you planned and can play now, your favourites, what's worth
/// watching again, and collections.
struct JellyMyListTab: View {
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @AppStorage("jellyspace.userID") private var watchingAs = ""
    @AppStorage("jellyspace.account.user") private var signedInAs = ""
    @State private var favourites = JellyHomeCache.favourites
    @State private var collections: [JellyfinClient.Item] = []
    @State private var loaded = false
    @State private var failure: String?
    @State private var playing: JellyPlayback?

    var body: some View {
        let store = JellyPickStore.shared, liked = visible(favourites), sets = visible(collections)
        JellyTabScroll(tab: .jellyList) {
            VStack(alignment: .leading, spacing: 22) {
                if let client = JellySpace.client {
                    JellyDownloadsRow(playing: $playing)
                    if let failure, liked.isEmpty, sets.isEmpty { RetryNotice(message: failure) { Task { await load() } } }
                    if let planned = store.home.planned { JellyPickRowView(row: planned, client: client, playing: $playing) }
                    if !liked.isEmpty {
                        JellyPosterRow(title: "Favourites", items: liked, client: client, playing: $playing, more: JellyListRoute(kind: .favourites, name: "Favourites"))
                    }
                    if let again = store.home.again { JellyPickRowView(row: again, client: client, playing: $playing) }
                    if !sets.isEmpty {
                        JellyPosterRow(title: "Collections", items: sets, client: client, playing: $playing, more: JellyListRoute(kind: .collections, name: "Collections"))
                    }
                    if store.home.planned == nil, store.home.again == nil, liked.isEmpty, sets.isEmpty, failure == nil {
                        if loaded, store.ready { JellyNothingListed() } else { DiaryLoadingPlaceholder(label: "Loading") }
                    }
                } else { JellyConnectRow() }
            }.padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 110)
                .animation(.smooth(duration: 0.3), value: store.home)
        }
        .diaryScreenBackground()
        .jellyTabTitle("My List")
        .jellyFaceLock().jellyPicks()
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        .task(id: watchingAs + "|" + signedInAs + "|\(JellyServers.shared.turn)|\(JellyRoute.shared.away)") { await load() }
        .refreshable { await load() }
        .steadyCover(item: $playing, onDismiss: { Task { await load() } }) { JellyPlayerView(playback: $0) }
    }
    private func visible(_ items: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = JellyHidden.decode(hiddenRaw)
        return items.filter { hidden[$0.Id] == nil && ($0.SeriesId.map { hidden[$0] == nil } ?? true) && !JellyServerEdits.shared.isDeleted($0) }
    }
    private func load() async {
        guard let client = JellySpace.client else { return }
        let user = await JellyfinUser.id(client)
        async let liked = client.items([URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series,Episode")], filters: ["IsFavorite"], user: user, sort: .added, limit: 40)
        async let sets = client.collections(user: user)
        do {
            let found = try await liked
            guard !Task.isCancelled else { return }
            failure = nil
            withAnimation(.smooth(duration: 0.25)) { favourites = found }
        } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
        if let found = try? await sets, !Task.isCancelled { withAnimation(.smooth(duration: 0.25)) { collections = found } }
        if !Task.isCancelled { loaded = true }
    }
}
