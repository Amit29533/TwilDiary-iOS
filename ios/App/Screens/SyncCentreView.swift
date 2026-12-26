import SwiftUI
import TwilDiaryCore

/// Where an edit that isn't done yet stands. (A finished one is kept as SyncActivity.Receipt.)
enum EditState { case pending, conflict, failed }

struct SyncCentreItem: Identifiable {
    enum Retry: Equatable {
        case write(SyncProviderKind, SyncPayload, UUID?)
        case simkl(String)
        case anime(String)
        case jelly(String)
    }
    /// What deleting its card takes away (owner, 24 Dec 2026: swipe a card left or right).
    enum Removal: Equatable {
        case write(SyncProviderKind, SyncPayload, failure: UUID?)
        case simkl(String), waitingAnime(String, UUID?), notKeptAnime(String), jelly(JellyFinish)
        /// Only a record: nothing was to be sent for it.
        case summary(SyncProviderKind, String), difference(String)
    }
    let id: String
    let service: String
    let title: String
    let action: String
    let state: EditState
    var detail: String? = nil
    var at: Date? = nil
    var retry: Retry? = nil
    var review: SyncProviderKind? = nil
    var comparison: SettingPage? = nil
    var settings: AppDestination? = nil
    /// A saved JellySpace watch you can take off the list.
    var removable: JellyFinish? = nil
    var removal: Removal? = nil
    /// Whether deleting it stops something from being sent: that's asked first.
    var unsent: Bool {
        switch removal {
        case .write, .waitingAnime, .jelly: true
        // (One Simkl didn't keep, or filed as something else, isn't on its way any more.)
        case .simkl: state == .pending || action != "Not kept" && action != "Check match"
        default: false
        }
    }

    static func state(conflict: Bool, error: String?) -> EditState {
        conflict ? .conflict : error == nil ? .pending : .failed
    }

    /// Everything that isn't done: what's on its way or stuck, and the last comparisons' differences.
    @MainActor static func collect(_ store: DiaryStore) -> [Self] { edits(store) + differences(store) }

    /// What it's about, in a word or two: "Watched", "Rating", "Not kept".
    var what: String {
        if let part = action.components(separatedBy: "Last comparison \u{00B7} ").dropFirst().first { return part }
        return ["Not kept", "Check match", "Earlier edit"].contains(action) ? action : SyncChange.words([(service, action)])
    }
    /// "Watched · Next try 5:10 PM", "Rating · Diary 10 · Simkl 9".
    var line: String { [what, detail].compactMap { $0 }.joined(separator: " · ") }

    /// Everything still owed to a service or to the diary. Settings and the Profile tab count the same.
    @MainActor static func edits(_ store: DiaryStore) -> [Self] {
        let activity = SyncActivity.shared
        let trakt = TraktDirectStore.shared
        let trackers = TrackerPreviewStore.shared
        var items: [Self] = []
        let providers: [SyncProviderKind] = [.trakt, .mdblist, .wetrakr]
        for provider in providers {
            let config = store.providerSettings.config(for: provider)
            let destination = DiaryStore.destination(config)
            var seen = Set<String>()
            for entry in store.outbox.pending(for: provider) {
                let owner = entry.destinations?[provider.rawValue]
                let other = owner == nil || owner != destination
                let unclear = entry.uncertainActions?.contains { $0.hasPrefix(provider.rawValue + ":") } == true
                let first = seen.insert(entry.mutation.titleId).inserted
                let reason = entry.providerErrors?[provider.rawValue] ?? (entry.providerErrors == nil ? entry.lastError : nil)
                let payload = SyncPayload.mirror(entry)
                let enabled = store.providerSettings.activeDirectLoggingProviders.contains(provider)
                var detail = reason
                if owner == nil { detail = "Review the account for this older edit before sending." }
                else if other { detail = "Reconnect the original account." }
                else if !enabled { detail = "Sending edits is off for this tracker." }
                else if !first { detail = "Waiting for an earlier edit to this title." }
                else if unclear { detail = "The reply was lost. Retry checks history first." }
                let ready = !other && enabled && first && !store.directFlushes.contains(provider)
                items.append(Self(id: provider.rawValue + entry.id, service: provider.displayName, title: payload.title(store),
                                  action: payload.action, state: state(conflict: other || unclear, error: reason),
                                  detail: detail, at: DiaryDate.parse(entry.createdAt),
                                  retry: ready ? .write(provider, payload, nil) : nil, review: other || !enabled ? provider : nil,
                                  removal: .write(provider, payload, failure: nil)))
            }
            for (index, line) in DeadLetters.legacy(provider).enumerated() {
                items.append(Self(id: "legacy\(provider.rawValue)\(index)", service: provider.displayName, title: line,
                                  action: "Earlier edit", state: .failed, detail: "Only a summary was saved. Reapply the change from the diary.",
                                  removal: .summary(provider, line)))
            }
        }
        for (index, write) in trakt.pending.enumerated() {
            let payload = SyncPayload.trakt(write)
            let username = store.providerSettings.trakt.username ?? ""
            let other = !write.belongs(to: username, previous: username)
            let ready = !other && !trakt.localOnly && !trakt.flushing && !trakt.running && !trakt.writing && index == 0 && store.traktSignedInOnPhone
            let reason = other ? "Reconnect the original Trakt account." : index > 0 ? "Waiting for earlier edits."
                : write.uncertain == true ? "Trakt will be checked before resending." : write.lastError
            items.append(Self(id: "trakt-" + (write.id ?? String(index)), service: "Trakt", title: payload.title(store),
                              action: payload.action, state: state(conflict: other || write.uncertain == true, error: write.lastError),
                              detail: reason, retry: ready ? .write(.trakt, payload, nil) : nil, review: other ? .trakt : nil,
                              removal: .write(.trakt, payload, failure: nil)))
        }
        for tracker in MainTracker.allCases {
            let destination = DiaryStore.destination(store.providerSettings.config(for: tracker.provider))
            // (One made for another account doesn't hold up this one's.)
            let next = trackers.next(tracker, for: destination)
            for (index, write) in (trackers.pending[tracker] ?? []).enumerated() {
                let payload = SyncPayload.tracker(tracker, write)
                let connected = write.belongs(to: destination), first = write == next
                let ready = first && connected && !trackers.flushing.contains(tracker) && trackers.running != tracker && trackers.writing != tracker
                items.append(Self(id: tracker.name + (write.id ?? String(index)), service: tracker.name, title: payload.title(store),
                                  action: payload.action, state: state(conflict: !connected, error: write.lastError),
                                  detail: write.destination == nil ? "Review older edits on the account page." : !connected ? "Reconnect the original account." : !first ? "Waiting for earlier edits." : write.lastError,
                                  retry: ready ? .write(tracker.provider, payload, nil) : nil, review: connected ? nil : tracker.provider,
                                  removal: .write(tracker.provider, payload, failure: nil)))
            }
        }
        for edit in activity.failed {
            let provider = edit.provider
            let other = edit.destination == nil || edit.destination != DiaryStore.destination(store.providerSettings.config(for: provider))
            let blocked: Bool
            switch edit.payload {
            case .mirror(let entry):
                blocked = store.directFlushes.contains(provider) || !store.providerSettings.activeDirectLoggingProviders.contains(provider)
                    || store.outbox.pending(for: provider).contains { $0.mutation.titleId == entry.mutation.titleId }
            case .trakt: blocked = !trakt.pending.isEmpty || trakt.flushing || trakt.localOnly || !store.traktSignedInOnPhone || trakt.running || trakt.writing
            case .tracker(let tracker, _): blocked = trackers.flushing.contains(tracker) || trackers.next(tracker, for: edit.destination) != nil || trackers.running == tracker || trackers.writing == tracker
            }
            let hint = other ? " Reconnect the original account." : blocked ? " Check sending is on and wait for related edits." : ""
            items.append(Self(id: edit.id.uuidString, service: provider.displayName, title: edit.title, action: edit.payload.action,
                              state: other ? .conflict : .failed, detail: edit.reason + hint, at: edit.at,
                              retry: other || blocked ? nil : .write(provider, edit.payload, edit.id), review: other || blocked ? provider : nil,
                              removal: .write(provider, edit.payload, failure: edit.id)))
        }
        items += simklItems()
        items += animeItems(store)
        items += jellyItems(store)
        return items
    }

    @MainActor private static func jellyItems(_ store: DiaryStore) -> [Self] {
        JellyDiaryQueue.shared.entries.map { jelly($0, mine: JellyDiary.belongs($0, store), marking: JellyDiary.marking, connected: JellySpace.client != nil) }
    }
    static func jelly(_ entry: JellyFinish, mine: Bool, marking: Bool, connected: Bool) -> Self {
        let state: EditState = !mine || entry.state == .conflict ? .conflict : entry.state == .failed ? .failed : .pending
        var detail = entry.reason
        if !connected { detail = "Connect JellySpace to send it." }
        else if !mine { detail = "Saved for another account" + (entry.diary.map { " (\($0))" } ?? "") + ". Reconnect it to send." }
        else if !marking { detail = "Marking in your diary is off in JellySpace." }
        let ready = connected && mine && marking
        return Self(id: entry.id, service: "JellySpace", title: entry.label ?? "JellySpace video", action: "Log watch", state: state, detail: detail,
                    at: entry.at, retry: ready ? .jelly(entry.id) : nil, settings: ready ? nil : .jellyspaceSettings,
                    removable: state == .pending ? nil : entry, removal: .jelly(entry))
    }

    /// Read-only comparison snapshots are not queued writes. Sending them without
    /// choosing which side wins could overwrite a newer rating or duplicate a watch.
    @MainActor private static func differences(_ store: DiaryStore) -> [Self] {
        var rows: [Self] = []
        eachDifference(store) { rows.append($0); return true }
        return rows
    }
    /// Whether a comparison's card is left in Sync Centre. The diary card asks this: it said "Needs
    /// attention" for any difference at all, the ones deleted here too, so it never went away.
    @MainActor static func hasDifferences(_ store: DiaryStore) -> Bool {
        var found = false
        eachDifference(store) { _ in found = true; return false }
        return found
    }
    /// Each difference still shown, until `body` says stop.
    @MainActor private static func eachDifference(_ store: DiaryStore, _ body: (Self) -> Bool) {
        let trakt = TraktDirectStore.shared
        let others = TrackerPreviewStore.shared
        let dismissed = Set(SyncActivity.shared.dismissed)
        for tracker in MainTracker.allCases {
            guard store.providerSettings.config(for: tracker.provider).isAuthenticated,
                  let report = tracker == .trakt ? trakt.report : others.reports[tracker] else { continue }
            let snapshot = tracker == .trakt ? trakt.library?.fetchedAt : others.libraries[tracker]?.fetchedAt
            guard compared(report.comparison, tracker: tracker, at: DiaryDate.parse(snapshot), dismissed: dismissed, body) else { return }
        }
        let anime = AniListSync.shared
        if AniListSyncAccount.shared.signedIn, let report = anime.comparison {
            let changes = [("Only in diary", report.missing), ("Progress, status or rating", report.different),
                           ("Only on AniList", report.onlyOnAniList)]
            for (action, values) in changes {
                for (index, value) in values.enumerated() {
                    let difference = differenceKey("anilist", action, value.title, value.detail)
                    guard !dismissed.contains(difference) else { continue }
                    guard body(Self(id: "compare-anime-\(action)-\(index)", service: "AniList", title: value.title,
                                    action: "Last comparison \u{00B7} " + action, state: .conflict,
                                    detail: value.detail, at: anime.checkedAt, comparison: .anime, removal: .difference(difference))) else { return }
                }
            }
        }
    }
    /// One tracker's differences not deleted yet. False once `body` said stop.
    @discardableResult static func compared(_ comparison: TraktComparison, tracker: MainTracker, at date: Date?, dismissed: Set<String>, _ body: (Self) -> Bool) -> Bool {
        let changes: [(String, [TraktComparison.Difference])] = [
            ("Only on " + tracker.name, comparison.onlyOnTrakt), ("Only in diary", comparison.onlyInDiary),
            ("Rating", comparison.ratingDifferences), ("Watchlist", comparison.plannedDifferences),
            ("Favourite", comparison.favoriteDifferences), ("Dropped", comparison.droppedDifferences)
        ]
        for (action, values) in changes {
            for (index, value) in values.enumerated() {
                let difference = differenceKey(tracker.rawValue, action, value.title, value.detail)
                guard !dismissed.contains(difference) else { continue }
                guard body(Self(id: "compare-\(tracker.rawValue)-\(action)-\(index)", service: tracker.name,
                                title: value.title, action: "Last comparison \u{00B7} " + action, state: .conflict,
                                detail: value.detail, at: date, comparison: .tracker(tracker), removal: .difference(difference))) else { return false }
            }
        }
        return true
    }
    /// Known by what differs, so one you deleted stays away until that changes.
    private static func differenceKey(_ service: String, _ action: String, _ title: String, _ detail: String?) -> String {
        [service, action, title, detail ?? ""].joined(separator: "|")
    }

    @MainActor private static func simklItems() -> [Self] {
        let mirror = SimklMirror.shared
        let ready = !mirror.sending && SimklAccount.shared.canSend
        var seen = Set<String>()
        var items: [Self] = []
        for job in mirror.queue.jobs {
            let first = seen.insert(job.titleKey).inserted
            let next = mirror.waits(job)
            // A wait TwilDiary set itself ends when you ask; Simkl's own doesn't.
            let due = next == nil || (job.notBefore ?? .distantPast <= .now && !mirror.pause.asked)
            var detail = job.lastError ?? mirror.lastProblem
            if let next { detail = "Next try " + next.diaryTime() + (job.lastError.map { " · " + $0 } ?? "") }
            else if !first { detail = "Waiting for an earlier edit to this title." }
            else if !SimklAccount.shared.canSend { detail = "Check your account and enable saving to Simkl." }
            items.append(Self(id: job.id, service: "Simkl", title: job.label, action: job.kind.rawValue.capitalized,
                              state: state(conflict: false, error: job.lastError), detail: detail,
                              retry: ready && first && due ? .simkl(job.id) : nil, removal: .simkl(job.id)))
        }
        for item in mirror.notKept {
            let canRetry = ready && item.job.map { !seen.contains($0.titleKey) } == true
            items.append(Self(id: item.id, service: "Simkl", title: item.label, action: "Not kept", state: .failed,
                              detail: item.job == nil ? item.reason + " Only a summary was saved." : item.reason,
                              at: item.at, retry: canRetry ? .simkl(item.id) : nil, removal: .simkl(item.id)))
        }
        items += mirror.filedDifferently.map {
            Self(id: $0.id, service: "Simkl", title: $0.label, action: "Check match", state: .conflict, detail: $0.reason, at: $0.at, comparison: .tracker(.simkl), removal: .simkl($0.id))
        }
        return items
    }

    @MainActor private static func animeItems(_ store: DiaryStore) -> [Self] {
        let anime = AniListSync.shared
        let ready = !anime.sending && !anime.checking && AniListSyncAccount.shared.canSend
        let waiting = Set(anime.waiting)
        var names: [String: String] = [:]
        if !waiting.isEmpty {
            for title in store.workspace.titles {
                if let key = AniListSync.key(title), waiting.contains(key) { names[key] = title.name }
            }
        }
        var items: [Self] = []
        for key in anime.waiting {
            let problem = key == anime.problemKey ? anime.lastProblem : nil
            items.append(Self(id: "anime-" + key, service: "AniList", title: names[key] ?? key, action: "Update anime",
                              state: state(conflict: false, error: problem),
                              detail: AniListSyncAccount.shared.canSend ? problem : "Check your account and enable saving to AniList.",
                              retry: ready ? .anime(key) : nil, removal: .waitingAnime(key, anime.revision(key))))
        }
        for item in anime.notKept where !waiting.contains(item.key) {
            items.append(Self(id: item.id, service: "AniList", title: item.label, action: "Not kept",
                              state: item.reason.hasPrefix("AniList refused") ? .failed : .conflict,
                              detail: item.reason, at: item.at, retry: ready ? .anime(item.key) : nil, removal: .notKeptAnime(item.id)))
        }
        return items
    }

    // MARK: Deleting

    /// What deleting it means, said before it's done.
    @MainActor func consequence(_ store: DiaryStore) -> String {
        switch removal {
        case .jelly: return "\(title) won’t be added to your diary."
        case .write(let provider, _, _):
            // The service your diary is read from: an edit it never gets is gone at the next read.
            let holds = provider == .trakt ? store.diaryFromTrakt : store.diaryFromTracker?.provider == provider
            return "\(title): “\(action)” won’t be sent to \(service)." + (holds ? " \(service) holds your diary, so the change is undone at the next sync." : " Your diary keeps the change.")
        default: return "\(title): “\(action)” won’t be sent to \(service). Your diary keeps the change."
        }
    }
    /// Takes the entry away, unless it's on its way right now or has changed since you were asked.
    @MainActor func delete(_ store: DiaryStore) -> SyncDeletion {
        switch removal {
        case .summary(let provider, let line): DeadLetters.remove(provider, legacy: line) ? .deleted : .gone
        case .difference(let key): SyncActivity.shared.dismiss(key) ? .deleted : .gone
        case .jelly(let entry): JellyDiaryQueue.shared.delete(entry)
        case .simkl(let id): SimklMirror.shared.drop(id)
        case .waitingAnime(let key, let revision): AniListSync.shared.drop(waiting: key, revision: revision)
        case .notKeptAnime(let id): AniListSync.shared.drop(notKept: id)
        case .write(_, _, let failure?): SyncActivity.shared.remove(failure)
        case .write(let provider, .mirror(let entry), nil): store.dropMirror(entry, provider: provider)
        case .write(_, .trakt(let write), nil): TraktDirectStore.shared.drop(write)
        case .write(_, .tracker(let tracker, let write), nil): TrackerPreviewStore.shared.drop(tracker, write)
        case nil: .gone
        }
    }
}

extension DiaryStore {
    var connectedTrackerNames: [String] {
        let settings = providerSettings
        return [
            traktSignedInOnPhone ? "Trakt" : nil,
            settings.mdblist.isAuthenticated ? "MDBList" : nil,
            settings.wetrakr.isAuthenticated ? "WeTrakr" : nil,
            settings.simkl.isAuthenticated ? "Simkl" : nil,
            AniListSyncAccount.shared.signedIn ? "AniList" : nil
        ].compactMap { $0 }
    }
}

/// What isn't done yet for one title, as one card: a line for each tracker.
struct SyncCentreGroup: Identifiable {
    let id: String
    let title: String
    var items: [SyncCentreItem]
    /// Deleting it stops something from being sent: that's asked first.
    var unsent: Bool { items.contains(where: \.unsent) }
    var at: Date? { items.compactMap(\.at).max() }
    /// Titles in the order they first come up. `mark` tells a title's card here from its card in another section.
    static func make(_ items: [SyncCentreItem], mark: String) -> [Self] {
        var groups: [Self] = [], place: [String: Int] = [:]
        for item in items {
            if let at = place[item.title] { groups[at].items.append(item) }
            else { place[item.title] = groups.count; groups.append(Self(id: mark + item.title, title: item.title, items: [item])) }
        }
        return groups
    }
}

/// The finished changes of one day: "Today", "Yesterday", "Wednesday", "18 Dec".
struct SyncCentreDay: Identifiable {
    let id: String
    var changes: [SyncActivity.Receipt]
    static func make(_ changes: some Sequence<SyncActivity.Receipt>, now: Date, calendar: Calendar = .current) -> [Self] {
        var days: [Self] = []
        for change in changes {
            let name = DiaryDate.dayName(change.at, now: now, calendar: calendar)
            if days.last?.id == name { days[days.count - 1].changes.append(change) } else { days.append(Self(id: name, changes: [change])) }
        }
        return days
    }
}

/// How things stand, over the list.
struct SyncCentreSummary: Equatable {
    let needs: Int, waiting: Int
    var title: String {
        needs > 0 ? (needs == 1 ? "1 title needs you" : "\(needs) titles need you")
            : waiting > 0 ? waiting.counted("title", "titles") + " waiting to be sent" : "Everything’s synced"
    }
}

#if DEBUG
/// Entries for the screen tests (`--ui-sync-cards`): some of each kind, with nothing behind them.
@MainActor enum SyncCentreSample {
    static var items: [SyncCentreItem] = [
        SyncCentreItem(id: "sample-failed", service: "Simkl", title: "Takopi’s Original Sin", action: "Rate", state: .failed, detail: "Title not found.", at: .now, retry: .simkl("a"), removal: .simkl("a")),
        SyncCentreItem(id: "sample-compare-2", service: "AniList", title: "Takopi’s Original Sin", action: "Last comparison \u{00B7} Rating", state: .conflict, detail: "Diary 10 · AniList 9", at: .now, comparison: .anime, removal: .difference("c")),
        SyncCentreItem(id: "sample-compare", service: "Simkl", title: "Call of the Night", action: "Last comparison \u{00B7} Rating", state: .conflict, detail: "Diary 10 · Simkl 9", at: .now, comparison: .tracker(.simkl), removal: .difference("b")),
        SyncCentreItem(id: "sample-waiting", service: "Trakt", title: "Control Z", action: "Log watch", state: .pending, detail: "Waiting for earlier edits.", at: .now, removal: .simkl("d")),
    ]
    static var changes: [SyncActivity.Receipt] = {
        func sent(_ trackers: [String], _ action: String, _ ago: TimeInterval) -> [SyncActivity.Receipt.Sent] {
            trackers.enumerated().map { .init(tracker: $0.element, action: action, at: Date.now.addingTimeInterval(-ago - Double($0.offset) * 40)) }
        }
        let list = SyncActivity.Receipt(title: "Severance", sent: sent(["MDBList"], "Update title", 60) + sent(["Trakt"], "Update watchlist", 100) + sent(["Simkl"], "List", 140))
        let watches = SyncActivity.Receipt(title: "Frieren: Beyond Journey’s End", sent: sent(["WeTrakr", "Trakt", "MDBList", "AniList"], "Log watch", 86_400) + sent(["WeTrakr", "Trakt"], "Log watch", 86_700))
        return [list, watches]
    }()
}
#endif

/// How much of a long list is drawn: a page more each time its end comes into view.
struct SyncCentrePages: Equatable {
    static let step = 60
    private(set) var shown = step
    func hasMore(of count: Int) -> Bool { shown < count }
    mutating func more(of count: Int) { if hasMore(of: count) { shown += Self.step } }
}

/// Sync Centre: how things stand, what needs you, what's waiting, then what's done by day, one row per change with
/// the trackers it reached (owner, 25 Dec 2026: each tracker had an entry of its own, so one show had four or five).
struct SyncCentreView: View {
    @Environment(DiaryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pages = SyncCentrePages()
    @State private var service: String?
    @State private var retrying: String?
    @State private var confirmation: SyncCentreItem?
    @State private var notice: String?
    @State private var removing: JellyFinish?
    /// The card swiped open, and the one whose deleting is asked about.
    @State private var swiped: String?
    @State private var deleting: SyncCentreGroup?
    @State private var clearing = false
    /// The finished change opened to each of its trackers.
    @State private var opened: UUID?
    /// Summaries kept in the settings aren't watched: their list is read again after one goes.
    @State private var deleted = 0
    /// Posters by name, looked up once for the titles here.
    @State private var posters: [String: String] = [:]

    private static let services = ["Trakt", "MDBList", "WeTrakr", "Simkl", "AniList", "JellySpace"]
    private var connectionSummary: String {
        let services = store.connectedTrackerNames
        return services.isEmpty ? "Sign in to a tracker in Connections." : "Signed in to " + services.formatted(.list(type: .and)) + "."
    }
    #if DEBUG
    private static let sample = ProcessInfo.processInfo.arguments.contains("--ui-sync-cards")
    #else
    private static let sample = false
    #endif
    private var items: [SyncCentreItem] {
        _ = deleted
        #if DEBUG
        if Self.sample { return SyncCentreSample.items }
        #endif
        return store.isPreview ? [] : SyncCentreItem.collect(store)
    }
    private var changes: [SyncActivity.Receipt] {
        _ = deleted
        #if DEBUG
        if Self.sample { return SyncCentreSample.changes }
        #endif
        return store.isPreview ? [] : SyncActivity.shared.receipts
    }
    private func shown(_ items: [SyncCentreItem]) -> [SyncCentreItem] { service == nil ? items : items.filter { $0.service == service } }
    private func shown(_ changes: [SyncActivity.Receipt]) -> [SyncActivity.Receipt] {
        service == nil ? changes : changes.filter { change in change.sent.contains { $0.tracker == service } }
    }

    /// Everything on the page, worked out once a redraw.
    private struct Listing {
        let all: [SyncCentreItem], done: [SyncActivity.Receipt]
        /// The chosen tracker's (all of them, with none chosen).
        let open: [SyncCentreItem], finished: [SyncActivity.Receipt]
        let needs: [SyncCentreGroup], waiting: [SyncCentreGroup]
        var total: Int { needs.count + waiting.count + finished.count }
        var titles: Set<String> { Set(all.map(\.title)).union(done.map(\.title)) }
    }
    private var listing: Listing {
        let all = items, done = changes, open = shown(all)
        return Listing(all: all, done: done, open: open, finished: shown(done),
                       needs: SyncCentreGroup.make(open.filter { $0.state != .pending }, mark: "needs-"),
                       waiting: SyncCentreGroup.make(open.filter { $0.state == .pending }, mark: "waiting-"))
    }

    var body: some View {
        let listing = listing
        EdgeToEdgeScroll(opaqueHeader: true) {
            // Not lazy: guessing the heights of rows this uneven never settled on an iPhone SE, and the app froze.
            VStack(alignment: .leading, spacing: 12) {
                summary(listing.all, listing.done)
                filters(listing.all, listing.done)
                notes
                if listing.total == 0 { empty }
                entries(listing)
            }.padding(.horizontal, 16).padding(.bottom, 44)
        }
        .diaryScreenBackground().diaryPageNavigation("Sync Centre")
        .toolbar { ToolbarItem(placement: .topBarTrailing) { clearAll(listing) } }
        .task(id: listing.titles) { findPosters(listing.titles) }
        .onDisappear { store.clearDamagedOutbox() }
        .onChange(of: service) { pages = SyncCentrePages() }
        .modifier(SyncCentreEditAsks(confirmation: $confirmation, removing: $removing, notice: $notice, retry: run))
        .modifier(SyncCentreClearAsks(deleting: $deleting, clearing: $clearing, swiped: $swiped, unsent: listing.open.filter(\.unsent), holder: holder,
                                      delete: { clear($0.items, []) }, clear: { everything in clear(everything ? listing.open : [], listing.finished) }))
    }
    private func clearAll(_ listing: Listing) -> some View {
        Button("Clear all") { if listing.open.contains(where: \.unsent) { clearing = true } else { clear(listing.open, listing.finished) } }
            .font(.app(size: 15, weight: .semibold)).tint(HomeStyle.primary).disabled(listing.total == 0 || retrying != nil).accessibilityIdentifier("sync-clear-all")
    }
    /// What couldn't be read or saved, and what came of the last tap.
    @ViewBuilder private var notes: some View {
        if !store.isPreview, let error = SyncActivity.shared.storageError { SettingsFootnote(text: error) }
        if !store.isPreview, let error = JellyDiaryQueue.shared.storageError { SettingsFootnote(text: error) }
        if !store.isPreview, store.outboxDamaged { SettingsFootnote(text: "Some waiting edits couldn’t be read, so they won’t be sent. Check your latest changes on your trackers.") }
        if let notice { SettingsFootnote(text: notice) }
    }
    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing here", systemImage: "arrow.triangle.2.circlepath")
        } description: {
            Text(service.map { "Nothing for \($0)." } ?? "New changes show up as they’re sent.")
        } actions: {
            NavigationLink("Manage connections", value: AppDestination.connections).buttonStyle(.borderedProminent)
        }
    }
    @ViewBuilder private func entries(_ listing: Listing) -> some View {
        let needs = listing.needs, waiting = listing.waiting, total = listing.total
        let days = SyncCentreDay.make(listing.finished.prefix(max(0, pages.shown - needs.count - waiting.count)), now: store.now)
        section("Needs you", needs.prefix(pages.shown))
        section("Waiting to be sent", waiting.prefix(max(0, pages.shown - needs.count)))
        ForEach(days) { day in
            heading(day.id)
            dayCard(day)
        }
        if pages.hasMore(of: total) {
            Color.clear.frame(height: 1).accessibilityHidden(true)
                .onScrollVisibilityChange(threshold: 0.01) { if $0 { pages.more(of: total) } }
        }
        if !listing.done.isEmpty { SettingsFootnote(text: "This iPhone keeps your last 100 changes until you sign out.") }
        if total > 0 { NavigationLink(value: AppDestination.connections) { SettingsLinkLabel(text: "Manage connections") } }
    }
    private func dayCard(_ day: SyncCentreDay) -> some View {
        VStack(spacing: 0) {
            ForEach(day.changes) { change in
                changeRow(change, first: change.id == day.changes.first?.id)
                    .modifier(SwipeAway(id: change.id.uuidString, corner: 0, enabled: retrying == nil, asks: false, open: $swiped) { delete(change) })
                    .transition(.opacity)
            }
        }.clipped().modifier(SettingsCard())
    }

    // MARK: Clearing

    /// The service your diary is read from, if any: an edit it never gets is gone at the next read.
    private var holder: String? { store.diaryFromTrakt ? "Trakt" : store.diaryFromTracker?.name }
    /// What clearing these means, said before it's done.
    static func warning(_ unsent: [SyncCentreItem], holder: String?) -> String {
        var seen = Set<String>()
        let videos = unsent.count { $0.service == "JellySpace" }, services = unsent.map(\.service).filter { $0 != "JellySpace" && seen.insert($0).inserted }
        let edits = unsent.count - videos
        var lines: [String] = []
        if edits > 0 {
            lines.append((edits == 1 ? "1 change hasn’t" : "\(edits) changes haven’t") + " been sent yet. Cleared, \(edits == 1 ? "it" : "they") won’t reach \(services.formatted(.list(type: .or))).")
            if let holder, services.contains(holder) { lines.append("\(holder) holds your diary, so what it doesn’t get is undone at the next sync.") }
            else { lines.append("Your diary keeps \(edits == 1 ? "it" : "them").") }
        }
        if videos > 0 { lines.append(videos.counted("JellySpace video", "JellySpace videos") + " won’t be added to your diary.") }
        return lines.joined(separator: " ")
    }
    private func delete(_ change: SyncActivity.Receipt) { clear([], [change]) }
    private func delete(_ group: SyncCentreGroup) { if group.unsent { deleting = group } else { clear(group.items, []) } }
    private func clear(_ items: [SyncCentreItem], _ changes: [SyncActivity.Receipt]) {
        notice = nil
        withAnimation(.smooth(duration: 0.32)) {
            defer { deleted += 1; swiped = nil }
            #if DEBUG
            if Self.sample {
                let ids = Set(items.map(\.id)), done = Set(changes.map(\.id))
                SyncCentreSample.items.removeAll { ids.contains($0.id) }; SyncCentreSample.changes.removeAll { done.contains($0.id) }
                return
            }
            #endif
            SyncActivity.shared.removeReceipts(Set(changes.map(\.id)))
            // Differences together: a first comparison can have thousands.
            SyncActivity.shared.dismiss(items.compactMap { if case .difference(let key)? = $0.removal { key } else { nil } })
            var kept: [(title: String, why: SyncDeletion)] = []
            for item in items {
                if case .difference? = item.removal { continue }
                let result = item.delete(store)
                if result != .deleted, result != .gone { kept.append((item.title, result)) }
            }
            notice = kept.count == 1 ? kept[0].why.notice(kept[0].title) : kept.isEmpty ? nil : "\(kept.count) changes are still here: they’re being sent, or changed in the meantime. Try again in a moment."
        }
    }

    // MARK: The top

    private func summary(_ all: [SyncCentreItem], _ done: [SyncActivity.Receipt]) -> some View {
        let now = SyncCentreSummary(needs: Set(all.filter { $0.state != .pending }.map(\.title)).count, waiting: Set(all.filter { $0.state == .pending }.map(\.title)).count)
        let signedOut = all.isEmpty && done.isEmpty && store.connectedTrackerNames.isEmpty
        let colour: Color = signedOut ? .secondary : now.needs > 0 ? .orange : now.waiting > 0 ? .blue : .green
        let symbol = signedOut ? "link" : now.needs > 0 ? "exclamationmark" : now.waiting > 0 ? "clock" : "checkmark"
        return HStack(spacing: 13) {
            Image(systemName: symbol).font(.app(size: 18, weight: .bold)).foregroundStyle(colour).contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 40).background(colour.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(signedOut ? "No trackers yet" : now.title).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                Text(underSummary(now, done.first)).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 16).padding(.vertical, 14).modifier(SettingsCard())
            .accessibilityElement(children: .combine).accessibilityIdentifier("sync-summary")
    }
    private func underSummary(_ now: SyncCentreSummary, _ last: SyncActivity.Receipt?) -> String {
        if now.needs > 0, now.waiting > 0 { return "\(now.waiting) more waiting to be sent" }
        guard let last else { return connectionSummary }
        let day = DiaryDate.dayName(last.at, now: store.now)
        return "Last change " + (["Today", "Yesterday"].contains(day) ? day.lowercased() : day) + " at " + last.at.diaryTime()
    }
    /// All, then the trackers you're signed in to and any with an entry here; a dot on one that needs you.
    @ViewBuilder private func filters(_ all: [SyncCentreItem], _ done: [SyncActivity.Receipt]) -> some View {
        let used = Set(store.connectedTrackerNames).union(all.map(\.service)).union(done.flatMap { $0.sent.map(\.tracker) })
        let names = Self.services.filter(used.contains), troubled = Set(all.filter { $0.state != .pending }.map(\.service))
        if names.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    filter(nil) { Text("All").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).padding(.horizontal, 14) }
                    ForEach(names, id: \.self) { name in
                        filter(name) { SyncTrackerLogo(name: name, size: 28) }
                            .overlay(alignment: .topTrailing) {
                                if troubled.contains(name) { Circle().fill(.orange).frame(width: 9, height: 9).offset(x: 2, y: -2).accessibilityHidden(true) }
                            }
                            .accessibilityLabel(name).accessibilityValue(troubled.contains(name) ? "Needs you" : "")
                    }
                }.padding(.vertical, 3).padding(.horizontal, 2)
            }.scrollBounceBehavior(.basedOnSize, axes: .horizontal).scrollClipDisabled()
        }
    }
    private func filter<Face: View>(_ name: String?, @ViewBuilder face: () -> Face) -> some View {
        let chosen = service == name, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { withAnimation(.smooth(duration: 0.25)) { service = chosen ? nil : name } } label: {
            face().frame(minWidth: 44, minHeight: 44).background(HomeStyle.card, in: shape)
                .overlay(shape.strokeBorder(chosen ? ThemeStore.accent : .clear, lineWidth: 2)).contentShape(shape)
        }.buttonStyle(.springPress).accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier("sync-filter-" + (name ?? "all"))
    }

    // MARK: The entries

    private func heading(_ text: String) -> some View {
        Text(text).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.secondary).padding(.leading, 4).padding(.top, 6).padding(.bottom, -4).accessibilityAddTraits(.isHeader)
    }
    @ViewBuilder private func section(_ name: String, _ groups: ArraySlice<SyncCentreGroup>) -> some View {
        if !groups.isEmpty {
            heading(name)
            ForEach(groups) { group in
                card(group).modifier(SwipeAway(id: group.id, enabled: group.items.allSatisfy { $0.removal != nil } && retrying == nil, asks: group.unsent, open: $swiped) { delete(group) })
                    .transition(.opacity)
            }
        }
    }
    private func poster(_ title: String) -> some View {
        Artwork(path: posters[title], title: title, initialsOnly: false).frame(width: 34, height: 51).clipShape(RoundedRectangle(cornerRadius: Studio.corner(6), style: .continuous)).accessibilityHidden(true)
    }
    /// One title with something still to do: a line for each tracker, and what you can do about it.
    private func card(_ group: SyncCentreGroup) -> some View {
        HStack(alignment: .top, spacing: 12) {
            poster(group.title)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(group.title).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(3)
                    Spacer(minLength: 0)
                    if let at = group.at { Text(time(at)).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1).fixedSize() }
                }
                ForEach(group.items) { item in
                    let words = HStack(alignment: .top, spacing: 9) {
                        SyncTrackerLogo(name: item.service, size: 22)
                        Text(item.line).font(.app(size: 14)).foregroundStyle(HomeStyle.primary.opacity(0.85)).padding(.top, 2).frame(maxWidth: .infinity, alignment: .leading)
                    }.accessibilityElement(children: .combine).accessibilityLabel(item.service + ", " + item.line)
                    // Two buttons, or large text, go under the words.
                    if item.removable != nil || typeSize.isAccessibilitySize {
                        VStack(alignment: .trailing, spacing: 6) { words; HStack(spacing: 14) { actions(item) } }
                    } else {
                        HStack(alignment: .center, spacing: 8) { words; actions(item).fixedSize() }
                    }
                }
            }
        }.padding(14).modifier(SettingsCard())
    }
    private func time(_ date: Date) -> String {
        let day = DiaryDate.dayName(date, now: store.now)
        return day == "Today" ? date.diaryTime() : day
    }
    /// A finished change: its trackers' logos at the right; a tap shows each with its time.
    private func changeRow(_ change: SyncActivity.Receipt, first: Bool) -> some View {
        let trackers = change.trackers, isOpen = opened == change.id
        return VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.snappy(duration: 0.28)) { opened = isOpen ? nil : change.id } } label: {
                HStack(spacing: 12) {
                    poster(change.title)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(change.title).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        Text(change.words + " · " + change.at.diaryTime()).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        if typeSize.isAccessibilitySize { logos(trackers) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if !typeSize.isAccessibilitySize { logos(trackers).layoutPriority(1) }
                }.padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityElement(children: .ignore)
                .accessibilityLabel([change.title, change.words, change.at.diaryTime(), "sent to " + trackers.map(\.tracker).formatted(.list(type: .and))].joined(separator: ", "))
                .accessibilityAddTraits(.isButton).accessibilityHint(isOpen ? "Closes it" : "Shows each tracker").accessibilityIdentifier("sync-change")
            if isOpen {
                VStack(spacing: 0) {
                    ForEach(trackers, id: \.tracker) { sent in
                        HStack(spacing: 9) {
                            SyncTrackerLogo(name: sent.tracker, size: 20)
                            Text(sent.tracker).foregroundStyle(HomeStyle.primary.opacity(0.85))
                            Spacer(minLength: 8)
                            Text(sent.at.diaryTime()).foregroundStyle(HomeStyle.secondary).monospacedDigit()
                            Image(systemName: "checkmark").font(.app(size: 12, weight: .bold)).foregroundStyle(.green).accessibilityLabel("Sent")
                        }.font(.app(size: 14)).frame(minHeight: 30).accessibilityElement(children: .combine).accessibilityIdentifier("sync-sent-" + sent.tracker)
                    }
                }.padding(.leading, 60).padding(.trailing, 14).padding(.bottom, 10).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity).background(HomeStyle.card)
        .overlay(alignment: .top) { if !first { Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, 60) } }
    }
    private func logos(_ trackers: [SyncActivity.Receipt.Sent]) -> some View {
        HStack(spacing: 5) { ForEach(trackers, id: \.tracker) { SyncTrackerLogo(name: $0.tracker, size: 20) } }
    }
    private func findPosters(_ names: Set<String>) {
        var found: [String: String] = [:]
        for title in store.workspace.titles where names.contains(title.name) && found[title.name] == nil { found[title.name] = title.poster }
        if found != posters { posters = found }
    }
    @ViewBuilder private func actions(_ item: SyncCentreItem) -> some View {
        Group {
            if let entry = item.removable, !store.isPreview {
                Button("Remove", role: .destructive) { removing = entry }.font(.app(size: 15, weight: .bold)).buttonStyle(.borderless)
                    .frame(minHeight: 44).disabled(retrying != nil)
                    .accessibilityLabel("Remove \(item.title)").accessibilityIdentifier("sync-remove-" + item.id)
            }
            if let page = item.settings {
                NavigationLink(value: page) { Text("Open JellySpace") }.buttonStyle(SettingsPillButtonStyle())
            } else if let page = item.comparison {
                NavigationLink(value: SettingRoute(page: page, section: nil)) { Text("Review") }.buttonStyle(SettingsPillButtonStyle())
                    .accessibilityLabel("Review differences for \(item.title) on \(item.service)")
            } else if let provider = item.review, let tracker = MainTracker(rawValue: provider.rawValue) {
                NavigationLink(value: SettingRoute(page: .mirror(tracker), section: nil)) { Text("Review") }.buttonStyle(SettingsPillButtonStyle())
                    .accessibilityLabel("Review account on \(item.service)")
            } else if item.retry != nil && !store.isPreview {
                Button {
                    if item.state == .failed || item.state == .conflict { confirmation = item }
                    else { run(item) }
                } label: {
                    if retrying == item.id { ProgressView().tint(ThemeStore.current.native ? .white : HomeStyle.chipText) } else { Text("Retry") }
                }.buttonStyle(SettingsPillButtonStyle()).disabled(retrying != nil)
                    .accessibilityLabel("Retry \(item.action) for \(item.title) on \(item.service)")
                    .accessibilityIdentifier("sync-retry-" + item.id)
            }
        }.lineLimit(1)
    }

    private func run(_ item: SyncCentreItem) {
        guard retrying == nil, !store.isPreview else { return }
        retrying = item.id
        notice = nil
        let session = store.sessionRevision
        Task {
            defer { retrying = nil }
            guard session == store.sessionRevision, let current = SyncCentreItem.collect(store).first(where: { $0.id == item.id }),
                  let retry = current.retry, retry == item.retry else {
                notice = "This edit changed or is already being processed."
                return
            }
            switch retry {
            case .anime(let key): await AniListSync.shared.retryOne(key, store: store)
            case .simkl(let id): await SimklMirror.shared.retryOne(id, store: store)
            case .jelly(let id): await JellyDiary.retryOne(id, store: store)
            case .write(let provider, let payload, let failure):
                switch payload {
                case .mirror(let entry): await store.retryMirror(entry, provider: provider, failure: failure)
                case .trakt(let write): await TraktDirectStore.shared.retryOne(write, failure: failure, store: store)
                case .tracker(let tracker, let write):
                    await TrackerPreviewStore.shared.retryOne(tracker, write: write, failure: failure, store: store)
                }
            }
            if session == store.sessionRevision, SyncCentreItem.collect(store).contains(where: { $0.id == item.id }) {
                notice = "\(item.service) still has this edit waiting for attention."
            }
        }
    }
}

/// Asked before a saved edit is sent again, or a JellySpace watch is taken off.
private struct SyncCentreEditAsks: ViewModifier {
    @Binding var confirmation: SyncCentreItem?
    @Binding var removing: JellyFinish?
    @Binding var notice: String?
    let retry: (SyncCentreItem) -> Void
    func body(content: Content) -> some View {
        content
            .alert("Retry this saved edit?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { item in
                Button("Retry") { retry(item) }
                Button("Cancel", role: .cancel) {}
            } message: { item in Text(Self.words(item)) }
            .alert("Remove this watch?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { entry in
                Button("Remove", role: .destructive) { withAnimation(.smooth(duration: 0.32)) { notice = JellyDiaryQueue.shared.delete(entry).notice(entry.label ?? "This video") } }
                Button("Cancel", role: .cancel) {}
            } message: { entry in Text("\(entry.label ?? "This video") won’t be added to your diary.") }
    }
    private static func words(_ item: SyncCentreItem) -> String {
        guard item.service == "JellySpace" else { return "\(item.title) on \(item.service). This can replace a newer change to the same title." }
        return "Adds \(item.title) to your diary" + (item.at.map { " for " + $0.diaryTime(date: .abbreviated) } ?? "") + "."
    }
}

/// Asked before something that hasn't been sent is deleted, one title's or all of it.
private struct SyncCentreClearAsks: ViewModifier {
    @Environment(DiaryStore.self) private var store
    @Binding var deleting: SyncCentreGroup?
    @Binding var clearing: Bool
    @Binding var swiped: String?
    let unsent: [SyncCentreItem]
    let holder: String?
    let delete: (SyncCentreGroup) -> Void
    /// Everything, or only what's finished: what waits to be sent or for you stays.
    let clear: (Bool) -> Void
    func body(content: Content) -> some View {
        content
            .alert("Delete this edit?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil; swiped = nil } }), presenting: deleting) { group in
                Button("Delete", role: .destructive) { delete(group) }
                Button("Cancel", role: .cancel) {}
            } message: { group in Text(group.items.filter(\.unsent).map { $0.consequence(store) }.joined(separator: "\n")) }
            .alert("Clear all?", isPresented: $clearing) {
                Button("Clear finished only") { clear(false) }
                Button("Clear everything", role: .destructive) { clear(true) }
                Button("Cancel", role: .cancel) {}
            } message: { Text(SyncCentreView.warning(unsent, holder: holder)) }
    }
}

/// A tracker's logo by the name Sync Centre keeps.
struct SyncTrackerLogo: View {
    let name: String
    let size: CGFloat
    static func service(_ name: String) -> BrandLogo.Service? {
        switch name {
        case "Trakt": .trakt
        case "MDBList": .mdblist
        case "WeTrakr": .wetrakr
        case "Simkl": .simkl
        case "AniList": .anilist
        case "JellySpace": .jellyfin
        default: nil
        }
    }
    var body: some View {
        if let service = Self.service(name) { BrandLogo(service: service, size: size) }
        else { Image(systemName: "arrow.triangle.2.circlepath").font(.app(size: size * 0.6, weight: .semibold)).foregroundStyle(HomeStyle.secondary).frame(width: size, height: size) }
    }
}
