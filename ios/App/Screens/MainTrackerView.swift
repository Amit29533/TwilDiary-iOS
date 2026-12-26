import SwiftUI
import TwilDiaryCore

/// Settings → Main tracker: which service is the diary (Trakt, MDBList or WeTrakr). For now the
/// choice decides which one the read-and-compare preview checks; the switch-over (plan phase 4)
/// makes it the diary. Nothing is written anywhere from here.
struct MainTrackerView: View {
    @AppStorage(MainTrackerView.key) private var selection = MainTracker.trakt.rawValue
    @Environment(DiaryStore.self) private var store
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    static let key = "mainTracker"
    private var tracker: MainTracker { MainTracker(main: selection) ?? .trakt }

    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Text("Where your diary lives").font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                VStack(spacing: 0) {
                    ForEach(Array(MainTracker.offered.enumerated()), id: \.element) { index, option in
                        if index > 0 { Divider().padding(.leading, 62) }
                        Button { selection = option.rawValue } label: { row(option) }
                            .buttonStyle(.plain).accessibilityIdentifier("main-tracker-" + option.rawValue)
                            .accessibilityAddTraits(option == tracker ? .isSelected : [])
                    }
                }.diaryPanel(padding: 0, radius: 18)
                if tracker != .trakt, !store.providerSettings.config(for: tracker.provider).isAuthenticated {
                    NavigationLink(value: tracker == .wetrakr ? AppDestination.wetrakr : AppDestination.mdblist) {
                        Label("Connect \(tracker.name) first", systemImage: "link").frame(maxWidth: .infinity)
                    }.font(.subheadline).buttonStyle(.diarySecondary).accessibilityIdentifier("main-tracker-connect")
                }
                if tracker == .trakt { diarySource } else { trackerDiarySource }
                TrackerPreviewPanel(tracker: tracker)
                Text(store.onThisPhone ? "Your diary is on this phone." : store.diaryService.map { "\($0.name) holds your diary." } ?? "Your diary is on this phone.")
                    .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("main-tracker-record")
            }.padding(14).padding(.bottom, 40)
        }.diaryScreenBackground().diaryPageNavigation("Main tracker")
    }

    /// Phase 4a: browse the whole app with the diary built from Trakt (plus your server's extras),
    /// before Trakt becomes the record. Editing is paused meanwhile; switching back is instant.
    private var diarySource: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $store.diaryFromTrakt) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show my diary from Trakt").font(.subheadline.weight(.semibold))
                    Text("Your edits go straight to Trakt").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }.accessibilityIdentifier("diary-from-trakt")
            if store.diaryFromTrakt {
                Label("Turn off to use your server’s diary instead of Trakt.", systemImage: "arrow.triangle.2.circlepath").font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
            }
        }.padding(14).background(theme.field, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.outline(0.08)))
    }

    /// Phase 5: the same from MDBList or WeTrakr; edits go to it.
    private var trackerDiarySource: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { store.diaryFromTracker == tracker }, set: { store.diaryFromTracker = $0 ? tracker : nil })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show my diary from \(tracker.name)").font(.subheadline.weight(.semibold))
                    Text("Your edits go straight to \(tracker.name)").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }.accessibilityIdentifier("diary-from-" + tracker.rawValue)
            if store.diaryFromTracker == tracker {
                Label("Diary from \(tracker.name)", systemImage: "arrow.triangle.2.circlepath").font(.caption.weight(.semibold)).foregroundStyle(theme.accent)
            }
        }.padding(14).background(theme.field, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.outline(0.08)))
    }

    private func row(_ option: MainTracker) -> some View {
        HStack(alignment: .top, spacing: 14) {
            BrandLogo(service: option.brand, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(option.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(Color(themed: "#f3f0f7"))
                Text(option.summary).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: "checkmark").font(.app(size: 17, weight: .bold)).foregroundStyle(theme.accent)
                .opacity(option == tracker ? 1 : 0).frame(width: 24)
        }.padding(14).frame(minHeight: 64).contentShape(Rectangle())
    }
}

extension MainTracker {
    var brand: BrandLogo.Service {
        switch self { case .trakt: .trakt; case .mdblist: .mdblist; case .wetrakr: .wetrakr; case .simkl: .simkl }
    }
    var provider: SyncProviderKind {
        switch self { case .trakt: .trakt; case .mdblist: .mdblist; case .wetrakr: .wetrakr; case .simkl: .simkl }
    }
}


/// Trakt, MDBList, WeTrakr and Simkl, read directly: how each compares with the diary, then its options.
/// (Checking changes nothing; Make match and Force Match ask first.)
struct TrackerPreviewPanel: View {
    let tracker: MainTracker
    /// The page's own rows, first and last in Options (Send my edits; Account limits).
    var leadingOptions: [AnyView] = []
    var trailingOptions: [AnyView] = []
    @Environment(DiaryStore.self) private var store
    @State private var trakt = TraktDirectStore.shared
    @State private var others = TrackerPreviewStore.shared
    private var id: String { tracker.rawValue + "-direct" }
    private var isTrakt: Bool { tracker == .trakt }
    private var library: TraktLibrary? { isTrakt ? trakt.library : others.libraries[tracker] }
    private var report: TraktDirectStore.Report? { isTrakt ? trakt.report : others.reports[tracker] }
    private var error: String? { isTrakt ? trakt.error : others.errors[tracker] }
    private var running: Bool { isTrakt ? trakt.running : others.running == tracker }
    private var progress: String? { isTrakt ? trakt.writeProgress : others.writing == tracker ? others.writeProgress : nil }
    private var busy: Bool { running || trakt.writing || others.writing != nil }
    /// This service is the diary: there's nothing to make it match.
    private var holdsDiary: Bool { isTrakt ? store.traktHoldsDiary : (store.diaryService == tracker) }
    private var canMatch: Bool { !isTrakt && !holdsDiary }
    @State private var confirmMatch = false
    /// Force Match: which side wins.
    @State private var forceSource = TrackerPreviewStore.ForceSource.diary
    /// Force Match asks first, with what it would add and take off (both sides read for it).
    @State private var forcePreview: ForceMatchPlan?
    @State private var forcePreviewSource = TrackerPreviewStore.ForceSource.diary
    @State private var readingForForce = false
    @State private var confirmForce = false
    @State private var copiedReport = false
    @State private var cleared = 0

    var body: some View {
        let plan = report != nil ? others.plans[tracker] : nil
        VStack(alignment: .leading, spacing: 16) {
            comparison
            let rows = leadingOptions + matchRows(plan) + trailingOptions
            if !rows.isEmpty { TrackerOptions(rows: rows) }
            setAside
        }
        .confirmationDialog("Make \(tracker.name) match the diary?", isPresented: $confirmMatch, titleVisibility: .visible) {
            Button("Send to \(tracker.name)") { Task { await others.makeMatch(tracker, store: store) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((plan?.summary ?? []).map { "• " + $0 }.joined(separator: "\n")
                 + "\n\n\(tracker.name) keeps the first watch per episode. Rewatches stay in your diary. No \(tracker.name) history is removed.")
        }
        .alert(forcePreviewSource == .service ? "Change your diary to match \(tracker.name)?" : "Make \(tracker.name) match your diary?", isPresented: $confirmForce) {
            Button(forcePreviewSource == .service ? "Change my diary" : "Force Match", role: .destructive) {
                let source = forcePreviewSource
                Task { await others.forceRun(tracker, source: source, store: store) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(forceConfirmation)
        }
    }

    // MARK: How it compares

    private var standing: TrackerStanding {
        if let progress { return .reading(progress) }
        if running { return .reading("Reading \(tracker.name)…") }
        if isTrakt && holdsDiary {
            // Trakt is the diary: whether everything is on it, and what's still going there.
            if !trakt.pending.isEmpty { return .holds(trakt.pending.count.counted("change", "changes") + " waiting to send", done: false) }
            return report == nil ? .unread : .holds("Everything is on Trakt", done: true)
        }
        guard let compared = report?.comparison else { return .unread }
        return compared.matches ? .matches : .differs(kinds(compared).reduce(0) { $0 + $1.items.count })
    }
    private func kinds(_ compared: TraktComparison) -> [TrackerDifference] {
        func kind(_ name: String, _ list: [TraktComparison.Difference]) -> TrackerDifference { TrackerDifference(name, list.map { ($0.title, $0.detail) }) }
        return [kind("Only on \(tracker.name)", compared.onlyOnTrakt), kind("Only in the diary", compared.onlyInDiary), kind("Ratings", compared.ratingDifferences),
                kind("Planned", compared.plannedDifferences), kind("Favourites", compared.favoriteDifferences), kind("Dropped", compared.droppedDifferences)]
    }
    private var comparison: some View {
        let sync = isTrakt && holdsDiary
        let compared = sync ? nil : report?.comparison
        return TrackerComparison(label: sync ? "Sync" : "Compared with your diary", info: library.map(contents), id: id, standing: standing,
                                 matching: compared.flatMap { $0.matchingPlays > 0 ? $0.matchingPlays.counted("watch matches", "watches match") : nil },
                                 checked: library.flatMap { DiaryDate.parse($0.fetchedAt) }, kinds: running ? [] : compared.map(kinds) ?? [],
                                 fraction: SendProgress.fraction(progress), problem: error, button: sync ? "Sync now" : "Check", disabled: busy) {
            Task { if isTrakt { await trakt.check(store: store) } else { await others.check(tracker, store: store) } }
        } extra: { notes }
    }
    /// "On MDBList: 1,222 watches, 63 ratings, 14 planned." with how long the last read took.
    private func contents(_ library: TraktLibrary) -> String {
        let can = tracker.capabilities
        var parts = [library.plays.count.counted("watch", "watches"), library.ratings.count.counted("rating", "ratings"), library.watchlist.count.formatted() + " planned"]
        if can.holdsFavourites { parts.append(library.favorites.count.counted("favourite", "favourites")) }
        if can.holdsDropped { parts.append(library.dropped.count.formatted() + " dropped") }
        if can.noteLimit != nil { parts.append(library.notes.count.counted("note", "notes")) }
        let read = report.map { " Read in " + $0.seconds.formatted(.number.precision(.fractionLength(1))) + " s with " + $0.requests.counted("request", "requests") + "." }
        return "On \(tracker.name): " + parts.joined(separator: ", ") + "." + (read ?? "")
    }
    @ViewBuilder private var notes: some View {
        if !isTrakt, others.writing != tracker, let result = others.writeResults[tracker] {
            TrackerNote(text: result, symbol: "checkmark").accessibilityIdentifier(tracker.rawValue + "-match-result")
        }
        if let report, !report.unavailable.isEmpty {
            TrackerNote(text: "\(tracker.name) didn’t give: " + report.unavailable.map(\.rawValue).joined(separator: ", ") + ". They’re asked for again next time.")
        }
        if let report, report.skipped > 0 { TrackerNote(text: report.skipped.counted("item", "items") + " on \(tracker.name) couldn’t be read") }
        if let count = report?.comparison.unmatchedTraktTitles, count > 0 {
            TrackerNote(text: count.counted("title", "titles") + " on \(tracker.name) can’t be matched (no TMDB id)")
        }
        if isTrakt, !holdsDiary, !trakt.pending.isEmpty {
            TrackerNote(text: trakt.pending.count.counted("change", "changes") + " queued until you’re online", symbol: "icloud.and.arrow.up").accessibilityIdentifier("trakt-pending")
        }
        if !isTrakt, holdsDiary { TrackerNote(text: "\(tracker.name) holds your diary, so your edits go straight to it.").accessibilityIdentifier(id + "-holds-diary") }
        if tracker == .simkl, others.simklWaiting > 0 {
            TrackerNote(text: others.simklWaiting.counted("anime episode is", "anime episodes are") + " left out until matched with Simkl")
        }
    }

    // MARK: Options

    private func matchRows(_ plan: TraktWritePlan?) -> [AnyView] {
        var rows: [AnyView] = []
        if canMatch, let plan, !plan.isEmpty, others.writing == nil {
            rows.append(SettingsRow(title: "Make \(tracker.name) match", subtitle: plan.summary.first ?? "Send what it lacks") {
                Button("Send") { confirmMatch = true }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize().disabled(running)
                    .accessibilityIdentifier(tracker.rawValue + "-make-match")
            }.trackerRow)
        }
        if canMatch {
            rows.append(TrackerTruthRow(name: tracker.name, id: tracker.rawValue + "-force-source",
                                        service: Binding(get: { forceSource == .service }, set: { forceSource = $0 ? .service : .diary }),
                                        canBring: others.canForceIntoDiary(tracker, store: store)).trackerRow)
            rows.append(SettingsRow(title: "Force Match", subtitle: forceSource == .service ? "Make your diary the same as \(tracker.name)" : "Make \(tracker.name) the same as your diary") {
                Button(others.writing == tracker ? "Matching…" : readingForForce ? "Reading…" : "Run") { startForceMatch() }
                    .buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize().disabled(running || others.writing != nil || readingForForce)
                    .accessibilityIdentifier(tracker.rawValue + "-force-match")
            }.trackerRow)
        }
        let stuck = MatchLedger.tokens(tracker).count
        // Simkl: what didn't stick after three tries is ignored quietly (the owner's choice).
        if stuck > 0, tracker != .simkl {
            // Sent before and not kept by the service: not resent on every match.
            rows.append(SettingsRow(title: "\(stuck.formatted()) didn’t stick", subtitle: "Sent, but \(tracker.name) didn’t keep them") {
                Button("Try again") {
                    Task { if isTrakt { await trakt.retryLedger(store: store) } else { await others.retryLedger(tracker, store: store) }; cleared += 1 }
                }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize().disabled(busy)
            }.id("ledger-\(cleared)").accessibilityElement(children: .contain).accessibilityIdentifier(id + "-ledger").trackerRow)
        }
        if !isTrakt, let log = SyncReport.text(tracker.provider) {
            // What the last match sent and what came back, to see why something didn't land.
            rows.append(SettingsRow(title: "Last sync report") {
                Button(copiedReport ? "Copied" : "Copy") { UIPasteboard.general.string = log; copiedReport = true }
                    .buttonStyle(SettingsPillButtonStyle(outlined: true)).lineLimit(1).fixedSize().accessibilityIdentifier(id + "-report")
            }.trackerRow)
        }
        return rows
    }
    /// Edits the service refused or kept failing on: off its queue so the rest go on.
    @ViewBuilder private var setAside: some View {
        let lines = DeadLetters.list(tracker.provider)
        if !lines.isEmpty {
            TrackerRefusals(label: "Not kept on \(tracker.name)", items: lines.enumerated().map { index, line in
                TrackerRefusals.Item(id: "\(index)", title: line, reason: "")
            }, clear: { DeadLetters.clear(tracker.provider); cleared += 1 })
                .id(cleared).accessibilityElement(children: .contain).accessibilityIdentifier(id + "-set-aside")
        }
    }
    /// Both sides are read and the changes shown before anything is sent.
    private func startForceMatch() {
        let source = forceSource
        readingForForce = true
        Task {
            let plan = await others.forcePlan(tracker, source: source, store: store)
            readingForForce = false
            // A read that failed says why in the panel.
            guard let plan else { return }
            // Nothing to change: the run says so itself.
            if plan.isEmpty { await others.forceRun(tracker, source: source, store: store); return }
            forcePreview = plan; forcePreviewSource = source; confirmForce = true
        }
    }
    /// What the previewed Force Match would do, one line per kind of change.
    private var forceConfirmation: String {
        guard let plan = forcePreview else { return "" }
        // Some lines name every title; in an alert they're cut to a line or two.
        let lines = plan.summary.map { "• " + ($0.count > 140 ? String($0.prefix(140)) + "…" : $0) }
        var text = lines.joined(separator: "\n")
        if plan.removalCount > 0 { text += "\n\n\(plan.removalCount.formatted()) taken off \(plan.tracker.name) in all." }
        if forcePreviewSource == .service, !tracker.capabilities.keepsRewatches {
            text += "\n\n\(tracker.name) keeps one watch per episode; rewatches already in your diary stay."
        }
        return text + "\n\nThis can’t be undone."
    }
}
