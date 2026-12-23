import SwiftUI
import TwilDiaryCore

// MARK: Episode rows and cards

enum EpisodeRowState: Equatable {
    case watched(Date?), next, notWatched, notAired
    /// "Watched today", "Watched yesterday", "Watched 3 Nov".
    var text: String {
        switch self {
        case .watched(let date):
            guard let date else { return "Watched" }
            let calendar = DiaryDate.calendar()
            if calendar.isDateInToday(date) { return "Watched today" }
            if calendar.isDateInYesterday(date) { return "Watched yesterday" }
            return "Watched " + date.formatted(.dateTime.day().month(.abbreviated))
        case .next: return "Up next"
        // The same word as the short form: a row with room for the long one said "Not watched"
        // beside rows saying "Unwatched".
        case .notWatched: return "Unwatched"
        case .notAired: return "Not aired yet"
        }
    }
    /// The same, shorter, for a narrow row: "11 Jul", "Today", "Up next", "Unwatched".
    var shortText: String {
        switch self {
        case .watched(let date):
            guard let date else { return "Watched" }
            let calendar = DiaryDate.calendar()
            if calendar.isDateInToday(date) { return "Today" }
            if calendar.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(.dateTime.day().month(.abbreviated))
        case .next: return "Up next"
        case .notWatched: return "Unwatched"
        case .notAired: return "Not aired"
        }
    }
}

/// The newest watch of each episode of a title, for "Watched today".
/// Today ("2026-11-23"), worked out once a minute: the Episodes pages and the title page asked once for
/// every episode on every redraw, and a long season's thousands of calendar sums made scrolling stutter.
@MainActor enum EpisodeToday {
    private static var saved: (minute: Int, zone: String, day: String)?
    static func day(_ now: Date) -> String {
        let minute = Int(now.timeIntervalSince1970 / 60), zone = TimeZone.current.identifier
        if let saved, saved.minute == minute, saved.zone == zone { return saved.day }
        let day = DiaryDate.day(now)
        saved = (minute, zone, day)
        return day
    }
}

@MainActor enum EpisodeWatchDates {
    /// Kept until the diary changes: the Episodes page asks on every redraw, and reading each
    /// watch's date again was the page's biggest cost for a long show.
    private static var saved: (key: String, value: [String: Date])?
    static func latest(_ store: DiaryStore, titleID: String) -> [String: Date] {
        let key = titleID + "|" + store.homeWorkspaceRevision.uuidString
        if let saved, saved.key == key { return saved.value }
        let value = compute(store, titleID: titleID)
        saved = (key, value)
        return value
    }
    private static func compute(_ store: DiaryStore, titleID: String) -> [String: Date] {
        var result: [String: Date] = [:]
        for event in store.titleScope(titleID).activeEvents where event.titleId == titleID {
            guard let id = event.episodeId, let date = DiaryDate.parse(event.watchedAt ?? event.recordedAt) else { continue }
            if result[id].map({ date > $0 }) ?? true { result[id] = date }
        }
        return result
    }
}

/// A small grey or accent label inside episode rows.
struct EpisodeChip: View {
    let text: String
    var accent = false
    var body: some View {
        Text(text).font(.app(size: 11, weight: .semibold)).lineLimit(1)
            .foregroundStyle(accent ? HomeStyle.chipText : text.hasPrefix("Watched") ? HomeStyle.dateChipText : HomeStyle.secondary)
            .padding(.horizontal, 9).frame(height: 22)
            .background(accent ? HomeStyle.chip : Color(themed: "#1e1e26"), in: RoundedRectangle(cornerRadius: 11))
    }
}
struct ScoreChip: View {
    let score: Double
    var body: some View {
        HStack(spacing: 3) { Image(systemName: "star.fill").font(.app(size: 9)).foregroundStyle(Color(themed: "#ffc83d")); Text(score.formatted(.number.precision(.fractionLength(1)))) }
            .font(.app(size: 11, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            .padding(.horizontal, 9).frame(height: 22).background(Color(themed: "#1e1e26"), in: RoundedRectangle(cornerRadius: 11))
            .accessibilityElement(children: .ignore).accessibilityLabel("Rated " + score.formatted(.number.precision(.fractionLength(1))))
    }
}

/// How many episodes the Episodes page shows before it folds the rest into groups.
enum EpisodeFolding {
    static let shownAtOnce = 16
}

/// The icon of a folded "Episodes 5 to 20" group: a small stack of cards on a grey tile.
struct EpisodeStackIcon: View {
    var body: some View {
        Image(systemName: "square.stack").font(.app(size: 16, weight: .medium)).foregroundStyle(HomeStyle.secondary)
            .frame(width: 36, height: 36).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// The watched tick: filled when watched, a ring (accent for what's next) when not.
struct EpisodeTick: View {
    let watched: Bool
    var next = false
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    var body: some View {
        ZStack {
            if watched { Circle().fill(theme.accent) } else { Circle().strokeBorder(next ? theme.accent : HomeStyle.secondary, lineWidth: 2) }
            Image(systemName: watched ? "checkmark" : "plus").font(.app(size: 14, weight: .bold)).foregroundStyle(watched ? ThemeStore.current.accentInk : next ? theme.accent : HomeStyle.secondary)
        }.frame(width: 32, height: 32).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

/// One episode as a card row: still, "12. Name", its state and score, and the tick.
struct EpisodeCardRow: View {
    let number: Int
    let name: String
    let artwork: String?
    let hidden: Bool
    let state: EpisodeRowState
    let runtime: Int?
    let score: Double?
    let canToggle: Bool
    let onOpen: () -> Void
    let onToggle: () -> Void
    /// False on a preview page: the title isn't in your diary, so there is nothing to tick.
    var showsTick = true
    private var watched: Bool { if case .watched = state { return true } else { return false } }
    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    Group {
                        if hidden { Color(themed: "#211d2d").overlay { DiaryIcon(name: "eye-off", size: 20).foregroundStyle(.secondary) } }
                        else { Artwork(path: artwork, title: String(number), plainPlaceholder: true) }
                    }.frame(width: 96, height: 60).clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 5) {
                        // The number isn't a spoiler: hidden rows keep it ("9. A story for later").
                        Text(name.hasPrefix("Episode ") ? name : "\(number). \(name)")
                            .font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1).multilineTextAlignment(.leading)
                        // State, score and length on one line: the state shortens before anything wraps.
                        ViewThatFits(in: .horizontal) {
                            facts(state.text)
                            facts(state.shortText)
                            InlineFlowLayout(spacing: 6, rowSpacing: 3) {
                                EpisodeChip(text: state.shortText, accent: state == .next)
                                if let score, score > 0 { ScoreChip(score: score) }
                                if let runtime { Text("\(runtime) min").font(.caption).foregroundStyle(HomeStyle.secondary) }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Episode \(number) details").accessibilityValue([name, runtime.map { "\($0) minutes" }].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("title-episode-\(number)")
            if showsTick {
            Button(action: onToggle) { EpisodeTick(watched: watched, next: state == .next) }.buttonStyle(.plain)
                .disabled(!canToggle).accessibilityLabel("Mark episode \(number) \(watched ? "unwatched" : "watched")")
                .accessibilityIdentifier("episode-watch-\(number)")
            }
        }.padding(.leading, 9).padding(.trailing, 6).padding(.vertical, 8)
            .background(state == .next ? Color(themed: "#17142a") : HomeStyle.card, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(state == .next ? Color(themed: "#34294f") : HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
    }
    private func facts(_ text: String) -> some View {
        HStack(spacing: 6) {
            EpisodeChip(text: text, accent: state == .next)
            if let score, score > 0 { ScoreChip(score: score) }
            if let runtime { Text("\(runtime) min").font(.caption).foregroundStyle(HomeStyle.secondary).lineLimit(1).fixedSize() }
        }
    }
}

/// One episode as a wide card for the sideways grid: still with its badge, name, state, length, score.
struct EpisodeGridCard: View {
    let number: Int
    let name: String
    let artwork: String?
    let hidden: Bool
    let state: EpisodeRowState
    let airedOn: String?
    let runtime: Int?
    let score: Double?
    let onOpen: () -> Void
    let onToggle: () -> Void
    /// False on a preview page: the title isn't in your diary, so there is nothing to tick.
    var showsTick = true
    /// In a grid (the Episodes page) the card takes its column's width; on a shelf it is 232 pt.
    var fills = false
    private var theme: DiaryTheme { TilePrefs.shared.theme }
    private var watched: Bool { if case .watched = state { return true } else { return false } }
    var body: some View {
        // Design (board 2): a 232 x 130 still in a #17171d card (radius 22, #26262e hairline), a 24 pt
        // badge 10 pt in, the 34 pt tick 11 pt from the corner; then 16 pt name, 13 pt state, 24 pt chips.
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onOpen) {
                // The still keeps the shelf card's 230 x 128 shape at any width.
                Color.clear.aspectRatio(230.0 / 128.0, contentMode: .fit).frame(width: fills ? nil : 230)
                    .overlay {
                        if hidden { Color(themed: "#211d2d").overlay { DiaryIcon(name: "eye-off", size: 24).foregroundStyle(HomeStyle.secondary) } }
                        else { Artwork(path: artwork, title: String(number), plainPlaceholder: true) }
                    }.clipShape(RoundedRectangle(cornerRadius: 21))
                    .padding(1).background(HomeStyle.round, in: RoundedRectangle(cornerRadius: 22))
                    .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
                    .overlay(alignment: .topLeading) {
                        Text(state == .next ? "E\(number) · UP NEXT" : "E\(number)").font(.app(size: 12, weight: .bold))
                            .foregroundStyle(state == .next ? HomeStyle.chipText : HomeStyle.primary)
                            .padding(.horizontal, 10).frame(height: 24).background(HomeStyle.card.opacity(0.8), in: Capsule()).padding(10)
                    }
            }.buttonStyle(.plain).accessibilityLabel("Episode \(number) details").accessibilityIdentifier("episode-thumbnail-\(number)")
                .overlay(alignment: .bottomTrailing) {
                    if showsTick {
                    Button(action: onToggle) {
                        ZStack {
                            Circle().fill(watched ? AnyShapeStyle(theme.accent) : AnyShapeStyle(HomeStyle.card.opacity(0.8)))
                            Circle().strokeBorder(state == .next || watched ? theme.accent : Color(themed: "#3a3a46"), lineWidth: 2)
                            Image(systemName: watched ? "checkmark" : "plus").font(.app(size: 14, weight: .bold))
                                .foregroundStyle(watched ? ThemeStore.current.accentInk : state == .next ? theme.accent : HomeStyle.secondary)
                        }.frame(width: 34, height: 34).frame(width: 48, height: 48).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Mark episode \(number) \(watched ? "unwatched" : "watched")")
                        .accessibilityIdentifier("episode-watch-\(number)").padding(4)
                    }
                }
            // One title line and one details line keep all episode cards aligned.
            Text(name).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                .shelfNameLines().padding(.top, 11)
            HStack(spacing: 4) {
                if let score, score > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill").font(.app(size: 10)).foregroundStyle(Color(themed: "#ffc83d"))
                        Text(score.formatted(.number.precision(.fractionLength(1)))).foregroundStyle(HomeStyle.primary)
                    }.fixedSize().accessibilityElement(children: .ignore).accessibilityLabel("Rated " + score.formatted(.number.precision(.fractionLength(1))))
                }
                if let runtime { Text(((score ?? 0) > 0 ? "· " : "") + "\(runtime) min").fixedSize() }
                Text((runtime != nil || (score ?? 0) > 0 ? "· " : "") + subtitle).lineLimit(1).truncationMode(.tail)
            }.font(.app(size: 13)).foregroundStyle(HomeStyle.soft).padding(.top, 4)
        }.frame(width: fills ? nil : 232, alignment: .leading).frame(maxWidth: fills ? .infinity : nil, alignment: .leading)
    }
    private var subtitle: String {
        if case .watched = state { return state.text }
        guard let airedOn, let date = DiaryDate.parse(airedOn + "T12:00:00Z") else { return state.text }
        if date > .now { return date.formatted(.dateTime.day().month(.abbreviated).year()) }
        return "Aired " + date.formatted(.relative(presentation: .named))
    }
}

// MARK: Destinations

struct ShowPageDestination: View {
    let route: ShowPageRoute
    var body: some View {
        switch route {
        case .episodes(let id, let season): EpisodesPage(titleID: id, initialSeason: season)
        case .cast(let catalog, let title, let anime, let year, let language, let voices): CastCreditsPage(route: catalog, title: title, anime: anime, year: year, originalLanguage: language, startsWithVoices: voices)
        case .titleAwards(let route, let title, let imdbID, let ceremony): TitleAwardsPage(route: route, title: title, imdbID: imdbID, initialCeremony: ceremony).id(route)
        case .lists(let catalog, let title): InListsPage(route: catalog, title: title)
        case .collections(let route, let title, let anime): RelatedCollectionsPage(route: route, title: title, anime: anime)
        case .tmdbCollection(let id, let name): TMDbCollectionPage(id: id, name: name)
        case .catalogEpisodes(let route, let season): PreviewEpisodesPage(route: route, initialSeason: season)
        case .related(let route, let title): RelatedTitlesPage(route: route, title: title)
        case .companies(let catalog, let title, let animated): CompaniesPage(route: catalog, title: title, animated: animated)
        }
    }
}

/// A page title with the show's name under it.
struct ShowPageTitle: ToolbarContent {
    let title: String
    let subtitle: String
    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
                Text(title).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.app(size: 12)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
                }
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel(subtitle.isEmpty ? title : "\(title), \(subtitle)").accessibilityAddTraits(.isHeader)
        }
    }
}

/// Selectable filter chips: "All 24", "Watched 12"…
struct ShowFilterChip: View {
    let label: String
    let on: Bool
    let action: () -> Void
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        Button(action: action) {
            Text(label).font(.app(size: 15, weight: .semibold)).foregroundStyle(on ? theme.ink : Color(themed: "#e6e1ee"))
                .padding(.horizontal, 16).frame(height: 40)
                .background(on ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.primary.opacity(0.07)), in: Capsule())
                .overlay { if !on { Capsule().strokeBorder(HomeStyle.outline(0.1)) } }
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Episodes

struct EpisodesPage: View {
    let titleID: String
    @State private var season: Int
    @Environment(DiaryStore.self) private var store
    @AppStorage("hideSpoilers") private var hideSpoilers = true
    @AppStorage("episodesPageGrid") private var grid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Filter { case all, watched, toWatch }
    @State private var filter = Filter.all
    @State private var openGroups = Set<String>()
    @State private var details = SavedEpisodeDetailsController()
    @State private var revealed = Set<String>()
    @State private var selected: Episode?
    @State private var sheetEpisode: Episode?
    @State private var forward = true
    @State private var showNotes = false
    @State private var confirmSeason = false
    @State private var preparing = false
    @State private var seasonError: String?
    init(titleID: String, initialSeason: Int) { self.titleID = titleID; _season = State(initialValue: initialSeason) }

    var body: some View {
        Group {
            if let title = store.title(titleID) { content(title) }
            else { ContentUnavailableView("Title unavailable", systemImage: "film") }
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
    }
    private func content(_ title: MediaTitle) -> some View {
        let episodes = store.episodesForSeason(titleID, season: season)
        let watched = store.watchedEpisodeIDs(titleID)
        let dates = EpisodeWatchDates.latest(store, titleID: titleID)
        let nextIndex = episodes.firstIndex { !watched.contains($0.id) && aired($0) }
        return EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 14) {
                seasonCard(title)
                let count = episodes.filter { watched.contains($0.id) }.count
                // All · Watched · To watch in one grey segmented control (every theme, and the same
                // control as the title page); a choice with nothing in it reads dimmer.
                NativeSegmentedControl(segments: [NativeSegment(value: Filter.all, title: "All \(episodes.count)", id: "episodes-filter-all"),
                                                  NativeSegment(value: Filter.watched, title: "Watched \(count)", id: "episodes-filter-watched", dimmed: count == 0),
                                                  NativeSegment(value: Filter.toWatch, title: "To watch \(episodes.count - count)", id: "episodes-filter-towatch", dimmed: episodes.count == count)],
                                       selection: $filter)
                if let seasonError { RetryNotice(message: seasonError) { Task { await prepare(title, force: true) } } }
                else if let error = details.error(for: season) { RetryNotice(message: error) { Task { await reveal(title) } } }
                if episodes.isEmpty {
                    if preparing { DiaryLoadingPlaceholder(label: "Loading season", layout: .list(rows: 6)) }
                    else if seasonError == nil { EpisodeListNote("No episodes yet") }
                }
                else if filter == .all && episodes.count <= EpisodeFolding.shownAtOnce {
                    // Up to 16 episodes show at once; only a longer season folds.
                    list(episodes, title: title, watched: watched, dates: dates, next: nextIndex.map { episodes[$0].id })
                } else if filter == .all {
                    let window = EpisodeWindow(count: episodes.count, focus: nextIndex)
                    if !window.before.isEmpty { group("before", Array(episodes[window.before]), title: title, watched: watched, dates: dates, nextIndex: nextIndex) }
                    list(Array(episodes[window.shown]), title: title, watched: watched, dates: dates, next: nextIndex.map { episodes[$0].id })
                    if !window.after.isEmpty { group("after", Array(episodes[window.after]), title: title, watched: watched, dates: dates, nextIndex: nextIndex) }
                } else {
                    let shown = episodes.filter { filter == .watched ? watched.contains($0.id) : !watched.contains($0.id) }
                    if shown.isEmpty { EpisodeListNote(filter == .watched ? "None watched yet" : "All watched") }
                    list(shown, title: title, watched: watched, dates: dates, next: nextIndex.map { episodes[$0].id })
                }
                if !episodes.isEmpty {
                    Button { confirmSeason = true } label: {
                        Label("Mark season as watched", systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                    }.buttonStyle(.diarySecondary)
                        .disabled(store.writesBlocked || episodes.filter(aired).allSatisfy { watched.contains($0.id) })
                        .accessibilityIdentifier("episodes-mark-season")
                        // Attached to the button so iOS opens it from the button, not the top of the page.
                        .confirmationDialog("Mark every aired episode of season \(season) as watched?", isPresented: $confirmSeason, titleVisibility: .visible) {
                            Button("Mark season as watched") {
                                let count = episodes.filter(aired).count
                                Haptics.play(.success)
                                Task { await store.setSeasonProgress(title, season: season, count: count, watchedAt: store.now) }
                            }
                        }
                        .padding(.top, 6)
                }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }
        .toolbar {
            ShowPageTitle(title: "Episodes", subtitle: title.name)
            ToolbarItem(placement: .topBarTrailing) {
                // Grey, as every layout switch (blue read as "something to do").
                Button { grid.toggle() } label: { DiaryIcon(name: grid ? "list" : "layout-grid", size: 19).foregroundStyle(HomeStyle.primary) }
                    .accessibilityLabel("Show episodes as " + (grid ? "list" : "grid")).accessibilityIdentifier("episodes-page-layout")
                    .haptic(.selection, trigger: grid)
            }
        }
        .task(id: season) {
            await prepare(title)
            guard !Task.isCancelled else { return }
            if hideSpoilers && revealed.isEmpty { await details.loadMissingRuntimes(title, season: season, store: store) }
            else { await reveal(title) }
        }
        .onChange(of: hideSpoilers) { _, hides in if !hides { Task { await reveal(title) } } }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let episode = selected ?? sheetEpisode { sheet(title, episode: episode, episodes: episodes, watched: watched) }
        }
        .onChange(of: selected) { _, episode in if let episode { sheetEpisode = episode } }
        .onChange(of: season) { _, _ in revealed = []; selected = nil; openGroups = [] }
        .sheet(isPresented: $showNotes) { TitleNotesSheet(titleID: titleID) }
    }

    /// The season's episodes, when the diary hasn't them yet (as the title page does).
    private func prepare(_ title: MediaTitle, force: Bool = false) async {
        if store.isPreview && !store.canMutate { return }
        let selected = season
        seasonError = nil
        guard force || SeasonMetadata.needsPreparation(title: title, workspace: store.titleScope(titleID), season: selected, now: store.now) else { preparing = false; return }
        preparing = true; defer { if season == selected { preparing = false } }
        do { try await store.prepareSavedSeason(title, number: selected, force: force) }
        catch { if season == selected, !Task.isCancelled, !(error is CancellationError) { seasonError = FriendlyError.message(error) } }
    }
    private func reveal(_ title: MediaTitle) async {
        let selected = season
        await details.load(selected) { try await store.revealedSeason(title, number: selected) }
    }

    private func seasonCard(_ title: MediaTitle) -> some View {
        let progress = store.seasonProgress(title, season: season)
        return SeasonProgressCard(season: $season, seasons: store.memoized("title.seasons|" + titleID) { EpisodeSelection.seasons(in: store.titleScope(titleID), titleID: titleID) },
                                  watched: progress.watched, total: progress.total, remainingMinutes: progress.remainingMinutes)
    }

    private func list(_ episodes: [Episode], title: MediaTitle, watched: Set<String>, dates: [String: Date], next: String?) -> some View {
        listBody(episodes, title: title, watched: watched, dates: dates, next: next).layoutFade(grid)
    }
    @ViewBuilder private func listBody(_ episodes: [Episode], title: MediaTitle, watched: Set<String>, dates: [String: Date], next: String?) -> some View {
        if grid {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: Gap.gridRow) {
                ForEach(episodes) { episode in
                    EpisodeGridCard(number: episode.number, name: name(episode, watched: watched), artwork: artwork(episode, title: title), hidden: hidden(episode, watched: watched),
                                    state: state(episode, watched: watched, dates: dates, next: next), airedOn: episode.airedOn, runtime: details.runtime(episode),
                                    score: score(episode), onOpen: { open(episode, title: title, watched: watched) }, onToggle: { toggle(episode, title: title, watched: watched) },
                                    fills: true)
                }
            }
        } else {
            LazyVStack(spacing: 10) {
                ForEach(episodes) { episode in
                    EpisodeCardRow(number: episode.number, name: name(episode, watched: watched), artwork: artwork(episode, title: title), hidden: hidden(episode, watched: watched),
                                   state: state(episode, watched: watched, dates: dates, next: next), runtime: details.runtime(episode), score: score(episode),
                                   canToggle: !store.writesBlocked && (watched.contains(episode.id) || aired(episode)),
                                   onOpen: { open(episode, title: title, watched: watched) }, onToggle: { toggle(episode, title: title, watched: watched) })
                }
            }
        }
    }

    /// "Episodes 1 to 11 · All watched": folded until tapped.
    @ViewBuilder private func group(_ key: String, _ episodes: [Episode], title: MediaTitle, watched: Set<String>, dates: [String: Date], nextIndex: Int?) -> some View {
        let open = openGroups.contains(key)
        let left = episodes.filter { !watched.contains($0.id) }
        let allWatched = left.isEmpty
        let minutes = title.runtimeMinutes.map { $0 * left.count }
        VStack(spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { if open { openGroups.remove(key) } else { openGroups.insert(key) } }
            } label: {
                HStack(spacing: 12) {
                    // A stack, not a tick: the ring looked like a button that marks them all, but
                    // the row only opens the list.
                    EpisodeStackIcon()
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Episodes \(episodes.first?.number ?? 0) to \(episodes.last?.number ?? 0)").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        Text(allWatched ? "All watched" : ([left.count.formatted() + " to watch"] + (minutes.map { [DiaryDate.duration($0)] } ?? [])).joined(separator: " · "))
                            .font(.app(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    DiaryIcon(name: "chevron-down", size: 15).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 180 : 0))
                }.padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.07)))
            }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed").accessibilityIdentifier("episodes-group-" + key)
            if open { list(episodes, title: title, watched: watched, dates: dates, next: nextIndex.map { store.episodesForSeason(titleID, season: season)[$0].id }) }
        }
    }

    private func sheet(_ title: MediaTitle, episode: Episode, episodes: [Episode], watched: Set<String>) -> some View {
        EpisodeInfoSheet(title: title, season: season, episodes: episodes, episode: episode,
                                page: { item in
                                    .init(name: name(item, watched: watched), summary: summary(item), artwork: artwork(item, title: title),
                                          hidden: hidden(item, watched: watched), runtime: details.runtime(item), tmdbScore: score(item),
                                          traktScore: title.tmdbId.flatMap { TraktTitleReads.cachedRatings(show: $0, season: season)[item.number] },
                                          watched: watched.contains(item.id), loading: details.isLoading(season),
                                          error: details.error(for: season), retry: { Task { await reveal(title) } })
                                },
                                onToggleWatched: { toggle($0, title: title, watched: watched) },
                                onNeighbour: { neighbour(of: episode, forward: $0, episodes: episodes, title: title) },
                                onNote: { selected = nil; showNotes = true }, onClose: { selected = nil })
            .presentationDetents([.large]).presentationDragIndicator(.visible)
    }

    private func aired(_ episode: Episode) -> Bool { episode.airedOn.map { SeasonAdjustment.validDay($0) && $0 <= EpisodeToday.day(store.now) } ?? false }
    private func hidden(_ episode: Episode, watched: Set<String>) -> Bool { hideSpoilers && !watched.contains(episode.id) && !revealed.contains(episode.id) }
    private func name(_ episode: Episode, watched: Set<String>) -> String {
        if hidden(episode, watched: watched) { return "A story for later" }
        let name = details.episodes[episode.id]?.name ?? episode.name
        return name.isEmpty ? "Episode \(episode.number)" : name
    }
    private func summary(_ episode: Episode) -> String { let text = details.episodes[episode.id]?.overview ?? episode.overview; return text.isEmpty ? "No episode summary available." : text }
    private func artwork(_ episode: Episode, title: MediaTitle) -> String? { details.episodes[episode.id]?.artwork ?? episode.still ?? title.backdrop }
    private func score(_ episode: Episode) -> Double? { details.episodes[episode.id]?.communityScore ?? episode.communityScore }
    private func state(_ episode: Episode, watched: Set<String>, dates: [String: Date], next: String?) -> EpisodeRowState {
        if watched.contains(episode.id) { return .watched(dates[episode.id]) }
        if episode.id == next { return .next }
        return aired(episode) ? .notWatched : .notAired
    }
    private func open(_ episode: Episode, title: MediaTitle, watched: Set<String>) {
        if hidden(episode, watched: watched) { revealed.insert(episode.id) }
        else { selected = episode }
        if details.episodes[episode.id] == nil { Task { await reveal(title) } }
    }
    private func toggle(_ episode: Episode, title: MediaTitle, watched: Set<String>) {
        Haptics.play(watched.contains(episode.id) ? .light : .success)
        Task {
            if watched.contains(episode.id) { await store.unwatchEpisode(episode) }
            else { await store.recordViewing(title, episode: episode, watchedAt: store.now) }
        }
    }
    private func neighbour(of episode: Episode, forward: Bool, episodes: [Episode], title: MediaTitle) {
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }), episodes.indices.contains(index + (forward ? 1 : -1)) else { return }
        let next = episodes[index + (forward ? 1 : -1)]
        revealed.insert(next.id)
        if details.episodes[next.id] == nil { Task { await reveal(title) } }
        self.forward = forward
        // The sheet has already slid to it; animating this too re-animated the whole page behind.
        selected = next
    }
}

// MARK: More like this

/// Every title TMDB recommends for this one, as the app's poster grid.
struct RelatedTitlesPage: View {
    let route: CatalogRoute
    let title: String
    @Environment(DiaryStore.self) private var store
    @State private var items: [CatalogItem]?
    @State private var failure: String?
    var body: some View {
        // Explore's layout: a picture from the titles at the top, then the grid.
        ExploreBrowsePage(title: "More like this", symbol: "sparkles", subtitle: title, artwork: ExploreBrowseHeader.artwork(in: items ?? [])) {
            VStack(alignment: .leading, spacing: 14) {
                if let items {
                    if items.isEmpty { Text("No recommendations for this title yet.").font(.subheadline).foregroundStyle(HomeStyle.secondary) }
                    else { CatalogGrid(items: items, showsLayoutToggle: false) }
                } else if let failure {
                    RetryNotice(message: failure) { Task { await load() } }
                } else { DiaryLoadingPlaceholder(label: "Loading titles", layout: .posterGrid(columns: 3, rows: 3)) }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 100)
        }
            .task(id: route) { await load() }
    }
    private func load() async {
        failure = nil
        do { items = try await store.related(route).items.filter { $0.route != route } } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

// MARK: A preview title's Episodes page

/// The diary models of a title that isn't in your diary, so the title page's own episode sheet can
/// show its episodes (the preview page and its Episodes page use these).
@MainActor enum PreviewDiaryModels {
    /// Without its details (they failed, or are still on their way) it has no name or pictures; its
    /// episodes still open.
    static func title(_ route: CatalogRoute, details: CatalogDetails?) -> MediaTitle? {
        let object: [String: Any] = [
            "id": "preview-\(route.id)", "name": details?.name ?? "", "category": details?.suggestedCategory ?? (route.kind == .tv ? "show" : "movie"),
            "year": details?.year as Any? ?? NSNull(),
            "overview": details?.overview ?? "", "poster": CatalogTools.image(details?.posterPath) as Any? ?? NSNull(),
            "backdrop": CatalogTools.image(details?.backdropPath, size: "w780") as Any? ?? NSNull(), "communityScore": details?.communityScore as Any? ?? NSNull(),
            "tmdbId": route.id, "genres": details?.genres ?? [], "tags": [], "runtimeMinutes": details?.runtimeMinutes as Any? ?? NSNull(),
            "status": "planned", "favorite": false, "queued": false, "score": NSNull(), "notes": "", "deletedAt": NSNull(), "version": 1, "seasons": []
        ]
        return (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(MediaTitle.self, from: $0) }
    }
    /// The same, kept while the season's episodes are the same: the preview's episode sheet asked for them on
    /// every redraw of the page behind it (each swipe), and each episode went through JSON there and back.
    static func keptEpisodes(_ items: [CatalogEpisode], route: CatalogRoute, season: Int, artwork: (CatalogEpisode) -> String?) -> [Episode] {
        let key = "\(route.id)|\(season)|" + items.map { "\($0.number):\($0.name.count):\($0.overview.count):\($0.stillPath ?? "")" }.joined(separator: ",")
        if let kept, kept.key == key { return kept.value }
        let made = episodes(items, route: route, season: season, artwork: artwork)
        kept = (key, made)
        return made
    }
    private static var kept: (key: String, value: [Episode])?
    static func keptTitle(_ route: CatalogRoute, details: CatalogDetails?) -> MediaTitle? {
        if let keptPreview, keptPreview.route == route, keptPreview.name == details?.name { return keptPreview.title }
        let made = title(route, details: details)
        keptPreview = (route, details?.name, made)
        return made
    }
    private static var keptPreview: (route: CatalogRoute, name: String?, title: MediaTitle?)?
    static func episodes(_ items: [CatalogEpisode], route: CatalogRoute, season: Int, artwork: (CatalogEpisode) -> String?) -> [Episode] {
        items.compactMap { episode in
            let object: [String: Any] = [
                "id": "preview-\(route.id)-s\(season)e\(episode.number)", "titleId": "preview-\(route.id)", "season": season, "number": episode.number,
                "name": episode.name, "overview": episode.overview, "airedOn": episode.airedOn as Any? ?? NSNull(),
                "runtimeMinutes": episode.runtimeMinutes as Any? ?? NSNull(),
                "still": artwork(episode) as Any? ?? NSNull(), "hidden": false, "communityScore": episode.communityScore as Any? ?? NSNull()
            ]
            return (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(Episode.self, from: $0) }
        }
    }
}

/// The title page's Episodes page for a title that isn't in your diary: the same season picker,
/// rows or cards, folded "Episodes 1 to N" groups and episode sheet. Progress, Watched / To watch
/// and Mark season as watched need the title in your diary, so they aren't here.
struct PreviewEpisodesPage: View {
    let route: CatalogRoute
    @State private var season: Int
    @Environment(DiaryStore.self) private var store
    @AppStorage("hideSpoilers") private var hideSpoilers = true
    @AppStorage("episodesPageGrid") private var grid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var details: CatalogDetails?
    @State private var detailsError: String?
    @State private var controller: CatalogEpisodeController?
    @State private var openGroups = Set<String>()
    @State private var revealed = Set<Int>()
    @State private var selected: Int?
    @State private var sheetEpisode: Int?
    @State private var forward = true
    private enum Filter { case all, aired }
    @State private var filter = Filter.all
    init(route: CatalogRoute, initialSeason: Int) { self.route = route; _season = State(initialValue: initialSeason) }
    private func makeController() -> CatalogEpisodeController {
        if let controller { return controller }
        let made = CatalogEpisodeController { [store, route] number, reveal in try await store.catalogEpisodes(route, season: number, reveal: reveal) }
        controller = made
        return made
    }

    private var phase: CatalogEpisodeController.Phase { controller?.phase(for: season) ?? .loading }
    /// The episodes the page shows, and the sheet pages through.
    private var listed: [CatalogEpisode] {
        let all = controller?.items(for: season) ?? []
        return filter == .all ? all : all.filter(aired)
    }
    private func loadDetails() async {
        guard details == nil else { return }
        detailsError = nil
        do { details = try await store.browse(route).details }
        catch { if !Task.isCancelled { detailsError = FriendlyError.message(error) } }
    }
    /// Only what failed, the reveal you asked for included.
    private func retry() {
        if details == nil { Task { await loadDetails() } }
        if controller?.error(for: season) != nil || phase == .empty { Task { await makeController().retry(season) } }
    }

    var body: some View {
        let all = controller?.items(for: season) ?? []
        let airedItems = all.filter(aired)
        let items = filter == .all ? all : airedItems
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 14) {
                seasonCard(count: all.count)
                if !all.isEmpty {
                    NativeSegmentedControl(segments: [NativeSegment(value: Filter.all, title: "All \(all.count)", id: "episodes-filter-all"),
                                                      NativeSegment(value: Filter.aired, title: "Aired \(airedItems.count)", id: "episodes-filter-aired")],
                                           selection: $filter)
                }
                if let error = controller?.error(for: season) ?? detailsError { RetryNotice(message: error, retry: retry) }
                switch phase {
                case .loading: DiaryLoadingPlaceholder(label: "Loading season", layout: .list(rows: 6))
                case .empty: EpisodeListNote("No episodes yet")
                case .loaded: if items.isEmpty { EpisodeListNote("None aired yet") }
                case .failed: EmptyView()
                }
                if !items.isEmpty {
                    if items.count <= EpisodeFolding.shownAtOnce {
                        list(items)
                    } else {
                        // A long season: the first episodes, then the rest folded until tapped.
                        let window = EpisodeWindow(count: items.count, focus: 0)
                        list(Array(items[window.shown]))
                        if !window.after.isEmpty { group("after", Array(items[window.after])) }
                    }
                }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .toolbar {
            ShowPageTitle(title: "Episodes", subtitle: details?.name ?? "")
            ToolbarItem(placement: .topBarTrailing) {
                Button { grid.toggle() } label: { DiaryIcon(name: grid ? "list" : "layout-grid", size: 19).foregroundStyle(HomeStyle.primary) }
                    .accessibilityLabel("Show episodes as " + (grid ? "list" : "grid")).accessibilityIdentifier("episodes-page-layout")
                    .haptic(.selection, trigger: grid)
            }
        }
        .task(id: route) { await loadDetails() }
        .task(id: season) { await makeController().load(season, reveal: !hideSpoilers || !revealed.isEmpty) }
        .onChange(of: season) { _, _ in revealed = []; selected = nil; openGroups = [] }
        .onChange(of: hideSpoilers) { _, hides in if !hides { Task { await makeController().load(season, reveal: true) } } }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let number = selected ?? sheetEpisode { sheet(number) }
        }
        .onChange(of: selected) { _, number in if let number { sheetEpisode = number } }
    }

    private func seasonCard(count: Int) -> some View {
        let seasons = details?.seasons ?? []
        let expected = seasons.first(where: { $0.number == season })?.expectedEpisodes ?? 0
        let total = max(count, expected)
        return HStack {
            Menu {
                Picker("Season", selection: $season) {
                    ForEach(seasons, id: \.number) { item in
                        Text(item.number == 0 ? "Specials" : "Season \(item.number)").tag(item.number)
                    }
                }
            } label: {
                Label(season == 0 ? "Specials" : "Season \(season)", systemImage: "chevron.down")
                    .font(.app(size: 16, weight: .semibold)).frame(minHeight: 44)
            }.disabled(seasons.count < 2)
            Spacer()
            if total > 0 { Text(total.counted("episode", "episodes")).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary) }
        }.padding(.horizontal, 14).padding(.vertical, 4).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func list(_ episodes: [CatalogEpisode]) -> some View { listBody(episodes).layoutFade(grid) }
    @ViewBuilder private func listBody(_ episodes: [CatalogEpisode]) -> some View {
        if grid {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)], spacing: Gap.gridRow) {
                ForEach(episodes) { episode in
                    EpisodeGridCard(number: episode.number, name: name(episode), artwork: artwork(episode), hidden: hidden(episode), state: state(episode),
                                    airedOn: episode.airedOn, runtime: episode.runtimeMinutes, score: episode.communityScore,
                                    onOpen: { open(episode) }, onToggle: {}, showsTick: false, fills: true)
                }
            }
        } else {
            LazyVStack(spacing: 10) {
                ForEach(episodes) { episode in
                    EpisodeCardRow(number: episode.number, name: name(episode), artwork: artwork(episode), hidden: hidden(episode), state: state(episode),
                                   runtime: episode.runtimeMinutes, score: episode.communityScore, canToggle: false, onOpen: { open(episode) }, onToggle: {}, showsTick: false)
                }
            }
        }
    }
    /// "Episodes 4 to 12 · 9 to watch": folded until tapped, as on the title page.
    @ViewBuilder private func group(_ key: String, _ episodes: [CatalogEpisode]) -> some View {
        let open = openGroups.contains(key)
        let minutes = details?.runtimeMinutes.map { $0 * episodes.count }
        VStack(spacing: 10) {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { if open { openGroups.remove(key) } else { openGroups.insert(key) } }
            } label: {
                HStack(spacing: 12) {
                    EpisodeStackIcon()
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Episodes \(episodes.first?.number ?? 0) to \(episodes.last?.number ?? 0)").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        Text(([episodes.count.formatted() + " episodes"] + (minutes.map { [DiaryDate.duration($0)] } ?? [])).joined(separator: " · "))
                            .font(.app(size: 13)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    DiaryIcon(name: "chevron-down", size: 15).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 180 : 0))
                }.padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.07)))
            }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed").accessibilityIdentifier("episodes-group-" + key)
            if open { list(episodes) }
        }
    }
    private func sheet(_ number: Int) -> some View {
        let items = listed
        let episodes = PreviewDiaryModels.keptEpisodes(items, route: route, season: season, artwork: artwork)
        let ratings = TraktTitleReads.cachedRatings(show: route.id, season: season)
        return Group {
            if let title = PreviewDiaryModels.keptTitle(route, details: details), let source = items.first(where: { $0.number == number }),
               let episode = episodes.first(where: { $0.number == number }) {
                EpisodeInfoSheet(title: title, season: season, episodes: episodes, episode: episode,
                                 page: { item in
                                     let source = items.first { $0.number == item.number } ?? source
                                     return .init(name: source.name.isEmpty ? "Episode \(item.number)" : source.name,
                                                  summary: source.overview.isEmpty ? "No episode summary available." : source.overview,
                                                  artwork: artwork(source), hidden: false, runtime: source.runtimeMinutes, tmdbScore: source.communityScore,
                                                  traktScore: ratings[item.number], watched: false,
                                                  loading: controller?.revealed != true && controller?.loading == true,
                                                  error: controller?.revealed == true ? nil : controller?.error, retry: retry)
                                 },
                                 onToggleWatched: { _ in }, onNeighbour: { neighbour(of: number, forward: $0) },
                                 onNote: {}, onClose: { selected = nil }, inDiary: false)
                    .presentationDetents([.large]).presentationDragIndicator(.visible)
            } else {
                EpisodeSheetStatus(phase: phase, retry: retry) { selected = nil }
            }
        }
    }
    private func aired(_ episode: CatalogEpisode) -> Bool { episode.airedOn.map { SeasonAdjustment.validDay($0) && $0 <= EpisodeToday.day(store.now) } == true }
    private func hidden(_ episode: CatalogEpisode) -> Bool { hideSpoilers && !revealed.contains(episode.number) }
    private func state(_ episode: CatalogEpisode) -> EpisodeRowState { aired(episode) ? .notWatched : .notAired }
    private func artwork(_ episode: CatalogEpisode) -> String? { CatalogTools.image(episode.stillPath) ?? details.flatMap { CatalogTools.image($0.backdropPath, size: "w780") } }
    private func name(_ episode: CatalogEpisode) -> String { hidden(episode) ? "A story for later" : episode.name.isEmpty ? "Episode \(episode.number)" : episode.name }
    private func open(_ episode: CatalogEpisode) {
        if hidden(episode) { revealed.insert(episode.number); Task { await controller?.load(season, reveal: true) } }
        else { selected = episode.number }
    }
    private func neighbour(of number: Int, forward: Bool) {
        // The sheet's own pages: with Aired picked, the next one could be an episode it hasn't got.
        let items = listed
        guard let index = items.firstIndex(where: { $0.number == number }), items.indices.contains(index + (forward ? 1 : -1)) else { return }
        let next = items[index + (forward ? 1 : -1)]
        revealed.insert(next.number)
        Task { await controller?.load(season, reveal: true) }
        self.forward = forward
        selected = next.number
    }
}

// MARK: Cast and crew

/// A title's wide picture for the top of its own pages (Cast and crew, Awards) when it isn't in your
/// diary: those pages showed the plain symbol for titles you were only previewing.
@MainActor enum TitlePageCover {
    private static var known: [CatalogRoute: String] = [:]
    static func cached(_ route: CatalogRoute) -> String? { known[route] }
    static func load(_ route: CatalogRoute, store: DiaryStore) async -> String? {
        if let saved = known[route] { return saved }
        guard let details = try? await store.browse(route).details else { return nil }
        let image = CatalogTools.image(details.backdropPath, size: "w780") ?? CatalogTools.image(details.posterPath, size: "w780")
        if let image { known[route] = image }
        return image
    }
}

struct CastCreditsPage: View {
    let route: CatalogRoute
    let title: String
    let anime: Bool
    let year: Int?
    var originalLanguage: String? = nil
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var startsWithVoices = false
    private enum Tab: String { case cast = "Cast", crew = "Crew", voices = "Voice cast" }
    @State private var selection: Tab?
    @State private var characters: [AniCharacter]?
    @State private var credits: FullTitleCredits?
    @State private var creditsFailure: String?
    @State private var voiceFailure: String?
    @State private var cover: String?
    private var selected: Tab { selection ?? (startsWithVoices && anime && characters?.isEmpty != true ? .voices : .cast) }

    var body: some View {
        ExploreBrowsePage(title: anime ? "Cast and characters" : "Cast and crew", symbol: "person.2", subtitle: title, artwork: backdrop,
                          titleIdentifier: "cast-credits-title") {
            VStack(alignment: .leading, spacing: 14) {
                NativeSegmentedControl(segments: creditTabs, selection: Binding(
                    get: { selected }, set: { selection = $0 }
                ))
                creditContent.transaction { $0.animation = nil }
            }.padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 40)
        }
            .task(id: route) { await load() }
            .task(id: route) { if savedBackdrop == nil { cover = await TitlePageCover.load(route, store: store) } }
    }
    private var savedBackdrop: String? {
        store.activeTitles.first { $0.tmdbId == route.id && $0.isSeries == (route.kind != .movie) }?.backdrop
    }
    /// The title's backdrop: from your diary, else TMDB's, else the first character's picture.
    private var backdrop: String? {
        savedBackdrop ?? cover ?? TitlePageCover.cached(route) ?? characters?.lazy.compactMap(\.image).first
    }
    private var creditTabs: [NativeSegment<Tab>] {
        var tabs: [Tab] = [.cast, .crew]
        if anime && characters?.isEmpty != true { tabs.insert(.voices, at: 0) }
        return tabs.map { NativeSegment(value: $0, title: $0.rawValue, id: "credits-" + $0.rawValue) }
    }
    @ViewBuilder private var creditContent: some View {
        if selected == .voices {
            if let voiceFailure {
                RetryNotice(message: voiceFailure) { Task { await loadCharacters() } }
            } else if let characters {
                if characters.isEmpty { Text("No voice cast listed yet.").font(.subheadline).foregroundStyle(.secondary) }
                else { characterList(characters) }
            } else {
                DiaryLoadingPlaceholder(label: "Loading voice cast", layout: .list(rows: 5))
            }
        } else if let creditsFailure {
            RetryNotice(message: creditsFailure) { Task { await loadCredits() } }
        } else if let credits {
            let people = selected == .crew ? credits.crew : credits.cast
            if people.isEmpty {
                Text(selected == .crew ? "No crew listed yet." : "No cast listed yet.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                peopleList(people)
            }
        } else {
            DiaryLoadingPlaceholder(label: "Loading credits", layout: .list(rows: 5))
        }
    }

    private func characterList(_ characters: [AniCharacter]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(characters) { character in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        NavigationLink(value: CharacterRoute(id: character.id, sourceTitle: title)) {
                            HStack(spacing: 12) {
                                Artwork(path: character.image, title: character.name)
                                    .frame(width: 72, height: 88).clipShape(RoundedRectangle(cornerRadius: 12))
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(character.name).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                                    if character.role != nil { EpisodeChip(text: character.roleName, accent: character.role == "MAIN") }
                                    if let actor = character.voiceActor {
                                        Text("Voiced by").font(.app(size: 12.5)).foregroundStyle(.secondary)
                                        Text(actor.name).font(.app(size: 14.5, weight: .medium)).foregroundStyle(HomeStyle.primary)
                                    }
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if let actor = character.voiceActor {
                            NavigationLink(value: VoiceActorRoute(id: actor.id, name: actor.name)) {
                                Artwork(path: actor.image, title: actor.name)
                                    .frame(width: 64, height: 78).clipShape(RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.springPress).accessibilityLabel(actor.name)
                        }
                    }
                    ForEach(character.additionalVoiceActors ?? [], id: \.id) { actor in
                        NavigationLink(value: VoiceActorRoute(id: actor.id, name: actor.name)) {
                            HStack(spacing: 10) {
                                Artwork(path: actor.image, title: actor.name)
                                    .frame(width: 34, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                                Text(actor.name).font(.subheadline.weight(.medium)).foregroundStyle(HomeStyle.primary)
                                Spacer(minLength: 0)
                                DiaryIcon(name: "chevron-right", size: 13).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Voiced by " + actor.name)
                    }
                }.padding(10).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.07)))
            }
        }
    }
    private func peopleList(_ people: [FullTitleCredits.Person]) -> some View {
        LazyVStack(spacing: 10) {
            ForEach(people) { person in
                NavigationLink(value: PersonRoute(id: person.id, sourceTitle: title, sourceRole: person.roles.first)) {
                    personRow(name: person.name, roles: person.roles, image: CatalogTools.image(person.profilePath, size: "w185"))
                }.buttonStyle(.plain)
            }
        }
    }
    private func personRow(name: String, roles: [String], image: String?) -> some View {
        HStack(spacing: 12) {
            if image == nil {
                Text(name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined())
                    .font(.app(size: 17, weight: .bold)).foregroundStyle(Color(themed: "#d2c4f4"))
                    .frame(width: 54, height: 54).background(Color(themed: "#2a2440"), in: Circle())
            } else {
                Artwork(path: image, title: name).frame(width: 54, height: 54).clipShape(Circle())
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                if !roles.isEmpty {
                    Text(roles.joined(separator: " · ")).font(.app(size: 13.5))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            DiaryIcon(name: "chevron-right", size: 13).foregroundStyle(.secondary)
        }.padding(12).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.07))).contentShape(Rectangle())
    }
    private func load() async {
        async let people: Void = loadCredits()
        async let voices: Void = loadCharacters()
        _ = await (people, voices)
    }

    private func loadCredits() async {
        guard credits == nil else { return }
        creditsFailure = nil
        do {
            let result = try await store.fullCredits(route)
            try Task.checkCancellation()
            credits = result
        } catch { if !Task.isCancelled { creditsFailure = FriendlyError.message(error) } }
    }

    private func loadCharacters() async {
        guard anime, characters == nil else { return }
        voiceFailure = nil
        do {
            let result = try await AniListClient.shared.characters(title: title, year: year, movie: route.kind == .movie,
                                                                  tmdbID: route.id, full: true, originalLanguage: originalLanguage)
            try Task.checkCancellation()
            characters = result
        } catch { if !Task.isCancelled { voiceFailure = FriendlyError.message(error) } }
    }
}

// MARK: In lists

struct InListsPage: View {
    let route: CatalogRoute
    let title: String
    @Environment(DiaryStore.self) private var store
    @State private var cardWidth: CGFloat = 170
    private enum Tab: String, CaseIterable { case popular = "Popular", recent = "Recent", yours = "Yours" }
    @State private var tab = Tab.popular
    @State private var lists: [CanvasList] = []
    @State private var retry = 0
    @State private var loading = false
    @State private var failure: String?
    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 14) {
                NativeSegmentedControl(segments: Tab.allCases.map {
                    NativeSegment(value: $0, title: $0.rawValue, id: "title-lists-" + $0.rawValue)
                }, selection: $tab)
                if tab == .yours && !store.traktSignedInOnPhone {
                    ConnectTraktForLists()
                } else if loading && lists.isEmpty {
                    DiaryLoadingPlaceholder(label: "Loading lists", layout: .list(rows: 4))
                } else if let failure {
                    RetryNotice(message: failure) { retry += 1 }
                } else if lists.isEmpty {
                    Text(tab == .yours ? "Not in your Trakt lists" : "No public lists yet")
                        .font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).padding(.top, 8)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(lists) { list in
                        ListCollageLink(list: list, width: cardWidth)
                    }
                }.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 68 { cardWidth = (width - 12) / 2 }
                }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbar { ShowPageTitle(title: "In lists", subtitle: title) }
            .task(id: "\(tab.rawValue)-\(retry)-\(store.traktSignedInOnPhone)") { await load() }
    }
    private func load() async {
        loading = true; failure = nil; lists = []
        defer { if !Task.isCancelled { loading = false } }
        do {
            let found: [CanvasList]
            switch tab {
            case .popular: found = try await TitleListsCache.load(store: store, route: route, sort: "popular")
            case .recent: found = try await TitleListsCache.load(store: store, route: route, sort: "updated")
            case .yours:
                guard store.traktSignedInOnPhone else { return }
                let result = try await TraktTitleReads.yourLists(store: store, route: route)
                guard !Task.isCancelled else { return }
                found = result.lists
                if result.incomplete { failure = "Some lists couldn’t be checked." }
            }
            if !Task.isCancelled { lists = found }
        } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

// MARK: Related collections

struct RelatedCollectionsPage: View {
    let route: CatalogRoute
    let title: String
    let anime: Bool
    @Environment(DiaryStore.self) private var store
    @State private var model = RelatedCollectionsModel()
    var body: some View {
        EdgeToEdgeScroll {
            LazyVStack(spacing: 14) {
                ForEach(Array(model.items.enumerated()), id: \.element.id) { index, collection in
                    RelatedCollectionLink(collection: collection, route: route, anime: anime) {
                        RelatedCollectionCard(collection: collection, index: index, showCount: true).frame(height: 132)
                    }
                }
                if model.loaded && model.items.isEmpty {
                    Text(model.needsKey ? "Add your TMDB key in Settings → Connections → TMDB to see related collections." : "TMDB has no related collections for this title.")
                        .font(.subheadline).foregroundStyle(HomeStyle.secondary).multilineTextAlignment(.center)
                }
                if !model.loaded { DiaryLoadingPlaceholder(label: "Loading related collections", layout: .cards(count: 3, height: 132)) }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbar { ShowPageTitle(title: "Related collections", subtitle: title) }
            .task(id: route) { await model.load(store: store, route: route, anime: anime) }
    }
}

/// One TMDb collection (a film series): its films oldest first, each opening its page.
struct TMDbCollectionPage: View {
    let id: Int
    let name: String
    @Environment(DiaryStore.self) private var store
    @State private var collection: TitleCollection?
    @State private var failure: String?
    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 18) {
                if let collection {
                    if !collection.overview.isEmpty {
                        Text(collection.overview).font(.app(size: 14)).lineSpacing(3).foregroundStyle(HomeStyle.soft)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12)], alignment: .leading, spacing: 18) {
                        ForEach(collection.parts, id: \.key) { item in link(item) }
                    }
                } else if let failure {
                    RetryNotice(message: failure) { Task { await load() } }
                } else { DiaryLoadingPlaceholder(label: "Loading the collection", layout: .posterGrid(columns: 3, rows: 2)).padding(.top, 8) }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbar {
                ShowPageTitle(title: name, subtitle: collection.map { $0.parts.count.counted("film", "films") } ?? "TMDb collection")
                ToolbarItem(placement: .topBarTrailing) { SaveListButton(list: .tmdbCollection(id: id, name: name, image: nil), inBar: true) }
            }
            .task(id: id) { await load() }
    }
    @ViewBuilder private func link(_ item: CatalogItem) -> some View {
        if let saved = CatalogTools.libraryIdentity(item, in: store.workspace) {
            CardLink(value: saved) { poster(item) }.buttonStyle(.springPress)
        } else {
            CardLink(value: item.route) { poster(item) }.buttonStyle(.springPress)
        }
    }
    private func poster(_ item: CatalogItem) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(path: item.artwork, title: item.name, initialsOnly: false).aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline))
            Text(item.name).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary).shelfNameLines().padding(.top, 9)
            Text(item.year.map(String.init) ?? "Movie").font(.app(size: 12)).foregroundStyle(HomeStyle.secondary).padding(.top, 4)
        }
    }
    private func load() async {
        failure = nil
        do {
            if let token = TMDBDirect.token(store) { collection = try await TMDBDirect.collection(id, token: token) }
            else { collection = try await store.read(CatalogTools.apiPath("/api/metadata/collection", query: ["id": String(id)])) }
        } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}

// MARK: Companies

struct CompaniesPage: View {
    let route: CatalogRoute
    let title: String
    let animated: Bool
    @Environment(DiaryStore.self) private var store
    private enum Filter: String, CaseIterable { case all = "All", studios = "Studios", networks = "Networks" }
    @State private var filter = Filter.all
    @State private var extras: TitleExtras?
    @State private var failure: String?
    var body: some View {
        let companies = (extras?.companies ?? []).filter { filter == .all || (filter == .networks) == $0.isNetwork }
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    ForEach(Filter.allCases, id: \.self) { item in
                        if item != .networks || extras?.networks.isEmpty == false { ShowFilterChip(label: item.rawValue, on: filter == item) { filter = item } }
                    }
                }
                LazyVStack(spacing: 10) {
                    ForEach(companies, id: \.key) { company in
                        NavigationLink(value: CompanyRoutes.explore(company, kind: route.kind, animated: animated)) {
                            HStack(spacing: 14) {
                                CompanyLogo(company: company).frame(width: 108, height: 66)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(company.name).font(.app(size: 16.5, weight: .semibold)).foregroundStyle(HomeStyle.ink).lineLimit(1)
                                    Text(CompanyRoutes.label(company, animated: animated)).font(.app(size: 13.5)).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                DiaryIcon(name: "chevron-right", size: 13).foregroundStyle(.secondary)
                            }.padding(10).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 18))
                                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.07))).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("companies-page-\(company.key)")
                    }
                }
                if let failure { RetryNotice(message: failure) { Task { await load() } } }
            }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 40)
        }.diaryScreenBackground().navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            .toolbar { ShowPageTitle(title: "Companies", subtitle: title) }
            .task(id: route) { await load() }
    }
    private func load() async {
        failure = nil
        do { extras = try await TitleExtrasCache.load(store: store, route: route) }
        catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
    }
}
