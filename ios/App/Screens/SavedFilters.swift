import Foundation
import Observation
import SwiftUI
import TwilDiaryCore

/// A Library filter saved under a name ("Anime · Watching · Rated 8+"): a shelf on Home, one tap
/// from the titles it finds. Kept on this iPhone.
struct SavedFilter: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    /// LibraryCategory's raw value ("All", "Movies", "Shows", "Anime").
    var category: String
    var status: String
    var genres: [String]
    var tag: String
    var drive: String
    var favorites: Bool
    var minScore: Int?
    var sort: String

    /// Its Library query (the same one the Library runs).
    @MainActor func query(store: DiaryStore) -> LibraryQuery {
        var query = LibraryQuery()
        let picked = LibraryCategory(rawValue: category) ?? .all
        query.category = picked == .movies ? "movie" : picked == .shows ? "show" : picked == .anime ? "anime" : "all"
        query.tag = tag
        query.status = ["queue", "jellyfin"].contains(status) ? "all" : status
        query.queued = status == "queue"
        query.genres = Set(genres)
        query.favorites = favorites
        query.jellyfin = status == "jellyfin"
        query.jellyfinTitles = status == "jellyfin" ? JellyfinShelf.shared.titleIDs(diary: store.activeTitles) : []
        query.disk = Self.diskKey(drive)
        query.minScore = minScore.flatMap { $0 > 0 ? Double($0) : nil }
        query.sort = LibraryQuery.Sort(rawValue: sort) ?? .added
        query.ignoreArticles = UserDefaults.standard.bool(forKey: "ignoreTitleArticles")
        return query
    }
    /// The Library's drive key: "mapped", "unmapped", a Jellyfin set, or "drive:E:".
    static func diskKey(_ drive: String) -> String {
        drive.isEmpty ? "all" : ["mapped", "unmapped"].contains(drive) || drive.hasPrefix("[") || drive.hasPrefix("drive:") ? drive : "drive:" + drive.uppercased()
    }
}

/// Your saved filters, in the order you saved them.
@MainActor @Observable final class SavedFilters {
    static let shared = SavedFilters()
    nonisolated private static let key = "library.savedFilters"
    private(set) var all: [SavedFilter] = SavedFilters.load() {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: Self.key) }
    }
    nonisolated private static func load() -> [SavedFilter] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedFilter].self, from: $0) } ?? []
    }
    /// Read again (a backup's were put back).
    func reload() { all = Self.load() }
    func add(_ filter: SavedFilter) { all.append(filter) }
    func rename(_ id: String, to name: String) {
        let kept = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty, let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].name = kept
    }
    func remove(_ id: String) { all.removeAll { $0.id == id } }
}

/// Home: one shelf per saved filter. › opens the Library with that filter; ••• renames or removes it.
struct HomeSavedShelves: View {
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    private let saved = SavedFilters.shared
    @State private var renaming: SavedFilter?
    @State private var newName = ""
    /// Each shelf's titles, worked out in the background when the diary or the shelves change.
    @State private var found: [String: [MediaTitle]] = [:]
    @PosterSizing private var posterSize
    @AppStorage("publicRatingSource") private var ratingSource = PublicRatingSource.tmdb
    @AppStorage("ignoreTitleArticles") private var ignoreArticles = false

    private var shelfKey: String {
        let filters = saved.all.map { $0.id + $0.name + $0.sort }.joined(separator: ",")
        return "\(store.homeWorkspaceRevision)|\(ratingSource.rawValue)|\(ignoreArticles)|" + filters
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            ForEach(saved.all) { filter in shelf(filter) }
        }
        .task(id: shelfKey) {
            guard ratingSource != .tmdb, !saved.all.isEmpty else { return }
            let snapshot = store.workspace
            let queries = saved.all.map { $0.query(store: store) }
            let titles = await Task.detached(priority: .utility) {
                var seen = Set<String>()
                return queries.flatMap { query -> [MediaTitle] in
                    let matches = query.titles(in: snapshot)
                    return query.sort == .score ? matches : Array(matches.prefix(12))
                }.filter { seen.insert($0.id).inserted }
            }.value
            guard !Task.isCancelled else { return }
            await store.loadPublicRatings(titles, source: ratingSource)
        }
        .task(id: shelfKey + "|\(ratingSource == .tmdb ? 0 : store.communityRatings.revision)") { await load() }
        .alert("Rename shelf", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let renaming { saved.rename(renaming.id, to: newName) } }
            Button("Cancel", role: .cancel) { }
        }
    }

    private func load() async {
        let snapshot = store.workspace
        let queries = saved.all.map { ($0.id, $0.query(store: store)) }
        let source = ratingSource
        let ratings = store.communityRatings.source == source ? store.communityRatings.entries : [:]
        let result = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: queries.map { id, query in
                let matches = query.titles(in: snapshot) { title in
                    CommunityScore.value(tmdb: title.communityScore, trakt: ratings[title.id], source: source)
                }
                return (id, Array(matches.prefix(12)))
            })
        }.value
        guard !Task.isCancelled else { return }
        found = result
    }
    private func shelf(_ filter: SavedFilter) -> some View {
        let titles = found[filter.id] ?? []
        return VStack(alignment: .leading, spacing: 16) {
            HomeSectionHeader(title: filter.name) {
                Menu {
                    Button("Rename", systemImage: "pencil") { newName = filter.name; renaming = filter }
                    Button("Remove from Home", systemImage: "trash", role: .destructive) { withAnimation(.snappy) { saved.remove(filter.id) } }
                } label: { HomeRoundIcon(system: "ellipsis") }
                    .accessibilityLabel("Shelf options").accessibilityIdentifier("saved-shelf-menu-" + filter.id)
                Button { router.librarySaved(filter) } label: { HomeRoundIcon() }.buttonStyle(SectionMoreStyle())
                    .accessibilityLabel("Open in Library").accessibilityIdentifier("saved-shelf-open-" + filter.id)
            }
            if titles.isEmpty && found[filter.id] == nil {
                Color.clear.frame(height: posterSize.homeWidth * 1.5 + 62)
            } else if titles.isEmpty {
                Text("Nothing matches this shelf right now.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .cardSurface(20)
                    .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(titles.prefix(12)) { title in
                            CardLink(value: title.id) {
                                HomePoster(artwork: title.poster, name: title.name, subtitle: subtitle(title), score: store.publicScore(title, source: ratingSource))
                            }.buttonStyle(.springPress).accessibilityIdentifier("saved-shelf-title-" + title.id).shelfTransition()
                        }
                    }.scrollTargetLayout()
                }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden).scrollClipDisabled()
            }
        }.accessibilityIdentifier("saved-shelf-" + filter.id)
    }

    /// "Rated 9", or the kind and year.
    private func subtitle(_ title: MediaTitle) -> String {
        if let score = title.score { return "Rated \(Int(score.rounded()))" }
        return ([title.isSeries ? title.categoryName : "Movie"] + [title.year.map(String.init)].compactMap { $0 }).joined(separator: " · ")
    }
}
