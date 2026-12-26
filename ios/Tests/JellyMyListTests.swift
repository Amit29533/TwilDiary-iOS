import XCTest
@testable import TwilDiary

/// The titles you add to JellySpace's My List yourself (owner, 25 Dec 2026).
@MainActor final class JellyMyListTests: XCTestCase {
    private func defaults() throws -> UserDefaults {
        let name = "my-list-" + UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    func testNewestFirstKeptAndTakenOffAgain() throws {
        let kept = try defaults(), list = JellyMyList(defaults: kept)
        XCTAssertFalse(list.has("a")); XCTAssertTrue(list.toggle("a", on: "home")); XCTAssertTrue(list.toggle("b", on: "home"))
        XCTAssertEqual(list.ids(on: "home"), ["b", "a"]); XCTAssertTrue(list.has("a"))
        XCTAssertEqual(JellyMyList(defaults: kept).ids(on: "home"), ["b", "a"], "There after a restart")
        XCTAssertFalse(list.toggle("b", on: "home")); XCTAssertFalse(list.has("b")); XCTAssertEqual(JellyMyList(defaults: kept).ids(on: "home"), ["a"])
        XCTAssertFalse(list.toggle("a", on: "home")); XCTAssertTrue(JellyMyList(defaults: kept).lists.isEmpty)
    }
    func testEachServerHasItsOwn() throws {
        let list = JellyMyList(defaults: try defaults())
        list.toggle("a", on: "home"); list.toggle("z", on: "friend")
        XCTAssertEqual(list.ids(on: "home"), ["a"]); XCTAssertEqual(list.ids(on: "friend"), ["z"]); XCTAssertTrue(list.ids(on: "other").isEmpty)
        list.toggle("a", on: "home"); XCTAssertTrue(list.has("z"))
    }
    func testAnEpisodeAddsItsShow() {
        XCTAssertEqual(JellyMyList.listed(kind: "Movie", id: "m"), "m"); XCTAssertEqual(JellyMyList.listed(kind: "Series", id: "s"), "s"); XCTAssertEqual(JellyMyList.listed(kind: "Video", id: "v"), "v")
        XCTAssertEqual(JellyMyList.listed(kind: "Episode", id: "e", series: "s"), "s"); XCTAssertEqual(JellyMyList.listed(kind: "Season", id: "x", series: "s"), "s")
        XCTAssertNil(JellyMyList.listed(kind: "Episode", id: "e")); XCTAssertNil(JellyMyList.listed(kind: "MusicAlbum", id: "a")); XCTAssertNil(JellyMyList.listed(kind: "Person", id: "p"))
    }
}
