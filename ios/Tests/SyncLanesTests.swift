import XCTest
@testable import TwilDiary

/// One slow, offline or busy service holds up nothing but itself.
@MainActor final class SyncLanesTests: XCTestCase {
    private final class Log { var lines: [String] = [] }

    /// A service that never answers until it's let go (or stopped).
    private func stuck(_ log: Log, _ name: String, until gate: SyncGate) -> SyncLanes.Work {
        { log.lines.append(name + " began"); await gate.wait(atMost: .seconds(30)); log.lines.append(name + (Task.isCancelled ? " stopped" : " ended")) }
    }

    func testAStuckServiceDoesNotHoldTheOthers() async {
        let log = Log(), slow = SyncGate()
        let run = Task { await SyncLanes.run([stuck(log, "slow", until: slow), { log.lines.append("one") }, { log.lines.append("two") }]) }
        let done = await waitForRegressionCondition { log.lines.contains("one") && log.lines.contains("two") }
        XCTAssertTrue(done); XCTAssertFalse(log.lines.contains("slow ended"))
        slow.open(); await run.value
        XCTAssertTrue(log.lines.contains("slow ended"), "it still runs to its end")
    }
    func testWorkThatNeedsTheDiaryWaitsForIt() async {
        let log = Log(), read = SyncGate()
        let run = Task {
            await SyncLanes.run(diary: { await read.wait(atMost: .seconds(30)); log.lines.append("diary") },
                                afterDiary: [{ log.lines.append("needs it") }], independent: [{ log.lines.append("doesn’t") }], limit: .seconds(30))
        }
        let independent = await waitForRegressionCondition { log.lines == ["doesn’t"] }
        XCTAssertTrue(independent)
        read.open(); await run.value
        XCTAssertEqual(log.lines, ["doesn’t", "diary", "needs it"])
    }
    func testASlowDiaryHoldsItsOwnWorkOnlySoLong() async {
        let log = Log(), read = SyncGate()
        let run = Task {
            await SyncLanes.run(diary: stuck(log, "diary", until: read), afterDiary: [{ log.lines.append("backup") }], independent: [], limit: .milliseconds(60))
        }
        let done = await waitForRegressionCondition { log.lines.contains("backup") }
        XCTAssertTrue(done, "past the limit it uses the diary already here"); XCTAssertFalse(log.lines.contains("diary ended"))
        read.open(); await run.value
    }
    func testLeavingTheAppStopsEveryLane() async {
        let log = Log(), never = SyncGate()
        let run = Task {
            await SyncLanes.run(diary: stuck(log, "diary", until: never), afterDiary: [{ log.lines.append("after") }],
                                independent: [stuck(log, "tracker", until: never)], limit: .seconds(30))
        }
        let began = await waitForRegressionCondition { log.lines.contains("diary began") && log.lines.contains("tracker began") }
        XCTAssertTrue(began)
        run.cancel(); await run.value
        XCTAssertTrue(log.lines.contains("diary stopped") && log.lines.contains("tracker stopped"))
        XCTAssertFalse(log.lines.contains("after"), "nothing new starts once it's stopped")
    }
    func testTheGate() async {
        let gate = SyncGate()
        let early = await gate.wait(atMost: .milliseconds(20))
        XCTAssertFalse(early)
        gate.open()
        let late = await gate.wait(atMost: .seconds(30))
        XCTAssertTrue(late)
    }

    // MARK: What the Profile tab's ring and the diary card say

    func testThePhaseTellsWorkFromWaiting() {
        XCTAssertEqual(SyncPhase.of(active: false, states: []), .done)
        XCTAssertEqual(SyncPhase.of(active: true, states: []), .syncing)
        XCTAssertEqual(SyncPhase.of(active: true, states: [.pending]), .syncing)
        XCTAssertEqual(SyncPhase.of(active: false, states: [.pending, .successful]), .waiting, "a retry due later isn't syncing")
        XCTAssertEqual(SyncPhase.of(active: true, states: [.pending, .failed]), .attention)
        XCTAssertEqual(SyncPhase.of(active: false, states: [.conflict]), .attention)
    }
}
