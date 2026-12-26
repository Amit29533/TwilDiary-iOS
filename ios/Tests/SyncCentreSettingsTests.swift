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

    /// "Needs attention" stayed for good: it counted differences already deleted in Sync Centre (owner, 25 Dec 2026).
    func testOnlyDifferencesStillInSyncCentreNeedAttention() {
        var comparison = TraktComparison()
        comparison.ratingDifferences = [.init(title: "Call of the Night", detail: "Diary 10 · Simkl 9")]
        comparison.onlyInDiary = [.init(title: "Severance", detail: "S2 E1")]
        func cards(_ dismissed: Set<String>) -> [SyncCentreItem] {
            var found: [SyncCentreItem] = []
            SyncCentreItem.compared(comparison, tracker: .simkl, at: nil, dismissed: dismissed) { found.append($0); return true }
            return found
        }
        func keys(_ cards: [SyncCentreItem]) -> Set<String> { Set(cards.compactMap { if case .difference(let key)? = $0.removal { key } else { nil } }) }
        let all = cards([])
        XCTAssertEqual(Set(all.map(\.title)), ["Call of the Night", "Severance"])
        XCTAssertEqual(keys(all).count, 2)
        XCTAssertFalse(comparison.matches)
        XCTAssertTrue(cards(keys(all)).isEmpty, "all deleted: nothing is left to look at")
        // One that changed since is a new one.
        comparison.ratingDifferences = [.init(title: "Call of the Night", detail: "Diary 10 · Simkl 7")]
        XCTAssertEqual(cards(keys(all)).map(\.title), ["Call of the Night"])
        // The diary card stops at the first.
        var asked = 0
        XCTAssertFalse(SyncCentreItem.compared(comparison, tracker: .simkl, at: nil, dismissed: []) { _ in asked += 1; return false })
        XCTAssertEqual(asked, 1)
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
            ("simkl save activity", .tracker(.simkl), "Options"),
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

    // MARK: Swiped away

    func testLettingGoOfACard() {
        XCTAssertEqual(SwipeAway.end(offset: -20, velocity: 0, width: 370), .close)
        XCTAssertEqual(SwipeAway.end(offset: 60, velocity: 0, width: 370), .rest); XCTAssertEqual(SwipeAway.end(offset: -84, velocity: 0, width: 370), .rest)
        XCTAssertEqual(SwipeAway.end(offset: 130, velocity: 0, width: 370), .delete); XCTAssertEqual(SwipeAway.end(offset: -130, velocity: 0, width: 370), .delete)
        XCTAssertEqual(SwipeAway.end(offset: -60, velocity: -1_400, width: 370), .delete, "a flick")
        XCTAssertEqual(SwipeAway.end(offset: -60, velocity: 1_400, width: 370), .close, "flicked back")
        XCTAssertEqual(SwipeAway.end(offset: -20, velocity: -1_400, width: 370), .close, "a brush of the finger deletes nothing")
    }
    func testOnlyWhatStopsAnEditAsksFirst() {
        func row(_ removal: SyncCentreItem.Removal, _ state: EditState = .pending, action: String = "Rate") -> SyncCentreItem {
            SyncCentreItem(id: "a", service: "Simkl", title: "Severance", action: action, state: state, removal: removal)
        }
        let entry = SyncOutboxEntry(createdAt: "2026-12-24T09:00:00Z", mutation: .restoreTitle(titleId: "one", expectedVersion: 1), pendingProviders: [.mdblist])
        XCTAssertTrue(row(.write(.mdblist, .mirror(entry), failure: nil)).unsent); XCTAssertTrue(row(.write(.mdblist, .mirror(entry), failure: UUID()), .failed).unsent)
        XCTAssertTrue(row(.simkl("a")).unsent); XCTAssertTrue(row(.waitingAnime("a", nil)).unsent)
        for item in [row(.difference("a"), .conflict), row(.summary(.trakt, "a"), .failed), row(.notKeptAnime("a"), .failed), row(.simkl("a"), .conflict, action: "Check match")] { XCTAssertFalse(item.unsent, item.action) }
    }
    func testAReceiptAndADifferenceStayDeleted() {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: file.appendingPathExtension("receipts")) }
        let activity = SyncActivity(file: file)
        activity.completed("Trakt", "One", "Watch"); activity.completed("Trakt", "Two", "Watch")
        let two = activity.receipts[0].id
        XCTAssertTrue(activity.removeReceipt(two)); XCTAssertFalse(activity.removeReceipt(two))
        XCTAssertEqual(SyncActivity(file: file).receipts.map(\.title), ["One"])
        let before = UserDefaults.standard.stringArray(forKey: "syncCentre.dismissed")
        defer { UserDefaults.standard.set(before, forKey: "syncCentre.dismissed") }
        let difference = "simkl|Rating|" + UUID().uuidString
        XCTAssertTrue(activity.dismiss(difference)); XCTAssertFalse(activity.dismiss(difference))
        XCTAssertTrue(SyncActivity(file: file).dismissed.contains(difference), "The next comparison finds it again")
    }
    /// "a Single show creates 4-5 entries" (owner, 25 Dec 2026).
    func testOneChangeIsOneEntryHoweverManyTrackersItReached() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: file.appendingPathExtension("receipts")) }
        let activity = SyncActivity(file: file), start = Date(timeIntervalSince1970: 1_800_000_000)
        func send(_ tracker: String, _ title: String, _ action: String, _ minutes: Double) { activity.completed(tracker, title, action, at: start.addingTimeInterval(minutes * 60)) }
        // The owner's own five: one list change at three trackers, then two episodes.
        send("WeTrakr", "Stars", "Log watch", 0); send("WeTrakr", "Stars", "Log watch", 0.1); send("Trakt", "Stars", "Update watch", 1)
        send("Simkl", "Love", "List", 113); send("Trakt", "Love", "Update watchlist", 113.2); send("MDBList", "Love", "Update list", 114)
        XCTAssertEqual(activity.receipts.map(\.title), ["Love", "Stars"])
        XCTAssertEqual(activity.receipts[0].trackers.map(\.tracker), ["MDBList", "Trakt", "Simkl"]); XCTAssertEqual(activity.receipts[0].words, "List changed")
        XCTAssertEqual(activity.receipts[1].words, "2 watches", "Two at one tracker, not three for the two trackers"); XCTAssertEqual(activity.receipts[1].trackers.count, 2)
        // The same show later is another change, and comes first again.
        send("Trakt", "Stars", "Update rating", 200); XCTAssertEqual(activity.receipts.map(\.title), ["Stars", "Love", "Stars"]); XCTAssertEqual(activity.receipts[0].words, "Rated")
        XCTAssertEqual(SyncActivity(file: file).receipts, activity.receipts, "Kept as they are")
    }
    /// What an earlier version saved, one entry per tracker, is put together when it's read.
    func testEarlierEntriesAreJoined() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file.appendingPathExtension("receipts")) }
        func old(_ tracker: String, _ title: String, _ action: String, _ seconds: Double) -> [String: Any] { ["id": UUID().uuidString, "tracker": tracker, "title": title, "action": action, "at": seconds] }
        let saved = [old("MDBList", "Love", "Update title", 7_000), old("Trakt", "Love", "Update watchlist", 6_950), old("Simkl", "Love", "List", 6_940), old("AniList", "Frieren", "Update anime", 3_000), old("Trakt", "Love", "Log watch", 100)]
        try JSONSerialization.data(withJSONObject: saved).write(to: file.appendingPathExtension("receipts"))
        let read = SyncActivity(file: file).receipts
        XCTAssertEqual(read.map(\.title), ["Love", "Frieren", "Love"]); XCTAssertEqual(read.map(\.words), ["List changed", "Updated", "Watched"])
        XCTAssertEqual(read[0].sent.map(\.tracker), ["MDBList", "Trakt", "Simkl"]); XCTAssertEqual(read[0].at.timeIntervalSinceReferenceDate, 7_000)
    }
    func testAChangeInPlainWords() {
        func words(_ sent: [(String, String)]) -> String { SyncChange.words(sent.map { (tracker: $0.0, action: $0.1) }) }
        XCTAssertEqual(words([("MDBList", "Update title"), ("Trakt", "Update rating"), ("Simkl", "Rate")]), "Rated"); XCTAssertEqual(words([("Simkl", "Unrate")]), "Rating removed")
        XCTAssertEqual(words([("Trakt", "Log watch"), ("Trakt", "Update watchlist"), ("AniList", "Update anime")]), "Watched"); XCTAssertEqual(words([("Trakt", "Remove watch")]), "Watch removed"); XCTAssertEqual(words([("Simkl", "Unwatch")]), "Watch removed")
        XCTAssertEqual(words([("Trakt", "Log watch"), ("Trakt", "Log watch"), ("Simkl", "Rate")]), "2 watches, rated"); XCTAssertEqual(words([("MDBList", "Update title")]), "Updated"); XCTAssertEqual(words([]), "Updated")
        XCTAssertEqual(words([("Trakt", "Update favourite")]), "Favourite"); XCTAssertEqual(words([("MDBList", "Move to trash")]), "Moved to trash"); XCTAssertEqual(words([("MDBList", "Restore title")]), "Restored")
        // An edit to a title's details says which of them.
        func patch(score: Double? = nil, clear: Bool = false, status: String? = nil) -> String {
            SyncPayload.mirror(SyncOutboxEntry(createdAt: "2026-12-25T09:00:00Z", mutation: .patchTitle(titleId: "one", expectedVersion: nil, status: status, score: score, clearScore: clear, favorite: nil, queued: nil, notes: nil), pendingProviders: [.mdblist])).action
        }
        XCTAssertEqual(patch(score: 9), "Update rating"); XCTAssertEqual(patch(clear: true), "Remove rating"); XCTAssertEqual(patch(status: "watching"), "Update list"); XCTAssertEqual(patch(), "Update title")
    }
    func testWhatNeedsYouIsOneCardForATitle() {
        func item(_ id: String, _ service: String, _ title: String, _ removal: SyncCentreItem.Removal) -> SyncCentreItem { SyncCentreItem(id: id, service: service, title: title, action: "Rate", state: .failed, detail: "Title not found.", removal: removal) }
        let groups = SyncCentreGroup.make([item("1", "Simkl", "Oshi", .simkl("1")), item("2", "Trakt", "Dark", .difference("2")), item("3", "AniList", "Oshi", .difference("3"))], mark: "needs-")
        XCTAssertEqual(groups.map(\.title), ["Oshi", "Dark"]); XCTAssertEqual(groups.map { $0.items.count }, [2, 1]); XCTAssertEqual(groups.map(\.unsent), [true, false])
        XCTAssertEqual(groups[0].items[0].line, "Rated · Title not found.")
        XCTAssertEqual(SyncCentreItem(id: "4", service: "Simkl", title: "Oshi", action: "Last comparison \u{00B7} Rating", state: .conflict, detail: "Diary 10 · Simkl 9").line, "Rating · Diary 10 · Simkl 9")
        XCTAssertEqual(SyncCentreSummary(needs: 1, waiting: 4).title, "1 title needs you"); XCTAssertEqual(SyncCentreSummary(needs: 0, waiting: 2).title, "2 titles waiting to be sent"); XCTAssertEqual(SyncCentreSummary(needs: 0, waiting: 0).title, "Everything’s synced")
    }
    /// Clear all says what won't arrive, and where the change is undone for it.
    func testClearingWarnsAboutWhatIsntSent() {
        func item(_ service: String) -> SyncCentreItem { SyncCentreItem(id: service, service: service, title: "Oshi", action: "Rate", state: .pending, removal: .simkl(service)) }
        XCTAssertEqual(SyncCentreView.warning([item("Simkl")], holder: nil), "1 change hasn’t been sent yet. Cleared, it won’t reach Simkl. Your diary keeps it.")
        let two = SyncCentreView.warning([item("Trakt"), item("Simkl"), item("Trakt")], holder: "Trakt")
        XCTAssertTrue(two.hasPrefix("3 changes haven’t been sent yet.") && two.contains("Trakt or Simkl") && two.hasSuffix("Trakt holds your diary, so what it doesn’t get is undone at the next sync."), two)
        XCTAssertEqual(SyncCentreView.warning([item("JellySpace")], holder: "Trakt"), "1 JellySpace video won’t be added to your diary.")
    }
    func testClearingManyDifferencesAtOnceKeepsThemAllAway() {
        let before = UserDefaults.standard.stringArray(forKey: "syncCentre.dismissed")
        defer { UserDefaults.standard.set(before, forKey: "syncCentre.dismissed") }
        let activity = SyncActivity(file: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)), many = (0..<2_500).map { "simkl|Rating|many\($0)" }
        XCTAssertTrue(activity.dismiss(many)); XCTAssertFalse(activity.dismiss(many)); XCTAssertTrue(Set(many).isSubset(of: Set(activity.dismissed)), "None comes straight back")
    }
    func testAnOldSummaryIsDeletedByItself() {
        let key = "deadLetters.mdblist", before = UserDefaults.standard.stringArray(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(["one", "two"], forKey: key)
        XCTAssertTrue(DeadLetters.remove(.mdblist, legacy: "one")); XCTAssertFalse(DeadLetters.remove(.mdblist, legacy: "one"))
        XCTAssertEqual(DeadLetters.legacy(.mdblist), ["two"])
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
