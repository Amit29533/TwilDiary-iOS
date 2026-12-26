import Foundation
import Observation
import BackgroundTasks
import TwilDiaryCore

/// Work on a service's reply away from the main thread: a whole service library is megabytes of
/// JSON, and decoding it (or MDBList's and WeTrakr's pages) on the main thread froze scrolling for
/// a few hundred milliseconds at a time while the checks ran after the app opened.
private func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated) { try work() }.value
}

/// The same read-and-compare preview for MDBList and WeTrakr as the main tracker. Trakt keeps its own
/// store above (its lists are fetched one by one); these two are read whole when anything changed.
@MainActor @Observable final class TrackerPreviewStore {
    static let shared = TrackerPreviewStore()
    private(set) var libraries: [MainTracker: TraktLibrary] = [:]
    #if DEBUG
    /// Tests: a service's copy as if just read (nil clears it).
    func seedForTesting(_ tracker: MainTracker, _ library: TraktLibrary?) { libraries[tracker] = library }
    #endif
    private(set) var reports: [MainTracker: TraktDirectStore.Report] = [:]
    private(set) var running: MainTracker?
    var errors: [MainTracker: String] = [:]
    private(set) var writing: MainTracker?
    private(set) var writeProgress: String? { didSet { if let writeProgress { MatchInBackground.shared.update(writeProgress) } } }
    private(set) var writeResults: [MainTracker: String] = [:]
    /// Each service's plan from its last read (see `TraktDirectStore.plan`).
    private(set) var plans: [MainTracker: TraktWritePlan] = [:]
    /// Changes on sign-out (see `TraktDirectStore.generation`).
    @ObservationIgnored private var generation = UUID()
    /// Reads that came back and replaced the copy here (see `TraktDirectStore.readCount`).
    @ObservationIgnored private var readCounts: [MainTracker: Int] = [:]
    private let folder: URL
    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Trackers")) {
        self.folder = folder
        for tracker in MainTracker.others + MainTracker.alsoSynced { libraries[tracker] = saved(tracker) }
    }
    private func saved(_ tracker: MainTracker) -> TraktLibrary? {
        guard let data = try? Data(contentsOf: file(tracker)), var library = try? JSONDecoder().decode(TraktLibrary.self, from: data) else { return nil }
        BackgroundFiles.openWhenLocked(file(tracker))
        // MDBList copies saved before its show and season rows were left out.
        if tracker == .mdblist { library.plays.removeAll { !$0.isMovieOrEpisode } }
        return library
    }
    /// A copy that couldn't be read as the app started (see `TraktDirectStore.reloadIfUnread`). True when
    /// one was read now.
    @discardableResult func reloadIfUnread() -> Bool {
        var read = false
        for tracker in MainTracker.others + MainTracker.alsoSynced where libraries[tracker] == nil {
            guard let library = saved(tracker) else { continue }
            libraries[tracker] = library
            read = true
        }
        return read
    }
    private func file(_ tracker: MainTracker) -> URL { folder.appending(path: tracker.rawValue + ".json") }

    func check(_ tracker: MainTracker, store: DiaryStore) async {
        guard tracker != .trakt, running == nil else { return }
        if store.isPreview { errors[tracker] = "Direct reads need a real \(tracker.name) connection."; return }
        running = tracker; errors[tracker] = nil
        let started = Date.now, session = generation, editsAtStart = edits
        defer { if session == generation { running = nil } }
        do {
            // Edits still waiting go first; while they can't, the phone keeps showing them. (Those made for
            // another account stay for it: they held up this one's, and its reads, for good.)
            if !(pending[tracker] ?? []).isEmpty { guard await sendPending(tracker, store: store, session: session) else { return } }
            if tracker == .simkl { try await checkSimkl(store: store, started: started, session: session, editsAtStart: editsAtStart); return }
            let config = await store.freshProviderConfig(tracker.provider)
            let client = store.directClient
            var requests = 1
            let activitiesData = try await client.read(config, path: "/sync/last_activities")
            let activities = try (tracker == .wetrakr ? WeTrakrDecode.activities(from: activitiesData) : TrackerDecode.flatActivities(from: activitiesData))
            var library = libraries[tracker] ?? TraktLibrary()
            var fetched: [TraktDomain] = []
            if tracker == .wetrakr {
                let read = try await readWeTrakr(client, config, into: &library, activities: activities)
                requests += read.requests; fetched = read.fetched
                // WeTrakr's compact lists name titles by id only: names from the diary or the TMDB catalog.
                var names: [String: String] = [:]
                for title in store.workspace.titles { if let key = title.tmdbId.map({ (title.isSeries ? "tv:" : "movie:") + String($0) }) { names[key] = title.name } }
                for (key, title) in PhoneCatalog.shared.titles where names[key] == nil { names[key] = title.name }
                library = library.naming { ref in ref.diaryKey.flatMap { names[$0] } }
            } else if MDBListJournal.unmarked(library.activities) != activities || library.fetchedAt == nil {
                // MDBList: only the lists whose time moved (all of them on the first read).
                let previous = library.fetchedAt == nil ? nil : MDBListJournal.unmarked(library.activities)
                var lists = TrackerDecode.mdblistListsToRead(previous: previous, now: activities) ?? [.history, .ratings, .dropped, .watchlist]
                // Watches and ratings: only what changed since the last read, from MDBList's journal
                // (removals included). A window older than its 30 days, or a failed read, falls back
                // to reading those lists whole.
                let serverTime = ((try? JSONSerialization.jsonObject(with: activitiesData)) as? [String: Any])?["server_time"] as? String
                if previous != nil, let since = library.activities?.stamps["journal.since"], !lists.isDisjoint(with: [.history, .ratings]) {
                    var copy = library, cursor: String?, complete = false
                    do {
                        for _ in 0..<20 {
                            let query = cursor.map { ["cursor": $0, "limit": "1000"] } ?? ["since": since, "limit": "1000"]
                            let data = try await client.read(config, path: "/sync/journal", query: query), before = copy
                            let (result, after) = try await offMain { var next = before; let result = try MDBListJournal.apply(data, to: &next); return (result, next) }
                            copy = after
                            requests += 1
                            if result.needsFullRead { break }
                            guard let next = result.nextCursor else { complete = true; break }
                            cursor = next
                        }
                    } catch { complete = false }
                    if complete {
                        library.plays = copy.plays; library.ratings = copy.ratings
                        lists.subtract([.history, .ratings]); fetched += [.history, .ratings]
                    }
                }
                if lists.contains(.history) {
                    let watched = try await mdblistPages(client, config, "/sync/watched")
                    // Show and season rows ("finished") aren't plays, as in MDBList's journal.
                    library.plays = watched.items.filter { $0.title.kind == .movie || ($0.season != nil && $0.episode != nil) }.map { item in
                        TraktPlay(historyId: TrackerDecode.playID("mdblist|\(item.title.kind.rawValue)|\(item.title.tmdbId ?? 0)|\(item.title.name)|\(item.season ?? -1)|\(item.episode ?? -1)"),
                                  title: item.title, season: item.season, episode: item.episode, watchedAt: item.date)
                    }
                    requests += watched.calls; fetched.append(.history)
                }
                if lists.contains(.ratings) {
                    let ratings = try await mdblistPages(client, config, "/sync/ratings")
                    library.ratings = ratings.items.compactMap { item in item.rating.map { TraktRating(title: item.title, rating: $0, ratedAt: item.date) } }
                    requests += ratings.calls; fetched.append(.ratings)
                }
                if lists.contains(.dropped) {
                    let dropped = try await mdblistPages(client, config, "/sync/dropped")
                    library.dropped = dropped.items.map { TraktListed(title: $0.title, listedAt: $0.date) }
                    requests += dropped.calls; fetched.append(.dropped)
                }
                if lists.contains(.watchlist) {
                    let watchlist = try await mdblistPages(client, config, "/watchlist/items")
                    library.watchlist = watchlist.items.map { TraktListed(title: $0.title, listedAt: $0.date) }
                    requests += watchlist.calls; fetched.append(.watchlist)
                }
                var stamps = activities.stamps
                if let mark = serverTime ?? library.activities?.stamps["journal.since"] { stamps["journal.since"] = mark }
                library.activities = TraktActivities(all: activities.all, stamps: stamps)
            }
            // MDBList never moves its "dropped_at" stamp (it stayed empty through drops and removals,
            // spare account 2026-11-16), so Dropped is read on every check (one request); otherwise
            // a show taken off it stayed shown as dropped (Makeine).
            if tracker == .mdblist, !fetched.contains(.dropped) {
                let dropped = try await mdblistPages(client, config, "/sync/dropped")
                library.dropped = dropped.items.map { TraktListed(title: $0.title, listedAt: $0.date) }
                requests += dropped.calls; fetched.append(.dropped)
            }
            library.fetchedAt = Date.now.formatted(.iso8601)
            // Signed out while reading: the previous account's lists are dropped, not saved.
            guard session == generation else { return }
            if edits != editsAtStart { refreshSoon(tracker, store: store, after: 2); return }
            library = ServiceIDs.shared.filledIn(library)
            let before = libraries[tracker]
            libraries[tracker] = library
            readCounts[tracker, default: 0] += 1
            save(library, tracker)
            ServiceIDs.shared.learn(from: library)
            if store.diaryFromTracker == tracker {
                store.applyDiarySource()
                // What reached it from another app goes on to your other services ("Send my edits").
                store.passOn(OutsideChanges.find(old: before, new: library))
            }
            guard let analysed = await analyse(tracker, store: store) else { return }
            guard session == generation else { return }
            reports[tracker] = .init(seconds: Date.now.timeIntervalSince(started), requests: requests, fetched: fetched, unavailable: [],
                                     skipped: library.skipped, comparison: analysed.comparison)
            plans[tracker] = analysed.plan
            nameUnnamed(tracker, analysed.comparison.unnamedKeys, store: store)
        } catch {
            if !Task.isCancelled, session == generation { errors[tracker] = FriendlyError.message(error) }
        }
    }
    /// Simkl, read by its own sync (SimklMirror.readLibrary): its library in the diary's terms,
    /// anime through where the diary's episodes were placed. What can't be matched is counted as
    /// skipped; diary anime not placed yet are left out until they are (a few titles per read).
    private func checkSimkl(store: DiaryStore, started: Date, session: UUID, editsAtStart: Int) async throws {
        var library = libraries[.simkl] ?? TraktLibrary()
        let read = try await SimklMirror.shared.readLibrary(into: &library, store: store)
        library.fetchedAt = Date.now.formatted(.iso8601)
        guard session == generation else { return }
        if edits != editsAtStart { refreshSoon(.simkl, store: store, after: 2); return }
        libraries[.simkl] = library
        readCounts[.simkl, default: 0] += 1
        save(library, .simkl)
        simklWaiting = read.waiting
        // A trashed title Simkl still lists goes off Simkl again, without Force Match; Simkl is
        // read again after, so the comparison shows it gone.
        if SimklMirror.shared.sweepTrash(library, trashed: PhoneTrash.shared.titles, store: store) > 0 { refreshSoon(.simkl, store: store, after: 45) }
        guard let analysed = await analyse(.simkl, store: store) else { return }
        guard session == generation else { return }
        // Each missing watch says where it was placed on Simkl (or that it wasn't).
        var comparison = analysed.comparison
        comparison.onlyInDiary = comparison.onlyInDiary.map(SimklMirror.shared.placementNote)
        // In Trash, still on Simkl: shown, never "Matches your diary" (it's being taken off).
        for title in SimklMirror.trashedOnSimkl(library, trashed: PhoneTrash.shared.titles, listed: SimklMirror.shared.listedOnSimkl) {
            comparison.onlyOnTrakt.append(.init(title: title.name, detail: "in Trash, still on Simkl · being taken off"))
        }
        reports[.simkl] = .init(seconds: Date.now.timeIntervalSince(started), requests: read.requests, fetched: [.history, .ratings, .watchlist, .dropped],
                                unavailable: [], skipped: library.skipped, comparison: comparison)
        plans[.simkl] = analysed.plan
        // Sent three times by Make Simkl match and still not on Simkl (nothing waiting to go):
        // ignored from then on, quietly (the ledger: not sent, not shown, counted as in sync).
        if SimklMirror.shared.queue.jobs.isEmpty, let missing = matchPlan(.simkl, store: store)?.tokens {
            let ignored = SimklMirror.shared.observeRetries(missing: missing)
            if !ignored.isEmpty {
                MatchLedger.add(.simkl, Set(ignored))
                if let again = await analyse(.simkl, store: store), session == generation {
                    var shown = again.comparison
                    shown.onlyInDiary = shown.onlyInDiary.map(SimklMirror.shared.placementNote)
                    reports[.simkl] = .init(seconds: Date.now.timeIntervalSince(started), requests: read.requests, fetched: [.history, .ratings, .watchlist, .dropped],
                                            unavailable: [], skipped: library.skipped, comparison: shown)
                    plans[.simkl] = again.plan
                }
            }
        }
        // Diary anime still waiting to be placed: the next read places more. (Only when this one could:
        // with the day's allowance kept for sending, it asked every minute and used that up too.)
        if read.waiting > 0, read.placed { refreshSoon(.simkl, store: store, after: 60) }
    }
    /// Diary anime episodes whose place on Simkl isn't known yet (left out of the comparison).
    private(set) var simklWaiting = 0

    /// Titles the comparison could only show by key ("movie:100068": WeTrakr sends no name for
    /// some, and they aren't in the diary): looked up on TMDB (24 at a time, kept in the phone's
    /// catalog), then the comparison is worked out again with their names.
    private func nameUnnamed(_ tracker: MainTracker, _ keys: Set<String>, store: DiaryStore) {
        guard !keys.isEmpty, naming == nil else { return }
        let session = generation
        naming = Task {
            defer { naming = nil }
            let wanted = keys.sorted()
            for _ in 0..<10 {
                let knownCount = PhoneCatalog.shared.titleCount
                guard wanted.contains(where: { PhoneCatalog.shared.title(forKey: $0) == nil }), await PhoneCatalog.shared.fill(wanted, store: store) else { break }
                if PhoneCatalog.shared.titleCount == knownCount { break }
            }
            guard session == generation, let analysed = await analyse(tracker, store: store), let report = reports[tracker] else { return }
            reports[tracker] = .init(seconds: report.seconds, requests: report.requests, fetched: report.fetched, unavailable: report.unavailable,
                                     skipped: report.skipped, comparison: analysed.comparison)
        }
    }
    @ObservationIgnored private var naming: Task<Void, Never>?

    /// The comparison and the plan, worked out in the background, leaving out what the ledger
    /// holds (sent before and not kept by the service).
    private func analyse(_ tracker: MainTracker, store: DiaryStore) async -> (comparison: TraktComparison, plan: TraktWritePlan?)? {
        guard let read = libraries[tracker] else { return nil }
        // Simkl: without what can't be compared yet (anime not placed, what Simkl didn't keep).
        let diary = tracker == .simkl ? SimklLibrary.comparable(store.diaryToMatch, placements: SimklMirror.shared.placements, notKept: SimklMirror.shared.notKeptKeys)
            : store.diaryToMatch
        let planned = store.diaryService != tracker
        var ledger = MatchLedger.tokens(tracker)
        let names = PhoneCatalog.shared.titles.mapValues(\.name)
        if planned, !ledger.isEmpty {
            // What the ledger holds that nothing would send any more (the service has it now, or the
            // diary changed) is settled: off the "didn't stick" list.
            let held = ledger
            let settled = await Task.detached(priority: .utility) {
                held.subtracting(TraktWritePlan.make(library: read, workspace: diary, tracker: tracker).tokens)
            }.value
            MatchLedger.remove(tracker, settled)
            ledger.subtract(settled)
        }
        // Simkl: what it refused (Not kept) isn't offered again by Make match, nor counted in it.
        let except = tracker == .simkl ? ledger.union(SimklMirror.shared.notKeptTokens) : ledger
        return await Task.detached(priority: .utility) {
            (TraktComparison.compare(read, with: diary, tracker: tracker, except: except, names: names),
             planned ? TraktWritePlan.make(library: read, workspace: diary, tracker: tracker, except: except) : nil)
        }.value
    }
    /// "Try them again": the ledger is cleared, so those go with the next match.
    func retryLedger(_ tracker: MainTracker, store: DiaryStore) async {
        MatchLedger.clear(tracker)
        guard let analysed = await analyse(tracker, store: store) else { return }
        if let report = reports[tracker] {
            reports[tracker] = .init(seconds: report.seconds, requests: report.requests, fetched: report.fetched, unavailable: report.unavailable,
                                     skipped: report.skipped, comparison: analysed.comparison)
        }
        plans[tracker] = analysed.plan
    }

    // MARK: Phase 5: edits in the MDBList / WeTrakr diary

    @ObservationIgnored private var lastWrite: Date?
    /// Trakt takes one write a second: every write (your edits, queued ones, the automatic copy,
    /// a restore) takes the next free slot, reserved before waiting so writes started together
    /// queue up instead of landing in the same second.
    private func pace() async throws {
        let slot = max(Date.now, (lastWrite ?? .distantPast).addingTimeInterval(1.1))
        lastWrite = slot
        let wait = slot.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
    }
    /// The next call of a match, a restore or a Force Match. A short pause the service asked for (WeTrakr
    /// counts writes by the minute, MDBList requests by the five) is waited out: the run stopped there,
    /// part sent, and had to be started again.
    private func turn(_ tracker: MainTracker, session: UUID) async throws {
        if let host = Self.host(tracker), let until = ProviderCooldowns.until(host), Self.waitsOut(until.timeIntervalSinceNow) {
            let doing = writeProgress
            writeProgress = "\(tracker.name) asked to wait a moment; carrying on at \(until.diaryTime())."
            while until > .now, session == generation, !MatchInBackground.shared.expired {
                try await Task.sleep(for: .seconds(min(5, max(0.5, until.timeIntervalSinceNow + 0.5))))
            }
            if session == generation { writeProgress = doing }
        }
        try await pace()
    }
    private static func host(_ tracker: MainTracker) -> URL? {
        switch tracker {
        case .mdblist: URL(string: "https://api.mdblist.com")
        case .wetrakr: URL(string: "https://api.wetrakr.com")
        case .trakt, .simkl: nil
        }
    }
    /// Up to MDBList's five minutes; a longer pause (a day's allowance used up) stops the run, which says until when.
    nonisolated static func waitsOut(_ seconds: TimeInterval) -> Bool { seconds > 0 && seconds <= 330 }
    /// One per service: an edit goes to several at once, and a single shared re-read would leave
    /// all but the last showing the phone's guess until the next sync.
    @ObservationIgnored private var refreshes: [MainTracker: Task<Void, Never>] = [:]
    // MARK: Edits waiting for the service (as Cinopsys keeps them)

    struct PendingWrite: Codable, Equatable {
        var id: String? = UUID().uuidString
        let path: String
        var body: Data
        /// Tries so far, and the last reason (Cinopsys's retry_count and last_error).
        var attempts: Int?
        var lastError: String?
        /// The setting it assigns, for merging (see `PendingMerge`).
        var merge: String?
        /// New writes keep the identity through reconnects and manual retries.
        var destination: String?
        func belongs(to identity: String?) -> Bool {
            guard let destination, !destination.isEmpty else { return false }
            return destination == identity
        }
    }
    /// Each service's edits, kept on the phone in order until it takes them.
    private(set) var pending: [MainTracker: [PendingWrite]] = TrackerPreviewStore.loadPending() {
        didSet {
            let saved = Dictionary(uniqueKeysWithValues: pending.map { ($0.key.rawValue, $0.value) })
            UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "trackers.pendingWrites")
        }
    }
    nonisolated private static func loadPending() -> [MainTracker: [PendingWrite]] {
        guard let data = UserDefaults.standard.data(forKey: "trackers.pendingWrites"),
              let saved = try? JSONDecoder().decode([String: [PendingWrite]].self, from: data) else { return [:] }
        var result: [MainTracker: [PendingWrite]] = [:]
        for (key, writes) in saved {
            guard let tracker = MainTracker(rawValue: key) else { continue }
            result[tracker] = writes.map { write in
                var write = write
                if write.id == nil { write.id = UUID().uuidString }
                return write
            }
        }
        return result
    }
    /// An edit: kept on the phone (the screen already shows it) and sent at once in the background.
    func write(_ tracker: MainTracker, _ path: String, body: [String: Any], store: DiaryStore) throws {
        if store.isPreview { throw APIError.message("Writing to \(tracker.name) needs a real \(tracker.name) connection.") }
        let data = try JSONSerialization.data(withJSONObject: body)
        let merge = PendingMerge.key(path, body)
        let destination = DiaryStore.destination(store.providerSettings.config(for: tracker.provider))
        if let merge {
            // A newer choice for the same setting replaces one still waiting (not the one being sent).
            pending[tracker]?.removeAll { $0.merge == merge && $0.id != inFlight[tracker] && $0.belongs(to: destination) }
        }
        pending[tracker, default: []].append(PendingWrite(path: path, body: data, merge: merge, destination: destination))
        flush(tracker, store: store)
    }
    private(set) var flushing: Set<MainTracker> = []
    @ObservationIgnored private var sending: Set<MainTracker> = []
    /// The edit being sent to each service right now.
    @ObservationIgnored private var inFlight: [MainTracker: String] = [:]
    /// The next edit for the account signed in (`identity`). One made for another account is passed over;
    /// one from before accounts were kept apart waits where it is until you've said whose it is.
    func next(_ tracker: MainTracker, for identity: String?) -> PendingWrite? {
        pending[tracker]?.first { write in write.destination.map { $0.isEmpty || $0 == identity } ?? true }
    }
    @ObservationIgnored private var retries: [MainTracker: Int] = [:]
    @ObservationIgnored private var retryTasks: [MainTracker: Task<Void, Never>] = [:]
    func confirmLegacy(_ tracker: MainTracker, ids: Set<String>, destination: String, store: DiaryStore) throws {
        guard !store.isPreview, !store.needsSignIn,
              DiaryStore.destination(store.providerSettings.config(for: tracker.provider)) == destination else {
            throw APIError.message("The connection changed. Review the account again.")
        }
        var writes = pending[tracker] ?? []
        for index in writes.indices where writes[index].destination == nil {
            guard let id = writes[index].id, ids.contains(id) else { continue }
            writes[index].destination = destination
        }
        pending[tracker] = writes
        flush(tracker, store: store)
    }
    func retryOne(_ tracker: MainTracker, write: PendingWrite, failure: UUID?, store: DiaryStore) async {
        guard !flushing.contains(tracker), !sending.contains(tracker), running != tracker, writing != tracker, !store.isPreview,
              let id = write.id, let identity = DiaryStore.destination(store.providerSettings.config(for: tracker.provider)) else { return }
        guard write.belongs(to: identity) else { return }
        if let failure {
            guard next(tracker, for: identity) == nil,
                  SyncActivity.shared.failed.contains(where: { $0.id == failure && $0.destination == identity && $0.payload == .tracker(tracker, write) }) else { return }
            var restored = write
            restored.attempts = nil
            restored.lastError = nil
            pending[tracker, default: []].append(restored)
            SyncActivity.shared.remove(failure)
        } else if next(tracker, for: identity) != write { return }
        let session = generation
        flushing.insert(tracker)
        let sent = await sendPending(tracker, store: store, session: session, only: id)
        guard session == generation else { return }
        flushing.remove(tracker)
        if sent && next(tracker, for: identity) == nil { refreshSoon(tracker, store: store) }
        else if !sent { retryLater(tracker, store: store) }
    }

    /// Deleted in Sync Centre: never sent. Not the one on its way.
    /// By its own name: the tries it has had since you were asked make it no other edit.
    func drop(_ tracker: MainTracker, _ write: PendingWrite) -> SyncDeletion {
        guard let index = pending[tracker]?.firstIndex(where: { write.id == nil ? $0 == write : $0.id == write.id }), let now = pending[tracker]?[index] else { return .gone }
        guard now.id == nil || now.id != inFlight[tracker] else { return .sending }
        guard now.body == write.body, now.path == write.path else { return .changed }
        // Your diary shows it already: read whole next time, so that goes too where it's kept there. (Kept with
        // the copy: closed before that read, the app never read again what this service had no news of.)
        if var library = libraries[tracker] { library.activities = nil; libraries[tracker] = library; save(library, tracker) }
        pending[tracker]?.remove(at: index)
        return .deleted
    }
    func flush(_ tracker: MainTracker, store: DiaryStore) {
        guard !flushing.contains(tracker), !store.isPreview, !(pending[tracker] ?? []).isEmpty else { return }
        flushing.insert(tracker)
        let session = generation
        Task { [weak self] in
            guard let self else { return }
            let sent = await self.sendPending(tracker, store: store, session: session)
            guard session == self.generation else { return }
            self.flushing.remove(tracker)
            if sent { self.refreshSoon(tracker, store: store) } else { self.retryLater(tracker, store: store) }
        }
    }
    /// Couldn't send yet: again in 30 seconds, ten times at most; after that with the next sync.
    private func retryLater(_ tracker: MainTracker, store: DiaryStore) {
        guard retryTasks[tracker] == nil, !(pending[tracker] ?? []).isEmpty, (retries[tracker] ?? 0) < 10 else { return }
        retries[tracker, default: 0] += 1
        let session = generation
        retryTasks[tracker] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, session == self.generation else { return }
            self.retryTasks[tracker] = nil
            self.flush(tracker, store: store)
        }
    }
    /// Sends the service's waiting edits, oldest first; false while it can't take them yet.
    private func sendPending(_ tracker: MainTracker, store: DiaryStore, session: UUID, only: String? = nil) async -> Bool {
        guard !sending.contains(tracker) else { return false }
        sending.insert(tracker)
        defer { if session == generation { sending.remove(tracker); inFlight[tracker] = nil } }
        let config = await store.freshProviderConfig(tracker.provider)
        guard session == generation, let destination = DiaryStore.destination(config) else { return false }
        while let next = self.next(tracker, for: destination), only == nil || next.id == only {
            inFlight[tracker] = next.id
            @MainActor func failed(_ reason: String) -> Bool {
                SyncActivity.shared.refused(tracker.provider, .tracker(tracker, next), reason: reason, store: store, destination: destination)
            }
            guard session == generation, !Task.isCancelled else { return false }
            do {
                try await pace()
                guard session == generation else { return false }
                guard destination == DiaryStore.destination(store.providerSettings.config(for: tracker.provider)),
                      next.belongs(to: destination) else { return false }
                if SyncActivity.shared.archived(tracker.provider, id: next.id, destination: destination) {
                    pending[tracker]?.removeAll { $0.id == next.id }
                    continue
                }
                let reply = try await store.directClient.write(config, path: next.path, body: next.body, idempotency: tracker == .wetrakr ? next.id : nil)
                guard session == generation else { return false }
                // MDBList answered without saying anything changed: the phone already
                // shows the edit, and their change stamps won't move for one they didn't apply, so
                // the next read is a full one (otherwise the phone's guess would stay for good).
                if tracker == .mdblist, !ProviderDeliveryPlanner.confirms(reply) { libraries[tracker]?.activities = nil }
                // Taking off what the service doesn't hold answers "not found" too: nothing to fix.
                if TraktDirectStore.notFoundCount(reply) > 0, !ProviderDeliveryPlanner.nothingToRemove(path: next.path, reply: reply) {
                    let message = "\(tracker.name) could not find a title. Check the match before retrying."
                    guard failed(message) else { return false }
                    refused(tracker, message, store: store)
                } else {
                    let payload = SyncPayload.tracker(tracker, next)
                    SyncActivity.shared.completed(tracker.name, payload.title(store), payload.action)
                }
                pending[tracker]?.removeAll { $0.id == next.id }
            } catch {
                guard session == generation, !Task.isCancelled else { return false }
                // The answer was lost: WeTrakr may have logged it. Sent again unchanged, with the same
                // Idempotency-Key, so WeTrakr applies it once (a rewatch stays a rewatch).
                switch Self.delivery(error) {
                case .rejected:
                    guard failed(FriendlyError.message(error)) else { return false }
                    pending[tracker]?.removeAll { $0.id == next.id }
                    refused(tracker, "\(tracker.name) refused a change: " + FriendlyError.message(error), store: store)
                case .authBlocked:
                    errors[tracker] = FriendlyError.message(error)
                    store.error = "\(tracker.name) needs you to reconnect. Your changes are kept and sent once it’s reconnected."
                    return false
                case .notSent, .retryLater, .uncertain:
                    // A finite budget (Cinopsys's retry_count): offline doesn't count; an edit the
                    // service keeps failing is set aside (listed on its page) so the rest, and the
                    // reads, carry on.
                    guard TraktDelivery.of(error) != .notSent, !TraktDelivery.paused(error), let index = pending[tracker]?.firstIndex(where: { $0.id == next.id }) else { return false }
                    let tries = (pending[tracker]?[index].attempts ?? 0) + 1
                    pending[tracker]?[index].attempts = tries
                    pending[tracker]?[index].lastError = FriendlyError.message(error)
                    guard tries >= Self.retryBudget else { return false }
                    guard failed(FriendlyError.message(error)) else { return false }
                    pending[tracker]?.removeAll { $0.id == next.id }
                    refused(tracker, "\(tracker.name) kept failing on a change, so it was set aside: " + FriendlyError.message(error), store: store)
                }
            }
        }
        retries[tracker] = 0
        return true
    }
    /// Tries a queued edit gets (not counting offline) before it's set aside.
    static let retryBudget = 12
    /// The titles a queued write names, for the list of set-aside edits.
    static func describe(_ body: Data, store: DiaryStore) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return "An edit" }
        var names: [String] = []
        for slot in ["movies", "shows"] {
            for item in (root[slot] as? [[String: Any]]) ?? [] {
                guard let tmdb = ((item["ids"] as? [String: Any])?["tmdb"] as? NSNumber)?.intValue else { continue }
                names.append(store.workspace.titles.first { $0.tmdbId == tmdb && $0.isSeries == (slot == "shows") }?.name ?? "TMDB \(tmdb)")
            }
        }
        return names.isEmpty ? "An edit" : names.prefix(3).joined(separator: ", ")
    }
    /// What a failed write means: these services keep one watch per episode (or take a rewatch
    /// on purpose), so an edit whose answer was lost is simply sent again.
    static func delivery(_ error: Error) -> TraktDelivery {
        if let error = error as? APIError {
            switch error {
            case .rejected(let status, _):
                if status == 401 || status == 403 { return .authBlocked }
                return status == 408 || status == 429 || status >= 500 ? .retryLater : .rejected
            case .message(let text):
                if text.contains("sign-in") || text.contains("Connect ") || text.contains("Reconnect") { return .authBlocked }
                if text.contains("busy") || text.contains("slow down") { return .retryLater }
                return .rejected
            default:
                return .retryLater
            }
        }
        let kind = TraktDelivery.of(error)
        return kind == .rejected ? .rejected : .retryLater
    }
    /// Check-in, the way Cinopsys does it on each service: WeTrakr's scrobble/checkin,
    /// MDBList's checkin (a movie, or the show's next episode). The service logs the watch when it ends.
    func checkIn(_ tracker: MainTracker, _ title: MediaTitle, episode: Episode?, store: DiaryStore) async throws -> String {
        if store.isPreview { throw APIError.message("Checking in needs a real \(tracker.name) connection.") }
        guard let tmdb = title.tmdbId else { throw APIError.message("“\(title.name)” has no TMDB id, so \(tracker.name) can’t find it.") }
        if title.isSeries && episode == nil { throw APIError.message("There’s no next episode to check in to.") }
        if tracker == .trakt { return try await TraktDirectStore.shared.checkIn(title, episode: episode, store: store) }
        if tracker == .simkl { return try await SimklMirror.shared.checkIn(title, episode: episode, store: store) }
        let config = await store.freshProviderConfig(tracker.provider)
        let client = store.directClient
        let slot = title.isSeries ? "show" : "movie"
        var path = "/scrobble/checkin"
        var body: [String: Any] = [:]
        switch tracker {
        case .mdblist:
            path = "/checkin"
            var media: [String: Any] = ["ids": ["tmdb": tmdb]]
            if let episode, title.isSeries { media["season"] = episode.season; media["episode"] = episode.number }
            body[slot] = media
        case .wetrakr:
            body[slot] = ["id": try await weTrakrID(title, tmdb: tmdb, config: config, client: client)]
            if let episode, title.isSeries { body["episode"] = ["season": episode.season, "number": episode.number] }
            body["app_version"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
        default:
            body[slot] = ["ids": ["tmdb": tmdb]]
            if let episode, title.isSeries { body["episode"] = ["season": episode.season, "number": episode.number] }
        }
        do { _ = try await client.write(config, path: path, body: try JSONSerialization.data(withJSONObject: body)) }
        catch APIError.rejected(let status, _) where status == 409 {
            throw APIError.message("You’re already checked in to something on \(tracker.name). It ends on its own when that finishes.")
        }
        refreshSoon(tracker, store: store, after: 30)
        return title.isSeries ? "Checked in to \(title.name) S\(episode?.season ?? 0) E\(episode?.number ?? 0) on \(tracker.name). It’s logged when the episode ends."
            : "Checked in to \(title.name) on \(tracker.name). It’s logged when the movie ends."
    }
    /// WeTrakr names titles by its own id: from what was read of your WeTrakr library, else its
    /// look-up by TMDB id (GET /media/external/tmdb/{id}).
    private func weTrakrID(_ title: MediaTitle, tmdb: Int, config: ExternalProviderConfig, client: DirectProviderClient) async throws -> Int {
        let kind: TraktTitleRef.Kind = title.isSeries ? .show : .movie
        if let library = libraries[.wetrakr] {
            let refs = library.plays.map(\.title) + library.watchlist.map(\.title) + library.favorites.map(\.title)
                + library.dropped.map(\.title) + library.ratings.map(\.title)
            if let id = refs.first(where: { $0.tmdbId == tmdb && $0.kind == kind && $0.weTrakrId != nil })?.weTrakrId { return id }
        }
        let data = try await client.read(config, path: "/media/external/tmdb/\(tmdb)", query: ["type": title.isSeries ? "show" : "movie"])
        if let id = Self.weTrakrMatch(data, show: title.isSeries) { return id }
        throw APIError.message("WeTrakr couldn’t find “\(title.name)”.")
    }
    /// The id in WeTrakr's external look-up reply: a list of {id, type}, or one of them, or a list
    /// under data/results; the first of the right kind.
    nonisolated static func weTrakrMatch(_ data: Data, show: Bool) -> Int? {
        let root = try? JSONSerialization.jsonObject(with: data)
        var matches: [[String: Any]] = []
        if let list = root as? [[String: Any]] { matches = list }
        else if let object = root as? [String: Any] {
            for key in ["data", "results", "matches", "items"] {
                if let list = object[key] as? [[String: Any]] { matches = list; break }
            }
            if matches.isEmpty { matches = [object] }
        }
        let wanted: Set<String> = show ? ["show", "shows", "tv", "series"] : ["movie", "movies"]
        let match = matches.first { item in (item["type"] as? String).map { wanted.contains($0.lowercased()) } ?? true }
        return (match?["id"] as? NSNumber)?.intValue
    }
    /// A refused edit: you're told, and the service is read in full again so the screen shows what it kept.
    private func refused(_ tracker: MainTracker, _ message: String, store: DiaryStore) {
        errors[tracker] = message
        store.error = message
        libraries[tracker]?.activities = nil
        refreshSoon(tracker, store: store, after: 1)
    }
    /// Applies an edit to the phone's copy and redraws the diary at once.
    @ObservationIgnored private var edits = 0
    func update(_ tracker: MainTracker, store: DiaryStore, _ change: (inout TraktLibrary) -> Void) {
        guard var value = libraries[tracker] else { return }
        edits += 1
        change(&value)
        libraries[tracker] = value
        save(value, tracker)
        store.applyDiarySource()
    }
    /// One service is read at a time: another's read under way is waited for. (Asked meanwhile, this one's
    /// was left out, and the screen kept the phone's guess until the next sync.)
    func untilFree() async {
        let session = generation
        var waited = 0
        while running != nil, waited < 200, session == generation, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)); waited += 1 }
    }
    /// A quiet re-read a few seconds after an edit.
    func refreshSoon(_ tracker: MainTracker, store: DiaryStore, after seconds: Double = 10) {
        refreshes[tracker]?.cancel()
        let session = generation
        refreshes[tracker] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, session == self.generation else { return }
            await self.untilFree()
            guard !Task.isCancelled, session == self.generation else { return }
            await self.check(tracker, store: store)
        }
    }

    // MARK: Phase 5: make MDBList / WeTrakr match the diary

    func matchPlan(_ tracker: MainTracker, store: DiaryStore) -> TraktWritePlan? {
        guard store.diaryService != tracker else { return nil }
        let diary = tracker == .simkl ? SimklLibrary.comparable(store.diaryToMatch, placements: SimklMirror.shared.placements, notKept: SimklMirror.shared.notKeptKeys)
            : store.diaryToMatch
        return libraries[tracker].map { TraktWritePlan.make(library: $0, workspace: diary, tracker: tracker, except: MatchLedger.tokens(tracker)) }
    }
    /// A backup or an import into MDBList or WeTrakr while it holds the diary: only what it
    /// lacks (watches at their dates, ratings where it has none, Planned for titles never
    /// watched), nothing changed or taken off, so running it twice adds nothing twice.
    func restore(_ tracker: MainTracker, _ backup: Workspace, store: DiaryStore) async throws -> String {
        guard writing == nil, running == nil else { throw APIError.message("\(tracker.name) is busy right now. Try again in a moment.") }
        if store.isPreview { throw APIError.message("Writing to \(tracker.name) needs a real \(tracker.name) connection.") }
        let session = generation
        await check(tracker, store: store)
        guard session == generation else { throw CancellationError() }
        if let failure = errors[tracker] { throw APIError.message("\(tracker.name) couldn’t be read, so nothing was added. " + failure) }
        guard let library = libraries[tracker] else { throw APIError.message("\(tracker.name) couldn’t be read, so nothing was added.") }
        let plan = TraktWritePlan.make(library: library, workspace: backup, tracker: tracker, fillOnly: true)
        guard !plan.isEmpty else { return plan.skippedPlays == 0 ? "\(tracker.name) already has everything in it." : "Nothing added." + plan.skipReport }
        writing = tracker
        defer { if session == generation { writing = nil; writeProgress = nil } }
        let config = await store.freshProviderConfig(tracker.provider)
        var tally = TraktDirectStore.ReplyTally(), sent = 0
        let requests = plan.requests()
        do {
            for (index, request) in requests.enumerated() {
                writeProgress = "Adding \(index + 1) of \(requests.count): \(request.count) \(request.summary)…"
                try await turn(tracker, session: session)
                guard session == generation else { throw CancellationError() }
                tally.add(try await store.directClient.write(config, path: request.path, body: request.body, partial: true))
                sent += request.count
            }
        } catch {
            writing = nil
            await check(tracker, store: store)
            throw APIError.message((sent > 0 ? "Added \(sent) before stopping; run it again to finish (nothing is added twice). " : "") + FriendlyError.message(error))
        }
        writing = nil
        libraries[tracker]?.activities = nil
        await check(tracker, store: store)
        return "Added to \(tracker.name): " + plan.summary.joined(separator: "; ") + ". " + tally.text(service: tracker.name)
            + plan.skipReport
    }
    /// Sends the plan one request a second (each service's own endpoints, within what it keeps),
    /// then reads the service again so the comparison shows the result.
    func makeMatch(_ tracker: MainTracker, store: DiaryStore) async {
        guard writing == nil, running == nil, let plan = matchPlan(tracker, store: store), !plan.isEmpty else { return }
        if store.isPreview { errors[tracker] = "Writing to \(tracker.name) needs a real \(tracker.name) connection."; return }
        if tracker == .simkl {
            // Simkl: each change goes through its own sync, placed in Simkl's numbering, in the background.
            let queued = SimklMirror.shared.enqueue(plan, store: store)
            SimklMirror.shared.noteSent(plan.tokens)
            // The next read is a full one: Simkl's change stamps can lag its writes.
            libraries[.simkl]?.activities = nil
            writeResults[.simkl] = queued == 0 ? "Nothing to send to Simkl." : "\(queued.formatted()) \(queued == 1 ? "change" : "changes") on the way to Simkl. They go in the background; Simkl is checked again after."
            refreshSoon(.simkl, store: store, after: 45)
            return
        }
        writing = tracker; errors[tracker] = nil; writeResults[tracker] = nil
        MatchInBackground.shared.begin("Matching \(tracker.name)", provider: tracker.provider)
        var sent = 0, tally = TraktDirectStore.ReplyTally()
        let session = generation
        defer {
            if session == generation { writing = nil; writeProgress = nil }
            MatchInBackground.shared.end(writeResults[tracker] ?? errors[tracker], success: errors[tracker] == nil)
        }
        do {
            let config = await store.freshProviderConfig(tracker.provider)
            let requests = plan.requests()
            for (index, request) in requests.enumerated() {
                if MatchInBackground.shared.expired { throw APIError.message("iOS stopped it while TwilDiary was in the background. Open TwilDiary and match again; only what's still missing is sent.") }
                MatchInBackground.shared.count(index, of: requests.count)
                writeProgress = "Sending \(index + 1) of \(requests.count): \(request.count) \(request.summary)…"
                try await turn(tracker, session: session)
                guard session == generation else { return }
                let reply = try await store.directClient.write(config, path: request.path, body: request.body, partial: true)
                sent += request.count
                tally.add(reply)
            }
            writeResults[tracker] = "Sent to \(tracker.name): " + plan.summary.joined(separator: "; ") + ". " + tally.text(service: tracker.name)
                + plan.skipReport
        } catch {
            if !Task.isCancelled, session == generation { errors[tracker] = (sent > 0 ? "Sent \(sent) before stopping. " : "") + FriendlyError.message(error) }
        }
        guard session == generation else { return }
        writing = nil; writeProgress = nil
        // Read it all again: a service's change stamps can lag its writes, and an unchanged stamp
        // would keep showing the copy from before the send.
        libraries[tracker]?.activities = nil
        await check(tracker, store: store)
        guard session == generation, errors[tracker] == nil, let stillMissing = matchPlan(tracker, store: store) else { return }
        // Sent, answered, and still not there: into the ledger, so the next match doesn't send it
        // yet again (the loop of match, fail, match). Shown apart, with "Try them again".
        let stuck = plan.tokens.intersection(stillMissing.tokens)
        guard !stuck.isEmpty else { return }
        MatchLedger.add(tracker, stuck)
        writeResults[tracker] = (writeResults[tracker] ?? "") + " \(stuck.count) didn’t stick on \(tracker.name), so they won’t be sent again on their own."
        await retryLedgerless(tracker, store: store)
    }
    /// The comparison and plan again, now leaving out the ledger.
    private func retryLedgerless(_ tracker: MainTracker, store: DiaryStore) async {
        guard let analysed = await analyse(tracker, store: store) else { return }
        if let report = reports[tracker] {
            reports[tracker] = .init(seconds: report.seconds, requests: report.requests, fetched: report.fetched, unavailable: report.unavailable,
                                     skipped: report.skipped, comparison: analysed.comparison)
        }
        plans[tracker] = analysed.plan
    }

    // MARK: Force Match: one side made exactly like the other

    /// Which side wins: the diary, or this service.
    enum ForceSource: String, CaseIterable, Identifiable { case diary, service; var id: Self { self } }
    /// Can the diary be made like this service? Only when the diary lives on a service of its own.
    func canForceIntoDiary(_ tracker: MainTracker, store: DiaryStore) -> Bool {
        guard let home = store.diaryService, home != tracker else { return false }
        return home == .trakt || home == .mdblist || home == .wetrakr
    }
    /// Reads both sides afresh, then works out what Force Match would add and take off.
    func forcePlan(_ tracker: MainTracker, source: ForceSource, store: DiaryStore) async -> ForceMatchPlan? {
        guard writing == nil, running == nil else { return nil }
        return await freshForcePlan(tracker, source: source, store: store, full: false)
    }
    /// `full`: both sides read in full, not just what their change stamps say moved (after a send).
    /// Reads a service now and says whether a new copy actually came back. `check` can end quietly
    /// with the old copy (another read under way, edits still waiting, an edit made meanwhile), and
    /// a plan from an old copy takes off or sends the wrong things; so a read under way is waited
    /// for, and a quiet ending is tried once more before giving up.
    private func readFresh(_ tracker: MainTracker, store: DiaryStore, full: Bool) async -> Bool {
        let session = generation
        for attempt in 0..<2 {
            await untilFree()
            guard session == generation else { return false }
            if full { libraries[tracker]?.activities = nil }
            let before = readCounts[tracker, default: 0]
            await check(tracker, store: store)
            guard session == generation, errors[tracker] == nil else { return false }
            if readCounts[tracker, default: 0] != before { return true }
            if attempt == 0 { try? await Task.sleep(for: .seconds(3)) }
        }
        errors[tracker] = "\(tracker.name) couldn’t be read afresh just now (another change was on its way). Try again in a moment."
        return false
    }
    /// The same for Trakt, which has its own store. `note`: the service whose panel shows why not.
    private func readTraktFresh(store: DiaryStore, full: Bool, note tracker: MainTracker) async -> Bool {
        let trakt = TraktDirectStore.shared
        // The on-this-phone diary is its own record: there's nothing to read.
        if trakt.localOnly { return true }
        let session = generation
        for attempt in 0..<2 {
            var waited = 0
            while trakt.running, waited < 200, session == generation { try? await Task.sleep(for: .milliseconds(300)); waited += 1 }
            guard session == generation else { return false }
            let before = trakt.readCount
            if full { await trakt.rereadAfterForce(store: store) } else { await trakt.check(store: store) }
            guard session == generation else { return false }
            if let failure = trakt.error { errors[tracker] = "Trakt couldn’t be read: " + failure; return false }
            if trakt.readCount != before { return true }
            if attempt == 0 { try? await Task.sleep(for: .seconds(3)) }
        }
        errors[tracker] = "Trakt couldn’t be read in full just now (a change was on its way, or Trakt didn’t give its favourites or dropped shows). Try again in a moment."
        return false
    }
    private func freshForcePlan(_ tracker: MainTracker, source: ForceSource, store: DiaryStore, full: Bool) async -> ForceMatchPlan? {
        guard await readFresh(tracker, store: store, full: full), let service = libraries[tracker] else { return nil }
        switch source {
        case .diary:
            let diary = tracker == .simkl ? SimklLibrary.comparable(store.diaryToMatch, placements: SimklMirror.shared.placements, notKept: SimklMirror.shared.notKeptKeys)
                : store.diaryToMatch
            // An empty source would take everything off the other side: far more likely a diary
            // that hasn't loaded than one you emptied on purpose.
            guard !diary.activeTitles.isEmpty else {
                errors[tracker] = "Your diary is empty here, so Force Match would take everything off \(tracker.name). Nothing was changed."
                return nil
            }
            var holds = (store.diaryService ?? .trakt).capabilities
            holds.holdsDroppedFilms = true  // The phone keeps them itself where the service can't.
            return await Task.detached(priority: .userInitiated) { [holds] in
                ForceMatchPlan.make(target: service, tracker: tracker, source: diary, sourceHolds: holds,
                                    keep: ForceMatchPlan.keepTokens(diary.activeTitles))
            }.value
        case .service:
            guard canForceIntoDiary(tracker, store: store), let home = store.diaryService else { return nil }
            guard !service.plays.isEmpty || !service.ratings.isEmpty || !service.watchlist.isEmpty || !service.favorites.isEmpty || !service.dropped.isEmpty else {
                errors[tracker] = "\(tracker.name) has nothing on it, so Force Match would take everything off your diary. Nothing was changed."
                return nil
            }
            // The side being changed is read afresh too: a failed or skipped read would leave the
            // copy from before the last send, and everything just sent would look still missing.
            if home == .trakt {
                guard await readTraktFresh(store: store, full: full, note: tracker) else { return nil }
            } else {
                guard await readFresh(home, store: store, full: full) else {
                    if errors[tracker] == nil { errors[tracker] = errors[home].map { "\(home.name) couldn’t be read: " + $0 } }
                    return nil
                }
            }
            guard let target = home == .trakt ? TraktDirectStore.shared.library : libraries[home] else { return nil }
            let catalog = PhoneCatalog.shared.titles
            return await Task.detached(priority: .userInitiated) {
                let refs = service.plays.map(\.title) + service.ratings.map(\.title) + service.watchlist.map(\.title)
                    + service.favorites.map(\.title) + service.dropped.map(\.title)
                return ForceMatchPlan.make(target: target, tracker: home, source: TraktDiary.forceSource(library: service, tracker: tracker, catalog: catalog),
                                           sourceHolds: tracker.capabilities, keep: ForceMatchPlan.keepTokens(refs))
            }.value
        }
    }

    /// What a failed Force Match call means for it.
    /// `retry`: a passing failure of this call (asked again, then left for the check). `busy`: the
    /// service is limiting us (asked again, then the run stops: the calls after it would only wait
    /// the same way). `stop`: the service said when to come back, or the account is at its limit.
    /// `refused`: something in the body, so it's halved to find which title. `rejected`: the call
    /// itself, which halving can't help.
    private enum ForceFailure { case retry, busy, uncertain, refused, rejected, signIn, stop }
    private static func classify(_ error: Error) -> ForceFailure {
        func status(_ code: Int) -> ForceFailure {
            switch code {
            case 401, 403: return .signIn
            case 420: return .stop
            case 429: return .busy
            case 408, 425, 500...: return .retry
            case 400, 404, 409, 422: return .refused
            default: return .rejected
            }
        }
        if let error = error as? TraktWriteError { return status(error.status) }
        if let error = error as? APIError {
            switch error {
            case .rejected(let code, _): return status(code)
            case .signIn: return .signIn
            case .transport: return .uncertain
            case .message(let text):
                let lower = text.lowercased()
                // Our own pause after the service asked for one: it says until when.
                if lower.contains("slow down") { return .stop }
                if lower.contains("sign-in") || lower.contains("reconnect") || lower.contains("connect ") { return .signIn }
                if lower.contains("busy") || lower.contains("try again") { return .busy }
                return .refused
            default: return .refused
            }
        }
        if error is DirectProviderClient.DeliveryUnconfirmed { return .uncertain }
        guard (error as NSError).domain == NSURLErrorDomain else { return .refused }
        // Never left the phone: safe to ask again. Otherwise the answer was lost on the way.
        return TraktDelivery.of(error) == .notSent ? .retry : .uncertain
    }
    /// What happened to a Force Match, for its report.
    private struct ForceRun {
        var tally = TraktDirectStore.ReplyTally()
        var names: [String: String] = [:]
        /// Titles the service refused, with why: not sent again.
        var refused: [String: String] = [:]
        /// Answers lost on the way, and calls still failing after three tries: checked, then sent again once.
        var uncertain = Set<String>(), exhausted = Set<String>()
        var waits = 0, splits = 0, passes = 0
        var stopped: String?
        /// What still differed at the last check; nil when that check couldn't read both sides.
        var lastFresh: ForceMatchPlan?
        /// Sent and answered, and still not there at the check: into the ledger.
        var stuck = 0
    }

    /// Force Match: both sides read, the plan worked out and sent, each failure dealt with by what
    /// it means (see `sendForce`), what landed checked, and what failed for a passing reason sent
    /// once more. Titles still different after that are left as they are and named in the report:
    /// they're ones the service can't find or numbers its own way, and clearing them to send again
    /// would lose what the source can't hold (rewatches, specials, favourites) for the same result.
    func forceRun(_ tracker: MainTracker, source: ForceSource, store: DiaryStore) async {
        guard writing == nil, running == nil else { return }
        if store.isPreview { errors[tracker] = "Force Match needs real connections."; return }
        writing = tracker; errors[tracker] = nil; writeResults[tracker] = nil
        MatchInBackground.shared.begin("Force Match · \(tracker.name)", provider: tracker.provider)
        writeProgress = "Reading both sides…"
        let session = generation
        defer {
            if session == generation { writing = nil; writeProgress = nil }
            MatchInBackground.shared.end(writeResults[tracker] ?? errors[tracker], success: errors[tracker] == nil)
        }
        guard let plan = await freshForcePlan(tracker, source: source, store: store, full: false), session == generation else {
            if session == generation, errors[tracker] == nil { errors[tracker] = "Force Match couldn’t read both sides. Try again in a moment." }
            return
        }
        guard !plan.isEmpty else {
            writeResults[tracker] = "Force Match: \(plan.tracker.name) already matches, within what both sides keep."
            return
        }
        if tracker == .simkl {
            // Simkl: each change through its own sync (placed in Simkl's numbering), in the background.
            let queued = SimklMirror.shared.enqueue(force: plan, store: store)
            // The next read is a full one: Simkl's change stamps can lag its writes.
            libraries[.simkl]?.activities = nil
            writeResults[.simkl] = "Force Match: \(queued.formatted()) \(queued == 1 ? "change" : "changes") on the way to Simkl. Simkl is checked again after."
            refreshSoon(.simkl, store: store, after: 60)
            return
        }
        // Everything is sent again, what didn't stick before included.
        MatchLedger.clear(tracker)
        var run = ForceRun(), current = plan
        do {
            while run.passes < 2, !current.isEmpty {
                run.passes += 1
                run.names.merge(current.names) { first, _ in first }
                run.uncertain = []; run.exhausted = []
                try await sendForce(current, run: &run, store: store)
                guard session == generation, run.stopped == nil else { break }
                // What actually landed: both sides read in full, what's still different worked out afresh.
                writeProgress = "Checking what landed…"
                // A check that can't read both sides leaves nothing to go by (never the plan from
                // before the send, which would show everything just sent as still missing).
                run.lastFresh = nil
                guard let fresh = await freshForcePlan(tracker, source: source, store: store, full: true), session == generation else { break }
                run.lastFresh = fresh
                run.names.merge(fresh.names) { first, _ in first }
                guard !run.uncertain.isEmpty || !run.exhausted.isEmpty else { break }
                current = fresh.without(Set(run.refused.keys))
            }
        } catch { return }
        guard session == generation else { return }
        writing = nil; writeProgress = nil
        if run.stopped != nil { await check(tracker, store: store) }
        // Sent, answered, and still not there: into the ledger, as a match does, so the ordinary
        // match doesn't keep sending what this service doesn't keep ("Try them again" clears it).
        if source == .diary, run.stopped == nil, let left = run.lastFresh {
            let stuck = plan.send.tokens.intersection(left.send.tokens)
            if !stuck.isEmpty {
                MatchLedger.add(tracker, stuck)
                run.stuck = stuck.count
                await retryLedgerless(tracker, store: store)
                guard session == generation else { return }
            }
        }
        writeResults[tracker] = forceReport(plan, run, source: source, tracker: tracker)
    }
    /// One pass: each call, one a second, each failure dealt with by what it means.
    private func sendForce(_ plan: ForceMatchPlan, run: inout ForceRun, store: DiaryStore) async throws {
        let session = generation
        let config: ExternalProviderConfig? = plan.tracker == .trakt ? nil : await store.freshProviderConfig(plan.tracker.provider)
        var queue = plan.requests()
        var done = 0, total = queue.count
        let pass = run.passes > 1 ? " (checking again)" : ""
        while !queue.isEmpty {
            if MatchInBackground.shared.expired {
                run.stopped = "iOS stopped it while TwilDiary was in the background. Open TwilDiary and run Force Match again; it sends only what's still different."
                return
            }
            let request = queue.removeFirst()
            done += 1
            MatchInBackground.shared.count(done - 1, of: total)
            var tries = 0
            attempts: while true {
                writeProgress = "Changing \(done) of \(total)\(pass): \(request.count) \(request.summary)…"
                do {
                    let reply: Data
                    if let config {
                        try await turn(plan.tracker, session: session)
                        guard session == generation else { throw CancellationError() }
                        if request.method == "DELETE" { reply = try await store.directClient.read(config, path: request.path, method: "DELETE") }
                        else { reply = try await store.directClient.write(config, path: request.path, body: request.body ?? Data(), partial: true) }
                    } else {
                        reply = try await TraktDirectStore.shared.forcePost(request.path, body: request.body ?? Data(), store: store)
                    }
                    run.tally.add(reply)
                    break attempts
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard session == generation else { throw CancellationError() }
                    // Taking off something that's already gone: done.
                    if request.method == "DELETE", case .rejected(404, _)? = error as? APIError { break attempts }
                    let keys = plan.keys(of: request)
                    switch Self.classify(error) {
                    case .signIn, .stop:
                        // The sign-in, the account's limit, or a pause the service asked for: the
                        // calls after this one would fail the same way.
                        run.stopped = FriendlyError.message(error)
                        return
                    case .retry where tries < 3, .busy where tries < 3:
                        let wait = [5, 15, 45][tries]
                        tries += 1; run.waits += 1
                        writeProgress = "\(plan.tracker.name) is busy; asking again in \(wait) s…"
                        try await Task.sleep(for: .seconds(wait))
                        guard session == generation else { throw CancellationError() }
                        continue attempts
                    case .busy:
                        run.stopped = "\(plan.tracker.name) is still limiting requests after three waits. Run Force Match again in a while; it sends only what’s still different."
                        return
                    case .retry:
                        run.exhausted.formUnion(keys)
                    case .uncertain:
                        run.uncertain.formUnion(keys)
                    case .refused:
                        if let halves = request.halves() {
                            queue.insert(contentsOf: halves, at: 0)
                            total += halves.count; run.splits += 1
                        } else if keys.isEmpty {
                            run.refused[request.summary] = FriendlyError.message(error)
                        } else {
                            for key in keys { run.refused[key] = FriendlyError.message(error) }
                        }
                    case .rejected:
                        // The call itself (a path or method the service doesn't take): not halved.
                        if keys.isEmpty { run.refused[request.summary] = FriendlyError.message(error) }
                        for key in keys { run.refused[key] = FriendlyError.message(error) }
                    }
                    break attempts
                }
            }
        }
    }
    private func forceReport(_ plan: ForceMatchPlan, _ run: ForceRun, source: ForceSource, tracker: MainTracker) -> String {
        func titles(_ keys: [String]) -> String {
            let list = keys.map { run.names[$0] ?? $0 }.sorted()
            return list.prefix(5).joined(separator: ", ") + (list.count > 5 ? " and \(list.count - 5) more" : "")
        }
        let target = plan.tracker.name, winner = source == .diary ? "your diary" : tracker.name
        var text = "Force Match (\(winner) won), on \(target): " + plan.summary.joined(separator: "; ") + "."
        let replies = run.tally.text(service: target)
        if !replies.isEmpty { text += " " + replies }
        if run.waits > 0 { text += " \(target) was busy \(run.waits == 1 ? "once" : "\(run.waits) times"); waited and asked again." }
        if run.passes > 1 { text += " Checked what landed and sent the rest once more." }
        if let stopped = run.stopped { text += " Stopped: \(stopped)" }
        if !run.refused.isEmpty {
            text += " \(target) refused \(titles(Array(run.refused.keys))): \(run.refused.values.first ?? "")."
        }
        guard run.stopped == nil else { return text }
        if let still = run.lastFresh {
            if still.isEmpty {
                text += " Both sides now match."
            } else {
                text += " Still different: \(titles(Array(still.names.keys))). \(target) doesn’t keep them as sent (a title it can’t find, or one it numbers its own way), so they were left as they are; nothing was cleared."
                if run.stuck > 0 { text += " \(run.stuck) of those won’t be sent again on their own." }
            }
        } else {
            text += " What landed couldn’t be checked, because both sides couldn’t be read again. Tap Check now to see where they stand."
        }
        return text
    }

    /// WeTrakr, the way its sync guide describes: the first time (or when the journal can't place
    /// something) its compact lists in full, then only its journal from the last mark: what changed
    /// and how, oldest first, so an unchanged library costs one call.
    private func readWeTrakr(_ client: DirectProviderClient, _ config: ExternalProviderConfig, into library: inout TraktLibrary,
                             activities: TraktActivities) async throws -> (requests: Int, fetched: [TraktDomain]) {
        var requests = 0
        let previous = library.fetchedAt == nil ? nil : library.activities
        let mark = previous?.stamps["journal.mark"]
        var mustReadAll = previous == nil || mark == nil
        var nextMark = mark
        if !mustReadAll, let mark, activities.all != previous?.all {
            var seen = Set<String>()
            for page in 1...20 {
                let data: Data
                do { data = try await client.read(config, path: "/sync/journal", query: ["from_date": mark, "limit": "1000", "page": String(page)]) }
                catch APIError.rejected(let status, _) where (400..<500).contains(status) && status != 429 { mustReadAll = true; break }  // JOURNAL_EXPIRED and the like
                requests += 1
                let before = library, seenBefore = seen
                let (result, after, seenAfter) = try await offMain {
                    var next = before, marks = seenBefore
                    let result = try WeTrakrDecode.applyJournal(data, to: &next, seen: &marks)
                    return (result, next, marks)
                }
                library = after; seen = seenAfter
                if result.needsFullRead { mustReadAll = true; break }
                nextMark = result.mark ?? nextMark
                if result.entries < 1000 { break }
                // More than this reads in one go: the lists instead (the rest was never read until something changed again).
                if page == 20 { mustReadAll = true }
            }
        }
        var fetched: [TraktDomain] = mustReadAll ? [.history, .ratings, .watchlist, .favorites, .dropped] : (nextMark != mark ? [.history] : [])
        if mustReadAll {
            func all(_ path: String) async throws -> [Data] {
                var pages: [Data] = [], after: String?
                for _ in 0..<40 {
                    var query = ["compact": "true", "limit": "5000"]
                    if let after { query["after"] = after }
                    let reply = try await client.readWeTrakr(config, path: path, query: query)
                    requests += 1; pages.append(reply.data)
                    guard let next = reply.next else { break }
                    after = next
                }
                return pages
            }
            var skipped = 0, fresh = TraktLibrary()
            // Each list's pages are decoded away from the main thread.
            func decoded<T: Sendable>(_ pages: [Data], _ decode: @escaping @Sendable (Data, inout Int) throws -> [T]) async throws -> [T] {
                let (items, count) = try await offMain { () throws -> ([T], Int) in
                    var count = 0, items: [T] = []
                    for page in pages { items += try decode(page, &count) }
                    return (items, count)
                }
                skipped += count
                return items
            }
            for path in ["/sync/tracking/watched/history/movies", "/sync/tracking/watched/history/episodes"] {
                fresh.plays += try await decoded(try await all(path)) { try WeTrakrDecode.plays(from: $0, skipped: &$1) }
            }
            for target in ["movies", "shows"] {
                fresh.watchlist += try await decoded(try await all("/sync/tracking/planning/" + target)) { try WeTrakrDecode.listed(from: $0, skipped: &$1) }
                fresh.dropped += try await decoded(try await all("/sync/tracking/dropped/" + target)) { try WeTrakrDecode.listed(from: $0, skipped: &$1) }
                fresh.favorites += try await decoded(try await all("/sync/favorites/" + target)) { try WeTrakrDecode.listed(from: $0, skipped: &$1) }
            }
            fresh.ratings += try await decoded(try await all("/sync/ratings/all")) { try WeTrakrDecode.ratings(from: $0, skipped: &$1) }
            // A full read with far fewer watches than the phone has (a quarter or more gone, 20 or
            // more) is held: your diary stays as it was until the next full read gives the same
            // answer, so a glitch on WeTrakr can't wipe watches (Cinopsys's held removals).
            if Self.holdsDrop(previous: library.plays.count, fresh: fresh.plays.count) {
                throw APIError.message("WeTrakr sent \(fresh.plays.count) watches where the phone has \(library.plays.count). Your diary is kept as it was; if the next read agrees, those removals go through.")
            }
            library.plays = fresh.plays; library.watchlist = fresh.watchlist; library.dropped = fresh.dropped
            library.favorites = fresh.favorites; library.ratings = fresh.ratings; library.skipped = skipped
            // Everything up to here is in; the journal carries on from how far it could be read.
            nextMark = activities.stamps["journal_visible_until"] ?? activities.all
        }
        var stamps = activities.stamps
        if let nextMark { stamps["journal.mark"] = nextMark }
        library.activities = TraktActivities(all: activities.all, stamps: stamps)
        if fetched.isEmpty { fetched = [] }
        return (requests, fetched)
    }

    private static let heldDropKey = "wetrakr.heldDrop"
    /// Whether a full read's drop in watches waits for a second read (see `readWeTrakr`).
    static func holdsDrop(previous: Int, fresh: Int, defaults: UserDefaults = .standard) -> Bool {
        let lost = previous - fresh
        guard previous > 0, lost >= 20, Double(lost) / Double(previous) >= 0.25 else { defaults.removeObject(forKey: heldDropKey); return false }
        // The same answer twice: the removals are real.
        if defaults.object(forKey: heldDropKey) as? Int == fresh { defaults.removeObject(forKey: heldDropKey); return false }
        defaults.set(fresh, forKey: heldDropKey)
        return true
    }

    /// Follows MDBList's cursor, 1,000 items a page, at most 50 pages.
    private func mdblistPages(_ client: DirectProviderClient, _ config: ExternalProviderConfig, _ path: String) async throws
        -> (items: [TrackerDecode.MDBListPage.Item], skipped: Int, calls: Int) {
        var items: [TrackerDecode.MDBListPage.Item] = [], skipped = 0, calls = 0, cursor: String?
        repeat {
            var query = ["limit": "1000"]
            if let cursor { query["cursor"] = cursor }
            let data = try await client.read(config, path: path, query: query)
            let page = try await offMain { try TrackerDecode.mdblistPage(from: data) }
            items += page.items; skipped += page.skipped; calls += 1
            cursor = page.next == cursor ? nil : page.next
        } while cursor != nil && calls < 50
        return (items, skipped, calls)
    }

    private func save(_ library: TraktLibrary, _ tracker: MainTracker) {
        BackgroundFiles.save(library, to: file(tracker), protected: true, excludeFolderFromBackup: true)
    }
    /// Another account signed in to this service: the last one's copy goes, and so does anything running for
    /// it. Only what changed since was read on top of that copy, so one account's diary was shown, and
    /// matched, with the other's changes. Edits waiting for either account stay.
    func forgetCopy(_ tracker: MainTracker) {
        generation = UUID()
        for task in refreshes.values { task.cancel() }
        for task in retryTasks.values { task.cancel() }
        refreshes = [:]; retryTasks = [:]; retries = [:]
        running = nil; writing = nil; writeProgress = nil
        flushing = []; sending = []; inFlight = [:]
        libraries[tracker] = nil; reports[tracker] = nil; errors[tracker] = nil; writeResults[tracker] = nil; plans[tracker] = nil
        if tracker == .simkl { simklWaiting = 0 }
        MatchLedger.clear(tracker)
        BackgroundFiles.cancel(file(tracker))
        try? FileManager.default.removeItem(at: file(tracker))
    }
    /// Sign-out: these copies are diary data, so they go with the diary.
    /// Anything already running for this account can no longer save or show its results.
    func forget() {
        generation = UUID()
        for task in refreshes.values { task.cancel() }
        refreshes = [:]
        running = nil; writing = nil; writeProgress = nil
        libraries = [:]; reports = [:]; errors = [:]; writeResults = [:]; plans = [:]; pending = [:]
        for tracker in MainTracker.others { MatchLedger.clear(tracker) }
        BackgroundFiles.cancel(folder: folder)
        flushing = []; sending = []; inFlight = [:]; retries = [:]
        for task in retryTasks.values { task.cancel() }
        retryTasks = [:]
        try? FileManager.default.removeItem(at: folder)
    }
}

extension DiaryStore {
    /// Trakt holds the diary (the diary on screen comes from it).
    var traktHoldsDiary: Bool { diaryFromTrakt }

    /// Keeps the service your diary lives on current while the app is open: a read when you open or
    /// come back to the app (unless one ran in the last two minutes), then every ten minutes. Each
    /// read first asks the service what changed, so a quiet check is one small request; edits made
    /// offline are sent first. Runs until the app leaves the foreground (the task is cancelled).
    func keepDiaryServiceCurrent() async {
        while !Task.isCancelled {
            await readDiaryServiceIfDue(olderThan: 120)
            try? await Task.sleep(for: .seconds(600))
        }
    }
    func readDiaryServiceIfDue(olderThan seconds: TimeInterval) async {
        guard !isPreview, hasLoadedWorkspace, !Task.isCancelled else { return }
        // Edits still waiting for the other services go out on the same beat (the phone's queue).
        if phoneOnly, !outbox.entries.isEmpty { Task { await self.flushDirectProviders() } }
        func due(_ stamp: String?) -> Bool {
            guard let stamp, let date = try? Date(stamp, strategy: .iso8601) else { return true }
            return Date.now.timeIntervalSince(date) >= seconds
        }
        if traktHoldsDiary {
            let trakt = TraktDirectStore.shared
            guard !trakt.running, !trakt.writing, due(trakt.library?.fetchedAt) || !trakt.pending.isEmpty else { return }
            await trakt.check(store: self)
        } else if let tracker = diaryFromTracker {
            let others = TrackerPreviewStore.shared
            guard others.running == nil, others.writing == nil, due(others.libraries[tracker]?.fetchedAt) || !(others.pending[tracker] ?? []).isEmpty else { return }
            await others.check(tracker, store: self)
        }
    }
    /// What the mirrors are compared with and made to match: the diary you see.
    var diaryToMatch: Workspace { workspace }
}

/// One of Trakt's caps for an account, from /users/settings ("list" · "item_count" · 100).
struct TraktAccountLimit: Identifiable, Hashable, Sendable {
    let group: String
    let name: String
    let value: Int
    let vip: Bool
    var id: String { group + "." + name }
    /// "Lists", "Items per list", "Watchlist items"…
    var label: String {
        let thing = group.replacingOccurrences(of: "_", with: " ").capitalized
        switch name {
        case "count": return thing == "List" ? "Lists" : thing
        case "item_count": return thing == "List" ? "Items per list" : thing + " items"
        default: return thing + " · " + name.replacingOccurrences(of: "_", with: " ")
        }
    }
}

#if DEBUG
extension TrackerPreviewStore {
    /// The screen tests' sample account (see TrackerSamples). Nothing is saved.
    func sample(_ tracker: MainTracker, _ library: TraktLibrary, _ report: TraktDirectStore.Report, plan: TraktWritePlan? = nil) {
        libraries[tracker] = library; reports[tracker] = report; plans[tracker] = plan
    }
}
#endif
