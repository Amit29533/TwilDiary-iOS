import AetherEngine
import CryptoKit
import Foundation
import Observation
import os
import TwilDiaryCore

// MARK: Streaming quality

/// How a video is sent: the file as it is, or made smaller by the server for a slow connection.
enum JellyQuality: String, CaseIterable, Sendable {
    case original, p1080, p720, p480
    static let wifiKey = "jellyspace.quality.wifi", cellularKey = "jellyspace.quality.cellular"
    var title: String {
        switch self {
        case .original: "Original"
        case .p1080: "1080p · 8 Mbps"
        case .p720: "720p · 4 Mbps"
        case .p480: "480p · 1.5 Mbps"
        }
    }
    var height: Int { switch self { case .original: 0; case .p1080: 1080; case .p720: 720; case .p480: 480 } }
    /// Bits a second, the sound included.
    var bitrate: Int { switch self { case .original: 0; case .p1080: 8_000_000; case .p720: 4_000_000; case .p480: 1_500_000 } }
    /// The one Settings has for this connection.
    static func chosen(metered: Bool, defaults: UserDefaults = .standard) -> JellyQuality {
        defaults.string(forKey: metered ? cellularKey : wifiKey).flatMap(JellyQuality.init) ?? .original
    }
    /// A file already as small as asked is played as it is.
    func helps(height: Int?, bitrate: Int?) -> Bool {
        guard self != .original else { return false }
        if let bitrate, bitrate > 0 { return bitrate > self.bitrate * 11 / 10 }
        return (height ?? 2160) > self.height
    }
}

extension JellyfinClient {
    /// The video remade by the server at a quality, in pieces (HLS). `session` names it, so the server can be
    /// told when it's no longer wanted.
    func transcodeURL(_ id: String, source: String?, quality: JellyQuality, audio: Int?, session: String) -> URL? {
        var components = URLComponents(url: base.appending(path: "Videos/\(id)/master.m3u8"), resolvingAgainstBaseURL: false)
        let sound = quality == .p480 ? 128_000 : 192_000
        var query = [("MediaSourceId", source ?? id), ("DeviceId", JellyDevice.id), ("PlaySessionId", session), (Self.keyName, key), ("VideoCodec", "h264"),
                     ("AudioCodec", "aac"), ("VideoBitrate", String(quality.bitrate - sound)), ("AudioBitrate", String(sound)),
                     ("MaxHeight", String(quality.height)), ("TranscodingMaxAudioChannels", "2"), ("SegmentContainer", "ts"), ("MinSegments", "1"),
                     ("BreakOnNonKeyFrames", "true"), ("RequireAvc", "true"), ("SubtitleMethod", "External"), ("TranscodeReasons", "ContainerBitrateExceedsLimit")]
        if let audio { query.append(("AudioStreamIndex", String(audio))) }
        components?.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        return components?.url
    }
    func stopTranscode(session: String) async {
        try? await post("Videos/ActiveEncodings", [URLQueryItem(name: "deviceId", value: JellyDevice.id), URLQueryItem(name: "playSessionId", value: session)],
                        body: nil, method: "DELETE")
    }
}

// MARK: Downloads

/// A video kept on the phone, with what the player needs to play it with no connection.
struct JellyDownload: Codable, Identifiable, Sendable {
    enum State: String, Codable, Sendable { case waiting, loading, paused, done, failed }
    struct Subtitle: Codable, Sendable { let file: String; let name: String?; let language: String?; let forced: Bool; let standard: Bool; let format: String }
    /// The item's own id, unless another server's download has the same one (Jellyfin makes ids from the
    /// file's path, so two servers with the same folders share them).
    var id: String { key ?? item.Id }
    var item: JellyfinClient.Item
    /// The server it's from, its user, and the file's version there.
    var place: String
    var source: String?
    var info: JellyfinClient.PlayerInfo?
    var state: State = .waiting
    /// The video's name in the downloads folder.
    var file: String
    var bytes: Int64 = 0
    var total: Int64 = 0
    var added = Date.now
    var note: String?
    var subtitles: [Subtitle] = []
    /// Watched to the end from here (the saved item is as it was when it was downloaded).
    var seen: Bool?
    var watched: Bool { seen == true || item.UserData?.Played == true }
    var key: String?
    /// This time it was added: what iOS still says of one removed since isn't about this one.
    var attempt: String?
    /// Whether mobile data was allowed as its transfer began (iOS keeps that with what it can carry on from).
    var cellular: Bool?

    var share: Double { total > 0 ? min(1, Double(bytes) / Double(total)) : 0 }
    /// "1.2 GB", "340 MB of 1.2 GB", "Paused · 340 MB of 1.2 GB".
    var line: String {
        let size = { (count: Int64) in ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
        let so = total > 0 ? size(bytes) + " of " + size(total) : bytes > 0 ? size(bytes) : nil
        switch state {
        case .done: return size(max(bytes, total))
        case .loading: return so ?? "Starting"
        case .waiting: return note ?? "Waiting"
        case .paused: return ["Paused", so].compactMap { $0 }.joined(separator: " · ")
        case .failed: return note ?? "Couldn’t download"
        }
    }
}

/// Downloads carry on with the app closed (iOS does them), two at a time.
@MainActor @Observable final class JellyDownloads {
    static let shared = JellyDownloads()
    nonisolated static let cellularKey = "jellyspace.downloads.cellular", tidyKey = "jellyspace.downloads.tidy"
    nonisolated static let session = "com.amit29533.TwilDiary.jellyspace.downloads"
    nonisolated static let log = Logger(subsystem: "com.amit29533.TwilDiary.player", category: "downloads")
    nonisolated static var folder: URL { URL.applicationSupportDirectory.appending(path: "JellyDownloads", directoryHint: .isDirectory) }
    private nonisolated static var listFile: URL { folder.appending(path: "downloads.json") }

    private(set) var list: [JellyDownload] = []
    /// Said once when something couldn't start.
    var problem: String?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private let link = JellyDownloadLink()
    @ObservationIgnored private lazy var urls: URLSession = {
        let settings = URLSessionConfiguration.background(withIdentifier: Self.session)
        settings.sessionSendsLaunchEvents = true
        settings.isDiscretionary = false
        settings.httpMaximumConnectionsPerHost = 2
        settings.waitsForConnectivity = true
        return URLSession(configuration: settings, delegate: link, delegateQueue: nil)
    }()
    @ObservationIgnored private var begun = false
    /// Whose details are being asked for now.
    @ObservationIgnored private var preparing: Set<String> = []

    private init() { list = BackgroundFiles.load([JellyDownload].self, from: Self.listFile) ?? [] }
    /// Back to what was under way as the app opens (nothing is made when nothing was ever downloaded).
    /// `opened`: on screen, rather than woken by iOS.
    func begin(opened: Bool = false) {
        // Started before the iPhone was unlocked: the list couldn't be read, and it's kept from being saved over.
        if opened, BackgroundFiles.isUnread(Self.listFile) {
            list = (BackgroundFiles.load([JellyDownload].self, from: Self.listFile, unlocked: true) ?? []).filter { kept($0.id) == nil } + list
        }
        guard !begun else { if opened { carryOn() }; return }
        guard !list.isEmpty else { return }
        begun = true
        Task {
            for task in await urls.allTasks {
                guard let task = task as? URLSessionDownloadTask, let parts = task.taskDescription.flatMap(Self.taskParts) else { continue }
                if let entry = kept(parts.id), entry.attempt == parts.attempt { tasks[parts.id] = task } else { task.cancel() }
            }
            // Those iOS stopped (the app was swiped away) hand over how far they got first.
            try? await Task.sleep(for: .milliseconds(400))
            // One that had all come as the app was closed, before it was put in its place.
            for entry in list where entry.state != .done {
                let staged = Self.staged(entry.id, entry.attempt)
                guard let size = try? FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int64, size > 0 else { continue }
                ended(entry.id, attempt: entry.attempt, staged: staged, bytes: size, problem: nil)
            }
            for entry in list where (entry.state == .loading || entry.state == .waiting) && tasks[entry.id] == nil { load(entry.id) }
            for entry in list where entry.state == .done && !FileManager.default.fileExists(atPath: Self.folder.appending(path: entry.file).path) {
                change(entry.id) { $0.state = .failed; $0.note = Self.gone }
            }
        }
    }

    /// Those left waiting, on the server now in use.
    func carryOn() {
        for entry in list where entry.state == .waiting && tasks[entry.id] == nil && !preparing.contains(Self.turn(entry)) { load(entry.id) }
    }
    /// Woken by iOS for a finished download: joined again, and given a moment to put it away.
    func woken() async {
        begin()
        try? await Task.sleep(for: .seconds(3))
        await BackgroundFiles.finish()
    }

    // What's here

    /// An item's download from this server (nil: the one in use), or from one that's no longer connected.
    static func find(_ item: String, at place: String?, in list: [JellyDownload], known: (String) -> Bool) -> JellyDownload? {
        let same = list.filter { $0.item.Id == item }
        guard let place else { return same.first }
        return same.first { $0.place == place } ?? same.first { !known($0.place) }
    }
    func entry(_ item: String, at place: String? = nil) -> JellyDownload? {
        Self.find(item, at: place ?? JellySpace.client?.place, in: list) { JellyServers.shared.client($0) != nil }
    }
    /// A download by its own id in the list.
    private func kept(_ id: String) -> JellyDownload? { list.first { $0.id == id } }
    /// The video on the phone, when it's all here.
    func file(_ item: String, at place: String? = nil, source: String? = nil) -> URL? {
        guard let entry = entry(item, at: place), entry.state == .done, source == nil || entry.source == nil || source == entry.source else { return nil }
        let file = Self.folder.appending(path: entry.file)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
    /// Whether a finished one's file is still there; the row says so when it isn't (it was streamed instead,
    /// on mobile data or not at all).
    func check(_ entry: JellyDownload) -> Bool {
        guard entry.state == .done else { return false }
        guard !FileManager.default.fileExists(atPath: Self.folder.appending(path: entry.file).path) else { return true }
        change(entry.id) { $0.state = .failed; $0.note = Self.gone }
        return false
    }
    private static let gone = "The file is gone. Download it again."
    func subtitles(_ item: String, at place: String? = nil) -> [ExternalSubtitleTrack] {
        (entry(item, at: place)?.subtitles ?? []).map {
            ExternalSubtitleTrack(url: Self.folder.appending(path: $0.file), name: $0.name, language: $0.language, isForced: $0.forced, isDefault: $0.standard, formatHint: $0.format)
        }
    }
    var used: Int64 { list.reduce(0) { $0 + ($1.state == .done ? max($1.bytes, $1.total) : $1.bytes) } }

    // Starting and stopping

    static func downloadable(_ item: JellyfinClient.Item) -> Bool { ["Movie", "Episode", "Video", "MusicVideo"].contains(item.kind) }
    /// Room for it, with half a gigabyte to spare.
    nonisolated static func fits(_ size: Int64, free: Int64) -> Bool { size + 500_000_000 < free }
    /// What the others still coming will take: a season was let start when there was room for one episode
    /// of it, and it stopped part way with the iPhone full.
    nonisolated static func promised(_ list: [JellyDownload], besides id: String) -> Int64 {
        list.filter { $0.id != id && ($0.state == .waiting || $0.state == .loading) }.reduce(0) { $0 + max(0, $1.total - $1.bytes) }
    }
    /// Why what came isn't the video (nil: it is). A sign-in page or a proxy's error page answers 200 too,
    /// and it was kept as a finished download.
    nonisolated static func refused(status: Int, type: String?, bytes: Int64, expected: Int64) -> String? {
        switch status {
        case 200..<300: break
        case 404: return "The server no longer has it."
        case 401, 403: return "The server refused the download."
        default: return "The server answered \(status)."
        }
        let kind = type?.lowercased() ?? ""
        if bytes == 0 || kind.hasPrefix("text/") || kind.contains("json") || kind.contains("xml") { return "The server didn’t send the video." }
        // (The size is the server's own note of the file, so a file it changed since isn't turned away.)
        return expected > 0 && bytes < expected / 2 ? "Only part of the video came." : nil
    }
    /// Why it stopped. A full iPhone read as "Couldn't reach the server".
    nonisolated static func reason(_ error: NSError) -> String {
        let under = error.userInfo[NSUnderlyingErrorKey] as? NSError
        if [error, under].contains(where: { $0?.domain == NSPOSIXErrorDomain && $0?.code == Int(ENOSPC) || $0?.domain == NSCocoaErrorDomain && $0?.code == NSFileWriteOutOfSpaceError }) {
            return "Your iPhone is out of space."
        }
        guard error.domain == NSURLErrorDomain else { return "Couldn’t save the file." }
        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: return "The connection was lost."
        case NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotWriteToFile, NSURLErrorCannotCloseFile, NSURLErrorCannotMoveFile:
            return "Couldn’t save the file. Check the space on your iPhone."
        case NSURLErrorAppTransportSecurityRequiresSecureConnection: return "This address needs https."
        default: return "Couldn’t reach the server."
        }
    }
    private static let noServer = "Waiting for its server. Connect it again."

    /// A name in the list, and for its files, that no other download has.
    nonisolated static func freeKey(_ item: String, place: String, in list: [JellyDownload]) -> String? {
        guard list.contains(where: { $0.id == item }) else { return nil }
        return item + "-" + SHA256.hash(data: Data(place.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }
    private static func turn(_ entry: JellyDownload) -> String { entry.id + "|" + (entry.attempt ?? "") }

    func add(_ item: JellyfinClient.Item, client: JellyfinClient) {
        guard Self.downloadable(item), !list.contains(where: { $0.item.Id == item.Id && $0.place == client.place }) else { return }
        begun = true
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var folder = Self.folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        var entry = JellyDownload(item: item, place: client.place, file: "")
        entry.key = Self.freeKey(item.Id, place: client.place, in: list)
        entry.file = entry.id + ".mkv"
        entry.attempt = UUID().uuidString
        list.append(entry)
        keep()
        let id = entry.id
        Task { await prepare(id, client: client) }
    }
    func add(_ items: [JellyfinClient.Item], client: JellyfinClient) { for item in items { add(item, client: client) } }

    /// The file's details, its subtitles and fonts, then the video itself.
    private func prepare(_ id: String, client: JellyfinClient) async {
        guard let begun = kept(id), preparing.insert(Self.turn(begun)).inserted else { return }
        defer { preparing.remove(Self.turn(begun)) }
        let item = begun.item.Id
        // The same one still: removed, and perhaps added again meanwhile, this isn't about it any more.
        func still() -> JellyDownload? { kept(id).flatMap { $0.attempt == begun.attempt ? $0 : nil } }
        do {
            let info = try await client.playerInfo(item, user: await JellyfinUser.id(client))
            guard still() != nil else { return }
            let source = info.MediaSources?.first
            let kind = (source?.Container ?? "mkv").split(separator: ",").first.map(String.init) ?? "mkv"
            let size = source?.Size ?? 0
            let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
            guard Self.fits(size, free: free - Self.promised(list, besides: id)) else {
                change(id) { $0.state = .failed; $0.note = "Not enough space on this iPhone." }
                return
            }
            change(id) { $0.info = info; $0.source = source?.Id; $0.total = size; $0.file = id + "." + kind }
            let fonts = JellyPlayerView.fontFiles(info, source: source?.Id, item: item, client: client)
            if !fonts.isEmpty { Task { await JellyASSFonts.shared.load(fonts) } }
            var saved: [JellyDownload.Subtitle] = []
            for (number, track) in JellyPlayerView.subtitleFiles(info, source: source?.Id, item: item, client: client).enumerated() {
                guard let (data, answer) = try? await URLSession.shared.data(from: track.url), (answer as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { continue }
                let format = track.formatHint ?? "srt", name = "\(id)-\(number).\(format)"
                guard still() != nil, (try? data.write(to: Self.folder.appending(path: name), options: .atomic)) != nil else { continue }
                saved.append(.init(file: name, name: track.name, language: track.language, forced: track.isForced, standard: track.isDefault, format: format))
            }
            guard let now = still() else {
                // Removed meanwhile (added again, these are that one's files now).
                if kept(id) == nil { for file in saved { try? FileManager.default.removeItem(at: Self.folder.appending(path: file.file)) } }
                return
            }
            change(id) { $0.subtitles = saved }
            // Paused before it had begun: it waits for you.
            if now.state != .paused { load(id) }
        } catch {
            if still() != nil { change(id) { $0.state = .failed; $0.note = FriendlyError.message(error) } }
        }
    }
    private func load(_ id: String) {
        guard let entry = kept(id), entry.state != .done, entry.state != .paused, tasks[id] == nil, !preparing.contains(Self.turn(entry)) || entry.info != nil else { return }
        // Its details never came (the app closed first): from the start.
        guard entry.info != nil else {
            if let client = JellyServers.shared.client(entry.place) { Task { await prepare(id, client: client) } }
            else { change(id) { $0.state = .waiting; $0.note = Self.noServer } }
            return
        }
        let task: URLSessionDownloadTask
        let place = Self.resumeFile(id), mobile = UserDefaults.standard.bool(forKey: Self.cellularKey)
        // (Begun while mobile data was allowed, it would go on over it: from the start, now that it isn't.)
        if let data = try? Data(contentsOf: place), mobile || entry.cellular != true {
            task = urls.downloadTask(withResumeData: data)
            try? FileManager.default.removeItem(at: place)
        } else {
            guard let client = JellyServers.shared.client(entry.place) else {
                change(id) { $0.state = .waiting; $0.note = Self.noServer }
                return
            }
            try? FileManager.default.removeItem(at: place)
            // The key goes in a header: the address is written down by iOS while it downloads.
            var parts = URLComponents(url: client.base.appending(path: "Videos/\(entry.item.Id)/stream"), resolvingAgainstBaseURL: false)
            parts?.queryItems = [URLQueryItem(name: "static", value: "true")] + (entry.source.map { [URLQueryItem(name: "mediaSourceId", value: $0)] } ?? [])
            guard let url = parts?.url else { return }
            var request = URLRequest(url: url)
            request.setValue(JellyDevice.header + ", Token=\"\(client.key)\"", forHTTPHeaderField: "Authorization")
            request.allowsCellularAccess = mobile
            request.allowsExpensiveNetworkAccess = mobile
            task = urls.downloadTask(with: request)
            change(id) { $0.cellular = mobile }
        }
        task.taskDescription = Self.taskName(id, file: entry.file, attempt: entry.attempt)
        task.countOfBytesClientExpectsToReceive = entry.total > 0 ? entry.total : NSURLSessionTransferSizeUnknown
        tasks[id] = task
        change(id) { $0.state = .loading; $0.note = nil }
        task.resume()
    }
    /// Transfers being stopped, until how far they got is written down.
    @ObservationIgnored private var stopping: [String: Task<Void, Never>] = [:]
    func pause(_ id: String) {
        change(id) { $0.state = .paused }
        guard let task = tasks.removeValue(forKey: id), let entry = kept(id) else { return }
        let turn = Self.turn(entry)
        stopping[turn] = Task {
            let data = await task.cancelByProducingResumeData()
            keepPlace(data, id: id, attempt: entry.attempt)
            stopping[turn] = nil
        }
    }
    func resume(_ id: String) {
        guard let entry = kept(id), entry.state == .paused || entry.state == .failed else { return }
        change(id) { $0.state = .waiting; $0.note = nil }
        // Once the stopped transfer's place is written down, however long that takes (it was given 0.3 s, and
        // a slower one began again from nothing).
        Task { await stopping[Self.turn(entry)]?.value; load(id) }
    }
    fileprivate func keepPlace(_ data: Data?, id: String, attempt: String?) {
        guard let data, let entry = kept(id), entry.attempt == attempt, entry.state != .done, tasks[id] == nil || entry.state == .loading else { return }
        try? data.write(to: Self.resumeFile(id), options: .atomic)
    }
    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        let entry = kept(id)
        let files = (entry.map { [$0.file] + $0.subtitles.map(\.file) } ?? []).map { Self.folder.appending(path: $0) } + [Self.resumeFile(id), Self.staged(id, entry?.attempt)]
        list.removeAll { $0.id == id }
        for file in files where file.lastPathComponent != Self.folder.lastPathComponent { try? FileManager.default.removeItem(at: file) }
        keep()
    }
    func removeAll() { for entry in list { remove(entry.id) } }
    /// Watched to the end, whether or not the server knows it yet: a show's ▶ goes on to the next one.
    func finished(_ item: String, at place: String) { if let entry = entry(item, at: place) { change(entry.id) { $0.seen = true } } }
    /// The player has moved on from one that was: gone, when Settings says so.
    func tidyUp(_ item: String, at place: String) {
        if UserDefaults.standard.bool(forKey: Self.tidyKey), let entry = entry(item, at: place), entry.state == .done { remove(entry.id) }
    }

    // The names iOS keeps with a transfer, and the files beside a download

    nonisolated static func taskName(_ id: String, file: String, attempt: String?) -> String { [id, file, attempt].compactMap { $0 }.joined(separator: "|") }
    nonisolated static func taskParts(_ name: String) -> (id: String, file: String, attempt: String?)? {
        let parts = name.split(separator: "|").map(String.init)
        return parts.count >= 2 ? (parts[0], parts[1], parts.count > 2 ? parts[2] : nil) : nil
    }
    nonisolated static func resumeFile(_ id: String) -> URL { folder.appending(path: id + ".resume") }
    /// A finished one, put in its place. One that's there already stays: the app puts those waiting away as it
    /// opens, and iOS's own word of the same one can come just after (it deleted the video to make room for it).
    nonisolated static func putAway(_ staged: URL, at target: URL) throws {
        let files = FileManager.default
        guard files.fileExists(atPath: staged.path) || !files.fileExists(atPath: target.path) else { return }
        try? files.removeItem(at: target)
        try files.moveItem(at: staged, to: target)
    }
    /// Where a finished one waits to be put in its place.
    nonisolated static func staged(_ id: String, _ attempt: String?) -> URL { folder.appending(path: id + "." + (attempt ?? "first") + ".part") }

    // Watched with no connection

    /// A download watched to the end while its server was out of reach: marked there later.
    struct Owed: Codable, Equatable, Sendable { let item: String; let place: String; let user: String; let at: Date }
    private static let owedKey = "jellyspace.downloads.owed"
    private(set) var owed: [Owed] = UserDefaults.standard.data(forKey: owedKey).flatMap { try? JSONDecoder().decode([Owed].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(owed), forKey: Self.owedKey) }
    }
    @ObservationIgnored private var settling = false
    func owe(_ item: String, client: JellyfinClient, user: String) {
        owed = Self.owing(Owed(item: item, place: client.place, user: user, at: .now), with: owed)
    }
    /// (Another Jellyfin user's watch of it stays owed.)
    nonisolated static func owing(_ watch: Owed, with owed: [Owed]) -> [Owed] {
        owed.filter { $0.item != watch.item || $0.place != watch.place || $0.user != watch.user } + [watch]
    }
    func settle() async {
        guard !owed.isEmpty, !settling else { return }
        settling = true
        defer { settling = false }
        for watch in owed {
            guard let client = JellyServers.shared.client(watch.place) else { continue }
            do {
                // Marked already (the answer was lost, or you watched it elsewhere since): not counted twice.
                let data = try await client.userData(watch.item, user: watch.user)
                let last = DiaryDate.parse(data.LastPlayedDate)
                if data.Played != true || last.map({ $0 < watch.at.addingTimeInterval(-3600) }) == true {
                    try await client.markPlayed(watch.item, user: watch.user, at: watch.at)
                }
                owed.removeAll { $0 == watch }
            } catch {
                // Gone from the server, or never reached in three months: let go.
                if watch.at.timeIntervalSinceNow < -90 * 86_400 { owed.removeAll { $0 == watch } }
            }
        }
    }
    /// An answer, or nothing once the time is up (a server out of reach takes a minute to say so).
    nonisolated static func within<Value: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async -> Value?) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { await work() }
            group.addTask { try? await Task.sleep(for: .seconds(seconds)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    // What iOS says

    fileprivate func moved(_ id: String, attempt: String?, bytes: Int64, total: Int64) {
        guard let entry = kept(id), entry.attempt == attempt, tasks[id] != nil || entry.state == .loading else { return }
        change(id, saved: false) { $0.bytes = bytes; if total > 0 { $0.total = total } }
    }
    fileprivate func ended(_ id: String, attempt: String?, staged: URL?, bytes: Int64?, problem: String?) {
        // Removed as it finished, or removed and added again: nothing of the old one is left behind.
        guard let entry = kept(id), entry.attempt == attempt else {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            return
        }
        tasks[id] = nil
        var why = problem
        if let bytes, let staged {
            let target = Self.folder.appending(path: entry.file)
            do {
                try Self.putAway(staged, at: target)
                try? FileManager.default.removeItem(at: Self.resumeFile(id))
                change(id) { $0.state = .done; $0.bytes = bytes; $0.total = bytes; $0.note = nil }
                return
            } catch { why = Self.reason(error as NSError) }
        }
        if let why, entry.state != .paused { change(id) { $0.state = .failed; $0.note = why } }
    }
    private func change(_ id: String, saved: Bool = true, _ edit: (inout JellyDownload) -> Void) {
        guard let place = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[place])
        if saved { keep() }
    }
    private func keep() { BackgroundFiles.save(list, to: Self.listFile) }
}

/// iOS's side of a download, on a thread of its own: the file is moved before iOS takes it away again.
private final class JellyDownloadLink: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let told = OSAllocatedUnfairLock<[String: ContinuousClock.Instant]>(initialState: [:])

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let parts = downloadTask.taskDescription.flatMap(JellyDownloads.taskParts) else { return }
        let id = parts.id
        // Twice a second is plenty for a progress ring.
        let now = ContinuousClock.now
        let due = told.withLock { last -> Bool in
            if let before = last[id], now - before < .milliseconds(500) { return false }
            last[id] = now
            return true
        }
        guard due else { return }
        Task { @MainActor in JellyDownloads.shared.moved(id, attempt: parts.attempt, bytes: totalBytesWritten, total: totalBytesExpectedToWrite) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let parts = downloadTask.taskDescription.flatMap(JellyDownloads.taskParts) else { return }
        let answer = downloadTask.response as? HTTPURLResponse
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        // Aside under a name of its own first: whether it's still wanted is known on the main thread.
        let target = JellyDownloads.staged(parts.id, parts.attempt)
        var bytes: Int64?
        var problem = JellyDownloads.refused(status: answer?.statusCode ?? 0, type: answer?.mimeType, bytes: size, expected: downloadTask.countOfBytesClientExpectsToReceive)
        if problem == nil {
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)
                bytes = size
            } catch { problem = JellyDownloads.reason(error as NSError) }
        }
        let done = bytes, why = problem
        Task { @MainActor in JellyDownloads.shared.ended(parts.id, attempt: parts.attempt, staged: target, bytes: done, problem: why) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let parts = task.taskDescription.flatMap(JellyDownloads.taskParts) else { return }
        let reason = error as NSError, data = reason.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let cancelled = reason.code == NSURLErrorCancelled
        if !cancelled { JellyDownloads.log.notice("a download stopped: \(reason.code)") }
        let why = JellyDownloads.reason(reason)
        Task { @MainActor in
            JellyDownloads.shared.keepPlace(data, id: parts.id, attempt: parts.attempt)
            if !cancelled { JellyDownloads.shared.ended(parts.id, attempt: parts.attempt, staged: nil, bytes: nil, problem: why) }
        }
    }
}
