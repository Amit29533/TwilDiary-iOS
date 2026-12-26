import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// The rows a folder of your own videos gets, from its names, subfolders, dates and lengths.
final class FolderRowsTests: XCTestCase {
    private func video(_ id: String, _ name: String, folder: String = "Verticals", seconds: Int = 60, day: String = "2026-01-01", played: Bool = false, percent: Double = 0, kind: String = "Video") throws -> JellyfinClient.Item {
        let data: [String: Any] = ["Id": id, "Name": name, "Type": kind, "Path": "/media/\(folder)/\(name).mp4", "RunTimeTicks": seconds * 10_000_000, "PremiereDate": day + "T10:00:00Z",
                                   "UserData": ["Played": played, "PlayedPercentage": percent, "LastPlayedDate": "2026-05-0\(played ? 1 : 2)T10:00:00Z"]]
        return try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: data))
    }
    private func clips(kind: String = "Video") throws -> [JellyfinClient.Item] {
        [try video("r1", "Morning by the river", seconds: 200, kind: kind), try video("r2", "River boats", seconds: 96, day: "2026-01-02", kind: kind), try video("r3", "River walk home", seconds: 242, day: "2026-01-02", percent: 30, kind: kind),
         try video("t1", "Tokyo at night", folder: "Japan", seconds: 48, day: "2026-03-01", kind: kind), try video("t2", "Tokyo tower", folder: "Japan", seconds: 72, day: "2026-03-02", kind: kind), try video("t3", "Tokyo rooftops", folder: "Japan", seconds: 125, day: "2026-03-02", kind: kind),
         try video("y", "Yesterday rain", seconds: 31, day: "2026-06-01", kind: kind), try video("b", "Beach day", seconds: 164, day: "2026-06-02", kind: kind),
         try video("s", "Sunset two", seconds: 58, day: "2026-06-02", played: true, kind: kind), try video("d", "Dance practice", seconds: 231, day: "2026-07-01", played: true, kind: kind), try video("c", "Cooking noodles", seconds: 400, day: "2026-08-01", played: true, kind: kind)]
    }

    func testRowsAreNamedAfterWordsInYourOwnTitles() throws {
        let index = JellyLibraryIndex.build([("mine", try clips())]), rows = JellyRecommender.folder("mine", name: "Verticals", in: index, day: "2026-12-24")
        XCTAssertEqual(rows.first?.title, "Keep watching"); XCTAssertEqual(rows.first?.items.map(\.Id), ["r3"])
        let named = rows.filter { $0.id.hasPrefix("folder-word-") }
        XCTAssertEqual(named.count, 3, "\(rows.map(\.title))")
        XCTAssertTrue(named[0].title.hasPrefix("Top picks from ")); XCTAssertTrue(named[1].title.hasPrefix("Must watch from ")); XCTAssertTrue(named[2].title.hasPrefix("Random suggestions from "))
        // The two words three videos share come before those on one.
        XCTAssertEqual(Set(named.prefix(2).map { $0.title.split(separator: " ").last ?? "" }), ["River", "Tokyo"])
        for row in named {
            let word = String(row.title.split(separator: " ").last ?? "").lowercased(), has = row.items.map { ($0.Name ?? "").lowercased().contains(word) }
            XCTAssertTrue(has.first == true, row.title); XCTAssertGreaterThanOrEqual(row.items.count, 3)
            // Those with the word first, then what fills it up.
            XCTAssertEqual(has, has.sorted { $0 && !$1 }, row.title)
        }
        XCTAssertTrue(rows.contains { $0.title == "Quick ones" && $0.items.first?.Id == "y" }); XCTAssertTrue(rows.contains { $0.title == "Watch again" })
    }
    func testNoVideoIsInMoreThanTwoRowsAndTheWordsChangeByTheDay() throws {
        let index = JellyLibraryIndex.build([("mine", try clips())])
        var names = Set<String>()
        for day in 1...12 {
            let rows = JellyRecommender.folder("mine", in: index, day: "2026-12-\(day)")
            let times = Dictionary(grouping: rows.flatMap { $0.items.map(\.Id) }, by: { $0 }).mapValues(\.count)
            XCTAssertLessThanOrEqual(times.values.max() ?? 0, 2)
            XCTAssertEqual(rows.map(\.title), JellyRecommender.folder("mine", in: index, day: "2026-12-\(day)").map(\.title), "The same all day")
            names.formUnion(rows.map(\.title))
        }
        XCTAssertGreaterThan(names.count, 7, "\(names)")
    }
    /// "All Shows": from the whole library, others each day, and not what Top picks has already.
    func testTheAllRowIsAnotherMixEachDay() throws {
        let many = try (1...165).map { try video("s\($0)", "Show \($0)", kind: "Series") }, index = JellyLibraryIndex.build([("shows", many), ("mine", try clips())])
        let first = JellyRecommender.mix("shows", in: index, day: "2026-12-25").map(\.Id)
        XCTAssertEqual(first, JellyRecommender.mix("shows", in: index, day: "2026-12-25").map(\.Id), "The same all day"); XCTAssertEqual(Set(first).count, 80)
        XCTAssertTrue(first.allSatisfy { $0.hasPrefix("s") }, "Only this library's")
        let days = (1...10).map { day in Set(JellyRecommender.mix("shows", in: index, day: "2026-12-\(day)").prefix(20).map(\.Id)) }
        XCTAssertGreaterThan(days.reduce(Set()) { $0.union($1) }.count, 90, "Ten days show most of it")
        let mix = JellyRecommender.mix("shows", in: index, day: "2026-12-25"), top = Set(first.prefix(12))
        let row = JellyRecommender.spread(mix, without: top)
        XCTAssertEqual(row.count, 20); XCTAssertTrue(row.allSatisfy { !top.contains($0.Id) })
        // A small library: all of it, Top picks' last.
        let small = JellyRecommender.mix("mine", in: index), most = Set(small.prefix(8).map(\.Id)), all = JellyRecommender.spread(small, without: most)
        XCTAssertEqual(all.count, small.count); XCTAssertFalse(most.contains(all.first?.Id ?? ""))
        XCTAssertTrue(JellyRecommender.mix("gone", in: index).isEmpty)
        // The same film twice (two versions) comes once.
        let twice = try ["a", "b"].map { id in
            try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": id, "Name": "Heat", "Type": "Movie", "ProviderIds": ["Tmdb": "949"]]))
        }
        XCTAssertEqual(JellyRecommender.mix("films", in: JellyLibraryIndex.build([("films", twice)])).count, 1)
    }
    func testOnlyThisFoldersVideosAndNotItsOwnName() throws {
        let other = try (1...6).map { try video("o\($0)", "River other \($0)", folder: "Else") }
        let index = JellyLibraryIndex.build([("mine", try clips()), ("else", other)])
        let rows = JellyRecommender.folder("mine", name: "Tokyo", in: index)
        XCTAssertFalse(rows.flatMap { $0.items.map(\.Id) }.contains { $0.hasPrefix("o") }); XCTAssertFalse(rows.contains { $0.title.hasSuffix(" Tokyo") })
        XCTAssertTrue(JellyRecommender.folder("else", in: JellyLibraryIndex.build([("else", Array(other.prefix(2)))])).isEmpty, "Two videos make no rows")
    }
    /// Set up as a film library, but Jellyfin knows none of them.
    func testYourOwnVideosInAFilmLibraryAreYourOwn() throws {
        let known = try (1...4).map { n in
            try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": "f\(n)", "Name": "Film \(n)", "Type": "Movie", "ProviderIds": ["Tmdb": "\(n)"]]))
        }
        let index = JellyLibraryIndex.build([("mine", try clips(kind: "Movie")), ("films", known)])
        XCTAssertTrue(JellyRecommender.isOwn("mine", in: index)); XCTAssertFalse(JellyRecommender.isOwn("films", in: index)); XCTAssertFalse(JellyRecommender.isOwn("gone", in: index))
        XCTAssertGreaterThanOrEqual(JellyRecommender.folder("mine", in: index).count, 4)
    }
}

final class StatsPaceTests: XCTestCase {
    /// How long the plans take, at the pace of the last 90 days.
    func testTheWaitIsSaidInTheUnitThatFits() {
        XCTAssertNil(StatsPace.wait(planned: 0, recent: 900)); XCTAssertNil(StatsPace.wait(planned: 600, recent: 0), "Nothing watched lately says nothing of the wait")
        // 90 hours in 90 days: an hour a day.
        XCTAssertEqual(StatsPace.wait(planned: 60, recent: 5_400), "about 1 day"); XCTAssertEqual(StatsPace.wait(planned: 600, recent: 5_400), "about 10 days")
        XCTAssertEqual(StatsPace.wait(planned: 60 * 28, recent: 5_400), "about 4 weeks"); XCTAssertEqual(StatsPace.wait(planned: 60 * 182, recent: 5_400), "about 6 months")
        XCTAssertEqual(StatsPace.wait(planned: 60 * 730, recent: 5_400), "about 2 years")
    }
}

final class EpisodeShownTests: XCTestCase {
    private func shown(_ name: String, hidden: Bool = false, state: EpisodeRowState = .notWatched) -> EpisodeShown {
        EpisodeShown(number: 3, name: name, artwork: nil, hidden: hidden, state: state, airedOn: "2025-01-31", runtime: 53, score: 7.7, summary: "")
    }
    func testAHiddenEpisodeSaysOnlyItsNumber() {
        XCTAssertEqual(shown("Who Is Alive?").heading, "3. Who Is Alive?"); XCTAssertEqual(shown("Who Is Alive?", hidden: true).heading, "Episode 3")
        XCTAssertEqual(shown("").heading, "Episode 3"); XCTAssertEqual(shown("Episode 3").heading, "Episode 3", "not “3. Episode 3”")
    }
    /// The episode's own page says the whole day it aired, not only the year.
    @MainActor func testItsPageSaysTheDayItAired() throws {
        let now = try XCTUnwrap(DiaryDate.parse("2026-12-24T12:00:00Z")), aired = try XCTUnwrap(DiaryDate.parse("2025-01-31T12:00:00Z")).formatted(.dateTime.day().month(.abbreviated).year())
        XCTAssertEqual(EpisodeInfoSheet.airDay("2025-01-31", now: now), aired); XCTAssertEqual(EpisodeInfoSheet.airDay("2027-01-14", now: now)?.hasPrefix("Airs "), true)
        XCTAssertNil(EpisodeInfoSheet.airDay(nil, now: now)); XCTAssertNil(EpisodeInfoSheet.airDay("soon", now: now))
    }
    @MainActor func testItsPageSaysWhichOfHowMany() {
        XCTAssertEqual(EpisodeInfoSheet.place(season: 2, number: 3, count: 10), "S2 E3 of 10")
        XCTAssertEqual(EpisodeInfoSheet.place(season: 2, number: 25, count: 12), "S2 E25", "an anime's numbers can go on from the season before")
    }
    func testItsLineSaysWhenHowLongAndHowGood() throws {
        let now = try XCTUnwrap(DiaryDate.parse("2026-12-24T12:00:00Z")), aired = try XCTUnwrap(DiaryDate.parse("2025-01-31T12:00:00Z")).formatted(.dateTime.day().month(.abbreviated).year())
        XCTAssertEqual(EpisodeShown.facts(state: .notWatched, airedOn: "2025-01-31", runtime: 53, now: now), aired + " · 53 min")
        XCTAssertEqual(EpisodeShown.facts(state: .next, airedOn: "2025-01-31", runtime: 100, now: now), aired + " · 1h 40m")
        XCTAssertTrue(EpisodeShown.facts(state: .notAired, airedOn: "2027-01-14", runtime: nil, now: now).hasPrefix("Airs ")); XCTAssertEqual(EpisodeShown.facts(state: .notAired, airedOn: nil, runtime: nil, now: now), "Not aired yet")
        let day = try XCTUnwrap(DiaryDate.parse("2026-10-23T12:00:00Z"))
        XCTAssertEqual(EpisodeShown.facts(state: .watched(day), airedOn: "2025-01-31", runtime: 48, now: now), EpisodeRowState.watched(day).shortText + " · 48 min"); XCTAssertEqual(EpisodeShown.facts(state: .watched(nil), airedOn: nil, runtime: nil, now: now), "Watched")
        // The score is its own piece, to have its own colour; none at all when nobody has rated it.
        XCTAssertEqual(shown("Who Is Alive?").stars, "★ 7.7")
        for score in [nil, 0.0] { XCTAssertNil(EpisodeShown(number: 3, name: "", artwork: nil, hidden: false, state: .next, airedOn: nil, runtime: nil, score: score, summary: "").stars) }
    }
}
