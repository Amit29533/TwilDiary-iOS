import SwiftUI
import TwilDiaryCore

/// Ratings from MDBList (IMDb, TMDB, Trakt, Letterboxd, MyAnimeList, Rotten Tomatoes, Metacritic…),
/// each with its service's mark and its own scale (IMDb 7.3, Trakt 77%, Letterboxd 3.5). Scrolls
/// sideways when there are more than fit. Without MDBList, TMDB's score stands alone.
struct RatingsStrip<PersonalRating: View>: View {
    let scores: [MDBListSyncEngine.SourceScore]
    var tmdbFallback: Double?
    private let personalRating: PersonalRating
    private let hasPersonalRating: Bool

    init(scores: [MDBListSyncEngine.SourceScore], tmdbFallback: Double? = nil, @ViewBuilder personalRating: () -> PersonalRating) {
        self.scores = scores; self.tmdbFallback = tmdbFallback
        self.personalRating = personalRating(); self.hasPersonalRating = true
    }

    init(scores: [MDBListSyncEngine.SourceScore], tmdbFallback: Double? = nil) where PersonalRating == EmptyView {
        self.scores = scores; self.tmdbFallback = tmdbFallback
        self.personalRating = EmptyView(); self.hasPersonalRating = false
    }

    private struct Item: Identifiable { let id: String; let source: String; let text: String }

    private var items: [Item] {
        var seen = Set<String>()
        var result: [Item] = []
        for score in scores {
            let key = Self.canonical(score.source)
            guard !seen.contains(key), let text = Self.text(source: key, value: score.value, score: score.score) else { continue }
            seen.insert(key); result.append(Item(id: key, source: key, text: text))
        }
        if result.isEmpty, let tmdbFallback, tmdbFallback > 0 {
            result.append(Item(id: "tmdb", source: "tmdb", text: tmdbFallback.formatted(.number.precision(.fractionLength(1)))))
        }
        let sources = result.map(\.source)
        return result.filter { !Self.isExtra($0.source, among: sources) }.sorted { Self.order($0.source) < Self.order($1.source) }
    }

    var body: some View {
        let items = items
        if hasPersonalRating || !items.isEmpty {
            // The viewport stays inside the identity column beside the poster.
            // Keep each score intact and scroll rather than shrink or wrap it.
            ScrollView(.horizontal, showsIndicators: false) {
                row(items).fixedSize(horizontal: true, vertical: false)
            }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 44)
                .accessibilityIdentifier("title-ratings")
        }
    }

    private func row(_ items: [Item]) -> some View {
        HStack(spacing: 14) {
            ForEach(items) { item in
                HStack(spacing: 5) {
                    RatingSourceMark(source: item.source).frame(width: item.source == "imdb" ? 34 : 21, height: 21)
                    Text(item.text).font(.app(size: 14.5, weight: .semibold)).foregroundStyle(.white).monospacedDigit()
                        .lineLimit(1).fixedSize()
                }.accessibilityElement(children: .ignore)
                    .accessibilityLabel(Self.name(item.source) + " " + item.text)
            }
            personalRating
        }.padding(.vertical, 2)
    }

    static func canonical(_ source: String) -> String {
        let value = source.lowercased().replacingOccurrences(of: " ", with: "")
        switch value {
        case "mal", "myanimelist": return "myanimelist"
        case "tomatoes", "rottentomatoes", "rt": return "tomatoes"
        case "tomatoesaudience", "popcorn", "audience": return "popcorn"
        case "metacriticuser", "metacriticusers", "metacritic-user", "metacritic_user": return "metacriticuser"
        default: return value
        }
    }
    static func order(_ source: String) -> Int {
        ["tmdb", "myanimelist", "imdb", "trakt", "letterboxd", "tomatoes", "popcorn", "metacritic", "metacriticuser", "rogerebert"].firstIndex(of: source) ?? 99
    }
    /// Metacritic's users only where its critics have no score: both have the same mark, on two scales.
    static func isExtra(_ source: String, among all: [String]) -> Bool { source == "metacriticuser" && all.contains("metacritic") }
    static func name(_ source: String) -> String {
        switch source {
        case "tmdb": "TMDB"; case "imdb": "IMDb"; case "trakt": "Trakt"; case "letterboxd": "Letterboxd"
        case "myanimelist": "MyAnimeList"; case "tomatoes": "Rotten Tomatoes"; case "popcorn": "Audience score"
        case "metacritic": "Metacritic"; case "metacriticuser": "Metacritic users"; case "rogerebert": "Roger Ebert"
        default: source.capitalized
        }
    }
    /// Each service's own scale: percentages for Trakt and Rotten Tomatoes, out of 5 for
    /// Letterboxd, out of 10 for IMDb, TMDB and MyAnimeList, out of 100 for Metacritic.
    static func text(source: String, value: Double?, score: Double?) -> String? {
        func one(_ number: Double) -> String { number.formatted(.number.precision(.fractionLength(1))) }
        switch source {
        case "trakt", "tomatoes", "popcorn":
            guard let number = value ?? score, number > 0 else { return nil }
            return "\(Int(number.rounded()))%"
        case "metacritic":
            guard let number = value ?? score, number > 0 else { return nil }
            return "\(Int(number.rounded()))"
        case "letterboxd", "rogerebert":
            if let value, value > 0 { return one(value) }
            guard let score, score > 0 else { return nil }
            return one(score / (source == "rogerebert" ? 25 : 20))
        default:
            if let value, value > 0 { return one(value > 10 ? value / 10 : value) }
            guard let score, score > 0 else { return nil }
            return one(score / 10)
        }
    }
}

/// A small mark for a rating source, drawn in each service's colours (the services this app
/// already has a logo for use it).
struct RatingSourceMark: View {
    let source: String
    var body: some View {
        GeometryReader { proxy in
            let size = min(proxy.size.width, proxy.size.height)
            Group {
                switch source {
                case "tmdb": BrandLogo(service: .tmdb, size: size)
                case "trakt": BrandLogo(service: .trakt, size: size)
                // Each source's own logo (downloaded from its site), not a redrawn stand-in.
                case "imdb":
                    Image("brand-imdb").resizable().scaledToFit().frame(width: proxy.size.width, height: size)
                case "myanimelist": BrandLogo(service: .myanimelist, size: size)
                case "letterboxd": BrandLogo(service: .letterboxd, size: size)
                case "tomatoes": BrandLogo(service: .rottenTomatoes, size: size)
                case "popcorn":
                    // Rotten Tomatoes' audience score: its logo with a popcorn badge.
                    BrandLogo(service: .rottenTomatoes, size: size).overlay(alignment: .bottomTrailing) { Text("🍿").font(.app(size: size * 0.42)).offset(x: size * 0.15, y: size * 0.12) }
                case "metacritic", "metacriticuser": BrandLogo(service: .metacritic, size: size)
                default:
                    Text(String(source.prefix(2)).uppercased()).font(.app(size: size * 0.38, weight: .bold)).foregroundStyle(.white)
                        .frame(width: size, height: size).background(Color.primary.opacity(0.15), in: RoundedRectangle(cornerRadius: size * 0.22))
                }
            }.frame(width: proxy.size.width, height: proxy.size.height)
        }.accessibilityHidden(true)
    }
}

/// MDBList's ratings for a title, kept for six hours: a page you come back to shows them at once
/// instead of clearing and asking MDBList again (its free plan has a daily request limit).
/// A failed read isn't kept, so the next visit tries again.
@MainActor enum CriticScores {
    private static var cache: [String: (at: Date, scores: [MDBListSyncEngine.SourceScore])] = [:]

    static func canLoad(_ store: DiaryStore) -> Bool {
        #if DEBUG
        if store.isPreview && ProcessInfo.processInfo.arguments.contains("--ui-delayed-critics") { return true }
        #endif
        return store.providerSettings.mdblist.isAuthenticated
    }

    static func load(store: DiaryStore, tmdbId: Int, isSeries: Bool) async -> [MDBListSyncEngine.SourceScore] {
        guard canLoad(store) else { return [] }
        #if DEBUG
        if store.isPreview && ProcessInfo.processInfo.arguments.contains("--ui-delayed-critics") {
            try? await Task.sleep(for: .seconds(5))
            return [("imdb", 8.3), ("tomatoes", 97.0), ("metacritic", 82.0), ("letterboxd", 4.1)].map {
                .init(source: $0.0, value: $0.1, score: nil, votes: nil)
            }
        }
        #endif
        let key = (isSeries ? "tv:" : "movie:") + String(tmdbId)
        if let entry = cache[key], Date.now.timeIntervalSince(entry.at) < 6 * 3600 { return entry.scores }
        let config = await store.freshProviderConfig(.mdblist)
        guard let summary = try? await store.directClient.fetchMDBListRatings(config: config, tmdbId: tmdbId, isSeries: isSeries) else { return [] }
        let scores = summary.ratings.filter { ($0.score ?? 0) > 0 || ($0.value ?? 0) > 0 }
        if cache.count >= 300 { cache.removeAll() }
        cache[key] = (.now, scores)
        return scores
    }
}
