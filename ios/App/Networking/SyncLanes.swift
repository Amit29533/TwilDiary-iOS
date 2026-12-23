import Foundation

/// Opens once. Whoever needs what's behind it waits, but never longer than a limit.
@MainActor final class SyncGate {
    private(set) var isOpen = false
    private var sleepers: [Task<Void, Never>] = []

    func open() {
        isOpen = true
        for sleeper in sleepers { sleeper.cancel() }
        sleepers = []
    }
    /// Whether it opened in time. Cancelling the caller ends the wait.
    @discardableResult func wait(atMost limit: Duration) async -> Bool {
        guard !isOpen, !Task.isCancelled else { return isOpen }
        let sleeper = Task<Void, Never> { try? await Task.sleep(for: limit) }
        sleepers.append(sleeper)
        await withTaskCancellationHandler { await sleeper.value } onCancel: { sleeper.cancel() }
        return isOpen
    }
}

/// The app's sync work, a lane per service, so a slow or busy one holds up only itself. What a lane
/// really needs from another (a diary just read) it waits for at the gate, for a limited time.
@MainActor enum SyncLanes {
    typealias Work = @MainActor () async -> Void
    /// Long enough for a normal diary read; past it, the diary already on the phone is used.
    static let diaryLimit = Duration.seconds(20)

    /// Runs every lane at once and returns when all have ended. Cancelling it cancels them all.
    static func run(_ lanes: [Work]) async {
        await withTaskGroup(of: Void.self) { group in
            for lane in lanes { group.addTask { await start(lane) } }
        }
    }
    private static func start(_ lane: Work) async {
        guard !Task.isCancelled else { return }
        await lane()
    }

    /// Reads the diary, and does the rest beside it: `afterDiary` once it's read or the limit has
    /// passed, `independent` straight away.
    static func run(diary: @escaping Work, afterDiary: [Work], independent: [Work], limit: Duration = diaryLimit) async {
        let gate = SyncGate()
        let read: Work = { await diary(); gate.open() }
        let waiting = afterDiary.map { work -> Work in
            return {
                await gate.wait(atMost: limit)
                guard !Task.isCancelled else { return }
                await work()
            }
        }
        await run([read] + independent + waiting)
        gate.open()
    }

    /// Opening the app, or coming back to it.
    static func foreground(_ store: DiaryStore) async {
        BackgroundSyncCoordinator.shared.endBackgroundExecution()
        await run(
            diary: { await store.refreshOnForeground() },
            // These work from the diary: a watch from elsewhere is known before one is added again.
            afterDiary: [
                { await AniListSync.shared.resume(store: store) },
                { await JellyDiary.retryFinishes(store) },
                { await EpisodeNotifications.reschedule(store: store) },
                { await store.keepDiaryServiceCurrent() },
                {
                    // Extras one copy after the other (both are merged into the phone's), then backups,
                    // which carry them.
                    await PhoneDriveSync.pullIfDue(store: store)
                    await PhoneServerSync.shared.pullIfDue(store: store)
                    // Backups can wait: they start once the app has settled.
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    await LocalBackups.write(store: store)
                    await ServerBackups.runIfDue(store: store)
                    await GoogleDrive.runIfDue(store: store)
                }
            ],
            // These carry all they need with them.
            independent: [
                { await store.flushDirectProviders() },
                { await SimklMirror.shared.resume(store: store, fresh: true) },
                {
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled else { return }
                    await ReleaseAlerts.refresh(store: store)
                }
            ])
    }

    /// iOS gave the app some time in the background: the same, without the loops and the extras.
    /// AniList's sync goes title by title, so it takes the longer kind of run only.
    static func background(_ store: DiaryStore, includeAnime: Bool) async {
        await run(
            // Edits waiting for the service your diary is on are sent before it's read.
            diary: { await store.readDiaryServiceIfDue(olderThan: 0) },
            afterDiary: [
                { await EpisodeNotifications.reschedule(store: store) },
                // What the read found from other apps goes on to the other services in this run too.
                { await store.flushDirectProviders() },
                { if includeAnime { await AniListSync.shared.resume(store: store) } },
                { await JellyDiary.retryFinishes(store) },
                {
                    await ServerBackups.runIfDue(store: store)
                    guard !Task.isCancelled else { return }
                    await GoogleDrive.runIfDue(store: store)
                }
            ],
            independent: [
                { await store.flushDirectProviders() },
                { await SimklMirror.shared.resume(store: store) }
            ])
    }
}
