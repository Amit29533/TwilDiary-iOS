import Foundation
import CryptoKit
import TwilDiaryCore

/// Marking a Jellyfin film or episode watched in the diary (when it's finished in the player or on a
/// Chromecast, or marked watched by hand), and taking that watch back when it's un-marked.
@MainActor enum JellyDiary {
    /// What JellySpace has logged since the app opened, by the Jellyfin item: un-marking it takes back
    /// that very watch, never one from before.
    private static var logged: [String: (title: String, when: String)] = [:]
    /// The times of watches taken back (the diary on screen can hold them a moment longer).
    private static var undone: Set<String> = []
    private static var last: Task<Void, Never>?

    private static var queue: JellyDiaryQueue { .shared }
    /// When each item was last put in the diary, before the diary on screen shows it.
    private static var justSent: [String: Date] = [:]
    private static var working = Set<String>()
    static var hasPending: Bool { !queue.entries.isEmpty }
    /// Some go again on their own (the rest wait for you).
    static var hasWaiting: Bool { queue.entries.contains { !$0.needsYou } }
    static var marking: Bool { UserDefaults.standard.object(forKey: JellyPrefs.diaryKey) as? Bool ?? true }
    static func clear() {
        queue.clear()
        logged = [:]
        undone = []
        justSent = [:]
    }
    /// The account pair a watch belongs to, the current form first. It names the Jellyfin user, not the
    /// sign-in's key, which changes when you sign in again; the older forms still find their watches.
    static func scopes(base: String, key: String, user: String?, diary: String) -> [String] {
        func hash(_ parts: [String]) -> String { Data(SHA256.hash(data: Data(parts.joined(separator: "|").utf8))).base64EncodedString() }
        var user = user
        if user?.isEmpty == true { user = nil }
        var all: [String] = []
        if let user {
            all.append(hash(["2", base, user, diary]))
            all.append(hash([base, key, user, diary]))
        }
        all.append(hash([base, key, "", diary]))
        return all
    }
    private static func scopes(_ client: JellyfinClient, _ store: DiaryStore) -> [String] {
        // (The server in use by either of its addresses, or another of yours a download came from.)
        guard !store.needsSignIn, !store.isPreview, let live = JellyServers.shared.client(client.place), client.key == live.key else { return [] }
        let diary: String
        if store.onThisPhone { diary = "local" }
        else if let tracker = store.diaryService,
                let identity = DiaryStore.destination(store.providerSettings.config(for: tracker.provider)) {
            diary = tracker.rawValue + "|" + identity
        } else { return [] }
        return scopes(base: client.place, key: client.key, user: JellyfinUser.cached(client), diary: diary)
    }
    private static func scope(_ client: JellyfinClient, _ store: DiaryStore) -> String? { scopes(client, store).first }
    /// Whether a saved watch is for the accounts connected now.
    static func belongs(_ entry: JellyFinish, _ store: DiaryStore) -> Bool {
        guard let client = JellySpace.client else { return false }
        return scopes(client, store).contains(entry.owner)
    }
    private static func label(_ item: JellyfinClient.Item) -> String? {
        guard item.kind == "Episode" else { return item.Name }
        let number = item.ParentIndexNumber.flatMap { season in item.IndexNumber.map { "S\(season) E\($0)" } } ?? item.Name
        return [item.SeriesName, number].compactMap { $0 }.joined(separator: " · ")
    }
    private static let unreachable = "JellySpace didn’t answer."
    /// `saved`: a watch from the queue, gone over again. `anyway`: you chose to add it although the
    /// title was watched since.
    static func finish(_ id: String, item: JellyfinClient.Item? = nil, client: JellyfinClient,
                       store: DiaryStore, saved: JellyFinish? = nil, anyway: Bool = false) async -> MarkResult {
        guard let owner = scope(client, store) else { return .cancelled }
        let key = owner + "|" + id
        guard working.insert(key).inserted else { return .cancelled }
        queue.active += 1
        defer { working.remove(key); queue.active -= 1 }
        let session = store.sessionRevision
        var entry = saved ?? JellyFinish(item: id, owner: owner, at: store.now)
        entry.diary = store.onThisPhone ? "On this phone" : store.diaryService?.name
        let going = entry
        queue.begin(going)
        defer { queue.end(going) }
        var video = item, lost = false
        if video == nil {
            do { video = try await client.item(id); lost = video == nil }
            catch { video = nil }
        }
        guard !Task.isCancelled, session == store.sessionRevision, owner == scope(client, store) else { return .cancelled }
        let result: MarkResult
        var counted = true
        if let video, video.Id == id {
            entry.label = label(video)
            entry.length = video.RunTimeTicks.map { Double($0) / 10_000_000 }
            if ["Movie", "Episode"].contains(video.kind) {
                result = await mark(video, client: client, store: store, attempts: saved == nil ? 3 : 1, at: entry.at, replay: saved != nil, anyway: anyway)
            } else { result = .skipped("This item has no diary entry.") }
        } else if lost { result = .unmatched("This video isn’t on your server any more.") }
        else { result = .retry(unreachable); counted = false }
        guard session == store.sessionRevision, owner == scope(client, store) else { return .cancelled }
        switch result {
        case .retry(let reason):
            // One that keeps being turned down needs a look; an unreachable server doesn't count.
            let tries = (queue.entries.first { $0.sameViewing(as: entry) }?.tries ?? 0) + 1
            let kept = queue.keep(entry, state: counted && tries >= 5 ? .failed : .waiting, reason: reason, counted: counted)
            if !counted, saved != nil { return .unreachable }
            return kept ? .retry("Diary update saved for retry.") : .retry("Couldn’t save the watch. Check your diary.")
        case .unmatched(let reason):
            queue.keep(entry, state: .failed, reason: reason, counted: true)
        case .conflict(let reason):
            queue.keep(entry, state: .conflict, reason: reason, counted: false)
        case .skipped(let reason):
            // One that was waiting is never dropped without a word.
            if saved != nil, let video, ["Movie", "Episode"].contains(video.kind) {
                queue.keep(entry, state: .failed, reason: reason, counted: true)
            } else if saved != nil { queue.remove(entry) }
        case .done:
            queue.remove(entry)
            justSent[key] = entry.at
            SyncActivity.shared.completed("JellySpace", entry.label ?? "JellySpace video", "Log watch")
        case .cancelled, .unreachable: break
        }
        return result
    }
    /// Those waiting go again; those that need you don't.
    static func retryFinishes(_ store: DiaryStore) async {
        queue.load()
        guard !Task.isCancelled, store.hasLoadedWorkspace, !store.workspace.titles.isEmpty, marking,
              let client = JellySpace.client, let owner = scope(client, store) else { return }
        let session = store.sessionRevision, mine = scopes(client, store)
        for entry in queue.entries where mine.contains(entry.owner) && !entry.needsYou {
            guard !Task.isCancelled, session == store.sessionRevision, owner == scope(client, store) else { return }
            guard queue.entries.contains(entry) else { continue }
            // The server is away: the rest would only wait for it one by one.
            if case .unreachable = await finish(entry.item, client: client, store: store, saved: entry) { return }
        }
    }
    /// Sync Centre's Retry. On one watched since, it's you saying to add it all the same.
    static func retryOne(_ id: String, store: DiaryStore) async {
        guard queue.sending == nil, !store.isPreview, store.hasLoadedWorkspace, let client = JellySpace.client,
              let entry = queue.entries.first(where: { $0.id == id }), belongs(entry, store) else { return }
        queue.sending = id; defer { queue.sending = nil }
        _ = await finish(entry.item, client: client, store: store, saved: entry, anyway: entry.state == .conflict)
    }

    /// Marked watched or unwatched by hand: one change after another, so a quick on and off ends as
    /// you left it.
    static func follow(_ watched: Bool, _ item: JellyfinClient.Item, client: JellyfinClient, store: DiaryStore) {
        guard let owner = scope(client, store) else { return }
        let before = last, session = store.sessionRevision
        last = Task {
            await before?.value
            guard session == store.sessionRevision, owner == scope(client, store) else { return }
            if !watched {
                queue.remove(item: item.Id, owners: scopes(client, store))
                justSent[owner + "|" + item.Id] = nil
            }
            if watched { _ = await finish(item.Id, item: item, client: client, store: store) }
            else { await unmark(item, owner: owner, store: store) }
        }
    }

    enum MarkResult {
        /// `skipped`: nothing to do in the diary. `unmatched`: it can't be told which title it is.
        /// `conflict`: the diary has a later watch of it. `unreachable`: a saved one, server away.
        case done(String), skipped(String), unmatched(String), conflict(String), retry(String), cancelled, unreachable
        var message: String {
            switch self {
            case .done(let text), .skipped(let text), .unmatched(let text), .conflict(let text), .retry(let text): text
            case .cancelled, .unreachable: ""
            }
        }
    }
    static func mark(_ item: JellyfinClient.Item, client: JellyfinClient, store: DiaryStore, attempts: Int = 1, at date: Date? = nil,
                     replay: Bool = false, anyway: Bool = false) async -> MarkResult {
        let session = store.sessionRevision, service = store.diaryService, now = date ?? store.now
        guard let owner = scope(client, store) else { return .cancelled }
        func active() -> Bool {
            !Task.isCancelled && store.sessionRevision == session && store.diaryService == service && owner == scope(client, store)
        }
        for attempt in 0..<max(1, attempts) {
            if attempt > 0 { try? await Task.sleep(for: .seconds(2 * attempt)) }
            guard active() else { return .cancelled }
            // A change being saved just then is waited for: the watch was lost to it before, without a word.
            guard await store.readyToRecord(), active() else { continue }
            let episode = item.kind == "Episode"
            var ids = item.ProviderIds
            if episode {
                // The episode's own TMDB id belongs to a different namespace from its show's.
                guard let series = item.SeriesId, !series.isEmpty else { return .unmatched("Jellyfin doesn’t say which show this is.") }
                guard let show = try? await client.item(series), show.Id == series, show.kind == "Series" else { continue }
                ids = show.ProviderIds
            } else if ids?["Tmdb"] == nil {
                guard let details = try? await client.item(item.Id), details.Id == item.Id else { continue }
                ids = details.ProviderIds
            }
            guard active() else { return .cancelled }
            guard store.hasLoadedWorkspace else { continue }
            guard let tmdb = ids?["Tmdb"].flatMap(Int.init), tmdb > 0 else {
                return .unmatched("No TMDB match in Jellyfin. Identify it there, then retry.")
            }
            // One the diary hasn't got is added first: its watch was left out, and rating it as it ended
            // put it in as Planned.
            let route = CatalogRoute(kind: episode ? .tv : .movie, id: tmdb), name = item.SeriesName ?? item.Name ?? ""
            let known = JellyTitleDiary.title(route, name: name, store: store)
            var title = known
            if title == nil { title = try? await JellyTitleDiary.ensure(route, name: name, store: store) }
            guard active() else { return .cancelled }
            guard let title, title.tmdbId == tmdb, title.isSeries == episode else { continue }
            if episode { await prepare(item, title: title, store: store) }
            let found = episode ? await diaryEpisodes(item, title: title, client: client, store: store) : []
            guard active() else { return .cancelled }
            if episode, found.isEmpty {
                if attempt + 1 < attempts { continue }
                return .retry("Episode not found in your diary")
            }
            let length = item.RunTimeTicks.map { Double($0) / 10_000_000 } ?? 0
            let watches = store.activeEvents.filter { $0.titleId == title.id && !undone.contains($0.watchedAt ?? "") }
            func times(_ id: String?) -> [String?] { watches.filter { $0.episodeId == id }.map(\.watchedAt) }
            func justLogged(_ id: String?) -> Bool { sameViewing(times(id), now: now, length: length, replay: replay) }
            // Sent a moment ago: the diary on screen can still be without it.
            if replay, let sent = justSent[owner + "|" + item.Id], abs(sent.timeIntervalSince(now)) < max(600, length * 0.8) { return .done("Already in your diary") }
            let fresh = found.filter { !justLogged($0.id) }
            if episode ? fresh.isEmpty : justLogged(nil) { return .done("Already in your diary") }
            // Perhaps you added it by hand meanwhile, so it isn't added again without asking.
            if replay, !anyway, let later = laterWatch(episode ? fresh.flatMap { times($0.id) } : times(nil), than: now) {
                return .conflict("Watched again on " + later.diaryTime(date: .abbreviated) + ". Retry adds this earlier watch too.")
            }
            var queued = false
            guard let when = await store.logViewing(title, episodes: fresh, watchedAt: now, onQueued: { queued = true }) else {
                if queued { return .done("Watch queued. Waiting for the diary to refresh.") }
                continue
            }
            guard active() else { return .cancelled }
            logged[owner + "|" + item.Id] = (title.id, when)
            let marked = known == nil ? "Added and marked" : "Marked"
            guard let first = fresh.first, let end = fresh.last else { return .done(marked + " in your diary") }
            return .done(marked + " S\(first.season) E\(first.number)" + (fresh.count > 1 ? "–E\(end.number)" : "") + " in your diary")
        }
        return .retry("Couldn’t mark it in your diary")
    }

    /// The season's episodes, read first when the diary hasn't got them (a show just added has none yet).
    private static func prepare(_ item: JellyfinClient.Item, title: MediaTitle, store: DiaryStore) async {
        guard let season = item.ParentIndexNumber, store.episodesForSeason(title.id, season: season).isEmpty else { return }
        // (TMDB may split the seasons differently: with some episodes here, only a season it lists is read.)
        let none = store.titleEpisodes(title.id).isEmpty
        guard none || title.seasons?.contains(where: { $0.number == season }) == true else { return }
        try? await store.prepareSavedSeason(title, number: season, force: none)
        // They reach the diary on screen a moment after they're read.
        for _ in 0..<20 where (none ? store.titleEpisodes(title.id) : store.episodesForSeason(title.id, season: season)).isEmpty && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Un-marked: the watch JellySpace logged for it comes off the diary and its services again. A watch
    /// it didn't log stays (un-marking something in Jellyfin mustn't cost you years of history).
    private static func unmark(_ item: JellyfinClient.Item, owner: String, store: DiaryStore) async {
        let key = owner + "|" + item.Id
        guard let entry = logged[key], await store.undoViewing(titleID: entry.title, at: entry.when) else { return }
        logged[key] = nil
        undone.insert(entry.when)
    }

    /// Short videos need an end signal as well as real progress. Unknown durations never qualify.
    nonisolated static func finished(_ position: Double, duration: Double, ended: Bool) -> Bool {
        guard position.isFinite, duration.isFinite, duration > 0 else { return false }
        return (duration > 60 || ended) && position >= duration * 0.9
    }

    /// Whether one of these watches is this same viewing: logged so lately that it can't have been
    /// watched again since (less than most of its length ago). It stops a second watch when the same
    /// viewing is marked twice: by hand and by finishing it, or on the phone and on the TV.
    ///
    /// `replay`: a watch gone over again later, so one logged just after it counts too.
    nonisolated static func sameViewing(_ watches: [String?], now: Date, length: Double, replay: Bool = false) -> Bool {
        let window = max(600, length * 0.8)
        return watches.contains { watch in
            guard let at = DiaryDate.parse(watch) else { return false }
            let ago = now.timeIntervalSince(at)
            return ago > (replay ? -window : -60) && ago < window
        }
    }
    /// The first watch after this time, if any.
    nonisolated static func laterWatch(_ watches: [String?], than now: Date) -> Date? {
        watches.compactMap { DiaryDate.parse($0) }.filter { $0 > now }.min()
    }

    /// The diary's episodes: by season and number (each of them, for a file that holds several); else
    /// (when Jellyfin splits the seasons differently, as it often does for anime) by the episode's
    /// place in the whole show, specials left out.
    private static func diaryEpisodes(_ item: JellyfinClient.Item, title: MediaTitle, client: JellyfinClient, store: DiaryStore) async -> [Episode] {
        guard let season = item.ParentIndexNumber, let number = item.IndexNumber, season >= 0, number > 0 else { return [] }
        let covered = Self.numbers(number, to: item.IndexNumberEnd)
        let direct = store.episodesForSeason(title.id, season: season).filter { covered.contains($0.number) }.sorted { $0.number < $1.number }
        if let end = item.IndexNumberEnd, end != covered.upperBound { return [] }
        if completeRange(direct.map(\.number), covering: covered) {
            // A different season split may give the same number to another episode.
            if let date = item.PremiereDate, let aired = direct.first?.airedOn,
               !compatibleDates(date, aired) { return [] }
            return direct
        }
        if !direct.isEmpty || season == 0 { return [] }
        // An ordinal fallback can only identify one episode, never a partial range.
        if covered.count > 1 { return [] }
        guard item.IndexNumberEnd == nil || item.IndexNumberEnd == item.IndexNumber,
              let series = item.SeriesId, let all = try? await client.allEpisodes(of: series, user: nil) else { return [] }
        let order = all.filter { ($0.ParentIndexNumber ?? 0) > 0 }
            .sorted { (($0.ParentIndexNumber ?? 0), ($0.IndexNumber ?? 0)) < (($1.ParentIndexNumber ?? 0), ($1.IndexNumber ?? 0)) }
        let diary = store.titleEpisodes(title.id).filter { $0.season > 0 }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        guard diary.count == order.count, Set(order.map(\.Id)).count == order.count,
              !order.contains(where: { $0.SeriesId != series || ($0.IndexNumberEnd != nil && $0.IndexNumberEnd != $0.IndexNumber) }),
              let place = order.firstIndex(where: { $0.Id == item.Id }),
              order[place].ParentIndexNumber == season, order[place].IndexNumber == number,
              consecutive(order.map { ($0.ParentIndexNumber ?? 0, $0.IndexNumber ?? 0) }),
              consecutive(diary.map { ($0.season, $0.number) }) else { return [] }
        let candidate = diary[place]
        if let date = item.PremiereDate, let aired = candidate.airedOn, !compatibleDates(date, aired) { return [] }
        return [candidate]
    }

    /// Equal row counts alone cannot distinguish duplicate encodes or gaps in either catalogue.
    nonisolated static func consecutive(_ rows: [(Int, Int)]) -> Bool {
        var previous = (0, 0)
        for (season, number) in rows {
            guard season > 0, number > 0 else { return false }
            if season == previous.0 {
                guard number - 1 == previous.1 else { return false }
            } else if season - 1 != previous.0 || number != 1 { return false }
            previous = (season, number)
        }
        return !rows.isEmpty
    }

    nonisolated static func compatibleDates(_ jelly: String, _ diary: String) -> Bool {
        // A premiere at midnight locally can be the previous UTC calendar day.
        guard let left = DiaryDate.parse(String(jelly.prefix(10)) + "T00:00:00Z"),
              let right = DiaryDate.parse(String(diary.prefix(10)) + "T00:00:00Z") else { return true }
        return abs(left.timeIntervalSince(right)) <= 86_400
    }
    nonisolated static func completeRange(_ numbers: [Int], covering expected: ClosedRange<Int>) -> Bool {
        numbers.elementsEqual(expected)
    }
    /// The episode numbers a file covers ("S01E01-E02": 1 and 2).
    nonisolated static func numbers(_ first: Int, to last: Int?) -> ClosedRange<Int> {
        guard first >= 0, let last, last > first, last - first < 20 else { return first...first }
        return first...last
    }
}
