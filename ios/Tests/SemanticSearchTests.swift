import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Search by description with Gemini: when it's used, what's asked, and reading the answer.
@MainActor final class SemanticSearchTests: XCTestCase {
    func testAsksForJSONTitlesWithReasons() throws {
        let body = SemanticSearch.body("a boy and his dog")
        let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        XCTAssertEqual(config["responseMimeType"] as? String, "application/json")
        let items = try XCTUnwrap((config["responseSchema"] as? [String: Any])?["items"] as? [String: Any])
        XCTAssertEqual(items["required"] as? [String], ["title", "type", "why"])
        let text = (((body["contents"] as? [[String: Any]])?.first?["parts"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertEqual(text, "a boy and his dog", "only the description is sent")
    }

    func testReadsGeminisAnswer() throws {
        let answer = #"[{"title":"Hachi: A Dog's Tale","year":2009,"type":"movie","why":"A professor and his loyal dog."},{"title":"Old Yeller","type":"movie","why":"A boy and his dog on the frontier."}]"#
        let reply: [String: Any] = ["candidates": [["content": ["parts": [["text": answer]]]]]]
        let suggestions = try SemanticSearch.decode(JSONSerialization.data(withJSONObject: reply))
        XCTAssertEqual(suggestions.map(\.title), ["Hachi: A Dog's Tale", "Old Yeller"])
        XCTAssertEqual(suggestions.first?.year, 2009)
        XCTAssertNil(suggestions.last?.year)
        XCTAssertThrowsError(try SemanticSearch.decode(Data("{}".utf8)), "no answer is said, not shown as nothing found")
    }

    func testFollowsARetiredModelToTheOneGoogleNames() {
        let message = "This model models/gemini-2.5-flash is no longer available to new users. Please update your code to use models/gemini-3.8-flash for the latest features."
        XCTAssertEqual(SemanticSearch.successor(in: message), "gemini-3.8-flash")
        XCTAssertNil(SemanticSearch.successor(in: "Model not found."))
    }

    func testCineMindKeepsTheConversationAndReadsItsAnswer() throws {
        let history = [CineMindView.Message(fromYou: true, text: "Is it worth finishing?"),
                       CineMindView.Message(fromYou: false, text: "Yes."),
                       CineMindView.Message(fromYou: true, text: "Why?")]
        let body = CineMindView.body(system: "context", history: history)
        let turns = try XCTUnwrap(body["contents"] as? [[String: Any]])
        XCTAssertEqual(turns.map { $0["role"] as? String }, ["user", "model", "user"], "the whole chat goes, in order")
        let reply = try CineMindView.decode(#"{"answer":"**Horimiya** is lighter.","titles":[{"title":"Horimiya","year":2021,"type":"tv","why":"Romance|Slice of life"}],"followups":["Something shorter"]}"#)
        XCTAssertEqual(reply.titles.first?.title, "Horimiya")
        XCTAssertEqual(reply.followups, ["Something shorter"])
    }

    func testGroqGetsGeminisQuestionAndAnswersInGeminisShape() throws {
        let body = SemanticSearch.body("a dog and his boy")
        let converted = SemanticSearch.groqMessages(body)
        XCTAssertEqual(converted.messages.first?["role"], "system")
        XCTAssertTrue(converted.messages.first?["content"]?.contains(#"{"items": [...]}"#) == true, "A list answer is asked for inside an object (Groq's JSON mode)")
        XCTAssertEqual(converted.messages.last?["role"], "user")
        XCTAssertEqual(converted.messages.last?["content"], "a dog and his boy")
        let unwrapped = SemanticSearch.groqText(#"{"items":[{"title":"Hachi","year":2009,"type":"movie","why":"A loyal dog"}]}"#, schema: converted.schema)
        let shaped = SemanticSearch.geminiShaped(unwrapped)
        let suggestions = try SemanticSearch.decode(shaped)
        XCTAssertEqual(suggestions.first?.title, "Hachi")
        // CineMind's object answers pass through unchanged.
        let chat = CineMindView.body(system: "Be brief", history: [CineMindView.Message(fromYou: true, text: "Who is in it?")])
        let turns = SemanticSearch.groqMessages(chat)
        XCTAssertEqual(turns.messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(SemanticSearch.groqText(#"{"answer":"Hi"}"#, schema: turns.schema), #"{"answer":"Hi"}"#)
    }

    func testLimitRepliesSayHowLongToRest() {
        let perMinute = Data(#"{"error":{"code":429,"message":"Quota exceeded","details":[{"@type":"type.googleapis.com/google.rpc.QuotaFailure","violations":[{"quotaId":"GenerateRequestsPerMinutePerProjectPerModel-FreeTier"}]},{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"33s"}]}}"#.utf8)
        let minute = SemanticSearch.retryHint(perMinute, nil)
        XCTAssertEqual(minute.after, 33); XCTAssertFalse(minute.daily)
        let perDay = Data(#"{"error":{"code":429,"message":"Quota exceeded","details":[{"violations":[{"quotaId":"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]}]}}"#.utf8)
        XCTAssertTrue(SemanticSearch.retryHint(perDay, nil).daily)
        let groq = Data(#"{"error":{"message":"Rate limit reached for model on requests per day (RPD): Limit 1000","code":"rate_limit_exceeded"}}"#.utf8)
        let response = HTTPURLResponse(url: URL(string: "https://api.groq.com")!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "12"])
        let hint = SemanticSearch.retryHint(groq, response)
        XCTAssertEqual(hint.after, 12); XCTAssertTrue(hint.daily)
    }

    /// The suggestion is found by its name without punctuation or a subtitle, a year either side.
    func testFindsTheSuggestedTitleDespiteSubtitlesPunctuationAndAYearOff() {
        func row(_ id: Int, _ name: String, _ date: String) -> [String: Any] { ["id": id, "name": name, "first_air_date": date] }
        let frieren = SemanticSearch.Suggestion(title: "Frieren", year: 2023, type: "tv", why: "")
        XCTAssertEqual(SemanticSearch.pick([row(209867, "Frieren: Beyond Journey's End", "2023-09-29")], for: frieren, tv: true)?.id, 209867)
        let late = SemanticSearch.Suggestion(title: "Spy x Family", year: 2021, type: "tv", why: "")
        XCTAssertEqual(SemanticSearch.pick([row(120089, "SPY×FAMILY", "2022-04-09")], for: late, tv: true)?.id, 120089, "a year off, another way of writing it")
        let exact = SemanticSearch.Suggestion(title: "Shogun", year: 2024, type: "tv", why: "")
        let rows = [row(1, "Shōgun", "1980-09-15"), row(126308, "Shōgun", "2024-02-27")]
        XCTAssertEqual(SemanticSearch.pick(rows, for: exact, tv: true)?.id, 126308, "the year decides between remakes")
        let wrong = SemanticSearch.Suggestion(title: "Dark", year: 2017, type: "tv", why: "")
        XCTAssertNil(SemanticSearch.pick([row(5, "Dark Matter", "2015-06-12")], for: wrong, tv: true), "two years off")
        XCTAssertNil(SemanticSearch.pick([row(6, "The Darkness", "2017-01-01")], for: wrong, tv: true), "another name")
    }
    /// CineMind is always told your status, rating and place (owner, 25 Dec 2026: no switch for it).
    func testCineMindIsToldYourStatusRatingAndPlace() {
        var title = MediaTitle.imported(id: "tv:1", name: "Severance", series: true, year: 2022, tmdbId: 1, status: "watching", score: 9, createdAt: "")
        XCTAssertEqual(CineMindView.yours(title, upTo: "season 1, episode 8"), ["The user's status: watching, rated 9/10", "The user has watched up to season 1, episode 8."])
        title.score = nil; XCTAssertEqual(CineMindView.yours(title, upTo: nil), ["The user's status: watching"])
    }
}
