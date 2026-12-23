import Foundation
import Compression
import TwilDiaryCore

/// Import from another app: Letterboxd's export (the ZIP or its CSVs), IMDb's ratings or
/// watchlist CSV, TV Time's data export (the ZIP or its CSVs). Each title is matched to TMDB,
/// then everything goes where your diary lives, the way a backup is restored: only what's missing
/// there is added (watches at their dates, ratings, Planned), so importing twice adds nothing twice.
enum ImportSource: String, CaseIterable, Identifiable, Sendable {
    case letterboxd, imdb, tvtime
    var id: Self { self }
    var name: String { switch self { case .letterboxd: "Letterboxd"; case .imdb: "IMDb"; case .tvtime: "TV Time" } }
    @MainActor var logo: BrandLogo.Service { switch self { case .letterboxd: .letterboxd; case .imdb: .imdb; case .tvtime: .tvtime } }
    var hint: String {
        switch self {
        case .letterboxd: "Settings → Data → Export your data on letterboxd.com. Pick the ZIP (or its CSV files)."
        case .imdb: "Your Ratings or Watchlist → ⋯ → Export on imdb.com. Pick the CSV."
        case .tvtime: "Your data export from TV Time. Pick the ZIP (or its CSV files)."
        }
    }
}

/// One title from the export, before and after it's matched to TMDB.
struct ImportEntry: Sendable, Hashable {
    enum Kind: String, Sendable { case movie, show }
    var kind: Kind
    var name: String
    var year: Int?
    var imdb: String?
    var tvdb: Int?
    var tmdb: Int?
    /// 1–10.
    var rating: Double?
    var planned = false
    var plays: [ImportPlay] = []
}
struct ImportPlay: Sendable, Hashable {
    var season: Int?
    var episode: Int?
    /// ISO 8601.
    var watchedAt: String
}

enum HistoryImport {
    // MARK: Reading the files

    /// Shared budgets for all selected files, including the contents of archives.
    static let inputLimit = 64 * 1024 * 1024
    static let expandedLimit = 32 * 1024 * 1024
    enum ReadError: LocalizedError {
        case tooLarge, unreadable(String)
        var errorDescription: String? {
            switch self {
            case .tooLarge: "Import exceeds 64 MB of files or 32 MB of CSV data. Select a smaller batch."
            case .unreadable(let name): "Couldn’t read \(name). Nothing was imported. Check the file and try again."
            }
        }
    }

    static func readFiles(_ urls: [URL]) throws -> [(name: String, data: Data)] {
        var remaining = inputLimit
        return try urls.map { url in
            try Task.checkCancellation()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                var data = Data()
                while let chunk = try handle.read(upToCount: min(1 << 20, remaining + 1)), !chunk.isEmpty {
                    try Task.checkCancellation()
                    guard chunk.count <= remaining else { throw ReadError.tooLarge }
                    remaining -= chunk.count
                    data.append(chunk)
                }
                guard !data.isEmpty else { throw ReadError.unreadable(url.lastPathComponent) }
                return (url.lastPathComponent, data)
            } catch let error as ReadError { throw error }
            catch is CancellationError { throw CancellationError() }
            catch { throw ReadError.unreadable(url.lastPathComponent) }
        }
    }

    static func csvFiles(_ picked: [(name: String, data: Data)]) throws -> [(name: String, data: Data)] {
        var files: [(name: String, data: Data)] = []
        var input = inputLimit, remaining = expandedLimit
        for file in picked {
            try Task.checkCancellation()
            guard file.data.count <= input else { throw ReadError.tooLarge }
            input -= file.data.count
            if file.name.lowercased().hasSuffix(".zip") || file.data.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]) {
                files += try ZipReader.entries(file.data, name: file.name, remaining: &remaining)
            } else {
                guard file.data.count <= remaining else { throw ReadError.tooLarge }
                remaining -= file.data.count
                files.append(file)
            }
        }
        for file in files {
            try Task.checkCancellation()
            guard !file.data.contains(0), String(data: file.data, encoding: .utf8) != nil else {
                throw ReadError.unreadable(file.name)
            }
        }
        return files
    }

    static func entries(_ source: ImportSource, files: [(name: String, data: Data)]) -> [ImportEntry] {
        switch source {
        case .letterboxd: letterboxd(files)
        case .imdb: imdb(files)
        case .tvtime: tvTime(files)
        }
    }

    /// diary.csv (dated watches and their ratings), watched.csv (a watch for films with none
    /// dated), ratings.csv, watchlist.csv. Letterboxd's 0.5–5 stars are doubled to 1–10.
    static func letterboxd(_ files: [(name: String, data: Data)]) -> [ImportEntry] {
        var films: [String: ImportEntry] = [:]
        var watchedOn: [String: String] = [:]
        func key(_ row: [String: String]) -> String { (row["name"] ?? "") + "|" + (row["year"] ?? "") }
        func entry(_ row: [String: String]) -> ImportEntry? {
            guard let name = row["name"], !name.isEmpty else { return nil }
            return films[key(row)] ?? ImportEntry(kind: .movie, name: name, year: row["year"].flatMap { Int($0) })
        }
        for file in files {
            let base = (file.name as NSString).lastPathComponent.lowercased()
            // The ZIP also holds deleted/, orphaned/ and likes/ copies: only the main files count.
            let folder = file.name.lowercased()
            guard !folder.contains("deleted/"), !folder.contains("orphaned/"), !folder.contains("likes/") else { continue }
            for row in CSV.rows(file.data) {
                guard var film = entry(row) else { continue }
                let stars = row["rating"].flatMap { Double($0) }.map { $0 * 2 }
                switch base {
                case "diary.csv":
                    if let day = row["watched date"].flatMap(isoDay) ?? row["date"].flatMap(isoDay) { film.plays.append(ImportPlay(watchedAt: day)) }
                    if let stars { film.rating = stars }
                case "watched.csv":
                    if let day = row["date"].flatMap(isoDay) { watchedOn[key(row)] = day }
                case "ratings.csv":
                    if let stars { film.rating = stars }
                case "watchlist.csv":
                    film.planned = true
                default:
                    continue
                }
                films[key(row)] = film
            }
        }
        // Watched without a dated diary entry: one watch on the day it was logged.
        for (slot, day) in watchedOn {
            guard var film = films[slot], film.plays.isEmpty else { continue }
            film.plays.append(ImportPlay(watchedAt: day))
            films[slot] = film
        }
        return films.values.sorted { $0.name < $1.name }
    }

    /// Ratings CSV (Const, Your Rating, Date Rated, Title, Title Type, Year): a rating, and a
    /// movie counts as watched the day you rated it. Watchlist CSV (no Your Rating): Planned.
    /// Episode ratings are left out.
    static func imdb(_ files: [(name: String, data: Data)]) -> [ImportEntry] {
        var titles: [String: ImportEntry] = [:]
        for file in files {
            for row in CSV.rows(file.data) {
                guard let id = row["const"], id.hasPrefix("tt"), let name = row["title"] else { continue }
                let type = (row["title type"] ?? "movie").lowercased()
                // Games and podcasts are rated on IMDb too: TMDB has neither, and their names found films.
                if type.contains("episode") || type.contains("game") || type.contains("podcast") { continue }
                var title = titles[id] ?? ImportEntry(kind: type.contains("series") ? .show : .movie, name: name, year: row["year"].flatMap { Int($0) }, imdb: id)
                if let rating = row["your rating"].flatMap({ Double($0) }) {
                    title.rating = rating
                    if title.kind == .movie, let day = row["date rated"].flatMap(isoDay) ?? row["created"].flatMap(isoDay) { title.plays = [ImportPlay(watchedAt: day)] }
                } else {
                    title.planned = true
                }
                titles[id] = title
            }
        }
        return titles.values.sorted { $0.name < $1.name }
    }

    /// TV Time's episode watches: any CSV with a show, season and episode number (seen_episode.csv
    /// and the like), dated by when you marked it; the show is found by its TVDB id or name.
    static func tvTime(_ files: [(name: String, data: Data)]) -> [ImportEntry] {
        var shows: [String: ImportEntry] = [:]
        func column(_ row: [String: String], _ names: [String]) -> String? {
            for name in names { if let value = row[name], !value.isEmpty { return value } }
            return nil
        }
        for file in files {
            for row in CSV.rows(file.data) {
                guard let name = column(row, ["tv_show_name", "series_name", "show_name", "tv_show", "series"]),
                      let season = column(row, ["episode_season_number", "season_number", "season"]).flatMap({ Int($0) }),
                      let number = column(row, ["episode_number", "number", "episode"]).flatMap({ Int($0) }) else { continue }
                let tvdb = column(row, ["tv_show_id", "series_id", "tvdb_id", "show_id"]).flatMap { Int($0) }
                let slot = tvdb.map(String.init) ?? name.lowercased()
                var show = shows[slot] ?? ImportEntry(kind: .show, name: name, tvdb: tvdb)
                guard let day = column(row, ["created_at", "watched_at", "updated_at", "date"]).flatMap(isoTime) else { continue }
                if !show.plays.contains(where: { $0.season == season && $0.episode == number && $0.watchedAt == day }) {
                    show.plays.append(ImportPlay(season: season, episode: number, watchedAt: day))
                }
                shows[slot] = show
            }
        }
        return shows.values.sorted { $0.name < $1.name }
    }

    /// "2023-05-14" → noon that day (UTC), the time a dated-only watch is given.
    static func isoDay(_ value: String) -> String? {
        let day = value.trimmingCharacters(in: .whitespaces).prefix(10)
        guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return day + "T12:00:00.000Z"
    }
    /// "2019-03-02 21:33:12" (or ISO) → ISO 8601; a date alone → noon.
    static func isoTime(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespaces)
        if text.count == 10 { return isoDay(text) }
        // Unzoned TV Time exports use UTC. Respect explicit offsets and fractional seconds.
        var iso = text.replacingOccurrences(of: " ", with: "T")
        if iso.range(of: #"[Zz]|[+-]\d{2}:?\d{2}$"#, options: .regularExpression) == nil { iso += "Z" }
        guard let instant = DiaryDate.parse(iso) else { return nil }
        return Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(instant)
    }

    // MARK: Matching to TMDB

    /// Finds each title on TMDB (IMDb or TVDB id, else name and year). Returns the matched ones
    /// (the same title from several files merged) and the names it couldn't place.
    @MainActor static func match(_ entries: [ImportEntry], token: String, progress: @MainActor (Int, Int) -> Void) async -> (matched: [ImportEntry], missed: [String]) {
        var matched: [String: ImportEntry] = [:], missed: [String] = []
        for (index, entry) in entries.enumerated() {
            if Task.isCancelled { break }
            progress(index + 1, entries.count)
            guard let tmdb = await tmdbID(entry, token: token) else { missed.append(entry.year.map { "\(entry.name) (\($0))" } ?? entry.name); continue }
            let slot = entry.kind.rawValue + ":\(tmdb)"
            var value = entry
            value.tmdb = tmdb
            if let existing = matched[slot] {
                value = existing
                value.rating = entry.rating ?? existing.rating
                value.planned = existing.planned || entry.planned
                for play in entry.plays where !value.plays.contains(play) { value.plays.append(play) }
            }
            matched[slot] = value
        }
        return (matched.values.sorted { $0.name < $1.name }, missed)
    }
    @MainActor private static func tmdbID(_ entry: ImportEntry, token: String) async -> Int? {
        if let tmdb = entry.tmdb { return tmdb }
        func first(_ list: Any?) -> Int? { ((list as? [[String: Any]])?.first?["id"] as? NSNumber)?.intValue }
        if let imdb = entry.imdb, let found = try? await TMDBDirect.object("find/\(imdb)", query: ["external_source": "imdb_id"], token: token) {
            if let id = first(entry.kind == .movie ? found["movie_results"] : found["tv_results"]) { return id }
            // TMDB has it as the other kind (a TV special it keeps as a show): not some film of its name.
            if first(entry.kind == .movie ? found["tv_results"] : found["movie_results"]) != nil { return nil }
        }
        if let tvdb = entry.tvdb, let found = try? await TMDBDirect.object("find/\(tvdb)", query: ["external_source": "tvdb_id"], token: token),
           let id = first(found["tv_results"]) { return id }
        // A failed identifier lookup must not downgrade to a potentially different namesake.
        if entry.imdb != nil || entry.tvdb != nil { return nil }
        let path = entry.kind == .movie ? "search/movie" : "search/tv"
        if let year = entry.year,
           let found = try? await TMDBDirect.object(path, query: ["query": entry.name, entry.kind == .movie ? "year" : "first_air_date_year": String(year)], token: token),
           let id = pick(found["results"] as? [[String: Any]] ?? [], name: entry.name, year: year, movie: entry.kind == .movie) { return id }
        if let found = try? await TMDBDirect.object(path, query: ["query": entry.name], token: token) {
            return pick((found["results"] as? [[String: Any]]) ?? [], name: entry.name, year: entry.year, movie: entry.kind == .movie)
        }
        return nil
    }
    /// Text searches require one exact title (or original title) and the supplied year.
    nonisolated static func pick(_ results: [[String: Any]], name: String, year: Int?, movie: Bool) -> Int? {
        func normalized(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        let target = normalized(name)
        guard !target.isEmpty else { return nil }
        let fields = movie ? ["title", "original_title"] : ["name", "original_name"]
        var ids = Set<Int>()
        for row in results {
            guard fields.contains(where: { normalized(row[$0] as? String ?? "") == target }),
                  let id = (row["id"] as? NSNumber)?.intValue, id > 0 else { continue }
            if let year {
                guard let day = row[movie ? "release_date" : "first_air_date"] as? String,
                      Int(day.prefix(4)) == year else { continue }
            }
            ids.insert(id)
        }
        return ids.count == 1 ? ids.first : nil
    }

    // MARK: Into the diary

    /// The matched titles as a diary (titles, episodes, watches), ready for the backup restore.
    static func workspace(_ entries: [ImportEntry], now: Date = .now) -> Workspace {
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now)
        var titles: [MediaTitle] = [], episodes: [Episode] = [], events: [WatchEvent] = []
        for entry in entries {
            guard let tmdb = entry.tmdb else { continue }
            let movie = entry.kind == .movie
            let id = (movie ? "movie:" : "tv:") + String(tmdb)
            let status = !entry.plays.isEmpty ? (movie ? "completed" : "watching") : entry.planned ? "planned" : "completed"
            titles.append(.imported(id: id, name: entry.name, series: !movie, year: entry.year, tmdbId: tmdb, status: status, score: entry.rating, createdAt: stamp))
            var made = Set<String>()
            for (index, play) in entry.plays.enumerated() {
                var episodeID: String?
                if let season = play.season, let number = play.episode {
                    let episode = "\(id)|s\(season)e\(number)"
                    if made.insert(episode).inserted {
                        episodes.append(.numbered(id: episode, titleId: id, season: season, number: number))
                    }
                    episodeID = episode
                }
                let event = "import-\(id)-\(index)-\(play.watchedAt)"
                events.append(WatchEvent(id: event, operationId: event, titleId: id, episodeId: episodeID, watchedAt: play.watchedAt,
                                         recordedAt: play.watchedAt, origin: "import"))
            }
        }
        return Workspace(titles: titles, episodes: episodes, events: events)
    }
}

/// A small CSV reader: quoted fields, commas and line breaks inside quotes, "" for a quote.
/// Rows come back keyed by the header, lower-cased.
enum CSV {
    static func rows(_ data: Data) -> [[String: String]] {
        var text = String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var rows: [[String]] = [], row: [String] = [], field = "", quoted = false
        var iterator = text.makeIterator()
        var scanned = 0
        while let character = iterator.next() {
            scanned += 1
            if scanned % 4096 == 0, Task.isCancelled { return [] }
            if quoted {
                if character == "\"" {
                    // "" inside quotes is a quote; a lone one ends the quoted part.
                    var copy = iterator
                    if copy.next() == "\"" { field.append("\""); _ = iterator.next() } else { quoted = false }
                } else { field.append(character) }
                continue
            }
            switch character {
            case "\"": quoted = true
            case ",": row.append(field); field = ""
            case "\n", "\r\n", "\r":
                row.append(field); field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            default: field.append(character)
            }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        guard let header = rows.first?.map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) else { return [] }
        return rows.dropFirst().map { values in
            var keyed: [String: String] = [:]
            for (index, name) in header.enumerated() where index < values.count { keyed[name] = values[index].trimmingCharacters(in: .whitespaces) }
            return keyed
        }
    }
}

/// Opens a ZIP on the phone (stored or deflated entries; what Letterboxd and TV Time send).
enum ZipReader {
    static func entries(_ data: Data, name archive: String, remaining: inout Int) throws -> [(name: String, data: Data)] {
        let invalid = HistoryImport.ReadError.unreadable(archive)
        guard data.count <= HistoryImport.inputLimit else { throw HistoryImport.ReadError.tooLarge }
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
        guard bytes.count >= 22 else { throw invalid }
        // The end-of-directory record, within the last 64 KB.
        var end = -1
        var at = bytes.count - 22
        while at >= max(0, bytes.count - 65_557) { if u32(at) == 0x06054b50 { end = at; break }; at -= 1 }
        guard end >= 0, u16(end + 10) <= 4096 else { throw invalid }
        var out: [(name: String, data: Data)] = []
        var offset = u32(end + 16)
        for _ in 0..<u16(end + 10) {
            try Task.checkCancellation()
            guard offset + 46 <= end, u32(offset) == 0x02014b50 else { throw invalid }
            let method = u16(offset + 10), packed = u32(offset + 20), size = u32(offset + 24)
            let nameLength = u16(offset + 28), extra = u16(offset + 30), comment = u16(offset + 32), local = u32(offset + 42)
            guard offset + 46 + nameLength + extra + comment <= end else { throw invalid }
            let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            offset += 46 + nameLength + extra + comment
            guard name.lowercased().hasSuffix(".csv") else { continue }
            guard size <= remaining else { throw HistoryImport.ReadError.tooLarge }
            guard local + 30 <= bytes.count, u32(local) == 0x04034b50,
                  u16(local + 6) & 1 == 0, u16(local + 8) == method else { throw invalid }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + packed <= bytes.count else { throw invalid }
            if method == 0, packed == size {
                out.append((name, Data(bytes[start..<(start + packed)])))
            } else if method == 8, packed > 0,
                      let inflated = inflate(Data(bytes[start..<(start + packed)]), size: size) {
                out.append((name, inflated))
            } else { throw invalid }
            remaining -= size
        }
        guard !out.isEmpty else { throw invalid }
        return out
    }
    /// Raw DEFLATE (Apple's COMPRESSION_ZLIB) to exactly `size` bytes.
    private static func inflate(_ data: Data, size: Int) -> Data? {
        guard !data.isEmpty else { return nil }
        var out = Data(count: size + 1)
        let written = out.withUnsafeMutableBytes { target in
            data.withUnsafeBytes { source in
                compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, size + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { return nil }
        out.removeLast()
        return out
    }
}
