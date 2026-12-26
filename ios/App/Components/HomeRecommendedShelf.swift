import SwiftUI
import TwilDiaryCore

/// Home → Recommended: TMDB's recommendations for the title you watched last, each with how
/// closely it matches that title (shared genres and rating). Design: the section header with a
/// sparkle and "Because you watched …", 128 × 192 posters with a green match pill.
struct HomeRecommendedShelf: View {
    /// Recently watched titles with a TMDB id, newest first; the first that has recommendations is used.
    let seeds: [MediaTitle]
    @Environment(DiaryStore.self) private var store
    @State private var items: [CatalogItem] = []
    @State private var seed: MediaTitle?
    /// The first read has finished (with picks or without).
    @State private var loaded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if !items.isEmpty, let seed {
                VStack(alignment: .leading, spacing: Gap.heading) {
                    HomeSectionHeader(title: "Recommended", icon: "cinemind", subtitle: "Because you watched " + seed.name) {
                        // All of the recommendations for that title (its More like this page), not Explore.
                        NavigationLink(value: ShowPageRoute.related(CatalogRoute(kind: seed.isSeries ? .tv : .movie, id: seed.tmdbId ?? 0), title: seed.name)) { HomeRoundIcon() }.buttonStyle(SectionMoreStyle())
                            .accessibilityLabel("More recommendations").accessibilityIdentifier("home-recommended-more")
                    }
                    // The best match with a wide picture of its own stands over the rest (owner's choice, 25 Dec 2026).
                    let best = Self.best(items)
                    if let best { link(best) { spotlight(best) } }
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(items.filter { $0.key != best?.key }.prefix(12), id: \.key) { item in link(item) { card(item) }.shelfTransition() }
                        }.scrollTargetLayout()
                    }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
                }
            } else if !loaded, !seeds.isEmpty {
                // While it reads: the heading and posters' shapes where the shelf will land. It took no room
                // until then, and appeared in the middle of Home pushing everything under it down.
                VStack(alignment: .leading, spacing: Gap.heading) {
                    HomeSectionHeader(title: "Recommended", icon: "cinemind", subtitle: seeds.first.map { "Because you watched " + $0.name }) { EmptyView() }
                    DiaryLoadingPlaceholder(label: "Loading recommendations", layout: .spotlightShelf)
                }
            } else {
                // A real (zero-height) view, so the task below runs: on an empty Group it never did,
                // and the shelf never loaded.
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        // Nothing to recommend: the room it held closes smoothly.
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: loaded)
        .task(id: seeds.map(\.id)) { await load(); loaded = true }
    }
    @ViewBuilder private func link<Face: View>(_ item: CatalogItem, @ViewBuilder face: () -> Face) -> some View {
        let face = face()
        Group {
            if let saved = CatalogTools.libraryIdentity(item, in: store.workspace) { CardLink(value: saved) { face } } else { CardLink(value: item.route) { face } }
        }.buttonStyle(.springPress).accessibilityIdentifier("home-recommended-\(item.id)")
    }
    /// The best match that has a wide picture, looked for among the first few: further down it's no longer the best.
    static func best(_ items: [CatalogItem]) -> CatalogItem? { items.prefix(4).first { wide($0) != nil } }
    private static func wide(_ item: CatalogItem) -> String? { item.backdrop ?? CatalogTools.image(item.backdropPath, size: "w780") }
    private func spotlight(_ item: CatalogItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: Studio.corner(22), style: .continuous)
        let match = StudioLab.shared.match == .hidden ? nil : RecommendationMatch.percent(seedGenres: seed?.genres ?? [], genres: item.genres, rating: item.rating)
        let score = PosterScores.score(for: item, store: store)
        return Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            .overlay { Artwork(path: Self.wide(item), title: item.name, initialsOnly: false) }
            .overlay { LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).font(.app(size: 22, weight: .bold)).tracking(-0.4).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 7) {
                        if let match { Text("\(match)% match").fontWeight(.bold).foregroundStyle(HomeStyle.match) }
                        if let year = item.year { Text(String(year)) }
                        if let score, score > 0 { HStack(spacing: 3) { Image(systemName: "star.fill").font(.app(size: 11)).foregroundStyle(Color(themed: "#f5c451")); Text(score.formatted(.number.precision(.fractionLength(1)))) } }
                    }.font(.app(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                }.shadow(color: .black.opacity(0.5), radius: 5).padding(.horizontal, 18).padding(.bottom, 15)
            }
            .clipShape(shape).overlay(shape.strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline)).contentShape(shape)
            // On the picture: light text in light mode too.
            .environment(\.colorScheme, .dark)
            .wantsPosterScore(item, known: score, store: store)
            .accessibilityElement(children: .combine)
    }
    private func card(_ item: CatalogItem) -> some View {
        let match = RecommendationMatch.percent(seedGenres: seed?.genres ?? [], genres: item.genres, rating: item.rating)
        let score = PosterScores.score(for: item, store: store)
        // Design Lab's Recommended match: a pill on the poster, green in the caption (one badge per
        // poster, the rating), or not shown.
        let place = StudioLab.shared.match
        return HomePoster(artwork: item.poster ?? CatalogTools.image(item.posterPath), name: item.name,
                          subtitle: [item.year.map(String.init), kindName(item)].compactMap { $0 }.joined(separator: " · "), score: score,
                          match: place == .inCaption ? match : nil) {
            if place == .onPoster { HomeMatchBadge(percent: match) }
        }.wantsPosterScore(item, known: score, store: store)
    }
    private func kindName(_ item: CatalogItem) -> String {
        // TMDB's own mark (Japanese and animated); a title read without it falls back to the genre.
        let anime = item.isAnime ?? (item.genres?.contains("Animation") == true)
        if anime { return item.mediaType == .movie ? "Anime movie" : "Anime" }
        return item.mediaType == .movie ? "Movie" : "Show"
    }
    private func load() async {
        let watched = Set(store.workspace.activeTitles.filter { $0.status == "completed" }.compactMap(\.tmdbId))
        // TMDB's recommendations for the title (the same list as its page's More like this). A title
        // with none (or a failed read) falls through to the next recent one, so the shelf still shows.
        for candidate in seeds.prefix(4) {
            guard let tmdb = candidate.tmdbId,
                  let related = try? await store.related(CatalogRoute(kind: candidate.isSeries ? .tv : .movie, id: tmdb)) else { continue }
            let found = related.items.filter { !watched.contains($0.id) }
                .sorted { RecommendationMatch.percent(seedGenres: candidate.genres, genres: $0.genres, rating: $0.rating) > RecommendationMatch.percent(seedGenres: candidate.genres, genres: $1.genres, rating: $1.rating) }
            if !found.isEmpty { seed = candidate; items = found; return }
        }
    }
}
