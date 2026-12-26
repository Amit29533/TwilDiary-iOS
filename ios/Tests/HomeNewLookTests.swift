import TwilDiaryCore
import XCTest
@testable import TwilDiary

/// Home's Recommended picture and its New episodes' days (owner, 25 Dec 2026).
@MainActor final class HomeNewLookTests: XCTestCase {
    private func item(_ id: Int, wide: Bool) -> CatalogItem { CatalogItem(id: id, mediaType: .tv, name: "Show \(id)", posterPath: "/p\(id).jpg", backdropPath: wide ? "/b\(id).jpg" : nil) }

    func testTheBestMatchWithAWidePictureStandsOverTheRest() {
        XCTAssertEqual(HomeRecommendedShelf.best([item(1, wide: true), item(2, wide: true)])?.id, 1)
        XCTAssertEqual(HomeRecommendedShelf.best([item(1, wide: false), item(2, wide: false), item(3, wide: true)])?.id, 3, "The first few are as good as each other")
        // None near the top has one: the posters alone, as before.
        XCTAssertNil(HomeRecommendedShelf.best((1...4).map { item($0, wide: false) } + [item(5, wide: true)])); XCTAssertNil(HomeRecommendedShelf.best([]))
    }
}
