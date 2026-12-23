import XCTest
import TwilDiaryCore
@testable import TwilDiary

@MainActor final class SyncCentreSettingsTests: XCTestCase {
    func testTMDBConnectionNeedsSuccessfulConfiguration() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/configuration"))
        let ok = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        let rejected = HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil)
        let valid = Data(#"{"images":{}}"#.utf8)
        XCTAssertNoThrow(try TMDBDirect.validateConfiguration(valid, ok))
        XCTAssertThrowsError(try TMDBDirect.validateConfiguration(valid, rejected))
        XCTAssertThrowsError(try TMDBDirect.validateConfiguration(Data("{}".utf8), ok))
        XCTAssertThrowsError(try TMDBDirect.validateConfiguration(Data(#"{"images":null}"#.utf8), ok))
    }

    func testLayoutSearchAnchorsAndIndependentRotation() {
        XCTAssertEqual(SettingMatch.results("Highest rated movies").first?.layoutID, "customise-explore-ratedMovies")
        XCTAssertEqual(SettingMatch.results("Auto-rotate carousel").first?.layoutID, "customise-home-rotation")
        XCTAssertEqual(SettingMatch.results("Auto-rotate featured picks").first?.layoutID, "customise-explore-rotation")
        XCTAssertNotEqual(ExploreRow.rotationKey, ContinueCarouselPolicy.automaticKey)
    }
    func testSearchAcrossNestedPages() {
        let queries: [(String, SettingPage, String?)] = [
            ("  SYNC center  ", .centre, nil),
            ("automatic backups", .backup, "Backup"),
            ("skip intro", .player(.skipping), "Intros, recaps and credits"),
            ("mpv zoom", .player(.engines), "mpv"),
            ("subtitle delay", .player(.subtitles), "Timing"),
            ("trakt instant", .tracker(.trakt), "Options"),
            ("send edits mdblist", .mirror(.mdblist), "Options"),
            ("wetrakr limits", .limits(.wetrakr), nil),
            ("simkl save activity", .tracker(.simkl), nil),
            ("anilist private", .anime, "Options")
        ]
        for (query, page, section) in queries {
            let first = SettingMatch.results(query).first
            let target = SettingMatch.Target.page(SettingRoute(page: page, section: section, setting: section == nil ? nil : first?.title))
            XCTAssertEqual(first?.target, target, query)
        }
        XCTAssertEqual(SettingMatch.results("chromecast").map(\.title), ["Cast"])
        XCTAssertEqual(SettingMatch.results("air play").first?.title, "AirPlay")
        XCTAssertEqual(SettingMatch.results("Hidé spoilers").first?.target, .root)
        XCTAssertTrue(SettingMatch.results("  ").isEmpty)
        XCTAssertTrue(SettingMatch.results("zzzzunrelated").isEmpty)
        let catalogue = SettingMatch.catalogue
        XCTAssertEqual(Set(catalogue.map(\.id)).count, catalogue.count)
        for page in JellySettingsPage.allCases {
            XCTAssertTrue(catalogue.contains { $0.target == .page(SettingRoute(page: .player(page), section: nil)) })
        }
    }

    func testProviderFailuresDoNotLeakToAnotherDestination() throws {
        let entry = SyncOutboxEntry(createdAt: "2026-12-17T12:00:00Z",
                                    mutation: .restoreTitle(titleId: "one", expectedVersion: 1),
                                    pendingProviders: [.trakt, .mdblist])
        var queue = SyncOutboxQueue(entries: [entry])
        queue.recordFailure(entryID: entry.id, error: "Busy", provider: .trakt)
        queue.recordFailure(entryID: entry.id, error: "Missing", provider: .mdblist)
        queue.acknowledge(entryID: entry.id, provider: .trakt)
        let restored = try JSONDecoder().decode(SyncOutboxQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertTrue(restored.pending(for: .trakt).isEmpty)
        let remaining = try XCTUnwrap(restored.pending(for: .mdblist).first)
        XCTAssertEqual(remaining.providerErrors, ["mdblist": "Missing"])
        XCTAssertEqual(remaining.providerAttempts, ["mdblist": 1])
    }

    func testSingleSimklRetryHonoursEarlierJobsAndBackoff() {
        let now = Date()
        var first = SimklJob(kind: .watch, tmdb: 1, movie: false, name: "First")
        first.notBefore = now.addingTimeInterval(60)
        let second = SimklJob(kind: .unwatch, tmdb: 1, movie: false, name: "First")
        let other = SimklJob(kind: .watch, tmdb: 2, movie: true, name: "Other")
        let queue = SimklQueue(jobs: [first, second, other])
        XCTAssertTrue(queue.batch(now: now, only: first.id).isEmpty)
        XCTAssertTrue(queue.batch(now: now, only: second.id).isEmpty)
        XCTAssertEqual(queue.batch(now: now, only: other.id), [other])
        XCTAssertEqual(queue.batch(now: now.addingTimeInterval(61), only: first.id), [first])
        XCTAssertTrue(queue.batch(now: now, only: "gone").isEmpty)
    }

    func testRecoveryRetainsIdentityAndPartialReceipts() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: file.appendingPathExtension("receipts"))
        }
        let activity = SyncActivity(file: file)
        var entry = SyncOutboxEntry(createdAt: "2026-12-17T12:00:00Z",
                                    mutation: .restoreTitle(titleId: "one", expectedVersion: 1),
                                    pendingProviders: [.trakt, .wetrakr])
        entry.destinations = ["trakt": "original"]
        entry.confirmedActions = ["trakt:rating"]
        entry.uncertainActions = ["trakt:history"]
        let failure = FailedSyncEdit(id: UUID(), provider: .trakt, destination: "original", payload: .mirror(entry),
                                     title: "Title", reason: "Refused", at: Date(timeIntervalSince1970: 10))
        activity.record(failure)
        activity.record(failure)
        XCTAssertNil(activity.storageError)
        let restored = SyncActivity(file: file)
        XCTAssertEqual(restored.failed, [failure])
        restored.remove(failure.id)
        XCTAssertTrue(SyncActivity(file: file).failed.isEmpty)
        for number in 0...100 { activity.completed("Trakt", String(number), "Watch") }
        XCTAssertEqual(activity.receipts.count, 100)
        XCTAssertEqual(activity.receipts.first?.title, "100")
        let reopened = SyncActivity(file: file)
        XCTAssertEqual(reopened.receipts.map(\.id), activity.receipts.map(\.id))
        reopened.clear()
        XCTAssertTrue(SyncActivity(file: file).receipts.isEmpty)
    }

    func testFailureArchiveKeepsEveryUnresolvedEditAndReportsStorageFailure() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let archive = SyncActivity(file: file)
        func item(_ id: Int) -> FailedSyncEdit {
            let entry = SyncOutboxEntry(operationId: "op-\(id)", createdAt: "2026-12-17T12:00:00Z",
                                        mutation: .restoreTitle(titleId: String(id), expectedVersion: 1), pendingProviders: [.trakt])
            return FailedSyncEdit(id: UUID(), provider: .trakt, destination: "owner", payload: .mirror(entry),
                                  title: String(id), reason: "Refused", at: .now)
        }
        for index in 0...50 { XCTAssertTrue(archive.record(item(index))) }
        XCTAssertEqual(SyncActivity(file: file).failed.count, 51)
        let blocked = SyncActivity(file: file.appending(path: "cannot-write-inside-a-file"))
        XCTAssertFalse(blocked.record(item(52)))
        XCTAssertNotNil(blocked.storageError)
        XCTAssertTrue(blocked.failed.isEmpty)
    }

    func testConcurrentDriveEditsJoinAdditionsAndRespectDeletions() throws {
        let now = Date(timeIntervalSince1970: 500)
        func person(_ id: Int) -> Favourite {
            Favourite(kind: .cast, ref: id, name: String(id), image: nil, subtitle: nil, savedAt: now)
        }
        let prior = PhoneExtras.PriorLists(locations: [], favourites: [person(1)], trash: [])
        func version(_ ids: [Int]) -> PhoneExtras.DriveCopy {
            PhoneExtras.DriveCopy(entries: [:], locations: [], favourites: ids.map(person), trash: [],
                                  changed: ["favourites": now], parents: ["original"], priorLists: prior)
        }
        for copies in [[version([1, 2]), version([3])], [version([3]), version([1, 2])]] {
            let merged = try XCTUnwrap(PhoneExtras.combinedVersions(copies, now: now))
            XCTAssertEqual(Set(merged.favourites.map(\.ref)), [2, 3])
            XCTAssertGreaterThan(try XCTUnwrap(merged.changed["favourites"]), now)
        }
    }

    func testOlderTrackerWritesRequireExplicitBinding() throws {
        let data = Data(#"{"path":"/sync/history","body":"e30="}"#.utf8)
        var write = try JSONDecoder().decode(TrackerPreviewStore.PendingWrite.self, from: data)
        XCTAssertFalse(write.belongs(to: nil))
        XCTAssertFalse(write.belongs(to: "new"))
        write.destination = "original"
        XCTAssertFalse(write.belongs(to: "new"))
        XCTAssertTrue(write.belongs(to: "original"))
    }

    func testConditionalSearchShowsPrerequisites() {
        XCTAssertEqual(SettingMatch.results("Countdown").first?.requirement, "Requires Play next episode")
        XCTAssertEqual(SettingMatch.results("Box opacity").first?.requirement, "Requires Box behind the text")
    }

    func testAccountConflictTakesPriorityOverPreviousError() {
        XCTAssertEqual(SyncCentreItem.state(conflict: true, error: "Offline"), .conflict)
        XCTAssertEqual(SyncCentreItem.state(conflict: false, error: nil), .pending)
        XCTAssertEqual(SyncCentreItem.state(conflict: false, error: "Missing"), .failed)
        let write = TraktDirectStore.PendingWrite(path: "/sync/history", body: Data(), owner: "original")
        XCTAssertFalse(write.belongs(to: "another", previous: "original"))
    }
}
