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
        guard !JellyfinSettings.needsHTTPS(other) else { notice = JellyfinSettings.httpsNote; return }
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
