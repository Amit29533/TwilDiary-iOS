import SwiftUI
import TwilDiaryCore

enum EditState: String, CaseIterable {
    case pending = "Pending", successful = "Successful", conflict = "Conflicting", failed = "Failed"
    var symbol: String {
        switch self {
        case .pending: "clock"
        case .successful: "checkmark.circle.fill"
        case .conflict: "arrow.triangle.branch"
        case .failed: "exclamationmark.circle.fill"
        }
    }
    var color: Color {
        switch self {
        case .pending: .blue
        case .successful: .green
        case .conflict: .orange
        case .failed: .red
        }
    }
}

struct SyncCentreItem: Identifiable {
    enum Retry: Equatable {
        case write(SyncProviderKind, SyncPayload, UUID?)
        case simkl(String)
        case anime(String)
        case jelly(String)
    }
    /// What deleting its card takes away (owner, 24 Dec 2026: swipe a card left or right).
    enum Removal: Equatable {
        case write(SyncProviderKind, SyncPayload, failure: UUID?)
        case simkl(String), waitingAnime(String, UUID?), notKeptAnime(String), jelly(JellyFinish)
        /// Only a record: nothing was to be sent for it.
        case receipt(UUID), summary(SyncProviderKind, String), difference(String)
    }
    let id: String
    let service: String
    let title: String
    let action: String
    let state: EditState
    var detail: String? = nil
    var at: Date? = nil
    var retry: Retry? = nil
    var review: SyncProviderKind? = nil
    var comparison: SettingPage? = nil
    var settings: AppDestination? = nil
    /// A saved JellySpace watch you can take off the list.
    var removable: JellyFinish? = nil
    var removal: Removal? = nil
    /// Whether deleting it stops something from being sent: that's asked first.
    var unsent: Bool {
        switch removal {
        case .write, .waitingAnime, .jelly: true
        // (One Simkl didn't keep, or filed as something else, isn't on its way any more.)
        case .simkl: state == .pending || action != "Not kept" && action != "Check match"
        default: false
        }
    }

    static func state(conflict: Bool, error: String?) -> EditState {
        conflict ? .conflict : error == nil ? .pending : .failed
    }

    @MainActor static func collect(_ store: DiaryStore) -> [Self] {
        edits(store) + differences(store) + SyncActivity.shared.receipts.map {
            Self(id: $0.id.uuidString, service: $0.tracker, title: $0.title, action: $0.action, state: .successful, at: $0.at, removal: .receipt($0.id))
        }
    }

    /// Everything still owed to a service or to the diary. Settings and the Profile tab count the same.
    @MainActor static func edits(_ store: DiaryStore) -> [Self] {
        let activity = SyncActivity.shared
        let trakt = TraktDirectStore.shared
        let trackers = TrackerPreviewStore.shared
        var items: [Self] = []
        let providers: [SyncProviderKind] = [.trakt, .mdblist, .wetrakr]
        for provider in providers {
            let config = store.providerSettings.config(for: provider)
            let destination = DiaryStore.destination(config)
            var seen = Set<String>()
            for entry in store.outbox.pending(for: provider) {
                let owner = entry.destinations?[provider.rawValue]
                let other = owner == nil || owner != destination
                let unclear = entry.uncertainActions?.contains { $0.hasPrefix(provider.rawValue + ":") } == true
                let first = seen.insert(entry.mutation.titleId).inserted
                let reason = entry.providerErrors?[provider.rawValue] ?? (entry.providerErrors == nil ? entry.lastError : nil)
                let payload = SyncPayload.mirror(entry)
                let enabled = store.providerSettings.activeDirectLoggingProviders.contains(provider)
                var detail = reason
                if owner == nil { detail = "Review the account for this older edit before sending." }
                else if other { detail = "Reconnect the original account." }
                else if !enabled { detail = "Sending edits is off for this tracker." }
                else if !first { detail = "Waiting for an earlier edit to this title." }
                else if unclear { detail = "The reply was lost. Retry checks history first." }
                let ready = !other && enabled && first && !store.directFlushes.contains(provider)
                items.append(Self(id: provider.rawValue + entry.id, service: provider.displayName, title: payload.title(store),
                                  action: payload.action, state: state(conflict: other || unclear, error: reason),
                                  detail: detail, at: DiaryDate.parse(entry.createdAt),
                                  retry: ready ? .write(provider, payload, nil) : nil, review: other || !enabled ? provider : nil,
                                  removal: .write(provider, payload, failure: nil)))
            }
            for (index, line) in DeadLetters.legacy(provider).enumerated() {
                items.append(Self(id: "legacy\(provider.rawValue)\(index)", service: provider.displayName, title: line,
                                  action: "Earlier edit", state: .failed, detail: "Only a summary was saved. Reapply the change from the diary.",
                                  removal: .summary(provider, line)))
            }
        }
        for (index, write) in trakt.pending.enumerated() {
            let payload = SyncPayload.trakt(write)
            let username = store.providerSettings.trakt.username ?? ""
            let other = !write.belongs(to: username, previous: username)
            let ready = !other && !trakt.localOnly && !trakt.flushing && !trakt.running && !trakt.writing && index == 0 && store.traktSignedInOnPhone
            let reason = other ? "Reconnect the original Trakt account." : index > 0 ? "Waiting for earlier edits."
                : write.uncertain == true ? "Trakt will be checked before resending." : write.lastError
            items.append(Self(id: "trakt-" + (write.id ?? String(index)), service: "Trakt", title: payload.title(store),
                              action: payload.action, state: state(conflict: other || write.uncertain == true, error: write.lastError),
                              detail: reason, retry: ready ? .write(.trakt, payload, nil) : nil, review: other ? .trakt : nil,
                              removal: .write(.trakt, payload, failure: nil)))
        }
        for tracker in MainTracker.allCases {
            let destination = DiaryStore.destination(store.providerSettings.config(for: tracker.provider))
            for (index, write) in (trackers.pending[tracker] ?? []).enumerated() {
                let payload = SyncPayload.tracker(tracker, write)
                let connected = write.belongs(to: destination)
                let ready = index == 0 && connected && !trackers.flushing.contains(tracker) && trackers.running != tracker && trackers.writing != tracker
                items.append(Self(id: tracker.name + (write.id ?? String(index)), service: tracker.name, title: payload.title(store),
                                  action: payload.action, state: state(conflict: !connected, error: write.lastError),
                                  detail: write.destination == nil ? "Review older edits on the account page." : !connected ? "Reconnect the original account." : index > 0 ? "Waiting for earlier edits." : write.lastError,
                                  retry: ready ? .write(tracker.provider, payload, nil) : nil, review: connected ? nil : tracker.provider,
                                  removal: .write(tracker.provider, payload, failure: nil)))
            }
        }
        for edit in activity.failed {
            let provider = edit.provider
            let other = edit.destination == nil || edit.destination != DiaryStore.destination(store.providerSettings.config(for: provider))
            let blocked: Bool
            switch edit.payload {
            case .mirror(let entry):
                blocked = store.directFlushes.contains(provider) || !store.providerSettings.activeDirectLoggingProviders.contains(provider)
                    || store.outbox.pending(for: provider).contains { $0.mutation.titleId == entry.mutation.titleId }
            case .trakt: blocked = !trakt.pending.isEmpty || trakt.flushing || trakt.localOnly || !store.traktSignedInOnPhone || trakt.running || trakt.writing
            case .tracker(let tracker, _): blocked = trackers.flushing.contains(tracker) || !(trackers.pending[tracker] ?? []).isEmpty || trackers.running == tracker || trackers.writing == tracker
            }
            let hint = other ? " Reconnect the original account." : blocked ? " Check sending is on and wait for related edits." : ""
            items.append(Self(id: edit.id.uuidString, service: provider.displayName, title: edit.title, action: edit.payload.action,
                              state: other ? .conflict : .failed, detail: edit.reason + hint, at: edit.at,
                              retry: other || blocked ? nil : .write(provider, edit.payload, edit.id), review: other || blocked ? provider : nil,
                              removal: .write(provider, edit.payload, failure: edit.id)))
        }
        items += simklItems()
        items += animeItems(store)
        items += jellyItems(store)
        return items
    }

    @MainActor private static func jellyItems(_ store: DiaryStore) -> [Self] {
        JellyDiaryQueue.shared.entries.map { jelly($0, mine: JellyDiary.belongs($0, store), marking: JellyDiary.marking, connected: JellySpace.client != nil) }
    }
    static func jelly(_ entry: JellyFinish, mine: Bool, marking: Bool, connected: Bool) -> Self {
        let state: EditState = !mine || entry.state == .conflict ? .conflict : entry.state == .failed ? .failed : .pending
        var detail = entry.reason
        if !connected { detail = "Connect JellySpace to send it." }
        else if !mine { detail = "Saved for another account" + (entry.diary.map { " (\($0))" } ?? "") + ". Reconnect it to send." }
        else if !marking { detail = "Marking in your diary is off in JellySpace." }
        let ready = connected && mine && marking
        return Self(id: entry.id, service: "JellySpace", title: entry.label ?? "JellySpace video", action: "Log watch", state: state, detail: detail,
                    at: entry.at, retry: ready ? .jelly(entry.id) : nil, settings: ready ? nil : .jellyspaceSettings,
                    removable: state == .pending ? nil : entry, removal: .jelly(entry))
    }

    /// Read-only comparison snapshots are not queued writes. Sending them without
    /// choosing which side wins could overwrite a newer rating or duplicate a watch.
    @MainActor private static func differences(_ store: DiaryStore) -> [Self] {
        let trakt = TraktDirectStore.shared
        let others = TrackerPreviewStore.shared
        var rows: [Self] = []
        let dismissed = Set(SyncActivity.shared.dismissed)
        // Known by what differs, so one you deleted stays away until that changes.
        func key(_ service: String, _ action: String, _ title: String, _ detail: String?) -> String { [service, action, title, detail ?? ""].joined(separator: "|") }
        for tracker in MainTracker.allCases {
            guard store.providerSettings.config(for: tracker.provider).isAuthenticated,
                  let report = tracker == .trakt ? trakt.report : others.reports[tracker] else { continue }
            let snapshot = tracker == .trakt ? trakt.library?.fetchedAt : others.libraries[tracker]?.fetchedAt
            let comparison = report.comparison
            let changes: [(String, [TraktComparison.Difference])] = [
                ("Only on " + tracker.name, comparison.onlyOnTrakt), ("Only in diary", comparison.onlyInDiary),
                ("Rating", comparison.ratingDifferences), ("Watchlist", comparison.plannedDifferences),
                ("Favourite", comparison.favoriteDifferences), ("Dropped", comparison.droppedDifferences)
            ]
            let date = DiaryDate.parse(snapshot)
            for (action, values) in changes {
                for (index, value) in values.enumerated() {
                    let difference = key(tracker.rawValue, action, value.title, value.detail)
                    guard !dismissed.contains(difference) else { continue }
                    rows.append(Self(id: "compare-\(tracker.rawValue)-\(action)-\(index)", service: tracker.name,
                                     title: value.title, action: "Last comparison \u{00B7} " + action, state: .conflict,
                                     detail: value.detail, at: date, comparison: .tracker(tracker), removal: .difference(difference)))
                }
            }
        }
        let anime = AniListSync.shared
        if AniListSyncAccount.shared.signedIn, let report = anime.comparison {
            let changes = [("Only in diary", report.missing), ("Progress, status or rating", report.different),
                           ("Only on AniList", report.onlyOnAniList)]
            for (action, values) in changes {
                for (index, value) in values.enumerated() {
                    let difference = key("anilist", action, value.title, value.detail)
                    guard !dismissed.contains(difference) else { continue }
                    rows.append(Self(id: "compare-anime-\(action)-\(index)", service: "AniList", title: value.title,
                                     action: "Last comparison \u{00B7} " + action, state: .conflict,
                                     detail: value.detail, at: anime.checkedAt, comparison: .anime, removal: .difference(difference)))
                }
            }
        }
        return rows
    }

    @MainActor private static func simklItems() -> [Self] {
        let mirror = SimklMirror.shared
        let ready = !mirror.sending && SimklAccount.shared.canSend
        var seen = Set<String>()
        var items: [Self] = []
        for job in mirror.queue.jobs {
            let first = seen.insert(job.titleKey).inserted
            let next = mirror.waits(job)
            // A wait TwilDiary set itself ends when you ask; Simkl's own doesn't.
            let due = next == nil || (job.notBefore ?? .distantPast <= .now && !mirror.pause.asked)
            var detail = job.lastError ?? mirror.lastProblem
            if let next { detail = "Next try " + next.diaryTime() + (job.lastError.map { " · " + $0 } ?? "") }
            else if !first { detail = "Waiting for an earlier edit to this title." }
            else if !SimklAccount.shared.canSend { detail = "Check your account and enable saving to Simkl." }
            items.append(Self(id: job.id, service: "Simkl", title: job.label, action: job.kind.rawValue.capitalized,
                              state: state(conflict: false, error: job.lastError), detail: detail,
                              retry: ready && first && due ? .simkl(job.id) : nil, removal: .simkl(job.id)))
        }
        for item in mirror.notKept {
            let canRetry = ready && item.job.map { !seen.contains($0.titleKey) } == true
            items.append(Self(id: item.id, service: "Simkl", title: item.label, action: "Not kept", state: .failed,
                              detail: item.job == nil ? item.reason + " Only a summary was saved." : item.reason,
                              at: item.at, retry: canRetry ? .simkl(item.id) : nil, removal: .simkl(item.id)))
        }
        items += mirror.filedDifferently.map {
            Self(id: $0.id, service: "Simkl", title: $0.label, action: "Check match", state: .conflict, detail: $0.reason, at: $0.at, comparison: .tracker(.simkl), removal: .simkl($0.id))
        }
        return items
    }

    @MainActor private static func animeItems(_ store: DiaryStore) -> [Self] {
        let anime = AniListSync.shared
        let ready = !anime.sending && !anime.checking && AniListSyncAccount.shared.canSend
        let waiting = Set(anime.waiting)
        var names: [String: String] = [:]
        if !waiting.isEmpty {
            for title in store.workspace.titles {
                if let key = AniListSync.key(title), waiting.contains(key) { names[key] = title.name }
            }
        }
        var items: [Self] = []
        for key in anime.waiting {
            let problem = key == anime.problemKey ? anime.lastProblem : nil
            items.append(Self(id: "anime-" + key, service: "AniList", title: names[key] ?? key, action: "Update anime",
                              state: state(conflict: false, error: problem),
                              detail: AniListSyncAccount.shared.canSend ? problem : "Check your account and enable saving to AniList.",
                              retry: ready ? .anime(key) : nil, removal: .waitingAnime(key, anime.revision(key))))
        }
        for item in anime.notKept where !waiting.contains(item.key) {
            items.append(Self(id: item.id, service: "AniList", title: item.label, action: "Not kept",
                              state: item.reason.hasPrefix("AniList refused") ? .failed : .conflict,
                              detail: item.reason, at: item.at, retry: ready ? .anime(item.key) : nil, removal: .notKeptAnime(item.id)))
        }
        return items
    }

    // MARK: Deleting

    /// What deleting it means, said before it's done.
    @MainActor func consequence(_ store: DiaryStore) -> String {
        switch removal {
        case .jelly: return "\(title) won’t be added to your diary."
        case .write(let provider, _, _):
            // The service your diary is read from: an edit it never gets is gone at the next read.
            let holds = provider == .trakt ? store.diaryFromTrakt : store.diaryFromTracker?.provider == provider
            return "\(title): “\(action)” won’t be sent to \(service)." + (holds ? " \(service) holds your diary, so the change is undone at the next sync." : " Your diary keeps the change.")
        default: return "\(title): “\(action)” won’t be sent to \(service). Your diary keeps the change."
        }
    }
    /// Takes the entry away, unless it's on its way right now or has changed since you were asked.
    @MainActor func delete(_ store: DiaryStore) -> SyncDeletion {
        switch removal {
        case .receipt(let id): SyncActivity.shared.removeReceipt(id) ? .deleted : .gone
        case .summary(let provider, let line): DeadLetters.remove(provider, legacy: line) ? .deleted : .gone
        case .difference(let key): SyncActivity.shared.dismiss(key) ? .deleted : .gone
        case .jelly(let entry): JellyDiaryQueue.shared.delete(entry)
        case .simkl(let id): SimklMirror.shared.drop(id)
        case .waitingAnime(let key, let revision): AniListSync.shared.drop(waiting: key, revision: revision)
        case .notKeptAnime(let id): AniListSync.shared.drop(notKept: id)
        case .write(_, _, let failure?): SyncActivity.shared.remove(failure)
        case .write(let provider, .mirror(let entry), nil): store.dropMirror(entry, provider: provider)
        case .write(_, .trakt(let write), nil): TraktDirectStore.shared.drop(write)
        case .write(_, .tracker(let tracker, let write), nil): TrackerPreviewStore.shared.drop(tracker, write)
        case nil: .gone
        }
    }
}

extension DiaryStore {
    var connectedTrackerNames: [String] {
        let settings = providerSettings
        return [
            traktSignedInOnPhone ? "Trakt" : nil,
            settings.mdblist.isAuthenticated ? "MDBList" : nil,
            settings.wetrakr.isAuthenticated ? "WeTrakr" : nil,
            settings.simkl.isAuthenticated ? "Simkl" : nil,
            AniListSyncAccount.shared.signedIn ? "AniList" : nil
        ].compactMap { $0 }
    }
}

#if DEBUG
/// Cards for the screen tests (`--ui-sync-cards`): one of each kind, with nothing behind them.
@MainActor enum SyncCentreSample {
    static var items: [SyncCentreItem] = [
        SyncCentreItem(id: "sample-done", service: "Trakt", title: "Severance", action: "Log watch", state: .successful, at: .now, removal: .receipt(UUID())),
        SyncCentreItem(id: "sample-failed", service: "Simkl", title: "Takopi’s Original Sin", action: "Rate", state: .failed, detail: "Title not found.", at: .now, retry: .simkl("a"), removal: .simkl("a")),
        SyncCentreItem(id: "sample-compare", service: "Simkl", title: "Call of the Night", action: "Last comparison \u{00B7} Rating", state: .conflict, detail: "Diary 10 · Simkl 9", at: .now, removal: .difference("b")),
        SyncCentreItem(id: "sample-done-2", service: "AniList", title: "Frieren: Beyond Journey’s End", action: "Update anime", state: .successful, at: .now, removal: .receipt(UUID())),
    ]
}
#endif

/// How much of a long list is drawn: a page more each time its end comes into view.
struct SyncCentrePages: Equatable {
    static let step = 60
    private(set) var shown = step
    func hasMore(of count: Int) -> Bool { shown < count }
    mutating func more(of count: Int) { if hasMore(of: count) { shown += Self.step } }
}

struct SyncCentreView: View {
    @Environment(DiaryStore.self) private var store
    @State private var pages = SyncCentrePages()
    @State private var service: String?
    @State private var status: EditState?
    @State private var retrying: String?
    @State private var confirmation: SyncCentreItem?
    @State private var notice: String?
    @State private var removing: JellyFinish?
    /// The card swiped open, and the one whose deleting is asked about.
    @State private var swiped: String?
    @State private var deleting: SyncCentreItem?
    /// Summaries kept in the settings aren't watched: their list is read again after one goes.
    @State private var deleted = 0
    private var connectionSummary: String {
        let services = store.connectedTrackerNames
        return services.isEmpty
            ? "Sign in to a tracker in Connections."
            : "Signed in on this iPhone · " + services.joined(separator: ", ")
    }

    private var items: [SyncCentreItem] {
        _ = deleted
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-sync-cards") { return SyncCentreSample.items }
        #endif
        return store.isPreview ? [] : SyncCentreItem.collect(store)
    }
    var body: some View {
        let all: [SyncCentreItem] = items
        let scoped = all.filter { service == nil || $0.service == service }
        let visible = scoped.filter { status == nil || $0.state == status }
        EdgeToEdgeScroll(opaqueHeader: true) {
            // Not lazy: guessing the heights of rows this uneven never settled on an iPhone SE, and the app froze.
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Menu {
                        Button("All trackers") { service = nil }
                        ForEach(["Trakt", "MDBList", "WeTrakr", "Simkl", "AniList", "JellySpace"], id: \.self) { name in
                            Button(name) { service = name }
                        }
                    } label: { FilterPill(label: service ?? "All trackers") }.accessibilityLabel(service ?? "All trackers").accessibilityIdentifier("sync-tracker-filter")
                    Menu {
                        Button("All statuses") { status = nil }
                        ForEach(EditState.allCases, id: \.self) { value in
                            Button(value.rawValue) { status = value }
                        }
                    } label: { FilterPill(label: status?.rawValue ?? "All statuses") }.accessibilityLabel(status?.rawValue ?? "All statuses").accessibilityIdentifier("sync-status-filter")
                }.buttonStyle(.plain)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
                    ForEach(EditState.allCases, id: \.self) { value in
                        Button { status = status == value ? nil : value } label: {
                            HStack {
                                Image(systemName: value.symbol).font(.app(size: 17)).foregroundStyle(value.color)
                                Text("\(scoped.filter { $0.state == value }.count) \(value.rawValue)")
                                    .font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).modifier(SettingsCard())
                                .overlay(RoundedRectangle(cornerRadius: 20).stroke(status == value ? value.color : .clear))
                        }.buttonStyle(.plain).accessibilityAddTraits(status == value ? .isSelected : [])
                    }
                }
                if !store.isPreview, let error = SyncActivity.shared.storageError { SettingsFootnote(text: error) }
                if !store.isPreview, let error = JellyDiaryQueue.shared.storageError { SettingsFootnote(text: error) }
                if !store.isPreview, store.outboxDamaged { SettingsFootnote(text: "Some waiting edits couldn’t be read, so they won’t be sent. Check your latest changes on your trackers.") }
                if let notice { SettingsFootnote(text: notice) }
                if visible.isEmpty {
                    ContentUnavailableView {
                        Label(all.isEmpty ? "No sync activity yet" : "No matching edits", systemImage: "arrow.triangle.2.circlepath")
                    } description: {
                        Text(all.isEmpty ? connectionSummary : "Try another tracker or status.")
                    } actions: {
                        NavigationLink("Manage connections", value: AppDestination.connections).buttonStyle(.borderedProminent)
                    }
                }
                ForEach(visible.prefix(pages.shown)) { item in
                    row(item).modifier(SwipeAway(id: item.id, enabled: item.removal != nil && retrying == nil, asks: item.unsent, open: $swiped) {
                        if item.unsent { deleting = item } else { delete(item) }
                    }).transition(.opacity)
                }
                if pages.hasMore(of: visible.count) {
                    Color.clear.frame(height: 1).accessibilityHidden(true)
                        .onScrollVisibilityChange(threshold: 0.01) { if $0 { pages.more(of: visible.count) } }
                }
                if !all.isEmpty {
                    SettingsFootnote(text: "This iPhone keeps the last 100 successful edits until sign-out. Each queue sends in order.")
                }
                if !visible.isEmpty { NavigationLink(value: AppDestination.connections) { SettingsLinkLabel(text: "Manage connections") } }
            }.padding(.horizontal, 16).padding(.bottom, 44)
        }.diaryScreenBackground().diaryPageNavigation("Sync Centre")
            .onDisappear { store.clearDamagedOutbox() }
            .onChange(of: service) { pages = SyncCentrePages() }
            .onChange(of: status) { pages = SyncCentrePages() }
            .alert("Retry this saved edit?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                   presenting: confirmation) { item in
                Button("Retry") { run(item) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.service == "JellySpace" ? "Adds \(item.title) to your diary" + (item.at.map { " for " + $0.diaryTime(date: .abbreviated) } ?? "") + "."
                     : "\(item.title) on \(item.service). This can replace a newer change to the same title.")
            }
            .alert("Remove this watch?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { entry in
                Button("Remove", role: .destructive) { withAnimation(.smooth(duration: 0.32)) { notice = JellyDiaryQueue.shared.delete(entry).notice(entry.label ?? "This video") } }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text("\(entry.label ?? "This video") won’t be added to your diary.")
            }
            .alert("Delete this edit?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil; swiped = nil } }), presenting: deleting) { item in
                Button("Delete", role: .destructive) { delete(item) }
                Button("Cancel", role: .cancel) {}
            } message: { item in Text(item.consequence(store)) }
    }
    private func delete(_ item: SyncCentreItem) {
        notice = nil
        withAnimation(.smooth(duration: 0.32)) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-sync-cards") { SyncCentreSample.items.removeAll { $0.id == item.id }; deleted += 1; swiped = nil; return }
            #endif
            notice = item.delete(store).notice(item.title)
            deleted += 1; swiped = nil
        }
    }

    private func row(_ item: SyncCentreItem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(item.state.rawValue, systemImage: item.state.symbol).foregroundStyle(item.state.color)
                Spacer()
                Text(item.service).foregroundStyle(HomeStyle.secondary)
            }.font(.app(size: 13, weight: .semibold))
            Text(item.title).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            Text(item.action).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
            if let detail = item.detail { Text(detail).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary) }
            // The date over the buttons when large text leaves them no room side by side.
            ViewThatFits(in: .horizontal) {
                HStack { date(item); Spacer(); actions(item) }
                VStack(alignment: .leading, spacing: 7) { date(item); HStack { Spacer(); actions(item) } }
            }
        }.padding(16).modifier(SettingsCard())
    }
    @ViewBuilder private func date(_ item: SyncCentreItem) -> some View {
        if let date = item.at { Text(date.diaryTime(date: .abbreviated)).font(.app(size: 12)).foregroundStyle(HomeStyle.secondary).lineLimit(1) }
    }
    @ViewBuilder private func actions(_ item: SyncCentreItem) -> some View {
        Group {
                if let entry = item.removable, !store.isPreview {
                    Button("Remove", role: .destructive) { removing = entry }.font(.app(size: 15, weight: .bold)).buttonStyle(.borderless)
                        .frame(minHeight: 44).disabled(retrying != nil)
                        .accessibilityLabel("Remove \(item.title)").accessibilityIdentifier("sync-remove-" + item.id)
                }
                if let page = item.settings {
                    NavigationLink(value: page) { Text("Open JellySpace") }.font(.app(size: 15, weight: .bold))
                } else if let page = item.comparison {
                    NavigationLink(value: SettingRoute(page: page, section: nil)) {
                        Text("Review differences")
                    }.font(.app(size: 15, weight: .bold))
                } else if let provider = item.review, let tracker = MainTracker(rawValue: provider.rawValue) {
                    NavigationLink(value: SettingRoute(page: .mirror(tracker), section: nil)) {
                        Text("Review account")
                    }.font(.app(size: 15, weight: .bold))
                } else if item.retry != nil && !store.isPreview {
                    Button {
                        if item.state == .failed || item.state == .conflict { confirmation = item }
                        else { run(item) }
                    } label: {
                        if retrying == item.id { ProgressView().tint(ThemeStore.current.native ? .white : HomeStyle.chipText) }
                        else { Label("Retry", systemImage: "arrow.clockwise") }
                    }.buttonStyle(SettingsPillButtonStyle()).disabled(retrying != nil)
                        .accessibilityLabel("Retry \(item.action) for \(item.title) on \(item.service)")
                        .accessibilityIdentifier("sync-retry-" + item.id)
                }
        }.lineLimit(1)
    }

    private func run(_ item: SyncCentreItem) {
        guard retrying == nil, !store.isPreview else { return }
        retrying = item.id
        notice = nil
        let session = store.sessionRevision
        Task {
            defer { retrying = nil }
            guard session == store.sessionRevision, let current = SyncCentreItem.collect(store).first(where: { $0.id == item.id }),
                  let retry = current.retry, retry == item.retry else {
                notice = "This edit changed or is already being processed."
                return
            }
            switch retry {
            case .anime(let key): await AniListSync.shared.retryOne(key, store: store)
            case .simkl(let id): await SimklMirror.shared.retryOne(id, store: store)
            case .jelly(let id): await JellyDiary.retryOne(id, store: store)
            case .write(let provider, let payload, let failure):
                switch payload {
                case .mirror(let entry): await store.retryMirror(entry, provider: provider, failure: failure)
                case .trakt(let write): await TraktDirectStore.shared.retryOne(write, failure: failure, store: store)
                case .tracker(let tracker, let write):
                    await TrackerPreviewStore.shared.retryOne(tracker, write: write, failure: failure, store: store)
                }
            }
            if session == store.sessionRevision, SyncCentreItem.collect(store).contains(where: { $0.id == item.id && $0.state != .successful }) {
                notice = "\(item.service) still has this edit waiting for attention."
            }
        }
    }
}
