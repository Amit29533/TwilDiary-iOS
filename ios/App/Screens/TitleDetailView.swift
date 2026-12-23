import SwiftUI
import UIKit
import TwilDiaryCore

struct TitleDetailView: View {
    let id: String
    var linkedSeason: Int? = nil
    var focusEpisodes = false
    var presentation: TitlePresentation? = nil
    @State private var pendingScrollTarget: String?
    /// The cover's trailer is showing (the cover under it is drawn blurred).
    @State private var trailerShowing = false
    @State private var contentHeight: CGFloat = 0
    @State private var choosingWatchDate = false
    /// The film's views, each with its date, to change one.
    @State private var showingViewDates = false
    @State private var didFocusEpisodes = false
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @AppStorage("hideSpoilers") private var hideSpoilers = true
    private enum EpisodeFilter { case all, watched, toWatch }
    @State private var episodeFilter = EpisodeFilter.all
    @State private var episodeGridPosition: String?
    @State private var episodeListStart: String?
    @State private var chosenSeason: Int?
    @State private var initializedEditor = false
    @State private var configuredSeason: Int?
    @FocusState private var notesFocused: Bool
    @State private var showOverview = false
    @State private var showNotes = false
    @State private var showAddToList = false
    /// A star burst from Mark watched each time a new watch is confirmed.
    @State private var markSparks = 0
    @Environment(\.dynamicTypeSize) private var watchTextSize
    /// A perfect 10 deserves its own little burst.
    @State private var perfectSparks = 0
    @State private var showLocation = false
    @State private var copiedLocation: String?
    @State private var notesField = VersionedField(value: "", version: nil)
    @State private var ratingField = VersionedField<Double?>(value: nil, version: nil)
    @State private var showRating = false
    @State private var showInformation = false
    @State private var showCineMind = false
    @State private var confirmRemoveHistory = false
    @State private var headerState = CompactHeaderState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resetConfirmation = false
    @State private var card: WatchCard?
    /// The card's height under its status row when last shown (for the placeholder while another
    /// season's card loads).
    @State private var cardHeight: CGFloat?
    @State private var cardRequest = UUID()
    @State private var cardError: String?
    @AppStorage("episodesGrid") private var episodesGrid = false
    /// A day you chose for new watches; nil is today, whenever "today" is.
    @State private var watchDate: Date?
    @State private var sliderDraft: Double?
    @State private var selectedEpisode: Episode?
    @State private var sheetEpisode: Episode?
    /// Which way the last swipe in the episode sheet went, so the next episode slides in from that side.
    @State private var episodeForward = true
    @State private var episodeDetails = SavedEpisodeDetailsController()
    @State private var revealedEpisodeIDs = Set<String>()
    @State private var preparingSeason = false
    @State private var seasonRequest = UUID()
    @State private var seasonLoadError: String?
    @State private var resolvedScores: [MDBListSyncEngine.SourceScore]?
    private var criticScores: [MDBListSyncEngine.SourceScore] { resolvedScores ?? [] }
    /// TMDB's score read for this page when the diary copy has none (Trakt-only titles).
    @State private var fetchedCommunity: Double?
    /// Companies, tags, status and age rating (TMDB), shown once loaded.
    @State private var extras: TitleExtras?
    @State private var confirmTrash = false
    @AppStorage("confirmDeletions") private var confirmDeletions = true
    /// Set to close the page (see `PageDismiss`).
    @State private var leaving = false
    /// How much of the page is built. It opens with what the screen shows; the sections further down
    /// follow just after the opening animation, so the tap answers at once.
    @State private var built = Built.top
    private enum Built: Int { case top, episodes, everything }
    private func shows(_ part: Built) -> Bool { focusEpisodes || built.rawValue >= part.rawValue }
    @State private var newTagText = ""
    var body: some View {
        Group {
            if let title = store.title(id) {
                GeometryReader { geometry in
                    ScrollViewReader { proxy in
                        detailPresentations(title: title, content: ScrollView {
                            VStack(alignment: .leading, spacing: Gap.section) {
                                header(title, coverStrip: TitleCover.strip(width: geometry.size.width, safeTop: geometry.safeAreaInsets.top)) {
                                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) {
                                        proxy.scrollTo("parental-guide", anchor: .center)
                                    }
                                }
                                // On your Jellyfin: play it here (hidden otherwise).
                                JellyPlayButton(title: title)
                                progressPanel(title).padding(.top, -8)
                                    .opacity(presentation?.returningToSearch == true ? 0 : 1)
                                    .transaction { if presentation?.returningToSearch == true { $0.disablesAnimations = true } }
                                // A film's tags are on the first screen; a show's come under its Up next card.
                                if let extras, !title.isSeries || shows(.episodes) { TitleTagsSection(keywords: extras.keywords, kind: title.isSeries ? .tv : .movie) }
                                if title.isSeries, shows(.episodes) { SeasonCardsSection(title: title) }
                                if title.isSeries, shows(.episodes) { episodeSection(title).id("episodes") }
                                if title.isSeries, let tmdbId = title.tmdbId, shows(.episodes) {
                                    // Every episode of the show in one chart (not just this season).
                                    SeriesRatingCard(show: tmdbId, imdbID: extras?.imdbId, titleID: title.id).id(tmdbId)
                                }
                                // Anime characters come from AniList and need no TMDB link; the cast row follows.
                                let animated = title.category.hasPrefix("anime") || title.genres.contains("Animation") || extras?.genres.contains(where: { $0.id == 16 }) == true
                                if animated, shows(.everything) {
                                    AnimeCharactersRow(title: title.name, year: title.year, movie: !title.isSeries, tmdbID: title.tmdbId, originalLanguage: extras?.originalLanguage,
                                                       seeAll: title.tmdbId.map { .cast(CatalogRoute(kind: title.isSeries ? .tv : .movie, id: $0), title: title.name, anime: true, year: title.year, originalLanguage: extras?.originalLanguage, voices: true) })
                                }
                                if let tmdbId = title.tmdbId, shows(.everything) {
                                    let route = CatalogRoute(kind: title.isSeries ? .tv : .movie, id: tmdbId)
                                    // Anime: Related (AniList) above More like this; characters are shown above already.
                                    CastAndRelated(route: route, sourceTitle: title.name, awardsIMDbID: extras?.imdbId,
                                                   relatedAnime: title.category.hasPrefix("anime") ? (title.year, !title.isSeries) : nil,
                                                   seeAll: .cast(route, title: title.name, anime: animated, year: title.year, originalLanguage: extras?.originalLanguage))
                                    if let extras { CompaniesSection(route: route, title: title.name, extras: extras, animated: animated) }
                                    InListsSection(route: route, title: title.name)
                                    RelatedCollectionsSection(route: route, title: title.name, anime: title.category.hasPrefix("anime"), genres: title.genres)
                                }
                                if shows(.everything) { ParentalGuideSection(extras: extras).id("parental-guide") }
                            }.padding(.horizontal, 16).padding(.bottom, 32)
                                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: extras == nil)
                                // The height only matters while the page scrolls itself to notes or files. Tracking it
                                // always rebuilt the whole page each time a lazy episode row first
                                // appeared, which stuttered the first scroll through a season.
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in if pendingScrollTarget != nil { contentHeight = height } }
                                .background(alignment: .top) {
                                    TitleArtworkBackdrop(path: ["again", "night", "severance"].contains(title.id) ? "scene:" + title.id : title.backdrop ?? title.poster, name: title.name, topExtension: geometry.safeAreaInsets.top, softened: trailerShowing)
                                }
                                .onPreferenceChange(TitleTrailerShowing.self) { showing in trailerShowing = showing }
                        }.scrollClipDisabled().scrollDismissesKeyboard(.interactively).diaryScreenBackground(path: title.backdrop ?? title.poster, name: title.name)
                            .onScrollPhaseChange { _, phase in
                                guard phase == .tracking || phase == .interacting else { return }
                                pendingScrollTarget = nil
                                if built != .everything { built = .everything }
                            }
                            .task {
                                guard built != .everything else { return }
                                try? await Task.sleep(for: .milliseconds(420))
                                if built == .top { built = .episodes }
                                try? await Task.sleep(for: .milliseconds(40))
                                built = .everything
                            }
                            .task(id: ScrollFocus(target: pendingScrollTarget, height: contentHeight, notes: showNotes, files: showLocation)) {
                                guard let target = pendingScrollTarget else { return }
                                await Task.yield()
                                guard !Task.isCancelled, pendingScrollTarget == target else { return }
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) {
                                    proxy.scrollTo(target, anchor: target == "notes-editor" ? .center : .top)
                                }
                            }
                            .onChange(of: showRating) { _, open in
                                guard open else { return }
                                pendingScrollTarget = nil
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
                                    proxy.scrollTo("rating-editor")
                                }
                            }
                            .onChange(of: notesFocused) { _, focused in if focused { pendingScrollTarget = nil } }
                            .toolbar(.visible, for: .navigationBar).navigationBarTitleDisplayMode(.inline)
                            .toolbarBackground(.hidden, for: .navigationBar)
                            .overlay(alignment: .top) { CompactHeaderBackdrop(state: headerState, topInset: geometry.safeAreaInsets.top) }
                            .toolbar {
                                ToolbarItem(placement: .principal) {
                                    CompactTitleNavigation(name: title.name, poster: title.poster, state: headerState, pageWidth: geometry.size.width)
                                }
                                // One ••• button (owner's design) holds every action; files moved here from the page.
                                ToolbarItem(placement: .topBarTrailing) {
                                    Menu {
                                        Button("Community", systemImage: "info.circle") { showInformation = true }.accessibilityIdentifier("title-information")
                                        Button("Ask CineMind", systemImage: "sparkle") { showCineMind = true }.accessibilityIdentifier("title-cinemind")
                                        // "Favourite" either way; the filled heart says it is one.
                                        Button("Favourite", systemImage: title.favorite ? "heart.fill" : "heart") {
                                            Haptics.play(.soft)
                                            Task { await store.patch(title, values: ["favorite": !title.favorite]) }
                                        }.disabled(store.writesBlocked).accessibilityIdentifier("title-favorite")
                                        Button(title.queued == true ? "Remove from Queue" : "Add to Queue", systemImage: title.queued == true ? "text.badge.minus" : "play.rectangle") { Task { await store.patch(title, values: ["queued": title.queued != true]) } }.disabled(store.writesBlocked)
                                        // Move to Trash does what Remove from watch history did (every watch off
                                        // the service), then takes the title out; there's no separate item.
                                        Button("Add to list", systemImage: "text.badge.plus") { showAddToList = true }
                                            .disabled(title.tmdbId == nil).accessibilityIdentifier("title-menu-add-to-list")
                                        Button("Notes", systemImage: "note.text") { showNotes = true }.accessibilityIdentifier("title-menu-notes")
                                        Button("File locations", systemImage: "folder") { showLocation = true }.accessibilityIdentifier("title-menu-files")
                                        Divider()
                                        Button("Move to Trash", systemImage: "trash", role: .destructive) { if confirmDeletions { confirmTrash = true } else { Task { if await store.trash(title) { leaving = true } } } }
                                            .disabled(store.writesBlocked).accessibilityIdentifier("title-menu-trash")
                                    } label: { TitleMoreButtonLabel() }.accessibilityLabel("More options for " + title.name).accessibilityIdentifier("title-more")
                                }
                            }
                            .task { if !initializedEditor { initializedEditor = true; watchDate = nil; notesField = VersionedField(value: title.notes, version: title.version); ratingField = VersionedField(value: title.score, version: title.version) } }
                            .task(id: season) {
                                if configuredSeason != season { configuredSeason = season; sliderDraft = nil }
                                await prepareSeason(title)
                                if focusEpisodes && !didFocusEpisodes && !Task.isCancelled {
                                    await Task.yield()
                                    didFocusEpisodes = true
                                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { proxy.scrollTo("episodes", anchor: .top) }
                                }
                                if hideSpoilers { await episodeDetails.loadMissingRuntimes(title, season: season, store: store) }
                                else { await revealSeason(title) }
                            }
                            .task(id: cardRevision(title)) { await loadCard(title) }
                        )
                    }
                }
            } else { ContentUnavailableView("Title unavailable", systemImage: "film") }
        }.dismisses(when: $leaving)
    }
    private func detailPresentations(title: MediaTitle, content: some View) -> some View {
        content
            // Native: the whole page (its scrolled header and toolbar too) is the dark artwork page;
            // the sheets below keep the phone's own appearance.
            .nativeArtworkPage()
            // Presented while an episode is chosen; swiping inside changes the episode, not the sheet.
            .sheet(isPresented: Binding(get: { selectedEpisode != nil }, set: { if !$0 { selectedEpisode = nil } })) {
                // The last episode stays while the sheet slides away, instead of an empty sheet.
                if let episode = selectedEpisode ?? sheetEpisode { episodeInformation(title, episode: episode) }
            }
            .onChange(of: selectedEpisode) { _, episode in if let episode { sheetEpisode = episode } }
            .sheet(isPresented: $choosingWatchDate) {
                // A film with a view logged without a date: the date can go on that view, or wait for the next.
                let undated = store.canChangeWatchDates ? movieViewings.first(where: { $0.watchedAt == nil }) : nil
                NavigationStack {
                    EdgeToEdgeScroll {
                        VStack(spacing: 12) {
                            DatePicker("Watch date", selection: Binding(get: { watchDate ?? store.now }, set: { day in watchDate = DiaryDate.calendar().isDate(day, inSameDayAs: store.now) ? nil : day }), in: ...store.now, displayedComponents: .date).datePickerStyle(.graphical)
                            if let undated {
                                Button { dateUndated(undated) } label: {
                                    Text("Date my view").font(.app(size: 16, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                                }.buttonStyle(.borderedProminent).disabled(store.writesBlocked).accessibilityIdentifier("watch-date-my-view")
                                Button { choosingWatchDate = false } label: {
                                    Text("Use for next watch").font(.app(size: 16, weight: .semibold)).frame(maxWidth: .infinity, minHeight: 44)
                                }.buttonStyle(.bordered).accessibilityIdentifier("watch-date-next")
                            }
                        }.padding(16)
                    }
                        .navigationTitle("Watch date").navigationBarTitleDisplayMode(.inline)
                        .toolbar { if undated == nil { ToolbarItem(placement: .confirmationAction) { Button("Done") { choosingWatchDate = false } } } }
                }.presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showingViewDates) { WatchDatesSheet(titleID: id, heading: "Views") }
            .sheet(isPresented: $showNotes) { notesSheet(title) }
            .sheet(isPresented: $showAddToList) { if title.tmdbId != nil { AddToListSheet(item: DiscoveryTools.item(title)) } }
            .sheet(isPresented: $showLocation) { locationsSheet(title) }
            .cineMind(isPresented: $showCineMind, title: title)
            .sheet(isPresented: $showInformation) {
                CommunityInformationSheet(name: title.name, artwork: title.backdrop ?? title.poster, identity: CommunityIdentity(kind: title.isSeries ? .tv : .movie, id: title.tmdbId))
            }
            .onChange(of: hideSpoilers) { _, hidden in if !hidden { Task { await revealSeason(title) } } }
            .onChange(of: store.sessionRevision) { _, _ in episodeDetails.reset(); revealedEpisodeIDs = []; selectedEpisode = nil }
            .task(id: title.tmdbId) {
                guard let id = title.tmdbId else { extras = nil; return }
                let route = CatalogRoute(kind: title.isSeries ? .tv : .movie, id: id)
                extras = TitleExtrasCache.cached(route)
                if let loaded = try? await TitleExtrasCache.load(store: store, route: route), !Task.isCancelled {
                    extras = loaded
                }
            }
            .task(id: title.id) {
                if !store.isPreview {
                    RecentlyViewed.record(RecentlyViewedTitle(name: title.name, poster: title.poster, libraryID: title.id, movie: !title.isSeries, tmdb: title.tmdbId))
                }
                resolvedScores = nil
                fetchedCommunity = nil
                guard let tmdbId = title.tmdbId else { extras = nil; return }
                let route = CatalogRoute(kind: title.isSeries ? .tv : .movie, id: tmdbId)
                let scores = await CriticScores.load(store: store, tmdbId: tmdbId, isSeries: title.isSeries)
                guard !Task.isCancelled else { return }
                resolvedScores = scores
                // No score in the diary or from MDBList: ask TMDB, so the community circle and box still show.
                if communityAverage(title) == nil, fetchedCommunity == nil {
                    if let token = TMDBDirect.token(store) { fetchedCommunity = await TMDBDirect.community(route, token: token) }
                    else if let browse = try? await store.browse(route), let score = browse.details.communityScore, score > 0 { fetchedCommunity = score }
                }
            }
            .onChange(of: title.version) { _, _ in
                guard initializedEditor else { return }
                notesField.observe(.init(value: title.notes, version: title.version))
                ratingField.observe(.init(value: title.score, version: title.version))
            }
            .alert("Remove every watch of \(title.name)?", isPresented: $confirmRemoveHistory) {
                Button("Remove", role: .destructive) { Task { await store.removeWatchHistory(title); await loadCard(title) } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(store.diaryFromService ? "They come off \(store.diaryService?.name ?? "Trakt") too. Your rating, notes and lists stay." : "Your rating, notes and lists stay.") }
            .alert("Move \(title.name) to Trash?", isPresented: $confirmTrash) {
                Button("Move to Trash", role: .destructive) { Task { if await store.trash(title) { leaving = true } } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It leaves your library. You can restore it from Trash.")
            }
            .alert(title.isSeries ? "Reset Season \(season) to Planned? Only this season’s watches will be removed. Earlier seasons stay saved. Undo is available." : "Reset progress to 0? Logged watches will be removed, with Undo available.", isPresented: $resetConfirmation) {
                Button("Reset to Planned", role: .destructive) { Task { await store.setSeasonStatus(title, season: season, status: "planned", watchedAt: watchInstant); await loadCard(title) } }
                Button("Cancel", role: .cancel) {}
            }
    }
    /// "My Note": Cancel discards the draft, Save keeps it and closes. A dirty draft can't be
    /// swiped away by accident.
    private func notesSheet(_ title: MediaTitle) -> some View {
        let count = notesField.draft.utf16.count
        return NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(title.name).font(.app(size: 15)).foregroundStyle(.secondary)
                DisclosureGroup("Collections") {
                    InlineFlowLayout {
                        ForEach(title.tags ?? [], id: \.self) { tag in
                            Button { Task { await store.patch(title, values: ["tags": (title.tags ?? []).filter { $0 != tag }]) } } label: {
                                Label(tag, systemImage: "xmark.circle").font(.caption)
                            }.buttonStyle(.plain).disabled(store.writesBlocked)
                        }
                    }
                    HStack {
                        TextField("Add collection tag", text: $newTagText).accessibilityIdentifier("title-new-tag")
                        Button("Add") {
                            let value = newTagText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !value.isEmpty, value.utf16.count <= 60, !(title.tags ?? []).contains(value), (title.tags ?? []).count < 20 else { return }
                            Task { if await store.patch(title, values: ["tags": (title.tags ?? []) + [value]]) { newTagText = "" } }
                        }.disabled(store.writesBlocked || newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.font(.subheadline).padding(.horizontal, 14)
                NotesEditor(text: $notesField.draft, accent: theme.accent)
                if notesField.conflict != nil {
                    fieldConflict("Notes changed elsewhere.", useSaved: { notesField.useSaved() }, keepDraft: { notesField.keepDraft() })
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
                .navigationTitle("My Note").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { notesField = VersionedField(value: title.notes, version: title.version); showNotes = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await saveNotes(); if !notesField.isDirty { showNotes = false } } }
                            .accessibilityLabel("Save notes")
                            .disabled(store.writesBlocked || !notesField.isDirty || notesField.submission == nil || count > 20_000)
                    }
                }
        // Notes and collections expand together on smaller devices.
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible).interactiveDismissDisabled(notesField.isDirty)
    }
    private func locationsSheet(_ title: MediaTitle) -> some View {
        TitleFileSheet(presented: $showLocation, hasPaths: !locations.isEmpty) {
            if locations.isEmpty {
                JellyfinLocationStatus(tmdb: title.tmdbId, movie: !title.isSeries)
            } else {
                Text(serverLabel).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityIdentifier("title-locations")
                ForEach(locations) { location in locationRow(location, title: title) }
            }
        }
    }
    private struct ScrollFocus: Equatable {
        let target: String?
        let height: CGFloat
        let notes: Bool
        let files: Bool
    }
    private func locationRow(_ location: FileLocation, title: MediaTitle) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                if location.deviceId == "jellyfin" { BrandLogo(service: .jellyfin, size: 16) }
                Text(location.driveLetter + " · " + (location.season.map { "Season \($0)" } ?? "Title folder")).font(.app(size: 13.6, weight: .semibold))
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Circle().frame(width: 5, height: 5)
                    Text(location.evidence == "present" ? "Available" : location.evidence == "unavailable" ? "Drive offline" : location.evidence == "missing" ? "Not available" : "Not confirmed")
                }.font(.app(size: 12.8)).foregroundStyle(Color(themed: location.evidence == "present" ? "#9edbc4" : "#e7ca90"))
            }
            Text(location.path).font(.app(size: 12, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                Text(location.fileCount.counted("file", "files") + " · \(location.deviceName)").font(.app(size: 12.8)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { UIPasteboard.general.string = location.path; copiedLocation = location.id } label: { DiaryIcon(name: copiedLocation == location.id ? "check" : "copy", size: 16).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).accessibilityLabel("Copy path for " + title.name).accessibilityValue(copiedLocation == location.id ? "Copied" : "Copy")
                    .accessibilityIdentifier("title-copy-location-" + location.id)
            }
        }.padding(.horizontal, 15).padding(.top, 15).padding(.bottom, 7)
            .background(theme.field, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(themed: "#ffffff0d")))
    }
    private func header(_ title: MediaTitle, coverStrip: CGFloat, onGuide: @escaping () -> Void) -> some View {
        TitleHero(name: title.name, poster: title.poster, backdrop: title.backdrop, genres: title.genres, year: title.year, category: title.categoryName, runtime: title.runtimeMinutes, series: title.isSeries, summary: title.overview, expanded: $showOverview, extras: extras, ratingsBelow: true, coverStrip: coverStrip, tmdbID: title.tmdbId, onNameScrolled: { headerState.update($0) }, onGuide: onGuide) {
            // The community circle already shows Trakt, or TMDB when Trakt is absent.
            RatingBoxes(scores: criticScores, tmdbFallback: title.communityScore ?? fetchedCommunity,
                        representedSource: communitySource(title),
                        loading: title.tmdbId != nil && resolvedScores == nil && CriticScores.canLoad(store))
        }
    }
    private func communitySource(_ title: MediaTitle) -> String? {
        guard communityAverage(title) != nil else { return nil }
        return criticScores.first(where: { RatingsStrip<EmptyView>.canonical($0.source) == "trakt" })
            .map { ($0.value ?? $0.score ?? 0) > 0 ? "trakt" : "tmdb" } ?? "tmdb"
    }
    private func communityAverage(_ title: MediaTitle) -> Double? {
        if let trakt = criticScores.first(where: { RatingsStrip<EmptyView>.canonical($0.source) == "trakt" }), let value = trakt.value ?? trakt.score, value > 0 {
            return value > 10 ? value / 10 : value
        }
        return title.communityScore.flatMap { $0 > 0 ? $0 : nil } ?? fetchedCommunity
    }
    private func progressPanel(_ title: MediaTitle) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            let status = Menu {
                Button(title.queued == true ? "Remove from Queue" : "Queue") { Task { await store.patch(title, values: ["queued": title.queued != true]) } }
                ForEach(["planned", "watching", "completed", "dropped"], id: \.self) { status in
                Button(status.capitalized) {
                    if status == "planned" && store.seasonStatus(title, season: season) != "planned" { resetConfirmation = true }
                    else { Task { await store.setSeasonStatus(title, season: season, status: status, watchedAt: watchInstant); await loadCard(title) } }
                }
                }
                Divider()
                Button("Watch date…", systemImage: "calendar") { choosingWatchDate = true }
                if store.canChangeWatchDates, !movieViewings.isEmpty {
                    Button("View dates…", systemImage: "calendar.badge.clock") { showingViewDates = true }
                }
            } label: {
                HStack(spacing: 8) {
                    if store.seasonStatus(title, season: season) == "watching" { Image(systemName: "play.fill").font(.app(size: 12)) }
                    else { Circle().fill(store.seasonStatus(title, season: season) == "completed" ? Color.mint : Color.secondary).frame(width: 8, height: 8) }
                    Text(store.seasonStatus(title, season: season).capitalized).font(.app(size: 15, weight: .bold))
                    DiaryIcon(name: "chevron-down", size: 15)
                }.foregroundStyle(HomeStyle.chipText).padding(.horizontal, 18).frame(minWidth: 156, minHeight: 44)
                    .background(HomeStyle.chip, in: Capsule())
            }.buttonStyle(.plain).disabled(store.writesBlocked).accessibilityIdentifier("title-watch-status")
            let remaining = Text(title.isSeries ? seriesTimeLeft(title) : movieViewings.isEmpty ? title.runtimeMinutes.map { "\(DiaryDate.duration($0)) left" } ?? "Movie" : "Movie")
                .font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).multilineTextAlignment(.trailing)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    status.fixedSize()
                    Spacer(minLength: 0)
                    remaining.fixedSize()
                }
                VStack(alignment: .leading, spacing: 8) {
                    status
                    remaining
                }
            }.padding(.bottom, 22)
            // A cached card paints on the first frame instead of a 290 pt placeholder swap.
            if let card = card ?? store.cachedCard(title, season: title.isSeries ? season : nil) {
                // Measured, so the placeholder another season shows while it loads keeps this room (it
                // was a set 290 pt: the episodes below jumped up or down, then back).
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Before the first episode: "Not started · 10 episodes" ("Episode 0 of 10" read oddly).
                        let notStarted = title.isSeries && displayedWatched == 0
                        // Quiet numbers (an unwatched title shouted "0" and a big blue "0%"); they roll when they change.
                        Text(!title.isSeries ? "\(movieViewings.count)" : notStarted ? "Not started" : "\(displayedWatched)").font(.app(size: 18, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                            .contentTransition(.numericText()).animation(.smooth, value: displayedWatched)
                        Text(!title.isSeries ? (movieViewings.count == 1 ? "view logged" : "views logged")
                             : notStarted ? "· \(card.progress.total) " + (card.progress.total == 1 ? "episode" : "episodes") : "of \(card.progress.total) watched").font(.app(size: 15, weight: .medium)).foregroundStyle(HomeStyle.secondary)
                        Spacer(minLength: 0)
                        Text("\(displayedPercent)%").font(.app(size: 15)).foregroundStyle(HomeStyle.secondary).monospacedDigit()
                            .contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth, value: displayedPercent)
                    }.frame(minHeight: 29).padding(.bottom, 14)
                        // A film's views: tap to see each one's date and change it.
                        .contentShape(Rectangle())
                        .onTapGesture { if !title.isSeries, !movieViewings.isEmpty, store.canChangeWatchDates { showingViewDates = true } }
                        .accessibilityAddTraits(!title.isSeries && !movieViewings.isEmpty && store.canChangeWatchDates ? .isButton : [])
                    if title.isSeries {
                        episodeSlider(title, card: card)
                    } else {
                        ProgressView(value: Double(percent), total: 100)
                            .accessibilityIdentifier("movie-progress")
                            .frame(height: 44)
                            .overlay {
                                EpisodeRangeInput(value: Double(percent) / 100, maximum: 1, enabled: !store.busy && store.canMutate, label: "Movie watched", valueText: percent > 0 ? "Watched" : "Not watched", identifier: "movie-watch-input", scope: title.id + ":movie", onChange: { _ in }, onCommit: { value in
                                    Task {
                                        if value < 1, let previous = card.previous { await store.removeLatest(title, expected: previous) }
                                        else if value >= 1, card.progress.watched == 0 { await store.recordViewing(title, watchedAt: watchInstant) }
                                        await loadCard(title)
                                    }
                                }, onCancel: {})
                            }
                    }
                    let wait = SeasonWait(airDays: episodes.map(\.airedOn), watched: card.progress.watched, today: EpisodeToday.day(store.now))
                    let stacked = watchTextSize.isAccessibilitySize || watchTextSize >= .xxLarge || TextScale.current > 1.1
                    let actions = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                    actions {
                        RatingCircles(mine: title.score, community: communityAverage(title), onRate: { openRating(title) }, onCommunity: { showInformation = true })
                        Button { Task {
                            var recorded = false
                            if title.isSeries, let next = card.next, let episode = episodes.first(where: { $0.id == next.id }) { recorded = await store.recordViewing(title, episode: episode, watchedAt: watchInstant) }
                            else if !title.isSeries { recorded = await store.recordViewing(title, rewatch: !movieViewings.isEmpty, watchedAt: watchInstant) }
                            if recorded { markSparks += 1 }
                            await loadCard(title)
                        } } label: {
                            Label(title.isSeries ? card.next.map { "Mark E\($0.number) watched" } ?? wait.button : movieViewings.isEmpty ? "Log a watch" : "Rewatch", systemImage: !title.isSeries && !movieViewings.isEmpty ? "arrow.counterclockwise" : title.isSeries && card.next == nil ? wait.symbol : "plus")
                                .font(.app(size: 15, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 10).frame(maxWidth: .infinity).frame(minHeight: 48)
                                // The label changes in place when a watch is logged, not with a jump.
                                .contentTransition(.interpolate)
                                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: title.isSeries ? card.next?.number ?? -1 : movieViewings.count)
                        }.modifier(StudioWatchButtonStyle()).disabled(store.writesBlocked || (title.isSeries && card.next == nil)).starBurst(trigger: markSparks)
                            .haptic(.success, trigger: markSparks).accessibilityIdentifier("mark-title-watch")
                    }.padding(.top, 4)
                    if let watchDate, DiaryDate.day(watchDate) != DiaryDate.day(store.now) {
                        Button { choosingWatchDate = true } label: {
                            HStack(spacing: 6) { DiaryIcon(name: "calendar-days", size: 14).foregroundStyle(theme.accent); Text("Logging as " + watchDate.formatted(.dateTime.day().month(.abbreviated).year())) }
                                .font(.app(size: 13)).foregroundStyle(Color(themed: "#c5c0cf")).frame(maxWidth: .infinity, minHeight: 36)
                        }.buttonStyle(.plain).accessibilityIdentifier("watch-date")
                    }
                    if showRating { ratingPanel(title).padding(.top, 10).padding(.bottom, 8).id("rating-editor") }
                    if let next = card.next, let episode = episodes.first(where: { $0.id == next.id }) { nextPreview(title, episode: episode).padding(.top, 12) }
                    else if title.isSeries { Text(seasonCanEdit(title) ? wait.line() : "Load the season to see what’s next.").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 12) }
                }.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in if height > 0 { cardHeight = height } }
            } else if let cardError {
                VStack(alignment: .leading, spacing: 12) {
                    if title.isSeries {
                        let progress = store.seasonProgress(title, season: season)
                        Text("\(progress.watched) of " + progress.total.counted("episode", "episodes") + " watched").font(.headline)
                        EpisodeProgressTrack(segments: EpisodeSegment.make(episodes: episodes, total: progress.total, watched: watched, nextID: nil), season: season).frame(height: 44)
                    }
                    RetryNotice(message: cardError) { Task { await loadCard(title) } }
                }.padding(.vertical, 12)
            } else { DiaryLoadingPlaceholder(height: cardHeight ?? (title.isSeries ? 290 : 160), label: "Loading watch progress") }
        }.padding(19)
            // Design: a 28 pt card in rgba(18 16 26 / .58) with a white 8 % hairline.
            .modifier(TitleProgressSurface())
            .overlay(RoundedRectangle(cornerRadius: 28).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline))
            .onAppear { if card == nil, let cached = store.cachedCard(title, season: title.isSeries ? season : nil) { card = cached } }
    }
    private func episodeSlider(_ title: MediaTitle, card: WatchCard) -> some View {
        let states = sliderDraft.map { draft in
            let change = SeasonAdjustment.change(episodes: episodes, watched: watched, count: Int(draft))
            return EpisodeSegment.make(episodes: episodes, total: card.progress.total, watched: watched.subtracting(change.remove.map(\.id)).union(change.add.map(\.id)), nextID: nil)
        }
            ?? EpisodeSegment.make(episodes: episodes, total: card.progress.total, watched: watched, nextID: card.next?.id)
        return ZStack {
            EpisodeProgressTrack(segments: states, season: season).accessibilityHidden(true).allowsHitTesting(false)
            if !episodes.isEmpty {
                EpisodeRangeInput(value: sliderDraft ?? Double(card.progress.watched), maximum: episodes.count, enabled: !store.busy && store.canMutate && seasonCanEdit(title), label: "Season \(season) episodes watched", valueText: "\(displayedWatched) of \(card.progress.total) episodes watched", identifier: "episode-progress", scope: title.id + ":season:\(season)", onChange: { sliderDraft = $0 }, onCommit: { count in
                    // Touched and let go where it was: nothing to save.
                    guard Int(count) != card.progress.watched else { sliderDraft = nil; return }
                    Task { await store.setSeasonProgress(title, season: season, count: Int(count), watchedAt: watchInstant); sliderDraft = nil; await loadCard(title) }
                }, onCancel: { sliderDraft = nil })
            }
        }.frame(height: 44)
    }
    private func nextPreview(_ title: MediaTitle, episode: Episode) -> some View {
        Button { toggleEpisode(title, episode: episode) } label: {
            HStack(spacing: 12) {
                // Design: 100 × 66 still (radius 12), "UP NEXT" 12 pt bold, the name 15 pt semibold, runtime top right.
                episodeArtwork(episode).frame(width: 100, height: 66).clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 3) { Text("UP NEXT").font(.app(size: 12, weight: .bold)).foregroundStyle(theme.accent); Text("\(episode.number) · \(episodeName(episode))").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(3).multilineTextAlignment(.leading) }
                Spacer(minLength: 0)
            }.overlay(alignment: .topTrailing) { if let runtime = episodeDetails.runtime(episode) { Text("\(runtime) min").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary) } }
                .padding(.vertical, 16).padding(.horizontal, 10).frame(minHeight: 98).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain).accessibilityLabel("Episode \(episode.number) details")
    }
    /// Episodes: heading with the count and season, All / To watch beside a list–grid switch,
    /// three episodes around what's next (a sideways row of cards in grid), then the full page.
    private func episodeSection(_ title: MediaTitle) -> some View {
        let seen = watched
        let dates = EpisodeWatchDates.latest(store, titleID: id)
        let nextID = card?.next?.id ?? episodes.first(where: { !seen.contains($0.id) && hasAired($0) })?.id
        let shown = inlineEpisodes(nextID: nextID, watched: seen)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Episodes").shelfHeading()
                if !episodes.isEmpty {
                    CountPill(count: episodes.count)
                }
                Spacer(minLength: 0)
            }
            HStack {
                seasonMenu
                Spacer(minLength: 0)
                StudioLayoutSwitch(grid: Binding(get: { episodesGrid }, set: { grid in
                    guard grid != episodesGrid else { return }
                    if grid { episodeGridPosition = shown.first?.id }
                    else { episodeListStart = episodeGridPosition }
                    episodesGrid = grid
                }), identifier: "episodes-layout", shelfIcon: true)
            }
            VStack(spacing: 8) {
                let toWatch = episodes.filter { !seen.contains($0.id) }.count
                NativeSegmentedControl(segments: [
                    NativeSegment(value: EpisodeFilter.all, title: "All \(episodes.count)", id: "episodes-filter-all"),
                    NativeSegment(value: EpisodeFilter.watched, title: "Watched \(episodes.count - toWatch)", id: "episodes-filter-watched", dimmed: toWatch == episodes.count),
                    NativeSegment(value: EpisodeFilter.toWatch, title: "To watch \(toWatch)", id: "episodes-filter-towatch", dimmed: toWatch == 0)
                ], selection: Binding(get: { episodeFilter }, set: { filter in
                    guard filter != episodeFilter else { return }
                    resetEpisodeAnchor()
                    episodeFilter = filter
                }))
            }
            if !seasonCanEdit(title), !preparingSeason, seasonLoadError == nil { Button("Load season episodes") { Task { await store.loadSeason(title, number: season); await loadCard(title) } }.buttonStyle(.glass).disabled(store.writesBlocked) }
            if let seasonLoadError { RetryNotice(message: seasonLoadError) { Task { await prepareSeason(title, force: true) } } }
            if seasonLoadError == nil, let episodeError = episodeDetails.error(for: season) { RetryNotice(message: episodeError) { Task { await revealSeason(title) } } }
            if episodesGrid {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(shown) { episode in
                            EpisodeGridCard(number: episode.number, name: episodeName(episode), artwork: episodeArtworkPath(episode, title: title), hidden: isHidden(episode),
                                            state: rowState(episode, watched: seen, dates: dates, nextID: nextID), airedOn: episode.airedOn, runtime: episodeDetails.runtime(episode),
                                            score: episodeScore(episode), onOpen: { toggleEpisode(title, episode: episode) }, onToggle: { toggleWatched(title, episode: episode) })
                                .frame(width: 260)
                        }
                    }.scrollTargetLayout()
                }.scrollIndicators(.hidden).scrollClipDisabled()
                    .scrollPosition(id: $episodeGridPosition, anchor: .leading)
                    // A new filter has its own leading episode, not the old pixel offset.
                    .id(episodeFilter)
                    .transition(.identity)
            } else {
                VStack(spacing: 9) {
                    ForEach(shown) { episode in
                        EpisodeCardRow(number: episode.number, name: episodeName(episode), artwork: episodeArtworkPath(episode, title: title), hidden: isHidden(episode),
                                       state: rowState(episode, watched: seen, dates: dates, nextID: nextID), runtime: episodeDetails.runtime(episode), score: episodeScore(episode),
                                       canToggle: !store.writesBlocked && (seen.contains(episode.id) || hasAired(episode)),
                                       onOpen: { toggleEpisode(title, episode: episode) }, onToggle: { toggleWatched(title, episode: episode) })
                    }
                }.transition(.identity)
            }
            if episodes.isEmpty {
                if preparingSeason { DiaryLoadingPlaceholder(label: "Loading season", layout: .list(rows: 3)) }
                else if seasonLoadError == nil { EpisodeListNote("No episodes yet") }
            }
            else if episodeFilter == .watched && shown.isEmpty { EpisodeListNote("None watched yet") }
            else if episodeFilter == .toWatch && shown.isEmpty { EpisodeListNote("All watched") }
            if !episodes.isEmpty {
                NavigationLink(value: ShowPageRoute.episodes(titleID: id, season: season)) {
                    HStack(spacing: 6) { Text(episodeFilter == .all ? "Show all \(episodes.count) episodes" : "View full season (\(episodes.count) episodes)"); DiaryIcon(name: "chevron-right", size: 14) }
                        .font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                        .frame(maxWidth: .infinity).frame(height: 48)
                        .pillSurface(border: HomeStyle.shortcutBorder)
                }.buttonStyle(.springPress).accessibilityIdentifier("title-all-episodes")
            }
        }
        .onChange(of: season) { resetEpisodeAnchor() }
        .onChange(of: nextID) { resetEpisodeAnchor() }
    }
    private func resetEpisodeAnchor() {
        episodeListStart = nil
        episodeGridPosition = nil
    }
    /// Three around what's next (one before, two from it); Unwatched shows the next three.
    /// A grid row shows more, as it scrolls sideways.
    private func inlineEpisodes(nextID: String?, watched seen: Set<String>) -> [Episode] {
        let unwatchedOnly = episodeFilter == .toWatch
        let pool = episodes.filter { episodeFilter == .all || seen.contains($0.id) == (episodeFilter == .watched) }
        let focus = nextID.flatMap { id in pool.firstIndex { $0.id == id } } ?? (unwatchedOnly ? 0 : nil)
        let start = episodesGrid ? nil : episodeListStart.flatMap { anchor in pool.firstIndex { $0.id == anchor } }
        let leading = unwatchedOnly || start != nil ? 0 : 1
        let window = EpisodeWindow(count: pool.count, focus: start ?? focus, leading: leading, trailing: episodesGrid ? 8 : 2 - leading)
        return Array(pool[window.shown])
    }
    private func rowState(_ episode: Episode, watched seen: Set<String>, dates: [String: Date], nextID: String?) -> EpisodeRowState {
        if seen.contains(episode.id) { return .watched(dates[episode.id]) }
        if episode.id == nextID { return .next }
        return hasAired(episode) ? .notWatched : .notAired
    }
    private func episodeArtworkPath(_ episode: Episode, title: MediaTitle) -> String? { episodeDetails.episodes[episode.id]?.artwork ?? episode.still ?? title.backdrop }
    private func episodeScore(_ episode: Episode) -> Double? { episodeDetails.episodes[episode.id]?.communityScore ?? episode.communityScore }
    private func toggleWatched(_ title: MediaTitle, episode: Episode) {
        Haptics.play(watched.contains(episode.id) ? .light : .success)
        Task {
            if watched.contains(episode.id) { await store.unwatchEpisode(episode) }
            else { await store.recordViewing(title, episode: episode, watchedAt: watchInstant) }
            await loadCard(title)
        }
    }
    private var seasonMenu: some View {
        Menu {
            Picker("Season", selection: Binding(get: { season }, set: { chosenSeason = $0 })) {
                ForEach(seasonNumbers, id: \.self) { number in Text(number == 0 ? "Specials" : "Season \(number)").tag(number) }
            }
        } label: {
            // A pill like the filters; the chevron only shows when there is another season to pick.
            HStack(spacing: 8) {
                Text(season == 0 ? "Specials" : "Season \(season)").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                if seasonNumbers.count > 1 { DiaryIcon(name: "chevron-down", size: 13).foregroundStyle(HomeStyle.secondary) }
            }.padding(.horizontal, 18).frame(height: 44)
                .pillSurface(border: HomeStyle.dateChipBorder)
                .frame(minHeight: 44).contentShape(Capsule())
        }.disabled(seasonNumbers.count < 2).accessibilityLabel("Season").accessibilityValue(season == 0 ? "Specials" : "Season \(season)").accessibilityIdentifier("title-season")
    }
    @ViewBuilder private func episodeArtwork(_ episode: Episode) -> some View {
        if isHidden(episode) { Color(themed: "#211d2d").overlay { DiaryIcon(name: "eye-off", size: 23).foregroundStyle(.secondary) } }
        else { Artwork(path: episodeDetails.episodes[episode.id]?.artwork ?? episode.still ?? store.title(id)?.backdrop, title: String(episode.number), plainPlaceholder: true) }
    }
    private func isHidden(_ episode: Episode) -> Bool { hideSpoilers && !watched.contains(episode.id) && !revealedEpisodeIDs.contains(episode.id) }
    private func episodeName(_ episode: Episode) -> String {
        if isHidden(episode) { return "A story for later" }
        let name = episodeDetails.episodes[episode.id]?.name ?? episode.name
        return name.isEmpty ? "Episode \(episode.number)" : name
    }
    private func episodeSummary(_ episode: Episode) -> String { let text = episodeDetails.episodes[episode.id]?.overview ?? episode.overview; return text.isEmpty ? "No episode summary available." : text }
    private func hasAired(_ episode: Episode) -> Bool { episode.airedOn.map { SeasonAdjustment.validDay($0) && $0 <= EpisodeToday.day(store.now) } ?? false }
    private func seasonCanEdit(_ title: MediaTitle) -> Bool {
        guard !episodes.isEmpty else { return false }
        guard let manifest = title.seasons?.first(where: { $0.number == season }) else { return title.tmdbId == nil }
        return manifest.expectedEpisodes.map { $0 == episodes.count } ?? (manifest.metadataLoadedAt != nil)
    }
    private func toggleEpisode(_ title: MediaTitle, episode: Episode) {
        // Revealing a spoiler changes only the fixed-size thumbnail and caption.
        // Long synopses live in a sheet, never inside a scrolling grid row.
        if isHidden(episode) { revealedEpisodeIDs.insert(episode.id) }
        else { selectedEpisode = episode }
        if episodeDetails.episodes[episode.id] == nil { Task { await revealSeason(title) } }
    }
    private func episodeInformation(_ title: MediaTitle, episode: Episode) -> some View {
        EpisodeInfoSheet(title: title, season: season, episodes: episodes, episode: episode,
                         page: { item in
                             .init(name: episodeName(item), summary: episodeSummary(item), artwork: episodeArtworkPath(item, title: title),
                                   hidden: isHidden(item), runtime: episodeDetails.runtime(item), tmdbScore: episodeScore(item),
                                   traktScore: title.tmdbId.flatMap { TraktTitleReads.cachedRatings(show: $0, season: season)[item.number] },
                                   watched: watched.contains(item.id), loading: episodeDetails.isLoading(season),
                                   error: episodeDetails.error(for: season), retry: { Task { await revealSeason(title) } })
                         },
                         onToggleWatched: { toggleWatched(title, episode: $0) },
                         onNeighbour: { showNeighbour(of: episode, forward: $0, title: title) },
                         onNote: { selectedEpisode = nil; showNotes = true },
                         onClose: { selectedEpisode = nil })
            .presentationDetents([.large]).presentationDragIndicator(.visible)
    }
    /// The next or previous episode of this season in the open sheet. Swiping to it is a deliberate
    /// choice, so a spoiler-hidden one is revealed, as tapping it would.
    private func showNeighbour(of episode: Episode, forward: Bool, title: MediaTitle) {
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }), episodes.indices.contains(index + (forward ? 1 : -1)) else { return }
        let next = episodes[index + (forward ? 1 : -1)]
        revealedEpisodeIDs.insert(next.id)
        if episodeDetails.episodes[next.id] == nil { Task { await revealSeason(title) } }
        episodeForward = forward
        // The sheet has already slid to it; animating this too re-animated the whole page behind.
        selectedEpisode = next
    }
    private func prepareSeason(_ title: MediaTitle, force: Bool = false) async {
        if store.isPreview && !store.canMutate { return }
        let request = UUID(), selected = season
        seasonRequest = request; seasonLoadError = nil
        guard force || SeasonMetadata.needsPreparation(title: title, workspace: scope, season: selected, now: store.now) else { preparingSeason = false; return }
        preparingSeason = true; defer { if seasonRequest == request { preparingSeason = false } }
        do { try await store.prepareSavedSeason(title, number: selected, force: force) }
        catch is CancellationError { }
        catch { if seasonRequest == request, selected == season, !Task.isCancelled { seasonLoadError = FriendlyError.message(error) } }
    }
    private func revealSeason(_ title: MediaTitle) async {
        let selected = season
        await episodeDetails.load(selected) { try await store.revealedSeason(title, number: selected) }
    }
    private var movieViewings: [WatchEvent] { scope.activeEvents.filter { $0.titleId == id && $0.episodeId == nil }.sorted { ($0.recordedAt, $0.id) > ($1.recordedAt, $1.id) } }
    private var displayedWatched: Int { sliderDraft.map(Int.init) ?? card?.progress.watched ?? 0 }
    private var watchInstant: Date { WatchDateEditor.instant(watchDate ?? store.now, now: store.now) }
    /// The day chosen goes on the view logged without a date (the sheet closes; the pending date clears).
    private func dateUndated(_ event: WatchEvent) {
        let day = watchInstant
        choosingWatchDate = false
        watchDate = nil
        Task { await store.changeWatchDate(event, to: day) }
    }
    private var displayedPercent: Int { guard let total = card?.progress.total, total > 0 else { return 0 }; return Int((Double(displayedWatched) / Double(total) * 100).rounded()) }
    private func ratingPanel(_ title: MediaTitle) -> some View {
        VStack(spacing: 12) {
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 7) { DiaryIcon(name: "star", size: 16); Text("Your rating") }.foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(ratingField.draft.map { $0.formatted(.number.precision(.fractionLength(0...1))) } ?? "Not rated").monospacedDigit()
                    .contentTransition(.numericText(value: ratingField.draft ?? 0)).animation(Motion.press, value: ratingField.draft)
                    .starBurst(trigger: perfectSparks)
                if ratingField.draft != nil { Button("Clear") { Task { await saveRating(value: nil) } }.accessibilityLabel("Clear your rating") }
                else { Button("Rate 7") { Task { await saveRating(value: 7) } } }
            }.font(.app(size: 14)).frame(minHeight: 32)
            HStack(spacing: 10) {
                Text("1").foregroundStyle(.secondary)
                Slider(value: Binding(get: { ratingField.draft ?? 7 }, set: { ratingField.draft = $0 }), in: 1...10, step: 1) { editing in
                    if !editing { Task { await saveRating(value: ratingField.draft) } }
                }.haptic(.selection, trigger: ratingField.draft).accessibilityLabel("Your rating out of 10").accessibilityIdentifier("title-rating-slider")
                Text("10").foregroundStyle(.secondary)
            }.font(.app(size: 12))
            if ratingField.conflict != nil {
                fieldConflict("Your rating changed elsewhere.", useSaved: { ratingField.useSaved() }, keepDraft: { ratingField.keepDraft() })
            }
            if ratingField.isDirty && ratingField.submission != nil {
                Button("Save rating") { Task { await saveRating(value: ratingField.draft) } }
            }
        }.disabled(store.writesBlocked || !store.canMutate).accessibilityElement(children: .contain).accessibilityIdentifier("title-rating-panel")
    }
    private func saveRating(value: Double?) async {
        if value == 10 { perfectSparks += 1 }
        // Whole numbers only, everywhere: Trakt, MDBList and WeTrakr keep 1–10 whole ratings (a half
        // star on a 5-star scale is one whole point), so the diary and every service always agree.
        ratingField.draft = value.map { min(10, max(1, $0.rounded())) }
        guard let current = store.title(id) else { return }
        ratingField.observe(.init(value: current.score, version: current.version))
        guard let submitted = ratingField.submission else { return }
        let acknowledged = await store.patch(current, values: ["score": submitted.value as Any? ?? NSNull()], expectedVersion: submitted.version)
        guard let saved = store.title(id) else { return }
        let snapshot = VersionedField<Double?>.Snapshot(value: saved.score, version: saved.version)
        if acknowledged { ratingField.acknowledge(submitted, latest: snapshot) }
        else { ratingField.observe(snapshot) }
    }
    private func openRating(_ title: MediaTitle) {
        ratingField.observe(.init(value: title.score, version: title.version))
        showRating.toggle()
    }
    private func saveNotes() async {
        guard let current = store.title(id), notesField.draft.utf16.count <= 20_000 else { return }
        notesField.observe(.init(value: current.notes, version: current.version))
        guard let submitted = notesField.submission else { return }
        let acknowledged = await store.patch(current, values: ["notes": submitted.value], expectedVersion: submitted.version)
        guard let saved = store.title(id) else { return }
        let snapshot = VersionedField<String>.Snapshot(value: saved.notes, version: saved.version)
        if acknowledged { notesField.acknowledge(submitted, latest: snapshot) }
        else { notesField.observe(snapshot) }
    }
    private func fieldConflict(_ message: String, useSaved: @escaping () -> Void, keepDraft: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message + " Your draft is kept. Choose which version to use before saving.").font(.footnote).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack { Button("Use saved", action: useSaved); Button("Keep my draft", action: keepDraft) }
                VStack(alignment: .leading) { Button("Use saved", action: useSaved); Button("Keep my draft", action: keepDraft) }
            }.buttonStyle(.glass).buttonBorderShape(.capsule)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private struct CardRevision: Hashable {
        let season: Int
        let events: [WatchEvent]
        let episodes: [Episode]
        let seasons: [Season]
    }
    /// This title's rows only. `season` is read many times per body pass; it no
    /// longer scans every episode and watch in the diary each time.
    private var scope: Workspace { store.titleScope(id) }
    /// Both worked out once until the diary changes: the page asks for the season about forty times a
    /// draw, and each time went through every episode and watch of the show (a long anime's thousands).
    private var seasonNumbers: [Int] { store.memoized("title.seasons|" + id) { EpisodeSelection.seasons(in: scope, titleID: id) } }
    private var season: Int {
        if let chosenSeason { return chosenSeason }
        let today = EpisodeToday.day(store.now)
        return store.memoized("title.season|\(id)|\(linkedSeason.map(String.init) ?? "-")|" + today) {
            EpisodeSelection.preferredSeason(in: scope, titleID: id, today: today, linkedSeason: linkedSeason)
        }
    }
    private func cardRevision(_ title: MediaTitle) -> CardRevision {
        CardRevision(season: season, events: scope.events.filter { $0.titleId == id }, episodes: episodes, seasons: title.seasons ?? [])
    }
    private var episodes: [Episode] { store.episodesForSeason(id, season: season) }
    private var watched: Set<String> { store.watchedEpisodeIDs(id) }
    private var locations: [FileLocation] { scope.locations.filter { $0.titleId == id } }
    private var serverLabel: String { ServerAvailability.label(locations) }
    private var percent: Int { guard let card, card.progress.total > 0 else { return 0 }; return Int((Double(card.progress.watched) / Double(card.progress.total) * 100).rounded()) }
    /// A show's time left. Without it (no episode length in the diary, or the season's episode list not
    /// all in), the show's episode length times the episodes left, marked "~" as a guess ("Time unknown"
    /// showed while the page said "Latest ep 55 min").
    private func seriesTimeLeft(_ title: MediaTitle) -> String {
        if let minutes = remaining(title) { return "\(DiaryDate.duration(minutes)) left" }
        let progress = store.seasonProgress(title, season: season)
        let left = progress.total - progress.watched
        if left > 0, let each = [title.runtimeMinutes, extras?.latestEpisodeMinutes].compactMap({ $0 }).first(where: { $0 > 0 }) {
            return "~\(DiaryDate.duration(each * left)) left"
        }
        return "Time unknown"
    }
    private func remaining(_ title: MediaTitle) -> Int? { title.isSeries ? store.seasonProgress(title, season: season).remainingMinutes : title.runtimeMinutes.map { card?.progress.watched == 1 ? 0 : $0 } }
    private func loadCard(_ title: MediaTitle) async {
        let request = UUID(), requestedSeason = season
        cardRequest = request
        cardError = nil
        if let cached = store.cachedCard(title, season: title.isSeries ? requestedSeason : nil) { card = cached }
        else if title.isSeries && card?.season?.number != requestedSeason { card = nil }
        do {
            let loaded = try await store.card(title, season: title.isSeries ? requestedSeason : nil)
            guard cardRequest == request, requestedSeason == season, !Task.isCancelled else { return }
            card = loaded
        } catch is CancellationError { }
        catch { if cardRequest == request, !Task.isCancelled { cardError = FriendlyError.message(error) } }
    }
}

/// The Notes sheet's editor. It keeps its own focus: a page's FocusState does not reach
/// into a sheet, so the page could never show this Done button.
/// The notes text box with its count; also used by Glance's TitleNotesSheet.
struct NotesEditor: View {
    @Binding var text: String
    let accent: Color
    @FocusState private var focused: Bool
    var body: some View {
        let count = text.utf16.count
        VStack(alignment: .leading, spacing: 12) {
            TextEditor(text: $text).scrollContentBackground(.hidden).padding(10).frame(height: 150)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty { Text("Add your personal note…").foregroundStyle(.tertiary).padding(.horizontal, 15).padding(.vertical, 18).allowsHitTesting(false) }
                }
                .focused($focused).accessibilityIdentifier("title-notes").accessibilityLabel("Title notes")
            HStack {
                if count > 20_000 { Text("Keep notes within 20,000 characters.").foregroundStyle(.orange) }
                Spacer(minLength: 0)
                Text("\(count.formatted())/20,000").monospacedDigit().foregroundStyle(.secondary)
                if focused {
                    Button("Done") { focused = false }.font(.app(size: 15, weight: .semibold)).tint(accent)
                        .frame(minHeight: 44).padding(.leading, 8).accessibilityIdentifier("notes-keyboard-done")
                }
            }.font(.caption)
        }
    }
}


/// The title page's progress card: Liquid Glass in Native, the original translucent dark elsewhere.
private struct TitleProgressSurface: ViewModifier {
    func body(content: Content) -> some View {
        if ThemeStore.current.native {
            content.nativeCard(radius: 28)
        } else {
            content.background(Color(red: 18 / 255, green: 16 / 255, blue: 26 / 255).opacity(0.58), in: RoundedRectangle(cornerRadius: 28))
        }
    }
}
