import Foundation
import TwilDiaryCore

// MARK: What your diary says you like

/// Your diary as recommending reads it: how much you like each title (your rating, how lately you
/// watched it, favourites, Planned and dropped), by TMDB id. Worked out on the phone; nothing is sent.
struct JellyTaste: Sendable {
    struct Signal: Sendable {
        let name: String
        let movie: Bool
        /// Above 0 pulls similar titles closer, below 0 pushes them away.
        var weight: Double
        var score: Double?
        var lastWatched: Date?
        /// Seen (a film watched, a show finished or on the go), so it isn't picked as something new.
        var seen = false
        var planned = false
        var genres: Set<String> = []
    }
    var signals: [String: Signal] = [:]
    static let empty = JellyTaste()

    static func key(_ tmdb: Int, movie: Bool) -> String { (movie ? "movie:" : "tv:") + String(tmdb) }

    /// How a rating counts: 8 and up strongly for, below 5 against, the middle barely.
    static func weight(score: Double) -> Double {
        switch score {
        case 8...: 0.6 + min(2, score - 8) * 0.2
        case 7..<8: 0.25
        case 6..<7: 0.05
        case 5..<6: -0.1
        default: -0.4 - (5 - max(1, score)) * 0.12
        }
    }
    /// A watch counts whole now and fades over months, never quite to nothing.
    static func recency(_ date: Date?, now: Date) -> Double {
        guard let date else { return 0.5 }
        return 0.4 + 0.6 * exp(-max(0, now.timeIntervalSince(date)) / (180 * 86_400))
    }

    static func build(_ workspace: Workspace, now: Date = .now) -> JellyTaste {
        // The latest watch of each title: the times are ISO text, so the largest is the latest, and only
        // that one is turned into a date.
        var latest: [String: String] = [:], watched = Set<String>()
        for event in workspace.events where event.revokedAt == nil {
            watched.insert(event.titleId)
            if let at = event.watchedAt, at > (latest[event.titleId] ?? "") { latest[event.titleId] = at }
        }
        var taste = JellyTaste()
        for title in workspace.titles where title.deletedAt == nil {
            guard let tmdb = title.tmdbId else { continue }
            let last = latest[title.id].flatMap { DiaryDate.parse($0) }
            let hasWatched = watched.contains(title.id) || title.status == "completed"
            var weight = 0.0
            if let score = title.score, score > 0 { weight = Self.weight(score: score) } else if hasWatched { weight = 0.25 }
            // Fading is for what a watch says; a dislike doesn't fade.
            if weight > 0 { weight *= recency(last, now: now) }
            if title.favorite { weight += 0.5 }
            if title.status == "planned" { weight += 0.2 }
            if title.status == "dropped" { weight = min(weight, 0) - 0.5 }
            taste.signals[key(tmdb, movie: !title.isSeries)] = Signal(
                name: title.name, movie: !title.isSeries, weight: max(-1, min(1.4, weight)), score: title.score, lastWatched: last,
                seen: hasWatched || ["watching", "dropped"].contains(title.status), planned: title.status == "planned",
                genres: Set(title.genres.map { $0.lowercased() }))
        }
        return taste
    }

    func signal(_ entry: JellyIndexEntry) -> Signal? {
        guard let tmdb = entry.tmdb, entry.item.kind == "Movie" || entry.item.kind == "Series" else { return nil }
        return signals[Self.key(tmdb, movie: entry.item.kind == "Movie")]
    }
    func signal(_ item: JellyfinClient.Item) -> Signal? {
        guard item.kind == "Movie" || item.kind == "Series",
              let tmdb = item.ProviderIds?.first(where: { $0.key.lowercased() == "tmdb" }).flatMap({ Int($0.value) }) else { return nil }
        return signals[Self.key(tmdb, movie: item.kind == "Movie")]
    }
    /// Seen in the diary or in Jellyfin.
    func seen(_ item: JellyfinClient.Item) -> Bool { item.UserData?.Played == true || signal(item)?.seen == true }
}

/// Titles you asked to see less of (long-press → Less like this): never picked, and their kind picked less.
enum JellyLessLike {
    static let key = "jellyspace.lessLike"
    /// Read apart from JellyHidden's, which keeps the last list it decoded for the home's own.
    static func all(_ raw: String) -> [String: String] { (try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8))) ?? [:] }
    static var current: [String: String] { all(UserDefaults.standard.string(forKey: key) ?? "{}") }
    static func add(_ id: String, name: String) { change { $0[id] = name } }
    static func remove(_ id: String) { change { $0[id] = nil } }
    private static func change(_ edit: (inout [String: String]) -> Void) {
        var items = current
        edit(&items)
        UserDefaults.standard.set(JellyHidden.encode(items), forKey: key)
    }
}

// MARK: The rows made from it

/// One row of picks: its heading and every title in it, best first.
struct JellyPickRow: Sendable, Identifiable, Equatable, Codable {
    let id: String
    let title: String
    let items: [JellyfinClient.Item]
    /// A short line on a poster ("2 left"), or your own rating, by item.
    var badges: [String: String] = [:]
    var ratings: [String: Double] = [:]
    static func == (a: Self, b: Self) -> Bool {
        a.id == b.id && a.title == b.title && a.badges == b.badges && a.ratings == b.ratings && a.items.map(\.Id) == b.items.map(\.Id)
    }
}

/// The rows picked from your diary for one page: the home (every library), or one library's own.
/// A title is in one of Top picks, Because you rated, Planned and Under two hours only.
struct JellyPicks: Sendable, Equatable, Codable {
    /// The best of what you haven't seen (the top poster, and a library page's first row).
    var top: JellyPickRow?
    var because: JellyPickRow?
    var planned: JellyPickRow?
    var almost: JellyPickRow?
    var short: JellyPickRow?
    var again: JellyPickRow?
    var genres: [JellyGenreTile] = []
}

/// A genre as a picture tile: its name, and a title of its own whose wide picture it shows.
struct JellyGenreTile: Sendable, Equatable, Codable, Identifiable {
    let name: String
    let cover: JellyfinClient.Item?
    var id: String { name }
    static func == (a: Self, b: Self) -> Bool { a.name == b.name && a.cover?.Id == b.cover?.Id }
}

enum JellyPicker {
    /// How much the people you like most are in a title, by item id.
    typealias People = [String: Double]

    /// The features two titles can share, each weighing more the rarer it is on this server.
    static func features(_ entry: JellyIndexEntry, in index: JellyLibraryIndex, genreCounts: [String: Int]) -> [String: Double] {
        var out: [String: Double] = [:]
        let total = Double(index.entries.count + 1)
        for genre in entry.genres { out["g:" + genre] = 0.6 + 0.4 * log(total / Double((genreCounts[genre] ?? 0) + 1)) }
        for tag in entry.tags { out["t:" + tag] = 0.7 * index.tagIDF(tag) }
        for studio in entry.studios { out["s:" + studio] = 0.8 }
        if let date = entry.date { out["d:" + String(Calendar.current.component(.year, from: date) / 10)] = 0.35 }
        out["k:" + entry.item.kind] = 0.2
        return out
    }
    private static func length(_ features: [String: Double]) -> Double { max(0.001, features.values.reduce(0) { $0 + $1 * $1 }.squareRoot()) }

    /// Every title scored against what you like: the middle of all your likes and dislikes together, the
    /// closest few of your likes on their own (you can love both horror and romance), its public rating,
    /// people you follow, and a little that changes with the day.
    struct Scored: Sendable {
        let entry: JellyIndexEntry
        let score: Double
        let features: [String: Double]
    }
    static func score(in index: JellyLibraryIndex, taste: JellyTaste, people: People = [:], lessLike: Set<String> = [],
                      day: String = JellyRecommender.today, now: Date = .now) -> [Scored] {
        var genreCounts: [String: Int] = [:]
        for entry in index.entries { for genre in entry.genres { genreCounts[genre, default: 0] += 1 } }
        var profile: [String: Double] = [:]
        var likes: [(weight: Double, features: [String: Double])] = []
        var rows: [(entry: JellyIndexEntry, features: [String: Double])] = []
        for entry in index.entries where entry.titled {
            let own = features(entry, in: index, genreCounts: genreCounts), size = length(own)
            let unit = own.mapValues { $0 / size }
            rows.append((entry, unit))
            var weight = taste.signal(entry)?.weight
            // Jellyfin's own hearts and ticks, for what the diary doesn't have.
            if weight == nil, entry.played { weight = 0.2 * JellyTaste.recency(entry.lastPlayed, now: now) }
            if entry.item.UserData?.IsFavorite == true { weight = min(1.4, (weight ?? 0) + 0.4) }
            if lessLike.contains(entry.item.Id) { weight = -0.8 }
            guard let weight, weight != 0 else { continue }
            for (name, value) in unit { profile[name, default: 0] += value * weight }
            if weight > 0.2 { likes.append((weight, unit)) }
        }
        // Liked titles that aren't on this server still say something, by their genres.
        let here = Set(rows.compactMap { row in row.entry.tmdb.map { JellyTaste.key($0, movie: row.entry.item.kind == "Movie") } })
        for (key, signal) in taste.signals where !here.contains(key) && !signal.genres.isEmpty {
            let share = 1 / Double(signal.genres.count).squareRoot()
            for genre in signal.genres { profile["g:" + genre, default: 0] += signal.weight * share * 0.5 }
        }
        let size = length(profile)
        // The likes that say most, so a diary of thousands stays quick.
        likes = Array(likes.sorted { $0.weight > $1.weight }.prefix(60))
        return rows.compactMap { row in
            guard !lessLike.contains(row.entry.item.Id), ["Movie", "Series"].contains(row.entry.item.kind) else { return nil }
            let overall = row.features.reduce(0) { $0 + $1.value * (profile[$1.key] ?? 0) } / size
            let near = likes.map { like in like.weight * similarity(row.features, like.features) }.sorted(by: >).prefix(3).reduce(0, +) / 3
            let rating = row.entry.item.CommunityRating.map { (min(9, max(4, $0)) - 6.5) / 2.5 } ?? -0.1
            let person = min(1, people[row.entry.item.Id] ?? 0)
            var random = SeededRandom(seed: SeededRandom.hash(day + row.entry.item.Id))
            var score = overall * 0.45 + near * 0.55
            score += rating * 0.16
            score += person * 0.22
            score += Double.random(in: 0..<0.06, using: &random)
            return Scored(entry: row.entry, score: score, features: row.features)
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.entry.item.Id < $1.entry.item.Id }
    }
    static func similarity(_ a: [String: Double], _ b: [String: Double]) -> Double {
        let (small, large) = a.count < b.count ? (a, b) : (b, a)
        return small.reduce(0) { $0 + $1.value * (large[$1.key] ?? 0) }
    }

    /// The best first, but mixed: each title loses a little for every one already chosen in its genres,
    /// so one genre can't fill the row.
    static func mixed(_ pool: [Scored], limit: Int, strength: Double = 0.035) -> [Scored] {
        var left = Array(pool.prefix(max(limit * 6, 60))), chosen: [Scored] = [], counts: [String: Int] = [:], copies = Set<String>()
        while chosen.count < limit, !left.isEmpty {
            var best = 0, bestScore = -Double.infinity
            for (place, candidate) in left.enumerated() {
                let genres = candidate.entry.genres
                let repeated = genres.isEmpty ? 0 : Double(genres.reduce(0) { $0 + (counts[$1] ?? 0) }) / Double(genres.count)
                let score = candidate.score - repeated * strength
                if score > bestScore { best = place; bestScore = score }
            }
            let next = left.remove(at: best)
            guard copies.insert(next.entry.duplicateKey).inserted else { continue }
            chosen.append(next)
            for genre in next.entry.genres { counts[genre, default: 0] += 1 }
        }
        return chosen
    }

    /// The rows of one page. `library`: one library's own page; nil: the home, every library together.
    static func picks(in index: JellyLibraryIndex, scored: [Scored], taste: JellyTaste, library: String? = nil, hidden: Set<String> = [],
                      day: String = JellyRecommender.today, now: Date = .now) -> JellyPicks {
        var picks = JellyPicks()
        let page = scored.filter { (library == nil || $0.entry.library == library) && !hidden.contains($0.entry.item.Id) && !hidden.contains($0.entry.library) }
        func isSeen(_ entry: JellyIndexEntry) -> Bool { taste.seen(entry.item) }
        /// A show you're partway through is for Continue Watching, not a new pick.
        func isStarted(_ entry: JellyIndexEntry) -> Bool { entry.started }
        let fresh = page.filter { !isSeen($0.entry) && !isStarted($0.entry) }
        let scope = library ?? "home"
        var used = Set<String>()

        // On your Planned list and on the server.
        let planned = fresh.filter { taste.signal($0.entry)?.planned == true }
        if !planned.isEmpty {
            picks.planned = JellyPickRow(id: "planned-" + scope, title: "Planned, ready to play", items: planned.prefix(60).map(\.entry.item))
            used.formUnion(planned.map(\.entry.item.Id))
        }
        // One title you rated 8 or more, a different one each day, and what's most like it.
        if let row = because(in: page, fresh: fresh.filter { !used.contains($0.entry.item.Id) }, taste: taste, scope: scope, day: day, now: now) {
            picks.because = row
            used.formUnion(row.items.map(\.Id))
        }
        let top = mixed(fresh.filter { !used.contains($0.entry.item.Id) }, limit: 30)
        if !top.isEmpty {
            picks.top = JellyPickRow(id: "top-" + scope, title: "Top picks", items: top.map(\.entry.item))
            used.formUnion(top.prefix(15).map(\.entry.item.Id))
        }
        let short = mixed(fresh.filter { $0.entry.item.kind == "Movie" && $0.entry.minutes >= 40 && $0.entry.minutes < 120 && !used.contains($0.entry.item.Id) }, limit: 30)
        if short.count >= 3 { picks.short = JellyPickRow(id: "short-" + scope, title: "Under two hours", items: short.map(\.entry.item)) }

        // Shows with four episodes or fewer to go.
        let almost = page.compactMap { row -> (item: JellyfinClient.Item, left: Int, at: Date)? in
            guard row.entry.item.kind == "Series", isStarted(row.entry), let left = row.entry.item.UserData?.UnplayedItemCount, (1...4).contains(left),
                  (taste.signal(row.entry)?.weight ?? 0) > -0.5 else { return nil }
            return (row.entry.item, left, row.entry.lastPlayed ?? .distantPast)
        }.sorted { $0.left != $1.left ? $0.left < $1.left : $0.at > $1.at }
        if !almost.isEmpty {
            picks.almost = JellyPickRow(id: "almost-" + scope, title: "Almost finished", items: almost.map(\.item),
                                        badges: Dictionary(almost.map { ($0.item.Id, "\($0.left) left") }, uniquingKeysWith: { first, _ in first }))
        }
        // Loved, and not seen for a year.
        let again = page.compactMap { row -> (item: JellyfinClient.Item, score: Double, at: Date)? in
            guard let signal = taste.signal(row.entry), let score = signal.score, score >= 8, let at = signal.lastWatched,
                  now.timeIntervalSince(at) > 365 * 86_400 else { return nil }
            return (row.entry.item, score, at)
        }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.at < $1.at }
        if !again.isEmpty {
            picks.again = JellyPickRow(id: "again-" + scope, title: "Watch again", items: again.map(\.item),
                                       ratings: Dictionary(again.map { ($0.item.Id, $0.score) }, uniquingKeysWith: { first, _ in first }))
        }
        // The genres you like most here first, then by how many titles have them.
        var counts: [String: (name: String, count: Int, liking: Double)] = [:]
        for row in page { for name in row.entry.item.Genres ?? [] where !name.isEmpty {
            let key = name.lowercased(), old = counts[key]
            counts[key] = (old?.name ?? name, (old?.count ?? 0) + 1, (old?.liking ?? 0) + (taste.signal(row.entry)?.weight ?? 0))
        } }
        let ordered = counts.values.sorted {
            let a = $0.liking + Double($0.count) * 0.05, b = $1.liking + Double($1.count) * 0.05
            return a != b ? a > b : $0.name < $1.name
        }
        // Each genre's picture is a title of its own (the best of it with a wide picture), none twice.
        var pictured = Set<String>()
        picks.genres = ordered.map { genre in
            let key = genre.name.lowercased()
            let cover = page.first { row in
                row.entry.genres.contains(key) && !(row.entry.item.BackdropImageTags ?? []).isEmpty && !pictured.contains(row.entry.item.Id)
            }?.entry.item
            if let cover { pictured.insert(cover.Id) }
            return JellyGenreTile(name: genre.name, cover: cover)
        }
        return picks
    }

    /// "Because you rated Severance 9".
    private static func because(in page: [Scored], fresh: [Scored], taste: JellyTaste, scope: String, day: String, now: Date) -> JellyPickRow? {
        let seeds = page.compactMap { row -> (row: Scored, name: String, score: Double, worth: Double)? in
            guard let signal = taste.signal(row.entry), let score = signal.score, score >= 8 else { return nil }
            return (row, row.entry.item.Name ?? signal.name, score, score / 10 * JellyTaste.recency(signal.lastWatched, now: now))
        }.sorted { $0.worth != $1.worth ? $0.worth > $1.worth : $0.name < $1.name }.prefix(12)
        guard !seeds.isEmpty else { return nil }
        // The day picks where to start; the first with enough to show is used.
        let start = Int(SeededRandom.hash(day + scope) % UInt64(seeds.count))
        for step in 0..<seeds.count {
            let seed = seeds[(start + step) % seeds.count]
            let close = fresh.map { ($0, similarity($0.features, seed.row.features)) }.filter { $0.1 >= 0.3 }
                .map { Scored(entry: $0.0.entry, score: $0.1 + $0.0.score * 0.35, features: $0.0.features) }.sorted { $0.score > $1.score }
            let items = mixed(close, limit: 20, strength: 0.01).map(\.entry.item)
            if items.count >= 4 {
                let score = seed.score.formatted(.number.precision(.fractionLength(0...1)))
                return JellyPickRow(id: "because-" + scope, title: "Because you rated \(seed.name) \(score)", items: items)
            }
        }
        return nil
    }
}

// MARK: Keeping them

/// The day's picks for the home and each library, worked out from the library index and your diary in
/// the background and kept until either changes.
@MainActor @Observable final class JellyPickStore {
    static let shared = JellyPickStore()
    private(set) var home = JellyPicks()
    private(set) var libraries: [String: JellyPicks] = [:]
    private(set) var taste = JellyTaste.empty
    /// Worked out at least once (an empty row before that isn't "nothing for you").
    private(set) var ready = false
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var tasteKey: String?
    @ObservationIgnored private var run = 0
    private struct Saved: Codable, Sendable { let owner: String; let home: JellyPicks; let libraries: [String: JellyPicks] }

    /// Just launched: today's rows as they were last worked out, at once, so the page opens whole.
    func restore(client: JellyfinClient, user: String?) async {
        guard !ready, let saved = await JellyDiskCache.load(Saved.self, name: "picks"), !ready,
              saved.owner == Self.owner(client, user) else { return }
        home = saved.home; libraries = saved.libraries; ready = true
    }
    private static func owner(_ client: JellyfinClient, _ user: String?) -> String {
        [client.place, user ?? "", JellyRecommender.today].joined(separator: "|")
    }

    func forget() { home = JellyPicks(); libraries = [:]; taste = .empty; ready = false; key = nil; tasteKey = nil; run += 1 }

    /// `store`: the diary. The rows are drawn again only when something they're made from changed.
    func refresh(client: JellyfinClient, user: String?, store: DiaryStore) async {
        guard let index = await JellyIndexStore.index(client: client, user: user) else { return }
        let defaults = UserDefaults.standard
        let hiddenRaw = defaults.string(forKey: JellyPrefs.hiddenKey) ?? "{}", offRaw = defaults.string(forKey: JellyRecommendOff.key) ?? ""
        let lessRaw = defaults.string(forKey: JellyLessLike.key) ?? "{}", day = JellyRecommender.today
        let diary = store.homeWorkspaceRevision.uuidString
        let people = await JellyPeopleLikes.current(client: client, user: user)
        let next = [client.place, user ?? "", JellyIndexStore.stamp, diary, hiddenRaw, offRaw, lessRaw, day, String(people.count)].joined(separator: "|")
        guard next != key else { return }
        key = next
        run += 1
        let mine = run
        let workspace = store.workspace, hidden = Set(JellyHidden.decode(hiddenRaw).keys), excluded = JellyRecommendOff.ids(offRaw)
        let less = Set(JellyLessLike.all(lessRaw).keys), known = tasteKey == diary ? taste : nil
        let made = await Task.detached(priority: .utility) { () -> (JellyTaste, JellyPicks, [String: JellyPicks]) in
            let taste = known ?? JellyTaste.build(workspace)
            let all = JellyPicker.score(in: index, taste: taste, people: people, lessLike: less, day: day)
            let home = JellyPicker.picks(in: index, scored: all.filter { !excluded.contains($0.entry.library) }, taste: taste, hidden: hidden, day: day)
            var each: [String: JellyPicks] = [:]
            for library in Set(all.map(\.entry.library)) where !hidden.contains(library) {
                each[library] = JellyPicker.picks(in: index, scored: all, taste: taste, library: library, hidden: hidden, day: day)
            }
            return (taste, home, each)
        }.value
        guard mine == run else { return }
        taste = made.0; tasteKey = diary
        if home != made.1 { home = made.1 }
        if libraries != made.2 { libraries = made.2 }
        ready = true
        JellyDiskCache.save(Saved(owner: Self.owner(client, user), home: made.1, libraries: made.2), name: "picks")
        JellyPeopleLikes.refreshLater(client: client, user: user, index: index, taste: made.0, day: day) { [weak self, weak store] in
            guard let self, let store else { return }
            await self.refresh(client: client, user: user, store: store)
        }
    }
}

/// The directors and leads of the titles you like most, and their other titles on the server. Asked for
/// once a day in the background (about twenty small requests) and kept on the phone.
@MainActor enum JellyPeopleLikes {
    private struct Kept: Codable, Sendable { let key: String; let titles: [String: Double] }
    private static var kept: Kept?
    private static var loading = false
    private static func key(_ client: JellyfinClient, _ user: String?, _ day: String) -> String { client.place + "|" + (user ?? "") + "|" + day }

    static func current(client: JellyfinClient, user: String?) async -> JellyPicker.People {
        if kept == nil { kept = await JellyDiskCache.load(Kept.self, name: "people") }
        // Yesterday's still help until today's are in, for the same server and user.
        guard let kept, kept.key.hasPrefix(client.place + "|" + (user ?? "") + "|") else { return [:] }
        return kept.titles
    }
    static func refreshLater(client: JellyfinClient, user: String?, index: JellyLibraryIndex, taste: JellyTaste, day: String,
                             done: @escaping @MainActor () async -> Void) {
        let key = key(client, user, day)
        guard !loading, kept?.key != key, !taste.signals.isEmpty else { return }
        loading = true
        Task(priority: .utility) {
            defer { loading = false }
            try? await Task.sleep(for: .seconds(6))
            var weighed: [(id: String, weight: Double)] = []
            for entry in index.entries {
                if let signal = taste.signal(entry), signal.weight >= 0.5 { weighed.append((id: entry.item.Id, weight: signal.weight)) }
            }
            weighed.sort { a, b in a.weight != b.weight ? a.weight > b.weight : a.id < b.id }
            let liked = weighed.prefix(8)
            var people: [String: Double] = [:]
            for (id, weight) in liked {
                guard let detail = try? await client.detail(id, user: user) else { continue }
                let all = detail.People ?? []
                for person in all.filter({ $0.kind == "Director" }).prefix(1) { people[person.Id, default: 0] += weight }
                for person in all.filter({ $0.kind == "Actor" }).prefix(2) { people[person.Id, default: 0] += weight * 0.6 }
            }
            guard !people.isEmpty else { return }
            var titles: [String: Double] = [:]
            let ranked: [(key: String, value: Double)] = people.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }
            for (person, weight) in ranked.prefix(12) {
                for item in (try? await client.titles(person: person, user: user, limit: 30))?.Items ?? [] { titles[item.Id, default: 0] += weight }
            }
            let next = Kept(key: key, titles: titles)
            let changed = next.titles.count != kept?.titles.count
            kept = next
            JellyDiskCache.save(next, name: "people")
            if changed { await done() }
        }
    }
    static func forget() { kept = nil }
}
