import SwiftUI
import AuthenticationServices
import TwilDiaryCore

/// Trakt: your sign-in on this iPhone, whether everything is on Trakt, the options, signing out.
@MainActor struct TraktView: View {
    let store: DiaryStore
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var signingIn = false
    @State private var signInError: String?
    @State private var profiles = AccountProfiles.shared
    private var trakt: TraktDirectStore { .shared }
    var body: some View {
        let saved = store.providerSettings.trakt, connected = store.traktSignedInOnPhone
        let profile = connected ? profiles.account(.trakt) : nil
        EdgeToEdgeScroll {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TrackerAccountCard(brand: .trakt, signedIn: connected, account: TrackerLine.name(saved.username ?? profile?.name), plan: profile?.plan, avatar: profile?.avatar,
                                       line: TrackerLine.words(on: trakt.instantSync, sent: DiaryDate.parse(saved.lastSyncedAt)), syncing: trakt.instantSync) {
                        if !connected {
                            Button(signingIn ? "Opening…" : "Sign in") { signIn() }.buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                                .disabled(signingIn).accessibilityIdentifier("trakt-page-sign-in")
                        }
                    }.accessibilityIdentifier("trakt-account").task(id: connected) { if connected { await profiles.refresh(.trakt, store: store) } }
                    if let signInError { SettingsFootnote(text: signInError) }
                }
                if connected {
                    TrackerPreviewPanel(tracker: .trakt, leadingOptions: options, trailingOptions: [TrackerLimitsRow(id: "trakt") { ServiceLimitsView(tracker: .trakt) }.trackerRow])
                    TrackerSignOut(name: "Trakt", id: "trakt-page-sign-out", note: "Edits still waiting go when you sign in again. Nothing on Trakt changes.", again: signIn) {
                        Task { if !(await store.signOutTraktOnPhone()) { signInError = store.error } }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().diaryPageNavigation("Trakt")
    }
    private func signIn() {
        signingIn = true
        signInError = nil
        Task {
            defer { signingIn = false }
            do {
                if case .signedIn = try await ServiceSignIn.run(.trakt, store: store, using: webAuthenticationSession) {
                    await profiles.refresh(.trakt, store: store, force: true)
                }
            } catch { signInError = FriendlyError.message(error) }
        }
    }
    private var options: [AnyView] {
        [Toggle(isOn: Binding(get: { trakt.instantSync }, set: { on in
            trakt.instantSync = on
            // Back on: send whatever waited.
            if on && !trakt.pending.isEmpty { Task { await trakt.check(store: store) } }
         })) { SettingsRowTitle("Instant sync", "").frame(maxWidth: .infinity, alignment: .leading) }
            .settingsRowFrame().accessibilityIdentifier("trakt-instant-sync").trackerRow,
         SettingsRow(title: "Pending requests") {
            SettingsBadge(text: trakt.pending.isEmpty ? "None" : trakt.pending.count.formatted(), tone: trakt.pending.isEmpty ? .good : .missing)
         }.accessibilityElement(children: .combine).accessibilityIdentifier("trakt-pending-requests").trackerRow,
         SettingsRow(title: "Force sync") {
            Button(trakt.running ? "Running…" : "Run") { Task { await trakt.forceCheck(store: store) } }
                .buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize().disabled(trakt.running || trakt.writing)
                .accessibilityIdentifier("trakt-force-sync")
         }.trackerRow]
    }
}
