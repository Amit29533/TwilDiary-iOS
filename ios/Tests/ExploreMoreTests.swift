import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Explore's new rows: this season's anime (AniList's seasons and the next-episode countdown)
/// and Coming soon's day labels.
@MainActor final class ExploreMoreTests: XCTestCase {
    func testAniListSeasonsByMonth() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func date(_ month: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: month, day: 15))! }
        XCTAssertEqual(SeasonalAnime.Season.of(date(1), calendar: calendar).season, .winter)
        XCTAssertEqual(SeasonalAnime.Season.of(date(4), calendar: calendar).season, .spring)
        XCTAssertEqual(SeasonalAnime.Season.of(date(9), calendar: calendar).season, .summer)
        XCTAssertEqual(SeasonalAnime.Season.of(date(11), calendar: calendar).season, .fall)
        XCTAssertEqual(SeasonalAnime.Season.of(date(11), calendar: calendar).year, 2026)
        XCTAssertEqual(SeasonalAnime.Season.fall.name, "Fall")
    }

    func testNextEpisodeCountdown() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(SeasonalAnime.countdown(episode: 8, at: now.addingTimeInterval(2 * 86_400 + 4 * 3_600 + 60), now: now), "Ep 8 in 2d 4h")
        XCTAssertEqual(SeasonalAnime.countdown(episode: 8, at: now.addingTimeInterval(3 * 3_600 + 5 * 60), now: now), "Ep 8 in 3h 5m")
        XCTAssertEqual(SeasonalAnime.countdown(episode: 9, at: now.addingTimeInterval(35 * 60), now: now), "Ep 9 in 35m")
        XCTAssertEqual(SeasonalAnime.countdown(episode: 9, at: now.addingTimeInterval(-60), now: now), "Ep 9 airing now")
        XCTAssertNil(SeasonalAnime.countdown(episode: nil, at: nil, now: now), "finished: no countdown")
    }

    func testOneTapPromptsAreSentAsDescriptions() {
        let route = ExploreAIPromptRoute(label: "Cozy anime", prompt: "Cozy, relaxing slice-of-life anime")
        let text = (((SemanticSearch.body(route.prompt)["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertEqual(text, route.prompt, "only the prompt's description is sent")
        let custom = SemanticSearch.body("x", instruction: "Recommend")
        let instruction = (((custom["systemInstruction"] as? [String: Any])?["parts"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertEqual(instruction, "Recommend", "CineMind's picks use their own instruction")
    }

    // MARK: CineMind's ideas

    /// The same eight buttons were there every time (owner, 25 Dec 2026).
    func testEachOpeningOfExploreBringsOtherIdeas() {
        XCTAssertEqual(Set(CineMindIdeas.all.map(\.label)).count, CineMindIdeas.all.count, "no idea twice")
        XCTAssertGreaterThanOrEqual(CineMindIdeas.all.count, CineMindIdeas.count * 4, "three openings' ideas left out still leave eight")
        var random = SystemRandomNumberGenerator()
        var recent: [String] = [], openings: [Set<String>] = []
        for _ in 0..<30 {
            let next = CineMindIdeas.next(after: recent, using: &random)
            recent = next.recent
            openings.append(Set(next.ideas.map(\.label)))
            XCTAssertEqual(openings.last?.count, CineMindIdeas.count)
            for earlier in openings.dropLast().suffix(3) { XCTAssertTrue(openings.last!.isDisjoint(with: earlier), "none of the last three openings' ideas") }
        }
        XCTAssertGreaterThan(Set(openings).count, 25, "not the same few groups in turn")
        XCTAssertEqual(Set(openings.flatMap { $0 }).count, CineMindIdeas.all.count, "every idea gets its turn")
        // Labels of an older version of the app are forgotten.
        XCTAssertEqual(CineMindIdeas.next(after: ["An idea that's gone"], using: &random).recent.count, CineMindIdeas.count)
    }
    func testTheIdeasStayAsTheyAreWhileExploreIsOpen() {
        let ideas = CineMindIdeas(), first = ideas.shown
        XCTAssertEqual(first, ideas.shown)
        XCTAssertTrue(Set(first).isDisjoint(with: CineMindIdeas().shown), "the next opening has others")
    }
    /// The same button always brought the same films and shows.
    func testAnIdeaAsksForTitlesItHasNotShownLately() {
        func sent(_ body: [String: Any]) -> (text: String?, temperature: Double?) {
            ((((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String),
             (body["generationConfig"] as? [String: Any])?["temperature"] as? Double)
        }
        let first = sent(SemanticSearch.body("Cozy anime", avoiding: []))
        XCTAssertEqual(first.text, "Cozy anime"); XCTAssertEqual(first.temperature, 1)
        let again = sent(SemanticSearch.body("Cozy anime", avoiding: ["Barakamon (2014)", "Mushishi (2005)"]))
        XCTAssertEqual(again.text, "Cozy anime\n\nShown to me lately, so suggest others: Barakamon (2014); Mushishi (2005)")
        XCTAssertEqual(sent(SemanticSearch.body("Cozy anime")).temperature, 0.3, "your own words still get the closest titles")

        func match(_ id: Int, _ name: String) -> SemanticSearch.Match { .init(item: CatalogItem(id: id, mediaType: .tv, name: name, year: 2014), why: "") }
        let matches = [match(1, "Barakamon"), match(2, "Flying Witch"), match(3, "Laid-Back Camp")]
        XCTAssertEqual(SemanticSearch.unseen(matches, avoiding: ["Barakamon (2014)"]).map(\.item.id), [2, 3], "one named all the same is left out")
        XCTAssertEqual(SemanticSearch.unseen(matches, avoiding: []).count, 3)

        // Sixty titles are remembered, the oldest forgotten first, none twice.
        let many = CineMindIdeas.adding((1...70).map { "Title \($0)" }, to: ["Old"])
        XCTAssertEqual(many.count, 60); XCTAssertEqual(many.last, "Title 70"); XCTAssertFalse(many.contains("Old"))
        XCTAssertEqual(CineMindIdeas.adding(["A"], to: ["A", "B"]), ["B", "A"])
    }
}
