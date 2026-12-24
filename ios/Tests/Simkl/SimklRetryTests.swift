import XCTest
import TwilDiaryCore
@testable import TwilDiary

private final class SimklStub: URLProtocol, @unchecked Sendable {
    enum Answer { case ok, status(Int, [String: String]), error(URLError.Code) }
    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var answer: @Sendable (String) -> Answer = { _ in .ok }
        private var bodies: [String] = []
        func reset(_ answer: @escaping @Sendable (String) -> Answer) { lock.lock(); defer { lock.unlock() }; self.answer = answer; bodies = [] }
        func reply(_ body: String) -> Answer { lock.lock(); defer { lock.unlock() }; bodies.append(body); return answer(body) }
        var sent: [String] { lock.lock(); defer { lock.unlock() }; return bodies }
    }
    static let state = State()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 { body.append(contentsOf: buffer[0..<read]) }
        } else { body = request.httpBody ?? Data() }
        var status = 200, headers: [String: String] = [:]
        switch Self.state.reply(String(decoding: body, as: UTF8.self)) {
        case .ok: break
        case .status(let code, let fields): status = code; headers = fields
        case .error(let code): client?.urlProtocol(self, didFailWithError: URLError(code)); return
        }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Simkl's own retries, with a clock and answers the tests set. Nothing reaches Simkl.
@MainActor final class SimklRetryTests: XCTestCase {
    @MainActor private final class MemorySession: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    private var store: DiaryStore!, now = Date(timeIntervalSince1970: 1_800_000_000), aside: URL?

    override func setUp() async throws {
        // The simulator's own copy, if any, is put back after.
        let folder = SimklStorage.folder
        if FileManager.default.fileExists(atPath: folder.path) {
            let away = folder.deletingLastPathComponent().appending(path: "SimklAddOn-" + UUID().uuidString)
            try FileManager.default.moveItem(at: folder, to: away); aside = away
        }
        store = DiaryStore(sessionStorage: MemorySession(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        var config = ExternalProviderConfig(provider: .simkl)
        config.clientId = "test"; config.accessToken = "test"; config.enabled = true; config.connection = .signIn
        XCTAssertTrue(store.updateProviderConfig(config))
        // Known already, so TMDB and Simkl's search aren't asked.
        SimklStorage.save(Dictionary(uniqueKeysWithValues: (1...3).map { ("movie:\($0)", SimklExternalIDs(imdb: nil, tvdb: nil)) }), "external.json")
        SimklStorage.save(Dictionary(uniqueKeysWithValues: (1...3).map { ("movie:\($0)", SimklMirror.SimklMatchRecord(match: .init(simkl: 100 + $0, kind: "movie"), at: .now)) }), "titles.json")
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: SimklStorage.folder)
        if let aside { try FileManager.default.moveItem(at: aside, to: SimklStorage.folder) }
        store = nil
    }
    private func save(_ jobs: [SimklJob]) { SimklStorage.save(SimklQueue(jobs: jobs), "queue.json") }
    private func rate(_ tmdb: Int) -> SimklJob { SimklJob(kind: .rate, tmdb: tmdb, movie: true, name: "Film \(tmdb)", rating: 8) }
    /// A mirror as the app makes it on launch: from what's on the iPhone.
    private func launch() -> SimklMirror {
        let mirror = SimklMirror(clock: { [weak self] in self?.now ?? .now })
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [SimklStub.self]
        mirror.session = URLSession(configuration: config)
        return mirror
    }

    func testAnUnavailableSimklIsTriedAgainAfterItsWaitNotBefore() async {
        save([rate(1)]); SimklStub.state.reset { _ in .status(503, [:]) }
        let mirror = launch()
        await mirror.resume(store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1); XCTAssertEqual(mirror.nextTry, now.addingTimeInterval(30))
        await mirror.resume(store: store); await mirror.resume(store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1, "no loop while it waits")
        SimklStub.state.reset { _ in .ok }; now += 31
        await mirror.resume(store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1); XCTAssertTrue(mirror.queue.jobs.isEmpty); XCTAssertNil(mirror.nextTry)
    }
    /// Swiped out of Sync Centre: never sent, and still gone at the next launch.
    func testADeletedEditIsNeverSent() async {
        save([rate(1), rate(2)]); SimklStub.state.reset { _ in .ok }
        let mirror = launch(), first = mirror.queue.jobs[0].id
        XCTAssertEqual(mirror.drop(first), .deleted); XCTAssertEqual(mirror.drop(first), .gone); XCTAssertEqual(mirror.drop("gone"), .gone)
        let next = launch()
        XCTAssertEqual(next.queue.jobs.map(\.tmdb), [2])
        await next.resume(store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1); XCTAssertTrue(next.queue.jobs.isEmpty)
    }
    func testLongWaitsAreStillKeptAndLookedAtInSlices() {
        XCTAssertEqual(SimklMirror.nap(until: now.addingTimeInterval(6 * 3_600), now: now), 900)
        XCTAssertEqual(SimklMirror.nap(until: now.addingTimeInterval(40), now: now), 40)
        XCTAssertEqual(SimklMirror.nap(until: now.addingTimeInterval(-500), now: now), 2, "a past time never spins")
    }
    func testSimklsRetryAfterHoldsTheWholeAccountEvenByHand() async {
        save([rate(1), rate(2)]); SimklStub.state.reset { _ in .status(429, ["Retry-After": "3600"]) }
        let mirror = launch()
        await mirror.resume(store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1); XCTAssertTrue(mirror.pause.asked)
        await mirror.resume(store: store, fresh: true)
        await mirror.retryOne(mirror.queue.jobs[1].id, store: store)
        XCTAssertEqual(SimklStub.state.sent.count, 1, "opening the app or Retry doesn't go round Simkl's own time")
        // Closed and opened again: the wait is still known.
        let next = launch()
        await next.resume(store: store, fresh: true)
        XCTAssertEqual(SimklStub.state.sent.count, 1); XCTAssertEqual(next.nextTry, now.addingTimeInterval(3_600))
        SimklStub.state.reset { _ in .ok }; now += 3_601
        await next.resume(store: store)
        XCTAssertTrue(next.queue.jobs.isEmpty)
    }
    func testOfflineNeverUsesUpAnEditsTries() async {
        save([rate(1)]); SimklStub.state.reset { _ in .error(.notConnectedToInternet) }
        let mirror = launch()
        for _ in 0..<15 { await mirror.resume(store: store); now += 1_000 }
        XCTAssertEqual(SimklStub.state.sent.count, 15)
        XCTAssertEqual(mirror.queue.jobs.map(\.attempts), [0]); XCTAssertTrue(mirror.notKept.isEmpty)
        SimklStub.state.reset { _ in .ok }
        await mirror.resume(store: store, fresh: true)
        XCTAssertTrue(mirror.queue.jobs.isEmpty)
    }
    func testComingBackOnlineDoesNotWaitOutTheBackoff() async {
        save([rate(1)]); SimklStub.state.reset { _ in .error(.networkConnectionLost) }
        let mirror = launch()
        await mirror.resume(store: store)
        SimklStub.state.reset { _ in .ok }
        await mirror.resume(store: store); XCTAssertEqual(mirror.queue.jobs.count, 1)
        await mirror.resume(store: store, fresh: true); XCTAssertTrue(mirror.queue.jobs.isEmpty)
    }
    func testAFailingTitleDoesNotKeepTheOthers() async {
        var bad = rate(1); bad.attempts = 3; bad.lastError = "Simkl answered HTTP 500."
        save([bad, rate(2), rate(3)])
        // Only the request with film 1 fails.
        SimklStub.state.reset { $0.contains("101") ? .status(500, [:]) : .ok }
        let mirror = launch()
        await mirror.resume(store: store); now += 31
        await mirror.resume(store: store)
        XCTAssertEqual(mirror.queue.jobs.map(\.tmdb), [1]); XCTAssertEqual(mirror.queue.jobs.first?.attempts, 4)
        XCTAssertTrue(SimklStub.state.sent.contains { $0.contains("102") && $0.contains("103") })
    }
    func testWaitsGrowAndSurviveARestart() async {
        save([rate(1)]); SimklStub.state.reset { _ in .status(502, [:]) }
        var waits: [TimeInterval] = []
        for _ in 0..<5 {
            let mirror = launch()
            await mirror.resume(store: store)
            guard let next = mirror.nextTry else { return XCTFail("nothing scheduled") }
            waits.append(next.timeIntervalSince(now)); now = next
        }
        XCTAssertEqual(waits, [30, 60, 120, 240, 480]); XCTAssertEqual(launch().queue.jobs.first?.attempts, 5)
    }
    func testLaterEditsOfAWaitingTitleDoNotWakeTheQueue() {
        var first = rate(1); first.notBefore = now.addingTimeInterval(600)
        var later = SimklJob(kind: .list, tmdb: 1, movie: true, name: "Film 1", list: "completed"); later.notBefore = now.addingTimeInterval(-600)
        let queue = SimklQueue(jobs: [first, later])
        XCTAssertEqual(queue.nextWake(after: now), now.addingTimeInterval(600))
    }
}
