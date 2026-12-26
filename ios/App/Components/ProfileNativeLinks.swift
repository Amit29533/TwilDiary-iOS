import SwiftUI
import TwilDiaryCore

enum ProfileDeepLink: Equatable {
    case character(Int), voice(Int), anime(Int), person(Int)
    static func parse(_ url: URL) -> Self? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if ["anilist.co", "www.anilist.co"].contains(host), parts.count >= 2,
           let id = Int(parts[1]), id > 0 {
            switch parts[0] { case "character": return .character(id); case "staff": return .voice(id); case "anime": return .anime(id); default: return nil }
        }
        if ["themoviedb.org", "www.themoviedb.org"].contains(host), parts.count >= 2, parts[0] == "person",
           let id = Int(parts[1].split(separator: "-").first ?? ""), id > 0 { return .person(id) }
        return nil
    }
}

struct ProfileNativeLinks: ViewModifier {
    let kind: Favourite.Kind
    let ref: Int
    var sameVoice: Int? = nil
    var samePerson: Int? = nil
    @Environment(DiaryStore.self) private var store
    @Environment(AppRouter.self) private var router
    @State private var lookup: Task<Void, Never>?
    @State private var failure: String?
    @State private var resolving = false
    @State private var generation = UUID()
    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            // A link to this very page (its own AniList or TMDB page) opens the website instead.
            guard let target = ProfileDeepLink.parse(url), !isThisPage(target) else { lookup?.cancel(); resolving = false; return .systemAction }
            open(target); return .handled
        }).onDisappear { lookup?.cancel(); resolving = false }
            .overlay(alignment: .bottom) {
                if resolving {
                    HStack(spacing: 8) { ProgressView(); Text("Opening title…").font(.subheadline) }
                        .padding(12).background(.black.opacity(0.9), in: Capsule()).padding(.bottom, 16)
                        .accessibilityIdentifier("profile-opening-link")
                }
            }
            .alert("Unable to open link", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) { failure = nil }
            } message: { Text(failure ?? "") }
    }
    private func isThisPage(_ target: ProfileDeepLink) -> Bool {
        switch target {
        case .character(let id): kind == .character && ref == id
        case .voice(let id): (kind == .voice && ref == id) || sameVoice == id
        case .person(let id): (kind == .cast && ref == id) || samePerson == id
        case .anime: false
        }
    }
    private func open(_ target: ProfileDeepLink) {
        lookup?.cancel(); failure = nil; resolving = false; generation = UUID()
        let tab = router.selectedTab, depth = router.paths[router.selectedTab]?.count ?? 0, session = store.sessionRevision
        switch target {
        case .character(let id): if kind != .character || ref != id { router.push(CharacterRoute(id: id), tab: tab) }
        case .voice(let id): if (kind != .voice || ref != id) && sameVoice != id { router.push(VoiceActorRoute(id: id), tab: tab) }
        case .person(let id): if (kind != .cast || ref != id) && samePerson != id { router.push(PersonRoute(id: id), tab: tab) }
        case .anime(let id):
            lookup?.cancel(); failure = nil
            resolving = true
            let request = generation
            lookup = Task {
                defer { if generation == request { resolving = false } }
                do {
                    let appearance = try await media(id)
                    let found = try await store.animeNavigation.title(appearance, service: store)
                    try Task.checkCancellation()
                    guard store.sessionRevision == session, router.selectedTab == tab, (router.paths[tab]?.count ?? 0) == depth else { return }
                    switch found.destination {
                    case .saved(let title)?:
                        guard let saved = store.title(title), saved.deletedAt == nil else { throw APIError.message("This title is no longer available in your library.") }
                        router.openTitle(title, tab: tab)
                    case .catalog(let route)?: router.push(route, tab: tab)
                    case nil:
                        guard !found.page.library.isEmpty || !found.page.online.isEmpty else { throw APIError.message("No matching title was found.") }
                        router.push(appearance, tab: tab)
                    }
                } catch is CancellationError { }
                catch { if !Task.isCancelled { failure = FriendlyError.message(error) } }
            }
        }
    }
    private func media(_ id: Int) async throws -> AniAppearance {
        #if DEBUG
        if store.isPreview {
            guard let appearance = AniListPreview.detail(2).appearances.first(where: { $0.id == id }) else { throw APIError.message("No fixture for this anime link.") }
            return appearance
        }
        #endif
        return try await AniListClient.shared.media(id)
    }
}

/// Matches public credits conservatively; never treats Planned or a disk copy as a watch.
enum ProfileWatchMatching {
    static func titles(_ appearances: [AniAppearance], workspace: Workspace, confirmed: [Int: CatalogRoute] = [:]) -> [MediaTitle] {
        let watched = Set(workspace.activeEvents.map(\.titleId))
        var seen = Set<String>()
        return appearances.compactMap { item in
            let matches: [MediaTitle]
            if let route = confirmed[item.id] {
                matches = workspace.activeTitles.filter { $0.tmdbId == route.id && $0.isSeries == (route.kind == .tv) }
            } else { matches = AnimeTitleMatching.saved(workspace.activeTitles, names: item.names, year: item.year, kind: item.kind) }
            guard matches.count == 1, let title = matches.first, watched.contains(title.id), seen.insert(title.id).inserted else { return nil }
            return title
        }
    }
}

/// What you've watched of theirs; the page leaves it out when that's nothing.
struct ProfileWatchedShelf: View {
    @PosterSizing private var posterSize
    let titles: [MediaTitle]
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Watched").shelfHeading()
            ProfileShelf {
                ForEach(titles) { title in
                    CardLink(value: title.id) {
                        if typeSize.isAccessibilitySize {
                            ProfileMediaRow(image: title.poster, name: title.name, score: title.communityScore, provider: "TMDB")
                        } else {
                            VStack(alignment: .leading, spacing: 0) {
                                Artwork(path: title.poster, title: title.name).frame(width: posterSize.shelf, height: posterSize.shelfHeight)
                                    .clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                                    .overlay(alignment: Studio.badgeCorner(.topLeading)) { if let score = title.communityScore, score > 0 { PosterScoreBadge(score: score) } }
                                PosterCaption(name: title.name, detail: title.year.map(String.init) ?? " ")
                            }.frame(width: posterSize.shelf).foregroundStyle(.primary).shelfTransition()
                        }
                    }.buttonStyle(.springPress).accessibilityIdentifier("profile-watched-" + title.id)
                }
            }
        }
    }
}

/// Reads which TMDB title each anime is, for the Watched shelf's exact matches (the page holds them: the shelf isn't
/// there until something matches).
private struct ProfileAnimeMatches: ViewModifier {
    let appearances: [AniAppearance]
    @Binding var confirmed: [Int: CatalogRoute]
    @Environment(DiaryStore.self) private var store
    func body(content: Content) -> some View {
        content.task(id: appearances.map { String($0.id) }.joined(separator: ",") + store.sessionRevision.uuidString) {
            var routes: [Int: CatalogRoute] = [:]
            for item in appearances {
                if let route = await AniListClient.shared.tmdbTitle(item.id) { routes[item.id] = route }
                guard !Task.isCancelled else { return }
            }
            confirmed = routes
        }
    }
}
extension View {
    func confirmsAnime(_ appearances: [AniAppearance], in confirmed: Binding<[Int: CatalogRoute]>) -> some View { modifier(ProfileAnimeMatches(appearances: appearances, confirmed: confirmed)) }
}
