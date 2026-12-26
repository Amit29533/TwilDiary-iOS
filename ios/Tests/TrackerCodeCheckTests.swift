import os
import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Pretend MDBList, WeTrakr, Trakt and Simkl: answers by the request, and what was asked of them. Nothing leaves the phone.
private final class TrackerStub: URLProtocol, @unchecked Sendable {
    struct Ask: Sendable { let method: String; let host: String; let path: String; let token: String; let body: String }
    struct Answer: Sendable {
        var status = 200, body = "{}", headers: [String: String] = [:], offline = false
        static func ok(_ body: String = "{}") -> Answer { Answer(body: body) }
        static func refuse(_ status: Int) -> Answer { Answer(status: status) }
        static let unreachable = Answer(offline: true)
    }
    private static let state = OSAllocatedUnfairLock<(answer: @Sendable (Ask) -> Answer, asked: [Ask])>(initialState: ({ _ in .ok() }, []))
    static func reset(_ answer: @escaping @Sendable (Ask) -> Answer) { state.withLock { $0 = (answer, []) } }
    static var asked: [Ask] { state.withLock { $0.asked } }
    static let hosts: Set<String> = ["api.mdblist.com", "api.wetrakr.com", "api.trakt.tv", "api.simkl.com"]
    override class func canInit(with request: URLRequest) -> Bool { hosts.contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(contentsOf: buffer[0..<read]) }
        }
        let ask = Ask(method: request.httpMethod ?? "GET", host: url.host() ?? "", path: url.path(),
                      token: (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: ""), body: String(decoding: body, as: UTF8.self))
        let reply: @Sendable (Ask) -> Answer = Self.state.withLock { state in
            state.asked.append(ask)
            return state.answer
        }
        let answer = reply(ask)
        guard !answer.offline, let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TrackerStub.self]
        return URLSession(configuration: configuration)
    }
}

/// Faults found by reading the trackers' code, 26 December 2026.
@MainActor final class TrackerCodeCheckTests: XCTestCase {
    @MainActor private final class MemorySession: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    private var folder: URL!, kept: [String: Any] = [:], aside: URL?
    private let settings = ["trackers.pendingWrites", "trakt.pendingWrites", "accountProfiles", "providerCooldown.api.mdblist.com", "providerCooldown.api.trakt.tv", "providerCooldown.api.wetrakr.com"]

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "tracker-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for key in settings { kept[key] = UserDefaults.standard.object(forKey: key); UserDefaults.standard.removeObject(forKey: key) }
        if FileManager.default.fileExists(atPath: SimklStorage.folder.path) {
            let away = SimklStorage.folder.deletingLastPathComponent().appending(path: "SimklAddOn-" + UUID().uuidString)
            try FileManager.default.moveItem(at: SimklStorage.folder, to: away); aside = away
        }
        AccountProfiles.shared.forget(.mdblist)
    }
    override func tearDown() async throws {
        await BackgroundFiles.finish()
        for key in settings { UserDefaults.standard.set(kept[key], forKey: key) }
        TrackerPreviewStore.shared.seedForTesting(.mdblist, nil)
        AccountProfiles.shared.forget(.mdblist)
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: SimklStorage.folder)
        if let aside { try FileManager.default.moveItem(at: aside, to: SimklStorage.folder) }
    }
    private func makeStore() -> DiaryStore {
        DiaryStore(sessionStorage: MemorySession(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore(),
                   directClient: DirectProviderClient(session: TrackerStub.session))
    }
    private func mdblist(_ token: String) -> ExternalProviderConfig {
        ExternalProviderConfig(provider: .mdblist, enabled: true, clientId: "app", accessToken: token, refreshToken: "refresh-" + token, connection: .signIn)
    }
    private func identity(_ store: DiaryStore) -> String? { DiaryStore.destination(store.providerSettings.mdblist) }
    /// Sam signs in with tokens "sam-1", "sam-2"…, Alex with "alex-1".
    private func answerAccounts() {
        TrackerStub.reset { ask in
            guard ask.path == "/user" else { return .ok(#"{"items":[]}"#) }
            return ask.token.hasPrefix("sam") ? .ok(#"{"user_id":1,"username":"Sam"}"#) : ask.token.hasPrefix("alex") ? .ok(#"{"user_id":2,"username":"alex"}"#) : .refuse(500)
        }
    }

    // MARK: Whose edits are waiting

    /// "Edits still waiting go when you sign in again": a new sign-in brings a new token, and they were tied to the old one.
    func testSigningInAgainKeepsTheSameAccountsEdits() async throws {
        answerAccounts()
        let store = makeStore()
        var ok = await store.connect(mdblist("sam-1")); XCTAssertTrue(ok)
        let first = try XCTUnwrap(identity(store))
        XCTAssertEqual(store.providerSettings.mdblist.account, "Sam")
        XCTAssertEqual(AccountProfiles.shared.account(.mdblist)?.name, "Sam")
        // Signed out, and in again.
        XCTAssertTrue(store.updateProviderConfig(ExternalProviderConfig(provider: .mdblist)))
        XCTAssertNil(identity(store), "signed out, nothing goes")
        ok = await store.connect(mdblist("sam-2")); XCTAssertTrue(ok)
        XCTAssertEqual(identity(store), first)
        // The sign-in ended on its own, and "Sign in again" was tapped.
        ok = await store.connect(mdblist("sam-3")); XCTAssertTrue(ok)
        XCTAssertEqual(identity(store), first)
        // A switch on the page, saved, changes nothing about that.
        var off = store.providerSettings.mdblist; off.enabled = false; off.account = nil; off.deliveryIdentity = nil
        XCTAssertTrue(store.updateProviderConfig(off)); XCTAssertEqual(identity(store), first)
    }
    /// Another account, or one MDBList won't name, never gets them; and nothing read from the last one is left.
    func testAnotherAccountStartsClean() async throws {
        answerAccounts()
        let store = makeStore()
        _ = await store.connect(mdblist("sam-1"))
        let sam = try XCTUnwrap(identity(store))
        TrackerPreviewStore.shared.seedForTesting(.mdblist, TraktLibrary(fetchedAt: "2026-12-26T09:00:00Z"))
        _ = await store.connect(mdblist("sam-2"))
        XCTAssertNotNil(TrackerPreviewStore.shared.libraries[.mdblist], "the same account's copy stays")
        _ = await store.connect(mdblist("alex-1"))
        let alex = try XCTUnwrap(identity(store))
        XCTAssertNotEqual(alex, sam); XCTAssertNil(TrackerPreviewStore.shared.libraries[.mdblist])
        XCTAssertEqual(AccountProfiles.shared.account(.mdblist)?.name, "alex", "not the last one's name for six hours")
        _ = await store.connect(mdblist("unknown"))
        XCTAssertNotEqual(identity(store), alex); XCTAssertNil(store.providerSettings.mdblist.account)
        XCTAssertFalse(DiaryStore.sameAccount(nil, nil)); XCTAssertFalse(DiaryStore.sameAccount("", "")); XCTAssertTrue(DiaryStore.sameAccount("SAM", "sam"))
    }
    /// An edit made for another account held up every edit after it, and every read.
    func testAnotherAccountsEditDoesNotHoldUpThisOnes() async throws {
        answerAccounts()
        let store = makeStore()
        _ = await store.connect(mdblist("sam-1"))
        let mine = try XCTUnwrap(identity(store)), body = Data(#"{"movies":[{"ids":{"tmdb":603},"rating":8}]}"#.utf8)
        let writes = [TrackerPreviewStore.PendingWrite(id: "theirs", path: "/sync/ratings", body: body, destination: "someone-else"),
                      TrackerPreviewStore.PendingWrite(id: "mine", path: "/sync/ratings", body: body, destination: mine)]
        UserDefaults.standard.set(try JSONEncoder().encode(["mdblist": writes]), forKey: "trackers.pendingWrites")
        let trackers = TrackerPreviewStore(folder: folder)
        XCTAssertEqual(trackers.next(.mdblist, for: mine)?.id, "mine"); XCTAssertEqual(trackers.next(.mdblist, for: "someone-else")?.id, "theirs")
        TrackerStub.reset { ask in
            ask.method == "POST" ? .ok(#"{"updated":{"movies":1}}"#) : ask.path == "/sync/last_activities" ? .ok(#"{"watched_at":"2026-12-26T09:00:00Z","server_time":"2026-12-26T10:00:00Z"}"#) : .ok(#"{"movies":[],"shows":[]}"#)
        }
        await trackers.check(.mdblist, store: store)
        XCTAssertEqual(trackers.pending[.mdblist]?.map(\.id), ["theirs"], "it waits for its own account")
        XCTAssertEqual(TrackerStub.asked.filter { $0.method == "POST" }.count, 1)
        XCTAssertNotNil(trackers.libraries[.mdblist], "and MDBList is read")
        // One from before accounts were kept apart still waits to be asked about.
        XCTAssertNil(TrackerPreviewStore.PendingWrite(path: "/x", body: body).destination)
    }

    // MARK: Trakt

    /// A look-up Trakt keeps failing on is set aside like any other; it held up every later watch, saying nothing.
    func testALookUpTraktNeverAnswersDoesNotHoldTheQueue() async throws {
        URLProtocol.registerClass(TrackerStub.self); defer { URLProtocol.unregisterClass(TrackerStub.self) }
        let store = makeStore()
        var config = ExternalProviderConfig(provider: .trakt, enabled: true, clientId: "app", accessToken: "token", username: "sam", refreshToken: "refresh", connection: .signIn)
        config.tokenExpiresAt = Date.now.addingTimeInterval(86_400 * 30).ISO8601Format()
        XCTAssertTrue(store.updateProviderConfig(config))
        let note = Data(#"{"movie":{"ids":{"tmdb":603}},"notes":"Red pill"}"#.utf8), rating = Data(#"{"movies":[{"ids":{"tmdb":603},"rating":8}]}"#.utf8)
        let writes = [TraktDirectStore.PendingWrite(id: "note", path: "/notes", body: note, owner: "sam", uncertain: true),
                      TraktDirectStore.PendingWrite(id: "rating", path: "/sync/ratings", body: rating, owner: "sam")]
        UserDefaults.standard.set(try JSONEncoder().encode(writes), forKey: "trakt.pendingWrites")
        let trakt = TraktDirectStore(file: folder.appending(path: "trakt.json"))
        defer { for edit in SyncActivity.shared.failed where edit.payload.id == "note" { SyncActivity.shared.remove(edit.id) } }
        TrackerStub.reset { ask in ask.path == "/users/me/notes" ? .refuse(500) : ask.path == "/sync/ratings" ? .ok(#"{"added":{"movies":1}}"#) : .refuse(503) }
        await trakt.check(store: store)
        XCTAssertEqual(trakt.pending.map(\.id), ["note", "rating"]); XCTAssertEqual(trakt.pending.first?.attempts, 1)
        for _ in 1..<TrackerPreviewStore.retryBudget { await trakt.check(store: store) }
        XCTAssertTrue(trakt.pending.isEmpty, "the rating went once the note was set aside")
        XCTAssertTrue(SyncActivity.shared.failed.contains { $0.payload.id == "note" }, "and the note is kept, with why")
        XCTAssertEqual(TrackerStub.asked.filter { $0.path == "/sync/ratings" }.count, 1)
        // Offline isn't the edit's fault.
        UserDefaults.standard.set(try JSONEncoder().encode(writes), forKey: "trakt.pendingWrites")
        let later = TraktDirectStore(file: folder.appending(path: "trakt2.json"))
        TrackerStub.reset { _ in .unreachable }
        for _ in 0..<3 { await later.check(store: store) }
        XCTAssertNil(later.pending.first?.attempts)
        // Nothing of theirs runs on after the test, with no pretend Trakt to answer it.
        trakt.forget(); later.forget()
    }
    /// A long list of your own is read to its end, however many pages Trakt puts it in.
    func testALongListIsReadToItsEnd() async throws {
        URLProtocol.registerClass(TrackerStub.self); defer { URLProtocol.unregisterClass(TrackerStub.self) }
        let store = makeStore()
        var config = ExternalProviderConfig(provider: .trakt, enabled: true, clientId: "app", accessToken: "token", username: "sam", refreshToken: "refresh", connection: .signIn)
        config.tokenExpiresAt = Date.now.addingTimeInterval(86_400 * 30).ISO8601Format()
        XCTAssertTrue(store.updateProviderConfig(config))
        let pages = OSAllocatedUnfairLock(initialState: 0)
        TrackerStub.reset { ask in
            guard ask.path == "/users/me/lists/7/items" else { return .refuse(404) }
            let page = pages.withLock { $0 += 1; return $0 }
            return .init(body: #"[{"id":\#(page),"rank":\#(page),"type":"movie","movie":{"title":"Film \#(page)","ids":{"tmdb":\#(600 + page)}}}]"#, headers: ["X-Pagination-Page-Count": "3"])
        }
        let lists = YourListsStore()
        await lists.loadEntries(7, store: store)
        XCTAssertEqual(lists.entries[7]?.map(\.item.id), [601, 602, 603]); XCTAssertNil(lists.failure)
        TraktDirectStore.shared.dropToken()
    }
    func testWhatAFailureSaysAboutAnEdit() {
        XCTAssertEqual(TraktDelivery.of(TraktWriteError(status: 408, message: "")), .uncertain, "no answer in time: it may be there")
        XCTAssertTrue(TraktDelivery.needsSignIn(TraktWriteError(status: 401, message: ""))); XCTAssertTrue(TraktDelivery.needsSignIn(APIError.rejected(403, "")))
        XCTAssertFalse(TraktDelivery.needsSignIn(APIError.message("Trakt asked TwilDiary to slow down.")))
        XCTAssertTrue(TraktDelivery.keepsWaiting(APIError.message("Trakt asked TwilDiary to slow down."))); XCTAssertTrue(TraktDelivery.keepsWaiting(URLError(.notConnectedToInternet)))
        XCTAssertFalse(TraktDelivery.keepsWaiting(APIError.message("Trakt answered HTTP 500 for /users/me/notes.")))
        XCTAssertTrue(TrackerPreviewStore.waitsOut(60)); XCTAssertFalse(TrackerPreviewStore.waitsOut(6 * 3_600)); XCTAssertFalse(TrackerPreviewStore.waitsOut(-1))
    }

    // MARK: Simkl

    private func simklStore(refresh: String? = nil) -> DiaryStore {
        let store = makeStore()
        XCTAssertTrue(store.updateProviderConfig(ExternalProviderConfig(provider: .simkl, enabled: true, clientId: "test", accessToken: "test", username: "Sam", refreshToken: refresh, connection: .signIn)))
        return store
    }
    private func mirror(_ jobs: [SimklJob]) -> SimklMirror {
        SimklStorage.save(SimklQueue(jobs: jobs), "queue.json")
        SimklStorage.save(["show:1": SimklExternalIDs(imdb: nil, tvdb: nil), "movie:1": SimklExternalIDs(imdb: nil, tvdb: nil)], "external.json")
        SimklStorage.save(["show:1": SimklMirror.SimklMatchRecord(match: .init(simkl: 201, kind: "anime"), at: .now),
                           "movie:1": SimklMirror.SimklMatchRecord(match: .init(simkl: 101, kind: "movie"), at: .now)], "titles.json")
        let mirror = SimklMirror()
        mirror.session = TrackerStub.session
        return mirror
    }
    /// Offline, or Simkl's daily limit, while an episode is looked for: it was remembered as not on Simkl for good, and sent by TVDB's seasons.
    func testNoAnswerFromSimklIsNotTakenForNotThere() async throws {
        let store = simklStore()
        let episode = SimklJob(kind: .watch, tmdb: 1, movie: false, anime: true, name: "Show", season: 1, number: 1, airedOn: "2026-01-05", watchedAt: "2026-12-26T09:00:00Z")
        for answer in [TrackerStub.Answer.unreachable, .refuse(503), TrackerStub.Answer(status: 429, headers: ["Retry-After": "3600"])] {
            TrackerStub.reset { _ in answer }
            let mirror = mirror([episode])
            await mirror.resume(store: store)
            XCTAssertEqual(mirror.queue.jobs.count, 1); XCTAssertNil(mirror.queue.jobs.first?.datesChecked, "looked for again")
            XCTAssertTrue(mirror.placements.isEmpty); XCTAssertTrue(mirror.notKept.isEmpty)
            XCTAssertTrue(TrackerStub.asked.allSatisfy { $0.method == "GET" }, "nothing was sent to a guessed place")
            try? FileManager.default.removeItem(at: SimklStorage.file("pause.json"))
        }
        // Found once Simkl answers.
        TrackerStub.reset { ask in
            ask.path.hasPrefix("/anime/episodes") ? .ok(#"[{"episode":1,"type":"episode","date":"2026-01-05T00:00:00Z","title":"One"}]"#)
                : ask.path == "/sync/watched" ? .ok(#"[{"result":true,"seasons":[{"number":1,"episodes":[{"number":1,"watched":true}]}]}]"#) : .ok()
        }
        let found = mirror([episode])
        await found.resume(store: store)
        XCTAssertEqual(found.placements["1:1:1"]?.entry, 201); XCTAssertTrue(found.queue.jobs.isEmpty)
        // "It has no such thing" is an answer.
        await BackgroundFiles.finish()
        for name in ["lookups.json", "placements.json"] { try? FileManager.default.removeItem(at: SimklStorage.file(name)) }
        TrackerStub.reset { ask in ask.method == "GET" ? .refuse(404) : .ok(ask.path == "/sync/watched" ? "[]" : "{}") }
        let absent = mirror([episode])
        await absent.resume(store: store)
        XCTAssertNotNil(absent.placements["1:1:1"]); XCTAssertNil(absent.placements["1:1:1"]?.entry)
    }
    func testAPlaceLeftEmptyBeforeIsLookedForOnceMore() {
        XCTAssertFalse(SimklPlacement(entry: nil, season: nil, number: nil, at: .now, rule: 6).isCurrent(for: "1:1:1"))
        XCTAssertTrue(SimklPlacement(entry: nil, season: nil, number: nil, at: .now, rule: SimklPlacement.currentRule).isCurrent(for: "1:1:1"))
        XCTAssertTrue(SimklPlacement(entry: 201, season: 1, number: 1, at: .now, rule: 6).isCurrent(for: "1:1:1"), "one found stays")
    }
    /// A new token refused as well was renewed again, a request a second, for as long as the app was open.
    func testARefusedSignInIsRenewedOnce() async {
        let store = simklStore(refresh: "refresh"), job = SimklJob(kind: .rate, tmdb: 1, movie: true, name: "Film", rating: 8)
        TrackerStub.reset { ask in ask.path == "/oauth2/token" ? .ok(#"{"access_token":"new","refresh_token":"next","expires_in":604800,"scope":"media:read media:write"}"#) : .refuse(401) }
        let mirror = mirror([job])
        await mirror.resume(store: store)
        XCTAssertEqual(TrackerStub.asked.map(\.path), ["/sync/ratings", "/oauth2/token", "/sync/ratings"])
        XCTAssertEqual(mirror.queue.jobs.count, 1, "nothing waiting is lost"); XCTAssertFalse(SimklAccount.shared.signedIn)
        XCTAssertTrue(SimklAccount.shared.saving, "so edits made meanwhile wait too")
        // Whose it is stays known through a renewal and a sign-out by Simkl.
        var named = store.providerSettings.simkl; named.accessToken = "again"; named.account = "77"
        XCTAssertTrue(store.updateProviderConfig(named)); XCTAssertEqual(store.providerSettings.simkl.account, "77")
        SimklAccount.shared.signInLapsed(); XCTAssertEqual(store.providerSettings.simkl.account, "77")
        named = store.providerSettings.simkl; named.accessToken = "third"
        XCTAssertTrue(store.updateProviderConfig(named)); XCTAssertEqual(store.providerSettings.simkl.account, "77")
        named.username = "Sam"; named.account = "78"
        XCTAssertTrue(store.updateProviderConfig(named)); XCTAssertEqual(store.providerSettings.simkl.account, "78")
    }
    /// What was waiting for the last Simkl account isn't sent to another one.
    func testAnotherSimklAccountDoesNotGetTheLastOnesEdits() {
        let mirror = mirror([SimklJob(kind: .rate, tmdb: 1, movie: true, name: "Film", rating: 8)])
        SimklStorage.save(Data("{}".utf8), SimklMirror.libraryFile("anime"))
        mirror.accountChanged()
        XCTAssertTrue(mirror.queue.jobs.isEmpty); XCTAssertEqual(mirror.notKept.count, 1); XCTAssertNotNil(mirror.notKept.first?.job, "Try again sends it to this one")
        XCTAssertNil(SimklStorage.load(Data.self, SimklMirror.libraryFile("anime")))
        let who = SimklAccount.who(Data(#"{"user":{"name":"Sam W"},"account":{"id":77,"type":"free"}}"#.utf8))
        XCTAssertEqual(who.id, "77"); XCTAssertEqual(who.name, "Sam W")
        XCTAssertFalse(SimklAccount.isAnother(who, than: (id: "77", name: "Sam")), "a new name, the same account")
        XCTAssertTrue(SimklAccount.isAnother(who, than: (id: "78", name: "Sam W")))
        XCTAssertTrue(SimklAccount.isAnother(who, than: (id: nil, name: "Alex"))); XCTAssertFalse(SimklAccount.isAnother(who, than: (id: nil, name: nil)))
    }

    // MARK: AniList

    func testAniListTurnedOffIsNotARefusal() {
        XCTAssertEqual(AniListSyncAPI.failure(status: 403, message: "The AniList API has been temporarily disabled."), .unavailable("The AniList API has been temporarily disabled."))
        XCTAssertEqual(AniListSyncAPI.failure(status: 400, message: "Validation"), .refused("Validation")); XCTAssertNil(AniListSyncAPI.failure(status: 200, message: ""))
    }
    /// Turning "Keep entries private" off, and deleting a note, changed nothing on AniList. Only what TwilDiary put there is taken back.
    func testWhatTwilDiaryPutOnAniListIsTakenBack() {
        typealias Own = AniListSync.Own
        var sent = AniListSync.extras("Lovely", was: nil, own: nil, sendNotes: true, keepPrivate: true)
        XCTAssertEqual(sent.notes, "Lovely"); XCTAssertEqual(sent.hidden, true); XCTAssertEqual(sent.own, Own(note: "Lovely", hidden: true))
        sent = AniListSync.extras(nil, was: "Lovely", own: sent.own, sendNotes: true, keepPrivate: false)
        XCTAssertEqual(sent.notes, ""); XCTAssertEqual(sent.hidden, false); XCTAssertNil(sent.own)
        sent = AniListSync.extras(nil, was: "Changed on AniList", own: Own(note: "Lovely"), sendNotes: true, keepPrivate: false)
        XCTAssertNil(sent.notes, "your own words there stay"); XCTAssertNil(sent.hidden)
        sent = AniListSync.extras(nil, was: "Mine", own: nil, sendNotes: true, keepPrivate: false)
        XCTAssertNil(sent.notes); XCTAssertNil(sent.hidden, "an entry you made private yourself stays private"); XCTAssertNil(sent.own)
        sent = AniListSync.extras("Lovely", was: nil, own: nil, sendNotes: false, keepPrivate: false)
        XCTAssertNil(sent.notes)
    }

    // MARK: Sync Centre

    func testAHundredTakenTogetherAreKept() {
        let file = folder.appending(path: "failed.json"), activity = SyncActivity(file: file)
        activity.completed("Simkl", [("One", "Watch"), ("Two", "Watch"), ("One", "Rate")])
        XCTAssertEqual(Set(activity.receipts.map(\.title)), ["One", "Two"]); XCTAssertEqual(SyncActivity(file: file).receipts, activity.receipts)
        activity.completed("Simkl", []); XCTAssertEqual(activity.receipts.count, 2)
    }
}
