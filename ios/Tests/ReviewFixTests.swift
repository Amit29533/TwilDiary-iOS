import XCTest
import os
import TwilDiaryCore
import WebKit
@testable import TwilDiary

/// What two outside reviews found on 24 December 2026, each with what would show it again.
@MainActor final class ReviewFixTests: XCTestCase {
    private var folder: URL!
    private var kept: [String: Any?] = [:]
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "review-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for key in ["trackers.pendingWrites", "trakt.pendingWrites"] { kept[key] = UserDefaults.standard.object(forKey: key) }
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        for (key, value) in kept { UserDefaults.standard.set(value, forKey: key) }
        window?.isHidden = true; window = nil
    }
    private func item(_ fields: [String: Any]) throws -> JellyfinClient.Item {
        try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": "x", "Type": "Movie"].merging(fields) { $1 }))
    }
    private func library() -> TraktLibrary {
        var library = TraktLibrary(fetchedAt: "2026-12-24T09:00:00Z")
        library.activities = TraktActivities(all: "now", stamps: ["ratings": "now"])
        return library
    }

    // MARK: Deleting in Sync Centre

    /// The service's copy is read whole after one is deleted, also by an app closed before that read.
    func testADeletedTrackerEditIsForgottenAcrossLaunches() async throws {
        let write = TrackerPreviewStore.PendingWrite(id: "one", path: "/sync/ratings", body: Data("{}".utf8))
        UserDefaults.standard.set(try JSONEncoder().encode(["mdblist": [write]]), forKey: "trackers.pendingWrites")
        try JSONEncoder().encode(library()).write(to: folder.appending(path: "mdblist.json"))
        let store = TrackerPreviewStore(folder: folder)
        XCTAssertNotNil(store.libraries[.mdblist]?.activities)
        // Tried again since you were asked: still the same edit.
        var asked = write; asked.attempts = 3; asked.lastError = "Busy"
        XCTAssertEqual(store.drop(.mdblist, asked), .deleted); XCTAssertEqual(store.drop(.mdblist, asked), .gone)
        await BackgroundFiles.finish()
        let next = TrackerPreviewStore(folder: folder)
        XCTAssertNotNil(next.libraries[.mdblist]); XCTAssertNil(next.libraries[.mdblist]?.activities, "everything is read again")
        XCTAssertTrue((next.pending[.mdblist] ?? []).isEmpty)
    }
    func testADeletedTraktEditIsFoundByItsNameAndNotWhenItChanged() async throws {
        let write = TraktDirectStore.PendingWrite(id: "one", path: "/sync/ratings", body: Data("{}".utf8))
        UserDefaults.standard.set(try JSONEncoder().encode([write]), forKey: "trakt.pendingWrites")
        let store = TraktDirectStore(file: folder.appending(path: "trakt.json"))
        let other = TraktDirectStore.PendingWrite(id: "one", path: "/sync/ratings", body: Data(#"{"movies":[]}"#.utf8))
        XCTAssertEqual(store.drop(other), .changed); XCTAssertEqual(store.pending.count, 1)
        var asked = write; asked.attempts = 2
        XCTAssertEqual(store.drop(asked), .deleted); XCTAssertTrue(store.pending.isEmpty); XCTAssertEqual(store.drop(asked), .gone)
    }
    /// One being put in the diary stays until that's over: it was added all the same, or came back.
    func testAWatchOnItsWayToTheDiaryIsNotDeleted() {
        let file = folder.appending(path: "finishes.json"), queue = JellyDiaryQueue(file: file)
        let watch = JellyFinish(item: "a", owner: "me", at: Date(timeIntervalSince1970: 1_800_000_000), label: "Severance · S1 E1")
        queue.keep(watch, state: .waiting, reason: "", counted: false)
        queue.begin(watch)
        XCTAssertEqual(queue.delete(watch), .sending); XCTAssertEqual(queue.entries.count, 1)
        queue.end(watch)
        XCTAssertEqual(queue.delete(watch), .deleted); XCTAssertEqual(queue.delete(watch), .gone)
        XCTAssertTrue(JellyDiaryQueue(file: file).entries.isEmpty)
        XCTAssertNil(SyncDeletion.deleted.notice("A")); XCTAssertNil(SyncDeletion.gone.notice("A"))
        XCTAssertEqual(Set([SyncDeletion.sending, .changed, .unsaved].map { $0.notice("A") }).count, 3, "each says what happened")
    }
    /// A list that can't be saved keeps its entry, on screen as on the iPhone.
    func testNothingIsDeletedThatCannotBeSaved() throws {
        let blocked = folder.appending(path: "a-file"); try Data().write(to: blocked)
        let queue = JellyDiaryQueue(file: blocked.appending(path: "finishes.json"))
        let watch = JellyFinish(item: "a", owner: "me", at: Date(timeIntervalSince1970: 1_800_000_000))
        queue.keep(watch, state: .waiting, reason: "", counted: false)
        XCTAssertEqual(queue.delete(watch), .unsaved); XCTAssertEqual(queue.entries, [watch].map { var entry = $0; entry.state = .waiting; entry.reason = ""; return entry })
    }
    func testAnAnimeTitleEditedAgainIsStillSent() {
        let sync = AniListSync.shared, key = "tv:999999999"
        sync.waitForTesting(key)
        let asked = sync.revision(key)
        sync.waitForTesting(key)
        XCTAssertEqual(sync.drop(waiting: key, revision: asked), .changed); XCTAssertTrue(sync.waiting.contains(key))
        XCTAssertEqual(sync.drop(waiting: key, revision: sync.revision(key)), .deleted); XCTAssertFalse(sync.waiting.contains(key))
        XCTAssertEqual(sync.drop(waiting: key, revision: nil), .gone)
        sync.waitForTesting(key); XCTAssertTrue(sync.waiting.contains(key), "a new edit brings it back")
        _ = sync.drop(waiting: key, revision: sync.revision(key))
    }

    // MARK: Downloads

    func testDownloadsOfTwoServersAreKeptApart() throws {
        var home = JellyDownload(item: try item(["Id": "same", "Type": "Episode", "SeriesId": "show", "SeriesName": "Dark", "Name": "Part 1"]), place: "http://home", file: "same.mkv")
        home.state = .done; home.bytes = 5; home.total = 5
        XCTAssertNil(JellyDownloads.freeKey("other", place: "http://away", in: [home]), "its own id when it's free")
        let key = try XCTUnwrap(JellyDownloads.freeKey("same", place: "http://away", in: [home])); XCTAssertNotEqual(key, "same")
        var away = home; away.place = "http://away"; away.key = key
        let list = [home, away], both: (String) -> Bool = { _ in true }
        XCTAssertEqual(JellyDownloads.find("same", at: "http://away", in: list, known: both)?.id, key)
        XCTAssertEqual(JellyDownloads.find("same", at: "http://home", in: list, known: both)?.id, "same")
        XCTAssertNil(JellyDownloads.find("same", at: "http://third", in: list, known: both), "another server's file isn't this one's")
        XCTAssertEqual(JellyDownloads.find("same", at: "http://new", in: [home]) { $0 != "http://home" }?.id, "same", "its server's address changed: still yours")
        let titles = JellyDownloadTitle.all(list)
        XCTAssertEqual(titles.count, 2, "a poster for each server's"); XCTAssertEqual(titles.map(\.entries.count), [1, 1]); XCTAssertEqual(Set(titles.map(\.mark)), ["show-show"])
        let saved = try JSONDecoder().decode([JellyDownload].self, from: JSONEncoder().encode(list)); XCTAssertEqual(saved.map(\.id), ["same", key])
    }
    /// Put away as the app opened, then iOS says the same one has finished: the video stays.
    func testAFinishedDownloadIsNotDeletedByTheSecondWordOfIt() throws {
        let staged = folder.appending(path: "a.try.part"), video = folder.appending(path: "a.mkv")
        try Data("new".utf8).write(to: staged); try Data("old".utf8).write(to: video)
        try JellyDownloads.putAway(staged, at: video)
        XCTAssertEqual(try Data(contentsOf: video), Data("new".utf8)); XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
        try JellyDownloads.putAway(staged, at: video)
        XCTAssertEqual(try Data(contentsOf: video), Data("new".utf8), "still there")
        try FileManager.default.removeItem(at: video)
        XCTAssertThrowsError(try JellyDownloads.putAway(staged, at: video), "neither there: it says so")
    }
    func testATransferKnowsWhichDownloadItWasFor() throws {
        let parts = try XCTUnwrap(JellyDownloads.taskParts(JellyDownloads.taskName("a", file: "a.mkv", attempt: "try")))
        XCTAssertEqual(parts.id, "a"); XCTAssertEqual(parts.file, "a.mkv"); XCTAssertEqual(parts.attempt, "try")
        let before = try XCTUnwrap(JellyDownloads.taskParts("a|a.mkv")); XCTAssertNil(before.attempt, "one begun by the last version")
        XCTAssertNil(JellyDownloads.taskParts("a"))
        XCTAssertNotEqual(JellyDownloads.staged("a", "one"), JellyDownloads.staged("a", "two"))
    }
    func testEachJellyfinUsersWatchIsOwed() {
        func owed(_ user: String, _ at: Double) -> JellyDownloads.Owed { .init(item: "a", place: "http://home", user: user, at: Date(timeIntervalSince1970: at)) }
        let both = JellyDownloads.owing(owed("two", 2), with: [owed("one", 1)])
        XCTAssertEqual(both.map(\.user), ["one", "two"]); XCTAssertEqual(JellyDownloads.owing(owed("one", 3), with: both).map(\.user), ["two", "one"])
    }
    /// Your place is on the iPhone the moment you leave, before the server has answered (or can't).
    func testYourPlaceIsKeptBeforeTheServerAnswers() async throws {
        let client = JellyfinClient(base: try XCTUnwrap(URL(string: "http://127.0.0.1:9")), key: "k"), id = UUID().uuidString, session = JellyPlaybackWrites()
        defer { JellyPlaybackWrites.clearBookmark(client, id, "me") }
        session.save(client, id: id, user: "me", position: 61, duration: 100)
        XCTAssertEqual(JellyPlaybackWrites.kept(client, id, "me")?.seconds, 61)
        await JellyPlaybackWrites.drain(id)
        let mine = try XCTUnwrap(JellyPlaybackWrites.kept(client, id, "me")); XCTAssertEqual(mine.seconds, 61, "and stays while the server hasn't got it")
        JellyPlaybackWrites.clearBookmark(client, id, "me", from: mine.at.addingTimeInterval(-5)); XCTAssertNotNil(JellyPlaybackWrites.kept(client, id, "me"), "an older save's answer leaves a newer place")
        JellyPlaybackWrites.clearBookmark(client, id, "me", from: mine.at); XCTAssertNil(JellyPlaybackWrites.kept(client, id, "me"))
    }

    // MARK: Saving

    func testASaveAskedForWhileOthersAreFinishedIsWaitedForToo() async throws {
        let first = folder.appending(path: "first.json"), second = folder.appending(path: "second.json")
        BackgroundFiles.save(["one"], to: first)
        let finishing = Task { await BackgroundFiles.finish() }
        try await Task.sleep(for: .milliseconds(120))
        BackgroundFiles.save(["two"], to: second)
        await finishing.value
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    // MARK: The web player

    private var window: UIWindow?
    /// Ready only when told to; says what it was asked.
    private static let page = """
    <html><body><script>
    var asked=[],turn=0;function send(m){m.n=turn;window.webkit.messageHandlers.cines.postMessage(m)}
    var player={loadVideoById:function(v,s){asked.push('load '+v)},playVideo:function(){asked.push('play')},pauseVideo:function(){asked.push('pause')},
      stopVideo:function(){asked.push('stop')},seekTo:function(){asked.push('seek')},mute:function(){asked.push('mute')},unMute:function(){asked.push('unmute')},setPlaybackRate:function(){}};
    </script></body></html>
    """
    private func player() throws -> CinesPlayer {
        let player = CinesPlayer(); player.patience = [60]; player.page = { Self.page }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        player.web.frame = CGRect(x: 0, y: 0, width: 320, height: 180); window.addSubview(player.web); window.isHidden = false
        self.window = window
        return player
    }
    /// Runs in the page, once it's there, and gives what it sends time to arrive.
    private func page(_ player: CinesPlayer, _ script: String) async throws -> String {
        for _ in 0..<300 { if (try? await player.web.evaluateJavaScript("typeof player") as? String) == "object" { break }; try await Task.sleep(for: .milliseconds(100)) }
        _ = try? await player.web.evaluateJavaScript(script + ";0")
        try await Task.sleep(for: .milliseconds(250))
        return (try await player.web.evaluateJavaScript("asked.join()") as? String) ?? ""
    }
    /// Left before YouTube was ready: nothing starts, or is heard, until you're back.
    func testAClipLeftBeforeItStartedStaysSilent() async throws {
        let player = try player()
        player.muted = false; player.play("aqz-KE-bpKQ"); player.leave()
        let away = try await page(player, "send({e:'ready'})"); XCTAssertEqual(away, "", "nothing asked for while it's out of sight")
        player.back()
        let back = try await page(player, "0"); XCTAssertTrue(back.hasPrefix("load aqz-KE-bpKQ"), back)
        // One that starts after you've left is paused, not turned up.
        player.unmutesOnStart = true; player.muted = true; player.leave()
        let late = try await page(player, "asked=[];send({e:'state',v:1})"); XCTAssertEqual(late, "pause"); XCTAssertTrue(player.muted)
        let ended = try await page(player, "asked=[];send({e:'state',v:0})"); XCTAssertEqual(ended, "", "it doesn't start again out of sight")
        player.stop()
    }
    /// What the page still says of the clip before doesn't touch the next.
    func testALateErrorDoesNotBlockTheNextClip() async throws {
        let player = try player()
        player.play("aaaaaaaaaaa"); _ = try await page(player, "send({e:'ready'})")
        player.play("bbbbbbbbbbb")
        _ = try await page(player, "window.webkit.messageHandlers.cines.postMessage({e:'error',v:150,n:1})")
        XCTAssertTrue(player.refused.isEmpty, "\(player.refused)")
        _ = try await page(player, "send({e:'error',v:150})"); XCTAssertEqual(player.refused, ["bbbbbbbbbbb"])
        player.stop()
        _ = try await page(player, "send({e:'state',v:1})"); XCTAssertFalse(player.playing, "stopped, it says no more")
    }
    /// Dragged to the end isn't watched to the end.
    func testADragAlongTheBarIsNotWatching() async throws {
        let player = try player()
        player.play("aqz-KE-bpKQ"); _ = try await page(player, "send({e:'ready'})")
        _ = try await page(player, "send({e:'state',v:1});for(var t=0.4;t<=2.01;t+=0.4)send({e:'time',t:t,d:100})")
        XCTAssertEqual(player.watched, 0.02, accuracy: 0.002)
        player.seek(to: 0.95)
        _ = try await page(player, "send({e:'time',t:95.4,d:100});send({e:'time',t:95.8,d:100})")
        XCTAssertEqual(player.progress, 0.958, accuracy: 0.001); XCTAssertLessThan(player.watched, 0.04)
        player.stop()
    }
}

/// Simkl's queue, changed while one of its edits is looked up another way.
@MainActor final class SimklQueueChangeTests: XCTestCase {
    private final class Stub: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var answer: @Sendable (String, String) -> String = { _, _ in "{}" }
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4_096)
                while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(contentsOf: buffer[0..<read]) }
            } else { body = request.httpBody ?? Data() }
            guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:]) else { return }
            let text = Self.answer(url.path(), String(decoding: body, as: UTF8.self))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8)); client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }
    @MainActor private final class MemorySession: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    @MainActor private final class Hook { var act: () -> Void = {} }
    private var aside: URL?
    override func setUp() async throws {
        let folder = SimklStorage.folder
        if FileManager.default.fileExists(atPath: folder.path) {
            let away = folder.deletingLastPathComponent().appending(path: "SimklAddOn-" + UUID().uuidString)
            try FileManager.default.moveItem(at: folder, to: away); aside = away
        }
        SimklStorage.save(Dictionary(uniqueKeysWithValues: (1...3).map { ("movie:\($0)", SimklExternalIDs(imdb: nil, tvdb: nil)) }), "external.json")
        SimklStorage.save(Dictionary(uniqueKeysWithValues: (1...3).map { ("movie:\($0)", SimklMirror.SimklMatchRecord(match: .init(simkl: 100 + $0, kind: "movie"), at: .now)) }), "titles.json")
    }
    override func tearDown() async throws {
        Stub.answer = { _, _ in "{}" }
        try? FileManager.default.removeItem(at: SimklStorage.folder)
        if let aside { try FileManager.default.moveItem(at: aside, to: SimklStorage.folder) }
    }
    private func rate(_ tmdb: Int, waits: Bool = false) -> SimklJob {
        var job = SimklJob(kind: .rate, tmdb: tmdb, movie: true, name: "Film \(tmdb)", rating: 8); job.anime = true
        if waits { job.notBefore = Date.now.addingTimeInterval(9_000) }
        return job
    }
    /// The first edit is deleted while the second is being looked for: the second is placed, the third isn't
    /// touched. (Its number in the queue was kept across the wait, and was the third's by then, or nobody's.)
    func testAnEditDeletedDuringALookUpLeavesTheOthersRight() async throws {
        for trailing in [true, false] {
            let jobs = [rate(1, waits: true), rate(2)] + (trailing ? [rate(3, waits: true)] : [])
            SimklStorage.save(SimklQueue(jobs: jobs), "queue.json")
            let store = DiaryStore(sessionStorage: MemorySession(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
            var config = ExternalProviderConfig(provider: .simkl)
            config.clientId = "test"; config.accessToken = "test"; config.enabled = true; config.connection = .signIn
            XCTAssertTrue(store.updateProviderConfig(config))
            let mirror = SimklMirror(), hook = Hook(), session = URLSessionConfiguration.ephemeral; session.protocolClasses = [Stub.self]
            mirror.session = URLSession(configuration: session)
            hook.act = { [weak mirror] in XCTAssertEqual(mirror?.drop(jobs[0].id), .deleted) }
            let refused = OSAllocatedUnfairLock(initialState: true)
            Stub.answer = { path, _ in
                if path.contains("/search/anime") {
                    DispatchQueue.main.sync { MainActor.assumeIsolated { hook.act(); hook.act = {} } }
                    return #"[{"title":"Film 2","ids":{"simkl_id":555}}]"#
                }
                if path.contains("/anime/episodes") { return "[]" }
                if path.contains("/sync/ratings"), refused.withLock({ first in let was = first; first = false; return was }) { return #"{"not_found":{"movies":[{"ids":{"tmdb":2}}]}}"# }
                return "{}"
            }
            await mirror.resume(store: store, only: jobs[1].id)
            XCTAssertEqual(mirror.queue.jobs.map(\.tmdb), trailing ? [3] : [], "the second went, placed as the anime it is")
            XCTAssertNil(mirror.queue.jobs.first?.entry, "the third's own place is untouched"); XCTAssertTrue(mirror.notKept.isEmpty)
        }
    }
}
