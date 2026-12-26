import XCTest
import TwilDiaryCore
@testable import TwilDiary

/// Tapping Force Match (or Make … match) starts a continued processing task first. Before the
/// fix, the app registered only the "<bundle id>.match.*" pattern and then submitted a concrete
/// "<bundle id>.match.<uuid>", which BGTaskScheduler rejects with an assertion failure
/// (`_handleSubmissionWithoutRegistrationForTaskRequest`) that ends the app at once.
@MainActor final class MatchInBackgroundTests: XCTestCase {
    func testStartingMatchesRegistersEachBeforeSubmitting() async throws {
        let matches = MatchInBackground.shared
        for run in 1...2 {
            matches.begin("Force Match · MDBList \(run)", provider: .mdblist)
            for step in 0..<4 {
                try await Task.sleep(for: .milliseconds(250))
                matches.count(step, of: 4)
                matches.update("Changing \(step + 1) of 4")
            }
            XCTAssertFalse(matches.expired)
            matches.end("Done", success: true)
        }
    }
    /// iOS says "time's up" for a background sync from a thread of its own. A closure of the main actor called there ends
    /// the app under Swift 6: that's how each sync iOS woke the app for ended (found 26 Dec 2026).
    func testTimesUpCanComeFromAnyThread() async {
        let work = Task<Void, Never> { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) } }
        let said = expectation(description: "Said done"), after = expectation(description: "Then the rest, on the main actor")
        let handler = BackgroundSyncCoordinator.expiry(work, finish: { said.fulfill() }, then: { MainActor.assertIsolated(); after.fulfill() })
        DispatchQueue.global(qos: .utility).async { handler() }
        await fulfillment(of: [said, after], timeout: 3)
        await work.value; XCTAssertTrue(work.isCancelled, "The sync is stopped")
    }
}
