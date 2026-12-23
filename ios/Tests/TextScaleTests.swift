import XCTest
import SwiftUI
@testable import TwilDiary

/// Settings → Text size: iPhone's Text Size by default, or your own size within 80%–140%.
final class TextScaleTests: XCTestCase {
    func testTextFollowsIPhoneUntilYouSetYourOwnSize() throws {
        let name = "text-scale-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        XCTAssertEqual(TextScale.value(for: .large, defaults: defaults), 1)
        XCTAssertEqual(TextScale.value(for: .xxLarge, defaults: defaults), 1.15)

        defaults.set(false, forKey: TextScale.followsKey)
        defaults.set(1.2, forKey: TextScale.customKey)
        XCTAssertEqual(TextScale.value(for: .xxLarge, defaults: defaults), 1.2, accuracy: 0.0001)

        defaults.set(2.0, forKey: TextScale.customKey)
        XCTAssertEqual(TextScale.value(for: .large, defaults: defaults), 1.4, accuracy: 0.0001)
        defaults.set(0.5, forKey: TextScale.customKey)
        XCTAssertEqual(TextScale.value(for: .large, defaults: defaults), 0.8, accuracy: 0.0001)

        defaults.set(true, forKey: TextScale.followsKey)
        XCTAssertEqual(TextScale.value(for: .xSmall, defaults: defaults), 0.85)
    }

    /// Search's tag rows and tiles grow with the text in them. They followed iPhone's own, much
    /// larger scale: at its largest size a tile was three times as tall and the tags far apart.
    @MainActor func testSearchTilesGrowWithTheirText() {
        let defaults = UserDefaults.standard
        let follows = defaults.object(forKey: TextScale.followsKey), before = TextScale.current
        defaults.removeObject(forKey: TextScale.followsKey)
        defer {
            defaults.set(follows, forKey: TextScale.followsKey)
            TextScale.set(before == 1 ? .large : TextScale.nearest(to: before))
        }
        TextScale.set(.large)
        XCTAssertEqual(SearchTagsShelf.tagRowHeight, 44)
        XCTAssertEqual(SearchBrowseArtworkTile.height, 100)
        TextScale.set(.accessibility5)
        XCTAssertEqual(SearchTagsShelf.tagRowHeight, 44 * 1.28, accuracy: 0.01)
        XCTAssertEqual(SearchBrowseArtworkTile.height, 128, accuracy: 0.01)
        TextScale.set(.xSmall)
        XCTAssertEqual(SearchTagsShelf.tagRowHeight, 44, "a tag stays big enough to tap")
    }

    func testPercentLabels() {
        XCTAssertEqual(TextSizeView.percent(1), "100%")
        XCTAssertEqual(TextSizeView.percent(1.15), "115%")
    }
}
