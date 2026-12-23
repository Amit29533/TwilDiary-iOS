import Foundation
import TwilDiaryCore

extension DiaryStore {
    func searchDiary(_ query: String, page: Int = 1, onPeople: (([SearchPerson]) -> Void)? = nil) async throws -> DiarySearchPage {
        guard DiarySearchTools.ready(query), (1...500).contains(page) else { throw APIError.message("Enter a title or IMDb ID (2–200 characters)") }
        #if DEBUG
        if isPreview {
            if ProcessInfo.processInfo.arguments.contains("--ui-search-regression"), query == "Animation sample" {
                let items = page == 1
                    ? [CatalogItem(id: 901001, mediaType: .movie, name: "Sample anime film", isAnime: true),
                       CatalogItem(id: 901002, mediaType: .tv, name: "Sample western animation", isAnime: false)]
                    : [CatalogItem(id: 901003, mediaType: .tv, name: "Sample anime show", isAnime: true)]
                return DiarySearchPage(library: [], online: items, page: page, totalPages: 2)
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-anime-navigation"), query == "Frieren: Beyond Journey’s End" {
                return DiarySearchPage(library: [], online: [CatalogItem(id: 209867, mediaType: .tv, name: query, year: 2023)], page: 1, totalPages: 1)
            }
            if ProcessInfo.processInfo.arguments.contains("--ui-anime-navigation"), query.hasPrefix("Rascal Does Not Dream") {
                let film = query.contains("Knapsack")
                let item = CatalogItem(id: film ? 910001 : 910002, mediaType: film ? .movie : .tv, name: query, year: film ? 2023 : 2025)
                return DiarySearchPage(library: workspace.activeTitles.prefix(1).map(SearchLibraryTitle.init), online: [item], page: 1, totalPages: 1)
            }
            let result = PreviewCatalog.page(query: query, page: page)
            return DiarySearchPage(library: [], online: result.items, page: result.page, totalPages: result.totalPages)
        }
        #endif
        // TMDB from the phone with your key; which results are already yours comes from the diary on the phone.
        if let token = TMDBDirect.token(self) {
            do {
                let found = try await SearchBrowseRead.retry {
                    try await TMDBDirect.search(DiarySearchTools.normalize(query), page: page, token: token, onPeople: onPeople)
                }
                var library: [SearchLibraryTitle] = [], online: [CatalogItem] = []
                var seen = Set<String>()
                for item in found.items {
                    if let id = libraryIdentity(item), let title = self.title(id) {
                        if seen.insert(title.id).inserted { library.append(SearchLibraryTitle(title, matchedName: item.name)) }
                    } else { online.append(item) }
                }
                return DiarySearchPage(library: library, online: online, page: found.page, totalPages: found.totalPages)
            } catch let error where SearchBrowseRead.isTransportError(error) && ExtrasStorage.server { }
        }
        return try await read(CatalogTools.apiPath("/api/search", query: ["q": query, "scope": "online", "page": String(page)]))
    }
    func browse(_ route: CatalogRoute) async throws -> CatalogBrowse {
        #if DEBUG
        if isPreview {
            let value = PreviewCatalog.browse(route)
            let saved = workspace.titles.first { $0.tmdbId == route.id && $0.isSeries == (route.kind == .tv) }
            return CatalogBrowse(details: value.details, libraryTitle: saved.map { CatalogBrowse.Saved(id: $0.id, trashed: $0.deletedAt != nil) })
        }
        #endif
        // TMDB from the phone with your key; whether it's already in your diary comes from the diary on the phone.
        if let token = TMDBDirect.token(self), let details = try? await TMDBDirect.details(route, token: token) {
            let saved = workspace.titles.first { $0.tmdbId == route.id && $0.isSeries == (route.kind == .tv) }
            // No server: a title in the phone's Trash isn't in the diary; its page says so (Restore).
            let trashed = saved == nil ? phoneTrashed(route) : nil
            return CatalogBrowse(details: details, libraryTitle: saved.map { CatalogBrowse.Saved(id: $0.id, trashed: $0.deletedAt != nil) }
                                    ?? trashed.map { CatalogBrowse.Saved(id: $0.id, trashed: true) })
        }
        return try await read(CatalogTools.apiPath("/api/metadata/browse", query: ["type": route.kind.rawValue, "id": String(route.id)]))
    }
    func cast(_ route: CatalogRoute) async throws -> CastResponse {
        #if DEBUG
        if isPreview {
            if ProcessInfo.processInfo.arguments.contains("--ui-slow-metadata") { try await Task.sleep(for: .milliseconds(700)) }
            if ProcessInfo.processInfo.arguments.contains("--ui-anime-navigation") {
                return try JSONDecoder().decode(CastResponse.self, from: Data(#"{"cast":[{"id":700001,"name":"Kana Ichinose","character":"Fern"}],"stale":false}"#.utf8))
            }
            return PreviewCatalog.cast
        }
        #endif
        // TMDB from the phone with your key; the diary server is the backup.
        if let token = TMDBDirect.token(self), let direct = try? await TMDBDirect.cast(route, token: token) { return direct }
        return try await read(CatalogTools.apiPath("/api/metadata/cast", query: ["type": route.kind.rawValue, "id": String(route.id)]))
    }
    func fullCredits(_ route: CatalogRoute) async throws -> FullTitleCredits {
        #if DEBUG
        if isPreview {
            let previewCast = try await cast(route).cast.map { person in
                FullTitleCredits.Person(id: person.id, name: person.name, profilePath: person.profilePath,
                                        roles: person.character.isEmpty ? [] : [person.character])
            }
            return FullTitleCredits(cast: previewCast, crew: [])
        }
        #endif
        if let token = TMDBDirect.token(self) {
            do { return try await TMDBDirect.fullCredits(route, token: token) }
            catch { try Task.checkCancellation() }
        }
        return try await read(CatalogTools.apiPath("/api/metadata/credits", query: ["type": route.kind.rawValue, "id": String(route.id)]))
    }
    func related(_ route: CatalogRoute) async throws -> RelatedResponse {
        #if DEBUG
        if isPreview {
            if ProcessInfo.processInfo.arguments.contains("--ui-slow-metadata") { try await Task.sleep(for: .milliseconds(700)) }
            return PreviewCatalog.related
        }
        #endif
        if let token = TMDBDirect.token(self), let direct = try? await TMDBDirect.related(route, token: token), !direct.items.isEmpty { return direct }
        return try await read(CatalogTools.apiPath("/api/metadata/related", query: ["type": route.kind.rawValue, "id": String(route.id)]))
    }
    func person(_ id: Int) async throws -> PersonResponse {
        guard !needsSignIn else { throw APIError.signIn }
        if let saved = cachedPeople[id], Date.now.timeIntervalSince(saved.at) < 900 { return saved.value }
        let revision = sessionRevision
        let response: PersonResponse
        #if DEBUG
        if isPreview {
            if ProfileFormattingPreview.enabled { response = try ProfileFormattingPreview.person(id) ?? PreviewCatalog.person }
            else { response = PreviewCatalog.person }
        }
        else { response = try await personFromTMDB(id) }
        #else
        response = try await personFromTMDB(id)
        #endif
        try Task.checkCancellation()
        guard revision == sessionRevision, !needsSignIn else { throw CancellationError() }
        cachedPeople.removeValue(forKey: id)
        if cachedPeople.count >= 32, let oldest = cachedPeople.min(by: { $0.value.at < $1.value.at })?.key { cachedPeople.removeValue(forKey: oldest) }
        cachedPeople[id] = (.now, response)
        return response
    }
    /// TMDB from the phone with your key; the diary server (which caches people for a week) without one.
    private func personFromTMDB(_ id: Int) async throws -> PersonResponse {
        if let token = TMDBDirect.token(self) { return try await TMDBDirect.person(id, token: token) }
        return try await read(CatalogTools.apiPath("/api/metadata/person", query: ["id": String(id)]))
    }
    func prepareSavedSeason(_ title: MediaTitle, number: Int, force: Bool = false) async throws {
        guard (0...999).contains(number) else { throw APIError.message("Choose a valid season.") }
        guard force || SeasonMetadata.needsPreparation(title: title, workspace: workspace, season: number, now: now) else { return }
        // The phone's catalog reads the show's seasons from TMDB and the diary is rebuilt.
        guard phoneOnly, let tmdb = title.tmdbId, title.isSeries else { return }
        // A read already under way for other shows is waited for; this one would be left out of it.
        while PhoneCatalog.shared.fillingEpisodes { try await Task.sleep(for: .milliseconds(120)) }
        await PhoneCatalog.shared.fillEpisodes(["tv:\(tmdb)"], store: self, force: force)
        try Task.checkCancellation()
        // The read keeps its failures to itself; a season left empty by one isn't an empty season.
        let expected = title.seasons?.first { $0.number == number }?.expectedEpisodes ?? 0
        if expected > 0, episodesForSeason(title.id, season: number).isEmpty {
            throw APIError.message(TMDBDirect.token(self) == nil ? Self.needsTMDB : "Couldn’t load this season. Try again.")
        }
    }
    func catalogEpisodes(_ route: CatalogRoute, season: Int, reveal: Bool) async throws -> CatalogEpisodesPage {
        guard route.kind == .tv, (0...999).contains(season) else { throw APIError.message("Choose a valid series season.") }
        if isPreview {
            return CatalogEpisodesPage(items: (1...12).map { CatalogEpisode(number: $0, name: reveal ? "Chapter \($0)" : "", overview: reveal ? "Reference episode summary." : "", airedOn: "2024-01-01", stillPath: reveal ? "/reference_backdrop.jpg" : nil, communityScore: 8.1) })
        }
        if let token = TMDBDirect.token(self) {
            do { return try await TMDBDirect.season(route.id, number: season, reveal: reveal, token: token) }
            // Offline or timed out says so; with no server to ask instead, "needs a server" was wrong.
            catch { if Task.isCancelled || !ExtrasStorage.server { throw error } }
        }
        return try await read(CatalogTools.apiPath("/api/metadata/season", query: ["type": route.kind.rawValue, "id": String(route.id), "season": String(season), "reveal": reveal ? "1" : "0"]))
    }
    /// The title in the phone's Trash for this page, when the diary has no server.
    func phoneTrashed(_ route: CatalogRoute) -> MediaTitle? {
        guard phoneOnly else { return nil }
        return PhoneTrash.shared.titles.first { $0.tmdbId == route.id && $0.isSeries == (route.kind == .tv) }
    }
    /// A title you add goes on the watchlist of the service the diary lives on (or into the diary on
    /// this phone), with its details kept on the phone.
    func importTitle(_ details: CatalogDetails, category: String) async -> String? {
        guard phoneOnly else { return nil }
        if let trashed = PhoneTrash.shared.titles.first(where: { $0.tmdbId == details.id && $0.isSeries == (details.mediaType == .tv) }) {
            return await restore(trashed) ? trashed.id : nil
        }
        let title = PhoneCatalog.shared.add(details, category: category)
        do {
            try await servicePatch(title, values: ["status": "planned"])
            try PhoneTrash.shared.remove(title)
            try PhoneExtras.shared.clearPurgeForAdd(title)
            applyDiarySource()
            error = nil
            return title.id
        }
        catch { self.error = FriendlyError.message(error); return nil }
    }
}
