import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Episode ratings placed on the right episode or not at all, the chart's count, and partial reads.
@MainActor final class SeriesRatingsReliabilityTests: XCTestCase {
    private typealias Slot = SeriesRatings.Slot
    private typealias Rated = SeriesRatings.Rated
    private func score(_ value: Double, votes: Int = 1_000) -> SeriesRatings.Score { .init(value: value, votes: votes) }
    /// Seasons of these lengths, weekly from 2020, TMDB ids from 1000.
    private func base(_ lengths: [Int]) -> [Slot] {
        var slots: [Slot] = []
        for (season, length) in lengths.enumerated() { for number in 1...length {
            slots.append(Slot(season: season + 1, number: number, id: 1_000 + slots.count, aired: Self.date(slots.count * 7)))
        } }
        return slots
    }
    private func rated(_ lengths: [Int], votes: Int = 1_000) -> [Rated] {
        var rows: [Rated] = []
        for (season, length) in lengths.enumerated() { for number in 1...length {
            rows.append(Rated(season: season + 1, number: number, score: score(Double(rows.count % 90) / 10 + 1, votes: votes)))
        } }
        return rows
    }
    private static func date(_ days: Int) -> String {
        DiaryDate.day(Date(timeIntervalSince1970: 1_577_880_000 + Double(days) * 86_400), timeZone: TimeZone(identifier: "UTC")!)
    }

    // MARK: Placing

    func testTMDBsOwnIDsWinOverNumbers() {
        let placed = SeriesRatings.place(base([3, 3]), [Rated(season: 1, number: 1, score: score(9), tmdbID: 1_004), Rated(season: 4, number: 9, score: score(7), tmdbID: 1_000)])
        XCTAssertEqual(placed, [4: score(9), 0: score(7)])
    }
    func testTheSameNumberOnAnotherDayIsLeftOut() {
        // Season 2 here is another cour: the numbers exist on both sides, the days say otherwise.
        let rows = [Rated(season: 1, number: 1, score: score(8), aired: Self.date(1)), Rated(season: 2, number: 1, score: score(6), aired: Self.date(4_000))]
        XCTAssertEqual(SeriesRatings.place(base([3, 3]), rows), [0: score(8)])
    }
    func testADifferentOrderIsPlacedByItsOnlyDay() {
        let rows = [Rated(season: 1, number: 2, score: score(8), aired: Self.date(0)), Rated(season: 1, number: 1, score: score(6), aired: Self.date(7))]
        XCTAssertEqual(SeriesRatings.place(base([3]), rows), [0: score(8), 1: score(6)])
    }
    func testTwoEpisodesOnOneDayAreNotGuessed() {
        let slots = [Slot(season: 1, number: 1, aired: Self.date(0)), Slot(season: 1, number: 2, aired: Self.date(0)), Slot(season: 1, number: 3, aired: Self.date(30))]
        let rows = [Rated(season: 5, number: 1, score: score(8), aired: Self.date(0)), Rated(season: 5, number: 3, score: score(7), aired: Self.date(30))]
        XCTAssertEqual(SeriesRatings.place(slots, rows), [2: score(7)])
    }
    func testOneLongSeasonAgainstCours() {
        let split = rated([12, 12, 12]), placed = SeriesRatings.place(base([24, 12]), split, anime: true, today: "2026-01-01")
        XCTAssertEqual(placed.count, 36)
        XCTAssertEqual(placed[12], split[12].score, "their second season's first is our thirteenth")
        XCTAssertEqual(placed[24], split[24].score)
        let merged = rated([36])
        XCTAssertEqual(SeriesRatings.place(base([24, 12]), merged, anime: true, today: "2026-01-01")[24], merged[24].score)
    }
    func testAbsoluteNumbersAcrossSeasons() {
        let rows = (1...24).map { Rated(season: $0 <= 12 ? 1 : 2, number: $0, score: score(Double($0) / 3)) }
        let placed = SeriesRatings.place(base([24]), rows, anime: true, today: "2026-01-01")
        XCTAssertEqual(placed[23], score(8)); XCTAssertEqual(placed.count, 24)
    }
    func testSeasonsPastADifferentSplitAreLeftOut() {
        // One episode short overall, so the order can't be trusted either: nothing after season 1's split.
        let placed = SeriesRatings.place(base([24, 12]), rated([12, 12, 11]), anime: false, today: "2026-01-01")
        XCTAssertTrue(placed.isEmpty, "\(placed.keys.sorted())")
    }
    func testNearlyTheSameCountIsNotLinedUpByOrder() {
        // A recap missing in the middle would shift every later score by one.
        let rows = rated([11, 12]).map { Rated(season: 1, number: ($0.season - 1) * 11 + $0.number + ($0.season == 2 ? 1 : 0), score: $0.score) }
        XCTAssertTrue(SeriesRatings.place(base([12, 12]), rows, anime: true, today: "2026-01-01").isEmpty)
    }
    func testACombinedEpisodeLeavesOnlyItsSeasonOut() {
        let rows = rated([10, 9, 10])
        let placed = SeriesRatings.place(base([10, 10, 10]), rows, today: "2026-01-01")
        XCTAssertEqual(Set(placed.keys), Set(0..<10).union(20..<30))
    }
    func testALateOrThinlyVotedSeasonStillCounts() {
        XCTAssertEqual(SeriesRatings.place(base([10]), rated([9]), today: Self.date(9 * 7 + 1)).count, 9, "the newest hasn't its votes yet")
        XCTAssertEqual(SeriesRatings.place(base([10]), rated([8], votes: 12), today: "2026-01-01").count, 8)
    }
    func testSpecialsNeverLandOnEpisodes() {
        let rows = [Rated(season: 0, number: 1, score: score(9), aired: Self.date(0)), Rated(season: 0, number: 2, score: score(9), tmdbID: 1_001)]
        XCTAssertTrue(SeriesRatings.place(base([3]), rows).isEmpty)
    }
    func testAnUnreadSeasonStopsMatchingByOrder() {
        XCTAssertTrue(SeriesRatings.place(base([24]), rated([12, 12]), anime: true, today: "2026-01-01", complete: false).isEmpty)
    }
    func testDaysCount() throws {
        XCTAssertEqual(try XCTUnwrap(SeriesRatings.day("2024-03-01T01:00:00.000Z")) - XCTUnwrap(SeriesRatings.day("2024-02-28")), 2)
        XCTAssertNil(SeriesRatings.day("")); XCTAssertNil(SeriesRatings.day(nil))
    }

    // MARK: The count

    func testTheCountSaysWhatIsRated() {
        func ratings(_ rated: Int, of total: Int?) -> String {
            SeriesRatings(episodes: (1...rated).map { .init(index: $0, season: 1, number: $0, name: nil, scores: [.tmdb: score(8)]) }, show: [:], total: total).countText
        }
        XCTAssertEqual(ratings(16, of: 16), "16 episodes")
        XCTAssertEqual(ratings(12, of: 16), "12 of 16 rated")
        XCTAssertEqual(ratings(12, of: nil), "12 rated")
    }

    // MARK: Partial reads

    private final class Source {
        var detailsFail = false, failing = Set<Int>(), traktFails = false, imdbFails = false
        var asked: [String] = []
    }
    private func feed(_ source: Source, seasons: [Int] = [1, 2]) -> SeriesRatingsFeed {
        SeriesRatingsFeed(details: {
            source.asked.append("details")
            if source.detailsFail { throw URLError(.timedOut) }
            return .init(score: .init(value: 8, votes: 100), imdbID: "tt0000001", seasons: seasons)
        }, seasons: { numbers in
            source.asked.append("seasons " + numbers.map(String.init).joined(separator: ","))
            var rows: [Int: [SeriesRatingsParts.Row]] = [:]
            for number in numbers where !source.failing.contains(number) {
                rows[number] = (1...4).map { .init(slot: .init(season: number, number: $0, id: number * 100 + $0), name: "E\($0)", score: .init(value: 7, votes: 50)) }
            }
            return rows
        }, imdbEpisodes: { _ in
            source.asked.append("imdb")
            if source.imdbFails { throw URLError(.timedOut) }
            return (1...4).map { .init(season: 1, number: $0, score: .init(value: 9, votes: 500)) }
        }, imdbShow: { _ in
            source.asked.append("imdb show")
            if source.imdbFails { throw URLError(.timedOut) }
            return .init(value: 9, votes: 5_000)
        }, trakt: {
            source.asked.append("trakt")
            if source.traktFails { throw URLError(.badServerResponse) }
            return .init(score: .init(value: 8.5, votes: 900), episodes: [.init(season: 1, number: 1, score: .init(value: 8, votes: 90), tmdbID: 101)])
        })
    }
    private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private func reader(_ clock: Clock) -> SeriesRatingsReader { SeriesRatingsReader(quick: .zero, now: { clock.now }) }

    func testAWholeReadIsKeptSixHours() async throws {
        let source = Source(), clock = Clock(), reader = reader(clock)
        let ratings = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(ratings?.countText, "8 episodes"); XCTAssertNil(reader.wait(1))
        let asked = source.asked.count
        clock.now += 21_000
        _ = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(source.asked.count, asked)
        clock.now += 1_000
        _ = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(source.asked.count, asked * 2)
    }
    func testAFailedSeasonIsShownAsPartialAndAskedAgainAlone() async throws {
        let source = Source(), clock = Clock(), reader = reader(clock)
        source.failing = [2]
        let partial = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(partial?.countText, "4 rated", "the total isn't known yet")
        XCTAssertEqual(try XCTUnwrap(reader.wait(1)), 30, accuracy: 0.01)
        _ = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(source.asked.filter { $0.hasPrefix("seasons") }, ["seasons 1,2"], "not before its time")
        source.failing = []; clock.now += 31
        let whole = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(whole?.countText, "8 episodes"); XCTAssertNil(reader.wait(1))
        XCTAssertEqual(source.asked.filter { $0.hasPrefix("seasons") }, ["seasons 1,2", "seasons 2"])
        XCTAssertEqual(source.asked.filter { $0 == "trakt" || $0 == "imdb" || $0 == "details" }.count, 3, "what came through isn't asked again")
    }
    func testAFailedSourceKeepsTheOthersAndWaitsLongerEachTime() async throws {
        let source = Source(), clock = Clock(), reader = reader(clock)
        source.traktFails = true
        let ratings = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertNil(ratings?.show[.trakt]); XCTAssertEqual(ratings?.show[.imdb]?.value, 9); XCTAssertEqual(ratings?.countText, "8 episodes")
        var waits: [TimeInterval] = []
        for _ in 0..<7 { let wait = try XCTUnwrap(reader.wait(1)); waits.append(wait); clock.now += wait; _ = await reader.load(1, imdbID: nil, feed: feed(source)) }
        XCTAssertEqual(waits, [30, 60, 120, 240, 480, 900, 900])
        source.traktFails = false; clock.now += 900
        let whole = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(whole?.show[.trakt]?.value, 8.5); XCTAssertNil(reader.wait(1))
    }
    func testAFailedRefreshKeepsTheOldRatings() async throws {
        let source = Source(), clock = Clock(), reader = reader(clock)
        _ = await reader.load(1, imdbID: nil, feed: feed(source))
        clock.now += SeriesRatingsReader.keep + 1
        source.detailsFail = true; source.traktFails = true; source.imdbFails = true; source.failing = [1, 2]
        let kept = await reader.load(1, imdbID: nil, feed: feed(source))
        XCTAssertEqual(kept?.countText, "8 episodes"); XCTAssertEqual(kept?.show.count, 3)
        XCTAssertNotNil(reader.wait(1), "still due")
    }
    func testNoRatingsIsAnAnswerNotAFailure() async {
        let source = Source(), reader = reader(Clock())
        let feed = SeriesRatingsFeed(details: { source.asked.append("details"); return .init(score: nil, imdbID: nil, seasons: [1]) },
                                     seasons: { _ in [1: []] }, imdbEpisodes: { _ in [] }, imdbShow: { _ in nil }, trakt: { .init() })
        let ratings = await reader.load(1, imdbID: nil, feed: feed)
        XCTAssertNil(ratings); XCTAssertNil(reader.wait(1))
        _ = await reader.load(1, imdbID: nil, feed: feed)
        XCTAssertEqual(source.asked, ["details"])
    }
    func testOnlyASidewaysDragPicksAnEpisode() {
        XCTAssertTrue(SeriesRatingScrub.along(CGPoint(x: 300, y: 40)))
        XCTAssertTrue(SeriesRatingScrub.along(CGPoint(x: -200, y: -150)))
        XCTAssertFalse(SeriesRatingScrub.along(CGPoint(x: 20, y: -500)), "The page scrolls")
        XCTAssertFalse(SeriesRatingScrub.along(CGPoint(x: 180, y: 260)))
        XCTAssertFalse(SeriesRatingScrub.along(.zero))
    }
    func testTheAveragesLabelNeverCoversTheLine() {
        let highEnd = [(0, 6.7), (12, 7.4), (13, 7.0), (14, 8.9), (15, 8.4)].map { (index: $0.0, value: $0.1) }
        let under = SeriesRatingLabel.place(highEnd, average: 7.9, first: 0, last: 15)
        XCTAssertTrue(under.under); XCTAssertEqual(under.y, 7.0)
        // An early low is nowhere near the label.
        XCTAssertEqual(SeriesRatingLabel.place([(0, 3), (15, 9)], average: 8, first: 0, last: 15).y, 8)
        // No room under a very low end: over it.
        let over = SeriesRatingLabel.place([(0, 9), (14, 1.2), (15, 1)], average: 3.7, first: 0, last: 15)
        XCTAssertFalse(over.under); XCTAssertEqual(over.y, 3.7)
    }
    func testTwoCardsShareOneRead() async {
        let source = Source(), reader = reader(Clock()), feed = feed(source)
        async let first = reader.load(1, imdbID: nil, feed: feed)
        async let second = reader.load(1, imdbID: nil, feed: feed)
        _ = await (first, second)
        XCTAssertEqual(source.asked.filter { $0 == "details" }.count, 1)
    }
}
