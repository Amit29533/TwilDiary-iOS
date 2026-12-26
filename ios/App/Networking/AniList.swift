import Foundation
import TwilDiaryCore

/// Anime characters come from AniList: TMDB lists only the cast (voice actors), not the
/// characters themselves. AniList's public API needs no key; the phone asks it directly,
/// so it costs the TwilDiary server nothing. Nothing private is sent, only a title and year.
struct AniPerson: Codable, Hashable, Sendable {
    let id: Int
    let name: String
    let image: String?
    var language: String? = nil
}
struct AniCharacter: Codable, Hashable, Sendable, Identifiable {
    let id: Int
    let name: String
    let native: String?
    let image: String?
    /// MAIN, SUPPORTING or BACKGROUND.
    let role: String?
    let voiceActor: AniPerson?
    var additionalVoiceActors: [AniPerson]? = nil
    var roleName: String { role == "MAIN" ? "Main" : role == "SUPPORTING" ? "Supporting" : "Background" }
}
/// An anime related to another on AniList: how ("SEQUEL", "SIDE_STORY"…) and which.
struct AniRelated: Hashable, Sendable, Identifiable {
    let relation: String
    let appearance: AniAppearance
    var id: Int { appearance.id }
    /// "Sequel", "Side story", "Main story", "Other"…
    var label: String {
        switch relation {
        case "PREQUEL": "Prequel"
        case "SEQUEL": "Sequel"
        case "PARENT": "Main story"
        case "SIDE_STORY": "Side story"
        case "SPIN_OFF": "Spin-off"
        case "ALTERNATIVE": "Alternative"
        case "SUMMARY": "Summary"
        case "COMPILATION": "Compilation"
        case "CONTAINS": "Contains"
        case "CHARACTER": "Same characters"
        default: "Other"
        }
    }
}

struct AniAppearance: Hashable, Sendable, Identifiable {
    let id: Int
    let title: String
    let cover: String?
    let year: Int?
    let role: String?
    let voiceActor: AniPerson?
    var format: String? = nil
    var alternateTitles: [String] = []
    var rating: Double? = nil
    /// A wide picture for a page header: the anime's banner (about 1900 × 400), else its biggest
    /// cover. `cover` (about 230 px wide) is only sharp as a small poster.
    var banner: String? = nil
    var names: [String] { [title] + alternateTitles }
    var kind: MediaKind? {
        switch format { case "MOVIE": .movie; case "TV", "TV_SHORT": .tv; default: nil }
    }
}
struct AniCharacterDetail: Sendable {
    let id: Int
    let name: String
    let native: String?
    let alternative: [String]
    let image: String?
    let description: String
    let gender: String?
    let age: String?
    let birthday: String?
    let bloodType: String?
    let favourites: Int?
    let appearances: [AniAppearance]
    var voiceActors: [AniPerson] {
        var seen = Set<Int>()
        return appearances.compactMap(\.voiceActor).filter { seen.insert($0.id).inserted }
    }
}
/// One character a voice actor plays, in one anime.
struct AniRole: Hashable, Sendable, Identifiable {
    let character: AniPerson
    let animeID: Int
    let anime: String
    let cover: String?
    let year: Int?
    let role: String?
    var format: String? = nil
    var alternateTitles: [String] = []
    var rating: Double? = nil
    /// A wide picture for a page header (see AniAppearance.banner).
    var banner: String? = nil
    /// Other anime (seasons, films) they voice this character in, besides `anime`.
    var moreAnime = 0
    var id: String { "\(character.id)-\(animeID)" }
    /// One card per character: their most popular anime (roles arrive most popular first),
    /// counting the other seasons and films instead of repeating the character.
    static func oncePerCharacter(_ roles: [AniRole]) -> [AniRole] {
        var order: [Int] = [], first: [Int: AniRole] = [:], count: [Int: Int] = [:]
        for role in roles {
            if first[role.character.id] == nil { order.append(role.character.id); first[role.character.id] = role }
            count[role.character.id, default: 0] += 1
        }
        return order.compactMap { id in
            guard var role = first[id] else { return nil }
            role.moreAnime = (count[id] ?? 1) - 1
            return role
        }
    }
}
extension AniVoiceActorDetail {
    /// Each character once (see AniRole.oncePerCharacter); `roles` keeps every anime.
    var characters: [AniRole] { AniRole.oncePerCharacter(roles) }
}
struct AniVoiceActorDetail: Sendable {
    let id: Int
    let name: String
    let native: String?
    let image: String?
    let description: String
    let age: Int?
    let birthday: String?
    let homeTown: String?
    let yearsActive: [Int]
    let favourites: Int?
    /// Most popular anime first; one entry per character and anime.
    let roles: [AniRole]
    /// As they gave it on AniList ("Female", "Male", "Non-binary"), when they did.
    var gender: String? = nil
}
/// A row of the AniList stats page "Voice actors": how many of your anime they voice in.
struct AniVoiceActorStat: Hashable, Sendable, Identifiable {
    let person: AniPerson
    let native: String?
    let count: Int
    let minutesWatched: Int
    var id: Int { person.id }
}
/// Characters ranked from your AniList anime list: main characters by how many of your anime
/// (seasons and films count separately) they're in.
struct AniCharacterStat: Hashable, Sendable, Identifiable {
    let person: AniPerson
    let native: String?
    let count: Int
    var id: Int { person.id }
}
enum AniListText {
    /// Sanitize the complete description before splitting it for layout; a spoiler
    /// can span several paragraphs and must stay hidden as a single block.
    static func markdown(_ description: String, hideSpoilers: Bool) -> String {
        var text = description.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)</p\s*>"#, with: "\n\n", options: .regularExpression)
        let spoiler = /~!(.|\n)*?!~/
        text = hideSpoilers ? text.replacing(spoiler, with: "") : text.replacingOccurrences(of: "~!", with: "").replacingOccurrences(of: "!~", with: "")
        return htmlLinks(text).replacing(/<[^>]+>/, with: "").replacing(/\n{3,}/, with: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func htmlLinks(_ input: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<a\s+[^>]*href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return input }
        let output = NSMutableString(string: input)
        for match in regex.matches(in: input, range: NSRange(input.startIndex..., in: input)).reversed() {
            guard let urlRange = Range(match.range(at: 1), in: input), let labelRange = Range(match.range(at: 2), in: input) else { continue }
            let label = String(input[labelRange]).replacingOccurrences(of: "]", with: "\\]")
            guard let url = URL(string: String(input[urlRange])), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
                output.replaceCharacters(in: match.range, with: label); continue
            }
            let address = url.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            output.replaceCharacters(in: match.range, with: "[" + label + "](" + address + ")")
        }
        return output as String
    }
    /// AniList's Markdown as styled text: [links](…) tappable, __bold__ bold, line breaks and "- "
    /// lists kept, HTML tags dropped and spoilers (~! … !~) left out while spoilers are hidden.
    /// Text that doesn't parse falls back to the plain readable version.
    static func formatted(_ description: String, hideSpoilers: Bool) -> AttributedString {
        let text = markdown(description, hideSpoilers: hideSpoilers)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(readable(description, hideSpoilers: hideSpoilers))
    }
    /// AniList's markup made readable: spoilers (~! … !~) are left out while spoilers are hidden.
    static func readable(_ description: String, hideSpoilers: Bool) -> String {
        var text = description.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)</p\s*>"#, with: "\n\n", options: .regularExpression)
        let spoiler = /~!(.|\n)*?!~/
        text = hideSpoilers ? text.replacing(spoiler, with: "") : text.replacingOccurrences(of: "~!", with: "").replacingOccurrences(of: "!~", with: "")
        for mark in ["__", "**"] { text = text.replacingOccurrences(of: mark, with: "") }
        text = text.replacing(/<[^>]+>/, with: "").replacing(/\n{3,}/, with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum AniListError: LocalizedError {
    case unavailable, notFound
    var errorDescription: String? {
        self == .notFound ? "AniList has no user or page by that name." : "AniList didn’t answer. Try again in a moment."
    }
    /// "twilight29533", "@twilight29533" or a profile link (anilist.co/user/twilight29533/…).
    static func username(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "anilist.co/user/", options: .caseInsensitive) {
            text = String(text[range.upperBound...].prefix { $0 != "/" && $0 != "?" && $0 != "#" })
        }
        if text.hasPrefix("@") { text.removeFirst() }
        return text.range(of: "^[A-Za-z0-9_-]{2,40}$", options: .regularExpression) != nil ? text : nil
    }
}

/// "Anime titles in English" (Settings → Language & region): AniList's English title when it's on,
/// its romaji title otherwise, each standing in for the other when AniList has only one.
/// (Diary titles come from TMDB, which names most anime in English already.)
enum AnimeTitleChoice {
    static let key = "animeEnglishTitles"
    static func pick(english: String?, romaji: String?) -> String {
        let english = english.flatMap { $0.isEmpty ? nil : $0 }, romaji = romaji.flatMap { $0.isEmpty ? nil : $0 }
        return (UserDefaults.standard.bool(forKey: key) ? english ?? romaji : romaji ?? english) ?? "Untitled"
    }
}

/// One anime episode on AniList's airing schedule.
struct AnimeAiring: Sendable, Hashable {
    let appearance: AniAppearance
    let episode: Int
    let airsAt: Date
    let genres: [String]
    let popularity: Int
}

actor AniListClient {
    /// The most pages of a full cast read (50 characters each), a page every two seconds.
    static let maxCharacterPages = 40
    static let shared = AniListClient()
    private var characterLists: [String: [AniCharacter]] = [:]
    private var details: [Int: AniCharacterDetail] = [:]
    private var voiceActors: [Int: AniVoiceActorDetail] = [:]
    private var userStats: [String: [AniVoiceActorStat]] = [:]
    private var userCharacters: [String: [AniCharacterStat]] = [:]
    /// Name lookups, misses included (nil), so a voice actor AniList lacks isn't asked again.
    private var staffByName: [String: AniPerson?] = [:]
    private var mediaIDs: [String: Int] = [:]
    private var originalLanguages: [Int: String] = [:]
    /// AniList anime → its TMDB title, however it was found (Wikidata, a search, a tap), kept on this
    /// iPhone so opening that anime again doesn't look it up again.
    private var tmdbTitles: [Int: CatalogRoute] = AniListClient.loadTitles() {
        didSet { AniListClient.saveTitles(tmdbTitles) }
    }
    private static let titlesKey = "aniList.tmdbTitles"
    private static func loadTitles() -> [Int: CatalogRoute] {
        var result: [Int: CatalogRoute] = [:]
        for (key, value) in (UserDefaults.standard.dictionary(forKey: titlesKey) as? [String: String]) ?? [:] {
            let parts = value.split(separator: ":")
            guard let id = Int(key), parts.count == 2, let tmdb = Int(parts[1]) else { continue }
            result[id] = CatalogRoute(kind: parts[0] == "movie" ? .movie : .tv, id: tmdb)
        }
        return result
    }
    private static func saveTitles(_ titles: [Int: CatalogRoute]) {
        let kept = titles.count > 600 ? Dictionary(uniqueKeysWithValues: titles.prefix(600).map { ($0.key, $0.value) }) : titles
        var saved: [String: String] = [:]
        for (id, route) in kept { saved[String(id)] = (route.kind == .movie ? "movie:" : "tv:") + String(route.id) }
        UserDefaults.standard.set(saved, forKey: titlesKey)
    }
    private var tmdbPeople: [Int: Int] = [:]
    /// The anime names already read, dropped when the title language setting changes so they're
    /// read again in the chosen language.
    func forgetTitles() { details = [:]; voiceActors = [:]; firstSeasons = [:]; trending = nil; mediaDetails = [:]; relatedLists = [:] }
    func tmdbTitle(_ id: Int) -> CatalogRoute? { tmdbTitles[id] }
    func tmdbPerson(_ id: Int) -> Int? { tmdbPeople[id] }
    func staffID(forTMDB id: Int) -> Int? { tmdbPeople.first { $0.value == id }?.key }
    func rememberPerson(staffID: Int, tmdbID: Int) {
        guard staffID > 0, tmdbID > 0 else { return }
        tmdbPeople[staffID] = tmdbID
    }
    func rememberTitle(_ id: Int, route: CatalogRoute) {
        guard id > 0, route.id > 0 else { return }
        tmdbTitles[id] = route
    }

    private var firstSeasons: [Int: AniAppearance?] = [:]
    /// The first season or main story an anime continues: its PARENT (for a special or side
    /// story), else its PREQUEL, followed back up to six steps. TMDB files later seasons and
    /// specials under that first entry. nil when the anime is itself the first, or AniList failed.
    func firstSeason(_ id: Int) async -> AniAppearance? {
        if let saved = firstSeasons[id] { return saved }
        struct Reply: Decodable { let Media: Node }
        struct Node: Decodable {
            let id: Int; let format: String?; let title: Title; let coverImage: Image?; let startDate: DateParts?; let relations: Relations?
        }
        struct Relations: Decodable { let edges: [Edge?] }
        struct Edge: Decodable { let relationType: String?; let node: Link? }
        struct Link: Decodable { let id: Int; let type: String? }
        struct Title: Decodable { let romaji: String?; let english: String? }
        var current = id, visited: Set<Int> = [id], first: Node?
        for _ in 0..<6 {
            guard let reply: Reply = try? await query("""
                query($id: Int) { Media(id: $id) { id format title { romaji english } coverImage { large } startDate { year } relations { edges { relationType node { id type } } } } }
                """, ["id": current]) else { return nil }
            first = reply.Media
            let edges = reply.Media.relations?.edges.compactMap { $0 } ?? []
            let earlier = edges.first { $0.relationType == "PARENT" && $0.node?.type == "ANIME" }
                ?? edges.first { $0.relationType == "PREQUEL" && $0.node?.type == "ANIME" }
            guard let next = earlier?.node?.id, visited.insert(next).inserted else { break }
            current = next
        }
        let found = first.flatMap { node -> AniAppearance? in
            guard node.id != id else { return nil }
            return AniAppearance(id: node.id, title: AnimeTitleChoice.pick(english: node.title.english, romaji: node.title.romaji), cover: node.coverImage?.large,
                                 year: node.startDate?.year, role: nil, voiceActor: nil, format: node.format,
                                 alternateTitles: [node.title.english, node.title.romaji].compactMap { $0 })
        }
        firstSeasons.updateValue(found, forKey: id)
        return found
    }

    private static func voiceLanguage(original: String?, country: String?) -> String? {
        if let code = original?.lowercased(), !code.isEmpty, code != "und", code != "xx" {
            if ["zh", "cn", "yue", "cmn"].contains(code) { return "Chinese" }
            return Locale(identifier: "en").localizedString(forLanguageCode: code)
        }
        switch country {
        case "CN", "TW", "HK": return "Chinese"
        case "KR": return "Korean"
        case "JP": return "Japanese"
        default: return nil
        }
    }

    /// Require a unique name and format match. Prefer the release year, tolerating a
    /// one-year regional release difference only when no exact-year candidate exists.
    func characters(title: String, year: Int?, movie: Bool, tmdbID: Int? = nil, full: Bool = false, originalLanguage: String? = nil) async throws -> [AniCharacter] {
        let key = "\(title.lowercased())|\(year ?? 0)|\(movie)"
        let cacheKey = "\(key)|\(tmdbID ?? 0)|\(originalLanguage ?? "")|\(full)"
        if let saved = characterLists[cacheKey] { return saved }

        struct Found: Decodable { let Page: PageResult; struct PageResult: Decodable { let media: [Media] } }
        struct Media: Decodable {
            struct Title: Decodable { let english: String?; let romaji: String?; let native: String? }
            let id: Int; let format: String?; let startDate: DateParts?; let countryOfOrigin: String?
            let title: Title; let synonyms: [String?]?
        }
        let found: Found = try await query("""
            query($search: String) { Page(perPage: 15) { media(search: $search, type: ANIME, sort: SEARCH_MATCH) {
              id format startDate { year } countryOfOrigin title { english romaji native } synonyms
            } } }
            """, ["search": title])
        let candidates = found.Page.media.filter { media in
            let formats = movie ? ["MOVIE"] : ["TV", "TV_SHORT", "ONA", "OVA", "SPECIAL"]
            guard formats.contains(media.format ?? "") else { return false }
            if let year {
                guard let release = media.startDate?.year, abs(release - year) <= 1 else { return false }
            }
            let aliases = [media.title.english, media.title.romaji, media.title.native] + (media.synonyms ?? [])
            return AnimeTitleMatching.matchesAlias(title, aliases: aliases.compactMap { $0 })
        }
        let exact = candidates.filter { year != nil && $0.startDate?.year == year }
        let matches = exact.isEmpty ? candidates : exact
        guard matches.count == 1, let match = matches.first else {
            characterLists[cacheKey] = []; return []
        }
        if let originalLanguage, originalLanguages[match.id] != originalLanguage {
            originalLanguages[match.id] = originalLanguage
            // Profiles opened before the title may have used AniList's country fallback.
            details = details.filter { !$0.value.appearances.contains(where: { $0.id == match.id }) }
        }
        let language = Self.voiceLanguage(original: originalLanguage ?? originalLanguages[match.id], country: match.countryOfOrigin)
        struct Characters: Decodable { let Media: MediaResult; struct MediaResult: Decodable { let characters: Connection } }
        struct Connection: Decodable {
            let edges: [Edge]
            let pageInfo: PageInfo
            struct PageInfo: Decodable { let hasNextPage: Bool }
        }
        struct Edge: Decodable { let role: String?; let node: Node; let voiceActors: [Staff] }
        var list: [AniCharacter] = []
        var seenCharacters = Set<Int>()
        var pageNumber = 1
        while true {
            try Task.checkCancellation()
            let page: Characters = try await query("""
                query($id: Int, $page: Int, $size: Int) {
                  Media(id: $id) {
                    characters(sort: [ROLE, RELEVANCE, ID], page: $page, perPage: $size) {
                      pageInfo { hasNextPage }
                      edges {
                        role
                        node { id name { full native } image { large } }
                        voiceActors(sort: [RELEVANCE, ID]) { id name { full } image { large } languageV2 }
                      }
                    }
                  }
                }
                """, ["id": match.id, "page": pageNumber, "size": full ? 50 : 25])
            let connection = page.Media.characters
            let countBefore = list.count
            for edge in connection.edges where seenCharacters.insert(edge.node.id).inserted {
                var seenVoices = Set<Int>()
                let voices = edge.voiceActors.filter { $0.speaks(language) && seenVoices.insert($0.id).inserted }.map(\.person)
                list.append(AniCharacter(id: edge.node.id, name: edge.node.name.full ?? "Unknown", native: edge.node.name.native,
                                         image: edge.node.image?.large, role: edge.role, voiceActor: voices.first,
                                         additionalVoiceActors: full ? Array(voices.dropFirst()) : nil))
            }
            guard full, connection.pageInfo.hasNextPage else { break }
            guard list.count > countBefore else { throw APIError.message("AniList returned a repeated credits page. Please try again.") }
            // AniList allows 30 requests a minute for now: a page every two seconds, as the AniList
            // sync paces itself, and no more than 40 pages (2,000 characters). A huge cast read
            // page after page at once ran into the limit and failed whole (2026-11-19).
            guard pageNumber < Self.maxCharacterPages else { break }
            try await Task.sleep(for: .seconds(2.1))
            pageNumber += 1
        }
        try Task.checkCancellation()
        characterLists[cacheKey] = list
        mediaIDs[key] = match.id
        if let tmdbID, tmdbID > 0 {
            tmdbTitles[match.id] = CatalogRoute(kind: movie ? .movie : .tv, id: tmdbID)
        }
        return list
    }

    private var trending: (at: Date, items: [AniAppearance])?
    /// AniList's trending anime right now (public, no sign-in), for Search's start page; kept 30 min.
    func trendingAnime() async throws -> [AniAppearance] {
        if let trending, Date().timeIntervalSince(trending.at) < 1800 { return trending.items }
        struct Reply: Decodable { struct Page: Decodable { let media: [MediaNode] }; let Page: Page }
        struct MediaNode: Decodable {
            struct Title: Decodable { let english: String?; let romaji: String? }
            let id: Int; let format: String?; let title: Title; let coverImage: Image?; let startDate: DateParts?; let averageScore: Int?
        }
        let reply: Reply = try await query("query { Page(perPage: 15) { media(sort: [TRENDING_DESC, POPULARITY_DESC], type: ANIME, isAdult: false) { id format averageScore title { english romaji } coverImage { large } startDate { year } } } }", [:])
        let items = reply.Page.media.map { m in
            AniAppearance(id: m.id, title: AnimeTitleChoice.pick(english: m.title.english, romaji: m.title.romaji), cover: m.coverImage?.large, year: m.startDate?.year, role: nil, voiceActor: nil, format: m.format, alternateTitles: [m.title.english, m.title.romaji].compactMap { $0 }, rating: m.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil })
        }
        trending = (Date(), items)
        return items
    }

    private var browseTags: (at: Date, names: [String])?
    private var browseTagImages: [String: String] = [:]
    /// Canonical AniList genre names used by Search tiles, artwork, and result queries.
    static let browseGenres = [
        "Action", "Adventure", "Fantasy", "Romance", "Comedy", "Sports", "Horror",
        "Sci-Fi", "Slice of Life", "Drama", "Mystery", "Thriller", "Supernatural",
        "Psychological", "Music", "Mecha", "Mahou Shoujo"
    ]

    func searchBrowseTags() async throws -> [String] {
        if let browseTags, Date.now.timeIntervalSince(browseTags.at) < 86_400 { return browseTags.names }
        struct Reply: Decodable {
            struct Tag: Decodable { let name: String; let isAdult: Bool?; let isGeneralSpoiler: Bool? }
            let MediaTagCollection: [Tag]
        }
        let reply: Reply = try await query("query { MediaTagCollection { name isAdult isGeneralSpoiler } }", [:])
        let tags = reply.MediaTagCollection.filter { $0.isAdult != true && $0.isGeneralSpoiler != true }.map(\.name)
        let names = Set(Self.browseGenres).union(tags).sorted()
        browseTags = (.now, names)
        return names
    }

    struct BrowseTagPage: Sendable {
        let items: [AniAppearance]
        let hasNext: Bool
    }

    func browseTagArtwork(_ tag: String) async throws -> String? {
        if let cached = browseTagImages[tag] { return cached }
        let page = try await browseTag(tag, page: 1, sort: "POPULARITY_DESC", minimum: nil, period: nil, perPage: 5)
        let image = page.items.lazy.compactMap(\.banner).first ?? page.items.lazy.compactMap(\.cover).first
        browseTagImages[tag] = image
        return image
    }

    func browseTag(_ tag: String, page: Int, sort: String, minimum: Int?, period: Int?, perPage: Int = 24) async throws -> BrowseTagPage {
        struct Reply: Decodable {
            struct Media: Decodable {
                struct Title: Decodable { let english: String?; let romaji: String? }
                let id: Int; let format: String?; let averageScore: Int?
                let title: Title; let coverImage: Image?; let startDate: DateParts?; let bannerImage: String?
            }
            struct Page: Decodable {
                struct PageInfo: Decodable { let hasNextPage: Bool }
                let pageInfo: PageInfo; let media: [Media]
            }
            let Page: Page
        }
        var variables: [String: any Sendable] = ["page": page, "perPage": perPage, "sort": [sort]]
        variables[Self.browseGenres.contains(tag) ? "genre" : "tag"] = tag
        if let minimum { variables["minimum"] = minimum * 10 - 1 }
        if let period {
            variables["from"] = period * 10_000
            variables["to"] = (period + 10) * 10_000
        }
        let reply: Reply = try await query("""
            query($tag: String, $genre: String, $page: Int, $perPage: Int, $sort: [MediaSort], $minimum: Int, $from: FuzzyDateInt, $to: FuzzyDateInt) {
              Page(page: $page, perPage: $perPage) {
                pageInfo { hasNextPage }
                media(type: ANIME, isAdult: false, tag: $tag, genre: $genre, sort: $sort, averageScore_greater: $minimum,
                      startDate_greater: $from, startDate_lesser: $to) {
                  id format averageScore title { english romaji } coverImage { large } startDate { year } bannerImage
                }
              }
            }
            """, variables)
        let items = reply.Page.media.map { item in
            AniAppearance(id: item.id, title: AnimeTitleChoice.pick(english: item.title.english, romaji: item.title.romaji),
                          cover: item.coverImage?.large, year: item.startDate?.year, role: nil, voiceActor: nil,
                          format: item.format, alternateTitles: [item.title.english, item.title.romaji].compactMap { $0 },
                          rating: item.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil },
                          banner: item.bannerImage)
        }
        return BrowseTagPage(items: items, hasNext: reply.Page.pageInfo.hasNextPage)
    }

    /// Every anime episode airing between two times (AniList's airing schedule, public, no sign-in),
    /// for the calendar's Everything view; adult titles left out. Up to 150, kept 30 min per window.
    private var airingCache: [String: (at: Date, items: [AnimeAiring])] = [:]
    func airing(from start: Date, to end: Date) async throws -> [AnimeAiring] {
        let key = "\(Int(start.timeIntervalSince1970) / 3600)|\(Int(end.timeIntervalSince1970) / 3600)"
        if let saved = airingCache[key], Date().timeIntervalSince(saved.at) < 1800 { return saved.items }
        struct Reply: Decodable { struct Page: Decodable { let pageInfo: Info; let airingSchedules: [Slot] }; let Page: Page }
        struct Info: Decodable { let hasNextPage: Bool? }
        struct Slot: Decodable { let airingAt: Int; let episode: Int; let media: MediaNode? }
        struct MediaNode: Decodable {
            struct Title: Decodable { let english: String?; let romaji: String? }
            let id: Int; let format: String?; let isAdult: Bool?; let popularity: Int?; let averageScore: Int?
            let genres: [String]?; let title: Title; let coverImage: Image?; let startDate: DateParts?
        }
        var items: [AnimeAiring] = []
        for page in 1...3 {
            let reply: Reply = try await query("query($from: Int, $to: Int, $page: Int) { Page(page: $page, perPage: 50) { pageInfo { hasNextPage } airingSchedules(airingAt_greater: $from, airingAt_lesser: $to, sort: TIME) { airingAt episode media { id format isAdult popularity averageScore genres title { english romaji } coverImage { large } startDate { year } } } } }", ["from": Int(start.timeIntervalSince1970), "to": Int(end.timeIntervalSince1970), "page": page])
            for slot in reply.Page.airingSchedules {
                guard let m = slot.media, m.isAdult != true else { continue }
                let appearance = AniAppearance(id: m.id, title: AnimeTitleChoice.pick(english: m.title.english, romaji: m.title.romaji), cover: m.coverImage?.large,
                                               year: m.startDate?.year, role: nil, voiceActor: nil, format: m.format,
                                               alternateTitles: [m.title.english, m.title.romaji].compactMap { $0 },
                                               rating: m.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil })
                items.append(AnimeAiring(appearance: appearance, episode: slot.episode, airsAt: Date(timeIntervalSince1970: TimeInterval(slot.airingAt)),
                                         genres: m.genres ?? [], popularity: m.popularity ?? 0))
            }
            if reply.Page.pageInfo.hasNextPage != true { break }
        }
        if airingCache.count > 8 { airingCache.removeAll() }
        airingCache[key] = (Date(), items)
        return items
    }

    private var relatedLists: [String: [AniRelated]] = [:]
    /// The anime's sequels, prequels, side stories, spin-offs and the like, as AniList relates them
    /// (anime only: the manga or novel it adapts isn't listed), in story order: prequel, sequel,
    /// main story, side stories, then the rest. Empty when AniList has no anime of that name
    /// released within a year of `year` (better none than wrong).
    func related(title: String, year: Int?, movie: Bool) async throws -> [AniRelated] {
        let key = "\(title.lowercased())|\(year ?? 0)|\(movie)"
        if let saved = relatedLists[key] { return saved }
        var id = mediaIDs[key]
        if id == nil {
            struct Found: Decodable { let Page: PageResult; struct PageResult: Decodable { let media: [Media] } }
            struct Media: Decodable { let id: Int; let format: String?; let startDate: DateParts? }
            let found: Found = try await query("""
                query($search: String) { Page(perPage: 6) { media(search: $search, type: ANIME, sort: SEARCH_MATCH) { id format startDate { year } } } }
                """, ["search": title])
            let candidates = found.Page.media.filter { media in
                guard let year else { return true }
                guard let started = media.startDate?.year else { return false }
                return abs(started - year) <= 1
            }
            id = (candidates.first(where: { ($0.format == "MOVIE") == movie }) ?? candidates.first)?.id
        }
        guard let id else { relatedLists[key] = []; return [] }
        struct Reply: Decodable { let Media: Node; struct Node: Decodable { let relations: Relations? } }
        struct Relations: Decodable { let edges: [Edge?] }
        struct Edge: Decodable { let relationType: String?; let node: Item? }
        struct Item: Decodable {
            struct Title: Decodable { let english: String?; let romaji: String? }
            let id: Int; let type: String?; let format: String?; let title: Title; let coverImage: Image?; let startDate: DateParts?; let averageScore: Int?
        }
        let reply: Reply = try await query("""
            query($id: Int) { Media(id: $id) { relations { edges { relationType node { id type format title { english romaji } coverImage { large } startDate { year } averageScore } } } } }
            """, ["id": id])
        let order = ["PREQUEL", "SEQUEL", "PARENT", "SIDE_STORY", "SPIN_OFF", "ALTERNATIVE", "SUMMARY", "COMPILATION", "CONTAINS", "CHARACTER", "OTHER"]
        var seen = Set<Int>()
        let list: [AniRelated] = (reply.Media.relations?.edges ?? []).compactMap { edge in
            guard let edge, let node = edge.node, node.type == "ANIME", let type = edge.relationType, order.contains(type), seen.insert(node.id).inserted else { return nil }
            let appearance = AniAppearance(id: node.id, title: AnimeTitleChoice.pick(english: node.title.english, romaji: node.title.romaji), cover: node.coverImage?.large,
                                           year: node.startDate?.year, role: nil, voiceActor: nil, format: node.format,
                                           alternateTitles: [node.title.english, node.title.romaji].compactMap { $0 },
                                           rating: node.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil })
            return AniRelated(relation: type, appearance: appearance)
        }.sorted { (order.firstIndex(of: $0.relation) ?? 99, $0.appearance.year ?? 9999) < (order.firstIndex(of: $1.relation) ?? 99, $1.appearance.year ?? 9999) }
        if relatedLists.count > 100 { relatedLists.removeAll() }
        relatedLists[key] = list
        return list
    }

    private var mediaDetails: [Int: AniAppearance] = [:]
    func media(_ id: Int) async throws -> AniAppearance {
        if let saved = mediaDetails[id] { return saved }
        struct Reply: Decodable { let Media: MediaNode }
        struct MediaNode: Decodable {
            struct Title: Decodable { let english: String?; let romaji: String? }
            let id: Int; let format: String?; let title: Title; let coverImage: Image?; let startDate: DateParts?; let averageScore: Int?
        }
        let reply: Reply = try await query("query($id: Int) { Media(id: $id, type: ANIME) { id format averageScore title { english romaji } coverImage { large } startDate { year } } }", ["id": id])
        let m = reply.Media
        let value = AniAppearance(id: m.id, title: AnimeTitleChoice.pick(english: m.title.english, romaji: m.title.romaji), cover: m.coverImage?.large, year: m.startDate?.year, role: nil, voiceActor: nil, format: m.format, alternateTitles: [m.title.english, m.title.romaji].compactMap { $0 }, rating: m.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil })
        if mediaDetails.count >= 100 { mediaDetails.removeAll() }
        mediaDetails[id] = value
        return value
    }

    func character(_ id: Int) async throws -> AniCharacterDetail {
        if let saved = details[id] { return saved }
        struct Result: Decodable { let Character: CharacterNode }
        struct CharacterNode: Decodable {
            let id: Int; let name: Name; let image: Image?; let description: String?; let gender: String?; let age: String?
            let dateOfBirth: DateParts?; let bloodType: String?; let favourites: Int?; let media: Connection
        }
        struct Connection: Decodable { let edges: [Edge] }
        struct Edge: Decodable { let characterRole: String?; let node: MediaNode; let voiceActors: [Staff] }
        struct MediaNode: Decodable { let id: Int; let format: String?; let countryOfOrigin: String?; let title: Title; let coverImage: Image?; let bannerImage: String?; let startDate: DateParts?; let averageScore: Int? }
        struct Title: Decodable { let romaji: String?; let english: String? }
        let result: Result = try await query("""
            query($id: Int) { Character(id: $id) { id name { full native alternative } image { large } description(asHtml: false) gender age dateOfBirth { year month day } bloodType favourites media(sort: [POPULARITY_DESC], type: ANIME, perPage: 12) { edges { characterRole node { id format countryOfOrigin averageScore title { romaji english } coverImage { large extraLarge } bannerImage startDate { year } } voiceActors(sort: [RELEVANCE, ID]) { id name { full } image { large } languageV2 } } } } }
            """, ["id": id])
        let node = result.Character
        let detail = AniCharacterDetail(
            id: node.id, name: node.name.full ?? node.name.native ?? "Unknown", native: node.name.native, alternative: node.name.alternative ?? [],
            image: node.image?.large, description: node.description ?? "", gender: node.gender, age: node.age,
            birthday: node.dateOfBirth?.text, bloodType: node.bloodType, favourites: node.favourites,
            appearances: node.media.edges.map { edge in
                AniAppearance(id: edge.node.id, title: AnimeTitleChoice.pick(english: edge.node.title.english, romaji: edge.node.title.romaji), cover: edge.node.coverImage?.large,
                              year: edge.node.startDate?.year, role: edge.characterRole,
                              voiceActor: edge.voiceActors.first { $0.speaks(Self.voiceLanguage(original: originalLanguages[edge.node.id], country: edge.node.countryOfOrigin)) }?.person,
                              format: edge.node.format, alternateTitles: [edge.node.title.english, edge.node.title.romaji].compactMap { $0 }, rating: edge.node.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil },
                              banner: edge.node.bannerImage ?? edge.node.coverImage?.extraLarge)
            })
        details[id] = detail
        return detail
    }

    /// A voice actor (AniList staff): profile and the characters they voice, most popular anime first.
    func voiceActor(_ id: Int) async throws -> AniVoiceActorDetail {
        if let saved = voiceActors[id] { return saved }
        struct Result: Decodable { let Staff: StaffNode }
        struct StaffNode: Decodable {
            let id: Int; let name: Name; let image: Image?; let description: String?; let gender: String?; let age: Int?
            let dateOfBirth: DateParts?; let homeTown: String?; let yearsActive: [Int]?; let favourites: Int?; let characterMedia: Connection
        }
        struct Connection: Decodable { let edges: [Edge] }
        // AniList can leave an empty (null) slot in these lists; one must not sink the whole page.
        struct Edge: Decodable { let characterRole: String?; let node: MediaNode; let characters: [Node?] }
        struct MediaNode: Decodable { let id: Int; let type: String?; let format: String?; let title: Title; let coverImage: Image?; let bannerImage: String?; let startDate: DateParts?; let averageScore: Int? }
        struct Title: Decodable { let romaji: String?; let english: String? }
        // characterMedia takes no `type` filter (AniList rejects the whole query), so each role
        // says its media type and only anime are kept.
        let result: Result = try await query("""
            query($id: Int) { Staff(id: $id) { id name { full native } image { large } description(asHtml: false) gender age dateOfBirth { year month day } homeTown yearsActive favourites characterMedia(sort: [POPULARITY_DESC], perPage: 25) { edges { characterRole node { id type format averageScore title { romaji english } coverImage { large extraLarge } bannerImage startDate { year } } characters { id name { full } image { large } } } } } }
            """, ["id": id])
        let node = result.Staff
        var seen = Set<String>()
        let roles = node.characterMedia.edges.filter { $0.node.type == nil || $0.node.type == "ANIME" }.flatMap { edge in
            edge.characters.compactMap { $0 }.map { character in
                AniRole(character: AniPerson(id: character.id, name: character.name.full ?? "Unknown", image: character.image?.large),
                        animeID: edge.node.id, anime: AnimeTitleChoice.pick(english: edge.node.title.english, romaji: edge.node.title.romaji),
                        cover: edge.node.coverImage?.large, year: edge.node.startDate?.year, role: edge.characterRole,
                        format: edge.node.format, alternateTitles: [edge.node.title.english, edge.node.title.romaji].compactMap { $0 }, rating: edge.node.averageScore.flatMap { (1...100).contains($0) ? Double($0) / 10 : nil },
                        banner: edge.node.bannerImage ?? edge.node.coverImage?.extraLarge)
            }
        }.filter { seen.insert($0.id).inserted }
        let detail = AniVoiceActorDetail(
            id: node.id, name: node.name.full ?? node.name.native ?? "Unknown", native: node.name.native, image: node.image?.large,
            description: node.description ?? "", age: node.age, birthday: node.dateOfBirth?.text, homeTown: node.homeTown,
            yearsActive: node.yearsActive ?? [], favourites: node.favourites, roles: roles, gender: node.gender)
        voiceActors[id] = detail
        return detail
    }

    /// The AniList stats page "Voice actors" for a public profile: most anime watched first.
    func topVoiceActors(user: String) async throws -> [AniVoiceActorStat] {
        let key = user.lowercased()
        if let saved = userStats[key] { return saved }
        struct Result: Decodable { let User: UserNode? }
        struct UserNode: Decodable { let statistics: Statistics }
        struct Statistics: Decodable { let anime: Anime }
        struct Anime: Decodable { let voiceActors: [Row] }
        struct Row: Decodable { let count: Int; let minutesWatched: Int; let voiceActor: Staff? }
        let result: Result = try await query("""
            query($name: String) { User(name: $name) { statistics { anime { voiceActors(limit: 10, sort: [COUNT_DESC]) { count minutesWatched voiceActor { id name { full native } image { large } } } } } } }
            """, ["name": user])
        guard let found = result.User else { throw AniListError.notFound }
        let rows = found.statistics.anime.voiceActors.compactMap { row in
            row.voiceActor.map { actor in
                AniVoiceActorStat(person: AniPerson(id: actor.id, name: actor.name.full ?? "Unknown", image: actor.image?.large),
                                  native: actor.name.native, count: row.count, minutesWatched: row.minutesWatched)
            }
        }
        userStats[key] = rows
        return rows
    }
    /// Main characters in the most anime on a public AniList list (watched, watching or rewatching).
    func topCharacters(user: String) async throws -> [AniCharacterStat] {
        let key = user.lowercased()
        if let saved = userCharacters[key] { return saved }
        struct Result: Decodable { let Page: PageNode }
        struct PageNode: Decodable { let pageInfo: PageInfo; let mediaList: [Entry?] }
        struct PageInfo: Decodable { let hasNextPage: Bool? }
        struct Entry: Decodable { let media: Media? }
        struct Media: Decodable { let id: Int; let characters: Characters? }
        struct Characters: Decodable { let nodes: [Node?] }
        var tally: [Int: (character: Node, anime: Set<Int>)] = [:]
        // At most 10 pages of 50 entries: 500 anime, a handful of requests.
        for page in 1...10 {
            let result: Result
            do { result = try await query("""
                query($name: String, $page: Int) { Page(page: $page, perPage: 50) { pageInfo { hasNextPage } mediaList(userName: $name, type: ANIME, status_in: [COMPLETED, CURRENT, REPEATING]) { media { id characters(role: MAIN, perPage: 6, sort: [ROLE, RELEVANCE, ID]) { nodes { id name { full native } image { large } } } } } } }
                """, ["name": user, "page": page]) }
            catch AniListError.unavailable where page == 1 {
                // AniList answers an unknown user here with a 500, not a 404: ask about the user
                // so the message says so instead of "try again".
                try await requireUser(user)
                throw AniListError.unavailable
            }
            for entry in result.Page.mediaList {
                guard let media = entry?.media else { continue }
                for character in (media.characters?.nodes ?? []).compactMap({ $0 }) {
                    var row = tally[character.id] ?? (character: character, anime: Set<Int>())
                    row.anime.insert(media.id)
                    tally[character.id] = row
                }
            }
            if result.Page.pageInfo.hasNextPage != true { break }
        }
        let rows = tally.values
            .map { AniCharacterStat(person: AniPerson(id: $0.character.id, name: $0.character.name.full ?? "Unknown", image: $0.character.image?.large),
                                    native: $0.character.name.native, count: $0.anime.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.person.name < $1.person.name }
        let top = Array(rows.prefix(10))
        userCharacters[key] = top
        return top
    }
    /// AniList staff (photo and page) for TMDB voice actor names: one request for all of them; when
    /// AniList lacks one name it fails the whole request (404 with every result empty, seen live),
    /// so then each name is asked on its own. Best effort: a name without a match is simply absent.
    func staff(named names: [String]) async -> [String: AniPerson] {
        let wanted = Array(Set(names.filter { !staffByName.keys.contains($0) }))
        if !wanted.isEmpty {
            do {
                let found = try await searchStaff(wanted)
                for name in wanted { staffByName[name] = found[name] }
            } catch AniListError.notFound {
                for name in wanted {
                    do { staffByName[name] = try await searchStaff([name])[name] }
                    catch AniListError.notFound { staffByName[name] = .some(nil) }
                    catch { break }
                }
            } catch {
                // AniList unreachable: nothing is remembered, so the next look tries again.
            }
        }
        var result: [String: AniPerson] = [:]
        for name in names { if let person = staffByName[name] ?? nil { result[name] = person } }
        return result
    }
    private func searchStaff(_ names: [String]) async throws -> [String: AniPerson] {
        struct Hit: Decodable { let id: Int; let name: Name; let image: Image? }
        let arguments = names.indices.map { "$n\($0): String" }.joined(separator: ", ")
        let fields = names.indices.map { "s\($0): Staff(search: $n\($0)) { id name { full native } image { large } }" }.joined(separator: " ")
        var variables: [String: any Sendable] = [:]
        for (index, name) in names.enumerated() { variables["n\(index)"] = name }
        let found: [String: Hit?] = try await query("query(\(arguments)) { \(fields) }", variables)
        var result: [String: AniPerson] = [:]
        for (index, name) in names.enumerated() {
            // Search returns the closest staff entry; only the same person (spelling aside) counts.
            if let hit = found["s\(index)"] ?? nil, Self.sameName(hit.name.full ?? "", name) {
                result[name] = AniPerson(id: hit.id, name: hit.name.full ?? name, image: hit.image?.large)
            }
        }
        return result
    }
    /// "Yoko Hikasa" (TMDB) and "Youko Hikasa" (AniList) are one person: case, accents and long
    /// vowels (ou, oo, uu) are ignored.
    static func sameName(_ a: String, _ b: String) -> Bool { PersonIdentityMatching.sameName(a, b) }
    /// Throws `notFound` when AniList has no such user (its answer to this is a 404).
    private func requireUser(_ user: String) async throws {
        struct Result: Decodable { let User: Found? }
        struct Found: Decodable { let id: Int }
        let result: Result = try await query("query($name: String) { User(name: $name) { id } }", ["name": user])
        if result.User == nil { throw AniListError.notFound }
    }
    /// Pull to refresh asks AniList again.
    func forgetStats() { userStats = [:]; userCharacters = [:] }

    func searchPeople(_ search: String, page: Int) async throws -> SearchPeoplePage {
        struct Reply: Decodable {
            let characters: CharacterPage
            let performers: PerformerPage
            struct CharacterPage: Decodable { let characters: [Character]; let pageInfo: PageInfo }
            /// A character with the anime it's best known from (its most popular).
            struct Character: Decodable {
                let id: Int; let name: Name; let image: Image?; let media: Media?
                struct Media: Decodable { let nodes: [Title] }
                struct Title: Decodable { let title: Titles }
                struct Titles: Decodable { let english: String?; let romaji: String? }
                var from: String? { media?.nodes.first.flatMap { $0.title.english ?? $0.title.romaji } }
            }
            struct PerformerPage: Decodable { let staff: [Performer]; let pageInfo: PageInfo }
            struct PageInfo: Decodable { let hasNextPage: Bool }
            struct Performer: Decodable { let id: Int; let name: Name; let image: Image?; let primaryOccupations: [String]? }
        }
        // AniList permits only one collection per Page, so each collection has
        // its own aliased page within the same request.
        let reply: Reply = try await query("""
            query($search: String, $page: Int) {
              characters: Page(page: $page, perPage: 12) {
                pageInfo { hasNextPage }
                characters(search: $search, sort: SEARCH_MATCH) { id name { full } image { large } media(perPage: 1, sort: POPULARITY_DESC) { nodes { title { english romaji } } } }
              }
              performers: Page(page: $page, perPage: 12) {
                pageInfo { hasNextPage }
                staff(search: $search, sort: SEARCH_MATCH) { id name { full } image { large } primaryOccupations }
              }
            }
            """, ["search": search, "page": page])
        let items = reply.characters.characters.compactMap { node in node.name.full.map { SearchPerson(id: node.id, name: $0, image: node.image?.large, kind: "character", detail: node.from) } }
            + reply.performers.staff.filter { $0.primaryOccupations?.contains(where: { $0.localizedCaseInsensitiveContains("voice") }) == true }.compactMap { node in node.name.full.map { SearchPerson(id: node.id, name: $0, image: node.image?.large, kind: "voice") } }
        let hasMore = reply.characters.pageInfo.hasNextPage || reply.performers.pageInfo.hasNextPage
        return SearchPeoplePage(items: items, page: page, totalPages: hasMore ? page + 1 : page)
    }

    private var avatarCache: (date: Date, values: [ProfileAvatarChoice])?
    func popularAvatars() async throws -> [ProfileAvatarChoice] {
        if let avatarCache, Date.now.timeIntervalSince(avatarCache.date) < 3600 { return avatarCache.values }
        struct Reply: Decodable { let Page: PageValue; struct PageValue: Decodable { let characters: [Node] } }
        let response: Reply = try await query("query { Page(perPage: 18) { characters(sort: FAVOURITES_DESC) { id name { full } image { large } } } }", [:])
        let values = response.Page.characters.compactMap { node -> ProfileAvatarChoice? in
            guard let name = node.name.full, !name.isEmpty else { return nil }
            return ProfileAvatarChoice(id: node.id, name: name, image: node.image?.large)
        }
        avatarCache = (.now, values); return values
    }

    // MARK: Shared shapes and the request

    fileprivate struct Name: Decodable { let full: String?; let native: String?; let alternative: [String]? }
    fileprivate struct Image: Decodable { let large: String?; var extraLarge: String? = nil }
    fileprivate struct Node: Decodable { let id: Int; let name: Name; let image: Image? }
    fileprivate struct Staff: Decodable {
        let id: Int; let name: Name; let image: Image?; let languageV2: String?
        func speaks(_ language: String?) -> Bool {
            guard let language, let languageV2 else { return false }
            return language.caseInsensitiveCompare(languageV2) == .orderedSame
        }
        var person: AniPerson { AniPerson(id: id, name: name.full ?? "Unknown", image: image?.large, language: languageV2) }
    }
    fileprivate struct DateParts: Decodable {
        let year: Int?; let month: Int?; let day: Int?
        var text: String? { ProfileDate.partial(year: year, month: month, day: day) }
    }
    /// This season's most popular anime (TV, short and web series), with when each next episode airs.
    func seasonal(_ season: SeasonalAnime.Season, year: Int) async throws -> [SeasonalAnime] {
        struct Reply: Decodable { struct Page: Decodable { let media: [Media] }; let Page: Page }
        struct Media: Decodable {
            let id: Int; let title: Titles; let coverImage: Cover?; let format: String?; let averageScore: Int?
            let startDate: DateParts?; let episodes: Int?; let nextAiringEpisode: Next?
            struct Titles: Decodable { let english: String?; let romaji: String? }
            struct Cover: Decodable { let large: String? }
            struct Next: Decodable { let airingAt: Int; let episode: Int }
        }
        let reply: Reply = try await query("""
            query($season: MediaSeason, $year: Int) {
              Page(perPage: 24) {
                media(season: $season, seasonYear: $year, type: ANIME, isAdult: false, sort: POPULARITY_DESC, format_in: [TV, TV_SHORT, ONA]) {
                  id title { english romaji } coverImage { large } format averageScore startDate { year } episodes
                  nextAiringEpisode { airingAt episode }
                }
              }
            }
            """, ["season": season.rawValue, "year": year])
        return reply.Page.media.compactMap { media in
            guard let name = media.title.english ?? media.title.romaji else { return nil }
            return SeasonalAnime(id: media.id, name: name, cover: media.coverImage?.large, format: media.format,
                                 year: media.startDate?.year ?? year, score: media.averageScore.map { Double($0) / 10 },
                                 episodes: media.episodes, nextEpisode: media.nextAiringEpisode?.episode,
                                 nextAiring: media.nextAiringEpisode.map { Date(timeIntervalSince1970: TimeInterval($0.airingAt)) })
        }
    }
    /// AniList's GraphQL reply: the answer under `data`.
    private struct Envelope<D: Decodable>: Decodable { let data: D? }
    private func query<T: Decodable>(_ text: String, _ variables: [String: any Sendable]) async throws -> T {
        var request = URLRequest(url: URL(string: "https://graphql.anilist.co")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let body: [String: Any] = ["query": text, "variables": variables]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { throw AniListError.unavailable }
        if (response as? HTTPURLResponse)?.statusCode == 404 { throw AniListError.notFound }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let value = try? JSONDecoder().decode(Envelope<T>.self, from: data).data else { throw AniListError.unavailable }
        return value
    }
}

#if DEBUG
/// UI tests never reach AniList.
enum AniListPreview {
    static let characters = [
        AniCharacter(id: 1, name: "Frieren", native: "フリーレン", image: nil, role: "MAIN", voiceActor: AniPerson(id: 11, name: "Atsumi Tanezaki", image: nil)),
        AniCharacter(id: 2, name: "Fern", native: "フェルン", image: nil, role: "MAIN", voiceActor: AniPerson(id: 12, name: "Kana Ichinose", image: nil)),
        AniCharacter(id: 3, name: "Stark", native: "シュタルク", image: nil, role: "MAIN", voiceActor: AniPerson(id: 13, name: "Chiaki Kobayashi", image: nil)),
        AniCharacter(id: 4, name: "Himmel", native: "ヒンメル", image: nil, role: "SUPPORTING", voiceActor: AniPerson(id: 14, name: "Nobuhiko Okamoto", image: nil))
    ]
    static let topVoiceActors = [
        AniVoiceActorStat(person: AniPerson(id: 11, name: "Atsumi Tanezaki", image: nil), native: "種﨑敦美", count: 14, minutesWatched: 4210),
        AniVoiceActorStat(person: AniPerson(id: 12, name: "Kana Ichinose", image: nil), native: "市ノ瀬加那", count: 11, minutesWatched: 3020),
        AniVoiceActorStat(person: AniPerson(id: 13, name: "Chiaki Kobayashi", image: nil), native: "小林千晃", count: 9, minutesWatched: 2480)
    ]
    static let topCharacters = [
        AniCharacterStat(person: AniPerson(id: 1, name: "Frieren", image: nil), native: "フリーレン", count: 3),
        AniCharacterStat(person: AniPerson(id: 2, name: "Fern", image: nil), native: "フェルン", count: 2)
    ]
    static func voiceActor(_ id: Int) -> AniVoiceActorDetail {
        let stat = topVoiceActors.first { $0.id == id } ?? topVoiceActors[0]
        let character = characters.first { $0.voiceActor?.id == stat.id } ?? characters[0]
        return AniVoiceActorDetail(id: stat.id, name: stat.person.name, native: stat.native, image: nil,
                                   description: ProcessInfo.processInfo.arguments.contains("--ui-anime-navigation") ? "**Agency:** Reference Studio\n\n[Profile](https://example.com/profile) | [Website](https://example.org) | [Twitter](https://x.com/reference) | [YouTube](https://youtube.com/@reference) | [Instagram](https://instagram.com/reference) | [Fern](https://anilist.co/character/2) | [Frieren](https://anilist.co/anime/154587)\n\nA voice actor from Japan. ~!A spoiler\n\nthat stays hidden.!~" : "A voice actor from Japan. ~!A spoiler that stays hidden.!~", age: 33, birthday: "27 September",
                                   homeTown: "Tokyo", yearsActive: [2006], favourites: 9000,
                                   roles: [AniRole(character: AniPerson(id: character.id, name: character.name, image: nil), animeID: 154587,
                                                   anime: "Frieren: Beyond Journey’s End", cover: nil, year: 2023, role: character.role, rating: 8.7)])
    }
    static func detail(_ id: Int) -> AniCharacterDetail {
        let character = characters.first { $0.id == id } ?? characters[0]
        var appearances = [AniAppearance(id: 154587, title: "Frieren: Beyond Journey’s End", cover: nil, year: 2023, role: character.role, voiceActor: character.voiceActor, rating: 8.6)]
        if ProcessInfo.processInfo.arguments.contains("--ui-anime-navigation") {
            appearances += [AniAppearance(id: 900001, title: "Rascal Does Not Dream of a Knapsack Kid", cover: nil, year: 2023, role: "MAIN", voiceActor: nil, format: "MOVIE"),
                            AniAppearance(id: 900002, title: "Rascal Does Not Dream of Santa Claus", cover: nil, year: 2025, role: "MAIN", voiceActor: nil, format: "TV")]
        }
        return AniCharacterDetail(id: character.id, name: character.name, native: character.native, alternative: ["The Slayer"], image: nil,
                                  description: "An elf mage who once helped defeat the Demon King. ~!A spoiler that stays hidden.!~",
                                  gender: "Female", age: "1000+", birthday: "1 January", bloodType: nil, favourites: 52000,
                                  appearances: appearances)
    }
}
#endif

/// One anime of the season (AniList), for Explore's "This season's anime".
struct SeasonalAnime: Hashable, Sendable, Identifiable {
    enum Season: String, Sendable {
        case winter = "WINTER", spring = "SPRING", summer = "SUMMER", fall = "FALL"
        var name: String { String(rawValue.prefix(1)) + rawValue.dropFirst().lowercased() }
        /// AniList's seasons by month: winter January to March, and so on.
        static func of(_ date: Date, calendar: Calendar = .current) -> (season: Season, year: Int) {
            let parts = calendar.dateComponents([.month, .year], from: date)
            let month = parts.month ?? 1, year = parts.year ?? 2026
            return (month <= 3 ? .winter : month <= 6 ? .spring : month <= 9 ? .summer : .fall, year)
        }
    }
    let id: Int
    let name: String
    let cover: String?
    let format: String?
    let year: Int?
    let score: Double?
    let episodes: Int?
    let nextEpisode: Int?
    let nextAiring: Date?
    /// "Ep 8 in 2d 4h", "Ep 8 in 35m", "Ep 8 airing now"; nil when nothing is scheduled.
    static func countdown(episode: Int?, at date: Date?, now: Date) -> String? {
        guard let episode, let date else { return nil }
        let minutes = Int(date.timeIntervalSince(now) / 60)
        if minutes <= 0 { return "Ep \(episode) airing now" }
        let days = minutes / 1440, hours = (minutes % 1440) / 60, rest = minutes % 60
        let left = days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h \(rest)m" : "\(rest)m"
        return "Ep \(episode) in " + left
    }
    var appearance: AniAppearance { AniAppearance(id: id, title: name, cover: cover, year: year, role: nil, voiceActor: nil, format: format) }
}

// MARK: Synopses

extension AniListClient {
    /// An anime's description as AniList writes it (markdown, spoilers marked), nil when it has none.
    func mediaDescription(_ id: Int) async throws -> String? {
        struct Reply: Decodable {
            struct Node: Decodable { let description: String? }
            let Media: Node
        }
        let reply: Reply = try await query("query($id: Int) { Media(id: $id, type: ANIME) { description(asHtml: false) } }", ["id": id])
        return reply.Media.description
    }
}
