import Foundation

/// Where syncing stands across every service, worst news first. The Profile tab's ring and the diary
/// card in Settings read the same one.
enum SyncPhase: Equatable {
    /// Something failed or conflicts: it waits for you.
    case attention
    /// A request is on its way now.
    case syncing
    /// Edits wait for their next try. Nothing is running.
    case waiting
    case done

    static func of(active: Bool, states: [EditState]) -> SyncPhase {
        if states.contains(.failed) || states.contains(.conflict) { return .attention }
        if active { return .syncing }
        return states.contains(.pending) ? .waiting : .done
    }
    @MainActor static func current(_ store: DiaryStore) -> SyncPhase {
        of(active: active(store), states: store.isPreview ? [] : SyncCentreItem.edits(store).map(\.state))
    }
    /// Work under way on any service. Waiting for a scheduled retry, or for you, isn't.
    @MainActor static func active(_ store: DiaryStore) -> Bool {
        let trakt = TraktDirectStore.shared, others = TrackerPreviewStore.shared, anime = AniListSync.shared
        return store.loading || store.busy || store.directFlushActive
            || trakt.running || trakt.writing || trakt.flushing
            || others.running != nil || others.writing != nil || !others.flushing.isEmpty
            || SimklMirror.shared.sending
            || (anime.sending && !anime.pausing) || anime.checking
            || JellyDiaryQueue.shared.active > 0
            || PhoneServerSync.shared.running
    }
}
