import SwiftUI
import Observation
import Network
import CryptoKit
import TwilDiaryCore

@MainActor @Observable final class DiaryStore {

    /// Any edit still on its way anywhere: the queue for the other services, or the service
    /// diary's own (Trakt, MDBList, WeTrakr).
    var hasWaitingEdits: Bool {
        outboxUnread || !outbox.isEmpty || !TraktDirectStore.shared.pending.isEmpty || TrackerPreviewStore.shared.pending.values.contains { !$0.isEmpty }
    }
    func suspendTraktForBackground() {
        BackgroundSyncCoordinator.shared.scheduleBackgroundTasks(store: self)
    }
    struct HomeProjection: Sendable {
        let overview: HomeOverview
        let watching: [MediaTitle]
        let recent: [HistoryEntry]
    }
    struct HomeProjectionRequest: Equatable, Sendable {
        fileprivate let session: UUID
        fileprivate let workspaceRevision: UUID
        fileprivate let day: Date
        fileprivate let calendar: Calendar
    }
    private(set) var homeWorkspaceRevision = UUID()
    private(set) var homeProjection: HomeProjection?
    @ObservationIgnored private var preparedHome: (request: HomeProjectionRequest, workspace: Workspace)?
    @ObservationIgnored private var homeLoadID = UUID()

    /// Assigning a snapshot directly indexes it synchronously (tests, sign-out).
    /// Network snapshots are indexed off the main actor first; see `publishIndexed`.
    var workspace = Workspace() {
        didSet {
            homeWorkspaceRevision = UUID()
            if !publishingIndexedSnapshot { indexWorkspace() }
        }
    }
    @ObservationIgnored private var publishingIndexedSnapshot = false
    @ObservationIgnored private var titleScopes: [String: Workspace] = [:]
    /// The order the scopes were last used in, oldest first.
    @ObservationIgnored private var titleScopeOrder: [String] = []
    @ObservationIgnored private var cachedHistory: (query: HistoryQuery, zone: String, value: [HistoryEntry], counts: [String: Int]?)?
    @ObservationIgnored private var cachedActiveEventCount: Int?
    /// Library asks for its list, its status counts and its genre counts on every update; keep a few.
    @ObservationIgnored private var cachedLibrary: [(query: LibraryQuery, source: PublicRatingSource, value: [MediaTitle])] = []
    /// The diary's titles and watches outside Trash, and the watches newest first, worked out once
    /// per diary change: screens read them on every redraw, and each read used to filter the whole
    /// diary again (and Profile sorted every watch).
    @ObservationIgnored private var cachedActive: (titles: [MediaTitle], events: [WatchEvent])?
    @ObservationIgnored private var cachedNewestFirst: [WatchEvent]?
    @ObservationIgnored private var cachedGlanceActivity: (revision: UUID, value: [String: GlanceActivity])?
    @ObservationIgnored private var memo: [String: (revision: UUID, value: Any)] = [:]
    /// Something worked out from the whole diary, kept until the diary changes: Profile, Statistics
    /// and Glance rebuilt milestones, insights, streaks and watch dates on every redraw.
    func memoized<T>(_ key: String, _ make: () -> T) -> T {
        let revision = homeWorkspaceRevision
        if let saved = memo[key], saved.revision == revision, let value = saved.value as? T { return value }
        let value = make()
        // Room for Search's ~40 browse tiles and the Profile and Statistics figures together.
        if memo.count >= 128 { memo.removeAll(keepingCapacity: true) }
        memo[key] = (revision, value)
        return value
    }
    /// A title's episodes from the index (no pass over every episode in the diary).
    func titleEpisodes(_ titleID: String) -> [Episode] { episodesBySeason[titleID]?.values.flatMap { $0 } ?? [] }
    /// Each title's newest watch, for Glance's "Recently updated", worked out once per diary change:
    /// Glance parsed the dates of every watch on each redraw.
    var glanceActivity: [String: GlanceActivity] {
        let revision = homeWorkspaceRevision
        if let cachedGlanceActivity, cachedGlanceActivity.revision == revision { return cachedGlanceActivity.value }
        let value = GlanceOverview.lastActivity(events: workspace.events)
        cachedGlanceActivity = (revision, value)
        return value
    }
    var activeTitles: [MediaTitle] { active.titles }
    var favouriteShows: [MediaTitle] { activeTitles.filter { $0.favorite && $0.isSeries } }
    /// Every favourite title: shows, movies and anime.
    var favouriteTitles: [MediaTitle] { activeTitles.filter(\.favorite) }
    var activeEvents: [WatchEvent] { active.events }
    var activeEventsNewestFirst: [WatchEvent] {
        // Read the diary's revision so a screen showing these is redrawn when the diary changes.
        _ = homeWorkspaceRevision
        if let cachedNewestFirst { return cachedNewestFirst }
        let value = active.events.sorted { ($0.watchedAt ?? $0.recordedAt) > ($1.watchedAt ?? $1.recordedAt) }
        cachedNewestFirst = value
        return value
    }
    private var active: (titles: [MediaTitle], events: [WatchEvent]) {
        _ = homeWorkspaceRevision
        if let cachedActive { return cachedActive }
        let titles = workspace.activeTitles, ids = Set(titles.map(\.id))
        let value = (titles, workspace.events.filter { $0.revokedAt == nil && ids.contains($0.titleId) })
        cachedActive = value
        return value
    }
    /// Library's genre shelves per query, kept like its titles: they were worked out on every redraw.
    @ObservationIgnored private var cachedShelves: [(query: LibraryQuery, source: PublicRatingSource, value: [LibraryShelf])] = []
    @ObservationIgnored private var catalogLookup: (active: [String: Int], tmdb: [String: Int])?
    @ObservationIgnored private var cachedPersonSections: (person: Int, credits: Int, value: PersonSections)?
    private var titleIndex: [String: MediaTitle] = [:]
    private var progressIndex: [String: Double] = [:]
    private var seasonProgressIndex: [String: [Int: SeasonProgress]] = [:]
    private var presentTitleIDs = Set<String>()
    private var episodesBySeason: [String: [Int: [Episode]]] = [:]
    private var watchedEpisodesByTitle: [String: Set<String>] = [:]
    private var cardInputs: [String: WorkspaceCardInput] = [:] { didSet { cardInputsToken = UUID() } }
    @ObservationIgnored private var cardInputsToken = UUID()
    private var cardRevisions: [String: UUID] = [:]
    func cardRevision(_ id: String) -> UUID? { cardRevisions[id] }
    private func clearCards() {
        cardInputs = [:]; cardRevisions = [:]
    }
    let discoveryCache = DiscoveryCache()
    let communityCache = CommunityInformationCache()
    @ObservationIgnored let animeNavigation = AnimeNavigationLookup()
    private(set) var discoveryRevision = UUID()
    func invalidateDiscovery() { discoveryCache.reset(); discoveryRevision = UUID() }
    var cachedPeople: [Int: (at: Date, value: PersonResponse)] = [:]
    var loading = false
    var busy = false { didSet { if !busy { resumeMutationWaiters() } } }
    enum CardAction: Equatable { case mark, remove, menu }
    private(set) var cardActions: [String: CardAction] = [:]
    private var mutationWaiters: [CheckedContinuation<Void, Never>] = []
    private func resumeMutationWaiters() {
        let waiting = mutationWaiters; mutationWaiters.removeAll()
        for waiter in waiting { waiter.resume() }
    }
    private(set) var needsMutationRefresh = false
    /// Why the read after a saved change failed ("HTTP 503", "offline"), shown on the notice.
    private(set) var mutationRefreshReason: String?
    @ObservationIgnored private var mutationRefreshRetry: Task<Void, Never>?
    var writesBlocked: Bool { busy || needsMutationRefresh }
    static let diarySourceKey = "diarySource"
    static let phoneOnlyKey = "phoneOnlyDiary"
    /// Signed in with Trakt only (as Cinopsys works): no TwilDiary server session. The diary is
    /// built on the phone from Trakt and TMDB; what Trakt can't hold (tags, Queue, full notes,
    /// statuses, file folders, Trash, favourite people) is kept on the phone and in its backups.
    private(set) var phoneOnly = false
    /// The service a phone-only diary comes from (an older saved "true" means Trakt).
    static var savedPhoneOnly: MainTracker? {
        let value = UserDefaults.standard.object(forKey: phoneOnlyKey)
        if let name = value as? String { return MainTracker(main: name) }
        return (value as? Bool) == true ? .trakt : nil
    }
    /// Which diary is on screen: "trakt" (Trakt, or On this phone), "mdblist" or "wetrakr";
    /// "server" (the old name) means none: signed out, or the read-only browsing preview.
    var diarySource = UserDefaults.standard.string(forKey: DiaryStore.diarySourceKey) ?? "server" {
        didSet {
            UserDefaults.standard.set(diarySource, forKey: Self.diarySourceKey)
            applyDiarySource()
        }
    }
    var diaryFromTrakt: Bool {
        get { diarySource == "trakt" }
        set { diarySource = newValue ? "trakt" : "server" }
    }
    /// Phase 5: the diary built from MDBList or WeTrakr; edits go to it (TraktDiaryEditing).
    var diaryFromTracker: MainTracker? {
        get { MainTracker(main: diarySource).flatMap { $0 == .trakt ? nil : $0 } }
        set { diarySource = newValue?.rawValue ?? "server" }
    }
    var mutationRefreshNotice: String? {
        needsMutationRefresh ? "Saved, but refreshing failed. Refresh your diary before making another change." : nil
    }
    var needsSignIn = true
    var hasLoadedWorkspace = false
    var error: String?
    private(set) var undoNoticeID = UUID()
    var undoLabel: String? { didSet { undoNoticeID = UUID(); localMatchUndo = nil } }
    private var localMatchUndo: (() -> Void)?
    func offerMatchUndo(_ entry: JellyfinEntry, titleID: String) {
        undoAction = nil
        undoLabel = "Matched " + entry.name
        let preview = isPreview
        localMatchUndo = {
            let shelf = JellyfinShelf.shared
            guard shelf.entries.contains(where: { $0.id == entry.id && $0.path == entry.path && $0.diaryID == titleID }) else { return }
            shelf.link(entry, to: nil, save: !preview)
        }
    }
    private var undoAction: (() async throws -> Void)? { didSet { undoTitles = nil } }
    /// Titles an Undo changes, so it refreshes just those; nil means a complete diary read.
    private(set) var undoTitles: Set<String>?
    /// The notice has something to take back (a watch just logged).
    var canUndo: Bool { undoAction != nil || localMatchUndo != nil }
    var canUndoLocalMatch: Bool { localMatchUndo != nil }
    /// Watches logged while their title was Planned (title id: the watches' times). The service takes
    /// a watched title off its watchlist, so taking the watch back puts it on again (serviceUndoPlays).
    @ObservationIgnored var plannedBeforeWatch: [String: [String]] = [:]
    /// A server sign-in kept from when the diary lived on the server (moved to the phone at launch).
    private let sessionStorage: any SessionStoring
    private let outboxStore: any SyncOutboxStoring
    /// Token renewals under way, one per service.
    @ObservationIgnored private var renewals: [SyncProviderKind: Task<ExternalProviderConfig, Never>] = [:]
    private let providerSettingsStore: any ProviderSettingsStoring
    private(set) var outbox = SyncOutboxQueue()
    /// Edits are waiting on this phone but couldn't be read (iOS started the app while it was locked):
    /// new ones are kept beside them, and nothing is saved over them until they can be.
    private(set) var outboxUnread = false
    private var confirmedWorkspace = Workspace()
    @ObservationIgnored private var connectivityMonitor: NWPathMonitor?
    /// The services being sent to now, each on its own: a slow one doesn't hold up the others.
    private(set) var directFlushes: Set<SyncProviderKind> = []
    var directFlushActive: Bool { !directFlushes.isEmpty }
    /// A send was asked for while one ran: the running one goes round again.
    @ObservationIgnored private var directFlushAgain: Set<SyncProviderKind> = []
    /// Told already that a service needs signing in again, or has another account's edits waiting.
    @ObservationIgnored private var toldReconnect: Set<SyncProviderKind> = []
    @ObservationIgnored private var toldOtherAccount: Set<SyncProviderKind> = []
    @ObservationIgnored private var directFlushEnds: [SyncProviderKind: SyncGate] = [:]
    /// The Live Activity shows one service at a time and ends when the last one does.
    @ObservationIgnored private var directBatch: (provider: SyncProviderKind, completed: Int, total: Int, failed: Bool)?
    var providerSettings = ProviderConnectionSettings()
    @ObservationIgnored let directClient: DirectProviderClient
    private var sessionGeneration = UUID() {
        didSet { clearHomeProjection() }
    }
    var sessionRevision: UUID { sessionGeneration }
    private var snapshotGeneration = UUID()
    private var lastForegroundRead: Date?
    let isPreview: Bool
    var canMutate: Bool {
        guard !needsMutationRefresh else { return false }
        return !isPreview
    }
    var now: Date { isPreview ? DiaryDate.parse("2026-10-23T12:00:00Z")! : .now }
    init(
        sessionStorage: (any SessionStoring)? = nil,
        outboxStore: (any SyncOutboxStoring)? = nil,
        providerSettingsStore: (any ProviderSettingsStoring)? = nil,
        directClient: DirectProviderClient? = nil
    ) {
        // Establish every immutable dependency before reading observed settings.
        #if DEBUG
        self.isPreview = ProcessInfo.processInfo.arguments.contains("--ui-testing")
        #else
        self.isPreview = false
        #endif
        // UI fixtures run in a separate process without XCTestConfigurationFilePath.
        // Never let scores from a previous launch mask an unavailable provider.
        self.communityRatings = CommunityRatingsController(
            folder: isPreview || Self.runningTests ? nil : URL.cachesDirectory, pause: 2
        )
        self.sessionStorage = sessionStorage ?? KeychainSessionStorage()
        self.directClient = directClient ?? DirectProviderClient()
        if let outboxStore { self.outboxStore = outboxStore }
        else if sessionStorage == nil { self.outboxStore = FileSyncOutboxStore() }
        else { self.outboxStore = MemorySyncOutboxStore() }
        #if DEBUG
        // UI tests run unsigned in the simulator, where the Keychain refuses writes; keep provider
        // settings in memory there instead of showing "could not be saved securely" on every screen.
        self.providerSettingsStore = providerSettingsStore ?? (isPreview ? MemoryProviderSettingsStore() : UserDefaultsProviderSettingsStore())
        #else
        self.providerSettingsStore = providerSettingsStore ?? UserDefaultsProviderSettingsStore()
        #endif
        do { self.providerSettings = try self.providerSettingsStore.load() }
        catch { self.providerSettings = ProviderConnectionSettings(); self.error = FriendlyError.message(error) }
        if !isPreview { removeSimkl() }
        #if DEBUG
        if isPreview {
            workspace = PreviewData.workspace; needsSignIn = false; hasLoadedWorkspace = true
            if ProcessInfo.processInfo.arguments.contains("--ui-empty") { workspace = Workspace() }
            if ProcessInfo.processInfo.arguments.contains("--ui-title-metadata") { workspace = PreviewData.metadataWorkspace }
            if ProcessInfo.processInfo.arguments.contains("--ui-long-synopsis") { workspace = PreviewData.longSynopsisWorkspace }
            if ProcessInfo.processInfo.arguments.contains("--ui-upcoming") { workspace = PreviewData.upcomingWorkspace }
            if ProcessInfo.processInfo.arguments.contains("--ui-design-data") { workspace = PreviewData.designWorkspace; FavouritesStore.shared.seedForDesign(); error = nil }
            if ProcessInfo.processInfo.arguments.contains("--ui-many-titles") { workspace = PreviewData.withManyTitles(workspace) }
            if ProcessInfo.processInfo.arguments.contains("--ui-large-diary") { workspace = PreviewData.scaled(workspace) }
            if ProcessInfo.processInfo.arguments.contains("--ui-old-watches") { workspace = PreviewData.withOldWatches(workspace) }
            if ProcessInfo.processInfo.arguments.contains("--ui-on-this-day") { workspace = PreviewData.withAnniversaries(workspace, now: now) }
            if ProcessInfo.processInfo.arguments.contains("--ui-profile-repairs") { workspace = PreviewData.profileRepairWorkspace }
            if ProcessInfo.processInfo.arguments.contains("--ui-arena"), let index = workspace.titles.firstIndex(where: { $0.deletedAt == nil }) { workspace.titles[index].tags = ["Weekend"] }
            if ProcessInfo.processInfo.arguments.contains("--ui-long-episodes") { workspace = PreviewData.withLongEpisodeSummaries(workspace) }
            if ProcessInfo.processInfo.arguments.contains("--ui-signed-out") { needsSignIn = true; hasLoadedWorkspace = false }
            if ProcessInfo.processInfo.arguments.contains("--ui-trackers") { TrackerSamples.sign(self) }
        }
        #endif
        if !isPreview {
            // Opens on the diary you keep: on this phone, or the service signed in on it. A server
            // sign-in kept from before moves the same way at launch (`leaveServerDiary`).
            needsSignIn = true
            if needsSignIn, TraktDirectStore.shared.localOnly {
                phoneOnly = true; needsSignIn = false; hasLoadedWorkspace = true
                loadPhoneOutbox()
                if diarySource != "trakt" { UserDefaults.standard.set("trakt", forKey: Self.diarySourceKey); diarySource = "trakt" }
                applyDiarySource()
            } else if needsSignIn, let tracker = Self.savedPhoneOnly, tracker == .trakt ? traktSignedInOnPhone : providerSettings.config(for: tracker.provider).isAuthenticated {
                phoneOnly = true; needsSignIn = false; hasLoadedWorkspace = true
                loadPhoneOutbox()
                if diarySource != tracker.rawValue { UserDefaults.standard.set(tracker.rawValue, forKey: Self.diarySourceKey); diarySource = tracker.rawValue }
                // Connections ticks the service the diary really comes from.
                UserDefaults.standard.set(tracker.rawValue, forKey: MainTrackerView.key)
                applyDiarySource()
            }
        }
        // Not again when the diary was just built and indexed above (opening a phone-held diary indexed
        // the same workspace twice, on the main thread, under the splash).
        if indexedRevision != homeWorkspaceRevision { indexWorkspace() }
    }
    /// Opens the app on Trakt alone: after a Trakt sign-in when your server can't be reached
    /// (Cloudflare Access in front of it), or by choice. Nothing is read from the server.
    /// "On this phone": no account at all. The diary lives in a file on this iPhone and every edit
    /// is made there; connect Trakt or your server later from Connections.
    func startOnThisPhone() async {
        // No server from here on: a sign-in kept from before would be tried first at every launch.
        guard TraktDirectStore.shared.useLocal(true) else {
            error = TraktDirectStore.shared.error
            return
        }
        sessionStorage.delete()
        UserDefaults.standard.removeObject(forKey: Self.phoneOnlyKey)
        sessionGeneration = UUID(); snapshotGeneration = UUID()
        phoneOnly = true; error = nil
        confirmedWorkspace = Workspace(); hasLoadedWorkspace = true
        loadPhoneOutbox()
        if diarySource != "trakt" { diarySource = "trakt" } else { applyDiarySource() }
        needsSignIn = false
    }
    var onThisPhone: Bool { phoneOnly && TraktDirectStore.shared.localOnly }
    /// The diary itself is here. Started by iOS before its copy could be read, the app has an empty one,
    /// which says nothing about what airs next or what you planned.
    var diaryIsHere: Bool {
        if isPreview { return true }
        if diaryFromTrakt { return TraktDirectStore.shared.library != nil }
        return diaryFromTracker.map { TrackerPreviewStore.shared.libraries[$0] != nil } ?? false
    }
    /// A server sign-in kept from before, when the diary lived on the server: it becomes the
    /// session for backups and extras, and the diary moves to the phone. At launch.
    func leaveServerDiary() async {
        guard !isPreview, !phoneOnly, let credential = sessionStorage.read() else { return }
        await signInWithServer(credential)
    }
    /// Where the queue of edits for the other services is kept: this iPhone's own (as Cinopsys keeps
    /// its queue on the device), so edits made in the
    /// Trakt-only diary still reach MDBList and WeTrakr.
    var outboxScope: String? { phoneOnly ? "phone" : nil }
    /// With no server: the phone's queue, loaded when the phone-only diary starts.
    func loadPhoneOutbox() {
        guard let scope = outboxScope else { return }
        do { outbox = try outboxStore.load(scope: scope); outboxUnread = false; noteDamagedOutbox() }
        catch { outbox = SyncOutboxQueue(); outboxUnread = true }
        Task { await self.flushDirectProviders() }
    }
    /// A damaged list of waiting edits was set aside: Sync Centre says so (it was emptied without a word).
    private(set) var outboxDamaged = UserDefaults.standard.bool(forKey: "syncOutbox.damaged")
    private func noteDamagedOutbox() {
        guard (outboxStore as? FileSyncOutboxStore)?.takeSetAside() == true else { return }
        outboxDamaged = true
        UserDefaults.standard.set(true, forKey: "syncOutbox.damaged")
    }
    func clearDamagedOutbox() {
        guard outboxDamaged else { return }
        outboxDamaged = false
        UserDefaults.standard.removeObject(forKey: "syncOutbox.damaged")
    }
    /// The edits that couldn't be read, tried again: they come first, then those made meanwhile.
    func joinOutbox() {
        guard outboxUnread, let scope = outboxScope, let saved = try? outboxStore.load(scope: scope) else { return }
        noteDamagedOutbox()
        let known = Set(saved.entries.map(\.operationId))
        let joined = SyncOutboxQueue(entries: saved.entries + outbox.entries.filter { !known.contains($0.operationId) })
        outbox = joined; outboxUnread = false
        guard joined != saved else { return }
        do { try outboxStore.save(joined, scope: scope) }
        catch { self.error = "Provider delivery could not be saved: " + FriendlyError.message(error) }
    }
    /// Kept on the phone, then shown (in memory alone while the saved ones can't be read).
    private func keepOutbox(_ next: SyncOutboxQueue) throws {
        guard let scope = outboxScope else { throw APIError.signIn }
        if !outboxUnread { try outboxStore.save(next, scope: scope) }
        outbox = next
    }
    func startPhoneOnly(_ tracker: MainTracker = .trakt) async {
        if TraktDirectStore.shared.localOnly { TraktDirectStore.shared.useLocal(false) }
        if tracker == .trakt { await PendingTraktSignIn.adopt(store: self) }
        let signedIn = tracker == .trakt ? traktSignedInOnPhone : providerSettings.config(for: tracker.provider).isAuthenticated
        guard signedIn else { error = "\(tracker.name) didn’t finish signing in. Try again."; return }
        // The service is the sign-in now: a server sign-in kept from before (one Cloudflare Access
        // refuses) would be tried first at every launch and ask to sign in again.
        sessionStorage.delete()
        UserDefaults.standard.set(tracker.rawValue, forKey: Self.phoneOnlyKey)
        sessionGeneration = UUID(); snapshotGeneration = UUID()
        phoneOnly = true; error = nil
        confirmedWorkspace = Workspace(); hasLoadedWorkspace = true
        loadPhoneOutbox()
        if diarySource != tracker.rawValue { diarySource = tracker.rawValue } else { applyDiarySource() }
        UserDefaults.standard.set(tracker.rawValue, forKey: MainTrackerView.key)
        needsSignIn = false
        await readService()
    }
    /// Make main tracker: the diary comes from this service from now on, the next time the app opens
    /// too. Only the diary on screen changed before: the next launch went back to the service first
    /// signed in with (its edits with it), while Connections still ticked this one.
    func keepDiary(on tracker: MainTracker) {
        // From "On this phone": its diary stays in its own file, and the service's shows.
        if TraktDirectStore.shared.localOnly { TraktDirectStore.shared.useLocal(false) }
        if phoneOnly { UserDefaults.standard.set(tracker.rawValue, forKey: Self.phoneOnlyKey) }
        UserDefaults.standard.set(tracker.rawValue, forKey: MainTrackerView.key)
        diarySource = tracker.rawValue
    }
    /// The services with edits still waiting on this phone, which signing out drops.
    var servicesWithWaitingEdits: [String] {
        var names: [String] = []
        func add(_ name: String) { if !names.contains(name) { names.append(name) } }
        if !TraktDirectStore.shared.pending.isEmpty { add(MainTracker.trakt.name) }
        for (tracker, writes) in TrackerPreviewStore.shared.pending.sorted(by: { $0.key.rawValue < $1.key.rawValue }) where !writes.isEmpty { add(tracker.name) }
        for provider in SyncProviderKind.allCases where provider != .cloudflare && !outbox.pending(for: provider).isEmpty { add(provider.displayName) }
        for edit in SyncActivity.shared.failed { add(edit.provider.displayName) }
        if !isPreview, JellyDiary.hasPending { add("JellySpace") }
        return names
    }
    /// Phone-only: reads the service the diary comes from.
    private func readService() async {
        if let tracker = diaryFromTracker { await TrackerPreviewStore.shared.check(tracker, store: self) }
        else {
            await TraktDirectStore.shared.check(store: self)
            if TraktDirectStore.shared.localOnly { return }
        }
        applyDiarySource()
    }
    #if DEBUG
    /// Tests: the phone-only state without a real Trakt sign-in.
    func enterPhoneOnlyForTesting() { phoneOnly = true; needsSignIn = false; hasLoadedWorkspace = true }
    #endif
    func signOut() {
        if !isPreview { SyncActivity.shared.clear(); JellyDiary.clear() }
        EpisodeNotifications.signOut()
        if phoneOnly, TraktDirectStore.shared.localOnly {
            // On this phone: leaving keeps the diary (choose On this phone again to come back).
            phoneOnly = false
            TraktDirectStore.shared.useLocal(false)
        } else if phoneOnly {
            // The service was the sign-in: signing out ends it too.
            let tracker = Self.savedPhoneOnly ?? .trakt
            phoneOnly = false; UserDefaults.standard.removeObject(forKey: Self.phoneOnlyKey)
            if tracker == .trakt { _ = disconnectTrakt() }
            else {
                var cleared = providerSettings.config(for: tracker.provider)
                cleared.accessToken = nil; cleared.refreshToken = nil; cleared.tokenExpiresAt = nil; cleared.enabled = false; cleared.connection = nil
                updateProviderConfig(cleared)
                TrackerPreviewStore.shared.forget()
            }
        }
        BackgroundSyncCoordinator.shared.endLiveActivity()
        BackgroundSyncCoordinator.shared.endBackgroundExecution()
        // This diary's alerts go with it (they kept coming); signing in again sets them again.
        sessionGeneration = UUID(); snapshotGeneration = UUID()
        lastForegroundRead = nil
        invalidateDiscovery()
        communityCache.reset()
        needsMutationRefresh = false
        Task { await PublicArtworkCache.shared.removeAll() }
        URLCache.shared.removeAllCachedResponses()
        TraktDirectStore.shared.forget(); TrackerPreviewStore.shared.forget(); PhoneServerSync.shared.forget()
        sessionStorage.delete(); workspace = Workspace(); communityRatings.reset(); cachedPeople = [:]; clearCards(); cardActions = [:]; resumeMutationWaiters(); hasLoadedWorkspace = false; error = nil
        loading = false; busy = false
        confirmedWorkspace = Workspace()
        outbox = SyncOutboxQueue(); outboxUnread = false; try? outboxStore.removeAll()
        undoAction = nil; undoLabel = nil
        needsSignIn = true
    }
    func refresh() async {
        guard !loading, !needsSignIn else { return }
        if phoneOnly {
            loading = true; defer { loading = false }
            await readService()
            return
        }
        if isPreview { return }
        let session = sessionGeneration
        loading = true; defer { if session == sessionGeneration { loading = false } }
        guard session == sessionGeneration, !needsSignIn, !Task.isCancelled else { return }
        do { try await reload(); if session == sessionGeneration { error = nil } }
        catch is CancellationError { }
        catch { if session == sessionGeneration { fail(error) } }
    }
    /// Coming back to the app: the diary's service is read again (rapid scene changes coalesce).
    func refreshOnForeground(at date: Date = .now) async {
        guard !needsSignIn else { return }
        if phoneOnly { await refresh(); return }
        guard lastForegroundRead.map({ date.timeIntervalSince($0) >= 10 }) ?? true else { return }
        lastForegroundRead = date
        await refresh()
    }
    func reload() async throws { applyDiarySource() }
    /// The diary on screen, built from the service (Trakt, MDBList or WeTrakr, or On this phone)
    /// with the phone's extras. Reads the service first when there's no read yet.
    func applyDiarySource() {
        guard hasLoadedWorkspace else { return }
        if diaryFromTrakt {
            if let library = TraktDirectStore.shared.library {
                let server = confirmedWorkspace, titles = PhoneCatalog.shared.titles, episodes = PhoneCatalog.shared.episodes
                let extras = phoneOnly ? (PhoneExtras.shared.entries, PhoneExtras.shared.locations) : nil
                let trashed = phoneOnly ? hiddenPhoneTitleKeys : []
                buildDiary {
                    // No server: the phone's extras (tags, Queue, full notes, statuses, files) take its place.
                    let record = extras.map { PhoneExtras.workspace($0.0, locations: $0.1, library: library, catalog: titles, trashed: trashed) } ?? server
                    return Self.hidingTrashed(TraktDiary.addingCatalogEpisodes(TraktDiary.build(library: library, server: record, catalog: titles), catalog: episodes), trashed)
                }
            } else if !TraktDirectStore.shared.running {
                Task { await TraktDirectStore.shared.check(store: self) }
            }
        } else if let tracker = diaryFromTracker {
            if let library = TrackerPreviewStore.shared.libraries[tracker] {
                let server = confirmedWorkspace, titles = PhoneCatalog.shared.titles, episodes = PhoneCatalog.shared.episodes
                let extras = phoneOnly ? (PhoneExtras.shared.entries, PhoneExtras.shared.locations) : nil
                let trashed = phoneOnly ? hiddenPhoneTitleKeys : []
                buildDiary {
                    let record = extras.map { PhoneExtras.workspace($0.0, locations: $0.1, library: library, catalog: titles, trashed: trashed) } ?? server
                    // Every episode of a show, as Trakt's diary has them: with the watched ones alone there
                    // was no next episode, and a season said it couldn't be loaded.
                    return Self.hidingTrashed(TraktDiary.addingCatalogEpisodes(TraktDiary.build(library: library, server: record, tracker: tracker, catalog: titles), catalog: episodes), trashed)
                }
            } else {
                workspace = outbox.project(onto: confirmedWorkspace)
                if TrackerPreviewStore.shared.running == nil { Task { await TrackerPreviewStore.shared.check(tracker, store: self) } }
            }
        } else {
            workspace = outbox.project(onto: confirmedWorkspace)
        }
    }
    private var hiddenPhoneTitleKeys: Set<String> {
        var keys = Set(PhoneTrash.shared.titles.map(PhoneExtras.key))
        for (key, entry) in PhoneExtras.shared.entries where entry.purged == true { keys.insert(key) }
        return keys
    }
    /// Builds the diary from the service's copy away from the main thread (it reads every play),
    /// then shows it. A run of edits builds once: an older build still running is dropped. Previews
    /// and tests build at once, as before.
    private func buildDiary(_ make: @escaping @Sendable () -> Workspace) {
        diaryBuildTicket += 1
        let ticket = diaryBuildTicket
        diaryBuild?.cancel()
        // The first build after opening happens at once, under the splash, so Home opens complete.
        if isPreview || Self.runningTests || !builtFromService {
            builtFromService = true
            workspace = make(); fillServiceOnlyTitles(); return
        }
        // Later builds (every pull to refresh reads the service again) are built, compared and
        // indexed off the main thread: an unchanged diary is not published again, and a changed
        // one no longer re-indexes on the main thread while the page bounces back, which made
        // Home stutter for a moment on each pull.
        let current = workspace, revision = homeWorkspaceRevision
        diaryBuild = Task { [weak self] in
            // Off the main thread and cancelled with this task: a detached worker went on building the
            // old diary and encoding it and the current one as JSON after a newer edit had replaced it.
            guard let result = await Self.buildAndCompare(make, against: current) else { return }
            let (built, same) = result
            guard let self, !Task.isCancelled, ticket == self.diaryBuildTicket else { return }
            if !(same && revision == self.homeWorkspaceRevision) {
                let indexed = await self.buildIndex(built)
                guard !Task.isCancelled, ticket == self.diaryBuildTicket else { return }
                self.publishIndexed(built, indexed)
            }
            self.fillServiceOnlyTitles()
        }
    }
    /// Builds the diary and tells whether it's the same as `current`, stopping (nil) as soon as the
    /// build is cancelled: between building and the comparison, and between encoding the two.
    nonisolated private static func buildAndCompare(_ make: @escaping @Sendable () -> Workspace, against current: Workspace) async -> (Workspace, Bool)? {
        let built = make()
        guard !Task.isCancelled else { return nil }
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        guard let new = try? encoder.encode(built) else { return (built, false) }
        guard !Task.isCancelled else { return nil }
        return (built, (try? encoder.encode(current)) == new)
    }
    @ObservationIgnored private var diaryBuild: Task<Void, Never>?
    @ObservationIgnored private var diaryBuildTicket = 0
    @ObservationIgnored private var builtFromService = false
    private static let runningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    /// Titles the diary knows only from the service get their details on the phone (TMDB, with your key).
    private func fillServiceOnlyTitles() {
        // The set of every title's key only while the once-a-launch tidy is still to run (it was built
        // on every rebuild, then thrown away).
        if PhoneCatalog.shared.needsPrune {
            PhoneCatalog.shared.prune(keeping: Set(workspace.titles.compactMap { title in title.tmdbId.map { (title.isSeries ? "tv:" : "movie:") + String($0) } }))
        }
        let missing = workspace.titles.filter { isServiceOnly($0) && $0.poster == nil }.map(\.id)
        // Episode lists for the shows in the diary, from TMDB on the phone.
        if phoneHoldsDiary {
            let shows = workspace.titles.filter { $0.isSeries && $0.deletedAt == nil }.compactMap { $0.tmdbId.map { "tv:" + String($0) } }
            Task { await PhoneCatalog.shared.fillEpisodes(shows, store: self) }
        }
        guard !missing.isEmpty, TMDBDirect.token(self) != nil else { return }
        Task { await PhoneCatalog.shared.fill(missing, store: self) }
    }
    /// The diary is kept here or read from its service (with a TMDB key): episode lists come from TMDB
    /// on the phone. (On this phone was left out, so its shows heard of no new episodes.)
    var phoneHoldsDiary: Bool { (diaryFromTracker != nil || onThisPhone || diaryFromTrakt && traktSignedInOnPhone) && TMDBDirect.token(self) != nil }
    private func indexWorkspace() { apply(WorkspaceIndex(workspace), changed: nil); indexedRevision = homeWorkspaceRevision }
    /// The diary revision the index was last built for (see the end of init).
    @ObservationIgnored private var indexedRevision: UUID?
    /// Derived lookups for a snapshot are computed on a background executor. Card
    /// revision diffs are computed there too, against the inputs current at start;
    /// if those inputs changed meanwhile, `apply` recomputes the diff on the main actor.
    private func buildIndex(_ snapshot: Workspace) async -> (index: WorkspaceIndex, changed: Set<String>?) {
        let previous = cardInputs, token = cardInputsToken
        let work = Task.detached(priority: .userInitiated) { () -> (WorkspaceIndex, Set<String>) in
            let index = WorkspaceIndex(snapshot)
            return (index, index.changedTitles(since: previous))
        }
        let (index, changed) = await work.value
        return (index, token == cardInputsToken ? changed : nil)
    }
    private func publishIndexed(_ snapshot: Workspace, _ built: (index: WorkspaceIndex, changed: Set<String>?)) {
        publishingIndexedSnapshot = true
        workspace = snapshot
        publishingIndexedSnapshot = false
        apply(built.index, changed: built.changed)
    }
    private func apply(_ index: WorkspaceIndex, changed precomputed: Set<String>?) {
        titleScopes = [:]; titleScopeOrder = []; cachedHistory = nil; cachedActiveEventCount = nil; cachedLibrary = []; cachedShelves = []; cachedActive = nil; cachedNewestFirst = nil; catalogLookup = nil; cachedPersonSections = nil
        titleIndex = index.titles
        progressIndex = index.progress
        seasonProgressIndex = index.seasonProgress
        episodesBySeason = index.episodesBySeason
        watchedEpisodesByTitle = index.watchedEpisodes
        let inputs = index.cardInputs
        let changed = precomputed ?? index.changedTitles(since: cardInputs)
        for id in changed { cardRevisions[id] = inputs[id] == nil ? nil : UUID() }
        cardInputs = inputs
        presentTitleIDs = index.presentTitleIDs
    }
    /// Every row belonging to one title, as a small Workspace. The TwilDiaryCore
    /// selection helpers filter by title ID, so they return identical answers on
    /// this scope without scanning the whole diary on every SwiftUI body pass.
    func titleScope(_ id: String) -> Workspace {
        // Reading the observed workspace keeps the caller subscribed to changes.
        let snapshot = workspace
        if let saved = titleScopes[id] {
            if titleScopeOrder.last != id { titleScopeOrder.removeAll { $0 == id }; titleScopeOrder.append(id) }
            return saved
        }
        let scope = Workspace(titles: titleIndex[id].map { [$0] } ?? [],
                              episodes: snapshot.episodes.filter { $0.titleId == id },
                              events: snapshot.events.filter { $0.titleId == id },
                              locations: snapshot.locations.filter { $0.titleId == id })
        // The least recently used goes (the 25th title cleared all 24, so going back rescanned them).
        if titleScopes.count >= 24, let oldest = titleScopeOrder.first { titleScopes[oldest] = nil; titleScopeOrder.removeFirst() }
        titleScopes[id] = scope
        titleScopeOrder.append(id)
        return scope
    }
    func title(_ id: String) -> MediaTitle? { titleIndex[id] }
    /// The diary without what's in the phone's Trash, whatever the service still lists for it: a
    /// trashed title came back after a restart once the service was read again (a watchlist entry
    /// Trash hadn't cleared, or an edit not sent yet, 2026-11-16). Restoring or adding it again
    /// takes it out of Trash, and it shows again.
    nonisolated static func hidingTrashed(_ diary: Workspace, _ trashed: Set<String>) -> Workspace {
        var diary = diary
        let owners = Set(diary.titles.map(\.id))
        var seen = Set<String>()
        diary.locations.removeAll { !owners.contains($0.titleId) || !seen.insert($0.id).inserted }
        guard !trashed.isEmpty else { return diary }
        let hidden = Set(diary.titles.filter { trashed.contains(PhoneExtras.key($0)) }.map(\.id))
        guard !hidden.isEmpty else { return diary }
        var kept = diary
        kept.titles.removeAll { hidden.contains($0.id) }
        kept.events.removeAll { hidden.contains($0.titleId) }
        kept.episodes.removeAll { hidden.contains($0.titleId) }
        kept.locations.removeAll { hidden.contains($0.titleId) }
        return kept
    }
    /// Titles being moved to the phone's Trash right now (their last edit is going to the services).
    @ObservationIgnored var trashing: Set<String> = []
    /// Changes from other apps (Infuse → Trakt) passed on to your other services this session.
    var outsidePassedOn = 0
    /// Waits (three seconds at most) for a title just added to reach the diary. Adding rebuilds the
    /// diary in the background: the saved title's page opened before then read "Title unavailable"
    /// for a moment (Add to Planned, 2026-11-16), and Favourite or Queue on it did nothing.
    func waitForTitle(_ id: String) async {
        for _ in 0..<30 {
            if title(id) != nil || Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
    func episodesForSeason(_ titleID: String, season: Int) -> [Episode] { episodesBySeason[titleID]?[season] ?? [] }
    func watchedEpisodeIDs(_ titleID: String) -> Set<String> { watchedEpisodesByTitle[titleID] ?? [] }
    /// History rows for one filter state, reused until the diary or the filters change.
    /// The History body previously re-ran the full query (parse, de-duplicate, sort)
    /// on every update, including every scroll-triggered state change.
    func historyEntries(_ query: HistoryQuery, timeZone: TimeZone = .current) -> [HistoryEntry] {
        let snapshot = workspace
        if let saved = cachedHistory, saved.query == query, saved.zone == timeZone.identifier { return saved.value }
        let value = query.entries(in: snapshot, timeZone: timeZone)
        cachedHistory = (query, timeZone.identifier, value, nil)
        return value
    }
    /// Keep totals independent of pagination, even if undated entries are interleaved.
    func historyDayCounts(_ query: HistoryQuery, timeZone: TimeZone = .current) -> [String: Int] {
        let entries = historyEntries(query, timeZone: timeZone)
        if let counts = cachedHistory?.counts { return counts }
        var counts: [String: Int] = [:]
        for entry in entries {
            let date = DiaryDate.watched(entry.event.watchedAt)
            let key = date.map { DiaryDate.day($0, timeZone: timeZone) } ?? "unknown"
            counts[key, default: 0] += 1
        }
        cachedHistory?.counts = counts
        return counts
    }

    /// Filtered and sorted Library titles, reused across body passes until the diary or
    /// the filters change. A Trakt-score sort depends on ratings that arrive separately,
    /// so that one combination is always recomputed.
    func libraryTitles(_ base: LibraryQuery, source: PublicRatingSource) -> [MediaTitle] {
        var query = base
        query.ignoreArticles = UserDefaults.standard.bool(forKey: "ignoreTitleArticles")
        let snapshot = workspace
        let cacheable = query.sort != .score || source == .tmdb
        if cacheable, let saved = cachedLibrary.first(where: { $0.query == query && $0.source == source }) { return saved.value }
        let value = query.titles(in: snapshot) { self.publicScore($0, source: source) }
        if cacheable { cachedLibrary = [(query, source, value)] + cachedLibrary.prefix(3) }
        return value
    }
    /// The query's titles grouped by genre (`LibraryShelf.make`), kept until the diary changes.
    func libraryShelves(_ base: LibraryQuery, source: PublicRatingSource) -> [LibraryShelf] {
        var query = base
        query.ignoreArticles = UserDefaults.standard.bool(forKey: "ignoreTitleArticles")
        let cacheable = query.sort != .score || source == .tmdb
        _ = homeWorkspaceRevision
        if cacheable, let saved = cachedShelves.first(where: { $0.query == query && $0.source == source }) { return saved.value }
        let value = LibraryShelf.make(libraryTitles(base, source: source))
        if cacheable { cachedShelves = [(query, source, value)] + cachedShelves.prefix(3) }
        return value
    }
    /// Same answer as `CatalogTools.libraryIdentity` (the first active title, in snapshot
    /// order, matching the server-linked id or the TMDB identity), from two dictionaries
    /// built once per snapshot instead of filtering the library for every catalog cell.
    func libraryIdentity(_ item: CatalogItem) -> String? {
        let snapshot = workspace
        let lookup: (active: [String: Int], tmdb: [String: Int])
        if let saved = catalogLookup { lookup = saved }
        else {
            var active: [String: Int] = [:], tmdb: [String: Int] = [:]
            for (order, title) in snapshot.titles.enumerated() where title.deletedAt == nil {
                if active[title.id] == nil { active[title.id] = order }
                if let id = title.tmdbId {
                    let key = (title.isSeries ? "tv:" : "movie:") + String(id)
                    if tmdb[key] == nil { tmdb[key] = order }
                }
            }
            lookup = (active, tmdb); catalogLookup = lookup
        }
        let linked = item.inLibraryId.flatMap { lookup.active[$0] }
        let matched = lookup.tmdb[(item.mediaType == .tv ? "tv:" : "movie:") + String(item.id)]
        guard let order = [linked, matched].compactMap({ $0 }).min() else { return nil }
        return snapshot.titles[order].id
    }
    /// Person shelves are read by three parts of the person screen; build them once.
    func personSections(_ person: PersonDetails) -> PersonSections {
        let snapshot = workspace
        if let saved = cachedPersonSections, saved.person == person.id, saved.credits == person.credits.count { return saved.value }
        let value = PersonSections(person: person, workspace: snapshot)
        cachedPersonSections = (person.id, person.credits.count, value)
        return value
    }
    var activeEventCount: Int {
        let snapshot = workspace
        if let saved = cachedActiveEventCount { return saved }
        let value = snapshot.activeEvents.count
        cachedActiveEventCount = value
        return value
    }
    func homeProjectionRequest(at date: Date, calendar: Calendar = DiaryDate.calendar()) -> HomeProjectionRequest {
        HomeProjectionRequest(session: sessionGeneration, workspaceRevision: homeWorkspaceRevision,
                              day: calendar.startOfDay(for: date), calendar: calendar)
    }
    func prepareHomeProjection(_ request: HomeProjectionRequest) async {
        guard !Task.isCancelled, request.session == sessionGeneration, request.workspaceRevision == homeWorkspaceRevision else { return }
        let loadID = UUID()
        homeLoadID = loadID
        let previous = preparedHome
        guard previous?.request != request else { return }
        let snapshot = Workspace(titles: workspace.titles, episodes: workspace.episodes, events: workspace.events)
        let work = Task.detached(priority: .userInitiated) { () -> HomeProjection? in
            // Comparing the rows can also be expensive. A no-op refresh keeps the
            // already published projection, avoiding a redraw while scrolling.
            if let previous, previous.request.day == request.day, previous.request.calendar == request.calendar,
               previous.workspace.titles == snapshot.titles, previous.workspace.episodes == snapshot.episodes,
               previous.workspace.events == snapshot.events { return nil }
            guard !Task.isCancelled else { return nil }
            let overview = HomeOverview(workspace: snapshot, now: request.day, calendar: request.calendar)
            guard !Task.isCancelled else { return nil }
            return HomeProjection(overview: overview, watching: snapshot.activeTitles.filter { $0.status == "watching" },
                                  recent: HistoryQuery().entries(in: snapshot, timeZone: request.calendar.timeZone, limit: 40))
        }
        let result = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled, loadID == homeLoadID, request.session == sessionGeneration,
              request.workspaceRevision == homeWorkspaceRevision else { return }
        preparedHome = (request, snapshot)
        if let result { homeProjection = result }
        warmStatistics(snapshot, revision: request.workspaceRevision)
    }
    @ObservationIgnored private var warming: Task<Void, Never>?
    /// Statistics and Profile work their numbers out from every watch in the diary. Done here off the
    /// main thread, just after Home, so opening either finds them ready.
    private func warmStatistics(_ snapshot: Workspace, revision: UUID) {
        warming?.cancel()
        let now = now, day = DiaryDate.day(now), zone = TimeZone.current
        guard memo["stats.insights|" + day]?.revision != revision else { return }
        warming = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .utility) { () -> [String: any Sendable]? in
                let insights = StatsInsights(workspace: snapshot, now: now)
                guard !Task.isCancelled else { return nil }
                let milestones = ProfileMilestone.make(snapshot, now: now)
                let week = StatsOverview(workspace: snapshot, period: .week, now: now)
                guard !Task.isCancelled else { return nil }
                let today = StatsOverview(workspace: snapshot, period: .today, now: now, timeZone: zone)
                guard !Task.isCancelled else { return nil }
                return ["stats.insights|" + day: insights, "profile.milestones|" + day: milestones, "profile.week|" + day: week,
                        Self.statsKey("projection", .today, year: nil, at: now, timeZone: zone): today,
                        Self.statsKey("highlights", .today, year: nil, at: now, timeZone: DiaryDate.calendar().timeZone):
                            StatsHighlights(workspace: snapshot, trend: today.trend, timeZone: DiaryDate.calendar().timeZone)]
            }
            let made = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard let self, !Task.isCancelled, let made, homeWorkspaceRevision == revision else { return }
            for (key, value) in made where memo[key]?.revision != revision { memo[key] = (revision, value) }
        }
    }
    private func clearHomeProjection() {
        homeLoadID = UUID()
        preparedHome = nil
        homeProjection = nil
    }
    func statsProjection(period: Period, year: Int?, at date: Date, timeZone: TimeZone = .current) -> StatsOverview {
        memoized(Self.statsKey("projection", period, year: year, at: date, timeZone: timeZone)) {
            StatsOverview(workspace: workspace, period: period, year: year, now: date, timeZone: timeZone)
        }
    }
    nonisolated private static func statsKey(_ kind: String, _ period: Period, year: Int?, at date: Date, timeZone: TimeZone) -> String {
        "stats.\(kind)|\(DiaryDate.day(date, timeZone: timeZone))|\(timeZone.identifier)|\(period.rawValue)|\(year ?? 0)"
    }
    /// Busiest day, top titles and averages for a Stats period. They sort every watch, so they're kept
    /// with the period's overview instead of being rebuilt on every Stats redraw (a chart tap included).
    func statsHighlights(_ overview: StatsOverview, period: Period, year: Int?, at date: Date) -> StatsHighlights {
        let zone = DiaryDate.calendar().timeZone
        return memoized(Self.statsKey("highlights", period, year: year, at: date, timeZone: zone)) {
            StatsHighlights(workspace: workspace, trend: overview.trend, timeZone: zone)
        }
    }
    func seasonProgress(_ title: MediaTitle, season: Int) -> SeasonProgress {
        seasonProgressIndex[title.id]?[season] ?? SeasonProgress.calculate(title: title, workspace: workspace, season: season)
    }
    /// A title's card at once, from the diary on the phone (nil before it has loaded).
    func cachedCard(_ title: MediaTitle, season: Int? = nil) -> WatchCard? {
        #if DEBUG
        if isPreview { return nil }
        #endif
        guard !needsSignIn, cardRevisions[title.id] != nil else { return nil }
        return localCard(title, season: season)
    }
    /// A title's card, worked out from the diary on the phone: once per diary change and day, then
    /// kept. Glance's and Home's cards read it many times a draw, and each read went through every
    /// watch and episode in the diary: cards scrolling in stuttered the scroll.
    func localCard(_ title: MediaTitle, season: Int? = nil) -> WatchCard {
        let revision = homeWorkspaceRevision, day = DiaryDate.day(now)
        if localCards.revision != revision || localCards.day != day { localCards = (revision, day, [:]) }
        let key = title.id + "|" + (season.map(String.init) ?? "")
        // The same title as worked out (a page may pass a copy with newer season details).
        if let kept = localCards.cards[key], kept.title == title { return kept.card }
        let card = WatchCard.calculate(title: title, in: workspace, day: day, season: season)
        localCards.cards[key] = (title, card)
        return card
    }
    @ObservationIgnored private var localCards: (revision: UUID, day: String, cards: [String: (title: MediaTitle, card: WatchCard)]) = (UUID(), "", [:])
    /// Simkl support was removed (owner's choice, 2026-11-13). Once: the provider settings are saved
    /// again (they're read without Simkl's entry, so its sign-in leaves the Keychain), along with the
    /// older per-field Keychain items; it's no longer the main tracker, the phone-only service or the
    /// diary's service; and the phone's copy of its library and reports go. Nothing on Simkl changes.
    private func removeSimkl() {
        let doneKey = "simkl.removed.v2"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        // Not saved (the Keychain refused): tried again next launch.
        guard (try? providerSettingsStore.save(providerSettings)) != nil else { return }
        let keychain = KeychainProviderSecretStore()
        for field in ["accessToken", "apiKey"] { _ = keychain.writeSecret(nil, for: "twildiary.provider.connection.settings.simkl." + field) }
        if defaults.string(forKey: Self.phoneOnlyKey) == "simkl" { defaults.removeObject(forKey: Self.phoneOnlyKey) }
        if defaults.string(forKey: MainTrackerView.key) == "simkl" { defaults.set(MainTracker.trakt.rawValue, forKey: MainTrackerView.key) }
        if diarySource == "simkl" { diarySource = "server" }
        try? FileManager.default.removeItem(at: URL.applicationSupportDirectory.appending(path: "Trackers/simkl.json"))
        for key in ["syncReport.simkl", "deadLetters.simkl", "matchLedger.simkl"] { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: doneKey)
    }
    func acknowledgeOutbox(_ entryID: String, provider: SyncProviderKind) throws {
        var next = outbox
        next.acknowledge(entryID: entryID, provider: provider)
        try keepOutbox(next)
    }
    /// Updates the custom TMDB API Read Access Token and persists provider connection settings.
    @discardableResult func updateCustomTmdbToken(_ token: String?) -> Bool {
        var next = providerSettings
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        next.customTmdbToken = trimmed?.isEmpty == false ? trimmed : nil
        guard persistProviderSettings(next) else { return false }
        invalidateDiscovery()
        return true
    }
    @discardableResult func updateCustomTvdbKey(_ key: String?) -> Bool {
        var next = providerSettings
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        next.customTvdbKey = trimmed?.isEmpty == false ? trimmed : nil
        return persistProviderSettings(next)
    }
    // Use the verified account for Trakt. A credential-only connection can carry its
    // identity through renewal, but a replacement credential starts a separate queue.
    static func destination(_ config: ExternalProviderConfig) -> String? {
        guard config.isAuthenticated else { return nil }
        if let identity = config.deliveryIdentity { return identity }
        let value: String
        if config.provider == .trakt, config.connection == .signIn, let name = config.username, !name.isEmpty {
            value = "user|" + name.lowercased()
        } else if config.provider == .mdblist, config.connection != .signIn, let key = config.apiKey {
            value = "key|" + key
        } else if let token = config.accessToken {
            value = "token|" + token
        } else { return nil }
        return Data(SHA256.hash(data: Data((config.provider.rawValue + "|" + value).utf8))).base64EncodedString()
    }

    @discardableResult func updateProviderConfig(_ config: ExternalProviderConfig) -> Bool {
        let old = providerSettings.config(for: config.provider)
        var saved = config
        let same = old.accessToken == config.accessToken && old.apiKey == config.apiKey
            && old.clientId == config.clientId && old.connection == config.connection
            && (old.username == config.username || config.provider != .trakt)
        if same {
            saved.deliveryIdentity = old.deliveryIdentity; saved.account = config.account ?? old.account
        } else if !saved.isAuthenticated {
            // Signed out: whose edits are waiting is kept, for `connect`.
            saved.deliveryIdentity = Self.destination(old) ?? old.deliveryIdentity
            // (Simkl's is a number, kept when it signs in; a name isn't one.)
            saved.account = old.account ?? (config.provider == .simkl ? nil : Self.knownAccount(config.provider))
        } else {
            // Simkl says itself when it's another account (`SimklAccount.signedIn`).
            saved.deliveryIdentity = nil; saved.account = config.provider == .simkl ? config.account ?? old.account : nil
        }
        if !same { toldReconnect.remove(config.provider); toldOtherAccount.remove(config.provider) }
        var next = providerSettings; next.setConfig(saved)
        return persistProviderSettings(next)
    }
    private static func knownAccount(_ provider: SyncProviderKind) -> String? {
        MainTracker(rawValue: provider.rawValue).flatMap { AccountProfiles.shared.account($0)?.name }
    }

    /// Saves new MDBList or WeTrakr credentials (a sign-in, or your own key), once the service has said whose
    /// they are. A new sign-in brings a new token, and the edits waiting were tied to the old one: "Edits
    /// still waiting go when you sign in again", and they never did, holding up every edit after them. The
    /// same account carries on where it was. Another one starts with nothing read from the last (see
    /// `forgetCopy`), and the last one's edits wait for it.
    func connect(_ config: ExternalProviderConfig) async -> Bool {
        guard !isPreview, config.isAuthenticated, config.provider == .mdblist || config.provider == .wetrakr,
              let tracker = MainTracker(rawValue: config.provider.rawValue) else { return updateProviderConfig(config) }
        let profile = await AccountProfiles.shared.ask(tracker, config: config, client: directClient)
        let old = providerSettings.config(for: config.provider)
        let identity = Self.destination(old) ?? old.deliveryIdentity, before = old.account ?? Self.knownAccount(config.provider)
        var settled = config
        settled.deliveryIdentity = nil
        let sameKey = old.accessToken == config.accessToken && old.apiKey == config.apiKey && old.clientId == config.clientId
        let sameAccount = sameKey || Self.sameAccount(profile?.name, before)
        if sameAccount { settled.deliveryIdentity = sameKey ? old.deliveryIdentity : identity }
        settled.account = profile?.name ?? (sameKey ? before : nil)
        var next = providerSettings; next.setConfig(settled)
        guard persistProviderSettings(next) else { return false }
        toldReconnect.remove(config.provider); toldOtherAccount.remove(config.provider)
        // Its name and picture, not the last account's (they stayed up to six hours).
        if let profile { AccountProfiles.shared.keep(profile, for: tracker) } else if !sameAccount { AccountProfiles.shared.forget(tracker) }
        let trackers = TrackerPreviewStore.shared
        if !sameAccount, identity != nil || trackers.libraries[tracker] != nil {
            trackers.forgetCopy(tracker)
            if diaryFromTracker == tracker { applyDiarySource() }
        }
        for tracker in MainTracker.others { trackers.flush(tracker, store: self) }
        Task { await flushDirectProviders() }
        return true
    }
    nonisolated static func sameAccount(_ name: String?, _ before: String?) -> Bool {
        guard let name, let before, !name.isEmpty else { return false }
        return name.caseInsensitiveCompare(before) == .orderedSame
    }
    private func persistProviderSettings(_ next: ProviderConnectionSettings) -> Bool {
        do { try providerSettingsStore.save(next) }
        catch { self.error = FriendlyError.message(error); return false }
        if Self.destination(providerSettings.config(for: .trakt)) != Self.destination(next.config(for: .trakt)) {
            YourListsStore.shared.forget()
            TraktDirectStore.shared.dropToken()
        }
        providerSettings = next
        return true
    }
    /// Records a watch or title mutation for any enabled direct providers (`trakt`, `mdblist`, `wetrakr`)
    /// and flushes pending direct provider batches in the background.
    func recordDirectProviderMutation(_ mutation: OptimisticMutation, operationId: String = UUID().uuidString, providers: Set<SyncProviderKind>? = nil) {
        recordDirectProviderMutations([(mutation, operationId)], providers: providers)
    }
    /// Several at once: the queue, which is written whole, is saved once for all of them.
    func recordDirectProviderMutations(_ mutations: [(mutation: OptimisticMutation, operationId: String)], providers: Set<SyncProviderKind>? = nil) {
        guard outboxScope != nil else { return }
        joinOutbox()
        let connected = providerSettings.activeDirectLoggingProviders
        let wanted = connected.intersection(providers ?? connected)
        guard !wanted.isEmpty else { return }
        var next = outbox, queued = false
        for (mutation, operationId) in mutations {
            let isSeries = title(mutation.titleId)?.isSeries ?? true
            let carrying = wanted.filter { ProviderDeliveryPlanner.carries(mutation, provider: $0, isSeries: isSeries) }
            guard !carrying.isEmpty else { continue }
            if case .patchTitle(_, _, let status, let score, let clearScore, let favorite, let queued, _, _) = mutation,
               status == nil, score == nil, !clearScore, favorite == nil, queued == nil { continue }
            // An active pass holds a snapshot. Its acknowledgement can only retire the old edit.
            var entry = SyncOutboxEntry(operationId: operationId, createdAt: now.ISO8601Format(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), mutation: mutation, pendingProviders: carrying)
            entry.destinations = Dictionary(uniqueKeysWithValues: carrying.map {
                ($0.rawValue, Self.destination(providerSettings.config(for: $0)) ?? "")
            })
            _ = next.enqueue(entry, coalesce: !directFlushActive)
            queued = true
        }
        guard queued else { return }
        do { try keepOutbox(next) }
        catch { self.error = "Provider delivery could not be saved: " + FriendlyError.message(error); return }
        Task { await flushDirectProviders() }
    }
    /// Deleted in Sync Centre: the edit no longer goes to this service (the others it's for still get it).
    /// Not while it's on its way.
    func dropMirror(_ entry: SyncOutboxEntry, provider: SyncProviderKind) -> SyncDeletion {
        joinOutbox()
        guard let now = outbox.pending(for: provider).first(where: { $0.id == entry.id }) else { return .gone }
        guard !directFlushes.contains(provider) else { return .sending }
        // Another change to the title joined it while you were asked: that one is still to go.
        guard now.mutation == entry.mutation else { return .changed }
        var next = outbox
        next.withdraw(entryID: entry.id, provider: provider)
        do { try keepOutbox(next); return .deleted }
        catch { return .unsaved }
    }
    func confirmLegacyEdits(_ ids: Set<String>, for provider: SyncProviderKind, destination: String) throws {
        guard outboxScope != nil, Self.destination(providerSettings.config(for: provider)) == destination else {
            throw APIError.message("The connection changed. Review the account again.")
        }
        var next = outbox
        next.bindLegacy(provider, to: destination, ids: ids)
        try keepOutbox(next)
    }

    /// Flushes pending outbox mutations to all enabled and authenticated direct providers (`trakt`, `mdblist`, `wetrakr`).
    /// Asked while a send runs (another edit; Trash queues several at once), the running send goes
    /// round once more when it ends. Before, it returned at once, and an edit queued after the
    /// running send had passed that service waited for the next round, about ten minutes (WeTrakr,
    /// "4-5 minutes", 2026-11-16).
    /// Each service goes on its own, in order within it: one that's slow, busy or offline doesn't
    /// keep the others waiting.
    func flushDirectProviders() async {
        guard !needsSignIn else { return }
        joinOutbox()
        await SyncLanes.run(providerSettings.activeDirectLoggingProviders.map { provider in
            { await self.flushDirectProvider(provider) }
        })
    }
    private func flushDirectProvider(_ provider: SyncProviderKind) async {
        if directFlushes.contains(provider) {
            directFlushAgain.insert(provider)
            await directFlushEnds[provider]?.wait(atMost: .seconds(120))
            return
        }
        beginDirectFlush(provider)
        let session = sessionGeneration
        repeat {
            directFlushAgain.remove(provider)
            await flushDirectProviderOnce(provider)
        } while directFlushAgain.contains(provider) && session == sessionGeneration && !Task.isCancelled && !needsSignIn
        endDirectFlush(provider)
    }
    private func beginDirectFlush(_ provider: SyncProviderKind) {
        directFlushes.insert(provider)
        directFlushEnds[provider] = SyncGate()
    }
    private func endDirectFlush(_ provider: SyncProviderKind) {
        directFlushes.remove(provider)
        directFlushEnds.removeValue(forKey: provider)?.open()
        if directFlushes.isEmpty, let batch = directBatch {
            directBatch = nil
            BackgroundSyncCoordinator.shared.updateForProviderBatch(provider: batch.provider, completed: batch.completed, total: batch.total,
                                                                    phase: batch.failed ? .failed : .completed)
        }
        // Asked for as this one was stopping (the app left, or another account signed in).
        if directFlushAgain.remove(provider) != nil, !needsSignIn { Task { await self.flushDirectProvider(provider) } }
    }
    private func showDirectBatch(_ provider: SyncProviderKind, _ completed: Int, of total: Int, failed: Bool = false) {
        directBatch = (provider, completed, total, failed || directBatch?.failed == true)
        BackgroundSyncCoordinator.shared.updateForProviderBatch(provider: provider, completed: completed, total: total)
    }
    /// One pass over a service's waiting edits.
    private func flushDirectProviderOnce(_ provider: SyncProviderKind, only target: String? = nil) async {
        let session = sessionGeneration
        guard providerSettings.activeDirectLoggingProviders.contains(provider) else { return }
        do {
            let pending = outbox.pending(for: provider).filter { target == nil || target == $0.id }
            var completed = 0
            var blockedTitles = Set<String>()
            let sender = Self.destination(providerSettings.config(for: provider))
            // When it last took an edit, once a pass: the settings are written whole, to the Keychain, and
            // redraw every page that shows them. That was once an edit.
            defer {
                if completed > 0, session == sessionGeneration, sender != nil, Self.destination(providerSettings.config(for: provider)) == sender {
                    var updated = providerSettings.config(for: provider)
                    updated.lastSyncedAt = now.ISO8601Format()
                    updateProviderConfig(updated)
                }
            }
            if !pending.isEmpty { showDirectBatch(provider, 0, of: pending.count) }
            for entry in pending {
                if blockedTitles.contains(entry.mutation.titleId) { continue }
                let config = await freshProviderConfig(provider)
                guard session == sessionGeneration, !Task.isCancelled else { return }
                guard providerSettings.config(for: provider) == config, let destination = Self.destination(config), config.enabled,
                      entry.destinations?[provider.rawValue] == destination else {
                    // Older edits may still be approved for this destination. Keep newer
                    // changes to that title behind them so the last edit always wins.
                    if entry.destinations?[provider.rawValue] == nil { blockedTitles.insert(entry.mutation.titleId) }
                    // Said once: Sync Centre keeps them listed, and every sync said it again.
                    if toldOtherAccount.insert(provider).inserted {
                        error = "\(provider.displayName) has pending edits for an unverified or different account. They have not been sent."
                    }
                    continue
                }
                if SyncActivity.shared.archived(provider, id: entry.id, destination: destination) {
                    do { try acknowledgeOutbox(entry.id, provider: provider) }
                    catch { self.error = FriendlyError.message(error); return }
                    continue
                }
                // A title moved to the phone's Trash has left the diary, but its Trash edit (off the
                // watchlist, rating and favourite cleared) still goes to each service: it's looked up
                // there too ("A TMDB mapping is required" for every trashed title before, 2026-11-16).
                var planning = workspace
                if phoneOnly {
                    let known = Set(planning.titles.map(\.id))
                    planning.titles += PhoneTrash.shared.titles.filter { !known.contains($0.id) }
                }
                let plan = ProviderDeliveryPlanner.plan(entry, provider: provider, in: planning)
                do {
                    for delivery in plan.deliveries {
                        guard Self.destination(providerSettings.config(for: provider)) == destination else { return }
                        let key = provider.rawValue + ":" + delivery.key
                        guard let current = outbox.entries.first(where: { $0.id == entry.id }) else { break }
                        if current.confirmedActions?.contains(key) == true { continue }
                        if current.uncertainActions?.contains(key) == true {
                            // The answer to an earlier send was lost: read the service and see.
                            switch await lostWriteArrived(provider, entry.mutation) {
                            case true?: try persistDelivery(entryID: entry.id, key: key, confirmed: true); continue
                            case false?: break  // not there: safe to send again (marked unsure again first)
                            case nil: throw APIError.message("A previous history request needs reconciliation before retrying; no duplicate watch was sent.")
                            }
                        }
                        if delivery.history { try persistDelivery(entryID: entry.id, key: key, confirmed: false) }
                        do { try await directClient.deliver(delivery, entry: entry, config: config) }
                        catch let unconfirmed as DirectProviderClient.DeliveryUnconfirmed {
                            guard session == sessionGeneration, !Task.isCancelled else { return }
                            // Nothing added, nothing refused. A rating or list change: it was already
                            // so. A watch: the service is read to see it's there before counting it.
                            if unconfirmed.history {
                                switch await lostWriteArrived(provider, entry.mutation) {
                                case true?: break
                                case false?: throw OutboxDeadLetter(reason: "\(provider.displayName) answered but didn’t keep this watch.")
                                case nil: throw APIError.message("\(provider.displayName) couldn’t be read to check this watch; it’s tried again later.")
                                }
                            }
                        }
                        catch APIError.rejected(let status, let message) {
                            guard session == sessionGeneration, !Task.isCancelled else { return }
                            // Busy (429) or timed out (408): kept for later, as Cinopsys leaves the batch queued.
                            // A sign-in problem stops this service until it's reconnected; any other
                            // refusal is final for this edit (set aside with its reason, the rest go on).
                            if (400..<500).contains(status), status != 429, status != 408 {
                                try persistDelivery(entryID: entry.id, key: key, confirmed: false, rejected: true)
                                if status != 401, status != 403 { throw OutboxDeadLetter(reason: message) }
                            }
                            throw APIError.rejected(status, message)
                        }
                        guard session == sessionGeneration, !Task.isCancelled else { return }
                        let currentConfig = providerSettings.config(for: provider)
                        guard config.clientId == currentConfig.clientId, config.accessToken == currentConfig.accessToken, config.apiKey == currentConfig.apiKey, currentConfig.enabled else {
                            throw APIError.message("The provider connection changed during delivery. Review pending edits before retrying.")
                        }
                        try persistDelivery(entryID: entry.id, key: key, confirmed: true)
                    }
                    if !plan.blocked.isEmpty { throw APIError.message(plan.blocked.joined(separator: " ")) }
                    // No deliveries and nothing blocked: this service keeps none of it, so it's done.
                    try acknowledgeOutbox(entry.id, provider: provider)
                if !plan.deliveries.isEmpty {
                    let payload = SyncPayload.mirror(entry)
                    SyncActivity.shared.completed(provider.displayName, payload.title(self), payload.action)
                }
                    completed += 1
                    showDirectBatch(provider, completed, of: pending.count)
                } catch let deadLetter as OutboxDeadLetter {
                    // Cinopsys's dead letter: the service won't take it, so it's set aside where you can
                    // see why, and the edits behind it carry on.
                    guard session == sessionGeneration, Self.destination(providerSettings.config(for: provider)) == destination else { return }
                    guard setAside(entry, provider: provider, reason: deadLetter.reason) else { return }
                    continue
                } catch {
                    guard session == sessionGeneration, Self.destination(providerSettings.config(for: provider)) == destination else { return }
                    showDirectBatch(provider, completed, of: pending.count, failed: true)
                    // Offline, a pause the service asked for, or a sign-in to renew: the edit waits
                    // and isn't counted. (Counted, a few edits made offline used up the first
                    // one's tries and set it aside before it was ever sent.)
                    if TraktDelivery.keepsWaiting(error) {
                        // (It stopped without a word: the edits just stayed waiting.)
                        if TraktDelivery.needsSignIn(error), toldReconnect.insert(provider).inserted {
                            self.error = "\(provider.displayName) needs you to reconnect. Your changes are kept and sent once it’s reconnected."
                        }
                        break
                    }
                    // A finite retry budget (as Cinopsys has): one that keeps failing is set aside
                    // instead of holding up every edit behind it.
                    if (entry.providerAttempts?[provider.rawValue] ?? (entry.providerAttempts == nil ? entry.attempts : 0)) + 1 >= Self.outboxRetryBudget {
                        guard setAside(entry, provider: provider, reason: FriendlyError.message(error)) else { return }
                        continue
                    }
                    var next = outbox
                    next.recordFailure(entryID: entry.id, error: FriendlyError.message(error), provider: provider)
                    if outboxScope != nil {
                        do { try keepOutbox(next) }
                        catch { self.error = FriendlyError.message(error) }
                    }
                    if FriendlyError.message(error) == plan.blocked.joined(separator: " ") || FriendlyError.message(error).hasPrefix("A previous history request needs reconciliation") {
                        blockedTitles.insert(entry.mutation.titleId)
                        continue
                    }
                    // Transport/auth failures stop the provider; unsupported titles do not block unrelated titles.
                    break
                }
            }
        }
    }
    /// Tries an edit gets before it's set aside.
    static let outboxRetryBudget = 8
    /// An edit a service won't take: off its queue, and listed (with why) on its page.
    private func setAside(_ entry: SyncOutboxEntry, provider: SyncProviderKind, reason: String) -> Bool {
        guard let current = outbox.pending(for: provider).first(where: { $0.id == entry.id }) else { return true }
        // Recovery must be durable before retiring the outbox slot and its partial receipts.
        guard SyncActivity.shared.refused(provider, .mirror(current), reason: reason, store: self,
                                          destination: current.destinations?[provider.rawValue]) else {
            error = SyncActivity.shared.storageError
            return false
        }
        do { try acknowledgeOutbox(entry.id, provider: provider); return true }
        catch { self.error = FriendlyError.message(error); return false }
    }

    func retryMirror(_ entry: SyncOutboxEntry, provider: SyncProviderKind, failure: UUID?) async {
        joinOutbox()
        guard !directFlushes.contains(provider), !needsSignIn, !isPreview, outboxScope != nil,
              providerSettings.activeDirectLoggingProviders.contains(provider),
              let identity = Self.destination(providerSettings.config(for: provider)),
              entry.destinations?[provider.rawValue] == identity else { return }
        let waiting = outbox.pending(for: provider)
        let sameTitle = waiting.filter { $0.mutation.titleId == entry.mutation.titleId }
        if let failure {
            guard sameTitle.isEmpty, SyncActivity.shared.failed.contains(where: {
                $0.id == failure && $0.provider == provider && $0.destination == identity && $0.payload == .mirror(entry)
            }) else { return }
            var entries = outbox.entries
            if let index = entries.firstIndex(where: { $0.id == entry.id }) {
                entries[index].pendingProviders.insert(provider)
            } else {
                var restored = entry
                restored.pendingProviders = [provider]
                restored.providerErrors = [:]
                restored.providerAttempts = [:]
                restored.attempts = 0
                restored.lastError = nil
                entries.append(restored)
            }
            let next = SyncOutboxQueue(entries: entries)
            do { try keepOutbox(next) }
            catch { self.error = FriendlyError.message(error); return }
            SyncActivity.shared.remove(failure)
        } else {
            guard sameTitle.first == entry else { return }
        }
        beginDirectFlush(provider)
        await flushDirectProviderOnce(provider, only: entry.id)
        endDirectFlush(provider)
    }
    private func persistDelivery(entryID: String, key: String, confirmed: Bool, rejected: Bool = false) throws {
        var next = outbox
        next.recordDelivery(entryID: entryID, key: key, confirmed: confirmed, rejected: rejected)
        try keepOutbox(next)
    }
    /// The provider's settings, with a sign-in token renewed first when it is about to expire
    /// (a day ahead; 15 minutes for Trakt). One renewal at a time per service: callers arriving
    /// while it runs get its result, so a rotated refresh token is never spent twice. A failed
    /// renewal keeps the old token; the request then reports it.
    func freshProviderConfig(_ provider: SyncProviderKind) async -> ExternalProviderConfig {
        if let running = renewals[provider] { return await running.value }
        let task = Task { @MainActor in await self.renewProviderConfig(provider) }
        renewals[provider] = task
        let result = await task.value
        renewals[provider] = nil
        return result
    }
    private func renewProviderConfig(_ provider: SyncProviderKind) async -> ExternalProviderConfig {
        let config = providerSettings.config(for: provider)
        guard config.needsRefresh(now: now), let clientId = config.clientId, let refresh = config.refreshToken else { return config }
        let tokens: ProviderDeviceSignIn.Tokens
        do { tokens = try await directClient.refreshSignIn(provider: provider, clientId: clientId, refreshToken: refresh) }
        catch ProviderRenewalError.signInEnded {
            // Spent or revoked: keep the settings (so pending edits stay) and ask for a new sign-in.
            if providerSettings.config(for: provider) == config { error = "\(provider.displayName) needs signing in again (Profile → Connections)." }
            return config
        } catch { return config }
        // Settings changed while renewing (disconnect, another sign-in): leave them alone.
        guard providerSettings.config(for: provider) == config else { return providerSettings.config(for: provider) }
        var renewed = config
        renewed.accessToken = tokens.accessToken
        renewed.refreshToken = tokens.refreshToken ?? refresh
        renewed.tokenExpiresAt = tokens.expiresAt
        // A renewed token stays on this iPhone; only a new sign-in changes what other devices see.
        renewed.deliveryIdentity = Self.destination(config)
        var next = providerSettings
        next.setConfig(renewed)
        return persistProviderSettings(next) ? renewed : config
    }
    /// Whether a watch whose answer was lost is on the service: true when its fresh copy shows the
    /// play, false when it doesn't, nil when the service couldn't be read just now.
    func lostWriteArrived(_ provider: SyncProviderKind, _ mutation: OptimisticMutation) async -> Bool? {
        guard let tracker = MainTracker(rawValue: provider.rawValue) else { return nil }
        let currentDestination = Self.destination(providerSettings.config(for: provider))
        let started = Date.now.addingTimeInterval(-1)
        let library: TraktLibrary?
        if tracker == .trakt {
            await TraktDirectStore.shared.check(store: self)
            library = TraktDirectStore.shared.library
        } else {
            // Not at the same time as another service's read: it was left out, and the edit counted a failed try.
            await TrackerPreviewStore.shared.untilFree()
            await TrackerPreviewStore.shared.check(tracker, store: self)
            library = TrackerPreviewStore.shared.libraries[tracker]
        }
        guard currentDestination == Self.destination(providerSettings.config(for: provider)),
              let library, let fetched = library.fetchedAt.flatMap({ DiaryDate.parse($0) }), fetched >= started else { return nil }
        return LostWriteCheck.delivered(mutation, in: workspace, library: library)
    }
    /// Trakt signed in on this iPhone (its own refresh token in the Keychain).
    var traktSignedInOnPhone: Bool {
        let config = providerSettings.config(for: .trakt)
        return config.connection == .signIn && config.refreshToken != nil && config.isAuthenticated
    }
    /// A current Trakt token, from this iPhone's own sign-in (renewed here when due).
    func traktToken() async throws -> TraktDirectToken {
        guard traktSignedInOnPhone else { throw APIError.message("Sign in to Trakt on this iPhone in Profile → Connections.") }
        let config = await freshProviderConfig(.trakt)
        guard config == providerSettings.config(for: .trakt), traktSignedInOnPhone else { throw CancellationError() }
        guard let clientId = config.clientId, let access = config.accessToken else { throw APIError.message("Trakt isn’t connected.") }
        let expires = config.tokenExpiresAt.flatMap { try? Date($0, strategy: .iso8601) } ?? now.addingTimeInterval(3_600)
        return TraktDirectToken(accessToken: access, expiresAt: expires.timeIntervalSince1970 * 1000, clientId: clientId, username: config.username ?? "")
    }
    /// Saves a Trakt sign-in made on this iPhone: checks which account it is first (a sign-in whose
    /// account can't be read is withdrawn, not kept), then turns Trakt on. Another account than
    /// before starts over, so nothing read or queued for the old one reaches it.
    func finishTraktPhoneSignIn(clientId: String, tokens: ProviderDeviceSignIn.Tokens) async throws {
        let username: String
        do { username = try await directClient.traktUsername(clientId: clientId, accessToken: tokens.accessToken) }
        catch {
            await directClient.revokeTrakt(clientId: clientId, token: tokens.accessToken)
            throw error
        }
        let before = providerSettings.config(for: .trakt)
        let changed = before.username?.caseInsensitiveCompare(username) != .orderedSame
        if TraktDirectStore.shared.pending.contains(where: { !$0.belongs(to: username, previous: before.username) }) {
            await directClient.revokeTrakt(clientId: clientId, token: tokens.accessToken)
            throw APIError.message("Reconnect the previous Trakt account to sync pending edits before switching accounts.")
        }
        var signedIn = before
        signedIn.clientId = clientId; signedIn.accessToken = tokens.accessToken
        signedIn.refreshToken = tokens.refreshToken; signedIn.tokenExpiresAt = tokens.expiresAt
        signedIn.username = username; signedIn.connection = .signIn; signedIn.enabled = true
        if !signedIn.loggingMethod.includesDirectAPI { signedIn.loggingMethod = .serverAndDirectAPI }
        guard updateProviderConfig(signedIn) else { throw APIError.message(error ?? "The Trakt sign-in couldn’t be saved.") }
        if changed { TraktDirectStore.shared.forget(keepingPending: true, owner: username) }
        else { TraktDirectStore.shared.dropToken() }
    }
    /// Signs this iPhone out of Trakt: Trakt is told to end the sign-in, the tokens leave the
    /// Keychain, and the phone's Trakt copy is forgotten. Edits still waiting stay queued.
    @discardableResult func signOutTraktOnPhone() async -> Bool { disconnectTrakt() }

    private func disconnectTrakt() -> Bool {
        let config = providerSettings.config(for: .trakt)
        var cleared = config
        cleared.accessToken = nil; cleared.refreshToken = nil; cleared.tokenExpiresAt = nil
        cleared.enabled = false; cleared.connection = nil
        guard updateProviderConfig(cleared) else { return false }
        TraktDirectStore.shared.forget(keepingPending: true, owner: config.username)
        // Revoke only the captured token. A late reply must never clear a newer sign-in.
        if let clientId = config.clientId, let token = config.accessToken {
            Task { await directClient.revokeTrakt(clientId: clientId, token: token) }
        }
        return true
    }
    /// Tests an external provider's API credentials directly from the device (or simulates verification in UI preview mode).
    func testProviderConnection(_ config: ExternalProviderConfig) async throws {
        guard config.hasCredentials else {
            throw APIError.message("Enter the required API credentials before testing.")
        }
        #if DEBUG
        if isPreview { return }
        #endif
        switch config.provider {
        case .trakt:
            guard let clientId = config.clientId, !clientId.isEmpty,
                  let token = config.accessToken, !token.isEmpty else {
                throw APIError.message("Enter both a Trakt Client ID and Access Token to test direct API access.")
            }
            _ = try await directClient.fetchTraktLastActivities(
                credentials: DirectTraktCredentials(clientId: clientId, accessToken: token)
            )
        case .mdblist:
            guard config.isAuthenticated else {
                throw APIError.message("Sign in to MDBList or enter your MDBList API key.")
            }
            _ = try await directClient.fetchMDBListRatings(config: config, tmdbId: 550, isSeries: false)
        case .wetrakr:
            guard config.isAuthenticated else { throw APIError.message("Sign in to WeTrakr, or enter its app key and an access token.") }
            _ = try await directClient.read(config, path: "/sync/last_activities")
        case .simkl:
            guard config.isAuthenticated, let token = config.accessToken else { throw APIError.message("Sign in to Simkl first, in Connections.") }
            _ = try await SimklAPI(token: token).get("/users/settings")
        case .cloudflare:
            break
        }
    }
    func libraryProgress(_ title: MediaTitle) -> Double { progressIndex[title.id] ?? 0 }
    func hasPresentLocation(_ titleID: String) -> Bool { presentTitleIDs.contains(titleID) }
    func read<T: Decodable>(_ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: TimeInterval? = nil) async throws -> T {
        #if DEBUG
        if isPreview { throw APIError.message("The browsing fixture is read-only.") }
        #endif
        if phoneOnly {
            // Signed in to your server (Cloudflare): its own pages (usage, API keys, saved keys,
            // backups, Jellyfin's copy) and its fallbacks go through that sign-in. Never the diary:
            // it isn't on the server.
            let diaryOnly = ["/api/workspace", "/api/titles", "/api/watch-events", "/api/glance", "/api/progress/status", "/api/trash", "/api/favourites", "/api/trakt/sync"].contains { path.hasPrefix($0) }
            if ExtrasStorage.server, !diaryOnly {
                let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
                return try JSONDecoder().decode(T.self, from: try await PhoneServerSync.shared.send(path, method: method, body: data, store: self))
            }
            // Details, cast, lists and discovery come from TMDB on the phone when it has a key; the
            // server is only their backup. Without a key, the key is the fix, not a server.
            let tmdbBacked = ["/api/metadata", "/api/catalog", "/api/canvas", "/api/discovery", "/api/people", "/api/person", "/api/search", "/api/stats"].contains { path.hasPrefix($0) }
            throw APIError.message(tmdbBacked && TMDBDirect.token(self) == nil ? Self.needsTMDB : Self.needsServer)
        }
        // No diary on a server: nothing else asks it.
        throw APIError.message(Self.needsServer)
    }
    /// Trash is kept on the phone (the watches and the title leave the service).
    @discardableResult func trash(_ title: MediaTitle) async -> Bool {
        guard phoneOnly else { return false }
        return await trashOnPhone(title)
    }
    @discardableResult func restore(_ title: MediaTitle) async -> Bool {
        guard phoneOnly, PhoneTrash.shared.contains(title.id) else { return false }
        do { try await restoreOnPhone(title); return true } catch { self.error = FriendlyError.message(error); return false }
    }
    @discardableResult func refreshTitleMetadata(_ title: MediaTitle) async -> Bool {
        // Details and episodes from TMDB on the phone.
        guard phoneOnly, let tmdb = title.tmdbId else { return false }
        guard TMDBDirect.token(self) != nil else { error = Self.needsTMDB; return false }
        let key = (title.isSeries ? "tv:" : "movie:") + String(tmdb)
        await PhoneCatalog.shared.fill([key], store: self, force: true)
        if title.isSeries { await PhoneCatalog.shared.fillEpisodes([key], store: self, force: true) }
        return true
    }
    let communityRatings: CommunityRatingsController
    func publicScore(_ title: MediaTitle, source: PublicRatingSource) -> Double? {
        CommunityScore.value(tmdb: title.communityScore, trakt: communityRatings.source == source ? communityRatings.entries[title.id] : nil, source: source)
    }
    func loadPublicRatings(_ titles: [MediaTitle], source: PublicRatingSource, retry: Bool = false) async {
        guard source == .trakt || source == .mdblist, !needsSignIn, !Task.isCancelled else { return }
        communityRatings.selectSource(source)
        if retry { communityRatings.retryUnavailable() }
        let generation = sessionGeneration
        let direct = source == .mdblist && providerSettings.mdblist.isAuthenticated
        await communityRatings.prepare(titles.map(\.id), batch: direct ? 4 : 4, seconds: direct ? 240 : 12) { ids in
            #if DEBUG
            if self.isPreview {
                if ProcessInfo.processInfo.arguments.contains("--ui-ratings-unavailable") { return [:] }
                return Dictionary(uniqueKeysWithValues: ids.map { id in
                    (id, PublicRating(score: id == "again" ? 7.7 : nil, state: id == "again" ? "rated" : "unrated"))
                })
            }
            #endif
            // MDBList with your own sign-in: read straight from MDBList on the phone (as the title page
            // does). The server's MDBList read needs a server API key, which usually isn't set, so
            // every score came back empty and the Library showed none.
            if source == .mdblist, self.providerSettings.mdblist.isAuthenticated {
                let config = await self.freshProviderConfig(.mdblist)
                var result: [String: PublicRating] = [:], failures = 0
                var wanted: [(id: String, tmdb: Int, series: Bool)] = []
                for id in ids {
                    guard let title = self.title(id), let tmdb = title.tmdbId else { result[id] = PublicRating(score: nil, state: "unrated"); continue }
                    wanted.append((id, tmdb, title.isSeries))
                }
                // The batch at once (MDBList answers each title on its own), not one after another.
                let client = self.directClient
                let tasks = wanted.map { item in
                    Task { @MainActor () -> (String, PublicRating?) in
                        // MDBList asks us to slow down now and then (HTTP 429): wait and ask again.
                        var summary: MDBListSyncEngine.RatingSummary?
                        for attempt in 0..<3 where summary == nil {
                            do { summary = try await client.fetchMDBListRatings(config: config, tmdbId: item.tmdb, isSeries: item.series) }
                            catch APIError.rejected(let status, _) where status == 429 || status >= 500 {
                                try? await Task.sleep(for: .seconds(Double(2 << attempt)))
                            } catch APIError.rejected(let status, _) where status == 404 {
                                return (item.id, PublicRating(score: nil, state: "unrated"))
                            } catch { break }
                        }
                        guard let summary else { return (item.id, nil) }
                        let score = summary.aggregatedScore.map { $0 > 10 ? $0 / 10 : $0 }
                        return (item.id, score.map { $0 > 0 ? PublicRating(score: min(10, $0), state: "rated") : PublicRating(score: nil, state: "unrated") }
                            ?? PublicRating(score: nil, state: "unrated"))
                    }
                }
                var found: [(String, PublicRating?)] = []
                for task in tasks { found.append(await task.value) }
                if Task.isCancelled { throw CancellationError() }
                for (id, rating) in found { if let rating { result[id] = rating } else { failures += 1 } }
                guard generation == self.sessionGeneration else { throw CancellationError() }
                if failures > 0 && result.isEmpty { throw APIError.message("MDBList ratings are unavailable right now.") }
                return result
            }
            // Trakt with your sign-in: each title's rating straight from Trakt (search by TMDB id,
            // extended), four at a time, instead of the server asking Trakt for you.
            if source == .trakt, self.traktSignedInOnPhone, let client = try? await TraktDirectStore.shared.client(store: self) {
                var result: [String: PublicRating] = [:], failures = 0
                let wanted: [(id: String, tmdb: Int, type: String)] = ids.compactMap { id in
                    guard let title = self.title(id), let tmdb = title.tmdbId else { result[id] = PublicRating(score: nil, state: "unrated"); return nil }
                    return (id, tmdb, title.isSeries ? "show" : "movie")
                }
                for start in stride(from: 0, to: wanted.count, by: 4) {
                    let chunk = Array(wanted[start..<min(start + 4, wanted.count)])
                    let found = await withTaskGroup(of: (String, Double??).self) { group in
                        for item in chunk {
                            group.addTask {
                                guard let reply = try? await client.get("search/tmdb/\(item.tmdb)", query: ["type": item.type, "extended": "full"]),
                                      let rows = try? JSONSerialization.jsonObject(with: reply.data) as? [[String: Any]] else { return (item.id, nil) }
                                let media = rows.compactMap { $0[item.type] as? [String: Any] }.first { ($0["ids"] as? [String: Any])?["tmdb"] as? Int == item.tmdb }
                                return (item.id, .some((media?["rating"] as? Double).flatMap { $0 > 0 ? min(10, $0) : nil }))
                            }
                        }
                        var all: [(String, Double??)] = []
                        for await value in group { all.append(value) }
                        return all
                    }
                    for (id, score) in found {
                        guard let score else { failures += 1; continue }
                        result[id] = score.map { PublicRating(score: $0, state: "rated") } ?? PublicRating(score: nil, state: "unrated")
                    }
                    guard generation == self.sessionGeneration, !Task.isCancelled else { throw CancellationError() }
                }
                if failures > 0 && result.isEmpty { throw APIError.message("Trakt ratings are unavailable right now.") }
                return result
            }
            do {
                var query: [String: String] = ["ids": ids.joined(separator: ",")]
                if source == .mdblist { query["source"] = "mdblist" }
                let page: PublicRatingsPage = try await self.read(CatalogTools.apiPath("/api/library/ratings", query: query), timeout: 8)
                guard generation == self.sessionGeneration else { throw CancellationError() }
                return page.ratings
            } catch APIError.signIn {
                guard generation == self.sessionGeneration, !Task.isCancelled else { throw CancellationError() }
                self.communityRatings.reset()
                self.fail(APIError.signIn)
                // Authentication is handled by the app shell, never cached as a provider outage.
                throw CancellationError()
            }
        }
    }
    func card(_ title: MediaTitle, season: Int? = nil, fresh: Bool = false) async throws -> WatchCard {
        guard !needsSignIn, !Task.isCancelled else { throw CancellationError() }
        #if DEBUG
        if isPreview, !diaryFromService { return PreviewData.card(title, workspace: workspace, season: season) }
        #endif
        return localCard(title, season: season)
    }
    func loadSeason(_ title: MediaTitle, number: Int) async {
        // The phone's catalog reads the show's seasons from TMDB again.
        guard phoneOnly, let tmdb = title.tmdbId, title.isSeries else { return }
        guard TMDBDirect.token(self) != nil else { error = Self.needsTMDB; return }
        await PhoneCatalog.shared.fillEpisodes(["tv:\(tmdb)"], store: self, force: true)
    }
    /// A watch added to the service the diary comes from: said, with no Undo. Undoing it there
    /// raced the send (the watch could be on its way, or already on the other services), so a
    /// watch logged by mistake is taken off with "Undo last watch" or from the title's history,
    /// which reach every service.
    func offerServiceUndo(_ title: MediaTitle, at when: String) {
        // Undo takes off exactly the plays just logged, the way "Undo last watch" (the − button)
        // takes one off: on the diary's service and on every service kept in sync.
        let titleID = title.id
        // `title` is as it was before the watch went in.
        if title.status == "planned" { plannedBeforeWatch[titleID, default: []].append(when) }
        undoAction = { [weak self] in try await self?.serviceUndoPlays(titleID: titleID, at: when) }
        undoTitles = [titleID]
        undoLabel = "Watch marked"
    }
    /// Whether a view's date can be changed: the diary's service keeps every play (Trakt, WeTrakr).
    /// MDBList keeps one watch per film or episode, so taking the old one off would leave none.
    var canChangeWatchDates: Bool { diaryService?.capabilities.keepsRewatches ?? false }
    /// A view moved to another day, or given its first date. Undo moves it back when it had a date
    /// (a play can't be sent without one).
    @discardableResult func changeWatchDate(_ event: WatchEvent, to date: Date) async -> Bool {
        guard canChangeWatchDates else { return false }
        let titleID = event.titleId, before = DiaryDate.parse(event.watchedAt)
        var moved: String?
        let done = await perform(refreshing: [titleID]) { moved = try await self.serviceRedate(event, to: date) }
        guard done, let moved else { return done }
        if let before {
            let episodeID = event.episodeId
            undoAction = { [weak self] in
                // This episode's play (another episode moved to the same day sits at the same noon,
                // and Undo moved that one back instead).
                guard let self, let now = self.undoablePlays(titleID: titleID, at: moved).first(where: { $0.episodeId == episodeID }) else {
                    throw APIError.message("That watch isn’t in your diary any more.")
                }
                _ = try await self.serviceRedate(now, to: before)
            }
            undoTitles = [titleID]
        } else {
            undoAction = nil
        }
        undoLabel = "Date changed"
        return true
    }
    func markNext(_ title: MediaTitle, season: Int? = nil, expectedEpisode: String? = nil) async {
        guard diaryFromService else { return }
        await perform(cardID: title.id, cardAction: .mark) {
            let card = self.localCard(title, season: season)
            if title.isSeries {
                guard expectedEpisode == nil || card.next?.id == expectedEpisode else {
                    throw APIError.message("The next episode changed. Check the updated card and try again.")
                }
                guard let next = card.next, let episode = self.workspace.episodes.first(where: { $0.id == next.id && $0.titleId == title.id }) else {
                    throw APIError.message("No aired episode is ready to mark. Load this season’s episodes or choose another season.")
                }
                let when = try await self.serviceAddPlays(title, episodes: [(season: episode.season, number: episode.number)], at: self.now)
                self.offerServiceUndo(title, at: when)
            } else {
                let when = try await self.serviceAddPlays(title, episodes: [], at: self.now)
                self.offerServiceUndo(title, at: when)
            }
        }
    }
    func removeLatest(_ title: MediaTitle, season: Int? = nil, expected: WatchCard.Previous? = nil) async {
        guard diaryFromService else { return }
        await perform(cardID: title.id, cardAction: .remove) {
            let event: WatchEvent
            if let expected {
                guard self.localCard(title, season: season).previous == expected,
                      let match = self.workspace.activeEvents.first(where: { $0.id == expected.id }),
                      match.titleId == title.id, match.episodeId == expected.episodeId,
                      (match.version ?? 1) == expected.version else {
                    throw APIError.message("This watch changed. Check the updated card before removing it.")
                }
                event = match
            } else {
                guard let latest = self.latestServiceEvent(titleID: title.id, any: true) else {
                    throw APIError.message("There’s no watch to remove.")
                }
                event = latest
            }
            // The watch just logged on a Planned title: Planned again, as its Undo leaves it.
            let planned = event.watchedAt.map { self.takePlannedBefore(title.id, at: $0) } ?? false
            let replan = planned ? self.title(title.id) : nil
            try await self.serviceRemoveWatches([event])
            if let replan { try await self.servicePatch(replan, values: ["status": "planned"], keepPlays: true) }
        }
    }
    @discardableResult func patch(_ title: MediaTitle, values: [String: Any], expectedVersion: Int? = nil) async -> Bool {
        guard diaryFromService else { return false }
        return await perform(refreshing: [title.id]) { try await self.servicePatch(title, values: values) }
    }
    @discardableResult func patchCard(_ titleID: String, values: [String: Any]) async -> Bool {
        guard diaryFromService, let title = self.title(titleID) else { return false }
        return await perform(cardID: titleID) { try await self.servicePatch(title, values: values) }
    }
    @discardableResult func setStatus(_ title: MediaTitle, status: String, watchedAt: Date? = nil) async -> Bool {
        guard diaryFromService else { return false }
        return await perform(refreshing: [title.id]) { try await self.serviceSetStatus(title, status: status, watchedAt: watchedAt ?? self.now) }
    }
    @discardableResult func manage(_ reviewed: [MediaTitle], change: CollectionChange) async -> Bool {
        // Restore puts titles back. Permanent deletion must also survive a tracker refresh.
        if phoneOnly, change == .restore || change == .purge {
            if change == .purge { return purgePhoneTrash(Set(reviewed.map(\.id))) }
            var all = true
            for title in reviewed { if await !restore(title) { all = false } }
            return all
        }
        if phoneOnly, case .queue(let queued) = change {
            // No server: the Queue is kept on this phone.
            do { for title in reviewed { try PhoneExtras.shared.update(title, ["queued": queued]) } }
            catch { self.error = error.localizedDescription; applyDiarySource(); return false }
            applyDiarySource()
            return true
        }
        if phoneOnly, change == .trash {
            var all = true
            for title in reviewed { if await !trash(title) { all = false } }
            return all
        }
        if diaryFromService {
            switch change {
            case .status(let status):
                return await perform(refreshing: Set(reviewed.map(\.id))) {
                    for title in reviewed { try await self.serviceSetStatus(title, status: status, watchedAt: self.now) }
                }
            case .favorite(let favourite):
                return await perform(refreshing: Set(reviewed.map(\.id))) {
                    for title in reviewed { try await self.servicePatch(title, values: ["favorite": favourite]) }
                }
            default:
                break
            }
        }
        return false
    }
    @discardableResult func emptyTrash() async -> Bool {
        guard phoneOnly else { return false }
        return purgePhoneTrash(Set(PhoneTrash.shared.titles.map(\.id)))
    }
    private func purgePhoneTrash(_ ids: Set<String>) -> Bool {
        do {
            try PhoneTrash.shared.purge(ids)
            applyDiarySource()
            return true
        } catch {
            self.error = FriendlyError.message(error)
            return false
        }
    }
    func undo() async {
        if let localMatchUndo { localMatchUndo(); dismissUndo(); return }
        guard let action = undoAction else { return }
        let titles = undoTitles
        await perform(refreshing: titles) {
            try await action(); self.undoAction = nil; self.undoLabel = nil
        }
    }
    func dismissUndo() { undoLabel = nil; undoAction = nil }
    @discardableResult func perform(cardID: String? = nil, cardAction: CardAction = .menu, refreshing titleIDs: Set<String>? = nil, _ action: () async throws -> Void) async -> Bool {
        let scoped: Set<String>? = titleIDs ?? cardID.map { Set([$0]) }
        let generation = sessionGeneration
        if let cardID {
            guard cardActions[cardID] == nil, canMutate else { return false }
            cardActions[cardID] = cardAction
        }
        defer { if let cardID, generation == sessionGeneration { cardActions.removeValue(forKey: cardID) } }
        if cardID != nil {
            while busy && generation == sessionGeneration && !Task.isCancelled {
                await withCheckedContinuation { mutationWaiters.append($0) }
            }
        }
        guard generation == sessionGeneration, !Task.isCancelled, !needsSignIn, !busy, canMutate else { return false }
        snapshotGeneration = UUID()
        busy = true; defer { if generation == sessionGeneration { busy = false } }
        do {
            try await action()
            guard generation == sessionGeneration else { return false }
            // The action's receipt confirms the write. A later read failure cannot undo that fact.
            do {
                try await refreshAfterWrite(scoped)
                error = nil
            } catch {
                guard generation == sessionGeneration else { return false }
                needsMutationRefresh = true
                mutationRefreshReason = Self.shortReason(error)
                if case APIError.signIn = error { fail(error) }
                else { self.error = nil; retryMutationRefreshSoon() }
            }
            return true
        } catch is CancellationError { return false }
        catch {
            if generation == sessionGeneration {
                let failure = error
                if case APIError.signIn = failure { fail(failure) }
                else { try? await refreshAfterWrite(scoped); if generation == sessionGeneration { fail(failure) } }
            }
            return false
        }
    }
    /// After a write: the diary is read again.
    func refreshAfterWrite(_ titleIDs: Set<String>?) async throws { try await reload() }
    /// The change was saved but the read after it failed: tried again a few times on its own
    /// (owner's report: the notice stayed up), so a brief failure clears without a tap.
    private func retryMutationRefreshSoon() {
        mutationRefreshRetry?.cancel()
        let session = sessionGeneration
        mutationRefreshRetry = Task { @MainActor [weak self] in
            for delay in [2.0, 6.0, 15.0] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled, session == self.sessionGeneration, self.needsMutationRefresh else { return }
                do { try await self.reload() } catch { self.mutationRefreshReason = Self.shortReason(error); continue }
                if !self.needsMutationRefresh { self.mutationRefreshReason = nil; return }
            }
        }
    }
    /// A few words on why a read failed, for a small notice.
    static func shortReason(_ error: Error) -> String? {
        if let error = error as? APIError {
            switch error {
            case .rejected(let status, _): return "HTTP \(status)"
            case .databaseLimit: return "database limit"
            case .transport: return "offline"
            default: return nil
            }
        }
        if error is URLError { return "offline" }
        return nil
    }
    static let needsServer = "Your TwilDiary server does this, and it isn’t connected. Connect it in Profile → Connections if you want it."
    static let needsTMDB = "This needs your TMDB key. Add it in Profile → Connections → TMDB."
    static let needsDiary = "Sign in to Trakt, MDBList or WeTrakr, or choose On this phone."
    private func fail(_ cause: Error) {
        if case APIError.signIn = cause, !phoneOnly {
            needsSignIn = true
        }
        error = cause.localizedDescription
    }
    private struct PublicRatingsPage: Decodable { let ratings: [String: PublicRating] }
}

extension DiaryStore {
    /// Back online: what waits for the other services (MDBList, WeTrakr, Trakt) goes.
    func observeConnectivity() {
        guard connectivityMonitor == nil, !isPreview else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard UIApplication.shared.applicationState == .active else { return }
                if let self { Task { await SimklMirror.shared.resume(store: self, fresh: true) } }
                await self?.flushDirectProviders()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.amit29533.TwilDiary.connectivity", qos: .utility))
        connectivityMonitor = monitor
    }
}

private struct WorkspaceCardInput: Equatable, Sendable {
    let title: MediaTitle
    let episodes: [Episode]
    let events: [WatchEvent]
}

/// Everything derived from one snapshot. Plain values only, so it can be built on a
/// background executor and handed to the main actor in one assignment.
private struct WorkspaceIndex: Sendable {
    let titles: [String: MediaTitle]
    let progress: [String: Double]
    let seasonProgress: [String: [Int: SeasonProgress]]
    let cardInputs: [String: WorkspaceCardInput]
    let presentTitleIDs: Set<String>
    let episodesBySeason: [String: [Int: [Episode]]]
    let watchedEpisodes: [String: Set<String>]
    init(_ workspace: Workspace) {
        let titles = Dictionary(workspace.titles.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        let events = Dictionary(grouping: workspace.activeEvents, by: \.titleId)
        let episodes = Dictionary(grouping: workspace.episodes, by: \.titleId)
        self.titles = titles
        episodesBySeason = episodes.mapValues { rows in
            Dictionary(grouping: rows, by: \.season).mapValues { $0.sorted { $0.number == $1.number ? $0.id < $1.id : $0.number < $1.number } }
        }
        watchedEpisodes = events.mapValues { Set($0.compactMap(\.episodeId)) }
        progress = titles.mapValues { title in
            LibraryProgress.fraction(title: title, episodes: episodes[title.id] ?? [], activeEvents: events[title.id] ?? [])
        }
        seasonProgress = titles.mapValues { title in
            let rows = episodes[title.id] ?? []
            let scoped = Workspace(titles: [title], episodes: rows, events: events[title.id] ?? [])
            let seasons = Set(rows.map(\.season)).union(title.seasons?.map(\.number) ?? [])
            return Dictionary(uniqueKeysWithValues: seasons.map { ($0, SeasonProgress.calculate(title: title, workspace: scoped, season: $0)) })
        }
        cardInputs = titles.mapValues { title in
            WorkspaceCardInput(title: title, episodes: episodes[title.id] ?? [], events: events[title.id] ?? [])
        }
        presentTitleIDs = Set(workspace.locations.filter { $0.evidence == "present" }.map(\.titleId))
    }
    func changedTitles(since previous: [String: WorkspaceCardInput]) -> Set<String> {
        Set(previous.keys).union(cardInputs.keys).filter { previous[$0] != cardInputs[$0] }
    }
}


#if DEBUG
/// UI tests: provider settings kept in memory (unsigned simulator test builds have no Keychain access).
final class MemoryProviderSettingsStore: ProviderSettingsStoring, @unchecked Sendable {
    private var settings = ProviderConnectionSettings()
    func load() throws -> ProviderConnectionSettings { settings }
    func save(_ settings: ProviderConnectionSettings) throws { self.settings = settings }
}
#endif
