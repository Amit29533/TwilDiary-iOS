import Foundation
import Observation
import TwilDiaryCore

/// Trash with no TwilDiary server (Trakt-only, On this phone): the titles you moved to Trash,
/// kept on this iPhone so you can see and restore them. Moving one here also took its watches,
/// rating, Planned or dropped and favourite off the service (Trakt has no Trash of its own).
@MainActor @Observable final class PhoneTrash {
    static let shared = PhoneTrash()
    private var archived: [MediaTitle] = PhoneTrash.load() {
        didSet { BackgroundFiles.save(archived, to: Self.file) }
    }
    var titles: [MediaTitle] { archived.filter { !PhoneExtras.shared.isPurged($0) } }
    nonisolated private static let file = URL.applicationSupportDirectory.appending(path: "Local/trash.json")
    private static func load(unlocked: Bool = false) -> [MediaTitle] { BackgroundFiles.load([MediaTitle].self, from: file, unlocked: unlocked) ?? [] }
    /// Read again when it couldn't be as the app started (see PhoneExtras.reloadIfUnread).
    @discardableResult func reloadIfUnread() -> Bool {
        guard BackgroundFiles.isUnread(Self.file) else { return false }
        let meanwhile = archived, saved = Self.load(unlocked: true), known = Set(meanwhile.map(PhoneExtras.key))
        archived = meanwhile + saved.filter { !known.contains(PhoneExtras.key($0)) }
        return !saved.isEmpty
    }
    func contains(_ id: String) -> Bool { titles.contains { $0.id == id } }
    func add(_ title: MediaTitle) throws {
        var kept = title
        kept.deletedAt = Date.now.formatted(.iso8601)
        let next = [kept] + archived.filter { PhoneExtras.key($0) != PhoneExtras.key(title) }
        try BackgroundFiles.saveImmediately(next, to: Self.file)
        archived = next
        PhoneExtras.shared.touch(.trash)
    }
    func remove(_ title: MediaTitle) throws {
        let key = PhoneExtras.key(title)
        let kept = archived.filter { PhoneExtras.key($0) != key }
        guard kept.count != archived.count else { return }
        try BackgroundFiles.saveImmediately(kept, to: Self.file)
        archived = kept
        PhoneExtras.shared.touch(.trash)
    }
    func purge(_ ids: Set<String>) throws {
        let selected = titles.filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        try PhoneExtras.shared.recordPurge(selected)
        archived.removeAll { ids.contains($0.id) }
    }
    func replace(_ restored: [MediaTitle]) { archived = restored.filter { !PhoneExtras.shared.isPurged($0) } }
}

extension DiaryStore {
    /// Commit recovery data before changing any provider. A partial removal remains restorable.
    func trashOnPhone(_ title: MediaTitle) async -> Bool {
        do {
            guard !PhoneTrash.shared.contains(title.id) else { return true }
            let scope = titleScope(title.id)
            guard !title.isSeries || scope.activeEvents.allSatisfy({ $0.episodeId != nil }) else {
                throw APIError.message("A watch is missing its episode. Resolve it before moving this show to Trash.")
            }
            if !onThisPhone && scope.activeEvents.contains(where: { DiaryDate.parse($0.watchedAt) == nil }) {
                throw APIError.message("A watch has no usable date. Add it before moving this title to Trash.")
            }
            try PhoneExtras.shared.archive(title, scope: scope)
            try PhoneTrash.shared.add(title)
            try await removeAllPlays(title)
            // The status only takes it off the watchlist; a service that keeps that status as a list
            // of its own (Simkl's Completed and Watching) takes the title off instead (`trashing`).
            trashing.insert(title.id)
            defer { trashing.remove(title.id) }
            try await servicePatch(title, values: ["status": title.isSeries ? "watching" : "completed", "score": NSNull(), "favorite": false])
            try serviceClearLists(title)
            Haptics.play(.warning)
            applyDiarySource()
            if SimklAccount.shared.canSend { TrackerPreviewStore.shared.refreshSoon(.simkl, store: self, after: 60) }
            // Said, with no Undo: the title comes back from Trash itself.
            dismissUndo()
            undoLabel = "Moved to Trash"
            return true
        } catch {
            applyDiarySource()
            self.error = FriendlyError.message(error)
            return false
        }
    }
    /// Older Trash rows have no history snapshot. Keep their original Planned fallback.
    func restoreOnPhone(_ title: MediaTitle) async throws {
        let history = PhoneExtras.shared.entries[PhoneExtras.key(title)]?.archivedHistory
        var values: [String: Any] = ["status": history == nil ? "planned" : title.status, "favorite": title.favorite]
        if let score = title.score { values["score"] = score }
        if let history {
            let episodes = Dictionary(history.episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let library: TraktLibrary?
            if let tracker = diaryFromTracker { library = TrackerPreviewStore.shared.libraries[tracker] }
            else { library = TraktDirectStore.shared.library }
            var existing = library?.plays.filter { $0.title.diaryKey == PhoneExtras.key(title) } ?? []
            for event in history.events.sorted(by: { ($0.watchedAt ?? "") < ($1.watchedAt ?? "") }) {
                let episode = event.episodeId.flatMap { episodes[$0] }
                if onThisPhone, event.watchedAt == nil, let id = servicePlayID(event) {
                    let ref = TraktTitleRef(kind: title.isSeries ? .show : .movie, traktId: nil, tmdbId: title.tmdbId, name: title.name)
                    try TraktDirectStore.shared.update(store: self) { library in
                        guard !library.plays.contains(where: { $0.historyId == id }) else { return }
                        library.plays.append(TraktPlay(historyId: id, title: ref, season: episode?.season,
                                                       episode: episode?.number, watchedAt: nil))
                    }
                    continue
                }
                guard let date = DiaryDate.parse(event.watchedAt), !title.isSeries || episode != nil else {
                    throw APIError.message("A saved watch is incomplete. The title remains in Trash.")
                }
                if let index = existing.firstIndex(where: {
                    $0.season == episode?.season && $0.episode == episode?.number && DiaryDate.parse($0.watchedAt) == date
                }) {
                    existing.remove(at: index)
                    continue
                }
                try await serviceAddPlays(title, episodes: episode.map { [($0.season, $0.number)] } ?? [], at: date)
            }
            if !title.isSeries && !history.events.isEmpty && title.status == "planned" { values["status"] = "completed" }
        }
        try await servicePatch(title, values: values)
        try PhoneTrash.shared.remove(title)
        try PhoneExtras.shared.finishRestore(title)
        Haptics.play(.success)
        applyDiarySource()
    }
}
