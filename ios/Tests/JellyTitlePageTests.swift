import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// The calmer top of JellySpace's title page (owner, 25 Dec 2026: "overly congested").
@MainActor final class JellyTitlePageTests: XCTestCase {
    private func score(_ source: String, _ value: Double) -> MDBListSyncEngine.SourceScore { .init(source: source, value: value, score: nil, votes: nil) }

    func testTwoScoresFirstThenTheRest() {
        // The owner's own film: six scores, MyAnimeList's among them.
        let anime = JellyScoresLine.entries([score("trakt", 87), score("popcorn", 95), score("imdb", 8.3), score("letterboxd", 3.9), score("tmdb", 82), score("myanimelist", 8.5)])
        XCTAssertEqual(anime.map(\.id), ["imdb", "myanimelist", "popcorn", "letterboxd", "trakt", "tmdb"])
        XCTAssertEqual(anime.prefix(2).map(\.text), ["8.3", "8.5"]); XCTAssertEqual(JellyScoresLine.shown(of: anime.count), 2, "and +4")
        XCTAssertEqual(JellyScoresLine.entries([score("tmdb", 84), score("tomatoes", 97), score("imdb", 8.7)]).map(\.id), ["imdb", "tomatoes", "tmdb"])
        XCTAssertEqual(JellyScoresLine.shown(of: 3), 3, "No +1"); XCTAssertEqual(JellyScoresLine.shown(of: 0), 0); XCTAssertTrue(JellyScoresLine.entries([]).isEmpty)
    }
    func testAFilesPictureInAWord() throws {
        func picture(_ fields: [String: Any]) throws -> String? {
            let data = try JSONSerialization.data(withJSONObject: [["Type": "Audio", "Index": 1], ["Type": "Video", "Index": 0].merging(fields) { $1 }])
            return JellyFileInfo.picture(try JSONDecoder().decode([JellyfinClient.Detail.Stream].self, from: data))
        }
        XCTAssertEqual(try picture(["Width": 1920, "Height": 1080, "VideoRangeType": "SDR"]), "1080p"); XCTAssertEqual(try picture(["Width": 1280, "Height": 720]), "720p")
        XCTAssertEqual(try picture(["Width": 3840, "Height": 2160, "VideoRangeType": "DOVIWithHDR10"]), "4K Dolby Vision"); XCTAssertEqual(try picture(["Width": 3840, "Height": 1600, "VideoRangeType": "HDR10"]), "4K HDR10")
        XCTAssertNil(try picture([:])); XCTAssertNil(JellyFileInfo.picture([]))
    }
}
