import SwiftUI
import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// TMDB with more titles than anyone could swipe through, each with a trailer, two clips and a teaser,
/// and no channels: what Cines shows is only up to Cines.
private final class CinesStub: URLProtocol, @unchecked Sendable {
    /// The titles' videos can't be asked for; YouTube says the clips play.
    nonisolated(unsafe) static var offline = false
    nonisolated(unsafe) static var plays = false
    override class func canInit(with request: URLRequest) -> Bool { ["api.themoviedb.org", "www.youtube.com", "www.googleapis.com"].contains(request.url?.host() ?? "") }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        var body: String?
        let parts = url.path().split(separator: "/").map(String.init)
        if url.host() == "api.themoviedb.org" {
            if parts.last == "videos", Self.offline { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)); return }
            if parts.last == "videos", parts.count == 4 {
                let id = parts[2]
                func video(_ key: String, _ type: String, _ name: String) -> String {
                    #"{"site":"YouTube","key":"\#(key)\#(id)","type":"\#(type)","name":"\#(name)","official":true,"iso_639_1":"en","published_at":"2026-01-01"}"#
                }
                body = #"{"results":["# + [video("trail-", "Trailer", "Official Trailer"), video("clipa-", "Clip", "A scene"), video("clipb-", "Clip", "Another"), video("tease-", "Teaser", "Teaser")].joined(separator: ",") + "]}"
            } else {
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let page = Int(query.first { $0.name == "page" }?.value ?? "1") ?? 1
                let movie = parts.contains("movie") || parts.contains("all")
                // Twenty a page, the same ones each time a page is asked for, as TMDB answers.
                let start = Int(SeededRandom.hash(parts.joined() + (query.first { $0.name == "sort_by" }?.value ?? "")) % 50) * 1_000 + page * 20
                let items = (0..<20).map { index in
                    #"{"id":\#(start + index + 1),"media_type":"\#(movie ? "movie" : "tv")","\#(movie ? "title" : "name")":"Title \#(start + index)","genre_ids":[\#([18, 35, 53, 878, 27][index % 5])],"original_language":"en","popularity":10,"vote_average":\#(6 + Double(index % 4)),"vote_count":900,"release_date":"2020-01-01"}"#
                }
                body = #"{"results":["# + items.joined(separator: ",") + "]}"
            }
        }
        if Self.plays, parts.last == "oembed" { body = #"{"author_name":"Studio"}"# }
        guard let response = HTTPURLResponse(url: url, statusCode: body == nil ? 404 : 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((body ?? "").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Cines never shows the same video twice, and rests a title between its clips (owner, 24 December 2026:
/// "I keep on seeing same video on them everyday or after few scrolls").
@MainActor final class CinesPicksTests: XCTestCase {
    @MainActor private final class MemorySessionStorage: SessionStoring {
        func read() -> AccessCredential? { nil }
        func save(_ credential: AccessCredential) throws {}
        func delete() {}
    }
    private var file: URL!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    override func setUp() async throws { file = FileManager.default.temporaryDirectory.appending(path: "cines-" + UUID().uuidString + ".json") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: file) }
    private func memory() -> CinesMemory { CinesMemory(file: file, now: { [weak self] in self?.now ?? .now }) }
    private func clip(_ id: String, title: Int = 1, kind: String = "Official trailer", video: String? = nil, genres: [String] = ["Drama"]) -> CinesClip {
        CinesClip(id: id, kind: kind, name: "Title \(title)", year: 2020, route: CatalogRoute(kind: .tv, id: title), anime: false, genres: genres, poster: nil, backdrop: nil, video: video)
    }
    private func title(_ id: Int, _ genres: [String], rating: Double? = 7, votes: Int = 1_000, kind: MediaKind = .tv) -> CinesFeed.Candidate {
        CinesFeed.Candidate(route: CatalogRoute(kind: kind, id: id), name: "T\(id)", year: 2020, anime: false, genres: genres, poster: nil, backdrop: nil, popularity: 1, rating: rating, votes: votes)
    }

    // MARK: Memory

    func testAClipSeenIsRememberedAcrossLaunchesUnderAnyUpload() async {
        let first = memory()
        first.shown(clip("aaaaaa", video: "Season 3 | Official Trailer | Netflix"))
        await BackgroundFiles.finish()
        let next = memory()
        XCTAssertTrue(next.seen(clip("aaaaaa", video: "Season 3 | Official Trailer | Netflix")))
        XCTAssertTrue(next.seen(clip("bbbbbb", video: "Title 1: Season 3 | Official Trailer")), "the same trailer from another channel")
        XCTAssertEqual(CinesPicks.stamps(CinesClip(id: "x", kind: "Trailer", name: "3 Body Problem", year: 2024, route: CatalogRoute(kind: .tv, id: 9), anime: false, genres: [], poster: nil, backdrop: nil,
                                                    video: "3 Body Problem: Season 2 | Official Trailer | Netflix")), ["x", "tv:9|trailer|2", "tv:9|trailer|2@"])
        XCTAssertFalse(next.seen(clip("cccccc", video: "Season 4 | Official Trailer")), "another season's")
        XCTAssertFalse(next.seen(clip("dddddd", kind: "Clip", video: "A scene")))
    }
    /// A new season's trailer has no number in its name either: when it was put up tells it from the last one.
    func testANewSeasonsUnnumberedTrailerIsNew() {
        func trailer(_ id: String, _ day: String?, _ kind: MediaKind = .tv) -> CinesClip {
            CinesClip(id: id, kind: "Official trailer", name: "Dark", year: 2017, route: CatalogRoute(kind: kind, id: 7), anime: false, genres: [], poster: nil, backdrop: nil, video: "Official Trailer", published: day)
        }
        let memory = memory()
        memory.shown(trailer("one", "2022-02-18T10:00:00.000Z"))
        XCTAssertTrue(memory.seen(trailer("one-again", "2022-03-02T10:00:00.000Z")), "put up again a few days on")
        XCTAssertTrue(memory.seen(trailer("undated", nil)), "from a channel that gives no date")
        XCTAssertFalse(memory.seen(trailer("two", "2025-01-10T10:00:00.000Z")), "the next season's")
        memory.shown(trailer("film", "2022-02-18T10:00:00.000Z", .movie)); XCTAssertTrue(memory.seen(trailer("film-2", "2025-01-10T10:00:00.000Z", .movie)), "a film has no seasons")
        let other = self.memory(); other.shown(trailer("channel", nil)); XCTAssertTrue(other.seen(trailer("dated", "2025-12-10T10:00:00.000Z")))
    }
    func testATitleRestsLongerEachTimeItComes() {
        let memory = memory(), route = CatalogRoute(kind: .tv, id: 1)
        XCTAssertTrue(memory.mayShow(route))
        memory.shown(clip("a1"))
        XCTAssertFalse(memory.mayShow(route), "not again a few swipes later")
        now += 86_400; XCTAssertFalse(memory.mayShow(route), "nor tomorrow")
        now += 4 * 86_400; XCTAssertTrue(memory.mayShow(route))
        memory.shown(clip("a2")); now += 5 * 86_400
        XCTAssertFalse(memory.mayShow(route), "the second time, ten days"); now += 6 * 86_400; XCTAssertTrue(memory.mayShow(route))
    }
    func testWhatYouWatchComesBackSoonerAndWhatYouSkipLater() {
        let memory = memory()
        memory.shown(clip("a", title: 1)); memory.left(clip("a", title: 1), share: 1.4, seconds: 60); memory.planned(clip("a", title: 1))
        memory.shown(clip("b", title: 2, genres: ["Horror"])); for _ in 0..<3 { memory.left(clip("b", title: 2, genres: ["Horror"]), share: 0.02, seconds: 1) }
        now += 3 * 86_400
        XCTAssertTrue(memory.mayShow(CatalogRoute(kind: .tv, id: 1))); XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 2)))
        now += 30 * 86_400; XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 2)))
        XCTAssertGreaterThan(memory.saved.genres["drama"] ?? 0, 0); XCTAssertLessThan(memory.saved.genres["horror"] ?? 0, 0)
        memory.hide(clip("c", title: 3)); now += 400 * 86_400
        XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 3)), "Not for me is for good")
        memory.unhide(clip("c", title: 3).route); XCTAssertTrue(memory.mayShow(CatalogRoute(kind: .tv, id: 3)))
        XCTAssertNil(CinesPicks.verdict(share: 0.2, seconds: 12), "a look says nothing")
    }
    /// Hidden titles are listed by name, the latest first, and one shown again is as it was before.
    func testHiddenTitlesAreListedAndBroughtBack() async {
        let memory = memory()
        memory.shown(clip("a", title: 1)); now += 60
        memory.hide(clip("a", title: 1)); let taste = memory.saved.genres["drama"] ?? 0; now += 60; memory.shown(clip("b", title: 2)); memory.hide(clip("b", title: 2)); memory.hide(clip("b", title: 2))
        XCTAssertEqual(memory.hiddenTitles.map(\.name), ["Title 2", "Title 1"]); XCTAssertEqual(memory.liking(CatalogRoute(kind: .tv, id: 2)), -1, "hidden twice counts once")
        await BackgroundFiles.finish()
        let next = self.memory()
        XCTAssertEqual(next.hiddenTitles, memory.hiddenTitles)
        next.unhide(CatalogRoute(kind: .tv, id: 1))
        XCTAssertEqual(next.hiddenTitles.map(\.name), ["Title 2"]); XCTAssertEqual(next.liking(CatalogRoute(kind: .tv, id: 1)), 0); XCTAssertGreaterThan(next.saved.genres["drama"] ?? 0, taste * 2)
        next.unhide(CatalogRoute(kind: .tv, id: 7)); XCTAssertEqual(next.liking(CatalogRoute(kind: .tv, id: 7)), 0, "one that wasn't hidden is left alone")
        XCTAssertEqual(CinesPicks.route("movie:12"), CatalogRoute(kind: .movie, id: 12)); XCTAssertNil(CinesPicks.route("movie:")); XCTAssertNil(CinesPicks.route("song:4"))
    }
    /// Start fresh: what you've seen can come again; what you hid can't, and your taste is kept.
    func testStartFreshBringsBackWhatYouHaveSeen() {
        let memory = memory()
        memory.shown(clip("a", title: 1)); memory.planned(clip("a", title: 1)); memory.shown(clip("b", title: 2)); memory.hide(clip("b", title: 2)); _ = memory.nextPage("popular", last: 9)
        XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 1))); XCTAssertTrue(memory.seen(clip("a", title: 1)))
        memory.startFresh()
        XCTAssertTrue(memory.mayShow(CatalogRoute(kind: .tv, id: 1))); XCTAssertFalse(memory.seen(clip("a", title: 1))); XCTAssertEqual(memory.nextPage("popular", last: 9), 1)
        XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 2))); XCTAssertEqual(memory.hiddenTitles.map(\.name), ["Title 2"]); XCTAssertEqual(memory.liking(CatalogRoute(kind: .tv, id: 1)), 1)
        memory.shown(clip("a", title: 1)); XCTAssertFalse(memory.mayShow(CatalogRoute(kind: .tv, id: 1)), "and then it rests as ever")
    }
    func testANewVisitIsAWhileAfterTheLast() {
        let memory = memory()
        XCTAssertTrue(memory.visit()); now += 600; XCTAssertFalse(memory.visit(), "straight back: where you were")
        now += 3_600; XCTAssertTrue(memory.visit())
    }
    func testSourcesGoOnFromWhereTheyWereLeft() {
        let memory = memory()
        XCTAssertEqual((0..<4).map { _ in memory.nextPage("popular", last: 3) }, [1, 2, 3, 1])
        memory.putBack("popular"); XCTAssertEqual(memory.nextPage("popular", last: 3), 1, "one that couldn't be read is asked for again")
    }

    // MARK: Rules

    func testWholeEpisodesAreLeftOut() {
        XCTAssertFalse(CinesPicks.isClip("DANDIVINE - Episode 12 [English Sub]", seconds: nil)); XCTAssertFalse(CinesPicks.isClip("A scene", seconds: 1_440))
        XCTAssertFalse(CinesPicks.isClip("Haikyu!! | Full Episode | Season 1", seconds: nil))
        XCTAssertFalse(CinesPicks.isClip("The Official Gilded Age Podcast | Episode 8, “Break the Glass” | HBO", seconds: nil)); XCTAssertFalse(CinesPicks.isClip("CITY THE ANIMATION | On Blu-ray", seconds: nil))
        XCTAssertTrue(CinesPicks.isClip("Severance | Season 2 Episode 4 | Official Clip", seconds: 95)); XCTAssertTrue(CinesPicks.isClip("Official Trailer", seconds: nil))
        XCTAssertEqual(CinesYouTube.seconds("PT24M10S"), 1_450); XCTAssertEqual(CinesYouTube.seconds("PT59S"), 59); XCTAssertEqual(CinesYouTube.seconds("P0D"), 0)
    }
    func testGenresGoByOneName() {
        XCTAssertEqual(CinesPicks.genres("Sci-Fi & Fantasy"), ["sci-fi", "fantasy"]); XCTAssertEqual(CinesPicks.genres("Science Fiction"), ["sci-fi"])
        XCTAssertEqual(CinesPicks.genres("Action & Adventure"), ["action", "adventure"]); XCTAssertTrue(CinesPicks.genres("Animation").isEmpty)
    }
    func testWhatSuitsYouComesFirstMostOfTheTimeAndInTurns() {
        let taste = CinesPicks.Taste(genres: ["drama": 1, "horror": -0.8, "comedy": 0.3], kinds: ["show": 1])
        XCTAssertGreaterThan(CinesPicks.score(title(1, ["Drama"]), taste: taste, liking: 0), CinesPicks.score(title(2, ["Horror"]), taste: taste, liking: 0))
        XCTAssertGreaterThan(CinesPicks.score(title(1, ["Drama"], rating: 9), taste: taste, liking: 0), CinesPicks.score(title(2, ["Drama"], rating: 5), taste: taste, liking: 0))
        XCTAssertLessThan(CinesPicks.score(title(1, ["Drama"], rating: 10, votes: 2), taste: taste, liking: 0), CinesPicks.score(title(2, ["Drama"], rating: 8.4, votes: 5_000), taste: taste, liking: 0),
                          "two votes of ten aren't a masterpiece")
        var random = SeededRandom(seed: 7), dramas = 0, orders = Set<[Int]>()
        for _ in 0..<60 {
            let picks = (1...12).map { CinesPicks.Pick(title: title($0, $0 <= 4 ? ["Drama"] : $0 <= 8 ? ["Comedy"] : ["Horror"]), score: CinesPicks.score(title($0, $0 <= 4 ? ["Drama"] : $0 <= 8 ? ["Comedy"] : ["Horror"]), taste: taste, liking: 0)) }
            let chosen = CinesPicks.choose(4, from: picks, using: &random)
            XCTAssertEqual(Set(chosen.map(\.route.id)).count, 4); orders.insert(chosen.map(\.route.id))
            dramas += chosen.filter { $0.genres == ["Drama"] }.count
        }
        XCTAssertGreaterThan(dramas, 110, "mostly what you like"); XCTAssertLessThan(dramas, 235, "but not only"); XCTAssertGreaterThan(orders.count, 40, "and not the same each time")
    }
    func testClipsOfATitleAreKeptApart() {
        let clips = [clip("a", title: 1), clip("b", title: 1), clip("c", title: 2), clip("d", title: 3)]
        XCTAssertEqual(CinesPicks.spread(clips).map(\.id), ["a", "c", "d"])
        XCTAssertEqual(CinesPicks.spread(clips, after: [CatalogRoute(kind: .tv, id: 2)]).map(\.id), ["a", "d"])
    }
    func testATitlesVideosComeInTurnAndNoTrailerOnceYouHaveSeenIt() {
        let data = Data(#"{"results":[{"site":"YouTube","key":"clip01","type":"Clip","name":"One","official":true,"iso_639_1":"en"},{"site":"YouTube","key":"trail1","type":"Trailer","name":"Official Trailer","official":true,"iso_639_1":"en"},{"site":"YouTube","key":"clip02","type":"Clip","name":"Two","official":true,"iso_639_1":"en"},{"site":"YouTube","key":"japan1","type":"Trailer","name":"JP","official":true,"iso_639_1":"ja"}]}"#.utf8)
        var film = title(1, ["Drama"])
        XCTAssertEqual(CinesFeed.pick(data, title: film).map(\.id).first, "trail1"); XCTAssertEqual(CinesFeed.pick(data, title: film).count, 3)
        film.watched = true
        XCTAssertEqual(Set(CinesFeed.pick(data, title: film).map(\.id)), ["clip01", "clip02"])
    }

    // MARK: The page

    /// The owner kept the video's place when the rest of the page was redrawn: the middle of the screen,
    /// or as near to it as clears three buttons (this is the sum the page used before).
    func testTheVideoStaysInTheMiddleOfTheScreen() {
        func before(_ size: CGSize, _ insets: EdgeInsets, _ box: CGFloat) -> CGFloat {
            let rail: CGFloat = 218, half: CGFloat = box / 2
            let railTop: CGFloat = size.height - insets.bottom - 18 - rail
            let lowest: CGFloat = min(size.height / 2, railTop - 8 - half)
            return max(insets.top + 56 + half, lowest)
        }
        let phones: [(CGFloat, CGFloat, CGFloat)] = [(393, 852, 59), (402, 874, 62), (440, 956, 62), (375, 812, 50), (420, 912, 68)]
        for (width, height, top) in phones {
            let size = CGSize(width: width, height: height), insets = EdgeInsets(top: top, leading: 0, bottom: 34, trailing: 0)
            XCTAssertEqual(CinesView.centre(size: size, insets: insets, height: width * 9 / 16), height / 2, "\(width)")
            for zoom: CGFloat in [1, 1.25] {
                let box: CGFloat = width * 9 / 16 * zoom
                XCTAssertEqual(CinesView.centre(size: size, insets: insets, height: box), before(size, insets, box))
            }
        }
        let small = CGSize(width: 375, height: 667), insets = EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)
        XCTAssertEqual(CinesView.centre(size: small, insets: insets, height: 211), before(small, insets, 211))
        XCTAssertEqual([0, 9.9, 61, 754].map(CinesSeekBar.time), ["0:00", "0:09", "1:01", "12:34"])
    }

    // MARK: The feed

    /// The connection drops as the titles' videos are asked for: that isn't the end, and they're there after.
    func testADroppedConnectionIsNotTheEndOfTheFeed() async throws {
        URLProtocol.registerClass(CinesStub.self); defer { URLProtocol.unregisterClass(CinesStub.self); CinesStub.offline = false }
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        let feed = CinesFeed(tab: .movies, memory: memory())
        CinesStub.offline = true
        await feed.loadMore(store)
        XCTAssertTrue(feed.clips.isEmpty); XCTAssertFalse(feed.dry, "not \u{201C}That’s everything\u{201D}"); XCTAssertNotNil(feed.failure)
        CinesStub.offline = false
        await feed.loadMore(store)
        XCTAssertFalse(feed.clips.isEmpty); XCTAssertNil(feed.failure)
    }
    /// More of the same title sits sideways: its other videos, none you've had, and not the same trailer twice.
    func testATitlesOtherClipsSitSideways() async throws {
        URLProtocol.registerClass(CinesStub.self); defer { URLProtocol.unregisterClass(CinesStub.self) }
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        CinesStub.plays = true; defer { CinesStub.plays = false }
        let kept = memory(), feed = CinesFeed(tab: .movies, memory: kept)
        await feed.loadMore(store)
        let first = try XCTUnwrap(feed.clips.first), id = first.route.id, movie = CatalogRoute(kind: .movie, id: id)
        kept.shown(CinesClip(id: "clipb-\(id)", kind: "Clip", name: first.name, year: nil, route: movie, anime: false, genres: [], poster: nil, backdrop: nil))
        await feed.loadSides(of: first, store)
        XCTAssertFalse((feed.sides[first.id] ?? []).isEmpty, "a scene and a teaser are left")
        XCTAssertTrue((feed.sides[first.id] ?? []).allSatisfy { $0.route == first.route && $0.id != first.id && !$0.id.hasPrefix("clipb-") })
        let short = CinesClip(id: "short1", kind: "Short", name: "S", year: nil, route: movie, anime: false, genres: [], poster: nil, backdrop: nil, short: true)
        await feed.loadSides(of: short, store); XCTAssertNil(feed.sides["short1"], "a Short has none")

        // Not for me takes its title's clips below the one on screen, and leaves those above where they are.
        let clips = feed.clips
        feed.drop(clips[3].route, below: clips[3].id); XCTAssertEqual(feed.clips, clips, "the one on screen stays until you've swiped on")
        feed.drop(clips[5].route, below: clips[3].id); XCTAssertEqual(feed.clips, clips.filter { $0.id != clips[5].id })
        feed.reset(); XCTAssertTrue(feed.clips.isEmpty); XCTAssertTrue(feed.sides.isEmpty); XCTAssertFalse(feed.dry)
    }

    /// What you had under Movies isn't waiting in For you.
    func testATabForgetsWhatAnotherHasShown() async throws {
        URLProtocol.registerClass(CinesStub.self); defer { URLProtocol.unregisterClass(CinesStub.self) }
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        let kept = memory(), feed = CinesFeed(tab: .movies, memory: kept)
        await feed.loadMore(store)
        let clips = feed.clips
        XCTAssertGreaterThanOrEqual(clips.count, 8)
        for clip in clips.prefix(2) + clips[4...5] { kept.shown(clip) }
        feed.refresh(keeping: clips[1].id)
        XCTAssertEqual(feed.clips.map(\.id), (clips[0...3] + clips.dropFirst(6)).map(\.id), "the ones above you stay where they are")
        feed.startAfresh()
        XCTAssertTrue(Set(feed.clips.map(\.id)).isDisjoint(with: (clips.prefix(2) + clips[4...5]).map(\.id)))
    }

    /// Forty clips, then the app closed and opened a day later, and again: nothing comes twice, and no
    /// title is back within a dozen clips.
    func testNothingComesTwiceOverDays() async throws {
        URLProtocol.registerClass(CinesStub.self); defer { URLProtocol.unregisterClass(CinesStub.self) }
        let store = DiaryStore(sessionStorage: MemorySessionStorage(), outboxStore: MemorySyncOutboxStore(), providerSettingsStore: MemoryProviderSettingsStore())
        XCTAssertTrue(store.updateCustomTmdbToken("test"))
        store.enterPhoneOnlyForTesting()
        var videos: [String] = [], perDay: [[CatalogRoute]] = []
        for _ in 0..<3 {
            for tab in [CinesTab.forYou, .movies] {
                let kept = memory(), feed = CinesFeed(tab: tab, memory: kept)
                var at = 0
                for _ in 0..<5 {
                    await feed.loadMore(store)
                    while at < feed.clips.count { kept.shown(feed.clips[at]); at += 1 }
                }
                XCTAssertGreaterThanOrEqual(feed.clips.count, 40, "\(tab) runs dry")
                videos += feed.clips.map(\.id); perDay.append(feed.clips.map(\.route))
                await BackgroundFiles.finish()
            }
            now += 86_400
        }
        XCTAssertEqual(Set(videos).count, videos.count, "a video came twice")
        for routes in perDay { XCTAssertEqual(Set(routes).count, routes.count, "a title came twice in a day") }
    }
}
