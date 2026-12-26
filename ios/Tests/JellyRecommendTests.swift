import AetherEngine
import CoreVideo
import Metal
import SwiftUI
import TwilDiaryCore
import XCTest
@testable import TwilDiary

/// JellySpace's picks on made-up diaries and libraries.
@MainActor final class JellyRecommendTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func item(_ id: String, _ name: String? = nil, kind: String = "Movie", tmdb: Int? = nil, genres: [String] = [], rating: Double? = 7, minutes: Int = 100,
                      tags: [String] = [], extra: [String: Any] = [:]) throws -> JellyfinClient.Item {
        var fields: [String: Any] = ["Id": id, "Type": kind, "Name": name ?? "Title " + id, "Genres": genres, "Tags": tags, "RunTimeTicks": minutes * 600_000_000,
                                     "BackdropImageTags": ["b"], "ProviderIds": tmdb.map { ["Tmdb": String($0)] } ?? [:]]
        if let rating { fields["CommunityRating"] = rating }
        fields.merge(extra) { $1 }
        return try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    private func title(_ tmdb: Int, series: Bool = false, status: String = "completed", score: Double? = nil) -> MediaTitle {
        MediaTitle.imported(id: (series ? "tv:" : "movie:") + String(tmdb), name: "Title \(tmdb)", series: series, year: 2020, tmdbId: tmdb, status: status, score: score, createdAt: "")
    }
    private func watch(_ tmdb: Int, daysAgo: Double, series: Bool = false) -> WatchEvent {
        let at = now.addingTimeInterval(-daysAgo * 86_400).ISO8601Format()
        return WatchEvent(id: "w" + String(tmdb), operationId: "o" + String(tmdb), titleId: (series ? "tv:" : "movie:") + String(tmdb), episodeId: nil, watchedAt: at, recordedAt: at)
    }
    /// Eight horror and eight romance films: 1–8 and 11–18.
    private func library() throws -> JellyLibraryIndex {
        let horror = try (1...8).map { (n: Int) in try item("h\(n)", tmdb: n, genres: ["Horror", "Thriller"]) }
        let romance = try (11...18).map { (n: Int) in try item("r\(n)", tmdb: n, genres: ["Romance", "Comedy"]) }
        return JellyLibraryIndex.build([("films", horror + romance)])
    }
    private func picks(_ index: JellyLibraryIndex, _ diary: Workspace, day: String = "2026-12-23", less: Set<String> = []) -> JellyPicks {
        let taste = JellyTaste.build(diary, now: now)
        return JellyPicker.picks(in: index, scored: JellyPicker.score(in: index, taste: taste, lessLike: less, day: day, now: now), taste: taste, day: day, now: now)
    }

    // MARK: What the diary says

    func testRatingsPullAndPush() {
        XCTAssertGreaterThan(JellyTaste.weight(score: 10), JellyTaste.weight(score: 8))
        XCTAssertGreaterThan(JellyTaste.weight(score: 8), JellyTaste.weight(score: 7))
        XCTAssertLessThan(JellyTaste.weight(score: 5.5), 0)
        XCTAssertLessThan(JellyTaste.weight(score: 1), JellyTaste.weight(score: 4))
    }
    func testAnOldWatchCountsLessButNeverNothing() {
        XCTAssertEqual(JellyTaste.recency(now, now: now), 1, accuracy: 0.001)
        XCTAssertGreaterThan(JellyTaste.recency(now.addingTimeInterval(-30 * 86_400), now: now), JellyTaste.recency(now.addingTimeInterval(-300 * 86_400), now: now))
        XCTAssertGreaterThanOrEqual(JellyTaste.recency(.distantPast, now: now), 0.4)
    }
    func testPlannedDroppedAndLoved() throws {
        let diary = Workspace(titles: [title(1, score: 9), title(2, status: "planned"), title(3, status: "dropped", score: 9)], episodes: [], events: [watch(1, daysAgo: 1)], locations: [])
        let taste = JellyTaste.build(diary, now: now)
        XCTAssertGreaterThan(try XCTUnwrap(taste.signals["movie:1"]).weight, 0.7)
        XCTAssertEqual(taste.signals["movie:1"]?.seen, true)
        XCTAssertEqual(taste.signals["movie:2"]?.planned, true); XCTAssertEqual(taste.signals["movie:2"]?.seen, false)
        XCTAssertLessThan(try XCTUnwrap(taste.signals["movie:3"]).weight, 0, "Dropped, whatever it was rated")
    }

    // MARK: The rows

    func testTopPicksFollowWhatYouRateHighly() throws {
        let row = try XCTUnwrap(picks(library(), Workspace(titles: [title(1, score: 9), title(2, score: 9), title(11, score: 3)], episodes: [], events: [watch(1, daysAgo: 2), watch(2, daysAgo: 5)], locations: [])))
        let because = try XCTUnwrap(row.because)
        XCTAssertTrue(because.title.hasPrefix("Because you rated Title h"), because.title)
        XCTAssertTrue(because.items.allSatisfy { $0.Genres?.contains("Horror") == true })
        let shown = (row.top?.items ?? []) + because.items
        XCTAssertFalse(shown.contains { ["h1", "h2", "r11"].contains($0.Id) }, "What you've seen isn't picked again")
        // With only horror liked, horror comes before romance in what's left.
        let scored = JellyPicker.score(in: try library(), taste: JellyTaste.build(Workspace(titles: [title(1, score: 10), title(2, score: 9), title(11, score: 2)], episodes: [], events: [], locations: []), now: now), day: "2026-12-23", now: now)
        XCTAssertEqual(Set(scored.filter { !["h1", "h2"].contains($0.entry.item.Id) }.prefix(6).map { $0.entry.item.Id.first }), ["h"])
    }
    func testPlannedAndNoTitleTwice() throws {
        let row = try picks(library(), Workspace(titles: [title(1, score: 9), title(3, status: "planned"), title(12, status: "planned")], episodes: [], events: [watch(1, daysAgo: 1)], locations: []))
        XCTAssertEqual(Set(try XCTUnwrap(row.planned).items.map(\.Id)), ["h3", "r12"])
        let first = (row.planned?.items ?? []) + (row.because?.items ?? []) + (row.top?.items ?? [])
        XCTAssertEqual(Set(first.map(\.Id)).count, first.count, "Planned, Because and Top picks never share a title")
    }
    func testAlmostFinishedAndWatchAgain() throws {
        let shows = [try item("s1", kind: "Series", tmdb: 31, genres: ["Drama"], extra: ["RecursiveItemCount": 10, "UserData": ["UnplayedItemCount": 2, "Played": false]]),
                     try item("s2", kind: "Series", tmdb: 32, genres: ["Drama"], extra: ["RecursiveItemCount": 10, "UserData": ["UnplayedItemCount": 9, "Played": false]]),
                     try item("s3", kind: "Series", tmdb: 33, genres: ["Drama"], extra: ["RecursiveItemCount": 3, "UserData": ["UnplayedItemCount": 3, "Played": false]]),
                     try item("old", tmdb: 41, genres: ["Drama"]), try item("lately", tmdb: 42, genres: ["Drama"])]
        let row = picks(JellyLibraryIndex.build([("shows", shows)]),
                        Workspace(titles: [title(41, score: 9), title(42, score: 9)], episodes: [], events: [watch(41, daysAgo: 500), watch(42, daysAgo: 20)], locations: []))
        XCTAssertEqual(row.almost?.items.map(\.Id), ["s1"], "One with four or fewer to go; one not begun isn't")
        XCTAssertEqual(row.almost?.badges["s1"], "2 left")
        XCTAssertEqual(row.again?.items.map(\.Id), ["old"]); XCTAssertEqual(row.again?.ratings["old"], 9)
    }
    func testUnderTwoHoursIsUnderTwoHours() throws {
        let films = try (1...10).map { (n: Int) in try item("f\(n)", tmdb: n, genres: ["Drama"], minutes: n <= 5 ? 95 : 150) }
        let row = picks(JellyLibraryIndex.build([("films", films)]), Workspace())
        // All ten fit in Top picks, so the row is only made of what it doesn't show first.
        XCTAssertTrue((row.short?.items ?? []).allSatisfy { ($0.RunTimeTicks ?? 0) < 72_000_000_000 })
    }
    func testLessLikeThisIsNeverPicked() throws {
        let row = try picks(library(), Workspace(titles: [title(1, score: 9)], episodes: [], events: [watch(1, daysAgo: 1)], locations: []), less: ["h4"])
        XCTAssertFalse(((row.top?.items ?? []) + (row.because?.items ?? [])).contains { $0.Id == "h4" })
    }
    func testTheSamePicksAllDayAndOthersTomorrow() throws {
        let diary = Workspace(titles: [title(1, score: 9)], episodes: [], events: [watch(1, daysAgo: 1)], locations: []), index = try library()
        XCTAssertEqual(picks(index, diary), picks(index, diary))
        let days = (1...6).map { picks(index, diary, day: "2026-12-\($0)").top?.items.map(\.Id) ?? [] }
        XCTAssertGreaterThan(Set(days).count, 1, "The order moves a little with the day")
    }
    func testAnEmptyDiaryStillPicks() throws {
        XCTAssertFalse(try XCTUnwrap(picks(library(), Workspace()).top).items.isEmpty)
    }
    func testPicksForThousandsAreQuick() throws {
        let genres = ["Horror", "Romance", "Drama", "Comedy", "Action", "Fantasy"]
        let films = try (1...4_000).map { (n: Int) in try item("f\(n)", tmdb: n, genres: [genres[n % 6], genres[n % 5]], tags: ["t\(n % 40)"]) }
        let index = JellyLibraryIndex.build([("films", films)])
        let diary = Workspace(titles: (1...1_500).map { title($0, score: Double(4 + $0 % 7)) }, episodes: [], events: (1...1_500).map { watch($0, daysAgo: Double($0 % 700)) }, locations: [])
        let clock = ContinuousClock(), took = clock.measure { _ = picks(index, diary) }
        XCTAssertLessThan(took, .seconds(6), "On a debug build, away from the main thread")
    }

    // MARK: The three bugs

    /// Categories left out genres past the first few and any with no picture.
    func testEveryGenreHasATile() throws {
        let all = ["Action", "Comedy", "Crime", "Documentary", "Drama", "Family", "Fantasy", "History", "Horror", "Music", "Mystery", "Romance", "War", "Western"]
        let films = try all.enumerated().map { try item("g\($0.offset)", tmdb: $0.offset + 1, genres: [$0.element], extra: $0.offset % 2 == 0 ? [:] : ["BackdropImageTags": []]) }
        let tiles = picks(JellyLibraryIndex.build([("films", films)]), Workspace()).genres
        XCTAssertEqual(Set(tiles.map(\.name)), Set(all))
        XCTAssertEqual(tiles.compactMap(\.cover?.Id).count, Set(tiles.compactMap(\.cover?.Id)).count, "No picture twice")
    }
    /// The words near a title's changed from one launch to the next (Swift's hash order).
    func testRelatedWordsAreSteady() {
        let words = ["rain", "storm", "sea", "night", "winter", "road", "letter", "garden", "train", "city"]
        XCTAssertEqual(JellyRecommender.relatedWords(words), JellyRecommender.relatedWords(words))
    }
    /// The day's picks changed at midnight in London, not yours.
    func testTheDayIsYours() throws {
        var delhi = Calendar(identifier: .gregorian); delhi.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        var london = delhi; london.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        // 23 December 20:00 UTC is already the 24th in Delhi.
        let evening = Date(timeIntervalSince1970: 1_798_056_000)
        XCTAssertEqual(JellyRecommender.day(evening, calendar: london), "2026-12-23")
        XCTAssertEqual(JellyRecommender.day(evening, calendar: delhi), "2026-12-24")
    }
}

/// The small rules behind JellySpace's pages and player.
@MainActor final class JellySpaceRulesTests: XCTestCase {
    private func item(_ fields: [String: Any]) throws -> JellyfinClient.Item {
        try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": "x", "Type": "Movie"].merging(fields) { $1 }))
    }
    private func track(_ id: Int, _ language: String?, name: String = "", forced: Bool = false, channels: Int = 0) -> TrackInfo {
        TrackInfo(id: id, name: name, codec: "aac", language: language, channels: channels, isDefault: false, isForced: forced, isHearingImpaired: false,
                  isCommentary: false, isVisualImpaired: false, isExternal: false)
    }

    // MARK: Library and search

    func testLetters() throws {
        XCTAssertEqual(JellyLetterStrip.letter(at: 0, height: 270), "A"); XCTAssertEqual(JellyLetterStrip.letter(at: 269, height: 270), "#")
        XCTAssertEqual(JellyLetterStrip.letter(at: -40, height: 270), "A"); XCTAssertEqual(JellyLetterStrip.letter(at: 900, height: 270), "#")
        XCTAssertNil(JellyLetterStrip.letter(at: 10, height: 0))
        let films = try ["1917", "amber", "élan", "zulu"].map { try item(["Id": $0, "Name": $0, "SortName": $0]) }
        XCTAssertEqual(JellyLetterStrip.first(at: "A", in: films), 1); XCTAssertEqual(JellyLetterStrip.first(at: "E", in: films), 2, "É is an E")
        XCTAssertEqual(JellyLetterStrip.first(at: "F", in: films), 3, "The next letter there is"); XCTAssertEqual(JellyLetterStrip.first(at: "#", in: films), 0)
        XCTAssertNil(JellyLetterStrip.first(at: "A", in: []))
    }
    func testRecentSearchesKeepTheLatestOnce() {
        var raw = "[]"
        for word in ["dune", "arrival", "Dune", "  "] { raw = JellyRecentSearches.adding(word, to: raw) }
        let words = JellyRecentSearches.all(raw)
        XCTAssertEqual(words.map { $0.lowercased() }, ["dune", "arrival"])
        XCTAssertEqual(JellyRecentSearches.all("not json"), [])
    }
    func testJellySpacesTabsAreItsOwn() {
        XCTAssertEqual(AppTab.jelly.map(\.label), ["Home", "Library", "My List", "Search", "Diary"])
        XCTAssertTrue(Set(AppTab.allCases).isDisjoint(with: AppTab.jelly))
        let router = AppRouter(), before = router.selectedTab
        router.enterSpace(); XCTAssertTrue(router.inSpace)
        router.selectedTab = .jellyList; router.leaveSpace(); XCTAssertEqual(router.selectedTab, before)
        router.enterSpace(); XCTAssertEqual(router.selectedTab, .jellyList, "Back where you were in it"); router.leaveSpace()
    }

    // MARK: A title's page

    func testStars() {
        XCTAssertEqual(JellyStars.star(at: 0, width: 300), 1); XCTAssertEqual(JellyStars.star(at: 299, width: 300), 10)
        XCTAssertEqual(JellyStars.star(at: 151, width: 300), 6); XCTAssertEqual(JellyStars.star(at: -9, width: 300), 1); XCTAssertEqual(JellyStars.star(at: 900, width: 300), 10)
        XCTAssertEqual(JellyStars.star(at: 10, width: 0), 1)
    }
    func testDays() throws {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_798_056_000)
        XCTAssertEqual(JellyTitleDiary.day(now.addingTimeInterval(-3_600), now: now, calendar: calendar), "today")
        XCTAssertEqual(JellyTitleDiary.day(now.addingTimeInterval(-86_400), now: now, calendar: calendar), "yesterday")
        XCTAssertFalse(JellyTitleDiary.day(now.addingTimeInterval(-40 * 86_400), now: now, calendar: calendar).contains("2026"))
        XCTAssertTrue(JellyTitleDiary.day(now.addingTimeInterval(-400 * 86_400), now: now, calendar: calendar).contains("2025"))
    }
    func testTracksLine() {
        XCTAssertEqual(JellyTracks.line(audio: track(1, "eng", channels: 6), subtitle: nil, hasSubtitles: true), "English 5.1 · No subtitles")
        XCTAssertTrue(JellyTracks.line(audio: track(1, "jpn"), subtitle: track(2, "eng"), hasSubtitles: true).hasSuffix("English subtitles"))
        XCTAssertEqual(JellyTracks.line(audio: track(1, "eng"), subtitle: nil, hasSubtitles: false), "English")
    }
    func testLogoSizes() {
        XCTAssertLessThan(JellyTitleLogo<Text>.height(CGSize(width: 800, height: 200)), JellyTitleLogo<Text>.height(CGSize(width: 400, height: 400)))
        XCTAssertEqual(JellyTitleLogo<Text>.height(.zero), 48)
    }

    // MARK: The player

    func testAShuffledShowsOrder() throws {
        let queue = try ["a", "b", "c"].map { try item(["Id": $0, "Type": "Episode"]) }
        XCTAssertEqual(JellyQueue.after("a", in: queue)?.Id, "b"); XCTAssertNil(JellyQueue.after("c", in: queue)); XCTAssertNil(JellyQueue.after("z", in: queue))
        XCTAssertEqual(JellyQueue.before("c", in: queue)?.Id, "b"); XCTAssertNil(JellyQueue.before("a", in: queue))
        let season = try (1...4).map { try item(["Id": "e\($0)", "Type": "Episode", "IndexNumber": $0, "ParentIndexNumber": 1, "SeasonId": "s", "SeriesId": "show"]) }
        XCTAssertEqual(JellyQueue.before(season[2], season: season)?.Id, "e2"); XCTAssertNil(JellyQueue.before(season[0], season: season))
        XCTAssertEqual(JellyQueue.place(season[3], from: season[2]), "E4")
        XCTAssertEqual(JellyQueue.place(try item(["Type": "Episode", "IndexNumber": 1, "ParentIndexNumber": 2]), from: season[3]), "S2 E1")
    }
    func testWhenItEnds() {
        XCTAssertEqual(JellyEndsLine.left(duration: 600, time: 100, speed: 1), 500); XCTAssertEqual(JellyEndsLine.left(duration: 600, time: 100, speed: 2), 250)
        XCTAssertEqual(JellyEndsLine.left(duration: 600, time: 700, speed: 1), 0); XCTAssertNil(JellyEndsLine.left(duration: 0, time: 0, speed: 1)); XCTAssertNil(JellyEndsLine.left(duration: .nan, time: 0, speed: 1))
    }
    func testOwnSubtitleFiles() throws {
        XCTAssertEqual(JellyOwnSubtitle.language("Heat.1995.en.srt"), "en"); XCTAssertEqual(JellyOwnSubtitle.language("Heat.1995.spa.forced.srt"), "spa")
        XCTAssertNil(JellyOwnSubtitle.language("Heat.srt"))
        let old = try XCTUnwrap("Déjà vu, señor".data(using: .windowsCP1252)), now = try XCTUnwrap(JellyOwnSubtitle.utf8(old))
        XCTAssertNotNil(String(data: now, encoding: .utf8))
        let plain = Data("Olá".utf8); XCTAssertEqual(JellyOwnSubtitle.utf8(plain), plain)
    }
    func testPictureInPictureKnowsMpvsPlace() {
        let range = JellyMPVPiPFeed.range(now: 1_000, time: 30, duration: 120)
        XCTAssertEqual(range.start.seconds, 970, accuracy: 0.01); XCTAssertEqual(range.duration.seconds, 120, accuracy: 0.01)
        // Counting on by itself it stays right; after a jump, or at another speed, it's told again.
        XCTAssertFalse(JellyMPVPiPFeed.isOff(now: 1_010, start: 970, time: 40)); XCTAssertFalse(JellyMPVPiPFeed.isOff(now: 1_010, start: 970, time: 40.5))
        XCTAssertTrue(JellyMPVPiPFeed.isOff(now: 1_010, start: 970, time: 55)); XCTAssertTrue(JellyMPVPiPFeed.isOff(now: 1_010, start: 970, time: 42)); XCTAssertFalse(JellyMPVPiPFeed.isOff(now: .nan, start: 970, time: 42))
    }
    /// The picture stayed black after Picture in Picture (owner's recording, 25 Dec 2026): the layer waited for a flush
    /// that never came, and the decoder was started again instead, up to its limit.
    func testAnInterruptedPictureIsFlushedOnceItCanBeSeen() {
        func action(_ failed: Bool, _ flush: Bool, _ seen: Bool) -> JellyLayerRecovery { .action(failed: failed, requiresFlush: flush, seen: seen) }
        XCTAssertEqual(action(true, true, true), .flush); XCTAssertEqual(action(false, true, true), .flush)
        XCTAssertEqual(action(true, true, false), .wait, "away: the next frame would fail it again")
        XCTAssertEqual(action(true, false, true), .resetDecoder, "a codec the phone can't take"); XCTAssertEqual(action(true, false, false), .resetDecoder)
        XCTAssertEqual(action(false, false, true), .none)
    }

    // MARK: AI motion and HDR boost

    func testWhichVideosAreEnhanced() {
        func plan(motion: Bool = true, hdr: Bool = true, smooth: Bool = true, screen: Bool = true, sdr: Bool = true, size: CGSize = CGSize(width: 1920, height: 1080), fps: Double = 24, hot: Bool = false) -> JellyEnhancePlan {
            .make(motion: motion, hdr: hdr, canSmooth: smooth, canHDR: screen, sdr: sdr, size: size, fps: fps, constrained: hot, reason: "while the iPhone is hot")
        }
        XCTAssertEqual(plan(), JellyEnhancePlan(motion: true, hdr: true)); XCTAssertEqual(plan(motion: false, hdr: false), .off)
        XCTAssertFalse(plan(sdr: false).active, "HDR video stays as it is"); XCTAssertNotNil(plan(sdr: false).note)
        XCTAssertFalse(plan(size: CGSize(width: 3840, height: 2160)).motion); XCTAssertTrue(plan(size: CGSize(width: 3840, height: 2160)).hdr)
        XCTAssertFalse(plan(fps: 60).motion); XCTAssertFalse(plan(fps: 0).motion); XCTAssertFalse(plan(smooth: false).motion); XCTAssertFalse(plan(screen: false).hdr)
        XCTAssertFalse(plan(hot: true).active); XCTAssertEqual(plan(hot: true).note, "paused while the iPhone is hot")
    }
    func testHDRBoostLeavesFacesAndShadows() {
        for light in stride(from: Float(0), through: JellyHDRCurve.knee, by: 0.05) { XCTAssertEqual(JellyHDRCurve.gain(light, peak: 2.5), 1) }
        XCTAssertEqual(JellyHDRCurve.gain(1, peak: 2.5), 2.5, accuracy: 0.001)
        let steps = stride(from: Float(0), through: 1, by: 0.02).map { $0 * JellyHDRCurve.gain($0, peak: 2.5) }
        XCTAssertEqual(steps, steps.sorted(), "Never darker as it gets brighter"); XCTAssertEqual(JellyHDRCurve.gain(1, peak: 1), 1, "No room on the screen: untouched")
        XCTAssertEqual(JellyHDRCurve.eased(2.5, level: 0.2), 2.5, accuracy: 0.001); XCTAssertLessThan(JellyHDRCurve.eased(2.5, level: 0.9), 1.6, "A white room isn't a lamp")
    }
    func testCutsAndRepeatedFramesAreNotBlended() {
        let count = JellyFrameGrid.columns * JellyFrameGrid.rows
        let dark = JellyFrameGrid(cells: Array(repeating: 0.1, count: count)), light = JellyFrameGrid(cells: Array(repeating: 0.8, count: count))
        var moved = dark; for place in 0..<count / 6 { moved.cells[place] = 0.5 }
        XCTAssertEqual(dark.change(from: dark), .none); XCTAssertEqual(light.change(from: dark), .cut); XCTAssertEqual(moved.change(from: dark), .motion)
        XCTAssertEqual(dark.level, 0.1, accuracy: 0.001)
    }
    func testThePictureSitsWhereThePlayersDoes() {
        let screen = CGSize(width: 800, height: 400), wide = CGSize(width: 1920, height: 1080)
        let fit = JellyEnhanceView.rect(video: wide, in: screen, filling: false), fill = JellyEnhanceView.rect(video: wide, in: screen, filling: true)
        XCTAssertEqual(fit.height, 400, accuracy: 0.5); XCTAssertEqual(fit.midX, 400, accuracy: 0.5); XCTAssertEqual(fill.width, 800, accuracy: 0.5); XCTAssertGreaterThan(fill.height, 400)
        XCTAssertEqual(JellyEnhanceView.rect(video: .zero, in: screen, filling: false).size, screen)
    }
    /// The drawing itself: a dark frame comes out as it went in, a bright one above the screen's white.
    func testTheRendererLiftsOnlyTheBright() throws {
        guard let renderer = JellyEnhanceRenderer() else { throw XCTSkip("No Metal here") }
        func drawn(luma: UInt8, peak: Float) throws -> Float {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
            let buffer = try XCTUnwrap(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            for plane in 0..<2 { memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), plane == 0 ? Int32(luma) : 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)) }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 64, height: 36, mipmapped: false)
            shape.usage = [.renderTarget, .shaderRead]; shape.storageMode = .shared
            let target = try XCTUnwrap(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: shape))
            let work = try XCTUnwrap(renderer.draw(buffer, to: target, peak: peak, seed: 0.5, present: nil))
            work.waitUntilCompleted()
            var pixel = [Float16](repeating: 0, count: 4)
            target.getBytes(&pixel, bytesPerRow: 64 * 8, from: MTLRegionMake2D(32, 18, 1, 1), mipmapLevel: 0)
            return Float(pixel[1])
        }
        XCTAssertEqual(try drawn(luma: 60, peak: 2.5), try drawn(luma: 60, peak: 1), accuracy: 0.02)
        XCTAssertEqual(try drawn(luma: 235, peak: 1), 1, accuracy: 0.03)
        XCTAssertGreaterThan(try drawn(luma: 235, peak: 2.5), 1.4)
    }

    // MARK: Servers, quality, downloads

    func testHomeFirstThenAwayAndNeverAnotherServer() {
        XCTAssertEqual(JellyRoute.choose(known: "a", home: "a", away: "a"), .home); XCTAssertEqual(JellyRoute.choose(known: "a", home: nil, away: "a"), .away)
        XCTAssertEqual(JellyRoute.choose(known: "a", home: "b", away: nil), .unknown, "Somebody else's Jellyfin at the same address")
        XCTAssertEqual(JellyRoute.choose(known: "a", home: "b", away: "a"), .away); XCTAssertEqual(JellyRoute.choose(known: nil, home: "a", away: nil), .home)
        XCTAssertEqual(JellyRoute.choose(known: "a", home: nil, away: nil), .unknown)
    }
    func testAServerIsTheSameByEitherAddress() throws {
        let defaults = UserDefaults.standard, kept = (defaults.string(forKey: "jellyfinAddress"), defaults.string(forKey: JellyRoute.awayKey))
        defer { defaults.set(kept.0, forKey: "jellyfinAddress"); defaults.set(kept.1, forKey: JellyRoute.awayKey) }
        defaults.set("http://192.168.1.5:8096", forKey: "jellyfinAddress"); defaults.set("https://jelly.example", forKey: JellyRoute.awayKey)
        let home = JellyfinClient(base: try XCTUnwrap(URL(string: "http://192.168.1.5:8096")), key: "k"), away = JellyfinClient(base: try XCTUnwrap(URL(string: "https://jelly.example")), key: "k")
        XCTAssertEqual(home.place, away.place)
        XCTAssertNotEqual(JellyfinClient(base: try XCTUnwrap(URL(string: "https://other.example")), key: "k").place, home.place)
    }
    /// Metacritic's users came as "METACRITICUSER", a word that filled its box.
    func testARatingSourceHasAShortMark() {
        XCTAssertEqual(RatingsStrip<EmptyView>.canonical("metacriticuser"), "metacriticuser"); XCTAssertEqual(RatingsStrip<EmptyView>.name("metacriticuser"), "Metacritic users")
        XCTAssertEqual(BrandLogo.service(forRatingSource: "metacriticuser"), .metacritic); XCTAssertEqual(RatingBoxes.text(source: "metacriticuser", value: 7.5, score: 75), "7.5")
        XCTAssertTrue(RatingsStrip<EmptyView>.isExtra("metacriticuser", among: ["imdb", "metacritic", "metacriticuser"])); XCTAssertFalse(RatingsStrip<EmptyView>.isExtra("metacriticuser", among: ["imdb", "metacriticuser"]))
        // Rotten Tomatoes once on the title page, not twice with the same mark ("Why 2?").
        let all = ["tmdb", "imdb", "tomatoes", "popcorn", "metacritic", "metacriticuser"]
        XCTAssertEqual(all.filter { RatingBoxes.shows($0, among: all) }, ["tmdb", "imdb", "tomatoes", "metacritic"])
        for source in ["metacriticuser", "somethingnew", "imdb"] { XCTAssertTrue(BrandLogo.service(forRatingSource: source) != nil || RatingBoxes.label(source).count <= 6, source) }
    }
    func testLowerQualityOnlyWhenItHelps() throws {
        XCTAssertFalse(JellyQuality.original.helps(height: 2160, bitrate: 80_000_000)); XCTAssertTrue(JellyQuality.p720.helps(height: 1080, bitrate: 12_000_000))
        XCTAssertFalse(JellyQuality.p720.helps(height: 1080, bitrate: 3_000_000), "Already small"); XCTAssertTrue(JellyQuality.p480.helps(height: 720, bitrate: nil)); XCTAssertFalse(JellyQuality.p1080.helps(height: 720, bitrate: nil))
        let client = JellyfinClient(base: try XCTUnwrap(URL(string: "http://127.0.0.1:1")), key: "k")
        let url = try XCTUnwrap(client.transcodeURL("film", source: "src", quality: .p720, audio: 2, session: "s1"))
        let query = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(url.path(), "/Videos/film/master.m3u8"); XCTAssertEqual(query["MaxHeight"], "720"); XCTAssertEqual(query["AudioStreamIndex"], "2"); XCTAssertEqual(query["PlaySessionId"], "s1"); XCTAssertEqual(query["MediaSourceId"], "src")
        XCTAssertEqual((Int(query["VideoBitrate"] ?? "") ?? 0) + (Int(query["AudioBitrate"] ?? "") ?? 0), 4_000_000)
        // The key under the name new Jellyfins take: as api_key, the smaller versions were refused (-1013).
        for address in [url, client.streamURL("film"), client.subtitleURL("film", source: "src", index: 1, format: "srt"), client.attachmentURL("film", source: "src", index: 2),
                        client.trickplayURL("film", width: 320, sheet: 0, source: "src")] {
            let items = URLComponents(url: try XCTUnwrap(address), resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first { $0.name == "ApiKey" }?.value, "k", address?.path() ?? ""); XCTAssertFalse(items.contains { $0.name == "api_key" })
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "quality-test")); defer { defaults.removePersistentDomain(forName: "quality-test") }
        XCTAssertEqual(JellyQuality.chosen(metered: true, defaults: defaults), .original); defaults.set("p480", forKey: JellyQuality.cellularKey)
        XCTAssertEqual(JellyQuality.chosen(metered: true, defaults: defaults), .p480); XCTAssertEqual(JellyQuality.chosen(metered: false, defaults: defaults), .original)
    }
    func testADownloadIsKeptAsItIs() throws {
        XCTAssertTrue(JellyDownloads.fits(1_000_000_000, free: 2_000_000_000)); XCTAssertFalse(JellyDownloads.fits(1_800_000_000, free: 2_000_000_000), "Half a gigabyte stays free")
        XCTAssertTrue(JellyDownloads.downloadable(try item([:]))); XCTAssertFalse(JellyDownloads.downloadable(try item(["Type": "Series"])))
        let json = #"{"Chapters":[{"StartPositionTicks":10,"Name":"One"}],"MediaSources":[{"Id":"src","Size":12,"Container":"mkv","MediaStreams":[{"Type":"Audio","Index":1,"Codec":"aac","Language":"eng","DisplayTitle":"English","IsDefault":true}]}]}"#
        var entry = JellyDownload(item: try item(["Name": "Heat"]), place: "http://a", file: "x.mkv")
        entry.info = try JSONDecoder().decode(JellyfinClient.PlayerInfo.self, from: Data(json.utf8)); entry.bytes = 50; entry.total = 200
        let back = try JSONDecoder().decode(JellyDownload.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(back.item.Name, "Heat"); XCTAssertEqual(back.info?.MediaSources?.first?.Id, "src"); XCTAssertEqual(back.share, 0.25)
        XCTAssertEqual(JellyPlayerView.soundTracks(back.info, source: nil).map(\.language), ["eng"], "Its tracks are known with no connection")
        entry.state = .paused; XCTAssertTrue(entry.line.hasPrefix("Paused · ")); entry.state = .failed; entry.note = "No"; XCTAssertEqual(entry.line, "No")
    }
    /// The stars on a title page and at a film's end: kept in the diary on this phone, changed, and cleared.
    /// (The screen tests' sample diary saves nothing.)
    func testStarsAreKeptInTheDiary() async throws {
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        defer {
            TraktDirectStore.shared.useLocal(false)
            UserDefaults.standard.set("server", forKey: DiaryStore.diarySourceKey); UserDefaults.standard.removeObject(forKey: DiaryStore.phoneOnlyKey)
        }
        await store.startOnThisPhone()
        let details = try JSONDecoder().decode(CatalogDetails.self, from: Data(#"{"id":244786,"mediaType":"movie","name":"Whiplash","year":2014,"overview":"","posterPath":"/w.jpg","genres":["Drama"],"suggestedCategory":"movie"}"#.utf8))
        let added = await store.importTitle(details, category: "movie")
        XCTAssertNotNil(added)
        let route = CatalogRoute(kind: .movie, id: 244786)
        for score in [8, 9] {
            let problem = await JellyTitleDiary.rate(route, name: "Whiplash", score, store: store)
            XCTAssertNil(problem); XCTAssertEqual(JellyTitleDiary.title(route, name: "Whiplash", store: store)?.score, Double(score))
        }
        XCTAssertEqual(JellyTitleDiary.title(route, name: "Whiplash", store: store)?.status, "planned", "A rating isn't a watch")
        let film = try item(["Name": "Whiplash", "ProviderIds": ["Tmdb": "244786"]])
        XCTAssertEqual(JellyEndCard.subject(film, next: nil, series: nil, store: store)?.saved, 9, "The end card opens on your rating")
        let cleared = await JellyTitleDiary.rate(route, name: "Whiplash", nil, store: store)
        XCTAssertNil(cleared); XCTAssertNil(JellyTitleDiary.title(route, name: "Whiplash", store: store)?.score)
        let unplanned = await JellyTitleDiary.plan(route, name: "Whiplash", store: store)
        XCTAssertNil(unplanned); XCTAssertNil(JellyTitleDiary.title(route, name: "Whiplash", store: store), "Planned again takes it off")
    }
    @MainActor private final class MemorySessionStorage: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    /// A subtitle's language is said once.
    func testSubtitleNames() {
        func rest(_ name: String, _ language: String = "Spanish", _ code: String = "spa") -> String { JellyPlayerView.rest(of: name, after: [language, code]) }
        XCTAssertEqual(rest("Spanish - SUBRIP - External"), "SUBRIP - External"); XCTAssertEqual(rest("SPA (srt)"), "SRT")
        XCTAssertEqual(rest("English (SDH)", "English", "en"), "SDH"); XCTAssertEqual(rest("English", "English", "en"), "")
        XCTAssertEqual(rest("Signs & Songs", "English", "en"), "Signs & Songs"); XCTAssertEqual(rest("Entire film", "English", "en"), "Entire film")
        XCTAssertEqual(rest("Spanish (Latin America)"), "Latin America"); XCTAssertEqual(rest(""), "")
    }
    func testDownloadsAreInOrder() throws {
        func entry(_ fields: [String: Any]) throws -> JellyDownload { JellyDownload(item: try item(fields), place: "", file: "") }
        let list = [try entry(["Id": "3", "Type": "Episode", "SeriesName": "Dark", "ParentIndexNumber": 2, "IndexNumber": 1]), try entry(["Id": "4", "Name": "Heat"]),
                    try entry(["Id": "2", "Type": "Episode", "SeriesName": "Dark", "ParentIndexNumber": 1, "IndexNumber": 10]), try entry(["Id": "1", "Type": "Episode", "SeriesName": "Dark", "ParentIndexNumber": 1, "IndexNumber": 2])]
        XCTAssertEqual(JellyDownloadsPage.ordered(list).map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(JellyDownloadsPage.summary([], used: 0), "None"); XCTAssertTrue(JellyDownloadsPage.summary(list, used: 4_000_000).hasPrefix("4 videos · "))
    }
    /// My List's Downloads row: one poster a title, what's under it, and what ▶ plays.
    func testDownloadsAsPosters() throws {
        func entry(_ fields: [String: Any], _ state: JellyDownload.State = .done, _ bytes: Int64 = 1_330_000_000, of total: Int64 = 1_330_000_000, added: TimeInterval = 0) throws -> JellyDownload {
            var entry = JellyDownload(item: try item(fields), place: "", file: ""); entry.state = state; entry.bytes = bytes; entry.total = total; entry.added = Date(timeIntervalSince1970: added)
            return entry
        }
        func episode(_ number: Int, season: Int = 1, _ state: JellyDownload.State = .done, seen: Bool = false, added: TimeInterval = 0) throws -> JellyDownload {
            try entry(["Id": "e\(season)\(number)", "Type": "Episode", "Name": "Part \(number)", "SeriesName": "Dark", "SeriesId": "dark", "ParentIndexNumber": season, "IndexNumber": number, "UserData": ["Played": seen]], state, state == .done ? 1_000_000_000 : 0, of: 1_000_000_000, added: added)
        }
        let film = try entry(["Id": "heat", "Type": "Movie", "Name": "Heat"], added: 5)
        let titles = JellyDownloadTitle.all([film, try episode(2, seen: false, added: 9), try episode(1, seen: true, added: 1)])
        XCTAssertEqual(titles.map(\.name), ["Dark", "Heat"], "the newest first"); XCTAssertEqual(titles[0].entries.map(\.id), ["e11", "e12"]); XCTAssertEqual(Set(titles.map(\.id)).count, 2)
        XCTAssertTrue(titles[0].line.hasPrefix("2 episodes · 2")); XCTAssertEqual(titles[0].shortLine, "2 episodes"); XCTAssertEqual(titles[1].shortLine, titles[1].line); XCTAssertEqual(titles[0].next?.id, "e12", "the one not seen yet"); XCTAssertTrue(titles[0].show)
        XCTAssertFalse(titles[1].show); XCTAssertTrue(titles[1].line.hasPrefix("1.33")); XCTAssertEqual(titles[1].next?.id, "heat")
        // One episode, and one of a later season.
        XCTAssertTrue(JellyDownloadTitle(id: "a", entries: [try episode(3)]).line.hasPrefix("Episode 3 · ")); XCTAssertTrue(JellyDownloadTitle(id: "a", entries: [try episode(3, season: 2)]).line.hasPrefix("S2 E3 · "))
        // On their way.
        let half = JellyDownloadTitle(id: "a", entries: [try entry(["Id": "a", "Type": "Movie", "Name": "Dune"], .loading, 1_900_000_000, of: 4_860_000_000)])
        XCTAssertEqual(half.line, "\(1.9.formatted()) of \(4.9.formatted()) GB"); XCTAssertEqual(half.share, 0.391, accuracy: 0.001); XCTAssertNil(half.next)
        XCTAssertEqual(JellyDownloadTitle.part(120_000_000, of: 740_000_000), "120 of 740 MB"); XCTAssertNil(JellyDownloadTitle.part(5, of: 0))
        let season = JellyDownloadTitle(id: "a", entries: [try episode(1), try episode(2, .loading), try episode(3, .waiting)])
        XCTAssertEqual(season.state, .loading); XCTAssertEqual(season.line, "1 of 3 episodes"); XCTAssertEqual(season.share, 1.0 / 3, accuracy: 0.001); XCTAssertEqual(season.next?.id, "e11")
        XCTAssertEqual(JellyDownloadTitle(id: "a", entries: [try episode(1), try episode(2, .paused)]).line, "Paused · 1 of 2")
        // Seen since it came; a list saved before that was kept still opens.
        var seen = try episode(1); seen.seen = true
        XCTAssertEqual(JellyDownloadTitle(id: "a", entries: [seen, try episode(2)]).next?.id, "e12")
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(film)) as? [String: Any]); old["seen"] = nil
        XCTAssertFalse(try JSONDecoder().decode(JellyDownload.self, from: JSONSerialization.data(withJSONObject: old)).watched)
    }
    func testAnAnswerThatNeverComesIsLeft() async {
        let clock = ContinuousClock(), began = clock.now
        let answer: Int? = await JellyDownloads.within(0.2) { try? await Task.sleep(for: .seconds(20)); return Task.isCancelled ? nil : 1 }
        XCTAssertNil(answer); XCTAssertLessThan(clock.now - began, .seconds(5))
        let quick: Int? = await JellyDownloads.within(5) { 7 }
        XCTAssertEqual(quick, 7)
    }
    /// Switching servers puts each one's own details in place; removing one takes its key with it.
    func testServersKeepTheirOwnDetails() throws {
        let defaults = UserDefaults.standard
        try XCTSkipIf(JellyfinSettings.configured, "A server is connected on this simulator")
        // The servers' keys are kept in the Keychain, which an unsigned build (GitHub's) doesn't have.
        try XCTSkipUnless(JellySecrets.write("test-keychain", "1"), "No Keychain in an unsigned build")
        JellySecrets.write("test-keychain", nil)
        let servers = JellyServers.shared
        defer { JellyfinSettings.forget(); for server in servers.list { servers.remove(server) } }
        try servers.add(try XCTUnwrap(URL(string: "http://127.0.0.1:9")), key: "one", name: "First", serverID: "id-1")
        defaults.set("http://127.0.0.1:10", forKey: JellyRoute.awayKey)
        try servers.add(try XCTUnwrap(URL(string: "http://127.0.0.1:11")), key: "two", name: "Second", serverID: "id-2")
        XCTAssertEqual(servers.list.map(\.name), ["First", "Second"]); XCTAssertEqual(JellyfinSettings.home?.absoluteString, "http://127.0.0.1:11")
        XCTAssertNil(JellyfinSettings.awayAddress, "The first one's away address stays with it"); XCTAssertEqual(JellyfinSettings.apiKey, "two")
        let turn = servers.turn
        try servers.use(try XCTUnwrap(servers.list.first))
        XCTAssertEqual(servers.turn, turn + 1); XCTAssertEqual(JellyfinSettings.apiKey, "one"); XCTAssertEqual(JellyfinSettings.awayAddress?.absoluteString, "http://127.0.0.1:10")
        XCTAssertEqual(defaults.string(forKey: JellyRoute.serverKey), "id-1"); XCTAssertEqual(servers.client("http://127.0.0.1:11")?.key, "two", "A download from the other server")
        let second = try XCTUnwrap(servers.list.last); servers.remove(second)
        XCTAssertEqual(servers.list.map(\.name), ["First"]); XCTAssertNil(JellySecrets.read("server-key-" + second.id))
    }
}
