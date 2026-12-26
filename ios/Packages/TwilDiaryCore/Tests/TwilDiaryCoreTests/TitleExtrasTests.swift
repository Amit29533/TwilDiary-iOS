import Foundation
import Testing
@testable import TwilDiaryCore

@Test func titleExtrasDecodeOlderRepliesAndListCompaniesOnce() throws {
    let older = try JSONDecoder().decode(TitleExtras.self, from: Data(#"{"status":"Canceled","certification":"TV-14"}"#.utf8))
    #expect(older.studios.isEmpty && older.networks.isEmpty && older.keywords.isEmpty && older.crew.isEmpty)
    #expect(older.statusLabel == "Canceled" && older.statusIsWarning)
    let json = #"{"status":"Returning Series","certification":null,"studios":[{"id":1,"name":"CloverWorks","logoPath":"/c.png","kind":"studio","country":"JP"},{"id":1,"name":"CloverWorks","logoPath":"/c.png","kind":"studio","country":"JP"}],"networks":[{"id":1,"name":"Tokyo MX","logoPath":null,"kind":"network","country":"JP"}],"keywords":[{"id":2,"name":"anime"}],"crew":[{"id":3,"name":"Keisuke Shinohara","job":"Director","profilePath":null}]}"#
    let extras = try JSONDecoder().decode(TitleExtras.self, from: Data(json.utf8))
    // The same TMDB number as a studio and as a network are two companies; a repeated studio is one.
    #expect(extras.companies.map(\.name) == ["CloverWorks", "Tokyo MX"])
    #expect(extras.statusLabel == "Returning" && !extras.statusIsWarning)
    #expect(extras.crew.first?.job == "Director")
    let movie = TitleExtras(status: "Released", certification: "PG", studios: [], networks: [], keywords: [])
    #expect(movie.statusLabel == nil)
}

@Test func ratingTonesSplitLowMidAndHigh() {
    #expect(RatingTone(score: 3.9) == .low)
    #expect(RatingTone(score: 4.99) == .low)
    #expect(RatingTone(score: 5) == .mid)
    #expect(RatingTone(score: 6.9) == .mid)
    #expect(RatingTone(score: 7) == .high)
    #expect(RatingTone(score: 10) == .high)
}

@Test func episodeRatingSummaryIgnoresInvalidScoresAndPrefersEarlierTies() throws {
    #expect(EpisodeRatingSummary([]) == nil)
    #expect(EpisodeRatingSummary([.init(episode: 1, score: 0), .init(episode: 2, score: .nan)]) == nil)
    let summary = try #require(EpisodeRatingSummary([
        .init(episode: 3, score: 9), .init(episode: 1, score: 8), .init(episode: 2, score: 7.2),
        .init(episode: 4, score: 9), .init(episode: 5, score: 11)
    ]))
    #expect(summary.points.map(\.episode) == [1, 2, 3, 4])
    #expect(abs(summary.average - 8.3) < 0.0001)
    #expect(summary.best == .init(episode: 3, score: 9))
    #expect(summary.lowest == .init(episode: 2, score: 7.2))
    #expect(summary.range == 6...10)
    let flat = try #require(EpisodeRatingSummary([.init(episode: 1, score: 10)]))
    #expect(flat.range.upperBound - flat.range.lowerBound >= 2 && flat.range.upperBound <= 10)
}

@Test func episodeRatingScrubSnapsToRealEpisodesAndBreaksAcrossGaps() throws {
    let summary = try #require(EpisodeRatingSummary([
        .init(episode: 6, score: 8), .init(episode: 1, score: 7),
        .init(episode: 2, score: 9), .init(episode: 2, score: 5), .init(episode: 4, score: 0)
    ]))
    #expect(summary.runs.map { $0.points.map(\.episode) } == [[1, 2], [6]])
    #expect(summary.nearest(to: 0)?.episode == 1)
    #expect(summary.nearest(to: 2)?.score == 9)
    #expect(summary.nearest(to: 4)?.episode == 2)
    #expect(summary.nearest(to: 5)?.episode == 6)
    #expect(summary.nearest(to: 20)?.episode == 6)
}

@Test func episodeWindowShowsOneBeforeTheNextAndTwoAfter() {
    // 24 episodes, 12 watched: 1–11 fold, 12–15 show, 16–24 fold (the design's layout).
    let middle = EpisodeWindow(count: 24, focus: 12)
    #expect(middle.before == 0..<11 && middle.shown == 11..<15 && middle.after == 15..<24)
    let start = EpisodeWindow(count: 24, focus: 0)
    #expect(start.before.isEmpty && start.shown == 0..<4 && start.after == 4..<24)
    let done = EpisodeWindow(count: 24, focus: nil)
    #expect(done.shown == 20..<24 && done.before == 0..<20 && done.after.isEmpty)
    let short = EpisodeWindow(count: 3, focus: 2)
    #expect(short.before.isEmpty && short.shown == 0..<3 && short.after.isEmpty)
    #expect(EpisodeWindow(count: 0, focus: nil).shown.isEmpty)
}

@Test func tagEmojiPrefersTheMoreSpecificTag() {
    #expect(TagEmoji.symbol(for: "Hand-Drawn Animation") == "✏️")
    #expect(TagEmoji.symbol(for: "Romantic Comedy") == "💕")
    #expect(TagEmoji.symbol(for: "Coming-of-Age") == "🌱")
    #expect(TagEmoji.symbol(for: "anime") == "🌸")
    #expect(TagEmoji.symbol(for: "zzz unknown") == "🏷️")
    #expect(TagEmoji.symbol(for: "female protagonist") == "👩")
    #expect(TagEmoji.symbol(for: "maid") == "🧹")
}

@Test func discoveryFiltersCarryATagCompanyOrNetwork() {
    var filters = DiscoveryFilters(section: .genres)
    filters.type = "tv"; filters.keyword = 210024; filters.label = "Anime"
    let query = filters.query(section: .genres)
    #expect(query["keyword"] == "210024" && query["company"] == nil && query["network"] == nil)
    #expect(filters.error(section: .genres) == nil)
    var company = DiscoveryFilters(section: .genres)
    company.company = 10342
    #expect(company.query(section: .genres)["company"] == "10342")
    #expect(company.resettingFilters().company == 10342)
    #expect(DiscoveryFilters(section: .genres).query(section: .genres)["keyword"] == nil)
}

@Test func sortingCanIgnoreLeadingArticles() {
    #expect(LibraryQuery.sortName("The Bear") == "Bear")
    #expect(LibraryQuery.sortName("A Silent Voice") == "Silent Voice")
    #expect(LibraryQuery.sortName("An Education") == "Education")
    #expect(LibraryQuery.sortName("Anne with an E") == "Anne with an E")
    #expect(LibraryQuery.sortName("The") == "The")
    #expect(LibraryQuery.sortName("Theodosia") == "Theodosia")
}

@Test func recommendationMatchRewardsSharedGenresAndRating() {
    let same = RecommendationMatch.percent(seedGenres: ["Animation", "Comedy"], genres: ["Animation", "Comedy"], rating: 8)
    let half = RecommendationMatch.percent(seedGenres: ["Animation", "Comedy"], genres: ["Animation", "Drama"], rating: 8)
    let none = RecommendationMatch.percent(seedGenres: ["Animation"], genres: ["Western"], rating: 8)
    #expect(same == 97 && same > half && half > none)
    #expect(none >= 50 && same <= 100)
    #expect((76...77).contains(RecommendationMatch.percent(seedGenres: [], genres: nil, rating: nil)))
}

@Test func searchLabFiltersBecomeServerQueries() throws {
    var lab = DiscoveryFilters(section: .genres)
    lab.type = "movie"; lab.keywords = [1, 2]; lab.matchAllKeywords = true; lab.genres = ["Drama", "Comedy"]
    lab.certification = "PG-13"; lab.yearFrom = 2015; lab.yearTo = 2026; lab.showStatus = "ended"; lab.language = "ja"
    let query = lab.query(section: .genres)
    #expect(query["keywords"] == "1,2" && query["keywordMode"] == "all" && query["genres"] == "Drama,Comedy")
    #expect(query["certification"] == "PG-13" && query["status"] == nil, "Status is for shows; age rating for movies")
    #expect(query["yearFrom"] == "2015" && query["yearTo"] == "2026" && query["language"] == "ja")
    let older = try JSONDecoder().decode(DiscoveryFilters.self, from: Data(#"{"type":"tv","genre":"","year":"","sort":"popular","minimum":"0"}"#.utf8))
    #expect(older.keywords == nil && older.query(section: .genres)["keywords"] == nil)
}

@Test func recentlyWatchedGroupsBackToBackEpisodesOfOneSeason() throws {
    func title(_ id: String, _ category: String) -> [String: Any] { ["id": id, "name": id, "category": category, "overview": "", "genres": [String](), "status": "watching", "favorite": false, "notes": ""] }
    func episode(_ id: String, _ titleId: String, _ season: Int, _ number: Int) -> [String: Any] { ["id": id, "titleId": titleId, "season": season, "number": number, "name": "", "overview": ""] }
    func play(_ id: String, _ titleId: String, _ episode: String?, _ at: String) -> [String: Any] {
        var value: [String: Any] = ["id": id, "operationId": id, "titleId": titleId, "watchedAt": at, "recordedAt": at, "origin": "manual", "version": 1]
        if let episode { value["episodeId"] = episode }
        return value
    }
    let value: [String: Any] = [
        "titles": [title("girls", "anime"), title("film", "movie"), title("drug", "anime")],
        "episodes": [episode("g2", "girls", 1, 2), episode("g3", "girls", 1, 3), episode("g4", "girls", 1, 4), episode("g5", "girls", 1, 5), episode("d53", "drug", 1, 53)],
        "events": [play("1", "girls", "g5", "2026-11-06T20:00:00.000Z"), play("2", "girls", "g4", "2026-11-06T19:30:00.000Z"),
                   play("3", "girls", "g3", "2026-11-06T19:00:00.000Z"), play("4", "girls", "g2", "2026-11-06T18:30:00.000Z"),
                   play("5", "film", nil, "2026-11-04T20:00:00.000Z"), play("6", "drug", "d53", "2026-11-02T20:00:00.000Z")],
        "locations": [[String: Any]]()]
    let workspace = try JSONDecoder().decode(Workspace.self, from: JSONSerialization.data(withJSONObject: value))
    let entries = HistoryQuery().entries(in: workspace, timeZone: try #require(TimeZone(identifier: "UTC")), limit: 40)
    let groups = RecentWatchGroup.make(entries, limit: 3)
    #expect(groups.map(\.title.id) == ["girls", "film", "drug"])
    #expect(groups[0].episodeText == "S1 · E2–E5" && groups[0].count == 4)
    #expect(groups[1].episodeText == "Movie" && groups[2].episodeText == "S1 · E53")
    #expect(RecentWatchGroup.make(entries, limit: 1).count == 1)
    // The day in words for a week, then the date.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC")); calendar.locale = Locale(identifier: "en_GB")
    let film = groups[1], week7 = calendar
    func day(_ now: String) throws -> String {
        let at = try #require(ISO8601DateFormatter().date(from: now))
        return film.day(now: at, calendar: week7) ?? ""
    }
    #expect(try day("2026-11-04T23:00:00Z") == "Today"); #expect(try day("2026-11-05T01:00:00Z") == "Yesterday")
    let week = try day("2026-11-10T09:00:00Z"), later = try day("2026-11-11T09:00:00Z"), year = try day("2027-01-02T09:00:00Z")
    #expect(week.hasPrefix("Wed") && !week.contains("4")); #expect(later.contains("4") && later.contains("Nov") && !later.contains("2026")); #expect(year.contains("2026"))
}

@Test func aRunOfEpisodesWithGapsNamesThemOrCountsThem() throws {
    func group(_ numbers: [Int]) throws -> String {
        let title: [String: Any] = ["id": "t", "name": "t", "category": "anime", "overview": "", "genres": [String](), "status": "watching", "favorite": false, "notes": ""]
        let value: [String: Any] = ["titles": [title], "episodes": Set(numbers).map { ["id": "e\($0)", "titleId": "t", "season": 2, "number": $0, "name": "", "overview": ""] as [String: Any] },
                                    "events": numbers.enumerated().map { ["id": "p\($0.offset)", "operationId": "p\($0.offset)", "titleId": "t", "episodeId": "e\($0.element)", "watchedAt": "2026-11-06T\(10 + $0.offset):00:00.000Z",
                                                                          "recordedAt": "2026-11-06T\(10 + $0.offset):00:00.000Z", "origin": "manual", "version": 1] as [String: Any] }, "locations": [[String: Any]]()]
        let workspace = try JSONDecoder().decode(Workspace.self, from: JSONSerialization.data(withJSONObject: value))
        let utc = try #require(TimeZone(identifier: "UTC")), entries = HistoryQuery().entries(in: workspace, timeZone: utc, limit: 40)
        return try #require(RecentWatchGroup.make(entries, limit: 1).first).episodeText
    }
    #expect(try group([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]) == "S2 · E1–E12"); #expect(try group([4]) == "S2 · E4"); #expect(try group([4, 4]) == "S2 · E4", "Seen twice")
    #expect(try group([1, 3]) == "S2 · E1, E3"); #expect(try group([1, 2, 5, 9]) == "S2 · 4 episodes")
}

@Test func tagRowsGrowWithTheTagCountAndStayBalanced() {
    func tags(_ names: [String]) -> [TitleKeyword] { names.enumerated().map { TitleKeyword(id: $0.offset + 1, name: $0.element) } }
    #expect(TagRows.split([]).isEmpty)
    #expect(TagRows.split(tags(["a", "b", "c", "d", "e", "f"])).count == 1)
    #expect(TagRows.split(tags(["a", "b", "c", "d", "e", "f", "g"])).count == 2)
    let twelve = tags(["detective", "female protagonist", "work", "maid", "politics", "historical", "mystery", "palace", "medicine", "court", "poison", "apothecary"])
    let rows = TagRows.split(twelve)
    #expect(rows.count == 2)
    #expect(rows.flatMap { $0 }.count == 12)
    let widths = rows.map { $0.reduce(0) { $0 + $1.name.count + 6 } }
    #expect((widths.max() ?? 0) - (widths.min() ?? 0) <= 24)
}

/// Bleach: TMDB's season 2 is Thousand-Year Blood War (2022), Trakt's is the 2004 show's second
/// season, so their "episode 5" are different episodes; days within two of each other agree.
@Test func episodeRatingsFromASourceNumberingTheSeasonDifferentlyAreLeftOut() {
    let tmdb = [1: "2022-10-11", 2: "2022-10-18", 3: "2022-10-25", 4: "2022-11-01"]
    let other = [1: "2005-01-11", 2: "2005-01-18", 3: "2005-01-25"].map { EpisodeRatingPoint(episode: $0.key, score: 8, airedOn: $0.value + "T15:00:00.000Z") }
    #expect(EpisodeRatingAgreement.datesAgree(other, tmdb: tmdb) == false)
    let same = [1: "2022-10-10", 2: "2022-10-18", 3: "2022-10-26"].map { EpisodeRatingPoint(episode: $0.key, score: 8, airedOn: $0.value + "T15:00:00.000Z") }
    #expect(EpisodeRatingAgreement.datesAgree(same, tmdb: tmdb) == true, "a day either side (time zones) still agrees")
    #expect(EpisodeRatingAgreement.datesAgree([EpisodeRatingPoint(episode: 1, score: 8)], tmdb: tmdb) == nil, "nothing to compare")

    // By numbers (IMDb): nothing past TMDB's last episode; anime reach near the last one aired.
    let twenty = (1...20).map { EpisodeRatingPoint(episode: $0, score: 8) }
    let forty = Dictionary(uniqueKeysWithValues: (1...40).map { ($0, "2022-10-01") })
    #expect(EpisodeRatingAgreement.numbersFit(twenty, tmdb: tmdb, anime: false, today: "2026-11-19") == false, "20 episodes in a 4-episode season")
    #expect(EpisodeRatingAgreement.numbersFit(twenty, tmdb: forty, anime: true, today: "2026-11-19") == false, "stops 20 short of what aired")
    #expect(EpisodeRatingAgreement.numbersFit(twenty, tmdb: forty, anime: false, today: "2026-11-19") == true)
    #expect(EpisodeRatingAgreement.numbersFit(twenty, tmdb: [:], anime: true, today: "2026-11-19") == true, "TMDB's season not read yet")
}

/// "NR" is no age rating; a rating from another country than the US says which.
@Test func ageRatingsSkipNotRatedAndNameTheirCountry() {
    #expect(!TitleExtras.isAgeRating("NR") && !TitleExtras.isAgeRating(" unrated ") && !TitleExtras.isAgeRating(""))
    #expect(TitleExtras.isAgeRating("TV-MA") && TitleExtras.isAgeRating("15"))
    let english = Locale(identifier: "en_US")
    let korean = TitleExtras(status: nil, certification: "15", studios: [], networks: [], keywords: [], certificationCountry: "KR")
    #expect(korean.ratingLabel(locale: english) == "15 · South Korea")
    let american = TitleExtras(status: nil, certification: "TV-14", studios: [], networks: [], keywords: [], certificationCountry: "US")
    #expect(american.ratingLabel(locale: english) == "TV-14")
    let older = TitleExtras(status: nil, certification: "PG", studios: [], networks: [], keywords: [])
    #expect(older.ratingLabel(locale: english) == "PG", "a copy saved before the country was kept")
}
