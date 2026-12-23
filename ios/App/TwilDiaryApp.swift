import SwiftUI
import UIKit
import TwilDiaryCore

struct PresentationArrival: UIViewControllerRepresentable {
    let arrived: () -> Void
    final class Observer: UIViewController {
        var action: (() -> Void)?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            action?()
            action = nil
        }
    }
    func makeUIViewController(context: Context) -> Observer {
        let observer = Observer()
        observer.action = arrived
        observer.view.backgroundColor = .clear
        return observer
    }
    func updateUIViewController(_ controller: Observer, context: Context) {}
}

@main struct TwilDiaryApp: App {
    /// Answers the allowed orientations: upright, except JellySpace's player (OrientationLock).
    @UIApplicationDelegateAdaptor(TwilDiaryAppDelegate.self) private var appDelegate
    @State private var store: DiaryStore
    @State private var router = AppRouter()
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @AppStorage(NativeAppearance.key) private var nativeAppearance = NativeAppearance.automatic
    @AppStorage("use24HourTime") private var use24Hour = false
    init() {
        // Studio was a theme for one build: it becomes Native with Design Lab's Studio preset,
        // before anything reads the theme.
        DesignLabMigration.run()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            // Use the owner's Native Dark appearance in isolated simulator fixtures.
            UserDefaults.standard.set(DiaryTheme.native.rawValue, forKey: "theme")
            UserDefaults.standard.set(NativeAppearance.dark.rawValue, forKey: NativeAppearance.key)
            UserDefaults.standard.set(PublicRatingSource.tmdb.rawValue, forKey: "publicRatingSource")
            UserDefaults.standard.set(true, forKey: "hideSpoilers")
            if ProcessInfo.processInfo.arguments.contains("--ui-personal-profile-reset") {
                for key in ["profileName", "profileCharacter", "profileUsesPhoto", "recentSearches.v1"] { UserDefaults.standard.removeObject(forKey: key) }
            }
            for key in ["historyGrid", "glanceGrid", "filesGrid", "episodesGrid", "traktGrid", "searchGrid", "backlogGrid"] { UserDefaults.standard.set(false, forKey: key) }
            if !ProcessInfo.processInfo.arguments.contains("--ui-keep-home-layouts") {
                UserDefaults.standard.set(ProcessInfo.processInfo.arguments.contains("--ui-automatic-carousel"), forKey: ContinueCarouselPolicy.automaticKey)
                for key in ["homeHistoryGrid", "upcomingGrid"] { UserDefaults.standard.set(false, forKey: key) }
            }
            UserDefaults.standard.set(true, forKey: "catalogGrid")
            UserDefaults.standard.set(true, forKey: "trashGrid")
            for key in ["favouritesCastGrid", "favouritesCharactersGrid", "favouritesVoiceGrid"] { UserDefaults.standard.set(true, forKey: key) }
            FavouritesStore.shared.reset()
            // Each UI test starts on the server's diary: a test (or the unit tests sharing this
            // simulator) that switched to a service's diary or queued Trakt edits must not leave the
            // next launch on an empty service diary.
            for key in [DiaryStore.diarySourceKey, "trakt.pendingWrites", "trakt.copiedFromServer", "trakt.autoFilledFromServer"] {
                UserDefaults.standard.removeObject(forKey: key)
            }
            if !ProcessInfo.processInfo.arguments.contains("--ui-keep-launch-tab") { UserDefaults.standard.removeObject(forKey: AppTab.launchKey) }
            for key in ["favouritesTab", AniListMostWatched.userKey, "canvasTab", "glanceSort", "glanceCategory", "trashCategory", "trashSort", "canvasSort", "canvasListSort", "canvasListKind", "traktConflictDefault", "traktConflictPrefer", "jellyfinAddress", "jellyfinExcludedLibraries", "jellyfinLastSync",
                        JellyRoute.awayKey, JellyRoute.serverKey, "jellyspace.server.list", "jellyspace.server.active", "jellyspace.userID", "jellyspace.userServer"] { UserDefaults.standard.removeObject(forKey: key) }
            if !ProcessInfo.processInfo.arguments.contains("--ui-keep-library-preferences") {
                UserDefaults.standard.set(false, forKey: "library.list")
                UserDefaults.standard.set(false, forKey: "library.genreRows")
                UserDefaults.standard.set(LibraryQuery.Sort.library.rawValue, forKey: "library.sort")
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-favourites-gallery") {
                FavouritesStore.shared.seedGallery()
                UserDefaults.standard.set("gallery-reference", forKey: AniListMostWatched.userKey)
                UserDefaults.standard.set(Favourite.Kind.cast.rawValue, forKey: "favouritesTab")
            }
        }
        #endif
        // TMDB's replies may be kept about two hours and then rechecked by ETag; iOS's default cache
        // (512 KB in memory, 10 MB on disk) held almost none, so pages read the same details again.
        URLCache.shared = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024)
        Task.detached(priority: .background) { PublicArtworkCache.prune() }
        let diaryStore = DiaryStore()
        _store = State(initialValue: diaryStore)
        BackgroundSyncCoordinator.shared.registerBackgroundTasksIfNeeded(store: diaryStore)
        diaryStore.observeConnectivity()
        EpisodeNotifications.showWhileOpen()
        JellyCast.shared.store = diaryStore
    }
    var body: some Scene {
        // No app-wide glass button style: it turned every text link, toolbar item and
        // card link into a glass capsule (glass on the system bars' own glass).
        // Actions choose .glass / .glassProminent explicitly; toolbars get system glass.
        WindowGroup {
            // The performance run's player (only with --jellyspace-perf; see JellyPerfHarness), inside
            // the store and router so the player it opens has them.
            RootView().modifier(JellyPerfHarness()).modifier(AlertOpens()).environment(store).environment(router).preferredColorScheme(theme.colorScheme(native: nativeAppearance)).tint(theme.accent).buttonBorderShape(.capsule).environment(\.locale, .diary(use24Hour: use24Hour))
                // The theme's whole palette (surfaces, text, chips), not just its accent: screens redraw in place.
                .onChange(of: theme, initial: true) { _, chosen in
                    ThemeStore.shared.apply(chosen)
                    applyWindowStyle()
                }
                .onChange(of: nativeAppearance) { _, _ in applyWindowStyle() }
                #if DEBUG
                // The navigation probe's timing (UI tests with --ui-nav-timing only).
                .overlay(alignment: .topLeading) {
                    if NavigationTiming.enabled { NavigationTimingProbe().frame(width: 2, height: 2).opacity(0.02).allowsHitTesting(false) }
                }
                #endif
        }
        // A download finished with the app closed: iOS wakes it to put the file away.
        .backgroundTask(.urlSession(JellyDownloads.session)) { await JellyDownloads.shared.woken() }
    }
}

extension TwilDiaryApp {
    /// SwiftUI doesn't give a window back to the system's appearance when the scheme asked for goes
    /// from dark to none, so the windows are told directly (Native's Automatic, Light or Dark).
    @MainActor func applyWindowStyle() {
        let style: UIUserInterfaceStyle = theme.palette.followsSystemAppearance ? nativeAppearance.interfaceStyle : .dark
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
        }
    }
}

enum AppTab: String, CaseIterable, Hashable {
    case home, library, glance, search, more
    /// JellySpace's own tabs, on the bar in place of the diary's while JellySpace is open. Diary goes back.
    case jellyHome, jellyLibrary, jellyList, jellySearch, jellyDiary
    /// The diary's five (what Customise orders and a launch can open on); JellySpace's are `jelly`.
    static let allCases: [AppTab] = [.home, .library, .glance, .search, .more]
    static let jelly: [AppTab] = [.jellyHome, .jellyLibrary, .jellyList, .jellySearch, .jellyDiary]
    var inJellySpace: Bool { Self.jelly.contains(self) }
    var label: String {
        switch self {
        case .more: "Profile"
        case .jellyHome: "Home"
        case .jellyLibrary: "Library"
        case .jellyList: "My List"
        case .jellySearch: "Search"
        case .jellyDiary: "Diary"
        default: rawValue.capitalized
        }
    }
    /// Settings → Appearance → Opens on: the tab a fresh launch starts on (Glance until chosen).
    static let launchKey = "launchTab"
    static var launch: AppTab {
        #if DEBUG
        // UI tests start on Glance unless a test is checking this setting across a relaunch.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-testing") && !arguments.contains("--ui-keep-launch-tab") { return .glance }
        #endif
        let saved = UserDefaults.standard.string(forKey: launchKey)
        if saved == "stats" { UserDefaults.standard.set(AppTab.more.rawValue, forKey: launchKey); return .more }
        let chosen = saved.flatMap(AppTab.init(rawValue:)) ?? .glance
        // A hidden tab (Settings → Customise) can't be the first one shown.
        return TabLayout.visible.contains(chosen) ? chosen : (TabLayout.visible.first ?? .home)
    }
    var systemIcon: String {
        switch self {
        case .home, .jellyHome: "house"
        case .library, .jellyLibrary: "books.vertical"
        case .glance: "plus.circle"
        case .search, .jellySearch: "magnifyingglass"
        case .more: "person.crop.circle"
        case .jellyList: "bookmark"
        case .jellyDiary: "star"
        }
    }
    /// The bar's picture: a system symbol, or for Diary the app's own star.
    @MainActor var icon: UIImage? {
        guard self == .jellyDiary else { return UIImage(systemName: systemIcon) }
        let side: CGFloat = 25
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            UIColor.black.setFill()
            UIBezierPath(cgPath: BrandMark().path(in: CGRect(x: 0, y: 0, width: side, height: side)).cgPath).fill()
        }.withRenderingMode(.alwaysTemplate)
    }
}
enum AppDestination: Hashable { case profile, statistics, weeklyStatistics(Int), explore, canvas, calendar, history, files, jellyfin, jellyspaceSettings, trash, appearance, trakt, tmdb, tvdb, mdblist, wetrakr, simkl, mainTracker, connections, backups, anilist, cloudflare, apis, favourites, about, languageRegion, syncBackup, notifications, textSize, cines }
struct HistoryRoute: Hashable {
    var day: Date? = nil
    var unknown = false
    var query = ""
}
struct SavedTitleRoute: Hashable {
    let id: String
    let season: Int
    var focusEpisodes = true
}

@MainActor @Observable final class AppRouter {
    var selectedTab = AppTab.launch {
        didSet {
            guard oldValue != selectedTab else { return }
            titlePresentation = nil
            if selectedTab.inJellySpace { spaceTab = selectedTab } else { diaryTab = selectedTab }
            if oldValue.inJellySpace != selectedTab.inJellySpace { JellyFaceLock.shared.spaceChanged(open: selectedTab.inJellySpace) }
        }
    }
    /// JellySpace is open: its own tabs are on the bar.
    var inSpace: Bool { selectedTab.inJellySpace }
    /// Where you were in the diary, and in JellySpace: each opens where you left it.
    @ObservationIgnored private var diaryTab = AppTab.launch
    @ObservationIgnored private var spaceTab = AppTab.jellyHome
    /// The star on Home, in the window: JellySpace opens out of it and closes back into it.
    @ObservationIgnored var star: CGPoint?
    /// From the star on Home.
    func enterSpace() { if !inSpace { selectedTab = spaceTab } }
    /// JellySpace's Diary tab: back to where you were.
    func leaveSpace() { if inSpace { selectedTab = diaryTab } }
    var titlePresentation: TitlePresentation?
    var randomPick: RandomPickScope?
    var paths: [AppTab: NavigationPath] = [:] { didSet { JellyFaceLock.shared.stacksChanged(paths.mapValues(\.count)) } }
    var libraryShortcut: String?
    var libraryGenreShortcut = ""
    var libraryDiskShortcut = ""
    /// A saved filter to open the Library with (a Home shelf's ›).
    var librarySavedShortcut: SavedFilter?
    var libraryRevision = 0
    var statsRevision = 0
    /// Bumped when Search is tapped while already on Search: the field takes focus (keyboard up).
    var searchFocusRevision = 0
    /// Bumped when the JellySpace tab you're on is tapped again: its page goes back to the top (and
    /// Search's field takes focus).
    var spaceTopRevision = 0
    var detailTabs = Set<AppTab>()
    init() {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--ui-testing"), let value = args.first(where: { $0.hasPrefix("--ui-profile-format=") }) {
            let parts = value.dropFirst("--ui-profile-format=".count).split(separator: ":")
            if parts.count == 2, let id = Int(parts[1]) {
                selectedTab = .home
                var path = NavigationPath()
                switch parts[0] {
                case "cast": path.append(PersonRoute(id: id, sourceTitle: id == 974169 ? "Wednesday" : nil, sourceRole: id == 974169 ? "Wednesday Addams" : nil))
                case "character": path.append(CharacterRoute(id: id))
                case "voice": path.append(VoiceActorRoute(id: id, watchedCount: 15))
                default: break
                }
                paths[.home] = path
            }
        }
        #endif
    }
    func setDetailVisibility(_ visible: Bool, tab: AppTab) {
        guard detailTabs.contains(tab) != visible else { return }
        if visible { detailTabs.insert(tab) } else { detailTabs.remove(tab) }
    }
    @discardableResult func goBack(tab: AppTab? = nil) -> Bool {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let owner = tab ?? selectedTab
        if let cover = titlePresentation, cover.tab == owner {
            if cover.path.isEmpty { titlePresentation = nil } else { cover.path.removeLast() }
            return true
        }
        guard var path = paths[owner], !path.isEmpty else { return false }
        path.removeLast(); paths[owner] = path
        return true
    }
    func select(_ tab: AppTab) {
        if tab == .jellyDiary { leaveSpace(); return }
        if selectedTab == tab {
            titlePresentation = nil
            paths[tab] = NavigationPath(); detailTabs.remove(tab)
            if tab == .search { searchFocusRevision += 1 }
            if tab.inJellySpace { spaceTopRevision += 1 }
        }
        selectedTab = tab
    }
    func presentRandomPick(_ titleIDs: [String]? = nil) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        randomPick = RandomPickScope(titleIDs: titleIDs)
    }
    func librarySaved(_ filter: SavedFilter) { library("all"); librarySavedShortcut = filter }
    func library(_ shortcut: String) { titlePresentation = nil; if shortcut == "add" { search(); return }; libraryGenreShortcut = ""; libraryDiskShortcut = ""; librarySavedShortcut = nil; libraryShortcut = shortcut; libraryRevision += 1; paths[.library] = NavigationPath(); selectedTab = .library }
    func libraryGenre(_ genre: String) { library("all"); libraryGenreShortcut = genre }
    func libraryDisk(_ key: String) { library("all"); libraryDiskShortcut = key == "all" ? "" : key }
    func statsWeek() { titlePresentation = nil; statsRevision += 1; paths[.more] = NavigationPath(); paths[.more, default: NavigationPath()].append(AppDestination.weeklyStatistics(statsRevision)); selectedTab = .more }
    func search() { titlePresentation = nil; selectedTab = .search; paths[.search] = NavigationPath() }
    func openTitle(_ id: String, tab: AppTab) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        selectedTab = tab; push(id, tab: tab)
    }
    func push<Value: Hashable>(_ value: Value, tab: AppTab) {
        if let cover = titlePresentation, cover.tab == tab { cover.path.append(value) }
        else { paths[tab, default: NavigationPath()].append(value) }
    }

    func openFromPoster<Value: PosterValue>(_ value: Value, source: Namespace.ID) {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-no-zoom") {
            push(value, tab: selectedTab)
            return
        }
        #endif
        let opening = PosterOpening(destination: value.posterDestination, source: source)
        if let cover = titlePresentation {
            cover.path.append(opening)
            return
        }
        #if DEBUG
        NavigationTiming.cardOpened()
        #endif
        titlePresentation = TitlePresentation(tab: selectedTab, opening: opening)
    }

    func openCatalog(_ route: CatalogRoute) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        push(route, tab: selectedTab)
    }
    func replaceTitle(_ id: String, tab: AppTab) {
        selectedTab = tab
        if let cover = titlePresentation {
            // Importing an online result replaces just that page and keeps
            // the original artwork as the return destination.
            if cover.path.isEmpty { cover.root = .saved(id) }
            else { cover.path.removeLast(); cover.path.append(id) }
            return
        }
        if paths[tab, default: NavigationPath()].count > 0 { paths[tab, default: NavigationPath()].removeLast() }
        paths[tab, default: NavigationPath()].append(id)
    }
}

struct RootView: View {
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    /// iPhone's Text Size, which the app's fonts follow (TextScale).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Settings → Text size: iPhone's, or your own (read here so a change redraws the app).
    @AppStorage(TextScale.followsKey) private var textFollowsSystem = true
    @AppStorage(TextScale.customKey) private var textCustom = 1.0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @AppStorage(NativeAppearance.key) private var nativeAppearance = NativeAppearance.automatic
    /// Settings → Customise: the tab bar's order, and whether Glance shows.
    @AppStorage(TabLayout.key) private var tabLayout = ""
    @State private var askAlerts = false
    @State private var confirmDiscard = false
    /// The animated splash: shown at launch (not in UI tests unless asked), lifted once it has
    /// played and there's something to show (your diary, the first screen, or why it can't open).
    @State private var showSplash = !ProcessInfo.processInfo.arguments.contains("--ui-testing") || ProcessInfo.processInfo.arguments.contains("--ui-splash")
    @State private var splashPlayed = false
    /// The splash lifts on a Home that's ready to draw (its rows worked out), so opening never shows
    /// a half-built page that then jumps into place; 2.5 s at most.
    private var readyToShow: Bool {
        if store.needsSignIn { return true }
        guard store.hasLoadedWorkspace || !store.loading else { return false }
        return store.homeProjection != nil || !store.hasLoadedWorkspace || splashWaited
    }
    @State private var splashWaited = false
    private func liftSplash() {
        guard showSplash, splashPlayed, readyToShow, !ProcessInfo.processInfo.arguments.contains("--ui-splash-hold") else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.45)) { showSplash = false }
    }
    var body: some View {
        // Before anything inside is drawn (each screen's fonts read it), and again when it changes.
        let _ = TextScale.set(dynamicTypeSize)
        // The text size, as a key: when it changes, each tab's page is built again once (the fonts
        // are read as pages draw, so pages already open kept the old size). Navigation stays.
        let textKey = textFollowsSystem ? "system:" + String(describing: dynamicTypeSize) : "custom:" + String(format: "%.2f", textCustom)
        let ownTypeSize = textFollowsSystem ? nil : TextScale.nearest(to: CGFloat(textCustom))
        @Bindable var router = router
        Group {
            if store.needsSignIn {
                // The ways in, straight away (as Cinopsys opens): Trakt, then Google or email.
                AccessSignIn(completion: { credential in Task { await store.signInWithServer(credential) } },
                             phoneOnly: { tracker in Task { await store.startPhoneOnly(tracker) } },
                             onThisPhone: { Task { await store.startOnThisPhone() } })
                    .safeAreaInset(edge: .bottom) {
                        if let error = store.error {
                            Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.bottom, 8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(ThemeStore.current.canvas.ignoresSafeArea())
            } else if !store.hasLoadedWorkspace {
                VStack(spacing: 22) {
                    BrandMark().fill(.tint).frame(width: 48, height: 48)
                    Text(store.loading ? "Opening your diary" : "Your diary is temporarily unavailable").font(.title2.bold())
                    if store.loading { ProgressView() }
                    else {
                        Text(store.error ?? "You’re signed in. Retry to load your diary.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Retry") { Task { await store.refresh() } }.buttonStyle(.diaryPrimary).controlSize(.large)
                        Button("Sign out") {
                            if store.hasWaitingEdits || !store.servicesWithWaitingEdits.isEmpty { confirmDiscard = true } else { store.signOut() }
                        }.foregroundStyle(.secondary)
                        .alert("Discard pending and failed edits and sign out?", isPresented: $confirmDiscard) {
                            Button("Discard edits and sign out", role: .destructive) { store.signOut() }
                            Button("Cancel", role: .cancel) {}
                        }
                    }
                }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity).background(ThemeStore.current.canvas)
            } else {
                // Premiere marks the chosen tab in white on the glass bar, as streaming apps do; red stays for content.
                NativeTabShell(selection: $router.selectedTab, accent: theme == .premiere ? .white : theme.palette.native ? .systemBlue : UIColor(theme.accent), syncing: syncing,
                               pageKey: theme.rawValue + ":" + nativeAppearance.rawValue + ":" + String(describing: scenePhase) + ":" + textKey, canPage: { tab in
                    (router.paths[tab]?.isEmpty ?? true) && router.randomPick == nil
                }, onReselect: { router.select($0) }, tabs: router.inSpace ? AppTab.jelly : TabLayout.layout(tabLayout).visible.compactMap(AppTab.init(rawValue:)),
                               star: { router.star }) { tab in
                    AnyView(tabPage(tab).id(textKey).transformEnvironment(\.dynamicTypeSize) { if let ownTypeSize { $0 = ownTypeSize } }.environment(store).environment(router).preferredColorScheme(theme.colorScheme(native: nativeAppearance))
                        .tint(theme.accent).buttonBorderShape(.capsule).environment(\.scenePhase, scenePhase))
                }
                    .task(id: store.hasLoadedWorkspace) {
                        // Prepare a cold Home tab while the launch tab is visible.
                        guard store.hasLoadedWorkspace, router.selectedTab != .home, store.homeProjection == nil,
                              TabLayout.layout(tabLayout).visible.contains(AppTab.home.rawValue) else { return }
                        await store.prepareHomeProjection(store.homeProjectionRequest(at: store.now))
                    }
                    // The tab controller fills the screen and hands pages the real insets: heroes
                    // reach under the status bar, and lists scroll under the floating tab bar to
                    // the bottom edge instead of stopping at a black home-indicator band.
                    // Container only: ignoring the keyboard region let the keyboard cover the tab bar.
                    .ignoresSafeArea(.container)
                    .background(ThemeStore.current.canvas)
                    .overlay(alignment: .bottom) { if router.titlePresentation == nil { RootNoticeBanner() } }
                    // A check-in running: its banner above the tab bar (time left, Cancel).
                    .overlay(alignment: .bottom) { CheckInBanner() }
            }
        }.accessibilityHidden(router.randomPick != nil).allowsHitTesting(router.randomPick == nil)
            .overlay {
                if let scope = router.randomPick {
                    RandomPickDialog(titles: scope.candidates(in: store.workspace),
                        onClose: { router.randomPick = nil },
                        onOpen: { id, source in
                            router.openFromPoster(id, source: source)
                            if router.titlePresentation == nil { router.randomPick = nil }
                            else { router.titlePresentation?.fromRandomPick = true }
                        },
                        onAdd: { router.randomPick = nil; router.library("add") }).id(scope.id)
                }
            }.onChange(of: store.sessionRevision) { _, _ in router.randomPick = nil; router.titlePresentation = nil; router.leaveSpace() }
            .haptic(.selection, trigger: router.selectedTab)
            .haptic(.error, trigger: store.error) { _, new in new != nil }
            // Once your diary has loaded the first time: "Turn on notifications", as Cinopsys asks.
            .task(id: store.hasLoadedWorkspace) {
                guard store.hasLoadedWorkspace, !store.needsSignIn, !store.isPreview,
                      !UserDefaults.standard.bool(forKey: EpisodeNotifications.askedKey) else { return }
                try? await Task.sleep(for: .seconds(2))
                askAlerts = !Task.isCancelled
            }
            .sheet(isPresented: $askAlerts) { EpisodeAlertsPrompt() }
            // A server sign-in from when the diary lived there: the diary moves to the phone.
            .task { await store.leaveServerDiary() }
            // Alerts follow the diary: once it has loaded, and again after a change.
            .task(id: "\(store.hasLoadedWorkspace)|\(store.homeWorkspaceRevision)") {
                guard store.hasLoadedWorkspace else { return }
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await EpisodeNotifications.reschedule(store: store)
                await ReleaseAlerts.refresh(store: store)
                if !AniListSync.shared.waiting.isEmpty { await AniListSync.shared.resume(store: store) }
            }
            .overlay {
                if showSplash {
                    SplashView { splashPlayed = true; liftSplash() }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.12)))
                        .zIndex(1)
                }
            }
            .onChange(of: readyToShow) { _, _ in liftSplash() }
            .task { try? await Task.sleep(for: .seconds(2.5)); splashWaited = true; liftSplash() }
            .task { JellyLiveActivity.endLeftovers() }
            // JellySpace's top poster ready in memory (once launch is done), so its first open isn't black.
            .task { try? await Task.sleep(for: .seconds(3)); await JellyHeroWarmup.warm() }
            // JellySpace's Face ID lock: covered while the app is away, locked again after a while.
            .onChange(of: scenePhase) { _, phase in
                JellyFaceLock.shared.phase(phase)
                // Going away: the diary on this phone and every save still waiting are written first.
                if phase == .background {
                    TraktDirectStore.shared.saveIfUnsaved()
                    BackgroundFiles.finishInBackground()
                }
            }
            .task(id: scenePhase) {
                if scenePhase == .active {
                    // Which of your server's addresses answers here, and any downloads under way.
                    if JellyfinSettings.home != nil {
                        JellyRoute.shared.start()
                        JellyDownloads.shared.begin()
                        Task { await JellyRoute.shared.check(); await JellyDownloads.shared.settle() }
                    }
                    // The diary on this phone, read again if it couldn't be (started while the phone was locked).
                    if TraktDirectStore.shared.reloadIfUnread() { store.applyDiarySource() }
                    // The anime map, weekly on Wi-Fi, for Simkl's and AniList's syncs (in the background).
                    if SimklAccount.shared.signedIn || AniListSyncAccount.shared.signedIn { Task { await AnimeMapStore.shared.refreshIfNeeded() } }
                    // Each service in its own lane: a slow one holds up only itself.
                    await SyncLanes.foreground(store)
                }
                else { store.suspendTraktForBackground() }
            }
    }
    /// A sync of any kind is running (SyncPhase). The Profile tab turns a ring meanwhile.
    private var syncing: Bool { SyncPhase.active(store) }
    @ViewBuilder private func tabPage(_ tab: AppTab) -> some View {
        switch tab {
        case .home: diaryStack(tab) { HomeView() }
        case .library: diaryStack(tab) { LibraryView() }
        case .glance: diaryStack(tab) { GlanceView() }
        case .search: diaryStack(tab) { UniversalSearchView() }
        case .more: diaryStack(tab) { SettingsView() }
        case .jellyHome: diaryStack(tab) { JellySpaceView() }
        case .jellyLibrary: diaryStack(tab) { JellyLibraryTab() }
        case .jellyList: diaryStack(tab) { JellyMyListTab() }
        case .jellySearch: diaryStack(tab) { JellySearchTab() }
        // Never shown: it goes back to the diary (AppRouter.select).
        case .jellyDiary: Color.clear
        }
    }
    private func diaryStack<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack(path: Binding(get: { router.paths[tab] ?? NavigationPath() }, set: { router.paths[tab] = $0 })) {
            // Tab pages draw their own pinned header and status-bar shade. Without this, the bar of a page
            // sliding away dimmed the header (iOS 26's scroll-edge effect) until the slide finished.
            destinations(content().scrollEdgeEffectHidden(true, for: .top).background(tab == .library ? Color(themed: "#0e0d13") : .clear).background { if tab != .library { DiaryScreenBackground() } }.toolbar(tab.inJellySpace ? .visible : .hidden, for: .navigationBar).diaryPageChrome(detail: false)
                .diaryNavigationAppearance(tab: tab, detail: false, router: router), tab: tab)
        }
        .environment(\.diaryBack, DiaryBackAction { router.goBack(tab: tab) })
        .fullScreenCover(item: Binding(
            get: { router.titlePresentation.flatMap { $0.tab == tab ? $0 : nil } },
            set: { next in
                if router.titlePresentation?.tab == tab {
                    if next == nil && router.titlePresentation?.fromRandomPick == true { router.randomPick = nil }
                    router.titlePresentation = next
                }
            }
        ), onDismiss: {
            #if DEBUG
            NavigationTiming.cardClosed()
            #endif
        }) { cover in
            titleStack(cover)
                // Keep the zoom source alive until UIKit completes the presentation.
                .background {
                    if cover.fromRandomPick {
                        PresentationArrival {
                            guard router.titlePresentation === cover else { return }
                            router.randomPick = nil
                        }.allowsHitTesting(false)
                    }
                }
        }
    }

    private func titleStack(_ cover: TitlePresentation) -> some View {
        @Bindable var presentation = cover
        return NavigationStack(path: $presentation.path) {
            destinations(posterPage(cover.root, presentation: cover)
                .diaryPageChrome(detail: true)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.visible, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            guard router.titlePresentation === cover else { return }
                            if cover.tab == .search, case .saved = cover.root, !reduceMotion {
                                guard !cover.returningToSearch else { return }
                                // Commit the hidden controls before UIKit captures the zoom.
                                cover.returningToSearch = true
                                Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(24))
                                    guard router.titlePresentation === cover else { return }
                                    router.titlePresentation = nil
                                }
                            } else {
                                router.titlePresentation = nil
                            }
                        } label: {
                            Image(systemName: "chevron.backward").fontWeight(.semibold).foregroundStyle(.white)
                                .frame(width: 36, height: 36).background(.black.opacity(0.62), in: Circle())
                        }.accessibilityLabel("Back").accessibilityIdentifier("title-cover-back")
                    }
                }, tab: cover.tab)
        }
        .environment(\.diaryBack, DiaryBackAction { router.goBack(tab: cover.tab) })
        .overlay(alignment: .bottom) { RootNoticeBanner(inTitle: true) }
        .titleZoom(from: cover.source)
        #if DEBUG
        .onAppear { NavigationTiming.cardShown() }
        #endif
    }

    @ViewBuilder private func posterPage(_ destination: PosterDestination, presentation: TitlePresentation? = nil) -> some View {
        switch destination {
        case .saved(let id): TitleDetailView(id: id, presentation: presentation)
        case .season(let link): TitleDetailView(id: link.id, linkedSeason: link.season, focusEpisodes: link.focusEpisodes)
        case .catalog(let route): CatalogDetailView(route: route)
        case .jelly(let route): JellyDetailPage(route: route)
        }
    }

    private func destinations<Content: View>(_ root: Content, tab: AppTab) -> some View {
        root
                .navigationDestination(for: PosterOpening.self) { opening in
                    posterPage(opening.destination).diaryPageChrome(detail: true)
                        .titleZoom(from: opening.source)
                }
                .navigationDestination(for: String.self) { savedTitlePage(TitleDetailView(id: $0), tab: tab) }
                .navigationDestination(for: SavedTitleRoute.self) {
                    savedTitlePage(TitleDetailView(id: $0.id, linkedSeason: $0.season, focusEpisodes: $0.focusEpisodes), tab: tab)
                }
                .navigationDestination(for: CatalogRoute.self) { CatalogDetailView(route: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: ExploreSectionRoute.self) { ExploreSectionView(route: $0, store: store).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: SearchBrowseRoute.self) { SearchBrowseDestination(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: PeopleRankingRoute.self) { PeopleRankingView(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: PersonFilmographyRoute.self) { PersonFilmographyView(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: PersonRoute.self) { PersonView(route: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: CharacterRoute.self) { CharacterView(route: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: AniAppearance.self) { AnimeAppearanceView(appearance: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: VoiceActorRoute.self) { PersonView(voice: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: VoiceActorCharactersRoute.self) { VoiceActorCharactersView(route: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: HistoryRoute.self) { route in
                    HistoryView(initialDay: route.day, initialUnknown: route.unknown, initialQuery: route.query).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router)
                }
                .navigationDestination(for: OnThisDayRoute.self) { _ in OnThisDayView().diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: SearchLabRoute.self) { _ in SearchLabView().diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: ExploreAIPromptRoute.self) { ExploreAIPromptPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: ExploreFeedRoute.self) { ExploreFeedPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: SearchLabResultsRoute.self) { SearchLabResultsView(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: MilestonesRoute.self) { _ in MilestonesView().diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: PersonPhotosRoute.self) { PersonPhotosPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: ShowPageRoute.self) { ShowPageDestination(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: CanvasListRoute.self) { CanvasListView(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: YourListsRoute.self) { _ in YourListsView().diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: SettingRoute.self) { route in
                    SettingDestination(route: route).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router)
                }
                .navigationDestination(for: CustomiseRoute.self) { route in CustomiseView(focus: route.focus).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyFolderRoute.self) { JellyFolderPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyDetailRoute.self) { JellyDetailPage(route: $0).diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router) }
                .navigationDestination(for: JellyListRoute.self) { JellyListPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyLibraryRoute.self) { JellyLibraryPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyGenresRoute.self) { JellyGenresPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyDownloadsRoute.self) { _ in JellyDownloadsPage().diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyShelfRoute.self) { JellyShelfPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellySettingsPage.self) { JellySettingsPageView(page: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: JellyAdminRoute.self) { route in
                    Group {
                        switch route {
                        case .tasks: JellyAdminTasksPage()
                        case .libraries: JellyAdminLibrariesPage()
                        case .users: JellyAdminUsersPage()
                        case .activity: JellyAdminActivityPage()
                        case .analytics: JellyAdminAnalyticsPage()
                        }
                    }.diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router)
                }
                .navigationDestination(for: YourListRoute.self) { YourListPage(route: $0).diaryPageChrome(detail: false).diaryNavigationAppearance(tab: tab, detail: false, router: router) }
                .navigationDestination(for: AppDestination.self) { destination in
                    Group { switch destination {
                    case .profile: PersonalProfileView()
                    case .statistics: StatsView()
                    case .weeklyStatistics(let revision): StatsView(weeklyShortcut: true).id(revision)
                    case .explore: ExploreView()
                    case .canvas: CanvasView()
                    case .calendar: AiringCalendarView()
                    case .history: HistoryView()
                    case .files: FilesView()
                    case .jellyfin: JellyfinLibraryView()
                    case .jellyspaceSettings: JellySpaceSettingsView()
                    case .trash: TrashView()
                    case .appearance: AppearanceView()
                    case .trakt: TraktView(store: store)
                    case .tmdb: TMDBConnectionView()
                    case .tvdb: TVDBConnectionView()
                    case .anilist: AniListSettingsView()
                    case .cloudflare: CloudflareUsageView()
                    case .apis: APIsView()
                    case .favourites: FavouritesView()
                    case .mainTracker: MainTrackerView()
                    case .connections: ConnectionsView()
                    case .backups: BackupsView()
                    case .mdblist: ExternalProviderConnectionView(provider: .mdblist)
                    case .wetrakr: ExternalProviderConnectionView(provider: .wetrakr)
                    case .simkl: SimklSettingsView()
                    case .about: AboutView()
                    case .languageRegion: LanguageRegionView()
                    case .syncBackup: SyncBackupView()
                    case .notifications: NotificationsSettingsView()
                    case .textSize: TextSizeView()
                    case .cines: CinesView()
                    } }.diaryPageChrome(detail: destination == .profile).diaryNavigationAppearance(tab: tab, detail: destination == .profile, router: router)
                }
    }

    private func savedTitlePage(_ page: TitleDetailView, tab: AppTab) -> some View {
        page.diaryPageChrome(detail: true).diaryNavigationAppearance(tab: tab, detail: true, router: router)
    }
}

/// Reads the write notice and error itself. A banner change now re-renders only
/// the banner, not the root view, which reassigned all five tab pages each time.
private struct RootNoticeBanner: View {
    var inTitle = false
    @Environment(DiaryStore.self) private var store
    var body: some View {
        // Above the check-in banner while one is running.
        notice.padding(.bottom, inTitle ? (store.undoLabel == nil ? 16 : 88) : (LiveCheckIn.shared.active == nil ? 140 : 220))
    }
    @ViewBuilder private var notice: some View {
        if let notice = store.mutationRefreshNotice {
            // A small pill above the tab bar, not a banner over the page header.
            HStack(spacing: 10) {
                Text("Saved · refresh failed" + (store.mutationRefreshReason.map { " (\($0))" } ?? "")).font(.app(size: 14, weight: .semibold)).lineLimit(3)
                    .accessibilityLabel(notice).accessibilityIdentifier("confirmed-write-notice")
                Button("Refresh") { Task { await store.refresh() } }.font(.app(size: 14, weight: .semibold)).frame(minHeight: 44)
                    .disabled(store.loading).accessibilityIdentifier("confirmed-write-refresh")
            }.padding(.horizontal, 14).frame(minHeight: 44).glassEffect(.regular, in: Capsule()).padding(.horizontal, 20)
        } else if let error = store.error {
            HStack(spacing: 8) { Text(error).font(.app(size: 14)).lineLimit(4); Button("Dismiss", systemImage: "xmark") { store.error = nil }.labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 40) }
                .padding(.leading, 14).padding(.trailing, 4).glassEffect(.regular, in: Capsule()).padding(.horizontal, 24)
        }
    }
}
