import XCTest
@testable import TwilDiary

@MainActor final class JellyPlaybackTests: XCTestCase {
    func testCastSDKAndPickerResourcesArePackagedInTheApp() throws {
        // Static Cast needs the Objective-C categories and the resource bundles in the host app.
        for name in ["GCKCastContext", "GTMSessionFetcher"] {
            let type: AnyClass = try XCTUnwrap(NSClassFromString(name))
            XCTAssertEqual(Bundle(for: type).bundleURL, Bundle.main.bundleURL, name)
        }
        for name in ["GoogleCastCoreResources", "GoogleCastUIResources", "GoogleCastOptionalUIResources",
                     "MaterialDialogs", "GoogleSansBold", "GoogleSansMedium", "GoogleSansRegular"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "bundle"), name)
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty, name)
        }
    }

    func testEngineSwitchDoesNotUseTheNormalResumeThreshold() {
        XCTAssertNil(JellyPlayerView.startPosition(12, transferred: false))
        XCTAssertEqual(JellyPlayerView.startPosition(0.5, transferred: true), 0.5)
        XCTAssertEqual(JellyPlayerView.startPosition(12, transferred: true), 12)
        XCTAssertEqual(JellyPlayerView.startPosition(95, transferred: false), 95)
        XCTAssertNil(JellyPlayerView.startPosition(.nan, transferred: true))
    }

    func testCastOnlyCountsReceiverProgress() {
        XCTAssertNil(JellyCast.confirmedPosition(ticks: nil, last: nil))
        XCTAssertEqual(JellyCast.confirmedPosition(ticks: nil, last: 54), 54)
        XCTAssertEqual(JellyCast.confirmedPosition(ticks: 0, last: 54), 0)
        XCTAssertEqual(JellyCast.confirmedPosition(ticks: 910_000_000, last: 54), 91)
        XCTAssertNil(JellyCast.confirmedPosition(ticks: -1, last: 54))
    }

    func testResumeWaitsForFinalSave() async {
        let session = JellyPlaybackWrites(), id = UUID().uuidString
        var saved = false
        session.enqueue(id) {
            await Task.yield()
            saved = true
        }
        await JellyPlaybackWrites.drain(id)
        XCTAssertTrue(saved)
    }

    func testRemoteCompletionBeatsAnOlderOfflineBookmark() {
        let older = JellyPlaybackWrites.Bookmark(seconds: 63, at: Date(timeIntervalSince1970: 10))
        let newer = JellyPlaybackWrites.Bookmark(seconds: 81, at: Date(timeIntervalSince1970: 30))
        let remote = JellyfinClient.UserData(PlaybackPositionTicks: 0, Played: true, LastPlayedDate: "1970-01-01T00:00:20Z")
        XCTAssertNil(JellyPlaybackWrites.preferredPosition(remote: remote, local: older))
        XCTAssertEqual(JellyPlaybackWrites.preferredPosition(remote: remote, local: newer), 81)
        XCTAssertEqual(JellyPlaybackWrites.preferredPosition(remote: nil, local: older), 63)
        let resumed = JellyfinClient.UserData(PlaybackPositionTicks: 440_000_000, Played: false, LastPlayedDate: nil)
        XCTAssertEqual(JellyPlaybackWrites.preferredPosition(remote: resumed, local: older), 44)
    }

    func testEpisodeOrderMustBeUnambiguous() {
        XCTAssertTrue(JellyDiary.consecutive([(1, 1), (1, 2), (2, 1)]))
        XCTAssertFalse(JellyDiary.consecutive([(1, 1), (1, 1)]))
        XCTAssertFalse(JellyDiary.consecutive([(1, 1), (1, 3)]))
        XCTAssertFalse(JellyDiary.consecutive([(1, 1), (3, 1)]))
        XCTAssertFalse(JellyDiary.consecutive([(0, 1)]))
        XCTAssertTrue(JellyDiary.compatibleDates("2026-07-11T00:00:00Z", "2026-07-12"))
        XCTAssertFalse(JellyDiary.compatibleDates("2026-07-11T00:00:00Z", "2026-07-18"))
    }

    func testOnlyTemporaryServerFailuresEnterRecovery() {
        for status in [408, 502, 503, 504] { XCTAssertEqual(JellyPlayerView.served(status), .unreachable) }
        for status in [401, 403, 429] { XCTAssertEqual(JellyPlayerView.served(status), .refused) }
        XCTAssertEqual(JellyPlayerView.served(404), .missing)
    }

    func testCombinedEpisodeNeedsEveryNumberExactlyOnce() {
        XCTAssertFalse(JellyDiary.completeRange([1], covering: 1...2))
        XCTAssertFalse(JellyDiary.completeRange([1, 3], covering: 1...3))
        XCTAssertFalse(JellyDiary.completeRange([1, 1], covering: 1...2))
        XCTAssertTrue(JellyDiary.completeRange([1, 2], covering: 1...2))
    }

    func testShortVideosRequireTheEndAndRealProgress() {
        XCTAssertFalse(JellyDiary.finished(29, duration: 30, ended: false))
        XCTAssertTrue(JellyDiary.finished(29, duration: 30, ended: true))
        XCTAssertFalse(JellyDiary.finished(18, duration: 30, ended: true))
        XCTAssertFalse(JellyDiary.finished(5, duration: 0, ended: true))
        XCTAssertTrue(JellyDiary.finished(90, duration: 100, ended: false))
    }

    func testComplexSubtitleAdviceIsSelective() {
        XCTAssertTrue(JellyASSSheet.needsAdvancedRenderer(#"{\move(10,20,30,40)}Sign"#))
        XCTAssertTrue(JellyASSSheet.needsAdvancedRenderer("Please use mpv"))
        XCTAssertFalse(JellyASSSheet.needsAdvancedRenderer(#"{\i1}Hello there"#))
    }

    func testOnlyMatchingBoundedRangesAreAccepted() throws {
        let url = try XCTUnwrap(URL(string: "https://example.invalid/movie"))
        func response(_ code: Int, _ range: String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                          headerFields: ["Content-Range": range]))
        }
        let good = try response(206, "bytes 8-11/12")
        let accepted = try XCTUnwrap(JellyMPVStream.validRange(good, start: 8, limit: 4))
        XCTAssertEqual(accepted.count, 4)
        XCTAssertEqual(accepted.total, 12)
        XCTAssertNil(JellyMPVStream.validRange(good, start: 0, limit: 4))
        XCTAssertNil(JellyMPVStream.validRange(good, start: 8, limit: 3))
        XCTAssertNil(JellyMPVStream.validRange(try response(200, "bytes 8-11/12"), start: 8, limit: 4))
        XCTAssertNil(JellyMPVStream.validRange(try response(206, "bytes 8-11/10"), start: 8, limit: 4))
    }

    func testDelayedWritesDrainBeforeReopeningTheSameItem() async {
        let session = JellyPlaybackWrites(), reopened = JellyPlaybackWrites()
        let id = UUID().uuidString
        var positions: [Double] = []
        session.enqueue(id) {
            await Task.yield()
            positions.append(80)
        }
        session.enqueue(id) {
            await Task.yield()
            session.completed = true
            positions.append(0)
        }
        session.enqueue(id) { positions.append(session.resumePosition(93, duration: 100)) }
        let last = reopened.enqueue(id) { positions.append(reopened.resumePosition(95, duration: 100)) }
        await last.value
        XCTAssertEqual(positions, [80, 0, 0, 95])
    }

    func testSkippedCreditsOnlyClearProgressAfterSuccessfulCompletion() {
        let session = JellyPlaybackWrites()
        session.skippedCreditsAt = 850
        XCTAssertEqual(session.resumePosition(850, duration: 1000), 850)
        session.completed = true
        XCTAssertEqual(session.resumePosition(850, duration: 1000), 0)
        XCTAssertEqual(session.resumePosition(350, duration: 1000), 350)
    }

    /// Lists leave the picture's size out: the player still opens sideways for what's wide.
    func testThePlayerKnowsWhichWayToOpen() throws {
        func size(_ json: String) throws -> CGSize { JellyPlayerView.expectedSize(try JSONDecoder().decode(JellyfinClient.Item.self, from: Data(json.utf8))) }
        for kind in ["Movie", "Episode", "Trailer"] {
            let guess = try size(#"{"Id":"a","Type":"\#(kind)"}"#)
            XCTAssertGreaterThan(guess.width, guess.height, kind)
        }
        XCTAssertEqual(try size(#"{"Id":"a","Type":"Video"}"#), .zero, "a home video may be tall: its own size decides")
        XCTAssertEqual(try size(#"{"Id":"a","Type":"Movie","Width":1080,"Height":1920}"#), CGSize(width: 1080, height: 1920))
        XCTAssertGreaterThan(try size(#"{"Id":"a","Type":"Episode","Width":0,"Height":0}"#).width, 0)
    }

    func testAutoplayRejectsOldSeasonAndOtherSeries() throws {
        func episode(_ series: String, _ season: String, _ number: Int) throws -> JellyfinClient.Item {
            let data = try JSONSerialization.data(withJSONObject: [
                "Id": "\(series)-\(season)-\(number)", "Type": "Episode", "SeriesId": series,
                "SeasonId": season, "IndexNumber": number
            ] as [String: Any])
            return try JSONDecoder().decode(JellyfinClient.Item.self, from: data)
        }
        let first = try episode("A", "S2", 1), second = try episode("A", "S2", 2)
        let old = try episode("A", "S1", 2), other = try episode("B", "S2", 2)
        let nextSeason = try episode("A", "S3", 1)
        let pair = try JSONDecoder().decode(JellyfinClient.Item.self, from: Data(
            #"{"Id":"pair","Type":"Episode","SeriesId":"A","SeasonId":"S2","IndexNumber":1,"IndexNumberEnd":2}"#.utf8))
        let third = try episode("A", "S2", 3)
        XCTAssertEqual(JellyPlayerView.nextEpisode(after: pair, season: [second, third], following: nil)?.Id, third.Id)
        XCTAssertNil(JellyPlayerView.nextEpisode(after: pair, season: [], following: second))
        XCTAssertEqual(JellyCast.episodeQueue(after: pair, episodes: [pair, second, other, old, third, third]).map(\.Id), [third.Id])
        XCTAssertNil(JellyPlayerView.nextEpisode(after: first, season: [old, other], following: other))
        XCTAssertEqual(JellyPlayerView.nextEpisode(after: first, season: [old, second], following: nil)?.Id, second.Id)
        XCTAssertEqual(JellyPlayerView.nextEpisode(after: second, season: [old], following: nextSeason)?.Id, nextSeason.Id)
    }
}
