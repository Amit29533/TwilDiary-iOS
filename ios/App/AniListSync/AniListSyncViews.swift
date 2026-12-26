import SwiftUI
import TwilDiaryCore

/// AniList's page, as the other trackers': your account, how it compares with the diary, the
/// options, what's waiting, what AniList wouldn't keep, and signing out. (Favourites ranks
/// characters from the signed-in account, its name filled in at sign-in.)
struct AniListSettingsView: View {
    @AppStorage(AniListMostWatched.userKey) private var user = ""
    @State private var account = AniListSyncAccount.shared
    @State private var sync = AniListSync.shared
    @Environment(DiaryStore.self) private var store
    @Environment(\.webAuthenticationSession) private var webSession
    @State private var working = false
    @State private var message: String?
    @State private var confirmForce = false

    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackerAccountCard(brand: .anilist, signedIn: account.signedIn, account: TrackerLine.name(account.username ?? (user.isEmpty ? nil : user)), avatar: account.avatar,
                                       line: TrackerLine.words(on: account.saving, sent: sync.lastSentAt), syncing: account.saving) {
                        if !account.signedIn {
                            Button(working ? "Opening…" : "Sign in") { Task { await signIn() } }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                                .disabled(working).accessibilityIdentifier("anilist-sync-sign-in")
                        }
                    }.accessibilityIdentifier("anilist-account").task(id: account.signedIn) { if account.signedIn { await account.refreshProfile() } }
                    if let message { SettingsFootnote(text: message) }
                }
                if account.signedIn {
                    comparison
                    TrackerOptions(rows: options)
                }
                if !sync.waiting.isEmpty || sync.lastProblem != nil {
                    TrackerWaiting(count: sync.waiting.count, sending: sync.sending, detail: sync.lastProblem ?? (account.signedIn ? account.saving ? nil : "Turn on Send my edits to AniList" : "Sign in again to send"),
                                   fraction: sync.progress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil }, disabled: !account.canSend, id: "anilist") {
                        Task { await sync.resume(store: store) }
                    }
                }
                if !sync.notKept.isEmpty {
                    TrackerRefusals(label: "Not kept on AniList", items: sync.notKept.map { .init(id: $0.id, title: $0.label, reason: $0.reason) }, clear: { sync.clearNotKept() })
                }
                if account.signedIn || !sync.waiting.isEmpty || !sync.notKept.isEmpty {
                    TrackerSignOut(name: "AniList", id: "anilist-sync-remove", note: "Also clears what’s waiting and kept here for AniList. Nothing on AniList changes.",
                                   clearing: !account.signedIn, again: { Task { await signIn() } }) {
                        account.removeEverything(); message = "Signed out of AniList on this iPhone."
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().diaryPageNavigation("AniList")
            .task { await sync.resume(store: store) }
            .confirmationDialog(account.aniListWins ? "Bring AniList into your diary?" : "Make AniList exactly like your diary?", isPresented: $confirmForce, titleVisibility: .visible) {
                Button("Force Match", role: account.aniListWins ? nil : .destructive) { sync.forceMatch(store: store) }
            } message: {
                Text(forceMessage)
            }
    }

    // MARK: How it compares

    private var standing: TrackerStanding {
        if let progress = sync.lookupProgress, progress.total > 0 { return .reading("Finding your anime: \(progress.done.formatted()) of \(progress.total.formatted())") }
        if sync.checking { return .reading("Reading AniList…") }
        guard let compared = sync.comparison else { return .unread }
        return compared.matches ? .matches : .differs(compared.missing.count + compared.different.count + compared.onlyOnAniList.count)
    }
    private var comparison: some View {
        func kind(_ name: String, _ items: [AniListPlan.Difference]) -> TrackerDifference { TrackerDifference(name, items.map { ($0.title, $0.detail) }) }
        let compared = sync.comparison
        return TrackerComparison(info: sync.readStats.map(contents), id: "anilist-direct", standing: standing,
                                 matching: compared.flatMap { $0.matching > 0 ? $0.matching.counted("entry matches", "entries match") : nil }, checked: sync.checkedAt,
                                 kinds: sync.checking ? [] : compared.map { [kind("Only on AniList", $0.onlyOnAniList), kind("Only in the diary", $0.missing), kind("Progress, status, score", $0.different)] } ?? [],
                                 fraction: sync.lookupProgress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil }, problem: sync.checkProblem) {
            Task { await sync.check(store: store) }
        } extra: {
            if sync.lookupProgress != nil { TrackerNote(text: "The first time takes about 2 seconds per title. Nothing is sent.") }
            if let compared, compared.notLookedUp > 0 { TrackerNote(text: compared.notLookedUp.counted("title", "titles") + " not looked up on AniList yet") }
            if let result = sync.lastResult { TrackerNote(text: result, symbol: "checkmark") }
        }
    }
    /// "On AniList: 214 entries, 151 completed, 12 watching." with how long the last read took.
    private func contents(_ stats: AniListSync.ReadStats) -> String {
        var parts = [stats.entries.counted("entry", "entries")]
        for (status, word) in [("COMPLETED", "completed"), ("CURRENT", "watching"), ("PLANNING", "planned"), ("PAUSED", "on hold"), ("DROPPED", "dropped")] {
            if let count = stats.byStatus[status], count > 0 { parts.append("\(count.formatted()) \(word)") }
        }
        return "On AniList: " + parts.joined(separator: ", ") + ". Read in " + stats.seconds.formatted(.number.precision(.fractionLength(1))) + " s with " + stats.requests.counted("request", "requests") + "."
    }

    // MARK: Options (the other trackers' order, then AniList's own two)

    private var options: [AnyView] {
        let comparison = sync.comparison, bringing = sync.adoptions.count
        var rows = [TrackerSendSwitch(name: "AniList", id: "anilist-sync-saving", on: $account.saving).trackerRow,
                    Toggle(isOn: $account.sendNotes) { SettingsRowTitle("Send my notes", "").frame(maxWidth: .infinity, alignment: .leading) }
                        .settingsRowFrame().accessibilityIdentifier("anilist-sync-notes").trackerRow,
                    Toggle(isOn: $account.keepPrivate) { SettingsRowTitle("Keep entries private", "").frame(maxWidth: .infinity, alignment: .leading) }
                        .settingsRowFrame().accessibilityIdentifier("anilist-sync-private").trackerRow]
        if let keys = comparison?.keysToSend, !keys.isEmpty {
            rows.append(SettingsRow(title: "Make AniList match", subtitle: keys.count.counted("title", "titles") + " sent from your diary") {
                Button("Send") { sync.makeMatch(store: store) }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                    .disabled(sync.sending || !account.canSend).accessibilityIdentifier("anilist-sync-make-match")
            }.trackerRow)
        }
        rows.append(TrackerTruthRow(name: "AniList", id: "anilist-sync-truth", service: $account.aniListWins).trackerRow)
        let blocked = comparison == nil || sync.sending || sync.checking || (account.aniListWins ? bringing == 0 : (comparison?.matches ?? true) || !account.canSend)
        rows.append(SettingsRow(title: "Force Match", subtitle: comparison == nil ? "Check first" : account.aniListWins ? bringing.counted("title", "titles") + " brought into your diary" : "Make AniList the same as your diary") {
            Button("Run") { confirmForce = true }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize().disabled(blocked)
                .accessibilityIdentifier("anilist-sync-force")
        }.trackerRow)
        rows.append(TrackerLimitsRow(id: "anilist") { AniListLimitsView() }.trackerRow)
        return rows
    }
    private var forceMessage: String {
        if account.aniListWins {
            let items = sync.adoptions.values
            let watches = items.reduce(0) { $0 + $1.adoption.episodes.count + ($1.adoption.filmWatch == nil ? 0 : 1) }
            let names = items.prefix(3).map(\.name).joined(separator: ", ")
            return items.count.counted("title", "titles") + " take AniList’s status, score or note, and " + watches.counted("watch", "watches")
                + " are added to your diary at the time AniList last changed them (\(names)\(items.count > 3 ? ", …" : "")). Nothing is taken off your diary."
        }
        guard let comparison = sync.comparison else { return "" }
        var parts: [String] = []
        if !comparison.keysToSend.isEmpty { parts.append(comparison.keysToSend.count.counted("title", "titles") + " sent again from your diary.") }
        if !comparison.onlyOnAniList.isEmpty {
            let names = comparison.onlyOnAniList.prefix(3).map(\.title).joined(separator: ", ")
            parts.append(comparison.onlyOnAniList.count.counted("entry", "entries") + " only on AniList taken off (\(names)\(comparison.onlyOnAniList.count > 3 ? ", …" : "")). TwilDiary can’t put those back.")
        }
        return parts.joined(separator: " ")
    }

    private func signIn() async {
        working = true; message = nil
        defer { working = false }
        do {
            if try await account.signIn(using: webSession) { message = account.saving ? "Signed in to AniList." : "Signed in. Turn on Send my edits to AniList to start." }
        } catch { message = FriendlyError.message(error) }
    }
}

/// AniList → Account limits: AniList's request limit, your list, the sign-in, Sign out.
struct AniListLimitsView: View {
    @State private var account = AniListSyncAccount.shared
    @State private var sync = AniListSync.shared
    var body: some View {
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 16) {
                SettingsGroup(label: "AniList", info: "TwilDiary sends one request every 2 seconds to stay within AniList’s limit.") {
                    SettingsRow(title: "Requests", subtitle: "30 a minute for now (90 normally)") { EmptyView() }
                    SettingsDivider()
                    SettingsRow(title: "Entries on your list", subtitle: sync.readStats.map { $0.entries.formatted() } ?? "Check to count them") { EmptyView() }
                    SettingsDivider()
                    SettingsRow(title: account.username.map { "@" + $0 } ?? "Not signed in",
                                subtitle: account.expiresAt.map { "Signed in until " + $0.formatted(date: .abbreviated, time: .omitted) }) {
                        if account.signedIn {
                            Button("Sign out") { account.signOut() }.buttonStyle(SettingsPillButtonStyle(outlined: true)).lineLimit(1)
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().diaryPageNavigation("AniList limits")
    }
}
