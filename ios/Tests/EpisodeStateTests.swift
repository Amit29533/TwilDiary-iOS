import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// One clear state at a time on the Preview episode pages, and a Retry that remembers a reveal.
@MainActor final class EpisodeStateTests: XCTestCase {
    /// "Not started" and "You're caught up" stood in one card for a show that isn't out yet.
    func testASeasonThatIsntOutYetDoesntSayCaughtUp() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let us = Locale(identifier: "en_US")
        let ahead = SeasonWait(airDays: ["2026-10-25", "2026-10-24", nil], watched: 0, today: "2026-10-23")
        XCTAssertEqual(ahead.button, "Not out yet"); XCTAssertEqual(ahead.line(calendar: calendar, locale: us), "Starts Oct 24, 2026.")
        XCTAssertEqual(SeasonWait(airDays: [nil, "soon"], watched: 0, today: "2026-10-23").line(calendar: calendar, locale: us), "No air date yet.")
        // Out today, or some of it seen: caught up, as before.
        for wait in [SeasonWait(airDays: ["2026-10-23", "2026-10-30"], watched: 0, today: "2026-10-23"),
                     SeasonWait(airDays: ["2026-10-30"], watched: 1, today: "2026-10-23")] {
            XCTAssertFalse(wait.notOut); XCTAssertEqual(wait.button, "Season caught up")
            XCTAssertEqual(wait.line(calendar: calendar, locale: us), "You’re caught up with available episodes.")
        }
    }
    private func page(_ numbers: ClosedRange<Int> = 1...3, named: Bool = true) -> CatalogEpisodesPage {
        CatalogEpisodesPage(items: numbers.map { CatalogEpisode(number: $0, name: named ? "Chapter \($0)" : "", overview: "", airedOn: "2024-01-01", stillPath: nil, communityScore: nil) })
    }

    func testRetryKeepsTheRevealYouAskedFor() async {
        var asked: [Bool] = [], fail = true
        let controller = CatalogEpisodeController { _, reveal in
            asked.append(reveal)
            if reveal && fail { throw URLError(.timedOut) }
            return self.page(named: reveal)
        }
        await controller.load(1)
        await controller.load(1, reveal: true)
        XCTAssertEqual(controller.phase(for: 1), .loaded, "the rows stay while a reveal fails")
        XCTAssertNotNil(controller.error(for: 1))
        fail = false
        await controller.retry(1)
        XCTAssertEqual(asked, [false, true, true])
        XCTAssertTrue(controller.revealed)
        XCTAssertEqual(controller.items.first?.name, "Chapter 1")
    }
    func testRetryRevealsNothingYouDidNotAskFor() async {
        var asked: [Bool] = [], fail = true
        let controller = CatalogEpisodeController { _, reveal in
            asked.append(reveal)
            if fail { throw URLError(.notConnectedToInternet) }
            return self.page(named: reveal)
        }
        await controller.load(2, reveal: false)
        XCTAssertEqual(controller.phase(for: 2), .failed("You’re offline."))
        fail = false
        await controller.retry(2)
        XCTAssertEqual(asked, [false, false]); XCTAssertFalse(controller.revealed)
        XCTAssertEqual(controller.phase(for: 2), .loaded)
    }
    func testARevealInOneSeasonDoesNotRevealAnother() async {
        var asked: [String] = []
        let controller = CatalogEpisodeController { season, reveal in asked.append("\(season):\(reveal)"); return self.page() }
        await controller.load(1, reveal: true); await controller.load(2); await controller.retry(2)
        XCTAssertEqual(asked, ["1:true", "2:false", "2:false"])
    }
    func testEmptyAndFailedAreNeverConfused() async {
        var fail = false
        let controller = CatalogEpisodeController { _, _ in
            if fail { throw URLError(.timedOut) }
            return CatalogEpisodesPage(items: [])
        }
        XCTAssertEqual(controller.phase(for: 1), .loading, "nothing asked yet isn't an empty season")
        await controller.load(1)
        XCTAssertEqual(controller.phase(for: 1), .empty)
        fail = true
        await controller.load(2)
        guard case .failed = controller.phase(for: 2) else { return XCTFail("a failed season read as \(controller.phase(for: 2))") }
    }
    func testAFailedRefreshKeepsTheEpisodes() async {
        var fail = false
        let controller = CatalogEpisodeController { _, _ in if fail { throw URLError(.timedOut) }; return self.page() }
        await controller.load(1); fail = true
        await controller.load(1, force: true)
        XCTAssertEqual(controller.items(for: 1).count, 3); XCTAssertEqual(controller.phase(for: 1), .loaded); XCTAssertNotNil(controller.error(for: 1))
    }
    func testAnotherSeasonsRowsAndErrorsNeverShow() async {
        let controller = CatalogEpisodeController { season, _ in if season == 1 { throw URLError(.timedOut) }; return self.page() }
        await controller.load(1)
        XCTAssertNil(controller.error(for: 2)); XCTAssertEqual(controller.phase(for: 2), .loading)
        await controller.load(2)
        XCTAssertTrue(controller.items(for: 1).isEmpty)
    }
    func testAReadStoppedElsewhereCanBeRetried() async {
        let controller = CatalogEpisodeController { _, _ in throw CancellationError() }
        await controller.load(1)
        guard case .failed = controller.phase(for: 1) else { return XCTFail("it would load for ever") }
    }
    func testAnEpisodeOpensWithoutItsTitlesDetails() throws {
        let route = CatalogRoute(kind: .tv, id: 900_003)
        let title = try XCTUnwrap(PreviewDiaryModels.title(route, details: nil))
        XCTAssertEqual(title.tmdbId, 900_003); XCTAssertTrue(title.isSeries)
        XCTAssertEqual(PreviewDiaryModels.episodes(page().items, route: route, season: 1, artwork: { _ in nil }).count, 3)
    }
    func testASeasonReadBeforeTheDiaryHadItIsReadAgain() async {
        let details = SavedEpisodeDetailsController()
        var reads = 0
        await details.load(1) { reads += 1; return [] }
        await details.load(1) { reads += 1; return [RevealedEpisode(id: "a", number: 1, name: "One", overview: nil, stillPath: nil, communityScore: nil)] }
        await details.load(1) { reads += 1; return [] }
        XCTAssertEqual(reads, 2); XCTAssertEqual(details.episodes["a"]?.name, "One")
    }
}
