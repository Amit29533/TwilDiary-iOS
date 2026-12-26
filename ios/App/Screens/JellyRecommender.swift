import Foundation
import NaturalLanguage

// MARK: The library, read for recommending

/// One title of the server, as recommending reads it: the words in its name, file and folder (each
/// reduced to its root: "dancing" and "danced" are "dance"), its folder, date, length, genres, tags,
/// studios and TMDB id, and a key that two copies of the same thing share.
struct JellyIndexEntry: Codable, Sendable {
    let item: JellyfinClient.Item
    /// The library it's in ("" when not known).
    let library: String
    /// Root word → the word as it was written (for a row's name: "Rain").
    let words: [String: String]
    let folder: String
    let date: Date?
    let minutes: Double
    let genres: Set<String>
    let tags: Set<String>
    let studios: Set<String>
    let tmdb: Int?
    /// A film or show Jellyfin knows (TMDB), not a home video or an unmatched file.
    let titled: Bool
    let duplicateKey: String
    var played: Bool { item.UserData?.Played == true }
    var lastPlayed: Date? { JellyWords.date(item.UserData?.LastPlayedDate) }
    /// Begun but not finished: a film stopped partway, a show with some of its episodes watched.
    var started: Bool {
        guard !played else { return false }
        if (item.UserData?.PlayedPercentage ?? 0) > 0 { return true }
        guard item.kind == "Series", let left = item.UserData?.UnplayedItemCount, let all = item.RecursiveItemCount else { return false }
        return left < all
    }
}

/// Every film, show and video on the server, read once (kept while the app runs), with how many titles
/// each word appears in: a word in few titles says more than one in half the library.
struct JellyLibraryIndex: Codable, Sendable {
    let entries: [JellyIndexEntry]
    let position: [String: Int]
    let frequency: [String: Int]
    /// How many titles each tag is on (a tag on many, "Romcom", says little; on three, a lot).
    var tagFrequency: [String: Int] = [:]

    func idf(_ word: String) -> Double {
        log(Double(entries.count + 1) / Double((frequency[word] ?? 0) + 1))
    }
    func tagIDF(_ tag: String) -> Double {
        log(Double(entries.count + 1) / Double((tagFrequency[tag] ?? 0) + 1))
    }

    static func build(_ groups: [(library: String, items: [JellyfinClient.Item])]) -> JellyLibraryIndex {
        let tagger = NLTagger(tagSchemes: [.lemma])
        // The same names come round again and again (a show's name in each of its files, a folder in
        // each of its videos): each is read once.
        var known: [String: [(String, String)]] = [:]
        var entries: [JellyIndexEntry] = []
        var frequency: [String: Int] = [:]
        var placed = Set<String>()
        for (library, items) in groups { for item in items where placed.insert(item.Id).inserted {
            let tmdb = item.ProviderIds?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) }
            let titled = tmdb != nil && item.kind != "Video"
            let path = item.Path ?? ""
            let parts = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
            let file = parts.last.map { ($0 as NSString).deletingPathExtension } ?? ""
            let folder = parts.count >= 2 ? parts[parts.count - 2] : ""
            // The name, the file and the folder all count (a clip in "Goa Trip 2023" is about Goa).
            var words: [String: String] = [:]
            for source in [item.Name ?? "", file, folder] {
                let found: [(String, String)]
                if let seen = known[source] { found = seen } else { found = JellyWords.words(source, tagger: tagger); known[source] = found }
                for (root, written) in found where words[root] == nil { words[root] = written }
            }
            for root in words.keys { frequency[root, default: 0] += 1 }
            let date = item.kind == "Video"
                ? (JellyWords.dateInName(file) ?? JellyWords.date(item.PremiereDate) ?? JellyWords.date(item.DateCreated))
                : (JellyWords.date(item.PremiereDate) ?? item.ProductionYear.flatMap { JellyWords.year($0) })
            let minutes = Double(item.RunTimeTicks ?? 0) / 600_000_000
            let key = tmdb.map { "tmdb:\(item.kind):\($0)" }
                ?? words.keys.filter { !JellyWords.copyMarks.contains($0) }.sorted().joined(separator: " ") + "|\(Int(minutes.rounded()))"
            entries.append(JellyIndexEntry(item: item, library: library, words: words, folder: folder, date: date, minutes: minutes,
                                           genres: Set((item.Genres ?? []).map { $0.lowercased() }),
                                           tags: Set((item.Tags ?? []).map { $0.lowercased() }),
                                           studios: Set((item.Studios ?? []).compactMap { $0.Name?.lowercased() }),
                                           tmdb: tmdb, titled: titled, duplicateKey: key))
        } }
        let position = Dictionary(entries.enumerated().map { ($0.element.item.Id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var tagFrequency: [String: Int] = [:]
        for entry in entries { for tag in entry.tags { tagFrequency[tag, default: 0] += 1 } }
        return JellyLibraryIndex(entries: entries, position: position, frequency: frequency, tagFrequency: tagFrequency)
    }
}

/// Words out of names: split at spaces, dots, underscores, dashes and CamelCase; lower-cased; filler
/// ("the", "video", "final", camera prefixes like VID or PXL, release tags like 1080p) left out;
/// each word reduced to its root by Apple's on-device language tools.
enum JellyWords {
    static let filler: Set<String> = [
        "the", "and", "for", "with", "from", "into", "onto", "this", "that", "these", "those", "are", "was", "were", "has", "have",
        "had", "his", "her", "hers", "their", "our", "ours", "your", "you", "its", "not", "but", "all", "any", "one", "two",
        "video", "videos", "clip", "clips", "final", "copy", "edit", "edited", "new", "old", "part", "full", "untitled",
        "img", "vid", "pxl", "dsc", "dscn", "dscf", "gopr", "mvi", "dji", "mov", "mpg", "mp4", "mkv", "avi", "wmv", "m4v",
        "trim", "export", "exported", "compressed", "camera", "recording", "screen", "rpreplay", "signal", "whatsapp", "snapchat",
        "web", "webrip", "webdl", "bluray", "brrip", "bdrip", "hdrip", "dvdrip", "hdtv", "remux", "proper", "repack", "extended",
        "x264", "x265", "hevc", "h264", "h265", "aac", "dts", "ddp", "atmos", "hdr", "uhd", "sdr", "multi", "dual", "audio",
        "season", "episode", "sample", "movie", "film",
    ]
    /// Marks of a second copy ("dance_compressed", "dance (1)"), left out of the copy key.
    static let copyMarks: Set<String> = ["copy", "compressed", "final", "edit", "export"]

    static func words(_ text: String, tagger: NLTagger) -> [(String, String)] {
        guard !text.isEmpty else { return [] }
        let spaced = text.replacing(/([a-z])([A-Z])/) { "\($0.1) \($0.2)" }
        let pieces = spaced.split { !$0.isLetter }.map(String.init).filter { $0.count >= 3 }
        guard !pieces.isEmpty else { return [] }
        let lowered = pieces.map { $0.lowercased() }.filter { !filler.contains($0) }
        guard !lowered.isEmpty else { return [] }
        let sentence = lowered.joined(separator: " ")
        tagger.string = sentence
        var out: [(String, String)] = []
        tagger.enumerateTags(in: sentence.startIndex..<sentence.endIndex, unit: .word, scheme: .lemma, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let word = String(sentence[range])
            var root = tag?.rawValue.lowercased() ?? word
            if tag == nil, root.count > 4, root.hasSuffix("s"), !root.hasSuffix("ss") { root.removeLast() }
            if root.count >= 3, !filler.contains(root) {
                let written = pieces.first { $0.lowercased() == word } ?? word
                out.append((root, written.prefix(1).uppercased() + written.dropFirst()))
            }
            return true
        }
        return out
    }

    /// Jellyfin's dates ("2023-05-12T18:30:22.0000000Z"), to the second, in UTC.
    static func date(_ iso: String?) -> Date? {
        guard let iso, iso.count >= 10 else { return nil }
        let digits = iso.prefix(19).split { !$0.isNumber }.compactMap { Int($0) }
        guard digits.count >= 3, digits[0] > 1800 else { return nil }
        var parts = DateComponents(year: digits[0], month: digits[1], day: digits[2])
        if digits.count >= 6 { parts.hour = digits[3]; parts.minute = digits[4]; parts.second = digits[5] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: parts)
    }
    static func year(_ year: Int) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar.date(from: DateComponents(year: year, month: 7, day: 1))
    }
    /// A date (and time) in a camera's file name: VID_20230512_183022, PXL_20230512_183022123, 2023-05-12 18.30.22.
    static func dateInName(_ name: String) -> Date? {
        guard let match = name.firstMatch(of: /(20\d{2}|19\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[ _T.-]?([01]\d|2[0-3])[-_.:]?([0-5]\d)[-_.:]?([0-5]\d))?/) else { return nil }
        var parts = DateComponents(year: Int(match.1), month: Int(match.2), day: Int(match.3))
        if let hour = match.4, let minute = match.5 { parts.hour = Int(hour); parts.minute = Int(minute); parts.second = match.6.flatMap { Int($0) } }
        return Calendar(identifier: .gregorian).date(from: parts)
    }
}

// MARK: More like this

/// A title recommended, and why ("Same director · Bong Joon-ho", "Kevin · Rain", "Same day").
struct JellyRecommendation: Sendable {
    let item: JellyfinClient.Item
    let reason: String
}

enum JellyRecommender {
    /// What's known about the title beyond the library itself, fetched for it.
    struct Signals: Sendable {
        /// TMDB's recommendations for it (its ids, most recommended first).
        var tmdb: [Int] = []
        /// Its leads and director, and their other titles on the server.
        var people: [Person] = []
        /// Jellyfin's own similar titles.
        var jellyfin: Set<String> = []
        struct Person: Sendable {
            let name: String
            let director: Bool
            let titles: Set<String>
        }
    }

    /// Up to `limit` titles like this one, each with its reason. Strong signals first (TMDB, people,
    /// tags, words in the names, the same moment or day); where there are too few, similar length and
    /// random picks from the same folder. Copies show once; unwatched ones are lifted a little; the
    /// random part changes day to day, not each time the page opens.
    static func similar(to id: String, in index: JellyLibraryIndex, signals: Signals, excluded: Set<String> = [], limit: Int = 12) -> [JellyRecommendation] {
        guard let spot = index.position[id] else { return [] }
        let target = index.entries[spot]
        var random = SeededRandom(seed: SeededRandom.hash(id + Self.today))
        // Words close to the title's own count half (rain ~ storm, dance ~ party).
        // The rarest words first (then by letter): taken as the dictionary had them, which words counted
        // changed from one launch to the next, and with them the titles shown.
        let related = Self.relatedWords(target.words.keys.sorted { index.idf($0) != index.idf($1) ? index.idf($0) > index.idf($1) : $0 < $1 })
        let tmdbRank = Dictionary(signals.tmdb.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var scored: [(score: Double, reason: String, entry: JellyIndexEntry)] = []
        for (offset, candidate) in index.entries.enumerated() where offset != spot {
            // Libraries switched off in Settings → JellySpace → Home → My Media are never recommended.
            guard !excluded.contains(candidate.library), candidate.titled == target.titled, candidate.duplicateKey != target.duplicateKey,
                  ["Movie", "Series", "Video"].contains(candidate.item.kind) else { continue }
            // Short reasons: one line under a poster.
            var strong: [(Double, String)] = []
            if let tmdb = candidate.tmdb, let rank = tmdbRank[tmdb] { strong.append((7 - Double(min(rank, 10)) * 0.25, "TMDB pick")) }
            for person in signals.people where person.titles.contains(candidate.item.Id) {
                strong.append(person.director ? (6, "By " + person.name) : (4.5, "With " + person.name))
            }
            if signals.jellyfin.contains(candidate.item.Id) { strong.append((3, "Jellyfin pick")) }
            // What it's about (tags, words, studio): for films and shows only with a genre in common
            // (or a third as much): one shared tag or word made an anime "like" a drama.
            let sameKind = !target.titled || target.genres.isEmpty || !target.genres.isDisjoint(with: candidate.genres)
            let about = sameKind ? 1.0 : 0.33
            let tags = target.tags.intersection(candidate.tags)
            if !tags.isEmpty {
                // Rare tags weigh more: "Romcom" on a hundred titles barely counts, one on three does.
                let ranked = tags.sorted { index.tagIDF($0) > index.tagIDF($1) }
                let weight = tags.reduce(0) { $0 + index.tagIDF($1) } * 0.6 * about
                strong.append((weight, "#" + (ranked.first ?? "").capitalized))
            }
            // Words in the names: rare ones weigh more; a titled film's own title words count less
            // (its genres and people say more than "dark" in "The Dark Knight").
            let shared = target.words.keys.filter { candidate.words[$0] != nil }
            var wordScore = shared.reduce(0) { $0 + index.idf($1) }
            let near = related.filter { candidate.words[$0.key] != nil }
            wordScore += near.reduce(0) { $0 + index.idf($1.key) * 0.5 }
            if wordScore > 0 {
                let named = shared.sorted { index.idf($0) > index.idf($1) }.prefix(2).compactMap { target.words[$0] }
                let label = named.isEmpty ? near.keys.prefix(2).map { $0.capitalized }.joined(separator: " · ") : named.joined(separator: " · ")
                strong.append((wordScore * (target.titled ? 0.35 : 1) * about, label))
            }
            if target.titled {
                let genres = target.genres.intersection(candidate.genres)
                if !genres.isEmpty { strong.append((1.4 * Double(genres.count), genres.sorted().prefix(2).map { $0.capitalized }.joined(separator: " · "))) }
                if let studio = target.studios.intersection(candidate.studios).first { strong.append((1.5 * about, studio.capitalized)) }
            } else if let a = target.date, let b = candidate.date {
                // Home videos: taken at the same moment (within a few hours), day or week.
                let apart = abs(a.timeIntervalSince(b))
                if apart < 3 * 3600 { strong.append((5, "Same moment")) }
                else if Calendar.current.isDate(a, inSameDayAs: b) { strong.append((3.5, "Same day")) }
                else if apart < 7 * 86_400 { strong.append((1.5, "Same week")) }
            }
            // The weak part: the same folder, a close date or length, unwatched, and a little chance.
            var weak: [(Double, String)] = []
            if !target.folder.isEmpty, candidate.folder == target.folder {
                weak.append((target.titled ? 0.3 : 1.2, "From " + target.folder))
            }
            if target.minutes > 0, candidate.minutes > 0 {
                let closeness = 1 - min(1, abs(target.minutes - candidate.minutes) / max(target.minutes, candidate.minutes))
                weak.append((closeness * 0.6, "Similar length"))
            }
            if target.titled, let a = target.date, let b = candidate.date, abs(a.timeIntervalSince(b)) < 2 * 365 * 86_400 {
                weak.append((0.3, "Same years"))
            }
            let unwatched = candidate.played ? 0 : 0.5
            let chance = Double.random(in: 0..<0.4, using: &random)
            let strongTotal = strong.reduce(0) { $0 + $1.0 }
            let weakTotal = weak.reduce(0) { $0 + $1.0 } + unwatched + chance
            let reason = strongTotal >= 1.5
                ? (strong.max { $0.0 < $1.0 }?.1 ?? "")
                : (weak.max { $0.0 < $1.0 }?.1 ?? "Random pick")
            scored.append((strongTotal * 10 + weakTotal, reason, candidate))
        }
        var seen = Set<String>(), picks: [JellyRecommendation] = []
        for pick in scored.sorted(by: { $0.score != $1.score ? $0.score > $1.score : $0.entry.item.Id < $1.entry.item.Id }) where seen.insert(pick.entry.duplicateKey).inserted {
            picks.append(JellyRecommendation(item: pick.entry.item, reason: pick.reason))
            if picks.count == limit { break }
        }
        return picks
    }

    /// The day on your calendar, so picks change at your midnight (they changed at midnight in London).
    static var today: String { day(.now) }
    static func day(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }

    /// Words near these in meaning, by Apple's on-device English word model (rain → storm, monsoon).
    static func relatedWords(_ words: [String]) -> [String: Double] {
        guard let model = NLEmbedding.wordEmbedding(for: .english) else { return [:] }
        var near: [String: Double] = [:]
        for word in words.prefix(8) {
            for (other, distance) in model.neighbors(for: word, maximumCount: 6) where distance < 0.9 && !words.contains(other) {
                near[other] = max(near[other] ?? 0, 1 - distance)
            }
        }
        return near
    }
}

// MARK: Rows across the whole server

/// A themed row on the home: "Recommendations for Rain", "Random picks for Dance", "Must watch Parks".
/// One of your Jellyfin tags for JellySpace's Tags row: its name as you wrote it, how many titles have
/// it, and the one added most recently, whose poster is its picture.
struct JellyTagCircle: Identifiable, Sendable {
    /// The name in lower case (one tag however it's written).
    let id: String
    let name: String
    let count: Int
    let cover: JellyfinClient.Item
    /// The name with a capital first letter (TMDB's keywords come in lower case: "based on novel or book").
    var title: String { name.prefix(1).uppercased() + name.dropFirst() }

    /// The tags on titles outside what you hid (a library, a title), the most used first (the first
    /// `limit`). A tag written two ways is one, under the way it's written most. Its picture is the
    /// newest title with a wide one (the tile is wide), else the newest.
    static func circles(in index: JellyLibraryIndex, hidden: Set<String>, limit: Int = 20) -> [JellyTagCircle] {
        struct Gathered { var names: [String: Int]; var count: Int; var cover: JellyfinClient.Item; var wide: Bool; var added: String }
        var gathered: [String: Gathered] = [:]
        for entry in index.entries where !hidden.contains(entry.library) && !hidden.contains(entry.item.Id) {
            let added = entry.item.DateCreated ?? ""
            let wide = !(entry.item.BackdropImageTags ?? []).isEmpty
            var seen = Set<String>()
            for written in entry.item.Tags ?? [] {
                let name = written.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = name.lowercased()
                guard !name.isEmpty, seen.insert(key).inserted else { continue }
                if var group = gathered[key] {
                    group.names[name, default: 0] += 1
                    group.count += 1
                    if (wide && !group.wide) || (wide == group.wide && added > group.added) {
                        group.cover = entry.item; group.wide = wide; group.added = added
                    }
                    gathered[key] = group
                } else {
                    gathered[key] = Gathered(names: [name: 1], count: 1, cover: entry.item, wide: wide, added: added)
                }
            }
        }
        let circles = gathered.map { key, group in
            let name = group.names.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.first?.key ?? key
            return JellyTagCircle(id: key, name: name, count: group.count, cover: group.cover)
        }
        return Array(circles.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.prefix(limit))
    }
}

struct JellyTheme: Identifiable, Sendable {
    let id: String
    let title: String
    /// The row: the first 15.
    let items: [JellyfinClient.Item]
    /// Every title with the theme, for the row's See all.
    var all: [JellyfinClient.Item] = []
}

extension JellyRecommender {
    /// Themed rows from the words and tags across the server, `wanted` of them (Settings → JellySpace →
    /// Home → Dynamic recommendations, 1 to 5). A theme is a word or tag a handful of titles share (in
    /// three or more, not half the library). The kinds take turns: from what you watched lately, a
    /// random one, the best rated, random, from what you watched; a kind with nothing left gives its
    /// place to a random theme. They change day to day.
    static func themes(in index: JellyLibraryIndex, count wanted: Int = 3, excluded: Set<String> = []) -> [JellyTheme] {
        let total = index.entries.count
        guard total >= 6, wanted > 0 else { return [] }
        let ceiling = max(8, total / 6)
        var random = SeededRandom(seed: SeededRandom.hash("themes" + today))
        // Themes: words and tags in between rare and everywhere.
        var members: [String: [Int]] = [:], names: [String: String] = [:]
        for (offset, entry) in index.entries.enumerated() where ["Movie", "Series", "Video"].contains(entry.item.kind) && !excluded.contains(entry.library) {
            for (root, written) in entry.words { members[root, default: []].append(offset); names[root] = names[root] ?? written }
            for tag in entry.tags { members["#" + tag, default: []].append(offset); names["#" + tag] = names["#" + tag] ?? tag.capitalized }
        }
        let eligible = members.filter { $0.value.count >= 3 && $0.value.count <= ceiling }
        guard !eligible.isEmpty else { return [] }
        func unique(_ offsets: [Int]) -> [JellyfinClient.Item] {
            var keys = Set<String>()
            return offsets.map { index.entries[$0] }.filter { keys.insert($0.duplicateKey).inserted }.prefix(300).map(\.item)
        }
        func unwatchedThenRated(_ offsets: [Int]) -> [Int] {
            offsets.sorted { a, b in
                let x = index.entries[a], y = index.entries[b]
                if x.played != y.played { return !x.played }
                return (x.item.CommunityRating ?? 0) > (y.item.CommunityRating ?? 0)
            }
        }
        // From what you watched lately: the rarest words of its titles that make a theme, newest first.
        let recent = index.entries.filter { $0.lastPlayed != nil }.sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }.prefix(10)
        var recentThemes: [String] = []
        for entry in recent {
            for word in entry.words.keys.sorted(by: { index.idf($0) != index.idf($1) ? index.idf($0) > index.idf($1) : $0 < $1 }) where eligible[word] != nil && !recentThemes.contains(word) {
                recentThemes.append(word)
            }
        }
        // The best rated themes (three or more rated titles), best first.
        let bestThemes = eligible.compactMap { theme -> (String, Double)? in
            let ratings = theme.value.compactMap { index.entries[$0].item.CommunityRating }
            return ratings.count >= 3 ? (theme.key, ratings.reduce(0, +) / Double(ratings.count)) : nil
        }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }.map(\.0)
        let all = eligible.keys.sorted()

        enum Kind { case forYou, random, best }
        let turns: [Kind] = [.forYou, .random, .best, .random, .forYou]
        var used = Set<String>(), rows: [JellyTheme] = []
        var turn = 0
        while rows.count < wanted, turn < 40 {
            let kind = turn < turns.count ? turns[turn] : .random
            turn += 1
            var theme: String?, title = "", offsets: [Int] = []
            switch kind {
            case .forYou:
                theme = recentThemes.first { !used.contains($0) }
                title = "Recommendations for "
            case .best:
                // One of the few best, not always the very best.
                theme = Array(bestThemes.filter { !used.contains($0) }.prefix(5)).randomElement(using: &random)
                title = "Must watch "
            case .random:
                break
            }
            if theme == nil {
                theme = all.filter { !used.contains($0) }.randomElement(using: &random)
                title = "Random picks for "
            }
            guard let chosen = theme else { break }
            used.insert(chosen)
            let found = eligible[chosen] ?? []
            switch title {
            case "Random picks for ": offsets = found.shuffled(using: &random)
            case "Must watch ": offsets = found.sorted { (index.entries[$0].item.CommunityRating ?? 0) > (index.entries[$1].item.CommunityRating ?? 0) }
            default: offsets = unwatchedThenRated(found)
            }
            let all = unique(offsets), items = Array(all.prefix(15))
            guard items.count >= 3 else { continue }
            let kindID = title == "Random picks for " ? "random-" : title == "Must watch " ? "best-" : "for-"
            rows.append(JellyTheme(id: kindID + chosen, title: title + (names[chosen] ?? chosen), items: items, all: all))
        }
        return rows
    }
}

// MARK: A library's All row

extension JellyRecommender {
    /// Titles from all over a library, others each day and the same all day; a film or show it holds twice comes once.
    /// (Your own videos are each their own: "Clip 1" and "Clip 2" have the same words.)
    static func mix(_ library: String, in index: JellyLibraryIndex, day: String = today, most: Int = 80) -> [JellyfinClient.Item] {
        var copies = Set<String>()
        return index.entries.filter { $0.library == library && copies.insert($0.tmdb == nil ? $0.item.Id : $0.duplicateKey).inserted }
            .map { (rank: DailyOrder.rank($0.item.Id, day: day), item: $0.item) }.sorted { $0.rank < $1.rank }.prefix(most).map(\.item)
    }
    /// The row's own: none of those in Top picks under it, unless there's hardly anything else.
    static func spread(_ mix: [JellyfinClient.Item], without top: Set<String>, most: Int = 20) -> [JellyfinClient.Item] {
        let others = mix.filter { !top.contains($0.Id) }
        return Array((others.count >= 6 ? others : others + mix.filter { top.contains($0.Id) }).prefix(most))
    }
}

// MARK: A folder of your own videos

extension JellyRecommender {
    /// Its rows (owner's idea, 24 Dec 2026): what you stopped partway, then rows named after words of the videos'
    /// own names, files and subfolders ("Top picks from River"), quick ones, and some to watch again. A word on
    /// one or two videos has its row filled up with the closest to them (the same subfolder, days or length).
    /// The words change each day; no video is in more than two of the rows.
    static func folder(_ library: String, name: String = "", in index: JellyLibraryIndex, day: String = today) -> [JellyTheme] {
        var copies = Set<String>()
        let all = index.entries.filter { $0.library == library && ["Movie", "Series", "Video"].contains($0.item.kind) && copies.insert($0.duplicateKey).inserted }
        guard all.count >= 3 else { return [] }
        var random = SeededRandom(seed: SeededRandom.hash("folder" + library + day)), rows: [JellyTheme] = [], used: [String: Int] = [:]
        func row(_ id: String, _ title: String, _ entries: [JellyIndexEntry], least: Int = 3, most: Int = 15) -> JellyTheme? {
            let free = entries.filter { used[$0.item.Id, default: 0] < 2 }
            guard free.count >= least else { return nil }
            let shown = Array(free.prefix(most))
            for entry in shown { used[entry.item.Id, default: 0] += 1 }
            return JellyTheme(id: id, title: title, items: shown.map(\.item), all: free.map(\.item))
        }
        let keep = row("folder-keep", "Keep watching", all.filter(\.started).sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }, least: 1)
        // (Shown last, made first: the rows of words would have used up their videos.)
        let quick = all.count < 8 ? nil : row("folder-quick", "Quick ones", all.filter { !$0.played && $0.minutes > 0 }.sorted { $0.minutes < $1.minutes }, most: max(3, min(15, all.count / 3)))
        let again = row("folder-again", "Watch again", all.filter(\.played).sorted { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) })

        // The words: not the folder's own name, nor one most of its videos have (that says nothing of any).
        let tagger = NLTagger(tagSchemes: [.lemma]), own = Set(JellyWords.words(name, tagger: tagger).map(\.0))
        var with: [String: [Int]] = [:], written: [String: String] = [:]
        for (offset, entry) in all.enumerated() {
            for (root, word) in entry.words where root.count >= 3 && !own.contains(root) && root.contains(where: \.isLetter) {
                with[root, default: []].append(offset); written[root] = written[root] ?? word
            }
        }
        let most = max(3, all.count * 3 / 5)
        // Words on several videos first; among as many, a different one each day.
        let words = with.filter { $0.value.count <= most }.keys.sorted().shuffled(using: &random).sorted { min(3, with[$0]?.count ?? 0) > min(3, with[$1]?.count ?? 0) }
        let shared = commonFolder(all)
        var taken = Set<Int>(), turn = 0
        for word in words where turn < 3 {
            let members = with[word] ?? []
            // Another word for the same videos would make the same row again.
            guard members.contains(where: { !taken.contains($0) }) else { continue }
            taken.formUnion(members)
            var picked = members.map { all[$0] }
            switch turn {
            case 0: picked.sort { rank($0) > rank($1) }
            case 1: picked.sort { liked($0) != liked($1) ? liked($0) > liked($1) : rank($0) > rank($1) }
            default: picked.shuffle(using: &random)
            }
            // (Fewer in a small folder: two rows of eight had every video of eleven in them twice.)
            let full = max(3, min(8, all.count / 3 + 1))
            if picked.count < full {
                let here = Set(members), seeds = picked
                var near: [(entry: JellyIndexEntry, score: Double)] = []
                for (offset, entry) in all.enumerated() where !here.contains(offset) {
                    let score = seeds.map { closeness(entry, $0, shared: shared) }.max() ?? 0
                    near.append((entry, score + Double.random(in: 0..<0.4, using: &random)))
                }
                picked += near.sorted { $0.score > $1.score }.prefix(full - picked.count).map(\.entry)
            }
            // (One of its own videos at least: with those in two rows already, the word would name a row of others.)
            guard members.contains(where: { used[all[$0].item.Id, default: 0] < 2 }) else { continue }
            let title = ["Top picks from ", "Must watch from ", "Random suggestions from "][turn] + capitalised(written[word] ?? word)
            if let made = row("folder-word-" + word, title, picked) { rows.append(made); turn += 1 }
        }
        return [keep].compactMap { $0 } + rows + [quick, again].compactMap { $0 }
    }
    /// Not seen yet, then the better rated.
    private static func rank(_ entry: JellyIndexEntry) -> Double { (entry.played ? 0 : 20) + (entry.item.CommunityRating ?? 0) }
    private static func liked(_ entry: JellyIndexEntry) -> Double { (entry.item.UserData?.IsFavorite == true ? 20 : 0) + (entry.item.CommunityRating ?? 0) }
    private static func capitalised(_ word: String) -> String { word.prefix(1).uppercased() + word.dropFirst() }
    /// The subfolder most of them are in: being in it too says nothing.
    private static func commonFolder(_ entries: [JellyIndexEntry]) -> String? {
        Dictionary(grouping: entries, by: \.folder).max { $0.value.count < $1.value.count }.flatMap { $0.value.count * 2 > entries.count ? $0.key : nil }
    }
    private static func closeness(_ a: JellyIndexEntry, _ b: JellyIndexEntry, shared: String?) -> Double {
        var score = 0.0
        if !a.folder.isEmpty, a.folder == b.folder, a.folder != shared { score += 2 }
        if let x = a.date, let y = b.date {
            let days = abs(x.timeIntervalSince(y)) / 86_400
            score += days <= 3 ? 2 : days <= 30 ? 1 : 0
        }
        score += min(1.5, Double(Set(a.words.keys).intersection(b.words.keys).count) * 0.5)
        if a.minutes > 0, b.minutes > 0, max(a.minutes, b.minutes) / min(a.minutes, b.minutes) < 1.5 { score += 0.5 }
        return score
    }
    /// Whether a library's titles are mostly its owner's own videos, whatever kind it was set up as.
    static func isOwn(_ library: String, in index: JellyLibraryIndex) -> Bool {
        let all = index.entries.filter { $0.library == library }
        return !all.isEmpty && all.count(where: \.titled) * 2 < all.count
    }
}

// MARK: Keeping it

/// The index for the server and user, built in the background once and kept for a quarter of an hour.
@MainActor enum JellyIndexStore {
    private static var kept: (key: String, at: Date, index: JellyLibraryIndex)?
    private static var building: Task<JellyLibraryIndex?, Never>?
    /// The server and user the build in flight is for (another account doesn't wait on it or get it).
    private static var buildingKey: String?
    /// Which index is kept, for what's made from it to know when it changes.
    static var stamp: String { kept.map { $0.key + "|" + String($0.at.timeIntervalSince1970) } ?? "" }
    /// Something was watched, liked or deleted here: the index is read again soon, not in a quarter of an hour.
    static func changed() { if let old = kept { kept = (old.key, .distantPast, old.index) } }
    /// Goes up each time a new index is in, so the rows made from it are made again.
    @MainActor @Observable final class Signal { static let shared = Signal(); fileprivate(set) var count = 0 }
    /// A refresh of a stale index is waiting to start.
    private static var refreshQueued = false
    /// A stale index is refreshed this long after it was first asked for (as Home opens), so its
    /// downloads don't compete with the rows on screen.
    private static let refreshDelay: Duration = .seconds(8)

    static func index(client: JellyfinClient, user: String?) async -> JellyLibraryIndex? {
        let key = client.place + "|" + (user ?? "")
        if let kept, kept.key == key {
            // Older than a quarter of an hour: this one at once, a fresh one built behind it (later).
            if Date.now.timeIntervalSince(kept.at) >= 900 { refreshLater(client: client, user: user, key: key) }
            return kept.index
        }
        if let building, buildingKey == key { return await building.value }
        // Just launched: the one saved last time, at once (it took the whole library downloaded and
        // read again on every launch), and a fresh one behind it when it's old.
        if kept == nil, let saved = await JellyDiskCache.load(JellyIndexSnapshot.self, name: "index"), saved.key == key {
            if kept == nil { kept = (key, saved.at, saved.index) }
            if Date.now.timeIntervalSince(saved.at) >= 900 { refreshLater(client: client, user: user, key: key) }
            return saved.index
        }
        return await rebuild(client: client, user: user, key: key)
    }
    /// Starts building it now (as the home opens), so More like this finds it ready.
    static func warm(client: JellyfinClient, user: String?) {
        Task { _ = await index(client: client, user: user) }
    }
    /// A stale index's refresh, once, a few seconds on (Home's rows first).
    private static func refreshLater(client: JellyfinClient, user: String?, key: String) {
        guard !refreshQueued, building == nil else { return }
        refreshQueued = true
        Task(priority: .utility) {
            try? await Task.sleep(for: refreshDelay)
            refreshQueued = false
            _ = await rebuild(client: client, user: user, key: key)
        }
    }
    private static func rebuild(client: JellyfinClient, user: String?, key: String) async -> JellyLibraryIndex? {
        if let building, buildingKey == key { return await building.value }
        let task = Task<JellyLibraryIndex?, Never>(priority: .utility) {
            // Library by library, one at a time, so each title knows its library (they were all asked at
            // once, beside Home's rows, and every reply held in memory together); the whole server if
            // the libraries can't be listed.
            let libraries = ((try? await client.libraries(user: user)) ?? []).filter(JellyDiscover.holdsVideo).map(\.id)
            var groups: [(library: String, items: [JellyfinClient.Item])] = []
            if libraries.isEmpty {
                guard let items = try? await client.libraryIndex(user: user), !items.isEmpty else { return nil }
                groups = [("", items)]
            } else {
                for library in libraries {
                    guard !Task.isCancelled else { return nil }
                    groups.append((library, (try? await client.libraryIndex(user: user, library: library)) ?? []))
                }
                guard groups.contains(where: { !$0.items.isEmpty }) else { return nil }
            }
            let parts = groups
            return await Task.detached(priority: .utility) { JellyLibraryIndex.build(parts) }.value
        }
        building = task; buildingKey = key
        let built = await task.value
        // Kept only while it's still the build in flight: one for another account started meanwhile
        // replaced it, and this one's index isn't that account's.
        let current = building == task
        if current { building = nil; buildingKey = nil }
        if current, let built {
            kept = (key, .now, built)
            Signal.shared.count += 1
            JellyDiskCache.save(JellyIndexSnapshot(key: key, at: .now, index: built), name: "index")
        }
        return built
    }
}

/// Libraries kept out of every recommendation (Settings → JellySpace → Home → My Media, the switch
/// beside each): still in My Media and browsable, but nothing from them in More like this, Dynamic
/// recommendations, the top poster, For you or Discover's rows.
enum JellyRecommendOff {
    static let key = "jellyspace.recommend.off"
    static func ids(_ raw: String) -> Set<String> { Set(raw.split(separator: ",").map(String.init)) }
    static var current: Set<String> { ids(UserDefaults.standard.string(forKey: key) ?? "") }
}

/// A random number generator from a seed, so "random" picks stay the same through a day.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    /// The same number for the same text on every launch (Swift's own hash changes each launch).
    static func hash(_ text: String) -> UInt64 {
        text.utf8.reduce(0xCBF2_9CE4_8422_2325 as UInt64) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

// MARK: Readable names

/// Names for files Jellyfin couldn't match (no TMDB id): a camera's file name as its date and time
/// ("VID_20230512_183022" → "12 May 2023 · 6:30 PM"), a release name as a title and year
/// ("Movie.Name.2019.1080p.x265" → "Movie Name (2019)"), dots and underscores as spaces. A film or
/// show Jellyfin knows keeps its name.
enum JellyNames {
    static func title(_ item: JellyfinClient.Item) -> String {
        let titled = item.ProviderIds?.keys.contains(where: { $0.lowercased() == "tmdb" }) == true
        return title(item.Name ?? "", kind: item.kind, path: item.Path, titled: titled)
    }

    static func title(_ name: String, kind: String, path: String?, titled: Bool) -> String {
        guard !titled, kind == "Video" || kind == "Movie" else { return name }
        let file = path.flatMap { $0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { (String($0) as NSString).deletingPathExtension } }
        let base = name.isEmpty ? (file ?? "") : name
        guard !base.isEmpty else { return name }
        if looksLikeCamera(base), let date = JellyWords.dateInName(base) { return spoken(date) }
        if let release = (try? Regex(Self.releasePattern)).flatMap({ base.firstMatch(of: $0) }),
           let titlePart = release.output[1].substring, let yearPart = release.output[2].substring {
            let title = spaced(String(titlePart))
            if !title.isEmpty { return title + " (" + yearPart + ")" }
        }
        if base.contains(".") || base.contains("_") {
            // No year: up to the first release tag (1080p, x265, WEB…).
            let words = base.split { $0 == "." || $0 == "_" || $0 == " " }.map(String.init)
            let kept = words.prefix { !JellyWords.filler.contains($0.lowercased()) && $0.range(of: #"^\d{3,4}p$"#, options: .regularExpression) == nil }
            let title = kept.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return title.isEmpty ? spaced(base) : title
        }
        return base
    }

    /// A title, then a year after a separator ("Movie.Name.2019.1080p").
    private static let releasePattern = #"^(.+?)[ ._\-\(\[]+((?:19|20)\d{2})(?:[ ._\-\)\]]|$)"#
    /// A phone's or camera's own name: a known prefix, or barely any letters.
    private static func looksLikeCamera(_ name: String) -> Bool {
        let lower = name.lowercased()
        let prefixes = ["vid", "img", "pxl", "mvi", "dsc", "gopr", "gp", "dji", "wp", "pano", "mov", "sam", "screen recording",
                        "screenrecording", "rpreplay", "signal", "whatsapp video", "video", "trim", "lv_", "inshot", "cap"]
        if prefixes.contains(where: { lower.hasPrefix($0) }) { return true }
        return name.filter(\.isLetter).count < 4
    }
    private static func spaced(_ text: String) -> String {
        text.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// "12 May 2023 · 6:30 PM" (the date alone when the name had no time).
    private static func spoken(_ date: Date) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        let day = date.formatted(.dateTime.day().month(.abbreviated).year())
        guard (parts.hour ?? 0) != 0 || (parts.minute ?? 0) != 0 || (parts.second ?? 0) != 0 else { return day }
        return day + " · " + date.formatted(.dateTime.hour().minute().locale(.diaryClock))
    }
}
