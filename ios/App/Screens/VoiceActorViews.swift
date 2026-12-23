import SwiftUI
import TwilDiaryCore

/// Opens a voice actor's page (AniList staff): by AniList id, or by name when the voice actor
/// comes from the diary's TMDB cast. PersonView(voice:) shows it with their TMDB side merged in.
struct VoiceActorRoute: Hashable {
    var id: Int?
    var name: String? = nil
    var tmdbID: Int? = nil
    /// How many of your anime they voice in.
    var watchedCount: Int? = nil
}

/// All of a voice actor's characters (the profile shows three), as a grid or a list.
struct VoiceActorCharactersRoute: Hashable {
    let id: Int
    let name: String
}

struct VoiceActorCharactersView: View {
    let route: VoiceActorCharactersRoute
    @Environment(DiaryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("voiceActorRolesGrid") private var grid = true
    @State private var roles: [AniRole]?
    @State private var failure: String?
    @State private var shown = 30
    private var usesGrid: Bool { grid && !typeSize.isAccessibilitySize }
    var body: some View {
        ExploreBrowsePage(title: route.name, symbol: "theatermasks", subtitle: roles.map { $0.count.counted("character", "characters") } ?? "Characters",
                          artwork: roles?.lazy.compactMap(\.character.image).first,
                          accessory: typeSize.isAccessibilitySize ? nil : AnyView(CollectionLayoutToggle(grid: $grid, collection: "voice-actor-characters"))) {
            VStack(alignment: .leading, spacing: 14) {
                // The characters and their stand-in share one place and cross-fade.
                ZStack(alignment: .topLeading) {
                    if let roles {
                        VStack(alignment: .leading, spacing: 14) {
                            LazyVGrid(columns: usesGrid ? Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3) : [GridItem(.flexible())],
                                      alignment: .leading, spacing: Gap.gridRow) {
                                ForEach(roles.prefix(shown)) { role in VoiceActorRoleCard(role: role, grid: usesGrid) }
                            }
                            if roles.count > shown { ScrollLoadTrigger(token: shown, loading: false) { shown += 30 } }
                        }
                    } else if let failure { RetryNotice(message: failure) { Task { await load() } } }
                    else { DiaryLoadingPlaceholder(label: "Loading characters", layout: .posterGrid(columns: 3, rows: 2)) }
                }
            }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 40).smoothChange(of: roles == nil)
        }
            .task(id: route) { if roles == nil { await load() } }
    }
    private func load() async {
        failure = nil
        #if DEBUG
        if store.isPreview {
            let actor = ProfileFormattingPreview.enabled ? (ProfileFormattingPreview.voice(route.id) ?? AniListPreview.voiceActor(route.id)) : AniListPreview.voiceActor(route.id)
            roles = actor.characters; return
        }
        #endif
        do { roles = try await AniListClient.shared.voiceActor(route.id).characters }
        catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

/// A character card: the character opens their page; the anime below opens the title.
struct VoiceActorRoleCard: View {
    let role: AniRole
    let grid: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink(value: CharacterRoute(id: role.character.id, sourceTitle: nil)) {
                if grid {
                    VStack(alignment: .leading, spacing: 6) {
                        // The anime's score on the picture's corner, as posters show it (it follows
                        // Posters → Ratings and Design Lab's rating badge).
                        artwork.posterAspect()
                            .overlay(alignment: Studio.badgeCorner(.topLeading)) {
                                if let score = role.rating, score > 0 {
                                    PosterScoreBadge(score: score)
                                        .accessibilityIdentifier("voice-actor-anime-rating-\(role.animeID)-\(role.character.id)")
                                }
                            }
                        ProfileCardCaption(title: role.character.name)
                    }
                } else {
                    HStack(spacing: 12) {
                        artwork.frame(width: 64, height: 96)
                        Text(role.character.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                }
            }.buttonStyle(.plain).accessibilityIdentifier("voice-actor-role-\(role.character.id)")
            AnimeAppearanceButton(appearance: AniAppearance(id: role.animeID, title: role.anime, cover: role.cover,
                                               year: role.year, role: role.role, voiceActor: nil,
                                               format: role.format, alternateTitles: role.alternateTitles)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        ProfileCardCaption(title: role.anime, secondary: true)
                        // Their other seasons and films with this character.
                        if role.moreAnime > 0 {
                            Text("+\(role.moreAnime)").font(.app(size: 11, weight: .bold)).foregroundStyle(HomeStyle.chipText)
                                .padding(.horizontal, 6).frame(height: 18).background(HomeStyle.chip, in: Capsule()).fixedSize()
                                .accessibilityLabel("and \(role.moreAnime) more")
                        }
                    }
                    // The list's small picture has no room for it: the score under the anime, there
                    // only, and only while poster ratings are on.
                    if !grid, TilePrefs.shared.posterRatings, Studio.showsBadge, let score = role.rating, score > 0 {
                        RatingBadge(score: score, source: "AniList")
                            .accessibilityIdentifier("voice-actor-anime-rating-\(role.animeID)-\(role.character.id)")
                    }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("voice-actor-anime-\(role.animeID)-\(role.character.id)")
        }.multilineTextAlignment(.leading)
    }
    private var artwork: some View {
        Artwork(path: role.character.image, title: role.character.name, alignment: .top).clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

/// Voice actors and characters ranked from your public AniList profile, set in Settings →
/// Connections and data → AniList (shared by both tabs).
struct AniListMostWatched: View {
    enum Kind { case voiceActors, characters }
    let kind: Kind
    static let userKey = "anilistUser"
    @Environment(DiaryStore.self) private var store
    @AppStorage(AniListMostWatched.userKey) private var user = ""
    @State private var rows: [RankedRow]
    @State private var failure: String?
    @State private var loading: Bool
    /// The last ranking per tab and AniList user: switching tabs shows it at once instead of
    /// clearing to "Nothing to rank" and reloading (the flash between tabs).
    @MainActor private static var saved: [String: [RankedRow]] = [:]
    /// A ranking being read: leaving the tab doesn't cancel it (it used to, so Characters never
    /// finished and showed its placeholder on every visit); coming back waits for the same read.
    @MainActor private static var reading: [String: Task<[RankedRow], Error>] = [:]
    private static func key(_ kind: Kind, _ user: String) -> String { (kind == .voiceActors ? "voice:" : "character:") + user.lowercased() }
    init(kind: Kind) {
        self.kind = kind
        let cached = Self.saved[Self.key(kind, UserDefaults.standard.string(forKey: Self.userKey) ?? "")]
        _rows = State(initialValue: cached ?? [])
        _loading = State(initialValue: cached == nil)
    }
    var body: some View {
        MostWatchedSection(user: user.isEmpty ? nil : user, ranking: rankingRoute) { ranking }
            .task(id: user) { failure = nil; await load(force: false) }
    }
    private var rankingRoute: PeopleRankingRoute {
        PeopleRankingRoute(category: kind == .voiceActors ? "Voice actors" : "Characters",
                           identifier: kind == .voiceActors ? "top-voice-actor" : "top-character",
                           people: rows.map { row in
            RankedPerson.aniList(row, voice: kind == .voiceActors)
        }, source: "AniList")
    }
    @ViewBuilder private var ranking: some View {
        if user.isEmpty { connectPrompt }
        else if let failure { RetryNotice(message: failure) { Task { await load(force: true) } } }
        else if loading && rows.isEmpty { DiaryLoadingPlaceholder(label: kind == .voiceActors ? "Loading your AniList stats" : "Loading your AniList list", layout: .peopleShelf) }
        else if rows.isEmpty { Text("Nothing to rank yet.").font(.app(size: 13)).foregroundStyle(.secondary) }
        else { MostWatchedShelf(ranking: rankingRoute) }
    }
    private var connectPrompt: some View {
        NavigationLink(value: AppDestination.anilist) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Add your AniList profile").font(.app(size: 15, weight: .semibold)).foregroundStyle(.primary)
                    Text("Settings → Connections and data → AniList").font(.app(size: 13)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                DiaryIcon(name: "chevron-right", size: 14).foregroundStyle(.secondary)
            }.diaryPanel(padding: 14, radius: 16).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("anilist-connect")
    }
    private func load(force: Bool) async {
        guard !user.isEmpty else { rows = []; loading = false; return }
        let key = Self.key(kind, user)
        if !force, let cached = Self.saved[key] { rows = cached; loading = false; return }
        #if DEBUG
        if store.isPreview {
            rows = kind == .voiceActors ? AniListPreview.topVoiceActors.map(Self.voiceRow) : AniListPreview.topCharacters.map(Self.characterRow)
            Self.saved[key] = rows; loading = false; return
        }
        #endif
        if force { await AniListClient.shared.forgetStats() }
        loading = true; failure = nil
        let requestedUser = user
        defer { if requestedUser == user { loading = false } }
        let voices = kind == .voiceActors
        let read = Self.reading[key] ?? Task { @MainActor in
            defer { Self.reading[key] = nil }
            let result: [RankedRow]
            if voices { result = try await AniListClient.shared.topVoiceActors(user: requestedUser).map(Self.voiceRow) }
            else { result = try await AniListClient.shared.topCharacters(user: requestedUser).map(Self.characterRow) }
            Self.saved[key] = result
            return result
        }
        Self.reading[key] = read
        do {
            // Waiting here is cancelled with the tab; the read itself goes on and is kept.
            let result = try await read.value
            guard !Task.isCancelled, requestedUser == user else { return }
            rows = result
        } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
    private static func voiceRow(_ stat: AniVoiceActorStat) -> RankedRow {
        RankedRow(id: stat.id, name: stat.person.name, detail: stat.native, image: stat.person.image, number: stat.count,
                  count: stat.count.counted("anime", "anime"), extra: stat.minutesWatched >= 60 ? "\(stat.minutesWatched / 60) h" : "\(stat.minutesWatched) min")
    }
    private static func characterRow(_ stat: AniCharacterStat) -> RankedRow {
        RankedRow(id: stat.id, name: stat.person.name, detail: stat.native, image: stat.person.image, number: stat.count,
                  count: stat.count.counted("anime", "anime"), extra: nil)
    }
}

/// Settings → Connections and data → AniList: the public profile Favourites ranks characters and
/// voice actors from. A username or a pasted profile link; nothing else is asked or stored.
struct AniListSettingsView: View {
    @AppStorage(AniListMostWatched.userKey) private var user = ""
    @State private var account = AniListSyncAccount.shared
    var body: some View {
        EdgeToEdgeScroll {
            // Top to bottom as Simkl's page: the header with what AniList keeps, then the sync
            // (Account, Direct from AniList, Options, Waiting, Not kept, Disconnect). Characters
            // ranks from the signed-in account (its name is the profile, filled in at sign-in).
            VStack(alignment: .leading, spacing: 16) {
                SettingsServiceHeader(logo: .anilist, title: "AniList",
                                      subtitle: account.username.map { "@" + $0 } ?? (user.isEmpty ? "" : "@" + user),
                                      badge: account.signedIn ? ("Connected", .good) : nil) {
                    EmptyView()
                }
                AniListSyncSection()
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().navigationTitle("AniList").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
    }
}

/// Cast or voice actors ranked from your diary: the people in the most titles you've watched or
/// are watching (top-billed TMDB cast). Cast counts live action; voice actors count anime,
/// anime films and Animation, with AniList's photo and page for each when AniList has them.
/// The first count fills in as the server loads casts it hasn't seen.
struct MostWatchedCast: View {
    enum Kind: Hashable { case cast, voice }
    let kind: Kind
    /// The section's title; nil when the card around it has its own (Statistics → Faces of all time).
    var heading: String? = "Most watched"
    /// Statistics → Faces of all time: three round photos and a See all tile.
    var round = false
    @Environment(DiaryStore.self) private var store
    @State private var rows: [RankedRow]
    @State private var aniList: [Int: AniPerson]
    @State private var progress: (counted: Int, total: Int)?
    @State private var failure: String?
    @State private var loading: Bool
    init(kind: Kind, heading: String? = "Most watched", round: Bool = false) {
        self.kind = kind; self.heading = heading; self.round = round
        // A tab switch starts from the saved count (no blank or "nothing yet" flash); a first visit shows the placeholder.
        let saved = Self.saved[kind]
        _rows = State(initialValue: saved?.rows ?? [])
        _aniList = State(initialValue: saved?.aniList ?? [:])
        _progress = State(initialValue: saved.map { ($0.counted, $0.total) })
        _loading = State(initialValue: saved == nil)
    }
    var body: some View {
        MostWatchedSection(heading: heading, ranking: round ? nil : rankingRoute) { ranking }
            .task { await load() }
    }
    private var rankingRoute: PeopleRankingRoute {
        let status: String? = progress.flatMap { value in
            value.counted < value.total ? "\(value.counted) of \(value.total) titles counted" : nil
        }
        return PeopleRankingRoute(category: kind == .voice ? "Voice actors" : "Cast",
                                  identifier: kind == .voice ? "top-voice-actor" : "top-cast",
                                  people: rows.map { row in
            RankedPerson.diary(row, voice: kind == .voice, staffID: aniList[row.id]?.id)
        }, status: status)
    }
    @ViewBuilder private var ranking: some View {
        if let failure, rows.isEmpty { RetryNotice(message: failure) { Task { await load() } } }
        else if loading && rows.isEmpty { DiaryLoadingPlaceholder(label: kind == .voice ? "Counting your voice actors" : "Counting your cast", layout: round ? .peopleRound : .peopleShelf) }
        else if rows.isEmpty {
            Text(kind == .voice ? "Watch some anime and the voice actors you hear most show up here." : "Watch a few live-action titles and the cast you see most shows up here.")
                .font(.app(size: 13)).foregroundStyle(.secondary)
        } else {
            MostWatchedShelf(ranking: rankingRoute, round: round)
        }
    }
    private struct Page: Decodable {
        struct Item: Decodable {
            let id: Int; let name: String; let image: String?; let character: String?; let title: String?
            let titles: Int; let plays: Int
        }
        let items: [Item]
        let counted: Int
        let total: Int
        let pending: Int
    }
    /// A finished count is kept for an hour, so switching tabs doesn't make the server count again
    /// (each ranking reads several thousand D1 rows on the free plan).
    @MainActor private static var saved: [Kind: (rows: [RankedRow], aniList: [Int: AniPerson], counted: Int, total: Int, at: Date)] = [:]
    private func row(_ item: Page.Item) -> RankedRow {
        let role = [item.character, item.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return RankedRow(id: item.id, name: item.name, detail: role.isEmpty ? nil : role,
                         image: aniList[item.id]?.image ?? CatalogTools.image(item.image, size: "w185"), number: item.titles,
                         count: item.titles.counted(kind == .voice ? "anime" : "title", kind == .voice ? "anime" : "titles"),
                         extra: item.plays.counted("play", "plays"))
    }
    private func load() async {
        #if DEBUG
        if store.isPreview {
            rows = kind == .voice
                ? [RankedRow(id: 1001, name: "Atsumi Tanezaki", detail: "Frieren · Frieren", image: nil, number: 14, count: "14 anime", extra: "210 plays"),
                   RankedRow(id: 1002, name: "Kana Ichinose", detail: "Fern · Frieren", image: nil, number: 11, count: "11 anime", extra: "160 plays")]
                : [RankedRow(id: 525, name: "Kim Yeong-ok", detail: "Kim Gam-ri · Hometown Cha-Cha-Cha", image: nil, number: 5, count: "5 titles", extra: "74 plays"),
                   RankedRow(id: 77, name: "Jeon Bae-soo", detail: "Woo Gwang-woo · Extraordinary Attorney Woo", image: nil, number: 5, count: "5 titles", extra: "72 plays")]
            loading = false
            if ProcessInfo.processInfo.arguments.contains("--ui-favourites-gallery") {
                rows += (3...7).map { index in
                    RankedRow(id: 700 + index, name: "Reference \(kind == .voice ? "Voice Actor" : "Cast Member") \(index)",
                              detail: "An intentionally long character role in a reference title", image: nil,
                              number: 8 - index, count: "\(8 - index) \(kind == .voice ? "anime" : "titles")", extra: "\(70 - index) plays")
                }
            }
            if kind == .voice {
                // Match the same staff identities as the sample favourites.
                for row in rows {
                    aniList[row.id] = AniListPreview.topVoiceActors.first { $0.person.name == row.name }?.person
                }
            }
            return
        }
        #endif
        if let saved = Self.saved[kind], Date().timeIntervalSince(saved.at) < 3600 {
            rows = saved.rows; aniList = saved.aniList; progress = (saved.counted, saved.total); loading = false
            for (id, actor) in saved.aniList { await AniListClient.shared.rememberPerson(staffID: actor.id, tmdbID: id) }
            return
        }
        loading = true; failure = nil
        defer { loading = false }
        var last = -1
        do {
            // A round loads a few missing casts; stop when done or when a round adds nothing.
            for _ in 0..<40 {
                let page: Page
                // Counted on the phone with your TMDB key (casts are fetched once and kept); the server otherwise.
                if let direct = await PhoneCastStats.shared.round(kind == .voice ? .voice : .cast, store: store) {
                    page = Page(items: direct.rows.map { Page.Item(id: $0.id, name: $0.name, image: $0.image, character: $0.character, title: $0.title, titles: $0.titles, plays: $0.plays) },
                                counted: direct.counted, total: direct.total, pending: direct.pending)
                } else {
                    page = try await store.read(CatalogTools.apiPath("/api/stats/cast", query: kind == .voice ? ["kind": "voice"] : [:]))
                }
                rows = page.items.map(row)
                progress = (page.counted, page.total)
                let finished = page.pending == 0 || page.counted == last || Task.isCancelled
                if finished {
                    // Voice actors: AniList's photos and pages, found by name (best effort).
                    if kind == .voice, !Task.isCancelled {
                        let found = await AniListClient.shared.staff(named: page.items.map(\.name))
                        aniList = Dictionary(page.items.compactMap { item in found[item.name].map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
                        for (id, actor) in aniList { await AniListClient.shared.rememberPerson(staffID: actor.id, tmdbID: id) }
                        rows = page.items.map(row)
                    }
                    if !Task.isCancelled { Self.saved[kind] = (rows: rows, aniList: aniList, counted: page.counted, total: page.total, at: Date()) }
                    break
                }
                last = page.counted
            }
        } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

/// "Most watched" cast and voice actors counted on this iPhone: your watched titles from the
/// diary, each title's TMDB cast fetched once (20 a round, like the server) and kept in a file.
@MainActor final class PhoneCastStats {
    static let shared = PhoneCastStats()
    private let file = URL.applicationSupportDirectory.appending(path: "Trackers/casts.json")
    private lazy var casts: [String: [CastRanking.Member]] = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: [CastRanking.Member]].self, from: $0) } ?? [:]
    struct Round { let rows: [CastRanking.Row]; let counted: Int; let total: Int; let pending: Int }
    /// nil without a TMDB key.
    func round(_ kind: CastRanking.Kind, store: DiaryStore) async -> Round? {
        guard let token = TMDBDirect.token(store) else { return nil }
        let watched = CastRanking.watched(store.workspace)
        let missing = watched.filter { casts[$0.key] == nil }.prefix(20)
        let fetched = await withTaskGroup(of: (String, [CastRanking.Member]?).self) { group in
            for title in missing {
                group.addTask {
                    let parts = title.key.split(separator: ":")
                    guard parts.count == 2, let id = Int(parts[1]) else { return (title.key, nil) }
                    let route = CatalogRoute(kind: parts[0] == "movie" ? .movie : .tv, id: id)
                    guard let cast = try? await TMDBDirect.cast(route, token: token) else { return (title.key, nil) }
                    return (title.key, cast.cast.map { CastRanking.Member(id: $0.id, name: $0.name, character: $0.character, profilePath: $0.profilePath) })
                }
            }
            var all: [(String, [CastRanking.Member]?)] = []
            for await result in group { all.append(result) }
            return all
        }
        var changed = false
        for (key, members) in fetched { if let members { casts[key] = members; changed = true } }
        if changed {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(casts).write(to: file, options: .atomic)
        }
        let counted = watched.filter { casts[$0.key] != nil }.count
        return Round(rows: CastRanking.rank(watched, casts: casts, kind: kind), counted: counted, total: watched.count, pending: watched.count - counted)
    }
}
