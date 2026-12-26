import SwiftUI
import TwilDiaryCore

/// Simkl's page: your account, how it compares with the diary, the options, what's waiting, what
/// Simkl couldn't take, and signing out.
struct SimklSettingsView: View {
    @Environment(DiaryStore.self) private var store
    @State private var account = SimklAccount.shared
    @State private var mirror = SimklMirror.shared
    @State private var profiles = AccountProfiles.shared
    @Environment(\.webAuthenticationSession) private var webSession
    @State private var working = false
    @State private var message: String?

    /// Why it's waiting ("Paused until 5:35 am") and how much of Simkl's day is used.
    private var waitingDetail: String? {
        if !account.signedIn { return "Sign in again to send" }
        if !account.saving { return "Turn on Send my edits to Simkl" }
        let usage = SimklUsage.today()
        // Simkl's own count for the account when known ("222 of 500 today"), else TwilDiary's.
        let today = ProviderQuota.daily(host: SimklAPI.quotaHost).map { "\($0.used.formatted()) of \($0.limit.formatted()) requests today" }
            ?? (usage.count > 0 ? usage.count.counted("request", "requests") + " today" : nil)
        guard let wake = mirror.nextTry, wake.timeIntervalSinceNow > 600 else { return today }
        return [(usage.limitReachedAt != nil ? "Daily limit reached · resumes " : "Paused until ") + wake.diaryTime(), today].compactMap { $0 }.joined(separator: " · ")
    }
    var body: some View {
        let profile = account.signedIn ? profiles.account(.simkl) : nil
        let waiting = mirror.queue.jobs.count
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackerAccountCard(brand: .simkl, signedIn: account.signedIn, account: TrackerLine.name(account.username ?? profile?.name), plan: profile?.plan, avatar: profile?.avatar,
                                       line: TrackerLine.words(on: account.saving, sent: DiaryDate.parse(store.providerSettings.simkl.lastSyncedAt)), syncing: account.saving) {
                        if !account.signedIn {
                            Button(working ? "Opening…" : "Sign in") { Task { await signIn() } }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                                .disabled(working).accessibilityIdentifier("simkl-sign-in")
                        }
                    }.accessibilityIdentifier("simkl-account").task(id: account.signedIn) { if account.signedIn { await profiles.refresh(.simkl, store: store) } }
                    if let message { SettingsFootnote(text: message) }
                }
                if account.signedIn {
                    TrackerPreviewPanel(tracker: .simkl, leadingOptions: [TrackerSendSwitch(name: "Simkl", id: "simkl-saving", on: $account.saving).trackerRow],
                                        trailingOptions: [TrackerLimitsRow(id: "simkl") { ServiceLimitsView(tracker: .simkl) }.trackerRow])
                }
                if waiting > 0 || mirror.lastProblem != nil {
                    TrackerWaiting(count: waiting, sending: mirror.sending, detail: waitingDetail, fraction: mirror.sendFraction, disabled: !account.canSend, id: "simkl") {
                        Task { await mirror.sendNow() }
                    } extra: {
                        if let problem = mirror.lastProblem { TrackerNote(text: problem).padding(.horizontal, 16).padding(.bottom, 12) }
                    }
                }
                if !mirror.notKept.isEmpty {
                    TrackerRefusals(label: "Not kept on Simkl", items: mirror.notKept.map { .init(id: $0.id, title: $0.label, reason: $0.reason, reply: $0.reply) },
                                    retry: { Task { await mirror.retryNotKept() } }, retryDisabled: !account.canSend || mirror.sending) { mirror.clearNotKept() }
                }
                if !mirror.filedDifferently.isEmpty {
                    TrackerRefusals(label: "Check on Simkl", items: mirror.filedDifferently.map { .init(id: $0.id, title: $0.label, reason: $0.reason) }, clear: { mirror.clearFiledDifferently() })
                }
                if account.signedIn || waiting > 0 || !mirror.notKept.isEmpty {
                    TrackerSignOut(name: "Simkl", id: "simkl-remove", note: "Also clears what’s waiting and kept here for Simkl. Nothing on Simkl changes.",
                                   clearing: !account.signedIn, again: { Task { await signIn() } }) {
                        account.removeEverything(); message = "Signed out of Simkl on this iPhone."
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().diaryPageNavigation("Simkl")
            .task { await mirror.resume() }
    }

    private func signIn() async {
        working = true; message = nil
        defer { working = false }
        do {
            if try await account.signIn(using: webSession) {
                await profiles.refresh(.simkl, store: store, force: true)
                message = account.saving ? "Signed in to Simkl." : "Signed in. Turn on Send my edits to Simkl to start."
            }
        } catch { message = FriendlyError.message(error) }
    }
}
