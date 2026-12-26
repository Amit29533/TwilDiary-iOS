import Foundation
import Observation
import SwiftUI
import UIKit
import TwilDiaryCore
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Coordinates iOS background sync execution (`BGTaskScheduler` + `UIApplication.beginBackgroundTask`)
/// and streams real-time progress to the Dynamic Island (`ActivityKit`).
@MainActor @Observable final class BackgroundSyncCoordinator {
    static let shared = BackgroundSyncCoordinator()
    static let refreshTaskIdentifier = "com.amit29533.TwilDiary.sync"
    static let outboxTaskIdentifier = "com.amit29533.TwilDiary.outbox"

    private(set) var currentActivityState: SyncLiveActivityState?
    private(set) var isBackgroundTaskActive = false
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var hasRegisteredBGTasks = false

    #if canImport(ActivityKit)
    @ObservationIgnored private var liveActivityID: String?
    @ObservationIgnored private var liveActivityUpdate: Task<Void, Never>?
    #endif

    init() {}

    /// Registers `BGTaskScheduler` handlers for periodic background sync and outbox flushing.
    func registerBackgroundTasksIfNeeded(store: DiaryStore) {
        guard !hasRegisteredBGTasks else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return }
        #endif
        hasRegisteredBGTasks = true
        #if canImport(BackgroundTasks)
        Self.register(Self.refreshTaskIdentifier) { await Self.shared.handleAppRefresh(task: $0, store: store) }
        Self.register(Self.outboxTaskIdentifier) { await Self.shared.handleOutboxProcessing(task: $0, store: store) }
        // Force Match and the other matches register their own background task when they start
        // (see MatchInBackground.begin).
        #endif
    }

    #if canImport(BackgroundTasks)
    /// Made outside the main actor, as MatchInBackground's are: iOS calls these on a queue of its own, and a closure of
    /// the main actor called there ends the app under Swift 6. (These two were, so a sync iOS woke the app for ended in a
    /// crash instead: found 26 Dec 2026.) Each goes to the main actor by itself.
    private nonisolated static func register(_ identifier: String, _ run: @escaping @MainActor @Sendable (BGTask) async -> Void) {
        struct Unchecked: @unchecked Sendable { let task: BGTask }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { raw in
            let wrapped = Unchecked(task: raw)
            Task { @MainActor in await run(wrapped.task) }
        }
    }
    /// "Time's up", from iOS's queue too: the work is stopped and the task said done at once.
    nonisolated static func expiry(_ work: Task<Void, Never>, finish: @escaping @Sendable () -> Void, then: @escaping @MainActor @Sendable () -> Void) -> @Sendable () -> Void {
        {
            work.cancel()
            Task { @MainActor in then() }
            finish()
        }
    }
    #endif

    /// Schedules background refresh and outbox processing tasks with `BGTaskScheduler`.
    func scheduleBackgroundTasks(store: DiaryStore) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return }
        #endif
        #if canImport(BackgroundTasks)
        let refreshRequest = BGAppRefreshTaskRequest(identifier: Self.refreshTaskIdentifier)
        refreshRequest.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(refreshRequest)

        if let start = Self.outboxStart(store: store) {
            let processingRequest = BGProcessingTaskRequest(identifier: Self.outboxTaskIdentifier)
            processingRequest.requiresNetworkConnectivity = true
            processingRequest.requiresExternalPower = false
            processingRequest.earliestBeginDate = start
            try? BGTaskScheduler.shared.submit(processingRequest)
        }
        #endif
    }

    /// When the waiting edits are worth a background run (nil: nothing is waiting). Simkl's alone
    /// wait for the time Simkl gave.
    static func outboxStart(store: DiaryStore, now: Date = .now) -> Date? {
        let soon = now.addingTimeInterval(15 * 60)
        if store.hasWaitingEdits || JellyDiary.hasWaiting || (AniListSyncAccount.shared.canSend && !AniListSync.shared.waiting.isEmpty) { return soon }
        guard SimklAccount.shared.canSend, let simkl = SimklMirror.shared.nextTry else { return nil }
        return max(soon, simkl)
    }

    func endBackgroundExecution() {
        isBackgroundTaskActive = false
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// Updates the Dynamic Island Live Activity for a multi-provider sync or outbox batch (`Trakt`, `MDBList`, `WeTrakr`).
    func updateForProviderBatch(
        provider: SyncProviderKind,
        completed: Int,
        total: Int,
        phase: SyncLiveActivityState.Phase = .flushingOutbox
    ) {
        let state = SyncLiveActivityState.forProviderBatch(
            provider: provider,
            completed: completed,
            total: total,
            phase: phase,
            isBackgrounded: isBackgroundTaskActive
        )
        applyLiveActivityState(state)
    }

    /// A match (Force Match, or Make … match the diary) in the same Live Activity as a sync.
    func showMatch(_ state: SyncLiveActivityState) { applyLiveActivityState(state) }

    func endLiveActivity() {
        let finalState = currentActivityState
        currentActivityState = nil
        #if canImport(ActivityKit)
        guard let id = liveActivityID else { return }
        liveActivityID = nil
        enqueueLiveActivityUpdate(id: id, state: finalState, ending: true)
        #endif
    }

    private func applyLiveActivityState(_ state: SyncLiveActivityState) {
        currentActivityState = state
        #if DEBUG
        // Not in tests. One left up by the unit tests had iOS start the app again on its own, just before
        // the first screen test did: that test got a copy without its options, on the sign-in page.
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        #endif
        #if canImport(ActivityKit)
        if let id = liveActivityID {
            // Done or stuck: it says so for a moment, then goes (it never stays up asking).
            let ending = state.phase == .completed || state.phase == .failed
            if ending { liveActivityID = nil }
            enqueueLiveActivityUpdate(id: id, state: state, ending: ending)
        } else if state.phase != .completed && state.phase != .failed {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            // One at a time: any left from before (another run, a crash) goes first.
            let staleIDs = Activity<SyncLiveActivityAttributes>.activities.map(\.id)
            if !staleIDs.isEmpty {
                Task.detached(priority: .utility) {
                    for activity in Activity<SyncLiveActivityAttributes>.activities where staleIDs.contains(activity.id) {
                        await activity.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
            let attributes = SyncLiveActivityAttributes()
            liveActivityID = try? Activity.request(attributes: attributes, content: content, pushType: nil).id
        }
        #endif
    }

    #if canImport(ActivityKit)
    /// Only send value types across isolation boundaries. Each ordered operation
    /// resolves its own ActivityKit handle and keeps that handle local to its task.
    private func enqueueLiveActivityUpdate(id: String, state: SyncLiveActivityState?, ending: Bool) {
        let previous = liveActivityUpdate
        liveActivityUpdate = Task.detached(priority: .utility) {
            await previous?.value
            guard let activity = Activity<SyncLiveActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
            if ending {
                let content = state.map { ActivityContent(state: $0, staleDate: nil) }
                await activity.end(content, dismissalPolicy: state == nil ? .immediate : .after(.now.addingTimeInterval(6)))
            } else if let state {
                let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(300))
                await activity.update(content)
            }
        }
    }
    #endif

    #if canImport(BackgroundTasks)
    private func handleAppRefresh(task: BGTask, store: DiaryStore) async {
        await run(task: task, store: store, includeAnime: false)
    }

    private func handleOutboxProcessing(task: BGTask, store: DiaryStore) async {
        await run(task: task, store: store, includeAnime: true)
    }

    private func run(task: BGTask, store: DiaryStore, includeAnime: Bool) async {
        let work = Task { @MainActor in await SyncLanes.background(store, includeAnime: includeAnime) }
        // Told the time is up: the work is stopped and the task said done at once. It was said done only
        // once the work had unwound, and a request slow to notice the cancel kept iOS waiting past its
        // limit, which ends the app.
        let finisher = BackgroundTaskFinisher(task)
        task.expirationHandler = Self.expiry(work, finish: { finisher.finish(success: false) }, then: { store.suspendTraktForBackground() })
        await work.value
        finisher.finish(success: !work.isCancelled && !store.hasWaitingEdits)
        scheduleBackgroundTasks(store: store)
    }
    #endif
}

#if canImport(BackgroundTasks)
/// Says a background task is done exactly once, from the end of its work or from iOS's "time's up",
/// whichever comes first (`setTaskCompleted` twice, or never, is what iOS punishes).
final class BackgroundTaskFinisher: @unchecked Sendable {
    private let task: BGTask
    private let lock = NSLock()
    private var done = false
    init(_ task: BGTask) { self.task = task }
    func finish(success: Bool) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { task.setTaskCompleted(success: success) }
    }
}
#endif
