import Foundation
import Observation
import BackgroundTasks
import TwilDiaryCore

// The app reads and writes Trakt directly (api.trakt.tv) with this iPhone's own Trakt sign-in,
// and keeps the last read on the phone.

/// A current Trakt access token, from this iPhone's own sign-in.
struct TraktDirectToken: Decodable, Sendable {
    let accessToken: String
    /// Milliseconds since 1970, as the Worker stores it.
    let expiresAt: Double
    let clientId: String
    let username: String
    var usable: Bool { Date.now.timeIntervalSince1970 * 1000 < expiresAt - 300_000 }
}

/// Trakt's API with the owner's token: version 2 headers, waits out "too many requests"
/// (Retry-After, at most twice), and reports how many pages a list has.
struct TraktDirectClient: Sendable {
    let token: TraktDirectToken
    var session: URLSession = .shared
    private static let base = URL(string: "https://api.trakt.tv")!
    struct Reply: Sendable { let data: Data; let pageCount: Int }
    /// A write (Trakt allows one a second): waits out "too many requests", and never retries a
    /// write whose answer was lost, so a play is never sent twice.
    func post(_ path: String, body: Data) async throws -> Data {
        var request = URLRequest(url: Self.base.appending(path: path), timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("TwilDiary/2.0.0", forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(token.clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization")
        try ProviderCooldowns.check(Self.base)
        for attempt in 0..<3 {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if status == 429, attempt == 2, let http { ProviderCooldowns.record(Self.base, http) }
            // 429 means Trakt refused before writing anything, so asking again is safe.
            if status == 429 && attempt < 2 {
                let wait = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
                try await Task.sleep(for: .seconds(min(max(wait, 1), 30)))
                continue
            }
            if status == 420 { throw TraktWriteError(status: 420, message: "Trakt says your account is at its limit (HTTP 420) for \(path). A Trakt VIP account lifts it.") }
            if status == 401 || status == 403 { throw TraktWriteError(status: status, message: "Trakt didn’t accept the sign-in (HTTP \(status)). Reconnect Trakt, then try again.") }
            guard (200..<300).contains(status) else { throw TraktWriteError(status: status, message: "Trakt answered HTTP \(status) for \(path).") }
            return data
        }
        throw TraktWriteError(status: 429, message: "Trakt is busy right now. Try again in a minute.")
    }
    /// PUT or DELETE (a note): one try; a refusal or a lost answer throws.
    func send(_ method: String, _ path: String, body: Data? = nil) async throws -> Data {
        try ProviderCooldowns.check(Self.base)
        var request = URLRequest(url: Self.base.appending(path: path), timeoutInterval: 30)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("TwilDiary/2.0.0", forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(token.clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
        if status == 429, let http { ProviderCooldowns.record(Self.base, http) }
        if status == 420 { throw TraktWriteError(status: 420, message: "Trakt says your account is at its notes limit (HTTP 420). A Trakt VIP account lifts it.") }
        guard (200..<300).contains(status) || (method == "DELETE" && status == 404) else { throw TraktWriteError(status: status, message: "Trakt answered HTTP \(status) for \(path).") }
        return data
    }
    func get(_ path: String, query: [String: String] = [:]) async throws -> Reply {
        var components = URLComponents(url: Self.base.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        var request = URLRequest(url: components.url!, timeoutInterval: 30)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The same identity as the Worker's Trakt requests, which Trakt's edge accepts.
        request.setValue("TwilDiary/2.0.0", forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(token.clientId, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization")
        try ProviderCooldowns.check(Self.base)
        for attempt in 0..<3 {
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if status == 429, attempt == 2, let http { ProviderCooldowns.record(Self.base, http) }
            if status == 429 && attempt < 2 {
                let wait = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2
                try await Task.sleep(for: .seconds(min(max(wait, 1), 30)))
                continue
            }
            if status == 401 || status == 403 { throw APIError.message("Trakt didn’t accept the sign-in (HTTP \(status)). Reconnect Trakt, then check again.") }
            guard (200..<300).contains(status) else { throw APIError.message("Trakt answered HTTP \(status) for \(path).") }
            return Reply(data: data, pageCount: Int(http?.value(forHTTPHeaderField: "X-Pagination-Page-Count") ?? "") ?? 1)
        }
        throw APIError.message("Trakt is busy right now. Try again in a minute.")
    }
}

/// A Trakt write that reached Trakt and was answered with this HTTP status.
struct TraktWriteError: LocalizedError, Sendable {
    let status: Int
    let message: String
    var errorDescription: String? { message }
}

/// What a failed write means for the edit.
enum TraktDelivery: Equatable, Sendable {
    /// Never left the phone (no network): safe to send later.
    case notSent
    /// Trakt may or may not have it (the answer was lost): check before sending again.
    case uncertain
    /// Trakt is busy or down (429 after waiting, 5xx): send later.
    case retryLater
    /// The sign-in needs renewing: keep it until Trakt is reconnected.
    case authBlocked
    /// Trakt refused this edit (other 4xx, account limit): sending it again won't help.
    case rejected

    /// Our own pause after the service asked for one (see `ProviderCooldowns`): nothing was sent, and
    /// nothing is wrong with the edit, so it never counts against the edit's tries.
    static func paused(_ error: Error) -> Bool {
        if let error = error as? APIError, case .message(let text) = error { return text.contains("slow down") }
        return false
    }
    /// A failure that says nothing about the edit itself: never sent (offline), a pause the service
    /// asked for, or a sign-in to renew. The edit waits; it isn't used up and set aside.
    static func keepsWaiting(_ error: Error) -> Bool { paused(error) || needsSignIn(error) || of(error) == .notSent }
    static func needsSignIn(_ error: Error) -> Bool {
        if paused(error) { return false }
        if let error = error as? APIError {
            switch error {
            case .rejected(let status, _): return status == 401 || status == 403
            case .signIn: return true
            case .message(let text): return text.contains("Reconnect") || text.contains("sign-in")
            default: return false
            }
        }
        return (error as? TraktWriteError).map { $0.status == 401 || $0.status == 403 } ?? false
    }
    static func of(_ error: Error) -> TraktDelivery {
        // Our own cool-down after the service asked us to slow down: nothing was sent.
        if let error = error as? APIError, case .message(let text) = error, text.contains("slow down") { return .retryLater }
        if let error = error as? TraktWriteError {
            switch error.status {
            case 401, 403: return .authBlocked
            case 408: return .uncertain
            case 429, 500...: return .retryLater
            default: return .rejected
            }
        }
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return .rejected }
        let neverSent: Set<Int> = [NSURLErrorNotConnectedToInternet, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
                                   NSURLErrorDNSLookupFailed, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
                                   NSURLErrorCallIsActive, NSURLErrorAppTransportSecurityRequiresSecureConnection]
        return neverSent.contains(error.code) ? .notSent : .uncertain
    }
}

/// Cinopsys merges unsent edits that set the same thing on the same title (a rating, the watchlist,
/// a favourite, dropped, WeTrakr's planning or dropped): only the last choice is sent.
/// Plays are events, never merged. nil: not a mergeable state change.
enum PendingMerge {
    static func key(_ path: String, _ body: [String: Any]) -> String? {
        let family: String
        switch path {
        case "/sync/ratings", "/sync/ratings/remove": family = "rating"
        case "/sync/watchlist", "/sync/watchlist/remove", "/watchlist/items/add", "/watchlist/items/remove": family = "watchlist"
        case "/sync/favorites", "/sync/favorites/remove": family = "favourite"
        case "/users/hidden/dropped", "/users/hidden/dropped/remove", "/sync/dropped", "/sync/dropped/remove": family = "dropped"
        case "/sync/add-to-list": family = "list"
        case "/sync/tracking", "/sync/tracking/remove":
            // WeTrakr's planning and dropped are states; its watched entries are plays.
            let items = ["movies", "shows"].flatMap { (body[$0] as? [[String: Any]]) ?? [] }
            guard !items.isEmpty, items.allSatisfy({ ["planning", "dropped"].contains($0["status"] as? String ?? "") }) else { return nil }
            family = "tracking"
        default: return nil
        }
        var titles: [String] = []
        for slot in ["movies", "shows"] {
            for item in (body[slot] as? [[String: Any]]) ?? [] {
                guard let tmdb = ((item["ids"] as? [String: Any])?["tmdb"] as? NSNumber)?.intValue else { return nil }
                titles.append(slot + ":" + String(tmdb))
            }
        }
        guard titles.count == 1 else { return nil }
        return family + "|" + titles[0]
    }
}

/// The last direct read of Trakt and how it compares with the diary (Trakt page → Direct from Trakt).
@MainActor @Observable final class TraktDirectStore {
    static let shared = TraktDirectStore()
    struct Report: Equatable {
        let seconds: Double
        let requests: Int
        /// Lists re-read this time; empty when Trakt reported no change.
        let fetched: [TraktDomain]
        /// Lists Trakt wouldn't give this time; re-read on the next check.
        let unavailable: [TraktDomain]
        let skipped: Int
        let comparison: TraktComparison
    }
    private(set) var library: TraktLibrary?
    private(set) var report: Report?
    private(set) var running = false
    var error: String?
    private var token: TraktDirectToken?
    /// Changes on sign-out. Reads and sends compare it after every wait, so work started for the
    /// previous account can't save, show or send anything once it's gone.
    @ObservationIgnored private var generation = UUID()
    /// Goes up each time a read of Trakt comes back and replaces the copy here. A `check` can end
    /// without one (another read under way, edits still waiting, an edit made meanwhile); Force
    /// Match plans only from a copy it knows was just read.
    @ObservationIgnored private(set) var readCount = 0
    private var file: URL
    private let traktFile: URL
    /// "On this phone" (no account): the same diary and edits as Trakt's, kept in its own file and
    /// never sent anywhere.
    static let localKey = "localDiary"
    private(set) var localOnly = UserDefaults.standard.bool(forKey: TraktDirectStore.localKey)
    private static let localFile = URL.applicationSupportDirectory.appending(path: "Local/library.json")
    init(file: URL = URL.applicationSupportDirectory.appending(path: "Trakt/library.json")) {
        self.traktFile = file
        self.file = UserDefaults.standard.bool(forKey: TraktDirectStore.localKey) ? Self.localFile : file
        load()
    }
    /// The saved copy, read. A missing file is a new diary; one that's there but can't be read is a
    /// different thing: on this phone it's the only copy, so it's left exactly as it is (with a copy
    /// beside it) and nothing is saved over it. A damaged file, or one from a newer build, used to be
    /// replaced by an empty diary the moment On this phone was chosen.
    private func load() {
        switch Self.read(file) {
        case .found(let saved):
            library = saved
            if error == Self.unreadable { error = nil }
        case .absent:
            library = nil
            if localOnly {
                let empty = TraktLibrary(fetchedAt: Date.now.formatted(.iso8601))
                library = empty; save(empty)
            }
        case .unreadable:
            library = nil
            guard localOnly else { return }
            Self.keepCopy(of: file)
            error = Self.unreadable
        }
    }
    private static let unreadable = "Your diary on this phone couldn’t be read, so it’s been left as it was. Nothing new is saved over it; try again after updating the app."
    private enum Saved { case found(TraktLibrary), absent, unreadable }
    private static func read(_ url: URL) -> Saved {
        do {
            let library = try JSONDecoder().decode(TraktLibrary.self, from: Data(contentsOf: url))
            BackgroundFiles.openWhenLocked(url)
            return .found(library)
        }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .absent }
        catch { return .unreadable }
    }
    /// The unreadable file's bytes, copied beside it once (library.unreadable.json).
    private static func keepCopy(of url: URL) {
        let copy = url.deletingPathExtension().appendingPathExtension("unreadable.json")
        guard !FileManager.default.fileExists(atPath: copy.path) else { return }
        try? FileManager.default.copyItem(at: url, to: copy)
    }
    /// Read again when it couldn't be before: the app started in the background while the phone was
    /// locked, or the file was unreadable then. Trakt's copy too: with no connection it was the only
    /// diary there was, and the app stayed empty. True when it was read now.
    @discardableResult func reloadIfUnread() -> Bool {
        guard library == nil, case .found = Self.read(file) else { return false }
        load()
        return true
    }
    /// Switches between the on-this-phone diary and Trakt's copy (each keeps its own file).
    @discardableResult func useLocal(_ on: Bool) -> Bool {
        var opened: TraktLibrary?
        if on {
            do {
                do { opened = try JSONDecoder().decode(TraktLibrary.self, from: Data(contentsOf: Self.localFile)) }
                catch let readError as CocoaError where readError.code == .fileReadNoSuchFile {
                    let empty = TraktLibrary(fetchedAt: Date.now.formatted(.iso8601))
                    try BackgroundFiles.saveImmediately(empty, to: Self.localFile, protected: true)
                    opened = empty
                }
            } catch {
                Self.keepCopy(of: Self.localFile)
                self.error = Self.unreadable
                return false
            }
        }
        YourListsStore.shared.forget()
        UserDefaults.standard.set(on, forKey: Self.localKey)
        localOnly = on
        generation = UUID(); token = nil; report = nil; plan = nil
        resetSender()
        file = on ? Self.localFile : traktFile
        if on { library = opened; error = nil }
        else { if error == Self.unreadable { error = nil }; load() }
        return true
    }

    func check(store: DiaryStore) async {
        guard !running else { return }
        if localOnly {
            if library == nil {
                do { library = try JSONDecoder().decode(TraktLibrary.self, from: Data(contentsOf: file)) }
                catch {
                    store.error = "The local diary is unavailable. Unlock your phone and refresh, or recover from a backup."
                    return
                }
                store.error = nil
            }
            store.applyDiarySource()
            return
        }
        if store.isPreview { error = "Direct Trakt reads need a real Trakt connection."; return }
        running = true; error = nil
        let started = Date.now, session = generation, editsAtStart = edits
        defer { if session == generation { running = false } }
        do {
            try await ensureToken(store)
            guard session == generation, let token else { return }
            let client = TraktDirectClient(token: token)
            // Edits made offline go first; still offline means there's nothing to read either.
            guard await sendPending(client, owner: token.username, session: session, store: store) else { return }
            var requests = 1
            let activities = try TraktDecode.activities(from: try await client.get("/sync/last_activities").data)
            var library = self.library ?? TraktLibrary()
            let changed = activities.changed(since: library.activities)
            let due = TraktDomain.allCases.filter { changed.contains($0) }
            var skipped = 0, unavailable: [TraktDomain] = []
            for domain in due {
                do {
                    switch domain {
                    case .history:
                        let (items, bad, calls) = try await pages(client, "/sync/history", decode: TraktDecode.history)
                        library.plays = items; skipped += bad; requests += calls
                    case .ratings:
                        let (items, bad, calls) = try await both(client, "/sync/ratings", decode: TraktDecode.ratings)
                        library.ratings = items; skipped += bad; requests += calls
                    case .watchlist:
                        let (items, bad, calls) = try await both(client, "/sync/watchlist", decode: TraktDecode.listed)
                        library.watchlist = items; skipped += bad; requests += calls
                    case .favorites:
                        let (items, bad, calls) = try await both(client, "/sync/favorites", decode: TraktDecode.listed)
                        library.favorites = items; skipped += bad; requests += calls
                    case .dropped:
                        let (items, bad, calls) = try await pages(client, "/users/hidden/dropped", query: ["type": "show"], decode: TraktDecode.listed)
                        library.dropped = items; skipped += bad; requests += calls
                    case .notes:
                        let (items, bad, calls) = try await pages(client, "/users/me/notes", decode: TraktDecode.notes)
                        library.notes = items; skipped += bad; requests += calls
                    }
                } catch {
                    // Newer Trakt features: one that fails leaves the rest of the check intact.
                    guard [.favorites, .dropped, .notes].contains(domain) else { throw error }
                    unavailable.append(domain); requests += 1
                }
            }
            // A list Trakt wouldn't give keeps the old activity times, so the next check asks again.
            library.activities = unavailable.isEmpty ? activities : library.activities
            library.skipped = skipped
            library.fetchedAt = Date.now.formatted(.iso8601)
            // Signed out while reading: the previous account's lists are dropped, not saved.
            guard session == generation else { return }
            // You edited while this read was on its way: it predates the edit, so the screen keeps
            // your edit and Trakt is read again in a moment (with the edit on it).
            if edits != editsAtStart { refreshSoon(store: store, after: 2); return }
            // The copy before this read (your own edits are in it): what's new since came from elsewhere.
            let before = self.library
            self.library = library
            // Every list was read (one Trakt wouldn't give keeps its old copy, which isn't fresh).
            if unavailable.allSatisfy({ $0 == .notes }) { readCount += 1 }
            save(library)
            ServiceIDs.shared.learn(from: library)
            // The diary on screen first; the comparison follows.
            if store.diaryFromTrakt {
                store.applyDiarySource()
                // Watches, ratings, Planned and Dropped that reached Trakt from another app (Infuse)
                // go on to your other services, as your edits do ("Send my edits").
                store.passOn(OutsideChanges.find(old: before, new: library))
            }
            // Compared with the diary (when Trakt mirrors another service's diary): worked out in
            // the background, since it reads the whole library.
            let analysis = await analysis(library, store: store)
            guard session == generation else { return }
            report = Report(seconds: Date.now.timeIntervalSince(started), requests: requests, fetched: due, unavailable: unavailable,
                            skipped: skipped, comparison: analysis.comparison)
            plan = analysis.plan
        } catch {
            if !Task.isCancelled, session == generation { self.error = FriendlyError.message(error) }
        }
    }

    /// A paged list, up to 1,000 items a page (Trakt reports the page count), at most 100 pages.
    /// Each page is read away from the main thread: the whole history is read again after every watch,
    /// and a thousand plays a page held up scrolling each time.
    private func pages<Item: Sendable>(_ client: TraktDirectClient, _ path: String, query: [String: String] = [:],
                                       decode: @escaping @Sendable (Data) throws -> (items: [Item], skipped: Int)) async throws -> ([Item], Int, Int) {
        var items: [Item] = [], skipped = 0, page = 1, count = 1, calls = 0
        repeat {
            var paged = query; paged["page"] = String(page); paged["limit"] = "1000"
            let reply = try await client.get(path, query: paged)
            let decoded = try await Task.detached(priority: .userInitiated) { try decode(reply.data) }.value
            items += decoded.items; skipped += decoded.skipped; calls += 1
            count = min(reply.pageCount, 100); page += 1
        } while page <= count
        return (items, skipped, calls)
    }
    /// A list Trakt splits into movies and shows (`…/movies`, `…/shows`), every page of each
    /// (Trakt pages watchlists, ratings and favourites for larger accounts). A page that fails
    /// fails the whole read, so a partial list never replaces the saved one.
    private func both<Item: Sendable>(_ client: TraktDirectClient, _ path: String,
                                      decode: @escaping @Sendable (Data) throws -> (items: [Item], skipped: Int)) async throws -> ([Item], Int, Int) {
        let movies = try await pages(client, path + "/movies", decode: decode)
        let shows = try await pages(client, path + "/shows", decode: decode)
        return (movies.0 + shows.0, movies.1 + shows.1, movies.2 + shows.2)
    }

    /// Written in the background. Trakt's copy gathers a run of edits into one write (the next check
    /// saves it again if a write fails). On this phone the file is the only copy: each edit is written
    /// at once, and a write that fails is said and tried again (the app's next trip to the background,
    /// or the next edit).
    private func save(_ library: TraktLibrary) {
        unsaved = false
        guard localOnly else {
            BackgroundFiles.save(library, to: file, protected: true, excludeFolderFromBackup: true)
            return
        }
        BackgroundFiles.save(library, to: file, protected: true, excludeFolderFromBackup: true, delay: .zero) { [weak self] failure in
            guard let self, self.localOnly else { return }
            self.unsaved = true
            self.error = "Your latest change couldn’t be saved on this phone (" + FriendlyError.message(failure) + "). It’s tried again."
        }
    }
    @ObservationIgnored private var unsaved = false
    /// A write on this phone that failed, tried again.
    func saveIfUnsaved() {
        guard unsaved, let library else { return }
        save(library)
    }
    // MARK: Phase 2: make Trakt match the diary

    private(set) var writing = false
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
    @ObservationIgnored private var refresh: Task<Void, Never>?
    private(set) var writeProgress: String?
    private(set) var writeResult: String?
    /// The plan from the last read, for the pages to show (worked out once per read, not on every
    /// redraw; sending always works it out afresh).
    private(set) var plan: TraktWritePlan?
    /// What "Make Trakt match" would send, from the last read (nil before a read, and when Trakt
    /// holds the diary: there's nothing to make it match).
    func matchPlan(store: DiaryStore) -> TraktWritePlan? {
        guard !store.traktHoldsDiary else { return nil }
        return library.map { TraktWritePlan.make(library: $0, workspace: store.diaryToMatch, except: MatchLedger.tokens(.trakt)) }
    }
    /// The comparison with the diary and the plan for "Make Trakt match", away from the main thread.
    private func analysis(_ library: TraktLibrary, store: DiaryStore) async -> (comparison: TraktComparison, plan: TraktWritePlan) {
        let diary = store.diaryToMatch, except = MatchLedger.tokens(.trakt)
        return await Task.detached(priority: .utility) {
            (TraktComparison.compare(library, with: diary, except: except), TraktWritePlan.make(library: library, workspace: diary, except: except))
        }.value
    }
    /// Sends the plan to Trakt one request a second, marks Trakt-only favourites in the diary,
    /// then reads Trakt again so the comparison shows the result.
    func makeTraktMatch(store: DiaryStore) async {
        guard !writing, !running, let plan = matchPlan(store: store), !plan.isEmpty else { return }
        if store.isPreview { error = "Writing to Trakt needs a real Trakt connection."; return }
        writing = true; error = nil; writeResult = nil
        defer { writing = false; writeProgress = nil }
        var sent = 0, tally = ReplyTally()
        let session = generation
        do {
            try await ensureToken(store)
            guard session == generation, let token else { return }
            let client = TraktDirectClient(token: token)
            let requests = plan.requests()
            for (index, request) in requests.enumerated() {
                writeProgress = "Sending \(index + 1) of \(requests.count): \(request.count) \(request.summary)…"
                try await pace()
                guard session == generation else { return }
                let reply = try await client.post(request.path, body: request.body)
                sent += request.count
                tally.add(reply)
            }
            guard session == generation else { return }
            // Favourites only on Trakt join the diary.
            for id in plan.diaryFavourites {
                if let title = store.workspace.activeTitles.first(where: { $0.id == id }) { await store.patch(title, values: ["favorite": true]) }
            }
            writeResult = "Sent to Trakt: " + plan.summary.joined(separator: "; ") + ". " + tally.text(service: "Trakt")
                + plan.skipReport
        } catch {
            if !Task.isCancelled, session == generation { self.error = (sent > 0 ? "Sent \(sent) before stopping. " : "") + FriendlyError.message(error) }
        }
        guard session == generation else { return }
        await check(store: store)
        // Trakt as a mirror: what was sent and still isn't there goes to the ledger (see MatchLedger).
        guard session == generation, error == nil, let stillMissing = matchPlan(store: store) else { return }
        let stuck = plan.tokens.intersection(stillMissing.tokens)
        guard !stuck.isEmpty else { return }
        MatchLedger.add(.trakt, stuck)
        writeResult = (writeResult ?? "") + " \(stuck.count) didn’t stick on Trakt, so they won’t be sent again on their own."
        let refreshed = await analysis(library ?? TraktLibrary(), store: store)
        if let report { self.report = Report(seconds: report.seconds, requests: report.requests, fetched: report.fetched, unavailable: report.unavailable, skipped: report.skipped, comparison: refreshed.comparison) }
        self.plan = refreshed.plan
    }
    /// One Force Match call to Trakt (your diary's service, from another service as the source),
    /// paced like every Trakt write.
    func forcePost(_ path: String, body: Data, store: DiaryStore) async throws -> Data {
        try await ensureToken(store)
        guard let token else { throw APIError.message("Trakt isn’t signed in. Reconnect it in Connections.") }
        try await pace()
        return try await TraktDirectClient(token: token).post(path, body: body)
    }
    /// Trakt read again in full after a Force Match (its change stamps can lag its writes).
    func rereadAfterForce(store: DiaryStore) async {
        library?.activities = nil
        await check(store: store)
    }
    /// "Try them again" for Trakt as a mirror.
    func retryLedger(store: DiaryStore) async {
        MatchLedger.clear(.trakt)
        guard let library else { return }
        let refreshed = await analysis(library, store: store)
        if let report { self.report = Report(seconds: report.seconds, requests: report.requests, fetched: report.fetched, unavailable: report.unavailable, skipped: report.skipped, comparison: refreshed.comparison) }
        plan = refreshed.plan
    }
    // MARK: Phase 4b: edits in the Trakt diary

    /// "Watching now" on Trakt: a movie, or one episode of a show. Trakt logs the play itself once
    /// its runtime ends (it shows on the next read). Returns what to tell you.
    func checkIn(_ title: MediaTitle, episode: Episode?, store: DiaryStore) async throws -> String {
        if store.isPreview || localOnly { throw APIError.message("Checking in needs a Trakt account.") }
        guard let tmdb = title.tmdbId else { throw APIError.message("“\(title.name)” has no TMDB id, so Trakt can’t find it.") }
        let client = try await self.client(store: store)
        var body: [String: Any] = ["app_version": "2.0.0"]
        if title.isSeries {
            guard let episode else { throw APIError.message("There’s no next episode to check in to.") }
            body["show"] = ["ids": ["tmdb": tmdb]]
            body["episode"] = ["season": episode.season, "number": episode.number]
        } else { body["movie"] = ["ids": ["tmdb": tmdb]] }
        try await pace()
        do { _ = try await client.send("POST", "/checkin", body: try JSONSerialization.data(withJSONObject: body)) }
        catch let error as TraktWriteError where error.status == 409 {
            throw APIError.message("You’re already checked in to something on Trakt. It ends on its own when that finishes.")
        }
        refreshSoon(store: store)
        return title.isSeries ? "Checked in to \(title.name) S\(episode?.season ?? 0) E\(episode?.number ?? 0) on Trakt. It’s logged when the episode ends." : "Checked in to \(title.name) on Trakt. It’s logged when the movie ends."
    }
    /// A title's note on Trakt: a new note, the changed text, or (empty) removed. Trakt keeps 500
    /// characters; the phone's copy is updated at once.
    func setNote(_ text: String, for title: TraktTitleRef, store: DiaryStore) async throws {
        if store.isPreview { throw APIError.message("Writing to Trakt needs a real Trakt connection.") }
        if localOnly {
            let kept = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try update(store: store) { library in
                library.notes.removeAll { $0.title?.diaryKey == title.diaryKey }
                if !kept.isEmpty { library.notes.append(TraktNote(id: -TrackerDecode.playID("note|" + (title.diaryKey ?? title.name)), title: title, text: kept, updatedAt: Date.now.formatted(.iso8601))) }
            }
            return
        }
        let kept = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        let existing = library?.notes.first { $0.title?.diaryKey == title.diaryKey }
        guard let tmdb = title.tmdbId, tmdb > 0 else { throw APIError.message("This title needs a TMDB match before syncing notes.") }
        let session = generation
        let slot = title.kind == .movie ? "movie" : "show"
        let owner = token?.username ?? store.providerSettings.config(for: .trakt).username
        let matches: (PendingWrite) -> Bool = { write in
            guard write.owner == nil || write.owner == owner else { return false }
            if let existing, existing.id > 0, write.path == "/notes/\(existing.id)" { return true }
            return write.path == "/notes" && Self.noteID(write.body, slot: slot) == tmdb
        }
        // A temporary negative id belongs to the local copy only. Resolve the title
        // again when sending, including when the previous POST's response was lost.
        if !pending.contains(where: matches), existing == nil || (existing?.id ?? 0) > 0 {
            do {
                try await sendNote(kept, existing: existing, title: title, store: store)
                return
            } catch {
                guard session == generation, [TraktDelivery.notSent, .retryLater, .uncertain].contains(TraktDelivery.of(error)) else { throw error }
            }
        }
        let object: [String: Any] = [slot: ["ids": ["tmdb": tmdb]], "notes": kept, "privacy": "private", "spoiler": false]
        let data = try JSONSerialization.data(withJSONObject: object)
        var next = pending.filter { $0.id == inFlight || !matches($0) }
        next.append(PendingWrite(path: "/notes", body: data, owner: owner, uncertain: true))
        pending = next
        try update(store: store) { library in
            library.notes.removeAll { $0.title?.diaryKey == title.diaryKey }
            if !kept.isEmpty {
                library.notes.append(TraktNote(id: existing?.id ?? -TrackerDecode.playID("note|" + (title.diaryKey ?? title.name)), title: title, text: kept, updatedAt: Date.now.formatted(.iso8601)))
            }
        }
        retryLater(store: store)
    }
    private func sendNote(_ kept: String, existing: TraktNote?, title: TraktTitleRef, store: DiaryStore) async throws {
        let session = generation
        let client = try await self.client(store: store)
        try await pace()
        guard generation == session else { throw CancellationError() }
        var saved: TraktNote?
        if let existing {
            if kept.isEmpty { _ = try await client.send("DELETE", "/notes/\(existing.id)") }
            else {
                let reply = try await client.send("PUT", "/notes/\(existing.id)", body: try JSONSerialization.data(withJSONObject: ["notes": kept]))
                saved = TraktNote(id: existing.id, title: existing.title, text: kept, updatedAt: (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["updated_at"] as? String)
            }
        } else if !kept.isEmpty {
            let slot = title.kind == .movie ? "movie" : "show"
            let body: [String: Any] = [slot: ["ids": ["tmdb": title.tmdbId ?? 0]], "notes": kept, "privacy": "private", "spoiler": false]
            let reply = try await client.send("POST", "/notes", body: try JSONSerialization.data(withJSONObject: body))
            let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]
            if let id = (object?["id"] as? NSNumber)?.int64Value { saved = TraktNote(id: id, title: title, text: kept, updatedAt: object?["updated_at"] as? String) }
        }
        guard session == generation else { throw CancellationError() }
        try update(store: store) { library in
            library.notes.removeAll { $0.title?.diaryKey == title.diaryKey }
            if let saved { library.notes.append(saved) }
        }
    }

    /// One write to Trakt (one a second at most, waiting out 429s).
    /// An edit that may still reach Trakt is kept and sent before the next read instead of failing
    /// (no connection, Trakt busy or down, sign-in to renew, or an answer lost on the way, which is
    /// checked against Trakt before anything is sent twice). Only a real refusal throws, and so
    /// does a title Trakt couldn't find: the caller then leaves the phone's copy unchanged.
    /// An edit, the way Cinopsys makes it: kept on the phone (in order) while the screen already
    /// shows it, and sent to Trakt at once in the background (with the next sync when Instant sync
    /// is off or you're offline). An edit Trakt refuses puts the screen back as Trakt has it, and
    /// says so. `resolve`: a removal of plays Trakt has no id for here yet (just added), looked up
    /// in Trakt's history at their time when its turn comes.
    func write(_ path: String, body: [String: Any], store: DiaryStore, resolve: Bool = false) throws {
        if store.isPreview { throw APIError.message("Writing to Trakt needs a real Trakt connection.") }
        if localOnly { return }  // On this phone: the copy is the diary.
        let data = try JSONSerialization.data(withJSONObject: body)
        let merge = PendingMerge.key(path, body)
        // A newer choice for the same setting replaces one still waiting (never the one on its way).
        let owner = token?.username ?? store.providerSettings.config(for: .trakt).username
        if let merge { pending.removeAll { $0.owner == owner && $0.merge == merge && $0.id != inFlight } }
        pending.append(PendingWrite(path: path, body: data, owner: owner, resolve: resolve ? true : nil, merge: merge))
        if instantSync { flush(store: store) }
    }
    private(set) var flushing = false
    @ObservationIgnored private var sending = false
    /// The edit being sent right now (Undo leaves it alone: it may already be on Trakt).
    @ObservationIgnored private var inFlight: String?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var retries = 0
    private func resetSender() {
        flushing = false; sending = false; inFlight = nil; retries = 0
        retry?.cancel(); retry = nil
    }
    /// Sends what's waiting now, in the background; a quiet read then gives new plays their Trakt ids.
    func retryOne(_ write: PendingWrite, failure: UUID?, store: DiaryStore) async {
        guard !flushing, !sending, !running, !writing, !localOnly, !store.isPreview, store.traktSignedInOnPhone,
              let id = write.id, let identity = DiaryStore.destination(store.providerSettings.config(for: .trakt)) else { return }
        let session = generation
        flushing = true
        defer { if session == generation { flushing = false } }
        do {
            try await ensureToken(store)
            guard session == generation, !sending, let token,
                  identity == DiaryStore.destination(store.providerSettings.config(for: .trakt)),
                  write.belongs(to: token.username, previous: store.providerSettings.config(for: .trakt).username) else { return }
            if let failure {
                guard pending.isEmpty, SyncActivity.shared.failed.contains(where: { $0.id == failure && $0.destination == identity && $0.payload == .trakt(write) }) else { return }
                var restored = write
                restored.attempts = nil
                restored.lastError = nil
                pending.append(restored)
                SyncActivity.shared.remove(failure)
            }
            guard pending.first == write || (failure != nil && pending.first?.id == id) else { return }
            let sent = await sendPending(TraktDirectClient(token: token), owner: token.username, session: session, store: store, only: id)
            guard session == generation else { return }
            if sent && pending.isEmpty { refreshSoon(store: store) }
            else if !sent && instantSync { retryLater(store: store) }
        } catch { if session == generation { store.error = FriendlyError.message(error) } }
    }

    /// Deleted in Sync Centre: never sent. Not the one on its way (it may be on Trakt already).
    /// By its own name: the tries it has had since you were asked make it no other edit.
    func drop(_ write: PendingWrite) -> SyncDeletion {
        guard let index = pending.firstIndex(where: { write.id == nil ? $0 == write : $0.id == write.id }) else { return .gone }
        guard !(index == 0 && (flushing || sending)), write.id == nil || write.id != inFlight else { return .sending }
        guard pending[index].body == write.body, pending[index].path == write.path else { return .changed }
        pending.remove(at: index)
        // Your diary shows it already: read whole next time, so that goes too where Trakt holds the diary.
        if var library { library.activities = nil; self.library = library; save(library) }
        return .deleted
    }
    func flush(store: DiaryStore) {
        guard !flushing, !localOnly, !store.isPreview, !pending.isEmpty else { return }
        flushing = true
        let session = generation
        Task { [weak self] in
            guard let self else { return }
            var sent = false
            do {
                try await self.ensureToken(store)
                if session == self.generation, let token = self.token {
                    sent = await self.sendPending(TraktDirectClient(token: token), owner: token.username, session: session, store: store)
                }
            } catch {}
            guard session == self.generation else { return }
            self.flushing = false
            if sent { self.refreshSoon(store: store) } else { self.retryLater(store: store) }
        }
    }
    /// Couldn't send yet (offline, Trakt busy): tries again in 30 seconds, ten times at most; after
    /// that the next sync sends it (opening the app, every ten minutes, Sync now).
    private func retryLater(store: DiaryStore) {
        guard retry == nil, !pending.isEmpty, retries < 10 else { return }
        retries += 1
        let session = generation
        retry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, session == self.generation else { return }
            self.retry = nil
            self.flush(store: store)
        }
    }

    // MARK: Trakt page options

    /// Settings → Trakt → Instant sync. On, each edit goes to Trakt as you make it; off, edits
    /// wait on this iPhone (in order) and go with the next sync: Sync now, Force sync or a refresh.
    var instantSync: Bool = UserDefaults.standard.object(forKey: "trakt.instantSync") as? Bool ?? true {
        didSet { UserDefaults.standard.set(instantSync, forKey: "trakt.instantSync") }
    }
    /// Force sync: forget what was last read, so every list is read again from Trakt.
    func forceCheck(store: DiaryStore) async {
        guard !running else { return }
        library?.activities = nil
        await check(store: store)
        if plan?.isEmpty == false { await makeTraktMatch(store: store) }
    }
    /// What Trakt allows this account (list counts, items per list, watchlist and favourites).
    func accountLimits(store: DiaryStore) async throws -> [TraktAccountLimit] {
        let reply = try await client(store: store).get("/users/settings")
        let root = try JSONSerialization.jsonObject(with: reply.data) as? [String: Any]
        let vip = ((root?["user"] as? [String: Any])?["vip"] as? Bool) == true
        guard let limits = root?["limits"] as? [String: Any] else { return [] }
        var rows: [TraktAccountLimit] = []
        for (group, value) in limits.sorted(by: { $0.key < $1.key }) {
            guard let values = value as? [String: Any] else { continue }
            for (name, amount) in values.sorted(by: { $0.key < $1.key }) {
                guard let number = amount as? Int else { continue }
                rows.append(TraktAccountLimit(group: group, name: name, value: number, vip: vip))
            }
        }
        return rows
    }

    // MARK: Edits waiting for a connection

    struct PendingWrite: Codable, Equatable {
        /// Names this edit while it waits (sending and Undo go by it).
        var id: String? = UUID().uuidString
        let path: String
        let body: Data
        /// The Trakt account it was made for; never sent under another one.
        var owner: String?
        func belongs(to username: String, previous: String?) -> Bool {
            let account = owner?.isEmpty == false ? owner : previous
            return !username.isEmpty && account?.caseInsensitiveCompare(username) == .orderedSame
        }
        /// The answer was lost: Trakt may already have it (checked before sending again).
        var uncertain: Bool?
        /// Plays to remove that Trakt has no id for here yet: found in its history at their time first.
        var resolve: Bool?
        /// Tries so far, and the last reason (Cinopsys's retry_count and last_error).
        var attempts: Int?
        var lastError: String?
        /// POST unless set (a note's change is PUT, its removal DELETE).
        var method: String?
        /// The setting it assigns, for merging (see `PendingMerge`).
        var merge: String?
    }
    /// Kept on the phone (in order) until Trakt takes them.
    private(set) var pending: [PendingWrite] = TraktDirectStore.loadPending() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(pending), forKey: "trakt.pendingWrites") }
    }
    nonisolated private static func loadPending() -> [PendingWrite] {
        let saved = (UserDefaults.standard.data(forKey: "trakt.pendingWrites")).flatMap { try? JSONDecoder().decode([PendingWrite].self, from: $0) } ?? []
        return saved.map { write in
            var write = write
            if write.id == nil { write.id = UUID().uuidString }
            // A crash can precede the defaults flush, even for an older, unmarked queue.
            if write.path == "/sync/history" { write.uncertain = true }
            return write
        }
    }
    /// Sends what's waiting, oldest first; false while Trakt can't take them yet (then nothing is
    /// read either, so the phone keeps showing your edits). A watch whose answer was lost is first
    /// looked up in Trakt's history at its time, and only the plays missing there are sent, so a
    /// play is never doubled. Edits for a different account wait for the original sign-in.
    private func sendPending(_ client: TraktDirectClient, owner: String, session: UUID, store: DiaryStore?, only: String? = nil) async -> Bool {
        // One sender at a time (an edit's send and a sync's), so nothing goes twice.
        guard !sending else { return false }
        sending = true
        defer { if session == generation { sending = false; inFlight = nil } }
        while let next = pending.first, only == nil || next.id == only {
            let destination = store.flatMap { DiaryStore.destination($0.providerSettings.config(for: .trakt)) }
            @MainActor func failed(_ reason: String, uncertain: Bool = false) -> Bool {
                guard let store else { return false }
                var saved = pending.first(where: { $0.id == next.id }) ?? next
                if uncertain { saved.uncertain = true }
                return SyncActivity.shared.refused(.trakt, .trakt(saved), reason: reason, store: store, destination: destination)
            }
            /// One more try used up. True once Trakt has kept failing on it: it's set aside, so the rest go on.
            @MainActor func gaveUp(_ error: Error, uncertain: Bool) -> Bool {
                guard let index = pending.firstIndex(where: { $0.id == next.id }) else { return false }
                let tries = (pending[index].attempts ?? 0) + 1
                pending[index].attempts = tries; pending[index].lastError = FriendlyError.message(error)
                guard tries >= TrackerPreviewStore.retryBudget, failed(FriendlyError.message(error), uncertain: uncertain) else { return false }
                pending.removeAll { $0.id == next.id }
                refused("Trakt kept failing on a change, so it was set aside: " + FriendlyError.message(error), store: store)
                return true
            }
            guard session == generation, !Task.isCancelled else { return false }
            if let other = next.owner, !other.isEmpty, other.caseInsensitiveCompare(owner) != .orderedSame {
                self.error = "Pending edits belong to another Trakt account. Reconnect that account to sync them."
                return false
            }
            if SyncActivity.shared.archived(.trakt, id: next.id, destination: destination) {
                pending.removeAll { $0.id == next.id }
                continue
            }
            inFlight = next.id
            var body: Data? = next.body
            var path = next.path, method = next.method
            do {
                // Looking plays up first: a failed look-up keeps the edit for the next try.
                if next.resolve == true {
                    body = try await resolvedRemoval(next.body, client: client)
                    // Not in Trakt's history yet (it was only just added): asked again shortly,
                    // three times, before deciding there's nothing to remove.
                    if body == nil, (next.attempts ?? 0) < 3, let index = pending.firstIndex(where: { $0.id == next.id }) {
                        pending[index].attempts = (next.attempts ?? 0) + 1
                        return false
                    }
                }
                else if next.uncertain == true, next.path == "/sync/history" { body = try await missingPlays(next.body, client: client) }
                else if next.path == "/notes", next.method == nil {
                    let notes = try await pages(client, "/users/me/notes", decode: TraktDecode.notes).0
                    let resolved = try Self.noteDelivery(next.body, notes: notes)
                    path = resolved.path
                    method = resolved.method
                    body = resolved.body
                }
            } catch {
                // Nothing was sent, so the edit waits. But its tries count, as when sending: one Trakt never
                // answered about held up every edit behind it for good, and said nothing.
                guard session == generation, !Task.isCancelled else { return false }
                if TraktDelivery.keepsWaiting(error) {
                    if TraktDelivery.needsSignIn(error) { askToReconnect(store) }
                    return false
                }
                if gaveUp(error, uncertain: next.uncertain == true) { continue }
                return false
            }
            do {
                guard session == generation else { return false }
                var missing = false
                if let body {
                    try await pace()
                    let reply: Data
                    guard session == generation else { return false }
                    if path == "/sync/history" {
                        guard pending.first?.id == next.id else { return false }
                        // Mark before the first byte goes out, including cancellation during POST.
                        pending[0].uncertain = true
                    }
                    if let method { reply = try await client.send(method, path, body: method == "DELETE" ? nil : body) }
                    else { reply = try await client.post(path, body: body) }
                    guard session == generation else { return false }
                    if Self.notFoundCount(reply) > 0, !ProviderDeliveryPlanner.nothingToRemove(path: path, reply: reply) {
                        missing = true
                        let message = "Trakt could not find a title. Check the match before retrying."
                        guard failed(message, uncertain: true) else { return false }
                        refused(message, store: store)
                    }
                }
                if !missing, let store {
                    let payload = SyncPayload.trakt(next)
                    SyncActivity.shared.completed("Trakt", payload.title(store), payload.action)
                }
                pending.removeAll { $0.id == next.id }
            } catch {
                guard session == generation, !Task.isCancelled else { return false }
                let kind = TraktDelivery.of(error)
                // A finite budget: one Trakt keeps failing on is set aside so the rest go on.
                if kind == .retryLater || kind == .uncertain, !TraktDelivery.paused(error), gaveUp(error, uncertain: kind == .uncertain) { continue }
                switch kind {
                case .notSent, .retryLater:
                    return false
                case .uncertain:
                    if let index = pending.firstIndex(where: { $0.id == next.id }) { pending[index].uncertain = true }
                    return false
                case .authBlocked:
                    askToReconnect(store)
                    return false
                case .rejected:
                    guard failed(FriendlyError.message(error), uncertain: kind == .uncertain) else { return false }
                    pending.removeAll { $0.id == next.id }
                    refused("Trakt refused a change: " + FriendlyError.message(error), store: store)
                }
            }
            inFlight = nil
        }
        retries = 0
        return true
    }
    static func noteID(_ body: Data, slot: String) -> Int? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let media = (root[slot] as? [String: Any])?["ids"] as? [String: Any] else { return nil }
        return (media["tmdb"] as? NSNumber)?.intValue
    }

    static func noteDelivery(_ body: Data, notes: [TraktNote]) throws -> (path: String, method: String?, body: Data?) {
        guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let text = root["notes"] as? String else { throw APIError.message("Unreadable queued note.") }
        let movie = root["movie"] != nil
        guard let tmdb = noteID(body, slot: movie ? "movie" : "show"), tmdb > 0 else { throw APIError.message("Missing title for a queued note.") }
        guard let remote = notes.first(where: { $0.id > 0 && $0.title?.tmdbId == tmdb && ($0.title?.kind == .movie) == movie }) else {
            return ("/notes", nil, text.isEmpty ? nil : body)
        }
        let path = "/notes/\(remote.id)"
        if text.isEmpty { return (path, "DELETE", Data()) }
        if remote.text == text { return (path, nil, nil) }
        return (path, "PUT", try JSONSerialization.data(withJSONObject: ["notes": text]))
    }

    private func askToReconnect(_ store: DiaryStore?) {
        error = "Trakt needs you to reconnect. Your changes are kept and sent once it’s reconnected."
        store?.error = error
    }
    /// A change Trakt refused or couldn't place: you're told, and the screen goes back to what
    /// Trakt has (each list an edit touched is read again).
    private func refused(_ message: String, store: DiaryStore?) {
        error = message
        store?.error = message
        if let store { refreshSoon(store: store, after: 1) }
    }
    /// A removal of plays Trakt has no id for here yet (just added): each is found in Trakt's
    /// history at its time (the same title, season and episode, the nearest within a minute),
    /// as Cinopsys does, and removed by its id. nil when none is there (nothing to remove).
    private func resolvedRemoval(_ body: Data, client: TraktDirectClient) async throws -> Data? {
        let wanted = Self.requestedPlays(body)
        let times = wanted.compactMap(\.when)
        guard let first = times.min(), let last = times.max() else { return nil }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let window = ["start_at": format.format(first.addingTimeInterval(-60)), "end_at": format.format(last.addingTimeInterval(60)), "limit": "1000"]
        let found = try TraktDecode.history(from: try await client.get("/sync/history", query: window).data).items
        let ids = Self.historyIDs(for: wanted, in: found)
        guard !ids.isEmpty else { return nil }
        return try JSONSerialization.data(withJSONObject: ["ids": ids])
    }
    /// Each wanted play's Trakt history id: the same title, season and episode, the nearest within a minute.
    nonisolated static func historyIDs(for wanted: [(tmdb: Int?, movie: Bool, season: Int?, episode: Int?, when: Date?)], in found: [TraktPlay]) -> [Int64] {
        var ids: [Int64] = []
        for play in wanted {
            guard let when = play.when else { continue }
            var best: (id: Int64, gap: TimeInterval)?
            for candidate in found where candidate.historyId > 0 && !ids.contains(candidate.historyId)
                && candidate.title.tmdbId == play.tmdb && (candidate.title.kind == .movie) == play.movie
                && candidate.season == play.season && candidate.episode == play.episode {
                guard let at = candidate.watchedAt.flatMap(DiaryDate.parse) else { continue }
                let gap = abs(at.timeIntervalSince(when))
                if gap <= 60, gap < (best?.gap ?? .infinity) { best = (candidate.historyId, gap) }
            }
            if let best { ids.append(best.id) }
        }
        return ids
    }
    /// The plays a Trakt-shaped body names: the movie, or the show's episode, with its time.
    nonisolated static func requestedPlays(_ body: Data) -> [(tmdb: Int?, movie: Bool, season: Int?, episode: Int?, when: Date?)] {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return [] }
        func tmdb(_ item: [String: Any]) -> Int? { ((item["ids"] as? [String: Any])?["tmdb"] as? NSNumber)?.intValue }
        var plays: [(tmdb: Int?, movie: Bool, season: Int?, episode: Int?, when: Date?)] = []
        for movie in (root["movies"] as? [[String: Any]]) ?? [] {
            plays.append((tmdb(movie), true, nil, nil, DiaryDate.parse(movie["watched_at"] as? String)))
        }
        for show in (root["shows"] as? [[String: Any]]) ?? [] {
            for season in (show["seasons"] as? [[String: Any]]) ?? [] {
                for episode in (season["episodes"] as? [[String: Any]]) ?? [] {
                    plays.append((tmdb(show), false, (season["number"] as? NSNumber)?.intValue, (episode["number"] as? NSNumber)?.intValue,
                                  DiaryDate.parse(episode["watched_at"] as? String)))
                }
            }
        }
        return plays
    }
    /// Puts a backup back into Trakt while Trakt holds the diary: only what Trakt lacks (plays
    /// not there at their time, ratings Trakt has none for, Planned for titles never watched,
    /// favourites, dropped shows). Nothing on Trakt is changed or removed, so running it twice
    /// adds nothing twice; the answer counts what Trakt accepted, not what was asked.
    func restore(_ backup: Workspace, store: DiaryStore) async throws -> String {
        if localOnly {
            // On this phone: what the diary lacks from the backup goes straight into it.
            let plan = TraktWritePlan.make(library: library ?? TraktLibrary(), workspace: backup, fillOnly: true, localRestore: true)
            let noted = Set(library?.notes.compactMap { $0.title?.diaryKey } ?? [])
            let notes = backup.activeTitles.compactMap { title -> TraktNote? in
                guard !title.notes.isEmpty, let tmdb = title.tmdbId else { return nil }
                let ref = TraktTitleRef(kind: title.isSeries ? .show : .movie, traktId: nil, tmdbId: tmdb, name: title.name)
                guard let key = ref.diaryKey, !noted.contains(key) else { return nil }
                return TraktNote(id: -TrackerDecode.playID("note|" + key), title: ref, text: title.notes, updatedAt: nil)
            }
            guard !plan.isEmpty || !notes.isEmpty else { return plan.skippedPlays == 0 ? "Your diary already has everything in this backup." : "Nothing added." + plan.skipReport }
            func ref(_ title: TraktWritePlan.Ref) -> TraktTitleRef { TraktTitleRef(kind: title.movie ? .movie : .show, traktId: nil, tmdbId: title.tmdbId, name: title.name) }
            try update(store: store) { library in
                library.notes += notes
                library.plays += plan.localUndated
                for play in plan.plays {
                    library.plays.append(TraktPlay(historyId: -TrackerDecode.playID("restore|\(play.title.tmdbId)|\(play.season ?? -1)|\(play.episode ?? -1)|\(play.watchedAt)"),
                                                   title: ref(play.title), season: play.season, episode: play.episode, watchedAt: play.watchedAt))
                }
                for rating in plan.ratings { library.ratings.append(TraktRating(title: ref(rating.title), rating: rating.rating, ratedAt: nil)) }
                library.watchlist += plan.watchlistAdd.map { TraktListed(title: ref($0), listedAt: nil) }
                library.favorites += plan.favouritesAdd.map { TraktListed(title: ref($0), listedAt: nil) }
                library.dropped += plan.dropped.map { TraktListed(title: ref($0), listedAt: nil) }
            }
            let summary = plan.summary + (plan.localUndated.isEmpty ? [] : ["\(plan.localUndated.count) undated watches"]) + (notes.isEmpty ? [] : ["\(notes.count) notes"])
            return "Restored to the diary on this phone: " + summary.joined(separator: "; ") + "." + plan.skipReport
        }
        guard !writing, !running else { throw APIError.message("Trakt is busy right now. Try again in a moment.") }
        let session = generation, before = library?.fetchedAt
        await check(store: store)
        guard session == generation else { throw CancellationError() }
        // A fresh read is needed (a note left by sending queued edits isn't a failure).
        guard let library, library.fetchedAt != before || before == nil else {
            throw APIError.message("Trakt couldn’t be read, so nothing was restored. " + (error ?? "Check your connection and try again."))
        }
        let plan = TraktWritePlan.make(library: library, workspace: backup, fillOnly: true)
        guard !plan.isEmpty else { return plan.skippedPlays == 0 ? "Trakt already has everything in this backup." : "Nothing added." + plan.skipReport }
        writing = true
        defer { if session == generation { writing = false; writeProgress = nil } }
        try await ensureToken(store)
        guard session == generation, let token else { throw CancellationError() }
        let client = TraktDirectClient(token: token)
        var tally = ReplyTally(), sent = 0
        let requests = plan.requests()
        do {
            for (index, request) in requests.enumerated() {
                writeProgress = "Restoring \(index + 1) of \(requests.count): \(request.count) \(request.summary)…"
                try await pace()
                guard session == generation else { throw CancellationError() }
                tally.add(try await client.post(request.path, body: request.body))
                sent += request.count
            }
        } catch {
            writing = false
            await check(store: store)
            throw APIError.message((sent > 0 ? "Restored \(sent) before stopping; run it again to finish (nothing is added twice). " : "") + FriendlyError.message(error))
        }
        writing = false
        await check(store: store)
        return "Restored to Trakt: " + plan.summary.joined(separator: "; ") + ". " + tally.text(service: "Trakt")
            + plan.skipReport
    }
    /// For a history write whose answer was lost: Trakt's history at that time (a minute either
    /// side) is read, and only the plays not there are kept; nil when all of them already are.
    private func missingPlays(_ body: Data, client: TraktDirectClient) async throws -> Data? {
        guard var root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return body }
        var times: [Date] = []
        for movie in (root["movies"] as? [[String: Any]]) ?? [] { if let when = DiaryDate.parse(movie["watched_at"] as? String) { times.append(when) } }
        for show in (root["shows"] as? [[String: Any]]) ?? [] {
            for season in (show["seasons"] as? [[String: Any]]) ?? [] {
                for episode in (season["episodes"] as? [[String: Any]]) ?? [] { if let when = DiaryDate.parse(episode["watched_at"] as? String) { times.append(when) } }
            }
        }
        guard let first = times.min(), let last = times.max() else { return body }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let window = ["start_at": format.format(first.addingTimeInterval(-60)), "end_at": format.format(last.addingTimeInterval(60)), "limit": "1000"]
        let found = try await pages(client, "/sync/history", query: window, decode: TraktDecode.history).0
        func there(_ tmdb: Int?, movie: Bool, season: Int?, episode: Int?, at when: Date?) -> Bool {
            found.contains { play in
                play.title.tmdbId == tmdb && (play.title.kind == .movie) == movie && play.season == season && play.episode == episode
                    && (when == nil || play.watchedAt.flatMap(DiaryDate.parse).map { abs($0.timeIntervalSince(when!)) <= 60 } == true)
            }
        }
        func tmdb(_ item: [String: Any]) -> Int? { ((item["ids"] as? [String: Any])?["tmdb"] as? NSNumber)?.intValue }
        let movies = ((root["movies"] as? [[String: Any]]) ?? []).filter {
            !there(tmdb($0), movie: true, season: nil, episode: nil, at: DiaryDate.parse($0["watched_at"] as? String))
        }
        var shows: [[String: Any]] = []
        for var show in (root["shows"] as? [[String: Any]]) ?? [] {
            var seasons: [[String: Any]] = []
            for var season in (show["seasons"] as? [[String: Any]]) ?? [] {
                let number = (season["number"] as? NSNumber)?.intValue
                let episodes = ((season["episodes"] as? [[String: Any]]) ?? []).filter {
                    !there(tmdb(show), movie: false, season: number, episode: ($0["number"] as? NSNumber)?.intValue, at: DiaryDate.parse($0["watched_at"] as? String))
                }
                if !episodes.isEmpty { season["episodes"] = episodes; seasons.append(season) }
            }
            if !seasons.isEmpty { show["seasons"] = seasons; shows.append(show) }
        }
        guard !movies.isEmpty || !shows.isEmpty else { return nil }
        root["movies"] = movies; root["shows"] = shows
        return try JSONSerialization.data(withJSONObject: root)
    }
    private func ensureToken(_ store: DiaryStore) async throws {
        guard token?.usable != true else { return }
        let session = generation
        let fresh = try await store.traktToken()
        guard session == generation, !Task.isCancelled else { throw CancellationError() }
        token = fresh
    }

    /// A Trakt client with your sign-in, for reads outside the library (community info).
    func client(store: DiaryStore) async throws -> TraktDirectClient {
        if store.isPreview { throw APIError.message("Trakt reads need a real Trakt connection.") }
        try await ensureToken(store)
        guard let token else { throw APIError.message("Trakt isn’t connected.") }
        return TraktDirectClient(token: token)
    }
    /// Applies an edit to the phone's Trakt copy and redraws the Trakt diary at once.
    /// Counts edits applied to the phone's copy (a read that started before one is not saved).
    @ObservationIgnored private var edits = 0
    func update(store: DiaryStore, _ change: (inout TraktLibrary) -> Void) throws {
        guard var value = library else { throw APIError.message("Wait for the diary to load before editing.") }
        edits += 1
        let before = value
        change(&value)
        // Trakt is the record: every list this edit touched is read again from Trakt on the next
        // check, even if Trakt's activity times didn't move (an edit Trakt quietly didn't apply,
        // such as a title it couldn't find, then disappears instead of showing forever).
        var touched: [TraktDomain] = []
        if value.plays != before.plays { touched.append(.history) }
        if value.ratings != before.ratings { touched.append(.ratings) }
        if value.watchlist != before.watchlist { touched.append(.watchlist) }
        if value.favorites != before.favorites { touched.append(.favorites) }
        if value.dropped != before.dropped { touched.append(.dropped) }
        if let activities = value.activities, !touched.isEmpty {
            let keys = Set(touched.flatMap(\.activityKeys))
            value.activities = TraktActivities(all: nil, stamps: activities.stamps.filter { !keys.contains($0.key) })
        }
        if localOnly { try BackgroundFiles.saveImmediately(value, to: file, protected: true); unsaved = false }
        else { save(value) }
        library = value
        store.applyDiarySource()
    }
    /// A quiet re-read ten seconds after the last edit (a run of edits makes one read), so new plays get their real Trakt ids
    /// (needed to remove exactly that play later).
    func refreshSoon(store: DiaryStore, after seconds: Double = 10) {
        if localOnly { return }
        refresh?.cancel()
        let session = generation
        refresh = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, session == self.generation else { return }
            await self.check(store: store)
        }
    }

    /// What a service's write replies said: added, already there, not found.
    struct ReplyTally {
        var added = 0, existing = 0, notFound = 0
        mutating func add(_ data: Data) {
            notFound += TraktDirectStore.notFoundCount(data)
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            func total(_ value: Any?) -> Int {
                if let number = value as? Int { return number }
                guard let counts = value as? [String: Any] else { return 0 }
                return counts.values.reduce(0) { $0 + (($1 as? Int) ?? 0) }
            }
            added += total(root["added"]) + total(root["updated"])
            existing += total(root["existing"])
        }
        func text(service: String) -> String {
            var parts: [String] = []
            if added > 0 { parts.append("\(service) added \(added)") }
            if existing > 0 { parts.append("\(existing) already there") }
            if notFound > 0 { parts.append("\(notFound) not found by TMDB id") }
            return parts.isEmpty ? "" : parts.joined(separator: ", ") + "."
        }
    }

    /// Trakt's "not_found" lists in a write reply.
    nonisolated static func notFoundCount(_ data: Data) -> Int {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return 0 }
        if let list = root["not_found"] as? [Any] { return list.count }
        guard let missing = root["not_found"] as? [String: Any] else { return 0 }
        return missing.values.reduce(0) { $0 + (($1 as? [Any])?.count ?? 0) }
    }

    /// The next read or send fetches a token again (after a new sign-in on this iPhone).
    func dropToken() { token = nil }
    /// A provider disconnect keeps unsent changes. Only full sign-out discards them.
    func forget(keepingPending: Bool = false, owner: String? = nil) {
        MatchLedger.clear(.trakt)
        YourListsStore.shared.forget()
        generation = UUID()
        refresh?.cancel(); refresh = nil
        // Work still running for the old account no longer resets these (it checks the session),
        // so they're cleared here; otherwise "busy" would stay on and stop the automatic reads.
        running = false; writing = false; writeProgress = nil
        if !localOnly { library = nil; error = nil }
        report = nil; token = nil; writeResult = nil; plan = nil
        if keepingPending {
            pending = pending.map { write in
                var saved = write
                if saved.owner?.isEmpty != false { saved.owner = owner }
                if saved.id == inFlight { saved.uncertain = true }
                return saved
            }
        } else { pending = [] }
        resetSender()
        // A secondary Trakt disconnect must leave the local diary and its writes alone.
        BackgroundFiles.cancel(traktFile)
        try? FileManager.default.removeItem(at: traktFile)
    }
}

#if DEBUG
extension TraktDirectStore {
    /// The screen tests' sample account (see TrackerSamples). Nothing is saved.
    func sample(_ library: TraktLibrary, _ report: Report) { self.library = library; self.report = report }
}
#endif
