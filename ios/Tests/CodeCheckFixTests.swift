import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// A pretend Jellyfin and TMDB: any film, and any show with a season of three episodes.
private final class ShelfStub: URLProtocol, @unchecked Sendable {
    static let server = "http://192.0.2.10:8096"
    override class func canInit(with request: URLRequest) -> Bool { ["192.0.2.10", "api.themoviedb.org"].contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        let parts = url.path().split(separator: "/").map(String.init)
        let id = parts.count > 2 ? parts[2] : ""
        let body: String? = switch (parts.dropFirst().first ?? parts.first ?? "", parts.count) {
        case ("movie", 3): #"{"id":\#(id),"title":"The Long Tide","release_date":"2021-05-01","overview":"","poster_path":"/t.jpg","genres":[{"id":18,"name":"Drama"}],"runtime":110}"#
        case ("tv", 3): #"{"id":\#(id),"name":"Harbour Lights","first_air_date":"2022-01-01","overview":"","poster_path":"/h.jpg","genres":[{"id":18,"name":"Drama"}],"seasons":[{"season_number":1,"name":"Season 1","episode_count":3}]}"#
        case ("tv", 5): #"{"season_number":1,"episodes":[{"episode_number":1,"name":"One","air_date":"2022-01-01"},{"episode_number":2,"name":"Two","air_date":"2022-01-08"},{"episode_number":3,"name":"Three","air_date":"2022-01-15"}]}"#
        // (The show's own id there is its TMDB one, after "show-".)
        case ("Items", 1): Self.show(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "Ids" }?.value ?? "")
        default: nil
        }
        guard let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "{}").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    private static func show(_ id: String) -> String {
        #"{"Items":[{"Id":"\#(id)","Type":"Series","Name":"Harbour Lights","ProviderIds":{"Tmdb":"\#(id.dropFirst(5))"}}],"TotalRecordCount":1}"#
    }
}
/// A service that's down: edits for it stay waiting.
private final class DownStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}
/// Edits waiting in a file that can't be read while the iPhone is locked.
private final class LockedOutbox: SyncOutboxStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: SyncOutboxQueue, shut = true, count = 0
    init(_ queue: SyncOutboxQueue) { kept = queue }
    func unlock() { lock.withLock { shut = false } }
    var saved: SyncOutboxQueue { lock.withLock { kept } }
    var saves: Int { lock.withLock { count } }
    func load(scope: String) throws -> SyncOutboxQueue { try lock.withLock { if shut { throw CocoaError(.fileReadNoPermission) }; return kept } }
    func save(_ queue: SyncOutboxQueue, scope: String) throws { lock.withLock { kept = queue; count += 1 } }
    func removeAll() throws { lock.withLock { kept = SyncOutboxQueue() } }
}

/// The problems found by reading the whole app on 24 December 2026.
@MainActor final class CodeCheckFixTests: XCTestCase {
    @MainActor private final class MemorySessionStorage: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    private var folder: URL!
    /// New each time: the diary on this phone stays on the simulator between runs.
    private let tmdb = Int.random(in: 900_000_000...999_999_999)
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "code-check-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        TraktDirectStore.shared.useLocal(false)
        for tracker in [MainTracker.mdblist, .wetrakr] { TrackerPreviewStore.shared.seedForTesting(tracker, nil) }
        UserDefaults.standard.set("server", forKey: DiaryStore.diarySourceKey); UserDefaults.standard.removeObject(forKey: DiaryStore.phoneOnlyKey)
    }
    private func item(_ fields: [String: Any]) throws -> JellyfinClient.Item {
        try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    /// The iPhone locked (true) or unlocked, as far as this file can tell.
    private func hide(_ url: URL, _ hidden: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: hidden ? 0o000 : 0o644], ofItemAtPath: url.path)
    }

    // MARK: Started while the iPhone was locked

    func testEditsWaitingAreNeverSavedOverWhenTheyCouldNotBeRead() async throws {
        func edit(_ id: String) -> OptimisticMutation {
            .patchTitle(titleId: id, expectedVersion: 1, status: nil, score: 8, clearScore: false, favorite: nil, queued: nil, notes: nil)
        }
        let before = SyncOutboxEntry(id: "before", operationId: "before", createdAt: "2026-12-24T09:00:00Z", mutation: edit("movie:1"), pendingProviders: [.mdblist])
        let outbox = LockedOutbox(SyncOutboxQueue(entries: [before]))
        let down = URLSessionConfiguration.ephemeral; down.protocolClasses = [DownStub.self]
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: outbox, providerSettingsStore: MemoryProviderSettingsStore(),
                               directClient: DirectProviderClient(session: URLSession(configuration: down)))
        store.enterPhoneOnlyForTesting()
        store.loadPhoneOutbox()
        XCTAssertTrue(store.outboxUnread, "waiting edits that can't be read aren't an empty list")
        var config = ExternalProviderConfig(provider: .mdblist)
        config.apiKey = "test"; config.enabled = true
        XCTAssertTrue(store.updateProviderConfig(config))
        store.recordDirectProviderMutation(edit("movie:2"), operationId: "meanwhile")
        XCTAssertEqual(store.outbox.entries.map(\.operationId), ["meanwhile"])
        XCTAssertEqual(outbox.saves, 0); XCTAssertEqual(outbox.saved.entries.map(\.id), ["before"], "what was waiting is still there")
        outbox.unlock()
        store.joinOutbox()
        XCTAssertFalse(store.outboxUnread)
        XCTAssertEqual(store.outbox.entries.map(\.operationId), ["before", "meanwhile"])
        XCTAssertEqual(outbox.saved.entries.map(\.operationId), ["before", "meanwhile"], "both are kept, the older first")
    }

    /// Swiped out of Sync Centre: the edit leaves one service's list, and still goes to the others.
    func testAnEditDeletedForOneServiceStillGoesToTheOthers() throws {
        let entry = SyncOutboxEntry(id: "edit", operationId: "edit", createdAt: "2026-12-24T09:00:00Z", mutation: .restoreTitle(titleId: "movie:1", expectedVersion: 1), pendingProviders: [.mdblist, .wetrakr])
        let outbox = LockedOutbox(SyncOutboxQueue(entries: [entry])); outbox.unlock()
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: outbox, providerSettingsStore: MemoryProviderSettingsStore())
        store.enterPhoneOnlyForTesting(); store.loadPhoneOutbox()
        XCTAssertEqual(store.dropMirror(entry, provider: .mdblist), .deleted); XCTAssertEqual(store.dropMirror(entry, provider: .mdblist), .gone)
        // Another change joined it while you were asked: that one still goes.
        var asked = entry; asked.mutation = .restoreTitle(titleId: "movie:1", expectedVersion: 9)
        XCTAssertEqual(store.dropMirror(asked, provider: .wetrakr), .changed)
        XCTAssertTrue(store.outbox.pending(for: .mdblist).isEmpty); XCTAssertEqual(store.outbox.pending(for: .wetrakr).map(\.id), ["edit"])
        XCTAssertTrue(outbox.saved.pending(for: .mdblist).isEmpty, "Saved, so it doesn't come back")
        XCTAssertEqual(store.dropMirror(entry, provider: .wetrakr), .deleted); XCTAssertTrue(outbox.saved.entries.isEmpty)
    }

    func testAServicesCopyIsReadOnceTheIPhoneIsUnlocked() throws {
        let file = folder.appending(path: "mdblist.json")
        try JSONEncoder().encode(TraktLibrary(fetchedAt: "2026-12-24T09:00:00Z")).write(to: file)
        try hide(file, true)
        let store = TrackerPreviewStore(folder: folder)
        XCTAssertNil(store.libraries[.mdblist]); XCTAssertFalse(store.reloadIfUnread(), "still locked")
        try hide(file, false)
        XCTAssertTrue(store.reloadIfUnread()); XCTAssertNotNil(store.libraries[.mdblist])
        XCTAssertFalse(store.reloadIfUnread(), "read already")
    }

    func testAFileThatCannotBeReadIsNeverReplacedWithNothing() async throws {
        let file = folder.appending(path: "trash.json")
        try JSONEncoder().encode(["kept"]).write(to: file)
        try hide(file, true)
        XCTAssertNil(BackgroundFiles.load([String].self, from: file)); XCTAssertTrue(BackgroundFiles.isUnread(file))
        BackgroundFiles.save(["new"], to: file, delay: .zero); await BackgroundFiles.finish()
        XCTAssertThrowsError(try BackgroundFiles.saveImmediately(["new"], to: file))
        try hide(file, false)
        XCTAssertEqual(BackgroundFiles.load([String].self, from: file, unlocked: true), ["kept"]); XCTAssertFalse(BackgroundFiles.isUnread(file))
        try BackgroundFiles.saveImmediately(["kept", "new"], to: file)
        XCTAssertEqual(BackgroundFiles.load([String].self, from: file), ["kept", "new"], "saves work again")

        try Data("not json".utf8).write(to: file)
        XCTAssertNil(BackgroundFiles.load([String].self, from: file)); XCTAssertFalse(BackgroundFiles.isUnread(file))
        XCTAssertEqual(try Data(contentsOf: file.appendingPathExtension("damaged")), Data("not json".utf8), "a damaged one is set aside")
        XCTAssertNil(BackgroundFiles.load([String].self, from: folder.appending(path: "none.json")))
    }

    func testDamagedFavouritesAreSetAside() throws {
        let suite = "code-check", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("damaged".utf8), forKey: FavouritesStore.storageKey)
        XCTAssertTrue(FavouritesStore(defaults: defaults).items.isEmpty)
        XCTAssertEqual(defaults.data(forKey: FavouritesStore.storageKey + ".damaged"), Data("damaged".utf8))
    }

    // MARK: Watched in JellySpace

    /// With a pretend Jellyfin and TMDB, and a diary on this phone that has neither title.
    private func watching(_ body: (DiaryStore, JellyfinClient) async throws -> Void) async throws {
        try XCTSkipIf(JellyfinSettings.configured, "A server is connected on this simulator")
        // The server's key is kept in the Keychain, which an unsigned build (GitHub's) doesn't have.
        try XCTSkipUnless(JellySecrets.write("test-keychain", "1"), "No Keychain in an unsigned build")
        JellySecrets.write("test-keychain", nil)
        URLProtocol.registerClass(ShelfStub.self)
        defer {
            URLProtocol.unregisterClass(ShelfStub.self)
            JellyDiary.clear(); JellyfinSettings.forget(); for server in JellyServers.shared.list { JellyServers.shared.remove(server) }
        }
        try JellyfinSettings.save(address: try XCTUnwrap(URL(string: ShelfStub.server)), apiKey: "k")
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        await store.startOnThisPhone()
        try await body(store, try XCTUnwrap(JellySpace.client))
    }

    func testAFilmTheDiaryHasNotGotIsAddedAndWatched() async throws {
        try await watching { store, client in
            let film = try item(["Id": "film", "Type": "Movie", "Name": "The Long Tide", "ProviderIds": ["Tmdb": String(tmdb)], "RunTimeTicks": 66_000_000_000])
            XCTAssertNil(store.title("movie:\(tmdb)"))
            let route = CatalogRoute(kind: .movie, id: tmdb)
            // As it ends, the watch and the stars ask for it at the same moment.
            async let marked = JellyDiary.finish("film", item: film, client: client, store: store)
            async let rated = JellyTitleDiary.rate(route, name: "The Long Tide", 9, store: store)
            let (result, problem) = await (marked, rated)
            XCTAssertEqual(result.message, "Added and marked in your diary"); XCTAssertNil(problem)
            let title = try XCTUnwrap(store.title("movie:\(tmdb)"))
            XCTAssertEqual(title.status, "completed", "not left as Planned"); XCTAssertEqual(title.score, 9)
            XCTAssertEqual(store.workspace.activeEvents.filter { $0.titleId == title.id }.count, 1)
            let again = await JellyDiary.finish("film", item: film, client: client, store: store)
            XCTAssertEqual(again.message, "Already in your diary")
        }
    }
    func testAnEpisodeOfAShowTheDiaryHasNotGotIsMarked() async throws {
        try await watching { store, client in
            let episode = try item(["Id": "e2", "Type": "Episode", "Name": "Two", "SeriesId": "show-\(tmdb)", "SeriesName": "Harbour Lights", "ParentIndexNumber": 1, "IndexNumber": 2,
                                    "RunTimeTicks": 27_000_000_000])
            let result = await JellyDiary.finish("e2", item: episode, client: client, store: store)
            XCTAssertEqual(result.message, "Added and marked S1 E2 in your diary")
            let show = try XCTUnwrap(store.title("tv:\(tmdb)"))
            XCTAssertEqual(show.status, "watching")
            XCTAssertEqual(store.episodesForSeason(show.id, season: 1).map(\.number).sorted(), [1, 2, 3])
            let watched = store.watchedEpisodeIDs(show.id)
            XCTAssertEqual(store.episodesForSeason(show.id, season: 1).filter { watched.contains($0.id) }.map(\.number), [2])
        }
    }
    /// With MDBList or WeTrakr as the diary, a show had only the episodes you'd watched.
    func testEveryServicesDiaryHasAShowsEpisodes() async throws {
        URLProtocol.registerClass(ShelfStub.self); defer { URLProtocol.unregisterClass(ShelfStub.self) }
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        store.enterPhoneOnlyForTesting()
        let show = TraktTitleRef(kind: .show, traktId: nil, tmdbId: tmdb, imdbId: nil, tvdbId: nil, name: "Harbour Lights", year: 2022)
        let library = TraktLibrary(plays: [TraktPlay(historyId: 1, title: show, season: 1, episode: 1, watchedAt: "2026-12-01T20:00:00Z")])
        for tracker in [MainTracker.mdblist, .wetrakr] {
            TrackerPreviewStore.shared.seedForTesting(tracker, library)
            store.diaryFromTracker = tracker
            XCTAssertTrue(store.phoneHoldsDiary); XCTAssertTrue(store.diaryIsHere)
            let title = try XCTUnwrap(store.title("tv:\(tmdb)"), tracker.name)
            try await store.prepareSavedSeason(title, number: 1, force: true)
            XCTAssertEqual(store.episodesForSeason(title.id, season: 1).map(\.number).sorted(), [1, 2, 3], tracker.name)
        }
        TrackerPreviewStore.shared.seedForTesting(.mdblist, nil)
        store.diaryFromTracker = .mdblist
        XCTAssertFalse(store.diaryIsHere, "no copy yet: alerts are left as they are")
    }

    // MARK: Backups, limits and downloads

    func testAnAutomaticBackupSaysWhyItWaits() {
        let last = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(GoogleDrive.held(1_000, last: nil, there: 1_000, modified: last), .notChosen)
        XCTAssertEqual(GoogleDrive.held(1_000, last: last, there: 1_000, modified: last.addingTimeInterval(3_600)), .newer)
        XCTAssertEqual(GoogleDrive.held(499, last: last, there: 1_000, modified: last), .smaller)
        XCTAssertNil(GoogleDrive.held(500, last: last, there: 1_000, modified: last))
        XCTAssertNil(GoogleDrive.held(1_000, last: last, there: 1_000, modified: last.addingTimeInterval(5)), "Google's clock a little ahead")
        for reason in [GoogleDrive.Hold.notChosen, .newer, .smaller, .failed] { XCTAssertFalse(reason.line.isEmpty) }
    }
    func testYouTubesDayIsCalifornias() throws {
        func day(_ text: String) throws -> String { CinesYouTube.quotaDay(try XCTUnwrap(DiaryDate.parse(text))) }
        XCTAssertEqual(try day("2026-12-24T07:59:00Z"), "2026-12-23"); XCTAssertEqual(try day("2026-12-24T08:01:00Z"), "2026-12-24")
        XCTAssertEqual(try day("2026-07-01T06:59:00Z"), "2026-06-30", "an hour earlier in summer"); XCTAssertEqual(try day("2026-07-01T07:01:00Z"), "2026-07-01")
    }
    func testASeasonIsOnlyStartedWithRoomForAllOfIt() throws {
        func entry(_ id: String, _ state: JellyDownload.State, total: Int64, bytes: Int64 = 0) throws -> JellyDownload {
            var entry = JellyDownload(item: try item(["Id": id, "Type": "Episode"]), place: "", file: ""); entry.state = state; entry.total = total; entry.bytes = bytes
            return entry
        }
        let list = [try entry("1", .loading, total: 3_000, bytes: 1_000), try entry("2", .waiting, total: 3_000), try entry("3", .done, total: 3_000, bytes: 3_000),
                    try entry("4", .paused, total: 3_000), try entry("5", .waiting, total: 0)]
        XCTAssertEqual(JellyDownloads.promised(list, besides: "5"), 5_000); XCTAssertEqual(JellyDownloads.promised(list, besides: "2"), 2_000)
        var waiting = try entry("6", .waiting, total: 0)
        XCTAssertEqual(waiting.line, "Waiting"); waiting.note = "Waiting for its server."; XCTAssertEqual(waiting.line, "Waiting for its server.")
    }
    func testAPageIsNotKeptAsAVideo() {
        func refused(_ status: Int, _ type: String?, _ bytes: Int64, of expected: Int64 = -1) -> String? { JellyDownloads.refused(status: status, type: type, bytes: bytes, expected: expected) }
        XCTAssertNil(refused(200, "video/x-matroska", 1_000)); XCTAssertNil(refused(206, "application/octet-stream", 1_000, of: 1_000)); XCTAssertNil(refused(200, nil, 900, of: 1_000))
        XCTAssertNotNil(refused(200, "text/html; charset=utf-8", 5_000)); XCTAssertNotNil(refused(200, "application/json", 50)); XCTAssertNotNil(refused(200, "video/mp4", 0))
        XCTAssertNotNil(refused(200, "video/mp4", 400, of: 1_000)); XCTAssertEqual(refused(404, "video/mp4", 9), "The server no longer has it.")
    }
    func testAFullIPhoneIsNotBlamedOnTheServer() {
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
        XCTAssertEqual(JellyDownloads.reason(full), "Your iPhone is out of space.")
        XCTAssertEqual(JellyDownloads.reason(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile, userInfo: [NSUnderlyingErrorKey: full])), "Your iPhone is out of space.")
        XCTAssertEqual(JellyDownloads.reason(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)), "Your iPhone is out of space.")
        XCTAssertEqual(JellyDownloads.reason(NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)), "The connection was lost.")
        XCTAssertEqual(JellyDownloads.reason(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)), "Couldn’t reach the server.")
    }

    // MARK: Servers

    func testAPlainAddressIOSWouldRefuseIsSaidSo() throws {
        func needs(_ text: String) throws -> Bool { JellyfinSettings.needsHTTPS(try XCTUnwrap(URL(string: text))) }
        for text in ["http://jelly.example.com", "http://jelly.example.com:8096", "http://jellyfin.lan:8096"] { XCTAssertTrue(try needs(text), text) }
        for text in ["https://jelly.example.com", "http://192.168.1.20:8096", "http://jelly.local:8096", "http://nas:8096", "http://[fd00::1]:8096"] { XCTAssertFalse(try needs(text), text) }
        XCTAssertEqual(JellyfinSettings.normalized("jelly.example.com")?.absoluteString, "https://jelly.example.com")
        XCTAssertEqual(JellyfinSettings.normalized("http://jelly.example.com")?.absoluteString, "http://jelly.example.com", "what you typed is kept")
        XCTAssertEqual(JellyfinSettings.normalized("nas:8096")?.absoluteString, "http://nas:8096")
        XCTAssertEqual(FriendlyError.message(URLError(.appTransportSecurityRequiresSecureConnection)), "This address needs https.")
    }
    func testAServerWithoutItsKeyIsNotSwitchedTo() throws {
        try XCTSkipIf(JellyfinSettings.configured, "A server is connected on this simulator")
        try XCTSkipUnless(JellySecrets.write("test-keychain", "1"), "No Keychain in an unsigned build")
        JellySecrets.write("test-keychain", nil)
        let servers = JellyServers.shared
        defer { JellyfinSettings.forget(); for server in servers.list { servers.remove(server) } }
        try servers.add(try XCTUnwrap(URL(string: "http://127.0.0.1:9")), key: "one", name: "First", serverID: "id-1")
        try servers.add(try XCTUnwrap(URL(string: "http://127.0.0.1:11")), key: "two", name: "Second", serverID: "id-2")
        let first = try XCTUnwrap(servers.list.first), turn = servers.turn
        JellySecrets.write("server-key-" + first.id, nil)
        XCTAssertThrowsError(try servers.use(first)) { XCTAssertTrue($0.localizedDescription.contains("First")) }
        XCTAssertEqual(servers.turn, turn); XCTAssertEqual(JellyfinSettings.home?.absoluteString, "http://127.0.0.1:11"); XCTAssertEqual(JellyfinSettings.apiKey, "two")
        // Added again with its key: back in use, still one of it.
        try servers.add(try XCTUnwrap(URL(string: "http://127.0.0.1:9")), key: "one", name: "First", serverID: "id-1")
        XCTAssertEqual(servers.list.count, 2); XCTAssertEqual(JellyfinSettings.apiKey, "one")
    }

    // MARK: Alerts

    /// Seven new dates at once: five are told of now, the other two next time.
    func testDatesPastTheFirstFiveAreToldOfNextTime() {
        let releases = (1...7).map {
            ReleaseAlerts.Release(id: "release|\($0)", titleId: "\($0)", day: "2027-01-0\($0)", heading: "", body: "", heads: "", alertOnDay: true)
        }
        let today = "2026-12-24"
        let told = ReleaseAlerts.headsUps(releases, seen: [], quiet: false, today: today)
        let seen = ReleaseAlerts.noted(releases, seen: [], told: told, quiet: false, today: today)
        XCTAssertEqual(seen.count, 5)
        XCTAssertEqual(ReleaseAlerts.headsUps(releases, seen: Set(seen), quiet: false, today: today).map(\.titleId), ["6", "7"])
        XCTAssertEqual(ReleaseAlerts.noted(releases, seen: [], told: [], quiet: true, today: today).count, 7, "a quiet round notes them all")
    }
}
