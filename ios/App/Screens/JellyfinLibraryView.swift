import SwiftUI
import TwilDiaryCore

/// "Jellyfin": every movie and show in the Jellyfin libraries Sync now reads, as posters, with
/// filters for the diary (not in it, in it) and for drives, like Files & drives. A title in the
/// diary opens its page; one that isn't opens its TMDB page, where it can be added.
/// The list last read at home is saved (JellyfinShelf), so away from home the page still shows it.
struct JellyfinLibraryView: View {
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @State private var shelf = JellyfinShelf.shared
    @State private var loaded = false
    @State private var loading = false
    @State private var failure: String?
    @State private var show = Show.all
    @State private var drive: String?
    enum Show: String, CaseIterable { case all = "All", missing = "Not in your diary", saved = "In your diary" }
    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 10) {
                if loading && entries.isEmpty { DiaryLoadingPlaceholder(label: "Reading Jellyfin", layout: .list(rows: 4)) }
                else if let failure, entries.isEmpty { RetryNotice(message: failure) { Task { await load() } } }
                else { content }
            }.padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 152)
        }.diaryScreenBackground().navigationTitle("Jellyfin").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
            // Once per visit (coming back from a title page doesn't read Jellyfin again).
            .task { if !loaded { loaded = true; await load() } }
            .refreshable { await load() }
    }
    /// The saved list, matched against the diary as it is now.
    private var entries: [JellyfinEntry] { JellyfinShelf.matched(shelf.entries, diary: store.activeTitles) }
    @ViewBuilder private var content: some View {
        Text(summary)
            .font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).accessibilityIdentifier("jellyfin-library-summary")
        if let failure, let at = shelf.savedAt {
            // Away from home: the saved list stays, and says how old it is.
            Text("Jellyfin can’t be reached, so this is the list from \(at.formatted(.relative(presentation: .named))). It updates when you’re home.")
                .font(.app(size: 12)).foregroundStyle(.secondary).accessibilityIdentifier("jellyfin-library-saved")
                .accessibilityHint(failure)
        }
        chipRow {
            ForEach(Show.allCases, id: \.self) { option in
                chip(option.rawValue + " " + count(option).formatted(), on: show == option, id: "jellyfin-show-" + String(describing: option)) { show = option }
            }
        }
        // Drives, as Files & drives groups them; they combine with the diary filter above.
        chipRow {
            chip("All drives", on: drive == nil, id: "jellyfin-drive-all") { drive = nil }
            ForEach(drives, id: \.self) { item in
                chip(Self.driveLabel(item.name) + " · " + item.count.formatted(), on: drive == item.name, id: "jellyfin-drive-" + item.name) { drive = drive == item.name ? nil : item.name }
            }
        }
        let items = shown
        if items.isEmpty { Text("Nothing here with these filters.").font(.app(size: 13)).foregroundStyle(.secondary).padding(.top, 8) }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 3), spacing: 14) {
            ForEach(items) { entry in JellyfinEntryCard(entry: entry) }
        }
    }
    private var summary: String {
        let excluded = shelf.personal > 0 ? "\nExcluded separately · " + shelf.personal.counted("personal item", "personal items") : ""
        return "Showing \(shown.count) of \(entries.count) on Jellyfin · \(shown.filter { $0.diaryID != nil }.count) in diary" + excluded
    }
    struct DriveCount: Hashable { let name: String; let count: Int }
    /// Drives read as they do in Library and Home ("E: Toshiba (4TB)"); others by letter or path.
    static func driveLabel(_ name: String) -> String {
        HomeDiskShortcut.all.first { $0.key == "drive:" + name }?.label ?? name
    }
    /// Every drive stays listed; its count follows the diary filter, so it matches what shows.
    private var drives: [DriveCount] {
        Set(entries.map(\.drive)).sorted().map { name in
            DriveCount(name: name, count: entries.filter { $0.drive == name && matches($0, show: show, drive: nil) }.count)
        }
    }
    private func count(_ option: Show) -> Int { entries.filter { matches($0, show: option, drive: drive) }.count }
    private func matches(_ entry: JellyfinEntry, show option: Show, drive: String?) -> Bool {
        (drive == nil || entry.drive == drive)
            && (option == .all || (option == .saved) == (entry.diaryID != nil))
    }
    private var shown: [JellyfinEntry] {
        return entries.filter { matches($0, show: show, drive: drive) }
    }
    private func chipRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal) { HStack(spacing: 8) { content() } }.scrollIndicators(.hidden)
    }
    private func chip(_ text: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.app(size: 13, weight: .semibold)).foregroundStyle(on ? theme.ink : HomeStyle.primary)
                .padding(.horizontal, 12).frame(minHeight: 44).background(on ? Studio.actionFill : HomeStyle.round, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? theme.accent.opacity(0.5) : Color.primary.opacity(0.12)))
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier(id)
    }
    /// At home, Jellyfin itself (and the server gets the list if it changed); away, the server's
    /// copy when another device read Jellyfin since, with a note that it's a saved list.
    private func load() async {
        loading = true; failure = nil
        defer { loading = false }
        do { try await shelf.refresh(store: store) } catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
        if let drive, !shelf.entries.contains(where: { $0.drive == drive }) { self.drive = nil }
    }
}

/// A Jellyfin title as a poster card (the Jellyfin page, and Library's Jellyfin chip): a title in
/// the diary opens its page, one that isn't opens its TMDB page, where it can be added.
struct JellyfinEntryCard: View {
    @State private var matching = false
    let entry: JellyfinEntry
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let label = VStack(alignment: .leading, spacing: 0) {
            Color.clear.posterAspect()
                .overlay { poster(entry) }
                .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner))).posterArtwork().overlay(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)).strokeBorder(HomeStyle.outline(0.1)))
                .overlay(alignment: .topLeading) {
                    if entry.diaryID != nil {
                        Text("In diary").font(.app(size: 12, weight: .semibold)).foregroundStyle(theme.ink)
                            .padding(.horizontal, 8).frame(minHeight: 24).background(Studio.actionFill, in: Capsule()).padding(6)
                    }
                }
            Text(entry.name).posterTitle()
            PosterYearAndKind(year: entry.year, kind: category)
        }.multilineTextAlignment(.leading).accessibilityElement(children: .combine)
        if let id = entry.diaryID {
            CardLink(value: id) { label }.buttonStyle(.springPress).accessibilityIdentifier("jellyfin-item-" + entry.id)
                .contextMenu {
                    if entry.tmdb == nil {
                        Button("Remove diary match", systemImage: "link.badge.minus") {
                            JellyfinShelf.shared.link(entry, to: nil, save: !store.isPreview)
                        }
                    }
                }
        } else if let tmdb = entry.tmdb {
            CardLink(value: CatalogRoute(kind: entry.movie ? .movie : .tv, id: tmdb)) { label }.buttonStyle(.springPress).accessibilityIdentifier("jellyfin-item-" + entry.id)
        } else {
            Button { matching = true } label: {
                label.overlay(alignment: .topLeading) {
                    Image(systemName: "link.badge.plus").padding(7).background(.black.opacity(0.8), in: Circle()).foregroundStyle(.white).padding(6)
                }
            }.buttonStyle(.springPress).accessibilityIdentifier("jellyfin-item-" + entry.id)
                .accessibilityHint("View server details or match to your diary")
                .sheet(isPresented: $matching) { JellyfinMatchSheet(entry: entry) }
        }
    }
    /// Jellyfin's own poster (saved on this iPhone); the diary's while it loads or when there is none.
    private var category: String {
        if let id = entry.diaryID, let title = store.title(id) { return title.categoryName }
        if entry.anime { return entry.movie ? "Anime movie" : "Anime" }
        return entry.movie ? "Movie" : "Show"
    }

    @ViewBuilder private func poster(_ entry: JellyfinEntry) -> some View {
        let fallback = Artwork(path: entry.diaryID.flatMap { store.title($0)?.poster }, title: entry.name, initialsOnly: false)
        if let url = entry.poster { JellyfinPoster(url: url) { fallback } } else { fallback }
    }
}

/// A Jellyfin poster from JellyfinPosterCache: shown at once when it's in memory, otherwise the
/// fallback until the saved (or, at home, downloaded) copy arrives.
struct JellyfinPoster<Fallback: View>: View {
    let url: URL
    @ViewBuilder let fallback: () -> Fallback
    @State private var loaded: JellyLoadedPicture?
    var body: some View {
        if let image = loaded?.image(for: url) ?? JellyfinPosterCache.shared.resident(url) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            fallback().task(id: url) { loaded = await JellyLoadedPicture(url) }
        }
    }
}

/// As tall as what's in it: at half height one file left most of the sheet empty (owner's screenshot).
struct TitleFileSheet<Rows: View>: View {
    @Binding var presented: Bool
    @ViewBuilder let rows: () -> Rows
    @Environment(AppRouter.self) private var router
    @State private var content: CGFloat = 146
    /// The title bar over it.
    @State private var chrome: CGFloat = 70

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    rows()
                    Button("All files & drives →") {
                        presented = false
                        router.push(AppDestination.files, tab: router.selectedTab)
                    }.font(.app(size: 14, weight: .semibold)).frame(minHeight: 48)
                        .accessibilityIdentifier("title-all-files")
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { content = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .ignoresSafeArea(.container, edges: .bottom)
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { chrome = $0 }
            .navigationTitle("File locations").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { presented = false } } }
        }.presentationDetents([.height(min(max(content, 90) + chrome - SheetFit.foot, SheetFit.maxHeight))])
            .presentationDragIndicator(.visible)
    }
}

/// "In your Jellyfin" on any title page, from the Jellyfin list this iPhone keeps (read from
/// Jellyfin, or the server's copy when Jellyfin isn't reachable), matched by TMDB id and type.
/// Shows before the title is in your diary, and right after you add it, without a new sync;
/// the next sync then saves the folder to the title for good.
struct JellyfinLocationStatus: View {
    let tmdb: Int?
    let movie: Bool
    @Environment(DiaryStore.self) private var store
    @State private var checking = true
    @State private var failed = false
    @State private var attempt = 0
    private var matched: Bool {
        guard let tmdb else { return false }
        return JellyfinShelf.shared.entries.contains { $0.tmdb == tmdb && $0.movie == movie }
    }

    var body: some View {
        Group {
            if matched {
                JellyfinPresenceRow(tmdb: tmdb, movie: movie)
            } else if tmdb == nil {
                Text("No mapped files")
            } else if checking {
                ProgressView("Checking Jellyfin…")
            } else if failed {
                if JellyfinSettings.configured {
                    Button("Retry Jellyfin check") { attempt += 1 }
                } else {
                    Text("Jellyfin not connected")
                }
            } else {
                Text("No Jellyfin match")
            }
        }.font(.app(size: 15))
            .task(id: attempt) {
                guard tmdb != nil, !matched else { return }
                checking = true
                defer { checking = false }
                let shelf = JellyfinShelf.shared
                if store.isPreview || (shelf.savedAt.map { Date.now.timeIntervalSince($0) < 600 } ?? false) {
                    failed = !store.isPreview && !JellyfinSettings.configured
                    return
                }
                do { try await shelf.refresh(store: store); failed = false }
                catch { failed = true }
            }
    }
}

struct JellyfinPresenceRow: View {
    let tmdb: Int?
    let movie: Bool
    @Environment(DiaryStore.self) private var store
    private var entries: [JellyfinEntry] {
        guard let tmdb else { return [] }
        return JellyfinShelf.shared.entries.filter { $0.tmdb == tmdb && $0.movie == movie }
    }
    var body: some View {
        Group {
            if let entry = entries.first {
                HStack(spacing: 12) {
                    BrandLogo(service: .jellyfin, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("In your Jellyfin").font(.app(size: 15, weight: .semibold)).foregroundStyle(Color(themed: "#f3f0f7"))
                        Text(Self.place(entry)).font(.app(size: 13)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 14).padding(.vertical, 12)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.outline(0.1)))
                    .accessibilityElement(children: .combine).accessibilityIdentifier("title-jellyfin-presence")
            }
        }
        // Keeps the list current (at most every ten minutes; quiet when Jellyfin is out of reach).
        .task { await JellyfinShelf.shared.refreshQuietly(store: store) }
    }
    /// "E: · Shows/Frieren": the drive, then the last two folders of the path.
    static func place(_ entry: JellyfinEntry) -> String {
        let parts = entry.path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
        let tail = parts.suffix(2).joined(separator: "/")
        let drive = entry.drive.trimmingCharacters(in: .whitespaces)
        return [drive.isEmpty ? nil : drive, tail.isEmpty ? nil : tail].compactMap { $0 }.joined(separator: " · ")
    }
}

extension JellyfinEntry {
    func matchRank(name candidate: String, year candidateYear: Int?) -> Int {
        guard name.localizedCaseInsensitiveCompare(candidate) == .orderedSame else { return 2 }
        return year != nil && year == candidateYear ? 0 : 1
    }
}

private struct JellyfinMatchSheet: View {
    let entry: JellyfinEntry
    @Environment(DiaryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router
    @State private var query = ""
    @State private var changed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(entry.name).font(.headline)
                    if let year = entry.year { Text(String(year)) }
                    Text(entry.path).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    if JellySpace.client != nil {
                        Button("Open in JellySpace") {
                            dismiss()
                            router.push(JellyDetailRoute(id: entry.id, name: entry.name), tab: router.selectedTab)
                        }
                    }
                } header: { Text(entry.movie ? "Movie" : "Series") }
                Section {
                    let titles = store.activeTitles.filter {
                        $0.isSeries != entry.movie && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
                    }.sorted {
                        let left = entry.matchRank(name: $0.name, year: $0.year)
                        let right = entry.matchRank(name: $1.name, year: $1.year)
                        return left == right ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : left < right
                    }
                    if titles.isEmpty { Text("No matching diary titles").foregroundStyle(.secondary) }
                    ForEach(titles, id: \.id) { title in
                        Button {
                            if JellyfinShelf.shared.link(entry, to: title, save: !store.isPreview) {
                                store.offerMatchUndo(entry, titleID: title.id)
                                dismiss()
                            }
                            else { changed = true }
                        } label: {
                            HStack { Text(title.name).foregroundStyle(Studio.actionText); Spacer(); if let year = title.year { Text(String(year)).monospacedDigit().foregroundStyle(Color(uiColor: .label)).fixedSize() } }
                        }.accessibilityIdentifier("jellyfin-candidate-" + title.id)
                    }
                } header: { Text("Match to your diary") } footer: {
                    Text("Saved on this device. Touch and hold the matched poster in Jellyfin to remove the match.")
                }
            }
            .searchable(text: $query, prompt: "Find a diary title")
            .navigationTitle("Match to diary").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Jellyfin changed. Reopen this item to try again.", isPresented: $changed) {
                Button("OK") { dismiss() }
            }
        }
    }
}
