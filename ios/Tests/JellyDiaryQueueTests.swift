import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Watches JellySpace still owes the diary: kept across launches, never dropped without a word,
/// never logged twice, and shown in Sync Centre with what to do.
@MainActor final class JellyDiaryQueueTests: XCTestCase {
    func testSyncCentreShowsEveryRowOfALongList() {
        var pages = SyncCentrePages()
        XCTAssertFalse(pages.hasMore(of: 60)); XCTAssertTrue(pages.hasMore(of: 61))
        var turns = 0
        while pages.hasMore(of: 1_000), turns < 100 { pages.more(of: 1_000); turns += 1 }
        XCTAssertGreaterThanOrEqual(pages.shown, 1_000); XCTAssertEqual(turns, 16)
        let done = pages; pages.more(of: 1_000); XCTAssertEqual(pages, done, "stops at the end")
    }
    private var file: URL!
    override func setUp() async throws { file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json") }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: file.appendingPathExtension("damaged"))
    }
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func finish(_ item: String = "a", owner: String = "me", after seconds: Double = 0, length: Double? = nil) -> JellyFinish {
        JellyFinish(item: item, owner: owner, at: start.addingTimeInterval(seconds), label: "Midnight Stories · S1 E2", diary: "Trakt", length: length)
    }

    func testWatchesOutliveTheApp() {
        let queue = JellyDiaryQueue(file: file)
        XCTAssertTrue(queue.keep(finish(), state: .waiting, reason: "JellySpace didn’t answer.", counted: false))
        XCTAssertTrue(queue.keep(finish("b"), state: .failed, reason: "No TMDB match", counted: true))
        let again = JellyDiaryQueue(file: file)
        XCTAssertEqual(again.entries, queue.entries); XCTAssertEqual(again.entries.map(\.needsYou), [false, true])
        XCTAssertTrue(again.remove(again.entries[0])); XCTAssertEqual(JellyDiaryQueue(file: file).entries.map(\.item), ["b"])
    }
    func testTheSameViewingIsKeptOnceUnderItsFirstTime() {
        let queue = JellyDiaryQueue(file: file)
        queue.keep(finish(length: 3_000), state: .waiting, reason: "One", counted: true)
        queue.keep(finish(after: 1_500, length: 3_000), state: .waiting, reason: "Two", counted: true)
        XCTAssertEqual(queue.entries.count, 1); XCTAssertEqual(queue.entries[0].at, start)
        XCTAssertEqual(queue.entries[0].tries, 2); XCTAssertEqual(queue.entries[0].reason, "Two")
        queue.keep(finish(after: 86_400, length: 3_000), state: .waiting, reason: "Rewatch", counted: false)
        queue.keep(finish(owner: "someone else"), state: .waiting, reason: "Other", counted: false)
        XCTAssertEqual(queue.entries.count, 3, "another day or another account is another watch")
    }
    func testADamagedFileIsSetAsideNotLost() throws {
        try Data("not json".utf8).write(to: file)
        let queue = JellyDiaryQueue(file: file)
        XCTAssertNotNil(queue.storageError)
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("damaged")), Data("not json".utf8))
        XCTAssertTrue(queue.keep(finish(), state: .waiting, reason: "", counted: false))
        XCTAssertEqual(JellyDiaryQueue(file: file).entries.count, 1)
    }
    func testWatchesSavedByTheLastVersionStillLoad() throws {
        try Data(#"[{"item":"a","owner":"me","at":780000000}]"#.utf8).write(to: file)
        let entry = try XCTUnwrap(JellyDiaryQueue(file: file).entries.first)
        XCTAssertEqual(entry.item, "a"); XCTAssertFalse(entry.needsYou); XCTAssertNil(entry.label)
    }
    func testUnmarkingTakesOffOnlyThatItemForThatAccount() {
        let queue = JellyDiaryQueue(file: file)
        for entry in [finish("a"), finish("a", owner: "other"), finish("b")] { queue.keep(entry, state: .waiting, reason: "", counted: false) }
        queue.remove(item: "a", owners: ["me", "me before"])
        XCTAssertEqual(queue.entries.map { $0.item + $0.owner }, ["aother", "bme"])
    }

    // MARK: Accounts

    func testSigningInAgainKeepsYourWatchesAndAnotherAccountDoesNot() {
        func scopes(key: String = "k1", user: String? = "amy", diary: String = "trakt|amy") -> [String] {
            JellyDiary.scopes(base: "http://home:8096", key: key, user: user, diary: diary)
        }
        let saved = scopes()[0]
        XCTAssertTrue(scopes(key: "k2").contains(saved), "a new sign-in key is the same person")
        XCTAssertFalse(scopes(user: "ben").contains(saved)); XCTAssertFalse(scopes(diary: "trakt|ben").contains(saved))
        XCTAssertEqual(scopes(user: ""), scopes(user: nil), "no user known yet")
        XCTAssertTrue(scopes().contains(scopes(user: nil)[0]), "saved before the user was known")
    }

    // MARK: Duplicates and conflicts

    func testAWatchGoneOverAgainLaterSeesOneLoggedJustAfterIt() {
        let at = start.addingTimeInterval(300).ISO8601Format()
        XCTAssertTrue(JellyDiary.sameViewing([at], now: start, length: 3_000, replay: true))
        XCTAssertFalse(JellyDiary.sameViewing([at], now: start, length: 3_000), "live, the future is another watch")
        XCTAssertFalse(JellyDiary.sameViewing([start.addingTimeInterval(86_400).ISO8601Format()], now: start, length: 3_000, replay: true))
    }
    func testALaterWatchIsFoundForYouToDecide() {
        let earlier = start.addingTimeInterval(-86_400).ISO8601Format(), later = start.addingTimeInterval(86_400).ISO8601Format()
        XCTAssertNil(JellyDiary.laterWatch([earlier, nil], than: start))
        XCTAssertEqual(JellyDiary.laterWatch([later, earlier], than: start), start.addingTimeInterval(86_400))
    }

    // MARK: Sync Centre

    private func row(_ state: JellyFinish.State?, mine: Bool = true, marking: Bool = true, connected: Bool = true) -> SyncCentreItem {
        var entry = finish(); entry.state = state; entry.reason = "Why"
        return SyncCentreItem.jelly(entry, mine: mine, marking: marking, connected: connected)
    }
    func testEachRowSaysWhereItStandsAndWhatToDo() {
        let waiting = row(.waiting)
        XCTAssertEqual(waiting.state, .pending); XCTAssertEqual(waiting.detail, "Why"); XCTAssertEqual(waiting.title, "Midnight Stories · S1 E2")
        XCTAssertEqual(waiting.retry, .jelly(waiting.id)); XCTAssertNil(waiting.removable, "one that will go by itself isn't offered for removal")
        XCTAssertEqual(row(nil).state, .pending, "saved by the last version")
        XCTAssertEqual(row(.failed).state, .failed); XCTAssertNotNil(row(.failed).retry); XCTAssertNotNil(row(.failed).removable)
        XCTAssertEqual(row(.conflict).state, .conflict); XCTAssertNotNil(row(.conflict).retry)
    }
    func testOneThatCannotGoOffersSettingsNotRetry() {
        for (item, words) in [(row(.waiting, mine: false), "another account (Trakt)"), (row(.waiting, marking: false), "off"), (row(.waiting, connected: false), "Connect JellySpace")] {
            XCTAssertNil(item.retry); XCTAssertNotNil(item.settings)
            XCTAssertTrue(item.detail?.contains(words) == true, item.detail ?? "")
        }
        XCTAssertEqual(row(.waiting, mine: false).state, .conflict)
    }
    func testSyncCentreIsFoundByJellySpace() {
        XCTAssertTrue(SettingMatch.results("jellyspace pending").contains { $0.target == .page(SettingRoute(page: .centre, section: nil)) })
    }
}
