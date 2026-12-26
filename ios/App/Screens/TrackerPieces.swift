import SwiftUI
import TwilDiaryCore

// What the pages of Trakt, MDBList, WeTrakr, Simkl and AniList are made of, in this order on each (owner, 26 Dec 2026:
// "explore the UI of individual trackers … if something looks off fix it"): your account, how it compares with the diary,
// the options, what's waiting, what it didn't keep, and signing out.

/// Your picture on a service, or a plain person while it's unknown or you're not signed in, with its logo on the corner.
struct TrackerAvatar: View {
    let brand: BrandLogo.Service
    let path: String?
    var size: CGFloat = 42
    var body: some View {
        let native = ThemeStore.current.native, mark = (size * 0.43).rounded()
        ZStack {
            Circle().fill(native ? Color(uiColor: .systemGray4) : Color(themed: "#2a2a31"))
            Image(systemName: "person.fill").font(.app(size: size * 0.48)).foregroundStyle(native ? Color.white : Color(themed: "#8e8e9c"))
            // Account pictures live on each service's own host (not TMDB's), so they load directly.
            if let path, let url = URL(string: path), url.scheme == "https" {
                AsyncImage(url: url, transaction: Transaction(animation: .smooth(duration: 0.25))) { phase in
                    if let image = phase.image { image.resizable().scaledToFill() } else { Color.clear }
                }.clipShape(Circle())
            }
        }.frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                BrandLogo(service: brand, size: mark)
                    .overlay(RoundedRectangle(cornerRadius: mark * 0.225).strokeBorder(native ? Color(uiColor: .secondarySystemBackground) : Color(themed: "#111115"), lineWidth: 2))
                    .offset(x: 4, y: 4)
            }.accessibilityHidden(true)
    }
}

/// The first card of a tracker's page: who you are there and when it was last in step, or Sign in. (The bar has its name.)
struct TrackerAccountCard<Action: View>: View {
    let brand: BrandLogo.Service
    let signedIn: Bool
    /// "@sam", when it's known.
    var account: String? = nil
    var plan: String? = nil
    var avatar: String? = nil
    /// "Last sent 14:05", "Sync is off".
    var line = ""
    /// In step, or only signed in (a grey dot).
    var syncing = true
    @ViewBuilder var action: Action
    var body: some View {
        HStack(spacing: 16) {
            TrackerAvatar(brand: brand, path: signedIn ? avatar : nil, size: 52).opacity(signedIn ? 1 : 0.7)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(signedIn ? account ?? "Signed in" : "Not signed in").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    if signedIn, let plan { Text(plan).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary) }
                }.lineLimit(1)
                if signedIn, !line.isEmpty {
                    HStack(spacing: 6) {
                        Circle().fill(Color(uiColor: syncing ? .systemGreen : .systemGray)).frame(width: 6, height: 6)
                        Text(line).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(2)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            action
        }.padding(16).modifier(SettingsCard()).accessibilityElement(children: .contain)
    }
}

/// One kind of difference between a tracker and the diary, with what differs.
struct TrackerDifference: Identifiable {
    let name: String
    let items: [(title: String, detail: String)]
    var id: String { name }
    init(_ name: String, _ items: [(title: String, detail: String)]) { self.name = name; self.items = items }
}

/// Where a tracker stands against the diary.
enum TrackerStanding: Equatable {
    case unread, reading(String), matches, differs(Int)
    /// The tracker is the diary: everything's on it, or some of it is still to go.
    case holds(String, done: Bool)
    var headline: String {
        switch self {
        case .unread: "Not checked yet"
        case .reading(let words), .holds(let words, _): words
        case .matches: "Matches your diary"
        case .differs(let count): count.counted("difference", "differences")
        }
    }
    var good: Bool {
        switch self {
        case .matches, .holds(_, done: true): true
        default: false
        }
    }
    var busy: Bool { if case .reading = self { true } else { false } }
}

/// How a tracker compares with the diary: one line for where it stands, then each kind of difference, opened by a tap.
struct TrackerComparison<Extra: View>: View {
    var label = "Compared with your diary"
    /// What the tracker has, behind the ⓘ.
    var info: String? = nil
    let id: String
    let standing: TrackerStanding
    /// "1,222 watches match".
    var matching: String? = nil
    var checked: Date? = nil
    var kinds: [TrackerDifference] = []
    /// While reading or sending, how far.
    var fraction: Double? = nil
    var problem: String? = nil
    var button = "Check"
    var disabled = false
    let check: () -> Void
    @ViewBuilder var extra: Extra

    private var symbol: String {
        switch standing {
        case .unread, .reading: "arrow.left.arrow.right"
        case .differs: "exclamationmark"
        case .matches: "checkmark"
        case .holds(_, let done): done ? "checkmark" : "arrow.up"
        }
    }
    private var tint: Color {
        if standing.good { return Color(uiColor: .systemGreen) }
        if case .differs = standing { return Color(uiColor: .systemOrange) }
        return HomeStyle.chipText
    }
    var body: some View {
        // A line each: as one line it broke in the middle of "25 min. ago".
        let lines = [matching, checked.map { "Checked " + $0.formatted(.relative(presentation: .named)) }].compactMap { $0 }
        let still = disabled || standing.busy
        SettingsGroup(label: label, info: info) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(tint.opacity(0.16))
                        if standing.busy { ProgressView().controlSize(.small).tint(tint) }
                        else { Image(systemName: symbol).font(.app(size: 14, weight: .bold)).foregroundStyle(tint).contentTransition(.symbolEffect(.replace)) }
                    }.frame(width: 36, height: 36).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(standing.headline).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        ForEach(lines, id: \.self) { Text($0).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine).accessibilityIdentifier(id + (standing.good ? "-match" : "-differences"))
                    Button(button, action: check).buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                        .disabled(still).accessibilityIdentifier(id + "-check")
                }
                if let fraction { SendProgressBar(fraction: fraction).accessibilityIdentifier(id + "-progress") }
                if let problem {
                    Text(problem).font(.app(size: 13)).foregroundStyle(Color(uiColor: .systemOrange)).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id + "-error")
                }
                extra
            }.padding(.horizontal, ThemeStore.current.native ? 16 : 15).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(kinds.filter { !$0.items.isEmpty }) { kind in
                SettingsDivider()
                TrackerDifferences(name: kind.name, items: kind.items)
            }
        }.smoothChange(of: standing).accessibilityElement(children: .contain).accessibilityIdentifier(id + "-panel")
    }
}

/// A line in the comparison card: what the last send did, what a tracker wouldn't say.
struct TrackerNote: View {
    let text: String
    var symbol: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.app(size: 13, weight: .semibold)) }
            Text(text).font(.app(size: 13)).fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(HomeStyle.secondary).accessibilityElement(children: .combine)
    }
}

/// "Only in the diary   4 ⌄": a tap names them.
private struct TrackerDifferences: View {
    let name: String
    let items: [(title: String, detail: String)]
    @State private var open = false
    private static let most = 25
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(.smooth(duration: 0.25)) { open.toggle() } } label: {
                HStack(spacing: 8) {
                    SettingsRowTitle(name, "").frame(maxWidth: .infinity, alignment: .leading)
                    Text(items.count.formatted()).font(.app(size: ThemeStore.current.native ? 17 : 15)).monospacedDigit().foregroundStyle(HomeStyle.secondary)
                    Image(systemName: "chevron.down").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.muted).rotationEffect(.degrees(open ? 180 : 0))
                }.settingsRowFrame().contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(name), \(items.count)").accessibilityHint(open ? "Hides them" : "Names them")
            if open {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(items.prefix(Self.most).enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.app(size: 15)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                            Text(item.detail).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true)
                        }.accessibilityElement(children: .combine)
                    }
                    if items.count > Self.most { Text("and \((items.count - Self.most).formatted()) more").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary) }
                }.padding(.horizontal, ThemeStore.current.native ? 16 : 15).padding(.bottom, 14).transition(.opacity)
            }
        }
    }
}

/// The options, each on its row with a line between them.
struct TrackerOptions: View {
    var label = "Options"
    let rows: [AnyView]
    var body: some View {
        SettingsGroup(label: label) {
            ForEach(rows.indices, id: \.self) { index in
                if index > 0 { SettingsDivider() }
                rows[index]
            }
        }
    }
}
extension View {
    /// One row of `TrackerOptions`.
    var trackerRow: AnyView { AnyView(self) }
}

/// "Account limits ›": the last of every tracker's options.
struct TrackerLimitsRow<Page: View>: View {
    let id: String
    @ViewBuilder var page: Page
    var body: some View {
        NavigationLink { page } label: { SettingsRow(title: "Account limits") { SettingsChevron() } }
            .buttonStyle(.plain).accessibilityIdentifier(id + "-account-limits")
    }
}

/// "Send my edits to MDBList": the same words on every tracker.
struct TrackerSendSwitch: View {
    let name: String
    let id: String
    @Binding var on: Bool
    var body: some View {
        Toggle(isOn: $on) { SettingsRowTitle("Send my edits to " + name, "").frame(maxWidth: .infinity, alignment: .leading) }
            .settingsRowFrame().accessibilityIdentifier(id)
    }
}

/// Source of truth: which side Force Match copies.
struct TrackerTruthRow: View {
    let name: String
    let id: String
    /// The tracker wins, not the diary.
    @Binding var service: Bool
    /// Whether the diary can be made like it.
    var canBring = true
    var body: some View {
        SettingsRow(title: "Source of truth", subtitle: service ? name + " wins" : "Your diary wins") {
            Menu {
                Picker("Source of truth", selection: $service) {
                    Text("Diary").tag(false)
                    if canBring { Text(name).tag(true) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(service ? name : "Diary").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.app(size: 11, weight: .semibold))
                }.font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.chipText).fixedSize()
                    .padding(.horizontal, 14).frame(height: 34).background(ThemeStore.current.native ? Color(uiColor: .tertiarySystemFill) : HomeStyle.chip, in: Capsule())
            }.accessibilityLabel("Source of truth").accessibilityValue(service ? name : "Diary").accessibilityIdentifier(id)
        }
        .onChange(of: canBring) { _, can in if !can { service = false } }
    }
}

/// Edits on their way to a tracker, with Send now.
struct TrackerWaiting<Extra: View>: View {
    let count: Int
    let sending: Bool
    var detail: String? = nil
    var fraction: Double? = nil
    var disabled = false
    let id: String
    let send: () -> Void
    @ViewBuilder var extra: Extra
    var body: some View {
        SettingsGroup(label: "Waiting") {
            SettingsRow(title: sending ? "Sending \(count.formatted())…" : count.formatted() + " waiting", subtitle: detail) {
                Button("Send now", action: send).buttonStyle(SettingsPillButtonStyle()).lineLimit(1).fixedSize()
                    .disabled(sending || disabled).accessibilityIdentifier(id + "-sync-now")
            }.accessibilityElement(children: .contain).accessibilityIdentifier(id + "-outbox-count")
            if let fraction { SendProgressBar(fraction: fraction).padding(.horizontal, 16).padding(.bottom, 12) }
            extra
        }
    }
}
extension TrackerWaiting where Extra == EmptyView {
    init(count: Int, sending: Bool, detail: String? = nil, fraction: Double? = nil, disabled: Bool = false, id: String, send: @escaping () -> Void) {
        self.init(count: count, sending: sending, detail: detail, fraction: fraction, disabled: disabled, id: id, send: send) { EmptyView() }
    }
}

/// What a tracker wouldn't keep, each with why, and what to do about them.
struct TrackerRefusals: View {
    struct Item: Identifiable { let id: String; let title: String; let reason: String; var reply: String? = nil }
    let label: String
    let items: [Item]
    var retry: (() -> Void)? = nil
    var retryDisabled = false
    let clear: () -> Void
    private static let most = 30
    var body: some View {
        SettingsGroup(label: label) {
            ForEach(Array(items.prefix(Self.most).enumerated()), id: \.element.id) { index, item in
                if index > 0 { SettingsDivider() }
                VStack(alignment: .leading, spacing: 2) {
                    if item.reason.isEmpty {
                        // One line saying both (edits set aside).
                        Text(item.title).font(.app(size: 15)).foregroundStyle(HomeStyle.primary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(item.title).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        Text(item.reason).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let reply = item.reply, !reply.isEmpty {
                        // Its own answer, for a closer look, folded away.
                        DisclosureGroup("Its answer") {
                            Text(reply).font(.app(size: 12, design: .monospaced)).foregroundStyle(HomeStyle.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).tint(HomeStyle.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
            }
            SettingsDivider()
            HStack(spacing: 10) {
                if let retry { Button("Try again", action: retry).buttonStyle(SettingsPillButtonStyle()).disabled(retryDisabled) }
                Spacer(minLength: 0)
                Button("Clear this list", action: clear).buttonStyle(SettingsPillButtonStyle(outlined: true))
            }.padding(.horizontal, 16).padding(.vertical, 9)
        }
    }
}

/// The last card: signing in again, and signing out, in red, with what that leaves alone.
struct TrackerSignOut: View {
    let name: String
    let id: String
    var note: String
    /// Signed out already, with things still kept here for it.
    var clearing = false
    var again: (() -> Void)? = nil
    let action: () -> Void
    @State private var asking = false
    var body: some View {
        let title = clearing ? "Clear what’s kept for \(name)" : "Sign out of \(name)"
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                if let again, !clearing {
                    Button(action: again) { line("Sign in again", ThemeStore.current.native ? Color(uiColor: .systemBlue) : HomeStyle.chipText) }.buttonStyle(.plain).accessibilityIdentifier(id + "-again")
                    SettingsDivider()
                }
                Button { asking = true } label: { line(title, Color(uiColor: .systemRed)) }.buttonStyle(.plain).accessibilityIdentifier(id)
            }.modifier(SettingsCard())
            SettingsFootnote(text: note)
        }
        .confirmationDialog(title + "?", isPresented: $asking, titleVisibility: .visible) {
            Button(clearing ? "Clear" : "Sign out", role: .destructive, action: action)
            Button("Cancel", role: .cancel) {}
        } message: { Text(note) }
    }
    private func line(_ words: String, _ ink: Color) -> some View {
        Text(words).font(.app(size: ThemeStore.current.native ? 17 : 15, weight: ThemeStore.current.native ? .regular : .semibold)).foregroundStyle(ink).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading).settingsRowFrame().contentShape(Rectangle())
    }
}

enum TrackerLine {
    /// "@sam"; a name with a space in it ("Sam W", as Simkl's are) stays as it is.
    static func name(_ name: String?) -> String? { name.map { $0.contains(" ") || $0.hasPrefix("@") ? $0 : "@" + $0 } }
    /// "Last sent 2 hours ago", "Connected", "Sync off".
    static func words(on: Bool, sent: Date?) -> String {
        !on ? "Sync off" : sent.map { "Last sent " + $0.formatted(.relative(presentation: .named)) } ?? "Connected"
    }
}
