import SwiftUI

// MARK: Settings → JellySpace → Connection

/// Your servers, how each is reached, how video is sent, and downloads.
struct JellyConnectionGroups: View {
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @AppStorage(JellyfinSettings.addressKey) private var home = ""
    @AppStorage(JellyRoute.awayKey) private var away = ""
    @AppStorage(JellyQuality.wifiKey) private var wifi = JellyQuality.original
    @AppStorage(JellyQuality.cellularKey) private var cellular = JellyQuality.original
    @AppStorage(JellyDownloads.cellularKey) private var downloadsOnCellular = false
    @AppStorage(JellyDownloads.tidyKey) private var tidy = false
    @State private var typed = ""
    @State private var checking = false
    @State private var notice: String?
    @State private var problem: String?
    @State private var adding = false
    @State private var removing: JellyServer?

    var body: some View {
        let accent = theme.accent, servers = JellyServers.shared, route = JellyRoute.shared, downloads = JellyDownloads.shared
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsGroup(label: "Servers") {
                    if servers.list.isEmpty { SettingsLine(title: "No server connected") { EmptyView() } }
                    ForEach(Array(servers.list.enumerated()), id: \.element.id) { place, server in
                        if place > 0 { SettingsDivider() }
                        serverRow(server, active: server.id == servers.active, accent: accent)
                    }
                    SettingsDivider()
                    JellySettingsRows.button("Add a server", accent: accent) { adding = true }.accessibilityIdentifier("jellyspace-add-server")
                }
                if let problem { Text(problem).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4) }
            }
            if !home.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsGroup(label: "Addresses") {
                        SettingsLine(title: "At home", subtitle: home) { inUse(!route.away) }
                        SettingsDivider()
                        Text("Away from home").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                            .frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .trailing) { inUse(route.away) }
                            .padding(.horizontal, 16).padding(.top, 12).accessibilityHidden(true)
                        TextField("Away from home", text: $typed, prompt: Text(verbatim: "https://jellyfin.example").foregroundColor(.secondary))
                            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            // Return saves too: the keyboard is over Save.
                            .submitLabel(.done).onSubmit { if !checking, typed.trimmingCharacters(in: .whitespaces) != away { Task { await saveAway() } } }
                            .font(.app(size: 15)).padding(.horizontal, 16).frame(minHeight: 44).accessibilityIdentifier("jellyspace-away-address")
                        SettingsDivider()
                        JellySettingsRows.button(checking ? "Checking…" : "Save", accent: accent) { Task { await saveAway() } }
                            .disabled(checking || typed.trimmingCharacters(in: .whitespaces) == away).accessibilityIdentifier("jellyspace-away-save")
                    }
                    Text(notice ?? "JellySpace uses whichever address answers, home first.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                SettingsGroup(label: "Streaming quality") {
                    JellySettingsRows.choice("On Wi-Fi", $wifi, JellyQuality.allCases.map { ($0.title, $0) })
                    SettingsDivider()
                    JellySettingsRows.choice("On mobile data", $cellular, JellyQuality.allCases.map { ($0.title, $0) })
                }
                Text("Below Original, your server converts bigger files as you watch. AetherEngine only.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            SettingsGroup(label: "Downloads") {
                NavigationLink(value: JellyDownloadsRoute()) {
                    SettingsLine(title: "Downloads") {
                        HStack(spacing: 8) {
                            Text(JellyDownloadsPage.summary(downloads.list, used: downloads.used)).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                            SettingsChevron()
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-open-downloads")
                SettingsDivider()
                JellySettingsRows.toggle("Download on mobile data", $downloadsOnCellular, accent: accent)
                SettingsDivider()
                JellySettingsRows.toggle("Remove once watched", $tidy, accent: accent)
            }
        }
        .task {
            servers.note()
            typed = away
        }
        .onChange(of: servers.turn) { _, _ in typed = away; notice = nil }
        .sheet(isPresented: $adding) { JellyAddServerSheet() }
        .confirmationDialog("Remove \(removing?.name ?? "this server")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let removing { withAnimation(.smooth) { servers.remove(removing) } }; removing = nil }
        } message: { Text("Its key and sign-in leave this iPhone. The server isn’t changed.") }
    }
    @ViewBuilder private func inUse(_ on: Bool) -> some View {
        if on, !away.isEmpty { Text("In use").font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.secondary).transition(.opacity) }
    }
    private func serverRow(_ server: JellyServer, active: Bool, accent: Color) -> some View {
        Button {
            guard !active else { return }
            do {
                try withAnimation(.smooth) { try JellyServers.shared.use(server) }
                problem = nil
                Haptics.play(.success)
            } catch { problem = FriendlyError.message(error) }
        } label: {
            SettingsLine(title: server.name, subtitle: [server.userName, server.address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")) {
                Image(systemName: "checkmark").font(.app(size: 15, weight: .bold)).foregroundStyle(accent).opacity(active ? 1 : 0)
                    .contentTransition(.opacity)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { if !active { Button("Remove", systemImage: "trash", role: .destructive) { removing = server } } }
        .accessibilityAddTraits(active ? .isSelected : []).accessibilityIdentifier("jellyspace-server-" + server.name)
    }
    /// Kept once it's known to reach the same server (nothing but the question is sent before that).
    private func saveAway() async {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            away = ""
            notice = "Removed"
            JellyRoute.shared.reset()
            JellyServers.shared.note()
            return
        }
        guard let other = JellyfinSettings.normalized(text), let near = JellyfinSettings.home else { notice = "Check the address."; return }
        checking = true
        defer { checking = false }
        let defaults = UserDefaults.standard
        var known = defaults.string(forKey: JellyRoute.serverKey)
        if known == nil { known = await JellyRoute.identity(near) }
        guard let found = await JellyRoute.identity(other) else { notice = "No Jellyfin server answered there."; return }
        guard let known else { notice = "Your home server didn’t answer, so this can’t be checked. Try again at home."; return }
        guard found == known else { notice = "That’s a different Jellyfin server."; return }
        defaults.set(known, forKey: JellyRoute.serverKey)
        away = other.absoluteString
        typed = away
        notice = other.scheme == "http" ? "Saved. This address isn’t encrypted: use https if you can." : "Saved"
        JellyServers.shared.note()
        await JellyRoute.shared.check()
    }
}

/// The Jellyfin servers that answer on this Wi-Fi: a tap fills in the address. One row's height is kept
/// while it looks, so the address under it doesn't move as the first one comes in.
struct JellyNearbyServers: View {
    @Binding var address: String
    var picked: () -> Void = {}
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.scenePhase) private var scenePhase
    @State private var finder = JellyFinder()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if finder.found.isEmpty { empty.transition(.opacity) }
            ForEach(finder.found) { server in row(server).transition(.opacity.combined(with: .scale(scale: 0.97))) }
        }
        .animation(.smooth(duration: 0.3), value: finder.found)
        .animation(.smooth(duration: 0.3), value: finder.looking)
        .task { await finder.look() }
        // Back from iOS's question about the local network: nothing could answer before it was allowed.
        .onChange(of: scenePhase) { _, phase in if phase == .active, finder.found.isEmpty { Task { await finder.look() } } }
    }
    private var empty: some View {
        HStack(spacing: 12) {
            if finder.looking { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 2) {
                Text(finder.looking ? "Looking on your Wi-Fi…" : "No servers found on your Wi-Fi").font(.app(size: 15)).foregroundStyle(HomeStyle.secondary)
                if !finder.looking {
                    Text("Local Network must be on for TwilDiary in iPhone Settings.").font(.app(size: 12)).foregroundStyle(HomeStyle.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if !finder.looking {
                Button { Task { await finder.look() } } label: { Image(systemName: "arrow.clockwise").font(.app(size: 16, weight: .medium)).frame(width: 44, height: 44) }
                    .buttonStyle(.plain).foregroundStyle(theme.accent).accessibilityLabel("Look again").accessibilityIdentifier("jellyspace-look-again")
            }
        }.frame(minHeight: 56)
    }
    private func row(_ server: JellyFoundServer) -> some View {
        let chosen = JellyfinSettings.normalized(address) == server.address
        let added = JellyServers.shared.list.contains { $0.serverID == server.id || $0.address == server.address.absoluteString }
        return Button { address = server.address.absoluteString; picked() } label: {
            HStack(spacing: 12) {
                Image(systemName: "server.rack").font(.app(size: 17, weight: .medium)).foregroundStyle(HomeStyle.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    Text(verbatim: server.address.absoluteString).font(.app(size: 12)).foregroundStyle(HomeStyle.secondary)
                }.lineLimit(1)
                Spacer(minLength: 0)
                if added { Text("Added").font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.secondary) }
                else if chosen { Image(systemName: "checkmark").font(.app(size: 15, weight: .bold)).foregroundStyle(theme.accent).transition(.scale.combined(with: .opacity)) }
            }
            .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 56)
            .background(theme.field, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
            .animation(.smooth(duration: 0.2), value: chosen)
        }
        .buttonStyle(.springPress).disabled(added)
        .accessibilityAddTraits(chosen ? .isSelected : []).accessibilityIdentifier("jellyspace-found-" + server.name)
    }
}

/// Another server: its address and API key, tested before they're kept, then in use.
struct JellyAddServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @State private var address = ""
    @State private var key = ""
    @State private var checking = false
    @State private var message: String?
    @FocusState private var typingKey: Bool
    private var canAdd: Bool { !checking && !key.isEmpty && JellyfinSettings.normalized(address) != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    JellyNearbyServers(address: $address) { typingKey = true }
                    field { TextField("Address", text: $address).keyboardType(.URL).submitLabel(.next).onSubmit { typingKey = true }.accessibilityIdentifier("jellyspace-new-address") }
                    field { SecureField("API key", text: $key).textContentType(.oneTimeCode).focused($typingKey).submitLabel(.done).onSubmit { if canAdd { Task { await connect() } } }.accessibilityIdentifier("jellyspace-new-key") }
                    Text(message ?? "Create a key in the server’s Dashboard → API Keys.").font(.app(size: 13)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { Task { await connect() } } label: { Text(checking ? "Checking…" : "Add").frame(maxWidth: .infinity) }
                        .buttonStyle(.diaryPrimary).disabled(!canAdd)
                        .accessibilityIdentifier("jellyspace-new-save")
                }.padding(20)
            }.scrollBounceBehavior(.basedOnSize)
                .navigationTitle("Add a server").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.presentationDetents([.height(420)]).presentationDragIndicator(.visible)
    }
    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content().font(.app(size: 15, design: .monospaced)).textInputAutocapitalization(.never).autocorrectionDisabled()
            .padding(.horizontal, 14).frame(height: 48).background(theme.field, in: RoundedRectangle(cornerRadius: 14))
    }
    private func connect() async {
        guard let base = JellyfinSettings.normalized(address) else { return }
        checking = true
        defer { checking = false }
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let info = try await JellyfinClient(base: base, key: candidate).server()
            let id = await JellyRoute.identity(base)
            try JellyServers.shared.add(base, key: candidate, name: info.ServerName ?? base.host() ?? "Jellyfin", serverID: id)
            Haptics.play(.success)
            // Emptied first: iOS offers to save whatever a hidden field still holds as a password.
            key = ""
            try? await Task.sleep(for: .milliseconds(80))
            dismiss()
        } catch { message = FriendlyError.message(error) }
    }
}

// MARK: Downloads

struct JellyDownloadsRoute: Hashable {}

/// What's on the phone: each video with how far it is, a tap plays it, a swipe removes it.
struct JellyDownloadsPage: View {
    @State private var playing: JellyPlayback?
    @State private var confirmAll = false

    static func summary(_ list: [JellyDownload], used: Int64) -> String {
        guard !list.isEmpty else { return "None" }
        return "\(list.count) " + (list.count == 1 ? "video" : "videos") + " · " + ByteCountFormatter.string(fromByteCount: used, countStyle: .file)
    }
    /// Films and other videos by name, episodes by show, then in order.
    static func ordered(_ list: [JellyDownload]) -> [JellyDownload] {
        list.sorted { one, two in
            let first = one.item.SeriesName ?? one.item.Name ?? "", second = two.item.SeriesName ?? two.item.Name ?? ""
            let names = first.localizedStandardCompare(second)
            if names != .orderedSame { return names == .orderedAscending }
            return (one.item.ParentIndexNumber ?? 0, one.item.IndexNumber ?? 0) < (two.item.ParentIndexNumber ?? 0, two.item.IndexNumber ?? 0)
        }
    }

    /// From the phone, whichever of your servers it came from (none left: it still plays).
    static func playback(_ entry: JellyDownload) -> JellyPlayback? {
        let client = JellyServers.shared.client(entry.place) ?? URL(string: entry.place).map { JellyfinClient(base: $0, key: "") }
        return client.flatMap { JellySpace.playback(entry.item, client: $0) }
    }

    var body: some View {
        let downloads = JellyDownloads.shared
        Group {
            if downloads.list.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").font(.app(size: 34, weight: .light)).foregroundStyle(HomeStyle.secondary)
                    Text("No downloads").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    Text("Hold a film or episode and choose Download.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 80)
            } else {
                List {
                    ForEach(Self.ordered(downloads.list)) { entry in
                        JellyDownloadRow(entry: entry) { playing = Self.playback(entry) }
                            .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(.smooth) { downloads.remove(entry.id) } } }
                    }.listSectionSeparator(.hidden, edges: .top)
                }
                .listStyle(.plain).scrollContentBackground(.hidden)
                .contentMargins(.bottom, 100, for: .scrollContent)
            }
        }
        .diaryScreenBackground()
        .jellyFaceLock().jellyPage()
        .navigationTitle("Downloads").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        .toolbar {
            if !downloads.list.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { Button("Remove all", systemImage: "trash", role: .destructive) { confirmAll = true } } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel("More")
                }
            }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { withAnimation(.smooth) { downloads.removeAll() } }
        }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }
}

private struct JellyDownloadRow: View {
    let entry: JellyDownload
    let play: () -> Void
    var body: some View {
        let item = entry.item, episode = item.kind == "Episode"
        HStack(spacing: 14) {
            Button(action: play) {
                HStack(spacing: 14) {
                    ZStack {
                        Rectangle().fill(HomeStyle.card)
                        JellyImage(url: JellyServers.shared.client(entry.place).flatMap { JellySpace.poster(item, base: $0.base) })
                    }
                    .frame(width: 46, height: 69).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(episode ? item.SeriesName ?? "" : item.Name ?? "Video").font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        if episode { Text(JellySpace.detail(item)).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1) }
                        Text(entry.line).font(.app(size: 13)).monospacedDigit().foregroundStyle(HomeStyle.secondary).lineLimit(2)
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(entry.state != .done)
            JellyDownloadControl(entry: entry, play: play)
        }
        .animation(.smooth(duration: 0.3), value: entry.state)
        .accessibilityIdentifier("jellyspace-download-" + entry.id)
    }
}

/// The ring filling as it comes (a tap pauses), an arrow to carry on, or Play when it's here.
struct JellyDownloadControl: View {
    let entry: JellyDownload
    let play: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let downloads = JellyDownloads.shared
        Button {
            switch entry.state {
            case .done: play()
            case .loading, .waiting: downloads.pause(entry.id)
            case .paused, .failed: downloads.resume(entry.id)
            }
        } label: {
            ZStack {
                if entry.state != .done {
                    Circle().stroke(HomeStyle.secondary.opacity(0.25), lineWidth: 3)
                    Circle().trim(from: 0, to: entry.share).stroke(ThemeStore.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration: 0.5), value: entry.share)
                }
                Image(systemName: symbol).font(.app(size: entry.state == .done ? 17 : 12, weight: .bold)).foregroundStyle(entry.state == .done ? ThemeStore.accent : HomeStyle.primary)
                    .contentTransition(.symbolEffect(.replace))
            }.frame(width: 30, height: 30).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.springPress)
        .accessibilityLabel(label).accessibilityValue(entry.state == .done ? "" : "\(Int(entry.share * 100)) percent")
    }
    private var symbol: String {
        switch entry.state {
        case .done: "play.fill"
        case .loading, .waiting: "pause.fill"
        case .paused: "arrow.down"
        case .failed: "arrow.clockwise"
        }
    }
    private var label: String {
        switch entry.state {
        case .done: "Play"
        case .loading, .waiting: "Pause download"
        case .paused: "Continue download"
        case .failed: "Try again"
        }
    }
}

/// Download, or take it off the phone again, in a title's menu.
struct JellyDownloadButton: View {
    let item: JellyfinClient.Item
    var body: some View {
        if JellyDownloads.downloadable(item) {
            let downloads = JellyDownloads.shared
            if let entry = downloads.entry(item.Id) {
                Button(entry.state == .done ? "Remove download" : "Cancel download", systemImage: entry.state == .done ? "trash" : "xmark.circle") { downloads.remove(item.Id) }
            } else {
                Button("Download", systemImage: "arrow.down.circle") {
                    guard let client = JellySpace.client else { return }
                    downloads.add(item, client: client)
                    Haptics.play(.light)
                }
            }
        }
    }
}

/// On an episode: a small arrow once it's on the phone, a ring filling as it comes.
struct JellyDownloadMark: View {
    let id: String
    var body: some View {
        if let entry = JellyDownloads.shared.entry(id) {
            Group {
                if entry.state == .done {
                    Image(systemName: "arrow.down.circle.fill").font(.app(size: 13)).transition(.scale.combined(with: .opacity))
                } else {
                    ZStack {
                        Circle().stroke(HomeStyle.secondary.opacity(0.3), lineWidth: 2)
                        Circle().trim(from: 0, to: entry.share).stroke(ThemeStore.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                    }.frame(width: 12, height: 12)
                }
            }
            .foregroundStyle(HomeStyle.secondary).animation(.smooth(duration: 0.3), value: entry.state)
            .accessibilityLabel(entry.state == .done ? "Downloaded" : "Downloading")
        }
    }
}

/// My List's line for them: how many there are, or how the ones under way are going.
struct JellyDownloadsLine: View {
    var body: some View {
        let list = JellyDownloads.shared.list, coming = list.filter { $0.state == .loading || $0.state == .waiting }
        if !list.isEmpty {
            NavigationLink(value: JellyDownloadsRoute()) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle").font(.app(size: 18, weight: .semibold)).foregroundStyle(ThemeStore.accent)
                        .symbolEffect(.pulse, isActive: !coming.isEmpty)
                    Text("Downloads").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    Spacer(minLength: 8)
                    Text(coming.isEmpty ? JellyDownloadsPage.summary(list, used: JellyDownloads.shared.used) : "\(coming.count) to go")
                        .font(.app(size: 13)).monospacedDigit().foregroundStyle(HomeStyle.secondary).lineLimit(1)
                    Image(systemName: "chevron.right").font(.app(size: 12, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-downloads")
        }
    }
}
