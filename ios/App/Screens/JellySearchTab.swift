import SwiftUI
import TwilDiaryCore

/// What you searched JellySpace for, newest first (on this phone only).
enum JellyRecentSearches {
    static let key = "jellyspace.search.recent"
    static func all(_ raw: String) -> [String] { (try? JSONDecoder().decode([String].self, from: Data(raw.utf8))) ?? [] }
    /// The newest first, each once whatever its capitals, eight kept.
    static func adding(_ term: String, to raw: String) -> String {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return raw }
        let kept = [term] + all(raw).filter { $0.localizedCaseInsensitiveCompare(term) != .orderedSame }
        return (try? JSONEncoder().encode(Array(kept.prefix(8)))).flatMap { String(data: $0, encoding: .utf8) } ?? raw
    }
}

/// JellySpace's Search tab: recent searches, genres and picks until something's typed; then what's on
/// the server by kind, and what could be requested through Jellyseerr.
struct JellySearchTab: View {
    enum Kind: String, CaseIterable, Identifiable {
        case shows = "Shows", films = "Films", episodes = "Episodes", people = "People"
        var id: String { rawValue }
    }
    @PosterSizing private var posterSize
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @AppStorage(JellyRecentSearches.key) private var recentRaw = "[]"
    @Environment(AppRouter.self) private var router
    @State private var query = ""
    @State private var found: [Kind: [JellyfinClient.Item]] = [:]
    /// The words the results on screen are for (the last ones stay while the next are looked up).
    @State private var answered = ""
    @State private var running = false
    @State private var failure: String?
    @State private var only: Kind?
    @State private var focus = 0
    @State private var retry = 0
    @State private var seerrResults: [JellySeerr.Result] = []
    @State private var requested: Set<Int> = []
    @State private var requestNotice: String?
    @State private var playing: JellyPlayback?

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var kinds: [Kind] { Kind.allCases.filter { !(found[$0] ?? []).isEmpty } }

    var body: some View {
        JellyTabScroll(tab: .jellySearch) {
            Group {
                if let client = JellySpace.client {
                    if term.isEmpty { browse(client) } else { results(client) }
                } else { JellyConnectRow() }
            }
            // Under the field, which floats over the page.
            .padding(.horizontal, 14).padding(.top, 74).padding(.bottom, 110)
        }
        .scrollDismissesKeyboard(.immediately)
        .overlay(alignment: .top) {
            if JellySpace.client != nil {
                SearchField(placeholder: "Search Jellyfin", text: $query, label: "Search Jellyfin", focusRevision: focus, onSearch: { remember() }, glass: true)
                    .padding(.horizontal, 14).padding(.top, 10)
            }
        }
        .diaryScreenBackground()
        .jellyTabTitle("Search")
        .jellyFaceLock().jellyPicks()
        .safeAreaInset(edge: .bottom) { JellyMiniPlayer().padding(.bottom, 4) }
        // The tab tapped while it's open: the keyboard comes up.
        .onChange(of: router.spaceTopRevision) { _, _ in if router.selectedTab == .jellySearch { focus += 1 } }
        .task(id: term + "|\(retry)") { await search() }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }

    // MARK: Before anything's typed

    @ViewBuilder private func browse(_ client: JellyfinClient) -> some View {
        let recent = JellyRecentSearches.all(recentRaw), genres = JellyPickStore.shared.home.genres, picks = suggestions
        VStack(alignment: .leading, spacing: 22) {
            if !recent.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    JellyRowHeading(title: "Recent") {
                        Button { withAnimation(.smooth(duration: 0.25)) { recentRaw = "[]" } } label: {
                            Text("Clear").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText).frame(minHeight: 36).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Clear recent searches").accessibilityIdentifier("jellyspace-recent-clear")
                    }
                    ForEach(recent, id: \.self) { word in
                        Button { query = word; remember() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock").font(.app(size: 14, weight: .medium)).foregroundStyle(HomeStyle.secondary).frame(width: 20)
                                Text(word).font(.app(size: 16)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                                Spacer(minLength: 8)
                                Image(systemName: "arrow.up.left").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-recent-" + word)
                    }
                }.transition(.opacity)
            }
            if !genres.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    JellyRowHeading(title: "Browse") {
                        if genres.count > 6 { SectionMoreLink(label: "View all genres", value: JellyGenresRoute(), identifier: "jellyspace-search-genres") }
                    }
                    JellyGenreTiles(tiles: Array(genres.prefix(6)), client: client)
                }
            }
            if !picks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    JellyRowHeading(title: "Recommended for you")
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(picks, id: \.Id) { item in JellySuggestionRow(item: item, client: client, playing: $playing) }
                    }
                }
            }
            if genres.isEmpty, picks.isEmpty, !JellyPickStore.shared.ready { DiaryLoadingPlaceholder(label: "Loading") }
        }
    }
    /// Up to twenty from your picks, Jellyfin's own, and what's newest, taking turns so each has a say:
    /// unwatched, no repeats, nothing hidden or switched off for recommending.
    private var suggestions: [JellyfinClient.Item] {
        let picks = JellyPickStore.shared.home, off = JellyRecommendOff.ids(UserDefaults.standard.string(forKey: JellyRecommendOff.key) ?? "")
        let newest = JellyHomeCache.libraries.filter { !off.contains($0.id) }.flatMap { JellyHomeCache.latest[$0.id] ?? [] }
        let pools = [picks.top?.items ?? [], picks.because?.items ?? [], JellyHomeCache.forYou?.items ?? [], newest].map(visible)
        var seen = Set<String>(), out: [JellyfinClient.Item] = [], index = 0
        while out.count < 20, pools.contains(where: { $0.count > index }) {
            for pool in pools where pool.count > index && out.count < 20 {
                let item = pool[index]
                guard item.kind == "Movie" || item.kind == "Series", item.UserData?.Played != true, seen.insert(item.Id).inserted else { continue }
                out.append(item)
            }
            index += 1
        }
        return out
    }
    private func visible(_ items: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        let hidden = JellyHidden.decode(hiddenRaw)
        return items.filter { hidden[$0.Id] == nil && ($0.SeriesId.map { hidden[$0] == nil } ?? true) && !JellyServerEdits.shared.isDeleted($0) }
    }

    // MARK: Results

    @ViewBuilder private func results(_ client: JellyfinClient) -> some View {
        let kinds = kinds, chosen = only.flatMap { kinds.contains($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: 20) {
            if kinds.count > 1 {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        kindChip("All", nil, chosen: chosen)
                        ForEach(kinds) { kindChip($0.rawValue, $0, chosen: chosen) }
                    }
                }.scrollIndicators(.hidden).scrollClipDisabled()
            }
            if let failure { RetryNotice(message: failure) { retry += 1 } }
            else if answered.isEmpty { DiaryLoadingPlaceholder(height: 200, label: "Searching") }
            else if kinds.isEmpty, !running { Text("Nothing matches “\(answered)”.").font(.subheadline).foregroundStyle(.secondary) }
            ForEach(kinds.filter { chosen == nil || chosen == $0 }) { kind in
                VStack(alignment: .leading, spacing: 8) {
                    JellyRowHeading(title: kind.rawValue)
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(found[kind] ?? [], id: \.Id) { item in
                            JellySearchRow(item: item, client: client, playing: $playing) { remember() }
                        }
                    }
                }.transition(.opacity)
            }
            if chosen == nil, !seerrResults.isEmpty { requestSection }
        }
        .animation(.smooth(duration: 0.22), value: chosen)
    }
    private func kindChip(_ name: String, _ kind: Kind?, chosen: Kind?) -> some View {
        Button { only = kind } label: { JellyChip(text: Text(name), on: chosen == kind) }
            .buttonStyle(.springPress).accessibilityAddTraits(chosen == kind ? .isSelected : []).accessibilityIdentifier("jellyspace-kind-" + name)
    }

    private func search() async {
        let term = term
        guard !term.isEmpty, let client = JellySpace.client else {
            found = [:]; seerrResults = []; answered = ""; running = false; failure = nil; only = nil
            return
        }
        running = true
        // A pause in the typing first.
        try? await Task.sleep(for: .milliseconds(280))
        guard !Task.isCancelled else { return }
        defer { if !Task.isCancelled { running = false } }
        let user = await JellyfinUser.id(client)
        async let people = client.people(search: term, user: user)
        do {
            let titles = visible(try await client.videos(search: term))
            let cast = (try? await people) ?? []
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.2)) {
                found = [.shows: titles.filter { $0.kind == "Series" }, .films: titles.filter { $0.kind == "Movie" },
                         .episodes: titles.filter { $0.kind == "Episode" }, .people: cast]
                answered = term; failure = nil
            }
        } catch {
            guard !Task.isCancelled else { return }
            found = [:]; answered = term; failure = FriendlyError.message(error)
            return
        }
        guard let seerr = JellySpace.seerr else { seerrResults = []; return }
        let remote = (try? await seerr.search(term)) ?? []
        guard !Task.isCancelled else { return }
        withAnimation(.smooth(duration: 0.2)) { seerrResults = remote }
    }
    /// Kept once you've used it: searched with the keyboard, or opened something it found.
    private func remember() { recentRaw = JellyRecentSearches.adding(query, to: recentRaw) }

    // MARK: Request

    /// What isn't on the server: requested through Jellyseerr.
    private var requestSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            JellyRowHeading(title: "Request")
            ForEach(seerrResults.prefix(12)) { result in
                HStack(spacing: 12) {
                    Artwork(path: result.posterPath, title: result.label, initialsOnly: false)
                        .frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(result.label).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        Text([result.year, result.mediaType == "tv" ? "Show" : "Movie"].compactMap { $0 }.joined(separator: " · "))
                            .font(.app(size: 12)).foregroundStyle(HomeStyle.secondary)
                    }
                    Spacer(minLength: 8)
                    requestButton(result)
                }
            }
            if let requestNotice { Text(requestNotice).font(.footnote).foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder private func requestButton(_ result: JellySeerr.Result) -> some View {
        let status = requested.contains(result.id) ? 2 : result.status
        if status >= 2 {
            Text(status == 5 ? "Available" : status == 4 ? "Partly there" : "Requested")
                .font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary).transition(.opacity)
        } else {
            Button {
                guard let seerr = JellySpace.seerr else { return }
                Task {
                    do {
                        try await seerr.request(result)
                        withAnimation(.smooth(duration: 0.25)) { _ = requested.insert(result.id) }
                        requestNotice = nil
                    } catch {
                        requestNotice = FriendlyError.message(error)
                    }
                }
            } label: {
                Text("Request").font(.app(size: 13, weight: .bold)).foregroundStyle(ThemeStore.current.accentInk)
                    .padding(.horizontal, 14).frame(height: 32).background(ThemeStore.accent, in: Capsule())
            }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-request-\(result.id)")
        }
    }
}

/// One result: a film or show by its poster, an episode by its frame (it plays), a person by their face.
private struct JellySearchRow: View {
    let item: JellyfinClient.Item
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    /// Opened: its search is kept in Recent.
    let used: () -> Void
    @State private var played: Bool?
    @State private var favourite: Bool?

    var body: some View {
        switch item.kind {
        case "Person":
            NavigationLink(value: JellyListRoute(kind: .person, id: item.Id, name: item.Name ?? "")) {
                row(title: item.Name ?? "", detail: nil) {
                    JellyImage(url: JellyfinClient.imageURL(base: client.base, item: item.Id, type: "Primary", tag: item.ImageTags?["Primary"], width: 200))
                        .frame(width: 48, height: 48)
                        .background { Text(initials).font(.app(size: 15, weight: .bold)).foregroundStyle(HomeStyle.secondary).frame(width: 48, height: 48).background(HomeStyle.card) }
                        .clipShape(Circle())
                }
            }.buttonStyle(.springPress).simultaneousGesture(TapGesture().onEnded(used)).accessibilityIdentifier("jellyspace-person-" + item.Id)
        case "Episode":
            Button { used(); playing = JellySpace.playback(item, client: client) } label: {
                row(title: item.Name ?? "", detail: [item.SeriesName, place].compactMap { $0 }.joined(separator: " · "), trailing: "play.fill") {
                    Color.clear.frame(width: 104, height: 58.5)
                        .overlay { ZStack { HomeStyle.card; JellyArt(urls: JellySpace.widePictures(item, base: client.base), shape: .landscape) { Color.clear } } }
                        .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
                        .clipShape(RoundedRectangle(cornerRadius: 6)).posterArtwork()
                }
            }
            .buttonStyle(.springPress).accessibilityLabel("Play " + JellySpace.name(item)).accessibilityIdentifier("jellyspace-item-" + item.Id)
            .modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite, play: nil))
        default:
            CardLink(value: JellyDetailRoute(id: item.Id, name: item.Name ?? "")) {
                row(title: item.Name ?? "", detail: [item.kind == "Movie" ? "Film" : "Series", item.ProductionYear.map(String.init)].compactMap { $0 }.joined(separator: " · ")) {
                    JellyPosterImage(item: item, client: client).frame(width: 48, height: 72)
                        .overlay(alignment: .bottom) { JellyProgress(item: item, played: played) }
                        .clipShape(RoundedRectangle(cornerRadius: 6)).posterArtwork()
                }
            }
            .buttonStyle(.springPress).simultaneousGesture(TapGesture().onEnded(used)).accessibilityIdentifier("jellyspace-title-" + item.Id)
            .modifier(JellyItemMenu(item: item, played: $played, favourite: $favourite, play: nil))
        }
    }
    private var place: String? {
        let parts = [item.ParentIndexNumber.map { "S\($0)" }, item.IndexNumber.map { "E\($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    private var initials: String { (item.Name ?? "").split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined() }
    private func row<Picture: View>(title: String, detail: String?, trailing: String? = nil, @ViewBuilder picture: () -> Picture) -> some View {
        HStack(spacing: 12) {
            picture()
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                if let detail, !detail.isEmpty { Text(detail).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if let trailing { Image(systemName: trailing).font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary) }
        }.contentShape(Rectangle())
    }
}
