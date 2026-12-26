import SwiftUI
import GoogleCast

/// Chromecast, through Jellyfin's own receiver app (the one Jellyfin's web app casts to): the phone
/// tells the TV the server's address, your sign-in and what to play, and the TV streams from the
/// server itself. The server transcodes what a Chromecast can't play, handles the subtitles and saves
/// your place. Messages go both ways as JSON on the receiver's channel (jellyfin-web's
/// chromecastPlayer: PlayNow, Seek, Pause, Unpause, Stop, NextTrack, SetAudioStreamIndex,
/// SetSubtitleStreamIndex; back come playbackstart, playbackprogress, playbackstop and errors).
/// The receiver asks the server for everything as the signed-in user, which the server's API key
/// isn't: the TV is given a sign-in as you (see tvSignIn).
@MainActor @Observable final class JellyCast: NSObject {
    static let shared = JellyCast()
    /// Jellyfin's receiver on the Chromecast (the server's default for every user).
    static let receiverID = "F007D354"
    static let namespace = "urn:x-cast:com.connectsdk"

    /// The Chromecast connected now ("Living Room TV"), nil when not casting.
    private(set) var deviceName: String?
    var connected: Bool { deviceName != nil }
    /// What the TV plays now.
    private(set) var itemID: String?
    private(set) var title = ""
    private(set) var seriesName: String?
    /// The show of what the TV plays (for the remote's picture, also when it's opened from the casting bar).
    private(set) var seriesID: String?
    private(set) var duration: Double = 0
    private(set) var paused = false
    /// The audio and subtitle tracks the TV plays now (Jellyfin's stream indexes; subtitles -1 for off),
    /// from its reports, or as just chosen.
    private(set) var audioTrack: Int?
    private(set) var subtitleTrack: Int?
    /// What was sent to the TV: the video and the episodes after it (for sending it again, see restart).
    @ObservationIgnored private var sent: [JellyfinClient.Item] = []
    /// The file (Jellyfin's media source) the TV plays, from its reports. The server keeps to a chosen
    /// audio or subtitle track only when the request names the file too; without it, it went back to the
    /// file's default audio (English) every time.
    @ObservationIgnored private(set) var mediaSourceID: String?
    /// A track just chosen on the phone, and when: the TV's reports of the old one are passed over until
    /// it plays the new one (they set the menu back while the server made the new stream).
    @ObservationIgnored private var pendingAudio: (index: Int, at: Date)?
    @ObservationIgnored private var pendingSubtitle: (index: Int, at: Date)?
    /// The lock screen's, Control Center's and the Dynamic Island's card while a video casts.
    private let nowPlaying = JellyCastNowPlaying()
    /// The last position the TV reported, and when (the time between is counted on the phone).
    private(set) var reported: Double = 0
    @ObservationIgnored private var reportedAt = Date.now
    /// Something went wrong on the TV ("couldn't play this"), for the remote to show.
    var problem: String?
    /// Where the phone's player was as it closed, which version it played, and when: casting that video
    /// within ten seconds starts there (an older one isn't used: Jellyfin's own place is newer then).
    @ObservationIgnored var handoff: (id: String, seconds: Double, source: String?, at: Date)?
    /// A video chosen while the line to the TV wasn't open yet (it opens a moment after the TV is
    /// picked, once Jellyfin's app has started on it): sent as soon as it is.
    @ObservationIgnored private var waiting: (item: JellyfinClient.Item, seconds: Double, queue: [JellyfinClient.Item], source: String?)?

    @ObservationIgnored private var channel: JellyCastChannel?
    @ObservationIgnored private weak var attachedSession: GCKCastSession?
    @ObservationIgnored fileprivate private(set) var connectionID = UUID()
    @ObservationIgnored private var playRequest = UUID()
    @ObservationIgnored private var lastTVPosition: Double?
    fileprivate func current(_ client: JellyfinClient, connection: UUID) -> Bool {
        guard !Task.isCancelled, connected, connection == connectionID, let live = JellySpace.client else { return false }
        return live.base == client.base && live.key == client.key
    }
    @ObservationIgnored private var server: TVFields?
    /// How many episodes after the one played the TV is sent (the rest of a season, up to this: it stopped
    /// after 20, and Cast messages have room for this many).
    static let queueLength = 100

    /// Rebuild the same queue on a track restart as on the initial handoff.
    static func episodeQueue(after item: JellyfinClient.Item, episodes: [JellyfinClient.Item]) -> [JellyfinClient.Item] {
        guard item.kind == "Episode", let series = item.SeriesId, let season = item.SeasonId,
              let at = episodes.firstIndex(where: { $0.Id == item.Id }) else { return [] }
        let remaining = episodes[(at + 1)...].filter { $0.SeriesId == series && $0.SeasonId == season }
        guard item.IndexNumber != nil else { return Array(remaining.prefix(JellyCast.queueLength)) }
        var queue: [JellyfinClient.Item] = []
        var previous = item
        while queue.count < JellyCast.queueLength,
              let next = JellyPlayerView.nextEpisode(after: previous, season: remaining, following: nil) {
            queue.append(next)
            previous = next
        }
        return queue
    }

    /// The fields being made (the sign-in may take a moment): a second ask waits for the same one.
    @ObservationIgnored private var making: Task<TVFields?, Never>?
    /// What every message carries: the server (an address the TV can reach), the sign-in, this device.
    private struct TVFields: Sendable {
        let user: String, token: String, address: String, serverID: String, version: String
        /// Whose sign-in this is (the server, the user and the phone's own sign-in to it).
        let owner: String
    }
    private static func owner(_ client: JellyfinClient, user: String?) -> String {
        client.place + "|" + (user ?? "") + "|" + String(client.key.hashValue)
    }
    private static let tvTokenKey = "tv-token", tvForKey = "jellyspace.cast.tvSignInFor"
    /// The diary (set as the app starts), and the video marked watched in it last.
    @ObservationIgnored weak var store: DiaryStore?
    @ObservationIgnored private var marked: String?
    @ObservationIgnored private var marking: UUID?
    private func newViewing() { marked = nil; marking = nil }

    /// Set up as the app starts (before any Cast button is made).
    static func setUp() {
        let options = GCKCastOptions(discoveryCriteria: GCKDiscoveryCriteria(applicationID: receiverID))
        options.physicalVolumeButtonsWillControlDeviceVolume = true
        GCKCastContext.setSharedInstanceWith(options)
        GCKCastContext.sharedInstance().sessionManager.add(shared)
    }

    /// The position now: the last report, plus the time since while it plays.
    func position(at date: Date = .now) -> Double {
        guard itemID != nil else { return 0 }
        let since = paused ? 0 : date.timeIntervalSince(reportedAt)
        return min(max(0, reported + since), duration > 0 ? duration : .infinity)
    }

    // MARK: Commands

    /// Plays this on the TV from a point (an episode with the rest of its season after it, so Next
    /// Episode and autoplay work there).
    /// `source`: the version of a film chosen on the phone (Jellyfin's media source); nil, its first.
    func play(_ item: JellyfinClient.Item, from seconds: Double, queue: [JellyfinClient.Item] = [], source: String? = nil) async {
        guard seconds.isFinite, seconds < Double(Int64.max) / 10_000_000 else { return }
        let request = UUID(), connection = connectionID
        playRequest = request
        waiting = nil
        guard connected, let client = JellySpace.client, let base = await serverFields(client),
              current(client, connection: connection), playRequest == request else { return }
        let serverID = base.serverID
        let stubs = ([item] + queue.filter { $0.Id != item.Id }).map { entry -> [String: Any] in
            ["Id": entry.Id, "ServerId": serverID, "Name": entry.Name ?? "", "Type": entry.kind, "MediaType": "Video", "IsFolder": false]
        }
        var options: [String: Any] = ["items": stubs, "startPositionTicks": Int64(max(0, seconds) * 10_000_000), "startIndex": 0]
        if let source { options["mediaSourceId"] = source }
        // Only playing once the TV has it: a message sent before its line was open went nowhere, yet the
        // video counted as playing (the phone stopped, the TV stayed on its pictures, and opening the
        // remote again didn't send it, the video being "on" already). Now it waits for the line.
        guard send("PlayNow", options: options, base: base) else {
            waiting = (item, seconds, queue, source)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, self.playRequest == request, self.waiting != nil else { return }
                self.waiting = nil
                self.problem = "The TV didn’t answer. Try casting again."
            }
            return
        }
        waiting = nil
        newViewing()
        lastTVPosition = nil
        itemID = item.Id
        title = item.kind == "Episode" ? (item.Name ?? "") : (item.Name ?? "")
        seriesName = item.SeriesName
        seriesID = item.SeriesId
        sent = [item] + queue.filter { $0.Id != item.Id }
        audioTrack = nil; subtitleTrack = nil; mediaSourceID = source; pendingAudio = nil; pendingSubtitle = nil
        duration = item.RunTimeTicks.map { Double($0) / 10_000_000 } ?? 0
        reported = seconds; reportedAt = .now; paused = false
        refreshNowPlaying()
    }
    func togglePause() {
        if let media {
            if paused { media.play() } else { media.pause() }
        } else {
            guard command(paused ? "Unpause" : "Pause") else { return }
        }
        reported = position(); reportedAt = .now
        paused.toggle()
        refreshNowPlaying()
    }
    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let target = min(max(0, seconds), duration > 0 ? duration : .infinity)
        if let media {
            let options = GCKMediaSeekOptions()
            options.interval = target
            options.resumeState = .unchanged
            media.seek(with: options)
        } else {
            guard command("Seek", options: ["position": target]) else { return }
        }
        reported = target; reportedAt = .now
        refreshNowPlaying()
    }
    /// Google's own media channel to the TV's player, once it plays something: pause, play and seek go
    /// there (every Cast receiver takes them, Jellyfin's included, and answers at once). Jellyfin's own
    /// messages are the way while nothing's loaded, and for what only Jellyfin knows (tracks, next).
    private var media: GCKRemoteMediaClient? {
        guard let client = GCKCastContext.sharedInstance().sessionManager.currentCastSession?.remoteMediaClient,
              client.mediaStatus != nil else { return nil }
        return client
    }
    func next() { command("NextTrack") }
    /// A Jellyfin stream index (its MediaStreams' Index); -1 turns subtitles off.
    /// Another audio track: the video sent again from where it is, with it (see restart).
    func setAudio(_ index: Int) {
        audioTrack = index; pendingAudio = (index, .now)
        Task { await restart() }
    }
    /// Another subtitle track (-1 off). A text one the TV lays over the picture as it plays; a picture one
    /// (PGS, DVD) the server burns into the video, so that goes the way of an audio change (`restarting`).
    func setSubtitle(_ index: Int, restarting: Bool) {
        subtitleTrack = index; pendingSubtitle = (index, .now)
        if restarting { Task { await restart() } } else { command("SetSubtitleStreamIndex", options: ["index": index]) }
    }
    /// The video sent to the TV again from where it is, with the chosen tracks, as a new cast starts it.
    /// Asked to change the stream in place (SetAudioStreamIndex), Jellyfin's receiver stopped the picture,
    /// and once the server had the new stream ready its idle pictures stayed over the video while the new
    /// sound played behind them. Sent afresh it shows the video as it does for any cast. The server still
    /// makes the new stream first (another audio track can't be played straight from the file), so it
    /// takes a moment.
    func restart() async {
        let connection = connectionID, request = playRequest
        guard connected, let id = itemID, let client = JellySpace.client, let base = await serverFields(client) else { return }
        var items = sent
        if let at = items.firstIndex(where: { $0.Id == id }) {
            items = Array(items[at...])
        } else {
            // Opened again (the app restarted): the video, and the episodes after it in its season.
            guard let item = try? await client.item(id) else { return }
            items = [item]
            if item.kind == "Episode", let series = item.SeriesId, let season = item.SeasonId,
               let episodes = try? await client.episodes(of: series, season: season, user: await JellyfinUser.id(client)) {
                items += Self.episodeQueue(after: item, episodes: episodes)
            }
        }
        let stubs = items.map { entry -> [String: Any] in
            ["Id": entry.Id, "ServerId": base.serverID, "Name": entry.Name ?? "", "Type": entry.kind, "MediaType": "Video", "IsFolder": false]
        }
        // The file named with the tracks (see mediaSourceID): the one the TV reported, else the video's
        // first version, else the video itself (a single-version video's file has its id).
        var source = mediaSourceID
        if source == nil, let info = try? await client.playerInfo(id, user: await JellyfinUser.id(client)) { source = info.MediaSources?.first?.Id }
        guard current(client, connection: connection), request == playRequest, itemID == id else { return }
        let at = position()
        guard at.isFinite, at < Double(Int64.max) / 10_000_000 else { return }
        var options: [String: Any] = ["items": stubs, "startPositionTicks": Int64(at * 10_000_000), "startIndex": 0,
                                      "mediaSourceId": source ?? id]
        if let audioTrack { options["audioStreamIndex"] = audioTrack }
        if let subtitleTrack { options["subtitleStreamIndex"] = subtitleTrack }
        guard send("PlayNow", options: options, base: base) else {
            problem = "The TV is reconnecting. Try changing tracks again."
            pendingAudio = nil; pendingSubtitle = nil
            return
        }
        reported = at; reportedAt = .now
    }
    /// Stops the video on the TV and leaves the Chromecast.
    func stopCasting() {
        command("Stop")
        GCKCastContext.sharedInstance().sessionManager.endSessionAndStopCasting(true)
    }

    @discardableResult private func command(_ name: String, options: [String: Any] = [:]) -> Bool {
        guard connected else { return false }
        let connection = connectionID, item = itemID
        if let base = server {
            guard send(name, options: options, base: base) else {
                problem = "The TV didn’t receive that command. Try again."
                return false
            }
            return true
        }
        // Still getting ready (just reconnected, the app opened again): sent once it is. A tap then was
        // dropped without a word, so the controls seemed not to work.
        guard let client = JellySpace.client else { return false }
        Task { [self] in
            guard let base = await serverFields(client), current(client, connection: connection), itemID == item else { return }
            if !send(name, options: options, base: base) { problem = "The TV didn’t receive that command. Try again." }
        }
        // Wait for the receiver’s actual position and state while reconnecting.
        return false
    }
    /// True once the message has gone to the TV (false: its line isn't open, or the send failed).
    @discardableResult private func send(_ name: String, options: [String: Any], base: TVFields) -> Bool {
        guard let client = JellySpace.client, base.owner == Self.owner(client, user: JellyfinUser.cached(client)) else { return false }
        var message: [String: Any] = ["userId": base.user, "deviceId": JellyDevice.id, "accessToken": base.token, "serverAddress": base.address,
                                      "serverId": base.serverID, "serverVersion": base.version]
        message["command"] = name
        message["options"] = options
        message["receiverName"] = deviceName ?? ""
        guard let channel, channel.isConnected, let data = try? JSONSerialization.data(withJSONObject: message),
              let text = String(data: data, encoding: .utf8) else { return false }
        return channel.sendTextMessage(text, error: nil)
    }
    /// The line to the TV opened: a video chosen before it goes now.
    fileprivate func channelOpened(_ sender: ObjectIdentifier) {
        guard let channel, ObjectIdentifier(channel) == sender else { return }
        let connection = connectionID
        Task { [self] in
            guard let client = JellySpace.client, let base = await serverFields(client),
                  current(client, connection: connection), send("Identify", options: [:], base: base) else { return }
            if let waiting {
                self.waiting = nil
                await play(waiting.item, from: waiting.seconds, queue: waiting.queue, source: waiting.source)
            }
        }
    }
    /// Whether the TV has an episode after the one it plays, from what it was sent (nil: not known, as
    /// after the app opened again).
    var hasQueuedNext: Bool? {
        guard let id = itemID, let at = sent.firstIndex(where: { $0.Id == id }) else { return nil }
        return at + 1 < sent.count
    }

    /// What every message carries. Made once a session.
    private func serverFields(_ client: JellyfinClient) async -> TVFields? {
        let connection = connectionID
        if let server {
            let user = await JellyfinUser.id(client)
            guard current(client, connection: connection) else { return nil }
            if server.owner == Self.owner(client, user: user) { return server }
            // Signed in to Jellyfin as someone else (or to another server) since the TV was signed in: it
            // went on getting the earlier account's sign-in. What it plays was that account's, so casting
            // stops; the TV is signed in afresh the next time.
            self.server = nil
            if itemID != nil {
                problem = "Casting stopped: you’re signed in to Jellyfin as someone else now."
                GCKCastContext.sharedInstance().sessionManager.endSessionAndStopCasting(true)
                return nil
            }
        }
        if let making { return await making.value }
        let task = Task { await self.makeFields(client) }
        making = task
        let fields = await task.value
        guard connection == connectionID else { return nil }
        making = nil
        return current(client, connection: connection) ? fields : nil
    }
    private func makeFields(_ client: JellyfinClient) async -> TVFields? {
        guard let user = await JellyfinUser.id(client) else { return nil }
        guard let token = await tvSignIn(client, user: user) else {
            // Quick Connect off on a server that answers: only your own sign-in can go to the TV. Otherwise
            // the server didn't answer, or refused.
            let answers = (try? await client.publicInfo()) != nil
            let disabled = answers ? !(await JellyAuth.quickConnectEnabled(client.base)) : false
            guard !Task.isCancelled else { return nil }
            if disabled {
                problem = "To cast, sign in to Jellyfin as yourself in Settings → JellySpace"
            } else {
                problem = "The TV couldn't be signed in to your server"
            }
            return nil
        }
        let info = try? await client.publicInfo()
        var address = client.base.absoluteString
        // A localhost address means nothing to the TV: the server's own address on the network instead.
        if let host = client.base.host(), host == "localhost" || host.hasPrefix("127.") || host == "::1", let local = info?.LocalAddress {
            address = local
        }
        if address.hasSuffix("/") { address.removeLast() }
        let fields = TVFields(user: user, token: token, address: address, serverID: info?.Id ?? "", version: info?.Version ?? "",
                              owner: Self.owner(client, user: user))
        guard !Task.isCancelled, let live = JellySpace.client,
              Self.owner(live, user: JellyfinUser.cached(live)) == fields.owner else { return nil }
        server = fields
        return fields
    }
    /// The sign-in the TV uses. Jellyfin's receiver asks for the video as the signed-in user, and the
    /// server's API key is no user: the server refused, the receiver said nothing, and the TV stayed on
    /// its pictures. Signed in as you in JellySpace, that sign-in; with the API key, one of the TV's own
    /// as the user JellySpace watches as (made once with Quick Connect, kept, made again if it's removed).
    private func tvSignIn(_ client: JellyfinClient, user: String) async -> String? {
        if JellyAccount.token != nil { return client.key }
        let owner = client.place + "|" + user
        if UserDefaults.standard.string(forKey: Self.tvForKey) == owner, let saved = JellySecrets.read(Self.tvTokenKey),
           await JellyAuth.tvSignInWorks(client.base, token: saved) != false {
            return saved
        }
        guard !Task.isCancelled, let session = try? await JellyAuth.signInForTV(client.base, apiKey: client.key, user: user), !Task.isCancelled else { return nil }
        JellySecrets.write(Self.tvTokenKey, session.AccessToken)
        UserDefaults.standard.set(owner, forKey: Self.tvForKey)
        return session.AccessToken
    }

    // MARK: The TV's side

    fileprivate func attach(_ session: GCKCastSession) {
        if attachedSession === session, let channel {
            if channel.isConnected { channelOpened(ObjectIdentifier(channel)) }
            return
        }
        detach()
        attachedSession = session
        deviceName = session.device.friendlyName ?? "Chromecast"
        let channel = JellyCastChannel(namespace: Self.namespace)
        self.channel = channel
        problem = nil
        session.add(channel)
    }
    fileprivate func detach() {
        connectionID = UUID(); playRequest = UUID(); handoff = nil
        attachedSession = nil; lastTVPosition = nil
        making?.cancel()
        newViewing()
        deviceName = nil; itemID = nil; title = ""; seriesName = nil; seriesID = nil; duration = 0; paused = false; reported = 0
        channel = nil; server = nil; making = nil
        audioTrack = nil; subtitleTrack = nil; sent = []; mediaSourceID = nil; pendingAudio = nil; pendingSubtitle = nil
        waiting = nil
        nowPlaying.end()
    }
    /// The Now Playing card follows what the TV plays (see JellyCastNowPlaying), and goes once nothing does.
    /// JellySpace's own music keeps the card while it plays.
    private func refreshNowPlaying() {
        guard connected, let id = itemID, let client = JellySpace.client else { nowPlaying.end(); return }
        if !nowPlaying.active {
            guard !JellyMusic.shared.playing else { return }
            nowPlaying.begin(JellyCastNowPlaying.Actions(
                play: { [weak self] play in
                    guard let self else { return }
                    if play == nil || play == self.paused { self.togglePause() }
                },
                seek: { [weak self] in self?.seek(to: $0) },
                position: { [weak self] in self?.position() ?? 0 },
                next: { [weak self] in self?.next() }))
        }
        nowPlaying.update(.init(title: title.isEmpty ? (seriesName ?? "Casting") : title,
                                subtitle: [seriesName, deviceName].compactMap { $0 }.joined(separator: " · "),
                                duration: duration, position: position(), paused: paused,
                                artwork: JellyfinClient.imageURL(base: client.base, item: seriesID ?? id, type: "Primary", tag: nil, width: 600)))
    }
    /// Whether a track the TV reports is taken: not while one just chosen on the phone isn't playing yet
    /// (for up to two minutes, as the server makes the new stream).
    private static func takes(_ reported: Int, pending: inout (index: Int, at: Date)?) -> Bool {
        guard let chosen = pending else { return true }
        guard reported == chosen.index || Date.now.timeIntervalSince(chosen.at) > 120 else { return false }
        pending = nil
        return true
    }
    /// A message from the TV: what it's playing, where, paused or not; or what went wrong.
    fileprivate func receive(_ text: String, from sender: ObjectIdentifier) {
        guard let channel, ObjectIdentifier(channel) == sender else { return }
        guard let data = text.data(using: .utf8), let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = message["type"] as? String else { return }
        defer { refreshNowPlaying() }
        switch type {
        case "playbackstart", "playbackprogress":
            guard let state = message["data"] as? [String: Any] else { return }
            if type == "playbackstart" {
                problem = nil
                if marked != nil { newViewing(); lastTVPosition = nil; reported = 0; reportedAt = .now }
            }
            if let item = state["NowPlayingItem"] as? [String: Any] {
                if let id = item["Id"] as? String, id != itemID {
                    newViewing()
                    lastTVPosition = nil
                    audioTrack = nil; subtitleTrack = nil; mediaSourceID = nil
                    pendingAudio = nil; pendingSubtitle = nil
                    itemID = id
                    duration = 0
                    reported = 0
                    reportedAt = .now
                }
                if let name = item["Name"] as? String { title = name }
                seriesName = item["SeriesName"] as? String
                seriesID = item["SeriesId"] as? String
                if let ticks = (item["RunTimeTicks"] as? NSNumber)?.doubleValue, ticks > 0 { duration = ticks / 10_000_000 }
            }
            if let play = state["PlayState"] as? [String: Any] {
                if let source = play["MediaSourceId"] as? String, !source.isEmpty { mediaSourceID = source }
                if let audio = (play["AudioStreamIndex"] as? NSNumber)?.intValue, Self.takes(audio, pending: &pendingAudio) { audioTrack = audio }
                if let subtitle = (play["SubtitleStreamIndex"] as? NSNumber)?.intValue, Self.takes(subtitle, pending: &pendingSubtitle) { subtitleTrack = subtitle }
                if let seconds = Self.confirmedPosition(ticks: (play["PositionTicks"] as? NSNumber)?.doubleValue, last: nil) {
                    reported = seconds; lastTVPosition = seconds; reportedAt = .now
                }
                if let isPaused = play["IsPaused"] as? Bool { paused = isPaused }
            }
            if let lastTVPosition { markFinished(at: lastTVPosition) }
        case "playbackstop":
            let stop = message["data"] as? [String: Any]
            if let stopped = stop?["ItemId"] as? String, stopped != itemID { return }
            let ticks = (stop?["PositionTicks"] as? NSNumber)?.doubleValue
            // A disconnected TV can be minutes behind the extrapolated clock on the phone.
            if let seconds = Self.confirmedPosition(ticks: ticks, last: lastTVPosition) { markFinished(at: seconds, ended: true) }
            lastTVPosition = nil
            itemID = nil; paused = false
        case "playbackerror", "connectionerror":
            // The receiver's reason is in "message" (a code from the server, or nothing).
            problem = Self.problem(type: type, detail: message["message"] as? String ?? message["data"] as? String)
        default:
            break
        }
    }
    nonisolated static func confirmedPosition(ticks: Double?, last: Double?) -> Double? {
        guard let seconds = ticks.map({ $0 / 10_000_000 }) ?? last, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    /// What went wrong on the TV, in words.
    nonisolated static func problem(type: String, detail: String?) -> String? {
        let code = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch type {
        case "connectionerror": return "The TV couldn't reach your server"
        case "playbackerror":
            switch code {
            case "NoCompatibleStream": return "The TV can't play this file, and your server couldn't convert it for the TV"
            case "NotAllowed": return "Your Jellyfin user isn't allowed to play this"
            case "RateLimitExceeded": return "Your server is busy. Try again in a moment"
            case "": return "The TV couldn't play this"
            default: return "The TV couldn't play this (\(code))"
            }
        default: return nil
        }
    }
    /// At 90% on the TV: watched in the diary, once, as the phone's own player marks it (Jellyfin hears
    /// it from the TV itself).
    private func markFinished(at seconds: Double, ended: Bool = false) {
        guard marking == nil, let id = itemID, marked != id, JellyDiary.finished(seconds, duration: duration, ended: ended),
              UserDefaults.standard.object(forKey: JellyPrefs.diaryKey) as? Bool ?? true,
              let store, let client = JellySpace.client,
              server?.owner == Self.owner(client, user: JellyfinUser.cached(client)) else { return }
        let run = UUID(), session = store.sessionRevision
        marking = run
        Task {
            defer { if marking == run { marking = nil } }
            guard session == store.sessionRevision else { return }
            let result = await JellyDiary.finish(id, client: client, store: store)
            guard marking == run else { return }
            switch result {
            case .done, .skipped: marked = id
            case .unmatched(let note), .conflict(let note):
                marked = id
                problem = note
            case .retry(let note):
                problem = note
                try? await Task.sleep(for: .seconds(30))
            case .cancelled, .unreachable: break
            }
        }
    }
}

extension JellyCast: @preconcurrency GCKSessionManagerListener {
    func sessionManager(_ sessionManager: GCKSessionManager, didStart session: GCKSession) {
        if let cast = session as? GCKCastSession { attach(cast) }
    }
    func sessionManager(_ sessionManager: GCKSessionManager, didResumeSession session: GCKSession) {
        if let cast = session as? GCKCastSession { attach(cast) }
    }
    func sessionManager(_ sessionManager: GCKSessionManager, didEnd session: GCKSession, withError error: Error?) {
        guard attachedSession === session else { return }
        detach()
    }
    func sessionManager(_ sessionManager: GCKSessionManager, didFailToStart session: GCKSession, withError error: Error) {
        guard attachedSession == nil || attachedSession === session else { return }
        problem = "Couldn't connect to the Chromecast"
        detach()
    }
}

/// The receiver's message channel: what the TV sends goes to JellyCast (on the main thread, where the
/// Cast SDK calls in).
final class JellyCastChannel: GCKCastChannel {
    override func didReceiveTextMessage(_ message: String) {
        let sender = ObjectIdentifier(self)
        MainActor.assumeIsolated { JellyCast.shared.receive(message, from: sender) }
    }
    override func didConnect() {
        let sender = ObjectIdentifier(self)
        MainActor.assumeIsolated { JellyCast.shared.channelOpened(sender) }
    }
}

/// Google's Cast button: the Chromecasts on your Wi-Fi to choose from (it finds them after its
/// first tap, when iOS asks to use the local network).
struct JellyCastButton: UIViewRepresentable {
    var tint: UIColor = .white
    func makeUIView(context: Context) -> GCKUICastButton {
        let button = GCKUICastButton(frame: CGRect(x: 0, y: 0, width: 24, height: 24))
        button.tintColor = tint
        return button
    }
    func updateUIView(_ button: GCKUICastButton, context: Context) { button.tintColor = tint }
}

/// While casting: the player as a remote. What's playing and on which TV, play or pause, 15 seconds
/// back or on, the bar, Audio & Subtitles, Next Episode, and Stop casting. Closing it leaves the TV
/// playing (the casting bar brings it back).
struct JellyCastRemote: View {
    /// What to send to the TV (nil: control whatever it plays now).
    let playback: JellyPlayback?
    var handoff: Double? = nil
    let close: () -> Void
    @State private var audio: [Track] = []
    @State private var subtitles: [Track] = []
    @State private var scrub: Double?
    @State private var hasNext = false

    struct Track: Identifiable, Hashable {
        let id: Int
        let name: String
        /// A picture subtitle (PGS, DVD, DVB): burned into the video by the server.
        var picture = false
    }
    /// Subtitle formats that are pictures, not text.
    static let pictureSubtitles: Set<String> = ["pgssub", "hdmv_pgs_subtitle", "pgs", "dvdsub", "dvd_subtitle", "vobsub", "dvbsub", "dvb_subtitle", "xsub"]

    var body: some View {
        let cast = JellyCast.shared
        ZStack {
            Color.black.ignoresSafeArea()
            if let client = JellySpace.client, let id = cast.itemID ?? playback?.id {
                // Filling the screen without setting its width: the picture (wider than the phone) set the
                // remote's width, so its sides were off the screen (Audio & Subtitles, Stop casting, the times).
                Color.clear.overlay {
                    JellyImage(url: JellyfinClient.imageURL(base: client.base, item: playback?.item.SeriesId ?? cast.seriesID ?? id, type: "Backdrop", tag: nil, width: 900))
                }
                .clipped().ignoresSafeArea().blur(radius: 30).opacity(0.35)
            }
            VStack(spacing: 18) {
                HStack {
                    Button(action: close) {
                        Image(systemName: "chevron.down").font(.app(size: 18, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close the remote")
                    Spacer()
                    JellyCastButton().frame(width: 44, height: 44)
                }
                Spacer()
                Image(systemName: "tv").font(.app(size: 54, weight: .light)).foregroundStyle(.white.opacity(0.85))
                Text("Playing on " + (cast.deviceName ?? "TV")).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white.opacity(0.8))
                VStack(spacing: 4) {
                    Text(cast.title.isEmpty ? (playback?.title ?? "") : cast.title)
                        .font(.app(size: 22, weight: .bold)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(1)
                    if let series = cast.seriesName ?? playback?.item.SeriesName {
                        Text(series).font(.app(size: 15)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                if let problem = cast.problem {
                    Text(problem).font(.app(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 8).background(.red.opacity(0.6), in: Capsule())
                }
                Spacer()
                JellyCastProgress(scrub: $scrub)
                HStack(spacing: 44) {
                    Button { cast.seek(to: cast.position() - 15) } label: { Image(systemName: "gobackward.15") }.accessibilityLabel("Back 15 seconds")
                    Button { cast.togglePause() } label: { Image(systemName: cast.paused ? "play.fill" : "pause.fill").font(.app(size: 40)) }
                        .accessibilityLabel(cast.paused ? "Play" : "Pause")
                    Button { cast.seek(to: cast.position() + 15) } label: { Image(systemName: "goforward.15") }.accessibilityLabel("On 15 seconds")
                }
                .font(.app(size: 30, weight: .medium)).foregroundStyle(.white).buttonStyle(.plain)
                // Round buttons with their names under them, sharing the width: three pills side by side
                // were wider than the screen (cut off at both edges, and the bar's times pushed off it).
                HStack(alignment: .top, spacing: 8) {
                    if !audio.isEmpty || !subtitles.isEmpty {
                        JellyCastTracksMenu(audio: audio, subtitles: subtitles, audioIndex: cast.audioTrack, subtitleIndex: cast.subtitleTrack) { kind, index in
                            if kind == "Audio" {
                                JellyCast.shared.setAudio(index)
                            } else {
                                // The TV switches a text subtitle itself only off, or between the ones it was sent
                                // with the video: it's sent them only when a subtitle was on as the video loaded, so
                                // turning one on from off did nothing. Those, and any picture subtitle (the server
                                // burns it in), send the video again with it.
                                let picture = { (id: Int?) in subtitles.first { $0.id == id }?.picture ?? false }
                                let current = cast.subtitleTrack
                                let inPlace = !picture(index) && !picture(current) && (index == -1 || (current ?? -1) >= 0)
                                JellyCast.shared.setSubtitle(index, restarting: !inPlace)
                            }
                        }
                        .steady()
                        .frame(maxWidth: .infinity)
                    }
                    if hasNext {
                        roundButton("Next Episode", symbol: "forward.end") { cast.next() }
                    }
                    roundButton("Stop casting", symbol: "xmark.circle", tint: .red) {
                        cast.stopCasting()
                        close()
                    }
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 24)
        }
        .preferredColorScheme(.dark)
        .task(id: playback?.id) { await start() }
        .task(id: cast.itemID) { await loadTracks(); await findNext() }
        .onChange(of: cast.connected) { _, connected in if !connected { close() } }
    }

    private func roundButton(_ title: String, symbol: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) { JellyCastRound(title: title, symbol: symbol, tint: tint) }
            .buttonStyle(.plain).frame(maxWidth: .infinity)
    }

    /// Sends the video to the TV unless it's playing it already: from where the phone's player was,
    /// else from where you stopped (an episode with the rest of its season after it).
    private func start() async {
        let cast = JellyCast.shared
        let connection = cast.connectionID
        guard let playback, cast.itemID != playback.id, let client = JellySpace.client else { return }
        let user = await JellyfinUser.id(client)
        guard cast.current(client, connection: connection), cast.itemID != playback.id,
              JellyfinUser.cached(client) == user else { return }
        var seconds = 0.0, source = playback.source
        // The phone's player just closed on this video: there, in the version it played. Kept only for a
        // few seconds and used once: an old one (stopped at 10 minutes, watched on elsewhere since)
        // put the TV back at 10 minutes over Jellyfin's newer place.
        var handoff = cast.handoff
        if let seconds = self.handoff {
            handoff = (playback.id, seconds, playback.source, .now)
        }
        if let found = handoff, found.id != playback.id || Date.now.timeIntervalSince(found.at) >= 10 { handoff = nil }
        cast.handoff = nil
        let item = playback.item
        // Where you stopped (Settings → JellySpace → Resume; off, the start) and the rest of the season,
        // asked for together: one waited for the other before the TV could start.
        let useSaved = handoff == nil && (UserDefaults.standard.object(forKey: JellyPrefs.resumeKey) as? Bool ?? true)
        let id = playback.id
        async let saved = JellyPlaybackWrites.savedSeconds(client, id: id, user: user, wanted: useSaved)
        async let following = Self.following(item, client: client, user: user)
        if let handoff {
            seconds = handoff.seconds
            source = handoff.source ?? source
        } else {
            seconds = await saved ?? 0
        }
        let queue = await following
        guard cast.current(client, connection: connection), cast.itemID != playback.id,
              JellyfinUser.cached(client) == user else { return }
        hasNext = !queue.isEmpty
        await cast.play(item, from: seconds, queue: queue, source: source)
    }
    /// An episode's followers in its season (the TV's queue, for Next Episode and autoplay there).
    private static func following(_ item: JellyfinClient.Item, client: JellyfinClient, user: String?) async -> [JellyfinClient.Item] {
        guard item.kind == "Episode", let series = item.SeriesId, let season = item.SeasonId,
              let episodes = try? await client.episodes(of: series, season: season, user: user) else { return [] }
        return JellyCast.episodeQueue(after: item, episodes: episodes)
    }
    /// Whether the TV has an episode after the one it plays now (it was sent the rest of the season): Next
    /// Episode was missing when the remote was opened from the casting bar, and stayed after the last one.
    private func findNext() async {
        // From what the TV was sent, when that's known (after its last queued episode there's no next).
        if let queued = JellyCast.shared.hasQueuedNext { hasNext = queued; return }
        guard let client = JellySpace.client, let id = JellyCast.shared.itemID else { return }
        let user = await JellyfinUser.id(client)
        guard let item = try? await client.item(id), item.Id == id else { return }
        let queue = await Self.following(item, client: client, user: user)
        guard !Task.isCancelled, JellyCast.shared.itemID == id else { return }
        hasNext = !queue.isEmpty
    }

    /// The audio and subtitle tracks of what's playing (Jellyfin's stream indexes, which the TV takes).
    private func loadTracks() async {
        guard let client = JellySpace.client, let id = JellyCast.shared.itemID ?? playback?.id else { return }
        let user = await JellyfinUser.id(client)
        // The tracks of the version the TV plays (the menu described the first version's, whatever played).
        let source = JellyCast.shared.mediaSourceID
        audio = []; subtitles = []; hasNext = false
        guard let info = try? await client.playerInfo(id, user: user),
              !Task.isCancelled, id == (JellyCast.shared.itemID ?? playback?.id),
              let streams = (info.MediaSources?.first { $0.Id == source } ?? info.MediaSources?.first)?.MediaStreams else { return }
        audio = streams.filter { $0.kind == "Audio" }.map { Track(id: $0.Index, name: $0.DisplayTitle ?? $0.Language ?? "Audio \($0.Index)") }
        subtitles = streams.filter { $0.kind == "Subtitle" }.map {
            Track(id: $0.Index, name: $0.DisplayTitle ?? $0.Language ?? "Subtitles \($0.Index)", picture: Self.pictureSubtitles.contains(($0.Codec ?? "").lowercased()))
        }
    }
}

/// The remote's bar and times, redrawn once a second on their own (the rest of the remote doesn't).
private struct JellyCastProgress: View {
    @Binding var scrub: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let cast = JellyCast.shared
            let now = scrub ?? cast.position(at: context.date), total = max(cast.duration, 1)
            VStack(spacing: 6) {
                Slider(value: Binding(get: { now }, set: { scrub = $0 }), in: 0...total, onEditingChanged: { editing in
                    if !editing, let target = scrub { cast.seek(to: target); scrub = nil }
                })
                .tint(Color(red: 0.89, green: 0.16, blue: 0.16))
                .disabled(cast.duration <= 0)
                HStack {
                    Text(JellyPlayerView.clock(now))
                    Spacer()
                    Text("-" + JellyPlayerView.clock(max(0, cast.duration - now)))
                }
                .font(.app(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

/// Audio & Subtitles on the TV: a menu of its own, drawn again only when the tracks or choices change.
private struct JellyCastTracksMenu: View, Equatable {
    let audio: [JellyCastRemote.Track]
    let subtitles: [JellyCastRemote.Track]
    let audioIndex: Int?
    let subtitleIndex: Int?
    let choose: @MainActor (String, Int) -> Void

    nonisolated static func == (lhs: JellyCastTracksMenu, rhs: JellyCastTracksMenu) -> Bool {
        lhs.audio == rhs.audio && lhs.subtitles == rhs.subtitles && lhs.audioIndex == rhs.audioIndex && lhs.subtitleIndex == rhs.subtitleIndex
    }

    var body: some View {
        Menu {
            if audio.count > 1 {
                Picker("Audio", selection: Binding(get: { audioIndex ?? -2 }, set: { choose("Audio", $0) })) {
                    ForEach(audio) { Text($0.name).tag($0.id) }
                }
            }
            if !subtitles.isEmpty {
                Picker("Subtitles", selection: Binding(get: { subtitleIndex ?? -2 }, set: { choose("Subtitle", $0) })) {
                    Text("Off").tag(-1)
                    ForEach(subtitles) { Text($0.name).tag($0.id) }
                }
            }
        } label: {
            JellyCastRound(title: "Audio & Subtitles", symbol: "captions.bubble")
        }
    }
}

/// One of the remote's bottom buttons: a round icon with its name under it.
private struct JellyCastRound: View {
    let title: String
    let symbol: String
    var tint: Color = .white

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.app(size: 19, weight: .semibold))
                .frame(width: 48, height: 48).background(.white.opacity(0.15), in: Circle())
            Text(title).font(.app(size: 13, weight: .semibold)).multilineTextAlignment(.center).lineLimit(1)
        }
        .foregroundStyle(tint).frame(maxWidth: .infinity).contentShape(Rectangle())
    }
}

/// While casting, on JellySpace's pages: what the TV plays and on which TV, play or pause; a tap opens
/// the remote.
struct JellyCastBar: View {
    @State private var open = false
    var body: some View {
        let cast = JellyCast.shared
        if cast.connected, cast.itemID != nil {
            HStack(spacing: 12) {
                Image(systemName: "tv").font(.app(size: 20)).foregroundStyle(HomeStyle.secondary).frame(width: 42, height: 42)
                    .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(cast.title).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                    Label(cast.deviceName ?? "TV", systemImage: "dot.radiowaves.left.and.right").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Button { cast.togglePause() } label: {
                    Image(systemName: cast.paused ? "play.fill" : "pause.fill").font(.app(size: 18)).foregroundStyle(HomeStyle.primary)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(cast.paused ? "Play on the TV" : "Pause on the TV")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle()).onTapGesture { open = true }
            .padding(.horizontal, 12)
            .accessibilityIdentifier("jellyspace-cast-bar")
            .steadyCover(isPresented: $open) { JellyCastRemote(playback: nil) { open = false }.jellyFaceLock() }
        }
    }
}
