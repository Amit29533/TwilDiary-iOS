import Foundation
import Network
import Observation

// MARK: Home and away

/// The two ways to one server: its address at home, and the one that reaches it from elsewhere. The
/// app asks which answers as you open it and whenever the phone changes network.
@MainActor @Observable final class JellyRoute {
    static let shared = JellyRoute()
    nonisolated static let awayKey = "jellyfinAddressAway"
    /// The server's own id, learnt when it first answers: another network can have some other Jellyfin at
    /// the same 192.168 address, which mustn't be sent this one's key.
    nonisolated static let serverKey = "jellyspace.server.id"

    /// The away address is the one in use.
    private(set) var away = false
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var checking: Task<Void, Never>?
    /// On mobile data or a hotspot (for streaming quality and downloads).
    private(set) var metered = false

    enum Choice: Equatable { case home, away, unknown }
    /// `known`: the server's id, when it's been learnt; `home`, `away`: what each address answered.
    nonisolated static func choose(known: String?, home: String?, away: String?) -> Choice {
        if let home, known == nil || known == home { return .home }
        if let away, known == nil || known == away { return .away }
        return .unknown
    }

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive, on = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                if self.metered != metered { self.metered = metered }
                guard on else { return }
                await self.check()
                await JellyDownloads.shared.settle()
            }
        }
        monitor.start(queue: DispatchQueue(label: "JellySpace network"))
        self.monitor = monitor
    }
    /// Asks both addresses at once and takes home's when both answer. No key is sent with the question.
    func check() async {
        if let checking { await checking.value; return }
        guard let home = JellyfinSettings.home, let other = JellyfinSettings.awayAddress else {
            if away { set(false) }
            return
        }
        let task = Task {
            async let first = Self.identity(home)
            async let second = Self.identity(other)
            let defaults = UserDefaults.standard, known = defaults.string(forKey: Self.serverKey)
            // Home answering settles it; the other isn't waited for.
            let near = await first
            var choice = Self.choose(known: known, home: near, away: nil)
            if choice != .home { choice = Self.choose(known: known, home: near, away: await second) }
            guard JellyfinSettings.home == home else { return }
            switch choice {
            case .home:
                if known == nil, let near { defaults.set(near, forKey: Self.serverKey) }
                set(false)
            case .away: set(true)
            case .unknown: break
            }
        }
        checking = task
        await task.value
        checking = nil
    }
    func reset() { set(false) }
    private func set(_ now: Bool) {
        guard away != now else { return }
        away = now
        JellySpace.resetKey()
    }
    /// The id of the server at an address, within three seconds.
    nonisolated static func identity(_ base: URL) async -> String? {
        let request = URLRequest(url: base.appending(path: "System/Info/Public"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        guard let (data, answer) = try? await URLSession.shared.data(for: request), (answer as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (try? JSONDecoder().decode(JellyfinClient.PublicInfo.self, from: data))?.Id
    }
}

extension JellyfinSettings {
    /// The server's own address, which names it wherever the phone is.
    static var home: URL? { UserDefaults.standard.string(forKey: addressKey).flatMap(normalized) }
    static var awayAddress: URL? { UserDefaults.standard.string(forKey: JellyRoute.awayKey).flatMap(normalized) }
}

extension JellyfinClient {
    /// The server as the phone's own records name it: the same whichever address reaches it.
    var place: String { Self.place(base) }
    static func place(_ base: URL) -> String {
        let defaults = UserDefaults.standard, asked = base.absoluteString
        guard let away = defaults.string(forKey: JellyRoute.awayKey), away == asked, let home = defaults.string(forKey: "jellyfinAddress") else { return asked }
        return home
    }
}

// MARK: Several servers

/// A Jellyfin server you've connected. Its key and sign-in are in the Keychain under its id.
struct JellyServer: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var name: String
    var address: String
    var away: String?
    var serverID: String?
    var userID: String?
    var userName: String?
}

/// Every server connected here; one is in use at a time. JellySpace reads the one in use from the places
/// it always has (JellyfinSettings, JellyAccount), so switching puts a server's own details there.
@MainActor @Observable final class JellyServers {
    static let shared = JellyServers()
    private static let listKey = "jellyspace.server.list", activeKey = "jellyspace.server.active"
    private(set) var list: [JellyServer]
    private(set) var active: String?
    /// Counts the switches: JellySpace's pages start afresh on one.
    private(set) var turn = 0

    private init() {
        list = UserDefaults.standard.data(forKey: Self.listKey).flatMap { try? JSONDecoder().decode([JellyServer].self, from: $0) } ?? []
        active = UserDefaults.standard.string(forKey: Self.activeKey)
    }
    private func keep() {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: Self.listKey)
        UserDefaults.standard.set(active, forKey: Self.activeKey)
    }
    /// The server in use, written into the list as it is now (its address, away address and who's signed in).
    func note(name: String? = nil) {
        guard let home = JellyfinSettings.home else {
            // Forgotten: it leaves the list.
            if let active { drop(active) }
            active = nil
            keep()
            return
        }
        let place = list.firstIndex { $0.id == active }
        var server = place.map { list[$0] } ?? JellyServer(name: name ?? home.host() ?? "Jellyfin", address: home.absoluteString)
        server.address = home.absoluteString
        server.away = JellyfinSettings.awayAddress?.absoluteString
        server.serverID = UserDefaults.standard.string(forKey: JellyRoute.serverKey)
        if let name, !name.isEmpty { server.name = name }
        let account = JellyAccount.kept
        server.userID = account?.user; server.userName = account?.name
        if let key = JellyfinSettings.apiKey { JellySecrets.write("server-key-" + server.id, key) }
        JellySecrets.write("server-token-" + server.id, account?.token)
        if let place { list[place] = server } else { list.append(server) }
        active = server.id
        keep()
    }
    /// Another server's details in use from now on.
    func use(_ server: JellyServer) throws {
        guard server.id != active else { return }
        // Nothing happened before, with the buzz of a switch that worked.
        guard let home = JellyfinSettings.normalized(server.address), let key = JellySecrets.read("server-key-" + server.id) else {
            throw APIError.message("The key for \(server.name) isn’t on this iPhone any more. Add the server again.")
        }
        note()
        try put(home, key: key, server: server)
    }
    /// A server just tested (JellyAddServerSheet): kept, and used.
    func add(_ home: URL, key: String, name: String, serverID: String?) throws {
        note()
        if let same = list.first(where: { $0.address == home.absoluteString }) {
            guard JellySecrets.write("server-key-" + same.id, key) else { throw APIError.message(Self.unsaved) }
            if same.id == active { try JellyfinSettings.save(address: home, apiKey: key); note(name: name) } else { try use(same) }
            return
        }
        let server = JellyServer(name: name, address: home.absoluteString, serverID: serverID)
        guard JellySecrets.write("server-key-" + server.id, key) else { throw APIError.message(Self.unsaved) }
        list.append(server)
        // Not added after all: it doesn't stay in the list.
        do { try put(home, key: key, server: server) } catch { drop(server.id); throw error }
    }
    private static let unsaved = "Could not save the Jellyfin key securely."
    /// A server that isn't the one in use, by its address (a download can be from any of them).
    func other(_ place: String) -> JellyServer? { list.first { $0.id != active && $0.address == place } }
    /// The way to the server at an address: the one in use, or another in the list.
    func client(_ place: String) -> JellyfinClient? {
        if let client = JellySpace.client, client.place == place { return client }
        guard let server = other(place), let base = JellyfinSettings.normalized(server.address),
              let key = JellySecrets.read("server-token-" + server.id) ?? JellySecrets.read("server-key-" + server.id) else { return nil }
        return JellyfinClient(base: base, key: key)
    }
    func remove(_ server: JellyServer) {
        guard server.id != active else { return }
        drop(server.id)
        keep()
    }
    private func drop(_ id: String) {
        list.removeAll { $0.id == id }
        JellySecrets.write("server-key-" + id, nil)
        JellySecrets.write("server-token-" + id, nil)
    }
    private func put(_ home: URL, key: String, server: JellyServer) throws {
        try JellyfinSettings.save(address: home, apiKey: key)
        let defaults = UserDefaults.standard
        defaults.set(server.away, forKey: JellyRoute.awayKey)
        defaults.set(server.serverID, forKey: JellyRoute.serverKey)
        JellyAccount.keep(token: JellySecrets.read("server-token-" + server.id), user: server.userID, name: server.userName)
        active = server.id
        // The other server's things leave the screen and the phone's quick copies.
        JellyMusic.shared.pause()
        JellyDiskCache.clear()
        JellyPickStore.shared.forget()
        JellyPeopleLikes.forget()
        JellyHomeCache.forget()
        JellySettingsLibraries.cached = []
        JellyfinShelf.shared.forget()
        JellyRoute.shared.reset()
        keep()
        turn += 1
        JellyDownloads.shared.carryOn()
        Task { await JellyRoute.shared.check() }
    }
}
