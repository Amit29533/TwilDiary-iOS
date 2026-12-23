import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Statistics' and History's words and numbers.
@MainActor final class StatisticsAndHistoryTests: XCTestCase {
    private func date(_ text: String) -> Date { DiaryDate.parse(text)! }

    // MARK: Statistics

    func testAPastMonthIsNotThisMonth() {
        let now = date("2026-10-23T12:00:00Z")
        XCTAssertTrue(StatsMonth(workspace: Workspace(), month: now, now: now).isCurrent)
        XCTAssertFalse(StatsMonth(workspace: Workspace(), month: date("2026-09-10T12:00:00Z"), now: now).isCurrent)
        XCTAssertTrue(StatsMonth(workspace: Workspace(), month: now, now: now, wholeYear: true).isCurrent)
        XCTAssertFalse(StatsMonth(workspace: Workspace(), month: date("2025-10-23T12:00:00Z"), now: now, wholeYear: true).isCurrent)
    }
    func testDaysBetweenWatchesCountBothEnds() {
        let calendar = DiaryDate.calendar()
        let start = calendar.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 23))!
        let end = calendar.date(from: DateComponents(year: 2026, month: 10, day: 23, hour: 1))!
        XCTAssertEqual(StatsHallOfFameCard.span(start, end), "20 days")
        XCTAssertEqual(StatsHallOfFameCard.span(start, start), "1 day")
    }
    func testChartHoursFollowTheClockChosen() {
        XCTAssertEqual(StatsWhenCard.hour(21, locale: Locale(identifier: "en_GB")), "21")
        XCTAssertEqual(StatsWhenCard.hour(21, alone: true, locale: Locale(identifier: "en_GB")), "21:00")
        XCTAssertEqual(StatsWhenCard.hour(21, locale: Locale(identifier: "en_US")).replacingOccurrences(of: "\u{202F}", with: " "), "9 PM")
        XCTAssertEqual(StatsWhenCard.hour(21, alone: true, locale: Locale(identifier: "en_US")).replacingOccurrences(of: "\u{202F}", with: " "), "9 PM")
        // "12 AM" is wide: four of those fit under the chart, not eight.
        XCTAssertEqual(StatsWhenCard.hourMarks(locale: Locale(identifier: "en_US")), [0, 6, 12, 18])
        XCTAssertEqual(StatsWhenCard.hourMarks(locale: Locale(identifier: "en_GB")), [0, 3, 6, 9, 12, 15, 18, 21])
    }
    /// Each period's numbers are kept, and a change to the diary works them out again.
    func testStatisticsAreKeptForEachPeriodUntilTheDiaryChanges() throws {
        let store = DiaryStore()
        store.workspace = PreviewData.workspace
        let now = store.now
        let week = store.statsProjection(period: .week, year: nil, at: now), all = store.statsProjection(period: .all, year: nil, at: now)
        XCTAssertEqual(week, StatsOverview(workspace: store.workspace, period: .week, now: now))
        XCTAssertEqual(all, StatsOverview(workspace: store.workspace, period: .all, now: now))
        XCTAssertEqual(store.statsProjection(period: .week, year: nil, at: now), week)
        store.workspace = Workspace()
        XCTAssertEqual(store.statsProjection(period: .all, year: nil, at: now), StatsOverview(workspace: Workspace(), period: .all, now: now))
        XCTAssertNotEqual(store.statsProjection(period: .all, year: nil, at: now), all)
    }

    // MARK: History

    func testADayInAnotherYearSaysItsYear() {
        let calendar = DiaryDate.calendar(), now = date("2026-10-23T12:00:00Z")
        XCTAssertFalse(HistoryDay.label(date("2026-03-02T12:00:00Z"), now: now, calendar: calendar).contains("2026"))
        XCTAssertTrue(HistoryDay.label(date("2024-03-02T12:00:00Z"), now: now, calendar: calendar).contains("2024"))
    }
}
