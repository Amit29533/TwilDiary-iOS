import Foundation
import Testing
@testable import TwilDiaryCore
import TwilDiaryTestSupport

@Test func seasonAdjustmentPreservesExistingDatesAndRevokesAllSuffixRewatches() throws {
    var workspace = SampleWorkspace.make()
    let title = try #require(workspace.titles.first)
    let episodes = workspace.episodes.filter { $0.titleId == title.id && $0.season == 1 }.sorted { $0.number < $1.number }
    var rewatch = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(workspace.events[1])) as? [String: Any])
    rewatch["id"] = "fixture-rewatch"; rewatch["operationId"] = "fixture-rewatch-operation"
    workspace.events.append(try JSONDecoder().decode(WatchEvent.self, from: JSONSerialization.data(withJSONObject: rewatch)))
    let lowering = try SeasonAdjustment.plan(workspace: workspace, titleID: title.id, season: 1, count: 1, today: "2026-10-23")
    #expect(lowering.record.isEmpty)
    #expect(lowering.revoke.count == 2)
    #expect(lowering.revoke.allSatisfy { $0.episodeId == episodes[1].id })
    let increasing = try SeasonAdjustment.plan(workspace: workspace, titleID: title.id, season: 1, count: 3, today: "2026-10-23")
    #expect(increasing.revoke.isEmpty)
    #expect(increasing.record.map(\.id) == [episodes[2].id])
    #expect(workspace.events[0].watchedAt == SampleWorkspace.make().events[0].watchedAt)
}

@Test func seasonCountKeepsSparseHistory() throws {
    let first = try #require(SampleWorkspace.make().episodes.first)
    let template = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
    let episodes = try (1...6).map { number -> Episode in
        var copy = template
        copy["id"] = "e\(number)"; copy["number"] = number; copy["season"] = 1
        return try JSONDecoder().decode(Episode.self, from: JSONSerialization.data(withJSONObject: copy))
    }
    let watched: Set<String> = ["e2", "e4"]
    // Let go where it started: nothing changes (it used to record E1 and revoke E4).
    let same = SeasonAdjustment.change(episodes: episodes, watched: watched, count: 2)
    #expect(same.add.isEmpty && same.remove.isEmpty)
    // Up one: the earliest unwatched episode; E2 and E4 stay.
    let up = SeasonAdjustment.change(episodes: episodes, watched: watched, count: 3)
    #expect(up.add.map(\.id) == ["e1"] && up.remove.isEmpty)
    // Down one: the latest watched episode only.
    let down = SeasonAdjustment.change(episodes: episodes, watched: watched, count: 1)
    #expect(down.add.isEmpty && down.remove.map(\.id) == ["e4"])
    // All and none.
    #expect(SeasonAdjustment.change(episodes: episodes, watched: watched, count: 6).add.map(\.id) == ["e1", "e3", "e5", "e6"])
    #expect(SeasonAdjustment.change(episodes: episodes, watched: watched, count: 0).remove.map(\.id) == ["e2", "e4"])
}

/// Completed on a season still airing, or a drag to the end of its line: what's out, never what's to come.
@Test func onlyEpisodesThatAreOutAreMarked() throws {
    let first = try #require(SampleWorkspace.make().episodes.first)
    let template = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
    func season(_ days: [String?]) throws -> [Episode] {
        try days.enumerated().map { index, day in
            var copy = template
            copy["id"] = "e\(index + 1)"; copy["number"] = index + 1; copy["season"] = 1; copy["airedOn"] = day
            return try JSONDecoder().decode(Episode.self, from: JSONSerialization.data(withJSONObject: copy))
        }
    }
    let airing = try season(["2026-10-01", "2026-10-08", nil, "2026-10-22", "2026-10-29", "2026-11-05"]), today = "2026-10-23"
    #expect(SeasonAdjustment.change(episodes: airing, watched: [], count: 6, today: today).add.map(\.id) == ["e1", "e2", "e4"])
    // Three out, as "Mark season as watched" asks: the one without a date doesn't take the last one's place.
    #expect(SeasonAdjustment.change(episodes: airing, watched: [], count: 3, today: today).add.map(\.id) == ["e1", "e2", "e4"])
    #expect(SeasonAdjustment.change(episodes: airing, watched: ["e1", "e2", "e4"], count: 6, today: today).add.isEmpty)
    // Taking away is as it was, one marked too early included; and a season with no dates at all can still be marked.
    #expect(SeasonAdjustment.change(episodes: airing, watched: ["e1", "e5"], count: 1, today: today).remove.map(\.id) == ["e5"])
    #expect(SeasonAdjustment.change(episodes: try season([nil, nil, nil]), watched: [], count: 3, today: today).add.count == 3)
}

@Test func seasonAdjustmentRejectsInvalidAndFutureEpisodesBeforePlanningAnyWrites() throws {
    let workspace = SampleWorkspace.make(), title = try #require(SampleWorkspace.make().titles.first)
    #expect(throws: SeasonAdjustment.AdjustmentError.self) {
        try SeasonAdjustment.plan(workspace: workspace, titleID: title.id, season: 1, count: 5, today: "2026-10-23")
    }
    #expect(throws: SeasonAdjustment.AdjustmentError.self) {
        try SeasonAdjustment.plan(workspace: workspace, titleID: title.id, season: 1, count: 3, today: "1900-01-01")
    }
    #expect(!SeasonAdjustment.validDay("2026-02-30"))
    #expect(!SeasonAdjustment.validDay("2026-2-01"))
    #expect(!SeasonAdjustment.validDay("+123-02-01"))
    #expect(SeasonAdjustment.validDay("2024-02-29"))
    #expect(!SeasonAdjustment.validDay("2025-02-29"))
    // The arithmetic path agrees with the calendar on month lengths and century leap years.
    #expect(SeasonAdjustment.validDay("2000-02-29") && !SeasonAdjustment.validDay("1900-02-29") && !SeasonAdjustment.validDay("2100-02-29"))
    #expect(SeasonAdjustment.validDay("2026-04-30") && !SeasonAdjustment.validDay("2026-04-31") && SeasonAdjustment.validDay("2026-12-31"))
    #expect(!SeasonAdjustment.validDay("2026-00-10") && !SeasonAdjustment.validDay("2026-13-01") && !SeasonAdjustment.validDay("2026-01-00"))
    #expect(!SeasonAdjustment.validDay("2026-01-011") && !SeasonAdjustment.validDay("0000-01-01"))
}
