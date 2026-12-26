import SwiftUI
import TwilDiaryCore

enum SettingPage: Hashable {
    case centre, posters, design, area(StudioChange.Area), player(JellySettingsPage)
    case tracker(MainTracker), mirror(MainTracker), anime, animeLimits, limits(MainTracker)
    case backup, language, notifications, jelly
}

struct SettingRoute: Hashable {
    let page: SettingPage
    let section: String?
    var setting: String? = nil
}

/// Only UI labels are searchable. No credentials, user values or network requests.
struct SettingMatch: Identifiable {
    enum Target: Hashable {
        case root, app(AppDestination), layout, page(SettingRoute)
    }
    let title: String
    let path: String
    let target: Target
    var id: String { path + "/" + title }
    private let label: String
    private let index: String

    init(_ title: String, _ path: String, _ target: Target, _ aliases: String = "") {
        self.title = title
        self.path = path
        self.target = target
        label = Self.fold(title)
        index = Self.fold([title, path, aliases].joined(separator: " "))
    }

    var layoutID: String? {
        switch path {
        case "Layout > Home":
            if title == "Auto-rotate carousel" { return "customise-home-rotation" }
            return HomeSection.allCases.first { $0.title == title }.map { "customise-home-" + $0.rawValue }
        case "Layout > Explore":
            if title == "Auto-rotate featured picks" { return "customise-explore-rotation" }
            return ExploreRow.allCases.first { $0.title == title }.map { "customise-explore-" + $0.rawValue }
        case "Layout > Tabs":
            return AppTab.allCases.first { $0.label == title }.map { "customise-tab-" + $0.rawValue }
        default: return nil
        }
    }

    var requirement: String? {
        guard case .page(let route) = target, case .player = route.page else { return nil }
        switch title {
        case "Countdown", "Ask if still watching": return "Requires Play next episode"
        case "Box opacity": return "Requires Box behind the text"
        case "Lock again": return "Requires Face ID lock"
        case "Carry across a show's episodes": return "Requires Remember audio and subtitles"
        case "Second choice": return route.section == "Audio" ? "Choose a default audio language first" : "Show subtitles and choose a default subtitle language first"
        case "Default subtitle language": return "Requires Show subtitles to be on"
        case "Hearing-impaired (SDH)": return "Set Show subtitles to Always"
        case "Use my subtitle size": return "Set styled subtitle rendering to As made"
        default: return nil
        }
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    @MainActor static func results(_ query: String) -> [Self] {
        let text = fold(query)
        guard !text.isEmpty else { return [] }
        let words = text.split(separator: " ")
        func rank(_ item: Self) -> Int {
            if item.label == text || item.label == words.joined() { return 0 }
            if item.label.hasPrefix(text) { return 1 }
            return item.label.contains(text) ? 2 : 3
        }
        return catalogue.filter { item in words.allSatisfy { item.index.contains(String($0)) } }
            .sorted { rank($0) < rank($1) }
    }

    @MainActor static let catalogue: [Self] = {
        var entries: [Self] = []
        func page(_ page: SettingPage, _ path: String, _ section: String?, _ labels: [String], _ aliases: String = "") {
            for title in labels {
                let breadcrumb = section.map { path.hasSuffix(" > " + $0) || $0 == title ? path : path + " > " + $0 } ?? path
                entries.append(Self(title, breadcrumb, .page(SettingRoute(page: page, section: section, setting: section == nil ? nil : title)), aliases))
            }
        }
        let general = "General", look = "Look and layout", sync = "Sync and data", library = "Library and tracking"
        page(.centre, sync, nil, ["Sync Centre"], "center management retry failed successful pending conflicts conflicting queue activity edits history outbox tracker jellyspace")
        entries += [
            Self("Personal profile", "Profile", .app(.profile), "name avatar picture photo"),
            Self("Refresh your diary", "Your diary", .root, "reload sync now"),
            Self("Statistics", "Your diary", .app(.statistics), "stats"),
            Self("Theme", look, .app(.appearance), "appearance colours colors twilight jade ocean native premiere amber rose dark light"),
            Self("Text size", look, .app(.textSize), "font system iphone scale accessibility dynamic type"),
            Self("Layout", look, .layout, "customise customize reorder reset hide show tabs home explore continue watching at the top"),
            Self("Auto-rotate carousel", "Layout > Home", .layout, "auto rotate rotation continue watching pause autoplay"),
            Self("Auto-rotate featured picks", "Layout > Explore", .layout, "auto rotate rotation carousel"),
            Self("Public ratings", library, .root, "library community scores tmdb imdb trakt"),
            Self("Hide spoilers", library, .root, "names stills episodes"),
            Self("Files & drives", library, .app(.files), "mapped folders disks storage"),
            Self("Trash", library, .app(.trash), "deleted restore"),
            Self("Watch history", "Shortcuts", .app(.history), "recent dates filters"),
            Self("Airing calendar", "Shortcuts", .app(.calendar), "upcoming catch up episodes"),
            Self("Connections", sync, .app(.connections), "tracker accounts sign in connect disconnect where your diary lives main tracker switch also kept in sync"),
            Self("Server backups", "Connections", .app(.backups), "restore"),
            Self("Cloudflare usage", "Connections", .app(.cloudflare), "server quota"),
            Self("Your server", "Connections", .app(.connections), "enable backups cloudflare usage"),
            Self("TMDB", "Connections > Keys", .app(.tmdb), "api token key"),
            Self("TheTVDB", "Connections > Keys", .app(.tvdb), "api key tvdb"),
            Self("All keys", "Connections", .app(.apis), "apis replace youtube jellyfin requesty model client id"),
            Self("Sync & backup", sync, .app(.syncBackup), "backups"),
            Self("Export diary", sync, .root, "backup json"),
            Self("Import diary", sync, .root, "restore backup json"),
            Self("Notifications", general, .app(.notifications), "alerts"),
            Self("Opens on", general, .root, "launch startup screen tab default"),
            Self("Language & region", general, .app(.languageRegion), "locale"),
            Self("Time zone", general, .root, "timezone"),
            Self("Reduce motion", general, .root, "animations accessibility"),
            Self("About and licenses", general, .app(.about), "version credits build"),
            Self("Sign out", general, .root, "log out logout")
        ]
        for row in HomeSection.allCases { entries.append(Self(row.title, "Layout > Home", .layout, "reorder hide")) }
        for row in ExploreRow.allCases { entries.append(Self(row.title, "Layout > Explore", .layout, "reorder hide")) }
        for tab in AppTab.allCases { entries.append(Self(tab.label, "Layout > Tabs", .layout, "reorder hide")) }
        page(.design, look, nil, ["Design Lab"], "redrawn original custom preset")
        page(.design, "Design Lab", "CineMind", ["Icon"], "ai assistant orb spark lens play original")
        page(.design, "Design Lab", "Feel", ["Haptics", "Rating badge", "Corners"], "vibration posters")
        for change in StudioChange.allCases {
            page(.area(change.area), "Design Lab > " + change.area.rawValue, change.section, [change.title])
        }
        page(.area(.home), "Design Lab > Home", "Recommended", ["Match"], "caption poster")
        page(.posters, look, nil, ["Posters"], "size reset")
        for section in ["Shelf cards", "List rows", "Small rows"] {
            page(.posters, "Posters", section, [section + " size"])
        }
        page(.posters, "Posters", "Grids", ["Posters across"], "columns size grid")
        page(.posters, "Posters", "On each poster", ["Rating", "Name under posters"], "caption titles")
        page(.language, "Language & region", "General", ["Language", "Region", "24-hour time"], "streaming clock am pm")
        page(.language, "Language & region", "Titles", ["Anime titles in English", "Ignore A, An, The"], "romaji sorting articles")
        page(.notifications, "Notifications", "Alerts", ["New episodes", "Releases"], "new seasons returns")
        page(.backup, "Sync & backup", "Backup", ["Automatic backups"], "schedule weekly daily monthly")
        page(.backup, "Sync & backup", "Sync", ["Background sync", "Confirm deletions"], "remove refresh")
        page(.backup, "Sync & backup", nil, ["Back up to Files", "Import from another app", "Connect Google Drive"], "daily backup letterboxd imdb tv time")
        page(.backup, "Sync & backup", "Where extras live", ["Google Drive", "On this iPhone"], "storage tags notes queue")
        for tracker in MainTracker.allCases {
            let path = "Connections > " + tracker.name
            page(.tracker(tracker), "Connections", nil, [tracker.name], "tracker sign in account connect disconnect key username")
            if MainTracker.offered.contains(tracker) { entries.append(Self("Main tracker", path, .app(.connections), "where your diary lives switch")) }
            if tracker != .trakt { page(.tracker(tracker), path, "Options", ["Source of truth", "Force Match", "Last sync report"], "tracker match sync") }
            // (While Trakt holds the diary its card is Sync, not a comparison.)
            page(.tracker(tracker), path, tracker == .trakt ? nil : "Compared with your diary", ["Compared with your diary"], "tracker check differences matches")
            page(.limits(tracker), path, nil, ["Account limits"], "quota rate requests")
            if tracker == .simkl {
                page(.tracker(tracker), path, "Options", ["Send my edits to Simkl"], "sync save activity")
                page(.tracker(tracker), path, "Not kept on Simkl", ["Not kept on Simkl"], "retry waiting")
                page(.tracker(tracker), path, "Check on Simkl", ["Check on Simkl"], "conflict")
            } else {
                if tracker == .trakt {
                    page(.tracker(tracker), path, "Options", ["Instant sync", "Pending requests", "Force sync"], "tracker queue")
                }
                if tracker != .trakt { page(.mirror(tracker), path, "Options", ["Send my edits to " + tracker.name], "tracker sync waiting retry") }
            }
        }
        page(.anime, "Connections", nil, ["AniList"], "anime tracker sign in account disconnect")
        page(.animeLimits, "Connections > AniList", nil, ["Account limits", "Entries on your list", "Sign out"], "requests quota disconnect")
        page(.anime, "Connections > AniList", "Options", ["Source of truth", "Send my notes", "Keep entries private", "Send my edits to AniList", "Force Match"], "sync tracker privacy save activity")
        page(.anime, "Connections > AniList", "Compared with your diary", ["Compared with your diary"], "check differences matches")
        page(.anime, "Connections > AniList", "Not kept on AniList", ["Not kept on AniList"], "waiting retry")
        page(.jelly, library, nil, ["JellySpace"], "jellyfin")
        page(.jelly, "JellySpace", "Account", ["Quick Connect", "Sign in with password", "Watching as", "Sign out"], "jellyfin profile")
        page(.jelly, "JellySpace", "Storage", ["Clear picture cache"], "jellyfin images")
        func jelly(_ destination: JellySettingsPage, _ section: String?, _ labels: [String], _ aliases: String = "") {
            page(.player(destination), "JellySpace > " + destination.title, section, labels, "jellyfin player " + aliases)
        }
        for destination in JellySettingsPage.allCases {
            page(.player(destination), "JellySpace", nil, [destination.title], "jellyfin player")
        }
        jelly(.home, nil, JellyHomeRow.allCases.map(\.title), "reorder hide recommendations")
        jelly(.home, nil, ["Dynamic recommendations", "Rows on the home", "Unwatched counts", "Watched ticks", "Titles"], "reorder recommended libraries")
        jelly(.libraries, "Libraries", ["Hidden libraries"], "show hide")
        jelly(.connection, "Servers", ["Add a server"], "switch multiple jellyfin find discover nearby wi-fi automatically")
        jelly(.connection, "Addresses", ["Away from home"], "remote address outside vpn https")
        jelly(.connection, "Streaming quality", ["On Wi-Fi", "On mobile data"], "bitrate transcode cellular lower")
        jelly(.connection, "Downloads", ["Downloads", "Download on mobile data", "Remove once watched"], "offline save storage")
        jelly(.preferences, "Audio", ["Default audio language", "Second choice"], "track fallback")
        jelly(.preferences, "Subtitles", ["Show subtitles", "Default subtitle language", "Second choice", "Hearing-impaired (SDH)"], "captions tracks fallback")
        jelly(.preferences, "Picture", ["Default aspect ratio"], "zoom fill")
        jelly(.preferences, "Remembering", ["Remember audio and subtitles", "Carry across a show's episodes", "Remember aspect ratio per show"])
        jelly(.preferences, "Privacy", ["Face ID lock", "Lock again"], "faceid biometric timeout")
        jelly(.playback, "Next episode", ["Play next episode", "Countdown", "Ask if still watching"], "autoplay auto play")
        jelly(.playback, "Watching", ["Resume where you stopped", "Rating at the start", "Rate at the end", "Time shown", "Seek previews", "Show battery level"], "time left total")
        jelly(.playback, "Buttons", ["Cast"], "chromecast google cast")
        jelly(.playback, "Buttons", ["AirPlay"], "air play")
        jelly(.skipping, "Intros, recaps and credits", ["Skip intros", "Skip recaps", "Skip credits", "Skip after", "Intro times from IntroDB"], "auto opening ending delay")
        jelly(.skipping, "Back and forward", ["Skip by"], "seek seconds rewind")
        jelly(.subtitles, "Text", ["Size", "Font", "Bold", "Colour", "Text opacity"], "captions color")
        jelly(.subtitles, "Edge", ["Outline", "Outline colour", "Shadow"], "color")
        jelly(.subtitles, "Background", ["Box behind the text", "Box opacity"])
        jelly(.subtitles, "Position", ["Height from the bottom", "Move up when the controls show"])
        jelly(.subtitles, "Styled subtitles (anime)", ["Styled subtitle rendering", "Use my subtitle size"], "ASS SSA draw them apply my size")
        jelly(.subtitles, "Picture subtitles (PGS)", ["Picture subtitle rendering"], "draw them rendering")
        jelly(.subtitles, "Timing", ["Remember the delay for each show", "Delay step"], "offset sync")
        jelly(.engines, "Default engine", ["Default engine"], "decoder mpv aetherengine auto")
        jelly(.engines, "AetherEngine", ["Upscaling", "Dialogue boost", "Night mode", "Volume boost"], "audio sound metalfx")
        jelly(.engines, "Picture enhancements", ["AI motion", "HDR boost", "Ambient glow"], "interpolation smooth frames sdr hdr ambilight")
        jelly(.engines, "mpv", ["Super resolution", "Smooth motion", "Use GPU for zoom", "Subtitles in the picture"], "decoder")
        jelly(.engines, "Videos", ["Forget videos set to an engine"], "reset")
        jelly(.gestures, "Gestures", ["Swipe horizontally to seek", "Swipe up or down", "Hold for 2× speed"], "seek speed brightness volume 2x")
        jelly(.requests, "Requests", ["Jellyseerr address", "API key"], "seerr")
        jelly(.musicDiary, "Music", ["Lyrics from LRCLIB"])
        jelly(.musicDiary, "Diary", ["Mark watched in diary"], "sync")
        jelly(.server, nil, ["Tasks", "Libraries", "Analytics", "Users", "Activity", "Now playing"], "administration admin running")
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }
    }()
}

extension EnvironmentValues {
    @Entry var settingsFocus: String? = nil
    @Entry var settingsMatchTitle: String? = nil
}

struct SettingDestination: View {
    @Environment(DiaryStore.self) private var store
    let route: SettingRoute
    @State private var arriving = true

    var body: some View {
        ScrollViewReader { proxy in
            destination
                .environment(\.settingsFocus, route.section)
                .environment(\.settingsMatchTitle, route.setting)
                // Centre once in the final viewport, after the search keyboard retracts.
                .ignoresSafeArea(arriving ? .keyboard : [], edges: .bottom)
                .background { PresentationArrival { arriving = false }.allowsHitTesting(false) }
                .task(id: route.section) {
                    guard let section = route.section else { return }
                    // Position during the push, while the viewport ignores the retracting keyboard.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo(section, anchor: .center) }
                }
        }
    }

    @ViewBuilder private var destination: some View {
        switch route.page {
        case .centre: SyncCentreView()
        case .design: DesignLabView()
        case .area(let area): DesignLabAreaView(area: area)
        case .posters: PosterSettingsView()
        case .player(let page): JellySettingsPageView(page: page)
        case .jelly: JellySpaceSettingsView()
        case .tracker(.trakt): TraktView(store: store)
        case .tracker(.simkl): SimklSettingsView()
        case .tracker(let tracker), .mirror(let tracker): ExternalProviderConnectionView(provider: tracker.provider)
        case .anime: AniListSettingsView()
        case .animeLimits: AniListLimitsView()
        case .limits(let tracker): ServiceLimitsView(tracker: tracker)
        case .backup: SyncBackupView()
        case .language: LanguageRegionView()
        case .notifications: NotificationsSettingsView()
        }
    }
}

struct SettingsMatches: View {
    @Environment(DiaryStore.self) private var store
    @AppStorage(ExtrasStorage.serverKey) private var server = false
    let query: String
    @Environment(AppRouter.self) private var router
    let dismissKeyboard: () -> Void
    let reveal: (String) -> Void

    var body: some View {
        let results = SettingMatch.results(query).filter { item in
            if case .page(let route) = item.target {
                switch route.page {
                case .tracker(let tracker) where route.section != nil || item.title != tracker.name:
                    return connected(tracker)
                case .mirror(let tracker), .limits(let tracker):
                    return connected(tracker)
                case .anime where route.section != nil, .animeLimits:
                    return AniListSyncAccount.shared.signedIn
                default: break
                }
            }
            if item.title == "Main tracker" {
                return MainTracker.offered.contains { item.path == "Connections > " + $0.name && connected($0) }
            }
            if item.target == .app(.backups) || item.target == .app(.cloudflare) { return server || store.isPreview }
            if item.title == "Automatic backups" { return ServerBackups.available(store) }
            if item.path.contains("Where extras live") { return store.phoneOnly }
            return true
        }
        if results.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            SettingsGroup(label: "Settings") {
                ForEach(results) { item in
                    if item.id != results.first?.id { SettingsDivider() }
                    link(item)
                }
            }.accessibilityIdentifier("settings-search-results")
        }
    }

    private func connected(_ tracker: MainTracker) -> Bool {
        tracker == .trakt ? store.traktSignedInOnPhone : store.providerSettings.config(for: tracker.provider).isAuthenticated
    }

    @ViewBuilder private func link(_ item: SettingMatch) -> some View {
        switch item.target {
        case .root: Button { reveal(item.title) } label: { row(item) }
        case .app(let page): Button { open(page) } label: { row(item) }
        case .layout: Button { open(CustomiseRoute(focus: item.layoutID)) } label: { row(item) }
        case .page(let route): Button { open(route) } label: { row(item) }
        }
    }

    private func open<Value: Hashable>(_ value: Value) {
        // The query stays; the keyboard goes before the page opens (KeyboardAway).
        let tab = router.selectedTab
        guard router.paths[tab]?.isEmpty != false else { return }
        router.push(value, tab: tab)
        dismissKeyboard()
    }

    private func row(_ item: SettingMatch) -> some View {
        HStack(spacing: 12) {
            SettingsTile(symbol: symbol(item))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                if let hint = item.requirement {
                    Text(hint).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                }
                Text(item.path.replacingOccurrences(of: " > ", with: " \u{203A} "))
                    .font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
            }
            Spacer()
            SettingsChevron()
        }.settingsRowFrame().contentShape(Rectangle()).accessibilityElement(children: .combine)
            .accessibilityIdentifier("setting-match-" + item.id)
    }
    private func symbol(_ item: SettingMatch) -> String {
        if item.path.contains("JellySpace") { return "play.rectangle.fill" }
        if item.path.contains("Connections") { return "link" }
        if item.path.contains("Sync") { return "arrow.triangle.2.circlepath" }
        if item.path.contains("Design Lab") { return "paintpalette.fill" }
        return "slider.horizontal.3"
    }
}
