import Foundation
import Observation
import TwilDiaryCore

@MainActor @Observable final class CatalogEpisodeController {
    /// What a season's page has to show, one at a time: rows stay up while a refresh or a reveal fails.
    enum Phase: Equatable { case loading, loaded, empty, failed(String) }
    private let fetch: (Int, Bool) async throws -> CatalogEpisodesPage
    private var cache: [Int: (items: [CatalogEpisode], revealed: Bool)] = [:]
    /// The seasons you asked to reveal, so Retry asks for the same.
    @ObservationIgnored private var wanted = Set<Int>()
    private var generation = UUID()
    private(set) var season: Int?
    private(set) var items: [CatalogEpisode] = []
    private(set) var revealed = false
    private(set) var loading = false
    private(set) var error: String?
    init(fetch: @escaping (Int, Bool) async throws -> CatalogEpisodesPage) { self.fetch = fetch }

    /// The rows of this season, never another's: the page has picked a season a moment before it loads.
    func items(for number: Int) -> [CatalogEpisode] { season == number ? items : [] }
    func error(for number: Int) -> String? { season == number ? error : nil }
    func phase(for number: Int) -> Phase {
        guard season == number else { return .loading }
        if !items.isEmpty { return .loaded }
        if loading { return .loading }
        if let error { return .failed(error) }
        return cache[number] == nil ? .loading : .empty
    }
    /// Asks again for what failed: revealed when that's what was asked for.
    func retry(_ number: Int) async {
        await load(number, reveal: wanted.contains(number) || cache[number]?.revealed == true, force: true)
    }
    func load(_ number: Int, reveal: Bool = false, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        let request = UUID(); generation = request; season = number; error = nil
        if reveal { wanted.insert(number) }
        if let saved = cache[number] { items = saved.items; revealed = saved.revealed }
        else { items = []; revealed = false }
        if !force, let saved = cache[number], !reveal || saved.revealed { loading = false; return }
        loading = true; defer { if generation == request { loading = false } }
        do {
            let result = try await fetch(number, reveal)
            guard generation == request, !Task.isCancelled else { return }
            items = result.items.sorted { $0.number < $1.number }; revealed = reveal
            cache[number] = (items, reveal)
        } catch { if generation == request, !Task.isCancelled { self.error = FriendlyError.message(error) } }
    }
}
