import SwiftUI
import UIKit
import TwilDiaryCore

/// One episode, opened from a show page or its Episodes page (owner's design, 24 December 2026): its picture to
/// the edges with Close and Share on it, the show and number, name, rating, summary, one wide Mark watched, when
/// you watched it, Rate, Note and More, and the episodes before and after it with their pictures.
/// The season's episodes are pages side by side: swipe (or tap one of those two) and the next one slides in
/// beside the current one while the buttons at the top and foot stay put.
struct EpisodeInfoSheet: View {
    /// What one page shows for an episode (the parent knows names, art, spoilers and plays).
    struct Page {
        var name: String
        var summary: String
        var artwork: String?
        var hidden: Bool
        var runtime: Int? = nil
        var tmdbScore: Double?
        var traktScore: Double?
        var watched: Bool
        /// Its details are on their way, or couldn't be read (and how to ask again).
        var loading = false
        var error: String? = nil
        var retry: (() -> Void)? = nil
    }
    let title: MediaTitle
    let season: Int
    let episodes: [Episode]
    /// The episode on screen; the parent updates it as you page.
    let episode: Episode
    let page: (Episode) -> Page
    let onToggleWatched: (Episode) -> Void
    let onNeighbour: (_ forward: Bool) -> Void
    /// A hidden one's Reveal.
    let onReveal: (Episode) -> Void
    let onNote: () -> Void
    let onClose: () -> Void
    /// False on a preview page (the title isn't in your diary): no Mark watched, Rate, Note or history.
    var inDiary = true
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The page on screen. Set before the first frame, so the sheet opens on the tapped episode
    /// instead of drawing the first one and jumping.
    @State private var position: String?
    @State private var expanded = Set<String>()
    @State private var myRatings: [String: Int?] = [:]
    /// Ratings saved on this iPhone, read once (not from UserDefaults on every draw of every page).
    @State private var savedRatings: [String: Int]

    init(title: MediaTitle, season: Int, episodes: [Episode], episode: Episode, page: @escaping (Episode) -> Page,
         onToggleWatched: @escaping (Episode) -> Void, onNeighbour: @escaping (_ forward: Bool) -> Void, onReveal: @escaping (Episode) -> Void,
         onNote: @escaping () -> Void, onClose: @escaping () -> Void, inDiary: Bool = true) {
        self.title = title; self.season = season; self.episodes = episodes; self.episode = episode; self.page = page
        self.onToggleWatched = onToggleWatched; self.onNeighbour = onNeighbour; self.onReveal = onReveal; self.onNote = onNote; self.onClose = onClose
        self.inDiary = inDiary
        _position = State(initialValue: episode.id)
        _savedRatings = State(initialValue: EpisodeRatings.all)
    }
    @State private var ratingError: String?
    @State private var rating = false
    /// The episode whose watch dates are open (to change one).
    @State private var dating: Episode?
    /// TheTVDB's synopsis by episode, where it says something TMDB's doesn't.
    @State private var tvdbSummaries: [String: String] = [:]
    /// The source picked per episode (TMDB's unless changed).
    @State private var summarySource: [String: SynopsisSource] = [:]
    /// What the pages show when TMDB has no synopsis.
    static let noSummary = "No episode summary available."

    /// Near black in Native Dark (iOS's own sheet is a mid grey, which the picture would fade into like fog), white in Light.
    static var page: Color { ThemeStore.current.native ? ThemePalette.adaptive(dark: 0.048, light: 1) : HomeStyle.round }
    private var myRating: Int? { myRating(episode) }
    private func myRating(_ item: Episode) -> Int? { myRatings[item.id] ?? savedRatings[item.id] }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 0) {
                    ForEach(episodes, id: \.id) { item in
                        ScrollView { pageView(item, page(item)) }.scrollIndicators(.hidden)
                            .containerRelativeFrame(.horizontal)
                            .id(item.id)
                    }
                }.scrollTargetLayout()
            }.scrollIndicators(.hidden).scrollTargetBehavior(.paging)
                .scrollPosition(id: $position)
                // A swipe counts once it has come to rest on a page.
                .onScrollPhaseChange { _, phase in if phase == .idle { settle() } }
            Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.7)
            pager.padding(.horizontal, 14).padding(.vertical, 8)
                // Anchored at the bottom, by the actions, so the choices open there rather than at the top.
                .confirmationDialog("Rate episode \(episode.number)", isPresented: $rating, titleVisibility: .visible) {
                    ForEach((1...10).reversed(), id: \.self) { value in Button("\(value)") { rate(value) } }
                    if myRating != nil { Button("Remove rating", role: .destructive) { rate(nil) } }
                } message: { Text("Saved to Trakt.") }
        }.background(Self.page.ignoresSafeArea())
            .overlay(alignment: .top) { header }
            .onChange(of: episode.id) { _, id in if position != id { position = id } }
            .task(id: episode.id) { ratingError = nil }
            // Again once a hidden one is revealed.
            .task(id: "\(episode.id)|\(page(episode).hidden)") { await loadTVDBSummary(episode) }
            .sheet(item: $dating) { item in WatchDatesSheet(titleID: title.id, episodeID: item.id, heading: "Episode \(item.number)") }
            .accessibilityAction(named: "Next episode") { go(true) }
            .accessibilityAction(named: "Previous episode") { go(false) }
    }

    private func pageView(_ item: Episode, _ p: Page) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // It fades into the page, whatever the page's colour, and the words begin on its foot.
            EpisodePicture(episode: shown(item, p), corner: 0, eye: 34, blur: 22).frame(height: 262)
                .overlay(alignment: .top) { LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom).frame(height: 90) }
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.42), .init(color: .black.opacity(0.18), location: 0.84), .init(color: .clear, location: 0.98)], startPoint: .top, endPoint: .bottom) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(title.name + " · " + Self.place(season: season, number: item.number, count: episodes.count)).font(.app(size: 13, weight: .bold)).foregroundStyle(HomeStyle.chipText).lineLimit(2)
                Text(p.hidden ? "Episode \(item.number)" : p.name).font(.app(size: 28, weight: .bold)).tracking(-0.6).foregroundStyle(HomeStyle.primary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader).accessibilityIdentifier("episode-sheet-name").padding(.top, 4)
                facts(item, p).padding(.top, 9)
                summaryText(item, p).padding(.top, 13)
                if inDiary { watchButton(item, p).padding(.top, 18) }
                if inDiary, let history = history(item) { historyRow(history).padding(.top, 2) }
                if inDiary { actions(item, p).padding(.top, 10) }
                if item.id == episode.id, let ratingError { Text(ratingError).font(.footnote).foregroundStyle(HomeStyle.secondary).padding(.top, 8) }
            }.padding(.horizontal, 20).padding(.top, -34).padding(.bottom, 16)
        }
    }
    /// The episode as the shared pictures and the two at the foot show it.
    private func shown(_ item: Episode, _ p: Page) -> EpisodeShown {
        EpisodeShown(number: item.number, name: p.hidden ? "" : p.name, artwork: p.artwork, hidden: p.hidden, state: .notWatched, airedOn: item.airedOn, runtime: nil, score: nil, summary: "")
    }
    private func index(_ id: String?) -> Int? { episodes.firstIndex { $0.id == id } }
    /// ‹ › and the accessibility actions: slide to the neighbour and tell the parent at once.
    private func go(_ forward: Bool) {
        guard let from = index(episode.id), episodes.indices.contains(from + (forward ? 1 : -1)) else { return }
        let target = episodes[from + (forward ? 1 : -1)].id
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.38)) { position = target }
        onNeighbour(forward)
    }
    /// After a swipe comes to rest: the page it rests on becomes the current episode.
    private func settle() {
        guard let to = index(position), let from = index(episode.id), to != from else { return }
        onNeighbour(to > from)
    }

    /// Close and Share, over the picture; they stay put while the pages slide.
    private var header: some View {
        HStack {
            Button(action: onClose) { glass("xmark", size: 15) }.buttonStyle(.plain)
                .accessibilityLabel("Close").accessibilityIdentifier("episode-sheet-close")
            Spacer()
            ShareLink(item: shareText(episode, page(episode))) { glass("square.and.arrow.up", size: 17) }.buttonStyle(.plain).accessibilityLabel("Share episode")
        }.padding(.horizontal, 16).padding(.top, 20)
    }
    private func glass(_ symbol: String, size: CGFloat) -> some View {
        Image(systemName: symbol).font(.app(size: size, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            .frame(width: 44, height: 44).glassEffect(.regular.interactive(), in: Circle()).contentShape(Circle())
    }

    private func facts(_ item: Episode, _ p: Page) -> some View {
        // Design: the source's logo and score (14 pt bold), then "· 24 min · 2022" in 14 pt #b4b3c2.
        let traktScore = p.traktScore, tmdbScore = p.tmdbScore, myRating = myRating(item)
        return HStack(spacing: 10) {
            if let traktScore {
                HStack(spacing: 6) { BrandLogo(service: .trakt, size: 22); Text(traktScore.formatted(.number.precision(.fractionLength(1)))).foregroundStyle(RatingCircles.color(traktScore)) }
                    .font(.app(size: 14, weight: .bold)).foregroundStyle(HomeStyle.primary)
            } else if let tmdbScore {
                HStack(spacing: 6) { BrandLogo(service: .tmdb, size: 22); Text(tmdbScore.formatted(.number.precision(.fractionLength(1)))).foregroundStyle(RatingCircles.color(tmdbScore)) }
                    .font(.app(size: 14, weight: .bold)).foregroundStyle(HomeStyle.primary)
            }
            let rest = [(p.runtime ?? item.runtimeMinutes).map { "\($0) min" }, Self.airDay(item.airedOn)].compactMap { $0 }
            ForEach(Array(rest.enumerated()), id: \.offset) { index, part in
                if index > 0 || (traktScore ?? tmdbScore) != nil { Text("·").font(.app(size: 14)).foregroundStyle(Color(themed: "#5a5a66")) }
                Text(part).font(.app(size: 14)).foregroundStyle(HomeStyle.dateChipText)
            }
            if let myRating {
                Spacer(minLength: 4)
                HStack(spacing: 3) { Image(systemName: "star.fill"); Text("\(myRating)") }.foregroundStyle(RatingCircles.color(Double(myRating)))
                    .font(.app(size: 14, weight: .semibold)).accessibilityLabel("Your rating \(myRating)")
            }
        }.lineLimit(1).minimumScaleFactor(0.8)
    }
    /// "S2 E3 of 10"; without the "of" where a season's numbers go on from the last ("E25 of 12").
    static func place(season: Int, number: Int, count: Int) -> String { "S\(season) E\(number)" + (number <= count ? " of \(count)" : "") }
    /// "31 Jan 2025", or "Airs 4 Mar 2027".
    static func airDay(_ day: String?, now: Date = .now) -> String? {
        guard let day, let date = DiaryDate.parse(day + "T12:00:00Z") else { return nil }
        return (date > now ? "Airs " : "") + date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    @ViewBuilder private func summaryText(_ item: Episode, _ p: Page) -> some View {
        // TMDB's synopsis, and TheTVDB's where it differs (it stands in when TMDB has none).
        let tmdb = p.summary == Self.noSummary ? "" : p.summary
        let tvdb = tvdbSummaries[item.id]
        let sources: [SynopsisSource] = (tmdb.isEmpty ? [] : [.tmdb]) + (tvdb == nil ? [] : [.tvdb])
        let shown = summarySource[item.id].flatMap { sources.contains($0) ? $0 : nil } ?? sources.first ?? .tmdb
        let synopsis = shown == .tvdb ? (tvdb ?? p.summary) : p.summary
        let text = p.hidden ? (inDiary ? "Its story is hidden until you’ve watched it." : "Its story is hidden.") : synopsis
        let expanded = expanded.contains(item.id)
        let choice = !p.hidden && sources.count > 1
        VStack(alignment: .leading, spacing: 2) {
            if !p.hidden, sources.isEmpty, p.loading {
                ProgressView().frame(minHeight: 32).accessibilityLabel("Loading episode")
            } else if !p.hidden, sources.isEmpty, let error = p.error {
                Text(error).font(.app(size: 16)).foregroundStyle(HomeStyle.soft).fixedSize(horizontal: false, vertical: true)
                if let retry = p.retry {
                    Button("Retry", action: retry).buttonStyle(.glass).padding(.top, 8).accessibilityIdentifier("episode-sheet-retry")
                }
            } else {
            Text(text).font(.app(size: 16)).lineSpacing(3).foregroundStyle(HomeStyle.soft)
                .lineLimit(expanded ? nil : 3).fixedSize(horizontal: false, vertical: true)
                .id(shown).transition(.opacity)
                .accessibilityIdentifier("episode-summary-\(item.number)")
            if p.hidden {
                Button("Reveal") { withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { onReveal(item) } }
                    .font(.app(size: 16, weight: .semibold)).foregroundStyle(theme.accent).frame(minHeight: 44).contentShape(Rectangle()).padding(.bottom, -8).accessibilityIdentifier("episode-sheet-reveal-\(item.number)")
            } else if !expanded && (text.count > 150 || choice) {
                Button("More") { withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { _ = self.expanded.insert(item.id) } }
                    .font(.app(size: 16, weight: .semibold)).foregroundStyle(theme.accent).frame(minHeight: 32)
            } else if expanded && choice {
                HStack {
                    Spacer(minLength: 0)
                    SynopsisSwitcher(sources: sources, shown: shown) { source in
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { summarySource[item.id] = source }
                    }
                }.padding(.top, 6)
            }
            }
        }
    }
    /// TheTVDB's synopsis of the episode on screen (asked once, kept on the phone), unless it's
    /// hidden as a spoiler or says the same as TMDB's.
    private func loadTVDBSummary(_ item: Episode) async {
        guard let tmdb = title.tmdbId, title.isSeries, tvdbSummaries[item.id] == nil, !store.isPreview else { return }
        let p = page(item)
        guard !p.hidden else { return }
        guard let text = await Synopses.tvdbEpisode(tmdb: tmdb, season: season, number: item.number, store: store), !Task.isCancelled else { return }
        // Also when it says the same as TMDB's (TMDB took many from TheTVDB): the choice is there.
        tvdbSummaries[item.id] = text
    }

    private struct History { let latest: Date?; let plays: Int }
    private func history(_ item: Episode) -> History? {
        let plays = store.titleScope(title.id).activeEvents.filter { $0.episodeId == item.id }
        guard !plays.isEmpty else { return nil }
        let latest = plays.compactMap { DiaryDate.parse($0.watchedAt ?? $0.recordedAt) }.max()
        return History(latest: latest, plays: plays.count)
    }
    private func historyRow(_ history: History) -> some View {
        Button {
            onClose()
            router.push(HistoryRoute(query: title.name), tab: router.selectedTab)
        } label: {
            HStack(spacing: 8) {
                Text([history.latest.map { $0.diaryTime(date: .abbreviated) } ?? "Date unknown", history.plays.counted("play", "plays")].joined(separator: " · "))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.app(size: 12, weight: .bold))
            }.font(.app(size: 14)).foregroundStyle(HomeStyle.dateChipText).padding(.horizontal, 4).frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("episode-sheet-history")
    }

    private func watchButton(_ item: Episode, _ p: Page) -> some View {
        Button { onToggleWatched(item) } label: {
            Label(p.watched ? "Watched" : "Mark watched", systemImage: p.watched ? "checkmark" : "plus")
                .contentTransition(.interpolate).animation(reduceMotion ? nil : .smooth(duration: 0.3), value: p.watched)
        }.buttonStyle(WatchCapsuleStyle(look: p.watched ? .done : .filled)).disabled(store.writesBlocked)
            .accessibilityHint(p.watched ? "Marks it unwatched" : "").accessibilityIdentifier("episode-sheet-watched")
    }
    private func actions(_ item: Episode, _ p: Page) -> some View {
        let watched = p.watched, myRating = myRating(item), canRate = title.tmdbId != nil && title.isSeries
        return HStack(spacing: 0) {
            Button { rating = true } label: { actionLabel(myRating.map { "Rated \($0)" } ?? "Rate", icon: "star", tint: myRating.map { RatingCircles.color(Double($0)) }) }
                .buttonStyle(.springPress).disabled(!canRate).opacity(canRate ? 1 : 0.45)
            divider
            Button(action: onNote) { actionLabel("Note", icon: "notebook-pen", tint: title.notes.isEmpty ? nil : HomeStyle.chipText) }.buttonStyle(.springPress)
            divider
            Menu {
                Button(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "xmark.circle" : "checkmark.circle") { onToggleWatched(item) }
                    .disabled(store.writesBlocked)
                if watched, store.canChangeWatchDates {
                    Button("Watch date…", systemImage: "calendar") { dating = item }.disabled(store.writesBlocked)
                }
                ShareLink(item: shareText(item, p)) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Watch history", systemImage: "clock.arrow.circlepath") {
                    onClose()
                    router.push(HistoryRoute(query: title.name), tab: router.selectedTab)
                }
            } label: { actionLabel("More", icon: "ellipsis", tint: nil) }.accessibilityLabel("More episode actions")
        }
    }
    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 0.7, height: 44) }
    private func actionLabel(_ label: String, icon: String, tint: Color?) -> some View {
        VStack(spacing: 5) {
            DiaryIcon(name: icon, size: 22).foregroundStyle(tint ?? HomeStyle.primary)
            Text(label).font(.app(size: 13, weight: tint == nil ? .regular : .semibold)).foregroundStyle(tint ?? HomeStyle.soft).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, minHeight: 62).contentShape(Rectangle())
    }

    private var pager: some View {
        let at = index(episode.id) ?? 0
        func beside(_ place: Int) -> EpisodeShown? { episodes.indices.contains(place) ? shown(episodes[place], page(episodes[place])) : nil }
        return HStack(spacing: 10) {
            EpisodeBeside(episode: beside(at - 1), forward: false) { go(false) }
            EpisodeBeside(episode: beside(at + 1), forward: true) { go(true) }
        }
    }
    private func shareText(_ item: Episode, _ p: Page) -> String { "\(title.name) · S\(season)E\(item.number)" + (p.hidden ? "" : " · " + p.name) }

    private func rate(_ value: Int?) {
        guard let show = title.tmdbId else { return }
        let target = episode
        ratingError = nil
        Task {
            do {
                try await TraktTitleReads.rateEpisode(store: store, show: show, season: season, episode: target.number, episodeID: target.id, rating: value)
                myRatings[target.id] = .some(value)
            } catch { if target.id == episode.id { ratingError = FriendlyError.message(error) } }
        }
    }
}
