import AetherEngine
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
    var id: String { item.Id }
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
            list = (BackgroundFiles.load([JellyDownload].self, from: Self.listFile, unlocked: true) ?? []).filter { entry($0.id) == nil } + list
        }
        guard !begun else { if opened { carryOn() }; return }
        guard !list.isEmpty else { return }
        begun = true
        Task {
            for task in await urls.allTasks {
                guard let task = task as? URLSessionDownloadTask, let id = task.taskDescription.flatMap(JellyDownloadLink.parts)?.id else { continue }
                if list.contains(where: { $0.id == id }) { tasks[id] = task } else { task.cancel() }
            }
            // Those iOS stopped (the app was swiped away) hand over how far they got first.
            try? await Task.sleep(for: .milliseconds(400))
            for entry in list where (entry.state == .loading || entry.state == .waiting) && tasks[entry.id] == nil { load(entry.id) }
            for entry in list where entry.state == .done && !FileManager.default.fileExists(atPath: Self.folder.appending(path: entry.file).path) {
                change(entry.id) { $0.state = .failed; $0.note = "The file is gone. Download it again." }
            }
        }
    }

    /// Those left waiting, on the server now in use.
    func carryOn() {
        for entry in list where entry.state == .waiting && tasks[entry.id] == nil && !preparing.contains(entry.id) { load(entry.id) }
    }
    /// Woken by iOS for a finished download: joined again, and given a moment to put it away.
    func woken() async {
        begin()
        try? await Task.sleep(for: .seconds(3))
        await BackgroundFiles.finish()
    }

    // What's here

    func entry(_ id: String) -> JellyDownload? { list.first { $0.id == id } }
    /// The video on the phone, when it's all here.
    func file(_ id: String, source: String? = nil) -> URL? {
        guard let entry = entry(id), entry.state == .done, source == nil || entry.source == nil || source == entry.source else { return nil }
        let file = Self.folder.appending(path: entry.file)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
    func subtitles(_ id: String) -> [ExternalSubtitleTrack] {
        (entry(id)?.subtitles ?? []).map {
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

    func add(_ item: JellyfinClient.Item, client: JellyfinClient) {
        guard Self.downloadable(item), entry(item.Id) == nil else { return }
        begun = true
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        var folder = Self.folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        list.append(JellyDownload(item: item, place: client.place, file: item.Id + ".mkv"))
        keep()
        Task { await prepare(item, client: client) }
    }
    func add(_ items: [JellyfinClient.Item], client: JellyfinClient) { for item in items { add(item, client: client) } }

    /// The file's details, its subtitles and fonts, then the video itself.
    private func prepare(_ item: JellyfinClient.Item, client: JellyfinClient) async {
        let id = item.Id
        guard preparing.insert(id).inserted else { return }
        defer { preparing.remove(id) }
        do {
            let info = try await client.playerInfo(id, user: await JellyfinUser.id(client))
            guard entry(id) != nil else { return }
            let source = info.MediaSources?.first
            let kind = (source?.Container ?? "mkv").split(separator: ",").first.map(String.init) ?? "mkv"
            let size = source?.Size ?? 0
            let free = (try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
            guard Self.fits(size, free: free - Self.promised(list, besides: id)) else {
                change(id) { $0.state = .failed; $0.note = "Not enough space on this iPhone." }
                return
            }
            change(id) { $0.info = info; $0.source = source?.Id; $0.total = size; $0.file = id + "." + kind }
            let fonts = JellyPlayerView.fontFiles(info, source: source?.Id, item: id, client: client)
            if !fonts.isEmpty { Task { await JellyASSFonts.shared.load(fonts) } }
            var saved: [JellyDownload.Subtitle] = []
            for (number, track) in JellyPlayerView.subtitleFiles(info, source: source?.Id, item: id, client: client).enumerated() {
                guard let (data, answer) = try? await URLSession.shared.data(from: track.url), (answer as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { continue }
                let format = track.formatHint ?? "srt", name = "\(id)-\(number).\(format)"
                guard (try? data.write(to: Self.folder.appending(path: name), options: .atomic)) != nil else { continue }
                saved.append(.init(file: name, name: track.name, language: track.language, forced: track.isForced, standard: track.isDefault, format: format))
            }
            guard let now = entry(id) else {
                // Removed meanwhile.
                for file in saved { try? FileManager.default.removeItem(at: Self.folder.appending(path: file.file)) }
                return
            }
            change(id) { $0.subtitles = saved }
            // Paused before it had begun: it waits for you.
            if now.state != .paused { load(id) }
        } catch {
            change(id) { $0.state = .failed; $0.note = FriendlyError.message(error) }
        }
    }
    private func load(_ id: String) {
        guard let entry = entry(id), entry.state != .done, entry.state != .paused, tasks[id] == nil, !preparing.contains(id) || entry.info != nil else { return }
        // Its details never came (the app closed first): from the start.
        guard entry.info != nil else {
            if let client = JellyServers.shared.client(entry.place) { Task { await prepare(entry.item, client: client) } }
            else { change(id) { $0.state = .waiting; $0.note = Self.noServer } }
            return
        }
        let task: URLSessionDownloadTask
        let kept = Self.folder.appending(path: id + ".resume")
        if let data = try? Data(contentsOf: kept) {
            task = urls.downloadTask(withResumeData: data)
            try? FileManager.default.removeItem(at: kept)
        } else {
            guard let client = JellyServers.shared.client(entry.place) else {
                change(id) { $0.state = .waiting; $0.note = Self.noServer }
                return
            }
            // The key goes in a header: the address is written down by iOS while it downloads.
            var parts = URLComponents(url: client.base.appending(path: "Videos/\(id)/stream"), resolvingAgainstBaseURL: false)
            parts?.queryItems = [URLQueryItem(name: "static", value: "true")] + (entry.source.map { [URLQueryItem(name: "mediaSourceId", value: $0)] } ?? [])
            guard let url = parts?.url else { return }
            var request = URLRequest(url: url)
            request.setValue(JellyDevice.header + ", Token=\"\(client.key)\"", forHTTPHeaderField: "Authorization")
            request.allowsCellularAccess = UserDefaults.standard.bool(forKey: Self.cellularKey)
            request.allowsExpensiveNetworkAccess = request.allowsCellularAccess
            task = urls.downloadTask(with: request)
        }
        task.taskDescription = JellyDownloadLink.name(id, file: entry.file)
        task.countOfBytesClientExpectsToReceive = entry.total > 0 ? entry.total : NSURLSessionTransferSizeUnknown
        tasks[id] = task
        change(id) { $0.state = .loading; $0.note = nil }
        task.resume()
    }
    func pause(_ id: String) {
        change(id) { $0.state = .paused }
        guard let task = tasks.removeValue(forKey: id) else { return }
        task.cancel { data in if let data { JellyDownloadLink.keep(data, for: id) } }
    }
    func resume(_ id: String) {
        guard let entry = entry(id), entry.state == .paused || entry.state == .failed else { return }
        change(id) { $0.state = .waiting; $0.note = nil }
        // The cancelled task's place is written down a moment after the pause.
        Task { try? await Task.sleep(for: .milliseconds(300)); load(id) }
    }
    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        let files = (entry(id).map { [$0.file] + $0.subtitles.map(\.file) } ?? []) + [id + ".resume"]
        list.removeAll { $0.id == id }
        for file in files { try? FileManager.default.removeItem(at: Self.folder.appending(path: file)) }
        keep()
    }
    func removeAll() { for entry in list { remove(entry.id) } }
    /// Watched to the end: gone, when Settings says so; else a show's ▶ goes on to the next one.
    func watched(_ id: String) {
        if UserDefaults.standard.bool(forKey: Self.tidyKey), entry(id)?.state == .done { remove(id) } else { change(id) { $0.seen = true } }
    }

    // Watched with no connection

    /// A download watched to the end while its server was out of reach: marked there later.
    struct Owed: Codable, Equatable, Sendable { let item: String; let place: String; let user: String; let at: Date }
    private static let owedKey = "jellyspace.downloads.owed"
    private(set) var owed: [Owed] = UserDefaults.standard.data(forKey: owedKey).flatMap { try? JSONDecoder().decode([Owed].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(owed), forKey: Self.owedKey) }
    }
    @ObservationIgnored private var settling = false
    func owe(_ item: String, client: JellyfinClient, user: String) {
        owed.removeAll { $0.item == item && $0.place == client.place }
        owed.append(Owed(item: item, place: client.place, user: user, at: .now))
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

    fileprivate func moved(_ id: String, bytes: Int64, total: Int64) {
        guard tasks[id] != nil || entry(id)?.state == .loading else { return }
        change(id, saved: false) { $0.bytes = bytes; if total > 0 { $0.total = total } }
    }
    fileprivate func ended(_ id: String, file: String, bytes: Int64?, problem: String?) {
        tasks[id] = nil
        guard entry(id) != nil else {
            // Removed as it finished: nothing is left behind.
            try? FileManager.default.removeItem(at: Self.folder.appending(path: file))
            return
        }
        if let bytes {
            change(id) { $0.state = .done; $0.bytes = bytes; $0.total = bytes; $0.note = nil }
        } else if let problem, entry(id)?.state != .paused {
            change(id) { $0.state = .failed; $0.note = problem }
        }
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

    static func name(_ id: String, file: String) -> String { id + "|" + file }
    static func parts(_ name: String) -> (id: String, file: String)? {
        let halves = name.split(separator: "|", maxSplits: 1).map(String.init)
        return halves.count == 2 ? (halves[0], halves[1]) : nil
    }
    static func keep(_ data: Data, for id: String) { try? data.write(to: JellyDownloads.folder.appending(path: id + ".resume"), options: .atomic) }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription.flatMap(Self.parts)?.id else { return }
        // Twice a second is plenty for a progress ring.
        let now = ContinuousClock.now
        let due = told.withLock { last -> Bool in
            if let before = last[id], now - before < .milliseconds(500) { return false }
            last[id] = now
            return true
        }
        guard due else { return }
        Task { @MainActor in JellyDownloads.shared.moved(id, bytes: totalBytesWritten, total: totalBytesExpectedToWrite) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let parts = downloadTask.taskDescription.flatMap(Self.parts) else { return }
        let answer = downloadTask.response as? HTTPURLResponse
        let size = (try? FileManager.default.attributesOfItem(atPath: location.path)[.size] as? Int64) ?? 0
        let target = JellyDownloads.folder.appending(path: parts.file)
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
        Task { @MainActor in JellyDownloads.shared.ended(parts.id, file: parts.file, bytes: done, problem: why) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let error, let parts = task.taskDescription.flatMap(Self.parts) else { return }
        let id = parts.id
        let reason = error as NSError
        if let data = reason.userInfo[NSURLSessionDownloadTaskResumeData] as? Data { Self.keep(data, for: id) }
        guard reason.code != NSURLErrorCancelled else { return }
        JellyDownloads.log.notice("a download stopped: \(reason.code)")
        let why = JellyDownloads.reason(reason)
        Task { @MainActor in JellyDownloads.shared.ended(id, file: parts.file, bytes: nil, problem: why) }
    }
}
