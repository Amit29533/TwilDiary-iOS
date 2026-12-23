import Foundation
import TwilDiaryCore

/// A show's ratings across all its episodes, from IMDb, TMDB and Trakt, for the title page's rating
/// chart: each source's score for the whole show, and each episode's score and votes, on TMDB's
/// episodes. A source's score is only used for an episode it is surely about (`place`).
struct SeriesRatings: Sendable {
    enum Source: String, CaseIterable, Sendable { case imdb = "IMDb", tmdb = "TMDB", trakt = "Trakt" }
    struct Score: Sendable, Equatable {
        let value: Double
        let votes: Int
    }
    struct Episode: Sendable, Identifiable {
        let index: Int
        let season: Int
        let number: Int
        let name: String?
        let scores: [Source: Score]
        var id: Int { index }
        /// The plain average of the sources that rated it.
        var overall: Double? { scores.isEmpty ? nil : scores.values.map(\.value).reduce(0, +) / Double(scores.count) }
        var votes: Int { scores.values.map(\.votes).reduce(0, +) }
        func score(_ source: Source?) -> Double? { source.map { scores[$0]?.value } ?? overall }
    }
    /// The rated ones.
    let episodes: [Episode]
    let show: [Source: Score]
    /// Every episode the show has, rated or not. Nil while a season couldn't be read: it isn't known.
    var total: Int? = nil
    /// The sources with episode scores to draw.
    var sources: [Source] { Source.allCases.filter { source in episodes.filter { $0.scores[source] != nil }.count >= 2 } }
    var overallShow: Score? {
        guard !show.isEmpty else { return nil }
        return Score(value: show.values.map(\.value).reduce(0, +) / Double(show.count), votes: show.values.map(\.votes).reduce(0, +))
    }
    /// "16 episodes" with all of them rated, "12 of 16 rated" with some, "12 rated" when the rest
    /// aren't known.
    var countText: String {
        guard let total else { return "\(episodes.count) rated" }
        return episodes.count >= total ? episodes.count.counted("episode", "episodes") : "\(episodes.count) of \(total) rated"
    }

    // MARK: Lining a source's episodes up with TMDB's

    /// One of TMDB's episodes: its place, its own id and the day it aired.
    struct Slot: Sendable, Equatable {
        let season: Int
        let number: Int
        var id: Int? = nil
        var aired: String? = nil
    }
    /// One of another source's: its place there, its score, and TMDB's id or the day where it says.
    struct Rated: Sendable, Equatable {
        let season: Int
        let number: Int
        let score: Score
        var tmdbID: Int? = nil
        var aired: String? = nil
    }

    static func align(_ base: [(season: Int, number: Int)], _ theirs: [(season: Int, number: Int, score: Score)]) -> [Int: Score] {
        place(base.map { Slot(season: $0.season, number: $0.number) }, theirs.map { Rated(season: $0.season, number: $0.number, score: $0.score) })
    }
    /// Each of their scores by the index of the TMDB episode it is for: by TMDB's id, else by the day
    /// it aired, else (IMDb gives neither) by numbers that agree. One that could be about another
    /// episode is left out: no score is better than the wrong one.
    static func place(_ base: [Slot], _ theirs: [Rated], anime: Bool = false, today: String = "9999-12-31", complete: Bool = true) -> [Int: Score] {
        // Specials are numbered by no common rule, and aren't on the chart.
        let rows = theirs.filter { $0.season > 0 && $0.number > 0 }
        guard !base.isEmpty, !rows.isEmpty else { return [:] }
        let ids = Dictionary(base.enumerated().compactMap { index, slot in slot.id.map { ($0, index) } }, uniquingKeysWith: { first, _ in first })
        let known = rows.contains { $0.tmdbID.map { ids[$0] != nil } == true }
        let dated = rows.filter { day($0.aired) != nil }.count >= 2 && base.filter { day($0.aired) != nil }.count >= 2
        guard known || dated else { return byNumber(base, rows, anime: anime, today: today, complete: complete) }

        var placed: [Int: Score] = [:], rest: [Rated] = []
        for row in rows {
            if let index = row.tmdbID.flatMap({ ids[$0] }) { if placed[index] == nil { placed[index] = row.score } }
            else { rest.append(row) }
        }
        // The same number, and aired within two days (time zones move a day).
        let positions = positions(base)
        var unplaced: [Rated] = []
        for row in rest {
            if let index = positions[Place(row.season, row.number)], placed[index] == nil, let a = day(row.aired), let b = day(base[index].aired), abs(a - b) <= 2 {
                placed[index] = row.score
            } else { unplaced.append(row) }
        }
        // Numbered differently: the only episode of that day on both sides.
        let ours = Dictionary(grouping: base.indices.filter { day(base[$0].aired) != nil }, by: { day(base[$0].aired)! })
        let days = Dictionary(grouping: rows.compactMap { day($0.aired) }, by: { $0 }).mapValues(\.count)
        for row in unplaced {
            guard let on = day(row.aired), days[on] == 1, let match = ours[on], match.count == 1, placed[match[0]] == nil else { continue }
            placed[match[0]] = row.score
        }
        return placed
    }

    private struct Place: Hashable {
        let season: Int, number: Int
        init(_ season: Int, _ number: Int) { self.season = season; self.number = number }
    }
    private static func positions(_ base: [Slot]) -> [Place: Int] {
        Dictionary(base.enumerated().map { (Place($0.element.season, $0.element.number), $0.offset) }, uniquingKeysWith: { first, _ in first })
    }
    /// By season and number, for a source that says nothing else. A season is used when it ends where
    /// TMDB's does; past one that doesn't, later seasons may be other episodes and aren't.
    private static func byNumber(_ base: [Slot], _ rows: [Rated], anime: Bool, today: String, complete: Bool) -> [Int: Score] {
        let ours = Dictionary(grouping: base, by: \.season), theirs = Dictionary(grouping: rows, by: \.season)
        let positions = positions(base)
        let moreSeasons = (theirs.keys.max() ?? 0) > (ours.keys.max() ?? 0)
        var placed: [Int: Score] = [:]
        for season in theirs.keys.sorted() {
            guard let mine = ours[season], let rated = theirs[season], let last = rated.map(\.number).max() else {
                // Between ours, one TMDB doesn't have: what follows is split some other way.
                if complete, season < ours.keys.max() ?? 0 { break }
                continue
            }
            guard rated.allSatisfy({ positions[Place(season, $0.number)] != nil }) else { break }
            // How far it has aired by TMDB, and whether long enough ago for the votes to be in.
            let aired = mine.filter { slot in slot.aired.map { !$0.isEmpty && $0.prefix(10) <= today.prefix(10) } ?? false }
            if let end = aired.map(\.number).max() {
                let short = last < end - 3
                if short, anime || moreSeasons { break }
                // Everyone voted and it still ends elsewhere: two episodes counted as one, or the other way.
                let settled = aired.compactMap({ day($0.aired) }).max().flatMap { newest in day(today).map { $0 - newest > 30 } } ?? false
                if last < end, settled, (rated.map(\.score.votes).min() ?? 0) >= 200 { continue }
            }
            for row in rated { if let index = positions[Place(season, row.number)], placed[index] == nil { placed[index] = row.score } }
        }
        if placed.count == rows.count || !complete { return placed }
        return byOrder(base, rows, today: today) ?? placed
    }
    /// The same episodes in the same order, only cut into seasons differently (one long season against
    /// several): the counts match exactly, nothing is missing in between, and one side's seasons end
    /// where the other's do.
    private static func byOrder(_ base: [Slot], _ rows: [Rated], today: String) -> [Int: Score]? {
        let theirs = rows.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        guard let theirEnds = ends(theirs.map { Place($0.season, $0.number) }) else { return nil }
        let order = base.indices.sorted { (base[$0].season, base[$0].number) < (base[$1].season, base[$1].number) }
        let aired = order.filter { index in base[index].aired.map { !$0.isEmpty && $0.prefix(10) <= today.prefix(10) } ?? false }
        for pool in [order, aired] where pool.count == theirs.count {
            guard let ourEnds = ends(pool.map { Place(base[$0].season, base[$0].number) }), ourEnds != theirEnds,
                  ourEnds.isSubset(of: theirEnds) || theirEnds.isSubset(of: ourEnds) else { continue }
            return Dictionary(uniqueKeysWithValues: zip(pool, theirs.map(\.score)))
        }
        return nil
    }
    /// How many episodes have gone by at the end of each season; nil when any number is missing. A
    /// season starts at 1, or carries on from the one before.
    private static func ends(_ places: [Place]) -> Set<Int>? {
        var ends = Set<Int>(), previous: Place?
        for (offset, place) in places.enumerated() {
            if let before = previous, before.season == place.season {
                guard place.number == before.number + 1 else { return nil }
            } else {
                guard place.number == 1 || (previous != nil && place.number == offset + 1) else { return nil }
                if previous != nil { ends.insert(offset) }
            }
            previous = place
        }
        ends.insert(places.count)
        return ends
    }
    /// "2024-03-09…" as a count of days.
    static func day(_ text: String?) -> Int? {
        guard let text else { return nil }
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        let y = parts[1] <= 2 ? parts[0] - 1 : parts[0], m = (parts[1] + 9) % 12
        return 365 * y + y / 4 - y / 100 + y / 400 + (m * 306 + 5) / 10 + parts[2] - 1
    }
}

/// What has been read of a show's ratings so far. Each part is nil until it has answered, so only what
/// failed is asked for again, and a missing rating isn't taken for a failed one.
struct SeriesRatingsParts: Sendable {
    struct Details: Sendable {
        var score: SeriesRatings.Score?
        var imdbID: String?
        var anime = false
        var seasons: [Int]
    }
    struct Row: Sendable {
        let slot: SeriesRatings.Slot
        let name: String?
        let score: SeriesRatings.Score?
    }
    struct Series: Sendable {
        var score: SeriesRatings.Score?
        var episodes: [SeriesRatings.Rated] = []
    }
    var details: Details?
    var rows: [Int: [Row]] = [:]
    /// IMDb's episodes and its score for the show come from two places.
    var imdbEpisodes: [SeriesRatings.Rated]?
    var imdbShow: Series?
    var trakt: Series?

    var missingSeasons: [Int] { (details?.seasons ?? []).filter { rows[$0] == nil } }
    var episodesComplete: Bool { details != nil && missingSeasons.isEmpty }
    var complete: Bool { episodesComplete && trakt != nil && (details?.imdbID == nil || (imdbEpisodes != nil && imdbShow != nil)) }

    /// An older read's answer for what this one didn't get.
    mutating func fill(from old: SeriesRatingsParts) {
        if details == nil { details = old.details }
        for season in missingSeasons { rows[season] = old.rows[season] }
        imdbEpisodes = imdbEpisodes ?? old.imdbEpisodes
        imdbShow = imdbShow ?? old.imdbShow
        trakt = trakt ?? old.trakt
    }
    /// Trakt's scores under TMDB's numbers, for the episode sheets.
    func traktScores(today: String) -> [Int: SeriesRatings.Score] {
        SeriesRatings.place(base.map(\.slot), trakt?.episodes ?? [], anime: details?.anime == true, today: today, complete: episodesComplete)
    }
    var base: [Row] { (details?.seasons ?? []).flatMap { rows[$0] ?? [] } }

    func ratings(today: String) -> SeriesRatings? {
        let base = base, slots = base.map(\.slot), anime = details?.anime == true
        var scores: [SeriesRatings.Source: [Int: SeriesRatings.Score]] = [:]
        scores[.tmdb] = Dictionary(uniqueKeysWithValues: base.enumerated().compactMap { index, row in row.score.map { (index, $0) } })
        scores[.imdb] = SeriesRatings.place(slots, imdbEpisodes ?? [], anime: anime, today: today, complete: episodesComplete)
        scores[.trakt] = traktScores(today: today)
        let episodes = base.enumerated().map { index, row in
            var mine: [SeriesRatings.Source: SeriesRatings.Score] = [:]
            for source in SeriesRatings.Source.allCases { if let score = scores[source]?[index] { mine[source] = score } }
            return SeriesRatings.Episode(index: index + 1, season: row.slot.season, number: row.slot.number, name: row.name, scores: mine)
        }.filter { !$0.scores.isEmpty }
        var show: [SeriesRatings.Source: SeriesRatings.Score] = [:]
        show[.tmdb] = details?.score; show[.imdb] = imdbShow?.score; show[.trakt] = trakt?.score
        guard episodes.count >= 2 || !show.isEmpty else { return nil }
        return SeriesRatings(episodes: episodes, show: show, total: episodesComplete ? base.count : nil)
    }
}

/// Where the parts come from. Each throws when it couldn't be read, and answers empty when there's none.
struct SeriesRatingsFeed: Sendable {
    var details: @MainActor @Sendable () async throws -> SeriesRatingsParts.Details
    /// At most twenty seasons at once. One left out of the answer counts as not read.
    var seasons: @MainActor @Sendable ([Int]) async throws -> [Int: [SeriesRatingsParts.Row]]
    var imdbEpisodes: @MainActor @Sendable (String) async throws -> [SeriesRatings.Rated]
    var imdbShow: @MainActor @Sendable (String) async throws -> SeriesRatings.Score?
    var trakt: @MainActor @Sendable () async throws -> SeriesRatingsParts.Series
}

/// Keeps shows' ratings for the session: a whole read for six hours; one with a part missing is shown
/// as it is, and only that part asked for again, after 30 seconds, then a minute, up to 15.
@MainActor final class SeriesRatingsReader {
    private struct Entry {
        var parts: SeriesRatingsParts
        var fresh: Bool
        var misses: Int
        var started: Date
        var next: Date
    }
    static let keep: TimeInterval = 21_600
    private var kept: [Int: Entry] = [:]
    private var running: [Int: Task<Void, Never>] = [:]
    private let now: () -> Date
    /// Before the one quick second try at the show itself, while the chart's place is still held.
    private let quick: Duration
    init(quick: Duration = .seconds(2), now: @escaping () -> Date = { .now }) { self.quick = quick; self.now = now }

    func parts(_ show: Int) -> SeriesRatingsParts? { kept[show]?.parts }
    func cached(_ show: Int) -> SeriesRatings? { kept[show]?.parts.ratings(today: DiaryDate.day(now())) }
    /// How long until it's worth asking again; nil once everything has been read.
    func wait(_ show: Int) -> TimeInterval? {
        guard let entry = kept[show], !entry.fresh else { return nil }
        return max(0, entry.next.timeIntervalSince(now()))
    }
    func load(_ show: Int, imdbID: String?, feed: SeriesRatingsFeed) async -> SeriesRatings? {
        if let task = running[show] { await task.value; return cached(show) }
        if let entry = kept[show], now() < entry.next { return cached(show) }
        // Not the page's own task: one that closes leaves the read to finish for the next.
        let task = Task { await read(show, imdbID: imdbID, feed: feed) }
        running[show] = task
        await task.value
        running[show] = nil
        return cached(show)
    }
    private func read(_ show: Int, imdbID: String?, feed: SeriesRatingsFeed) async {
        let old = kept[show]
        // All of it again once it's old; until then, only what's missing.
        let again = old.map { now().timeIntervalSince($0.started) >= Self.keep } ?? true
        let started = again ? now() : old?.started ?? now()
        var parts = again ? SeriesRatingsParts() : old?.parts ?? SeriesRatingsParts()
        if parts.details == nil { parts.details = try? await feed.details() }
        if parts.details == nil, old == nil {
            try? await Task.sleep(for: quick)
            parts.details = try? await feed.details()
        }
        if parts.details?.imdbID == nil { parts.details?.imdbID = imdbID }

        let have = parts
        async let trakt = Self.part(have.trakt) { try await feed.trakt() }
        async let imdbEpisodes = Self.part(have.imdbEpisodes) { try await Self.known(have.details?.imdbID, feed.imdbEpisodes) }
        async let imdbShow = Self.part(have.imdbShow) { SeriesRatingsParts.Series(score: try await Self.known(have.details?.imdbID, feed.imdbShow)) }
        let missing = parts.missingSeasons
        for start in stride(from: 0, to: missing.count, by: 20) {
            guard let rows = try? await feed.seasons(Array(missing[start..<min(start + 20, missing.count)])) else { continue }
            parts.rows.merge(rows) { _, new in new }
        }
        parts.trakt = await trakt
        parts.imdbEpisodes = await imdbEpisodes
        parts.imdbShow = await imdbShow

        let fresh = parts.complete, misses = fresh ? 0 : (old?.misses ?? 0) + 1
        if !fresh, again, let old { parts.fill(from: old.parts) }
        if kept.count >= 60, kept[show] == nil, let oldest = kept.min(by: { $0.value.started < $1.value.started })?.key { kept[oldest] = nil }
        kept[show] = Entry(parts: parts, fresh: fresh, misses: misses, started: started,
                           next: now().addingTimeInterval(fresh ? Self.keep : min(900, 30 * pow(2, Double(misses - 1)))))
    }
    private struct Unknown: Error {}
    private static func known<T: Sendable>(_ id: String?, _ read: @MainActor @Sendable (String) async throws -> T) async throws -> T {
        guard let id else { throw Unknown() }
        return try await read(id)
    }
    private static func part<T: Sendable>(_ have: T?, _ read: @MainActor @Sendable () async throws -> T) async -> T? {
        if let have { return have }
        return try? await read()
    }
}

/// The title page's ratings, from the real sources.
@MainActor enum SeriesRatingsLoader {
    private static let reader = SeriesRatingsReader()

    static func cached(_ tmdb: Int) -> SeriesRatings? { reader.cached(tmdb) }
    static func wait(_ tmdb: Int) -> TimeInterval? { reader.wait(tmdb) }
    static func load(tmdb: Int, imdbID: String?, store: DiaryStore) async -> SeriesRatings? {
        guard !store.isPreview else { return nil }
        // TMDB's episodes are what the rest are placed on.
        guard let token = TMDBDirect.token(store) else { return nil }
        let ratings = await reader.load(tmdb, imdbID: imdbID, feed: feed(tmdb, token: token))
        if let parts = reader.parts(tmdb), parts.trakt != nil { remember(tmdb, parts: parts, today: DiaryDate.day(.now)) }
        return ratings
    }

    private static func feed(_ tmdb: Int, token: String) -> SeriesRatingsFeed {
        SeriesRatingsFeed(details: {
            let data = try await TMDBDirect.object("tv/\(tmdb)", query: ["language": "en-US", "append_to_response": "external_ids"], token: token)
            let votes = data["vote_count"] as? Int ?? 0
            let genres = (data["genres"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? Int }
            let seasons = (data["seasons"] as? [[String: Any]] ?? []).compactMap { $0["season_number"] as? Int }.filter { $0 > 0 }.sorted()
            return .init(score: (data["vote_average"] as? Double).flatMap { votes > 0 ? SeriesRatings.Score(value: $0, votes: votes) : nil },
                         imdbID: ((data["external_ids"] as? [String: Any])?["imdb_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                         anime: genres.contains(16) && ["ja", "zh", "cn", "ko"].contains(data["original_language"] as? String ?? ""),
                         seasons: seasons)
        }, seasons: { numbers in
            let data = try await TMDBDirect.object("tv/\(tmdb)", query: ["language": "en-US", "append_to_response": numbers.map { "season/\($0)" }.joined(separator: ",")], token: token)
            var rows: [Int: [SeriesRatingsParts.Row]] = [:]
            for number in numbers {
                guard let episodes = (data["season/\(number)"] as? [String: Any])?["episodes"] as? [[String: Any]] else { continue }
                rows[number] = episodes.compactMap { episode -> SeriesRatingsParts.Row? in
                    guard let place = episode["episode_number"] as? Int else { return nil }
                    let votes = episode["vote_count"] as? Int ?? 0, value = episode["vote_average"] as? Double ?? 0
                    return .init(slot: .init(season: number, number: place, id: episode["id"] as? Int, aired: episode["air_date"] as? String),
                                 name: episode["name"] as? String, score: votes >= 3 && value > 0 ? .init(value: value, votes: votes) : nil)
                }
            }
            return rows
        }, imdbEpisodes: { id in
            // The community dataset's episodes.
            try await IMDbEpisodeRatings.shared.seasons(showID: id).flatMap { season, points in
                points.map { SeriesRatings.Rated(season: season, number: $0.episode, score: .init(value: $0.score, votes: $0.votes ?? 0)) }
            }
        }, imdbShow: { try await imdbSummary($0) }, trakt: {
            try await traktSeries(tmdb: tmdb)
        })
    }
    /// Keeps Trakt's scores for the episode sheets, under the numbers those use.
    static func remember(_ tmdb: Int, parts: SeriesRatingsParts, today: String) {
        let base = parts.base
        for (season, rows) in Dictionary(grouping: parts.traktScores(today: today), by: { base[$0.key].slot.season }) {
            TraktTitleReads.remember(show: tmdb, season: season, points: rows.filter { $0.value.votes >= EpisodeRatingAgreement.traktVotes }
                .map { EpisodeRatingPoint(episode: base[$0.key].slot.number, score: $0.value.value, votes: $0.value.votes) })
        }
    }

    private static func imdbSummary(_ id: String) async throws -> SeriesRatings.Score? {
        var request = URLRequest(url: URL(string: "https://caching.graphql.imdb.com/")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("twildiary", forHTTPHeaderField: "x-imdb-client-name")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "query": "query($id: ID!) { title(id: $id) { ratingsSummary { aggregateRating voteCount } } }", "variables": ["id": id]])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answer = root["data"] as? [String: Any] else { throw URLError(.badServerResponse) }
        guard let summary = (answer["title"] as? [String: Any])?["ratingsSummary"] as? [String: Any],
              let value = (summary["aggregateRating"] as? NSNumber)?.doubleValue, let votes = summary["voteCount"] as? Int, votes > 0 else { return nil }
        return .init(value: value, votes: votes)
    }

    /// The show and every episode with its votes (public, TwilDiary's app ID).
    private static func traktSeries(tmdb: Int) async throws -> SeriesRatingsParts.Series {
        guard let clientID = ProviderAppIDs.id(for: .trakt) else { return .init() }
        func get(_ path: String) async throws -> Any? {
            guard let url = URL(string: "https://api.trakt.tv" + path) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("2", forHTTPHeaderField: "trakt-api-version")
            request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return try JSONSerialization.jsonObject(with: data)
            case 404: return nil
            default: throw URLError(.badServerResponse)
            }
        }
        let found = (try await get("/search/tmdb/\(tmdb)?type=show") as? [[String: Any]]) ?? []
        guard let ids = found.compactMap({ ($0["show"] as? [String: Any])?["ids"] as? [String: Any] }).first(where: { ($0["tmdb"] as? Int) == tmdb }),
              let trakt = ids["trakt"] as? Int else { return .init() }
        let summary = try await get("/shows/\(trakt)?extended=full") as? [String: Any]
        let show = summary.flatMap { row -> SeriesRatings.Score? in
            guard let value = (row["rating"] as? NSNumber)?.doubleValue, let votes = row["votes"] as? Int, votes > 0 else { return nil }
            return .init(value: value, votes: votes)
        }
        let seasons = (try await get("/shows/\(trakt)/seasons?extended=episodes,full") as? [[String: Any]]) ?? []
        let episodes = seasons.flatMap { season -> [SeriesRatings.Rated] in
            guard let number = season["number"] as? Int, number > 0 else { return [] }
            return ((season["episodes"] as? [[String: Any]]) ?? []).compactMap { episode in
                guard let episodeNumber = episode["number"] as? Int, let value = (episode["rating"] as? NSNumber)?.doubleValue,
                      let votes = episode["votes"] as? Int, votes >= EpisodeRatingAgreement.traktVotes, value > 0 else { return nil }
                return .init(season: number, number: episodeNumber, score: .init(value: value, votes: votes),
                             tmdbID: (episode["ids"] as? [String: Any])?["tmdb"] as? Int, aired: episode["first_aired"] as? String)
            }
        }
        return .init(score: show, episodes: episodes)
    }
}
