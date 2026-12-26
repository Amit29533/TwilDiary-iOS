import XCTest
@testable import TwilDiary

/// Download on a film's or show's page, and where a Continue Watching card's name leads (owner, 25 Dec 2026).
@MainActor final class JellyTitleDownloadTests: XCTestCase {
    private func item(_ fields: [String: Any]) throws -> JellyfinClient.Item {
        try JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": "a", "Name": "A"].merging(fields) { $1 }))
    }
    private func entry(_ id: String, _ state: JellyDownload.State, _ bytes: Int64 = 0, of total: Int64 = 100) throws -> JellyDownload {
        var entry = JellyDownload(item: try item(["Id": id, "Type": "Episode"]), place: "", file: "")
        entry.state = state; entry.bytes = bytes; entry.total = total
        return entry
    }

    func testAFilmsButtonSaysHowFarItIs() throws {
        func film(_ entries: [JellyDownload]) -> JellyTitleDownload.Summary { JellyTitleDownload.summary(entries, of: 1, series: false) }
        XCTAssertEqual(film([]), .init(state: nil, share: 0, title: "Download"))
        XCTAssertEqual(film([try entry("1", .waiting, 0, of: 0)]), .init(state: .loading, share: 0, title: "0%"))
        XCTAssertEqual(film([try entry("1", .loading, 42)]), .init(state: .loading, share: 0.42, title: "42%"))
        XCTAssertEqual(film([try entry("1", .paused, 42)]).title, "Paused"); XCTAssertEqual(film([try entry("1", .failed, 42)]).title, "Try again")
        XCTAssertEqual(film([try entry("1", .done, 100)]), .init(state: .done, share: 1, title: "Downloaded"))
    }
    func testAShowsButtonCountsTheSeason() throws {
        func show(_ entries: [JellyDownload], of count: Int = 4) -> JellyTitleDownload.Summary { JellyTitleDownload.summary(entries, of: count, series: true) }
        XCTAssertEqual(show([]).title, "Download")
        XCTAssertEqual(show([try entry("1", .done, 100), try entry("2", .loading, 50)]), .init(state: .loading, share: 0.75, title: "1 of 2"))
        XCTAssertEqual(show([try entry("1", .done, 100), try entry("2", .paused, 50)]).state, .paused)
        XCTAssertEqual(show([try entry("1", .failed), try entry("2", .paused)]).state, .failed); XCTAssertEqual(show([try entry("1", .failed), try entry("2", .waiting)]).state, .loading)
        // Some of the season here and nothing coming: more can be asked for.
        XCTAssertEqual(show([try entry("1", .done, 100)]), .init(state: nil, share: 0, title: "1 of 4"))
        XCTAssertEqual(show(try ["1", "2", "3", "4"].map { try entry($0, .done, 100) }), .init(state: .done, share: 1, title: "Downloaded"))
    }
    func testWhatsLeftOfASeason() throws {
        func episode(_ id: String, watched: Bool) throws -> JellyfinClient.Item { try item(["Id": id, "Type": "Episode", "UserData": ["Played": watched]]) }
        let season = [try episode("1", watched: true), try episode("2", watched: false), try episode("3", watched: false)]
        XCTAssertEqual(JellyTitleDownload.wanted(season) { _ in false }.map(\.Id), ["2", "3"])
        XCTAssertEqual(JellyTitleDownload.wanted(season) { $0 == "2" }.map(\.Id), ["3"])
        XCTAssertEqual(JellyTitleDownload.wanted([season[0]]) { _ in false }.map(\.Id), ["1"], "all watched: all of it")
    }
    // MARK: The player's More and signs

    func testARowSaysWhatItsSetTo() {
        XCTAssertEqual(JellyMoreRow.title("Upscaling", "Auto"), "Upscaling (Auto)"); XCTAssertEqual(JellyMoreRow.title("Night mode", "On"), "Night mode (On)")
        XCTAssertEqual(JellyMoreRow.title("Quality", JellyQuality.p1080.title), "Quality (1080p)"); XCTAssertEqual(JellyMoreRow.title("Sleep timer", "15 minutes"), "Sleep timer (15 min)")
        XCTAssertEqual(JellyMoreRow.title("Sleep timer", "End of episode"), "Sleep timer (end of episode)"); XCTAssertEqual(JellyMoreRow.title("Volume boost", nil), "Volume boost")
    }
    func testTracksAreNamedWithoutTheWebsite() {
        func clean(_ name: String) -> String { JellyPlayerView.withoutSites(name) }
        XCTAssertEqual(clean("English - MoviesMod.org"), "English"); XCTAssertEqual(clean("MoviesMod.org"), ""); XCTAssertEqual(clean("[YTS.MX] English SDH"), "English SDH")
        XCTAssertEqual(clean("www.site-name.com | Forced"), "Forced"); XCTAssertEqual(clean("Signs & Songs (https://subs.example.net)"), "Signs & Songs")
        // Not a website.
        for name in ["Surround 5.1", "E-AC-3 7.1 Atmos", "Dr. Stone commentary", "H.265", "Vol. 2", "Commentary by J.J. Abrams"] { XCTAssertEqual(clean(name), name) }
        // Told apart when that leaves them the same.
        XCTAssertEqual(JellyPlayerView.numbered(["English", "Spanish", "Spanish", "Spanish"]), ["English", "Spanish", "Spanish 2", "Spanish 3"])
        XCTAssertEqual(JellyPlayerView.numbered(["Spanish · SRT", "Spanish · SRT", "Spanish · PGS"]), ["Spanish · SRT", "Spanish 2 · SRT", "Spanish · PGS"])
        XCTAssertEqual(JellyMoreRow.title("Audio", "Japanese · AAC Stereo"), "Audio (Japanese)")
    }
    func testOnlyWhatsWorkingHasASign() {
        func signs(from: Int? = nil, fps: Double = 23.976, motion: Bool = false, hdr: Bool = false, smooth: Int = 0, resolution: String? = nil) -> [String] {
            JellyPictureSigns.signs(upscaledFrom: from, fps: fps, motion: motion, hdr: hdr, smooth: smooth, resolution: resolution).map(\.text)
        }
        XCTAssertEqual(signs(), [])
        XCTAssertEqual(signs(from: 720, motion: true, hdr: true), ["From 720p", "24 → 48 fps", "SDR → HDR"])
        XCTAssertEqual(signs(motion: true), ["24 → 48 fps"]); XCTAssertEqual(signs(fps: 25, motion: true), ["25 → 50 fps"])
        // mpv's own.
        XCTAssertEqual(signs(smooth: 60, resolution: "FSR"), ["FSR", "24 → 60 fps"]); XCTAssertEqual(signs(fps: 0, smooth: 60), ["60 fps"])
        XCTAssertEqual(signs(fps: 59.94, smooth: 60), [], "nothing is added to a 60 fps video")
        let spoken = JellyPictureSigns.signs(upscaledFrom: 720, fps: 24, motion: true, hdr: true, smooth: 0, resolution: nil).map(\.spoken)
        XCTAssertEqual(spoken, ["Upscaled from 720p", "24 to 48 frames a second", "SDR to HDR"])
    }

    func testWhereACardsNameLeads() throws {
        XCTAssertEqual(JellySpace.page(try item(["Id": "m", "Type": "Movie", "Name": "Taxi Driver"])), JellyDetailRoute(id: "m", name: "Taxi Driver"))
        XCTAssertEqual(JellySpace.page(try item(["Id": "e", "Type": "Episode", "SeriesId": "s", "SeriesName": "Frieren"])), JellyDetailRoute(id: "s", name: "Frieren"), "an episode's show")
        XCTAssertNil(JellySpace.page(try item(["Type": "Video"])), "a video of your own has no page: it plays")
    }
}
