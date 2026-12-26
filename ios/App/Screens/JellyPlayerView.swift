import SwiftUI
import AVKit
import MediaPlayer
import AetherEngine
import CryptoKit
import TwilDiaryCore

/// What the player opens: the stream, its title, and the Jellyfin item behind it (resume point,
/// progress, the next episode, and the diary match when it's finished).
struct JellyPlayback: Identifiable {
    let id: String
    let url: URL
    let title: String
    let item: JellyfinClient.Item
    let client: JellyfinClient
    /// The version of a film (when it has more than one); nil plays the first.
    var source: String? = nil
    /// The audio and subtitles chosen on its page.
    var tracks: JellyTrackPlan? = nil
    /// Episodes to play one after another in this order (a show shuffled); empty: the show's own order.
    var queue: [JellyfinClient.Item] = []
}

/// Keep all writes for a Jellyfin item ordered, including a quick close and reopen.
/// A new playback gets its own completion flag even while the previous writes drain.
@MainActor final class JellyPlaybackWrites {
    private static var pending: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    var completed = false
    var skippedCreditsAt: Double?
    private var lastSave: UUID?
    var latestReport: UUID?

    /// Only an unconfirmed position is cached. Never replay an old write into another session.
    struct Bookmark: Codable {
        let seconds: Double
        let at: Date
    }
    private static func bookmark(_ client: JellyfinClient, _ id: String, _ user: String) -> URL {
        let identity = [client.place, user, id].joined(separator: "|")
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.cachesDirectory.appending(path: "jelly-position-" + key)
    }
    /// `from`: only the one kept then (a newer place stays).
    static func clearBookmark(_ client: JellyfinClient, _ id: String, _ user: String, from date: Date? = nil) {
        if let date, let now = kept(client, id, user), now.at != date { return }
        try? FileManager.default.removeItem(at: bookmark(client, id, user))
    }
    static func preferredPosition(remote: JellyfinClient.UserData?, local: Bookmark?) -> Double? {
        let remoteDate = DiaryDate.parse(remote?.LastPlayedDate)
        if let local, remote == nil || remoteDate.map({ $0 < local.at }) == true {
            return local.seconds > 0 ? local.seconds : nil
        }
        guard let ticks = remote?.PlaybackPositionTicks, ticks > 0 else { return nil }
        return Double(ticks) / 10_000_000
    }
    static func drain(_ id: String) async {
        while let current = pending[id], !Task.isCancelled { await current.task.value }
    }
    /// `within`: how long the server gets to say (a download plays on without it).
    static func savedSeconds(_ client: JellyfinClient, id: String, user: String?, wanted: Bool, within: Double? = nil) async -> Double? {
        guard wanted, let user else { return nil }
        if within == nil { await drain(id) }
        guard !Task.isCancelled else { return nil }
        let remote: JellyfinClient.UserData?
        if let within {
            remote = await JellyDownloads.within(within) { try? await client.userData(id, user: user) }
        } else { remote = try? await client.userData(id, user: user) }
        let local = kept(client, id, user)
        return preferredPosition(remote: remote, local: local)
    }
    func save(_ client: JellyfinClient, id: String, user: String, position: Double, duration: Double) {
        guard position.isFinite, position >= 0, position < Double(Int64.max) / 10_000_000 else { return }
        let token = UUID(), captured = Date.now
        lastSave = token
        // On the phone first, until the server has it: with the server out of reach that took up to 40 seconds
        // to find out, and a video opened again before then (or an app closed) had lost your place.
        Self.keep(Bookmark(seconds: resumePosition(position, duration: duration), at: captured), client, id, user)
        enqueue(id) {
            guard self.lastSave == token else { return }
            let seconds = self.resumePosition(position, duration: duration)
            do {
                try await client.savePosition(id, user: user, seconds: seconds)
                Self.clearBookmark(client, id, user, from: captured)
            } catch {
                if Self.kept(client, id, user)?.at == captured { Self.keep(Bookmark(seconds: seconds, at: captured), client, id, user) }
            }
        }
    }
    static func keep(_ bookmark: Bookmark, _ client: JellyfinClient, _ id: String, _ user: String) {
        try? JSONEncoder().encode(bookmark).write(to: self.bookmark(client, id, user), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func kept(_ client: JellyfinClient, _ id: String, _ user: String) -> Bookmark? {
        (try? Data(contentsOf: bookmark(client, id, user))).flatMap { try? JSONDecoder().decode(Bookmark.self, from: $0) }
    }

    func resumePosition(_ seconds: Double, duration: Double) -> Double {
        guard completed else { return seconds }
        if let skippedCreditsAt, seconds >= skippedCreditsAt { return 0 }
        return duration <= 0 || seconds >= duration * 0.9 ? 0 : seconds
    }

    @discardableResult
    func enqueue(_ id: String, _ action: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = Self.pending[id]?.task
        let token = UUID()
        let task = Task { @MainActor in
            await previous?.value
            await action()
            if Self.pending[id]?.token == token { Self.pending[id] = nil }
        }
        Self.pending[id] = (token, task)
        return task
    }
}

/// How the picture fills the screen: the whole picture, cropped to fill, or at its own pixel size.
enum JellyFill: String, CaseIterable {
    case fit = "Fit", fill = "Fill", original = "Original"
    var symbol: String { switch self { case .fit: "rectangle.arrowtriangle.2.inward"; case .fill: "rectangle.arrowtriangle.2.outward"; case .original: "1.square" } }
}

/// JellySpace's player: AetherEngine's picture, laid out as Netflix's is. The title at the top left with
/// Picture in Picture, AirPlay, Cast, the lock and close at the right; brightness up the left side; back,
/// play/pause and on in the middle (or a double tap on either side); the red bar with the time left; then More,
/// Speed, Episodes (a film's Chapters), Audio & Subtitles and Next Episode. It resumes where Jellyfin says you stopped, saves your place there as you watch,
/// and at 90% marks it played in Jellyfin and watched in your diary. At an episode's end the next
/// one starts after a short countdown.
struct JellyPlayerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(DiaryStore.self) private var store
    @AppStorage("jellyspace.fill") private var fillRaw = JellyFill.fit.rawValue
    // Settings → JellySpace.
    @AppStorage(JellyPrefs.skipIntroKey) private var skipIntro = JellySkipMode.button.rawValue
    @AppStorage(JellyPrefs.skipRecapKey) private var skipRecap = JellySkipMode.button.rawValue
    @AppStorage(JellyPrefs.skipCreditsKey) private var skipCredits = JellySkipMode.button.rawValue
    @AppStorage(JellyPrefs.introDBKey) private var introDB = true
    @AppStorage(JellyPrefs.skipSecondsKey) private var skipSeconds = 15
    @AppStorage(JellyPrefs.autoplayKey) private var autoplay = true
    @AppStorage(JellyPrefs.countdownKey) private var countdownSeconds = 5
    @AppStorage(JellyPrefs.resumeKey) private var resumeOn = true
    @AppStorage(JellyPrefs.diaryKey) private var diaryOn = true
    @AppStorage(JellyPrefs.rememberTracksKey) private var rememberTracks = true
    @AppStorage(JellyPrefs.swipeSeekKey) private var swipeSeekOn = true
    @AppStorage(JellyPrefs.swipeLevelsKey) private var swipeLevelsOn = true
    @AppStorage(JellyPrefs.holdKey) private var holdOn = true
    @AppStorage(JellyPrefs.skipDelayKey) private var skipDelay = 0
    @AppStorage(JellyPrefs.batteryKey) private var batteryOn = true
    /// Pictures over the bar while seeking (Settings → JellySpace → Playback).
    @AppStorage(JellyPrefs.seekPreviewsKey) private var seekPreviews = true
    @AppStorage(JellyPrefs.timeModeKey) private var timeMode = "left"
    @AppStorage(JellyPrefs.subtitleLanguageKey) private var subtitleLanguage = "eng"
    /// Upscaling: Off, Auto (not 50/60 fps) or Always. It only acts on SDR below 1080p, on iOS 26 GPUs
    /// that can, with Apple's super resolution and MetalFX (as Infuse does).
    @AppStorage(JellyPrefs.upscaleModeKey) private var upscaleMode = JellyUpscale.initial
    /// The last episode's picture held over the video while the next one loads (fades as it shows).
    @State private var stillShown = false
    // Sound (Settings → JellySpace, and the gear menu): kept for every video.
    @AppStorage(JellyPrefs.dialogueKey) private var dialogueBoost = 0
    @AppStorage(JellyPrefs.nightKey) private var nightMode = false
    @AppStorage(JellyPrefs.boostKey) private var volumeBoost = 0
    /// Subtitles' look (Settings → JellySpace → Subtitles), read as the player opens; the size can be
    /// changed in the player too (Advanced options).
    private var subtitleLook: JellySubtitleLook { get { heavy.subtitleLook } nonmutating set { heavy.subtitleLook = newValue } }
    /// Live subtitle translation (Advanced options → Translate).
    @StateObject private var translator = JellyTranslator()
    /// mpv's subtitle line now (translated, it's drawn by the player instead).
    @State private var mpvLine = ""
    /// "Translated from Korean", for a moment as translating starts.
    @State private var translatedTag = false
    @State private var translationHideTask: Task<Void, Never>?
    /// The cast remote closing the player (see body).
    @State private var castClosing = false
    /// GPU Enabled Zoom (Settings → JellySpace → Engines): mpv's Fill on its GPU output, or instant on AVFoundation.
    /// Off unless turned on, as Streamyfin fills: the GPU output drew in part of the screen when the
    /// phone turned as it started (fixed in JellyMPV.fitGPUOutput, kept off as the safer default).
    @AppStorage(JellyPrefs.gpuZoomKey) private var gpuZoom = false
    /// The rating card (Netflix's): the rating and IMDb's warnings, a moment after a video starts.
    private var ratingInfo: JellyRatingInfo? { get { heavy.ratingInfo } nonmutating set { heavy.ratingInfo = newValue } }
    @State private var showsRating = false
    @AppStorage(JellyPrefs.stillWatchingKey) private var stillWatchingAfter = 3
    /// Episodes started on their own in a row, with no touch between (for "Are you still watching?").
    @State private var autoplayStreak = 0
    /// The episode waiting behind "Are you still watching?".
    private var stillWatching: JellyfinClient.Item? { get { heavy.stillWatching } nonmutating set { heavy.stillWatching = newValue } }
    private var current: JellyPlayback { get { heavy.current } nonmutating set { heavy.current = newValue } }
    @State private var engine: AetherEngine?
    @State private var pip = JellyPiP()
    @State private var state: PlaybackState = .idle
    @State private var time: Double = 0
    /// The source time of the frame on screen: what subtitle cues are timed against.
    /// The file's details as fetched for the video playing, kept for a switch to the other engine.
    private var loadedInfo: (id: String, info: JellyfinClient.PlayerInfo?)? { get { heavy.loadedInfo } nonmutating set { heavy.loadedInfo = newValue } }
    /// The audio and subtitle language ("off": none) to pick on the other engine after a switch.
    private var carriedTracks: (audio: String?, subtitle: String?, subtitleName: String)? { get { heavy.carriedTracks } nonmutating set { heavy.carriedTracks = newValue } }
    /// The clock the subtitles follow, ten times a second: only the subtitles read it, so its ticks
    /// don't redraw the player.
    @State private var subtitleClock = JellySubtitleClock()
    /// The progress bar's clock (and the time beside it): ten times a second while the controls show,
    /// read only by them, so only they redraw that often.
    @State private var barClock = JellyPlayClock()
    @State private var duration: Double = 0
    @State private var videoSize = CGSize.zero
    @State private var scrub: Double?
    @State private var showsControls = true
    /// On its way out, turning upright first: only the picture shows.
    @State private var leaving = false
    /// The controls are fading out by themselves: still seen, so still pressed.
    @State private var controlsFading = false
    @State private var failure: String?
    @State private var audioTracks: [TrackInfo] = []
    @State private var subtitleTracks: [TrackInfo] = []
    @State private var activeAudio: Int?
    @State private var activeSubtitle: Int?
    @State private var cues: [SubtitleCue] = []
    @State private var resumedAt: Double?
    @State private var writes = JellyPlaybackWrites()
    @State private var completing = false
    @State private var diaryAttempted = false
    @State private var completionID = UUID()
    @State private var retryCompletionAt = Date.distantPast
    @State private var notice: String?
    @State private var noticeID = 0
    @State private var userID: String?
    /// The next episode's file details and resume point, fetched during Up Next so it opens at once.
    private var prefetch: JellyPrefetch? { get { heavy.prefetch } nonmutating set { heavy.prefetch = newValue } }
    @State private var pickedSubtitle = false
    /// The file's own subtitles (or your languages) already put on while waiting for the one you
    /// picked last time, which may be a separate file mpv adds after the video opens.
    @State private var subtitleFallbackShown = false
    /// How many separate subtitle files this video has (they arrive late on mpv).
    @State private var expectedSubtitleFiles = 0
    @State private var speed: Float = 1
    @State private var panel: Panel?
    @State private var season: [JellyfinClient.Item] = []
    /// The Episodes panel: the show's seasons, the one shown and its episodes (the playing one's at first).
    @State private var panelSeasons: [JellyfinClient.Item] = []
    @State private var panelSeasonID: String?
    @State private var panelEpisodes: [JellyfinClient.Item] = []
    @State private var panelLoading = false
    /// The brightness bar at the left (the screen's own brightness, kept in step with swipes).
    @State private var brightnessLevel: Double = 0.5
    @State private var countdown: Int?
    @State private var skipFlash: Double?
    /// Counts double taps, so each one runs the arrows again.
    @State private var skipTaps = 0
    @State private var hideTask: Task<Void, Never>?
    @State private var pickedAudio = false
    @State private var segments: [JellyfinClient.Segment] = []
    @State private var chapters: [JellyfinClient.PlayerInfo.Chapter] = []
    private var trickplay: (info: JellyfinClient.PlayerInfo.TrickplayInfo, source: String)? { get { heavy.trickplay } nonmutating set { heavy.trickplay = newValue } }
    @State private var thumbnail: UIImage?
    /// The one sheet of scrubbing thumbnails in use (each is a big picture, so only one is kept).
    private var sheet: (index: Int, image: UIImage)? { get { heavy.sheet } nonmutating set { heavy.sheet = newValue } }
    /// The next episode beyond this season (the first of the next one).
    private var following: JellyfinClient.Item? { get { heavy.following } nonmutating set { heavy.following = newValue } }
    @State private var countdownTask: Task<Void, Never>?
    @State private var subtitleDelay: Double = 0
    @State private var audioDelay: Double = 0
    @State private var volume = JellyVolume()
    @State private var swipeStart: Double?
    @State private var level: (symbol: String, value: Double)?
    @State private var levelTask: Task<Void, Never>?
    @State private var brightnessAtOpen: CGFloat?
    @State private var holding = false
    /// Rotation locked (the default): the picture's own way up, sideways or upright; unlocked: it
    /// turns with the phone.
    @State private var rotationLocked = true
    /// Screen locked: no controls and no touches until it's unlocked.
    @State private var screenLocked = false
    @State private var unlockShown = false
    @State private var unlockHideTask: Task<Void, Never>?
    @State private var buffering = false
    /// The time on the right: left (with when it ends) or the whole length.
    /// An automatic skip waiting out its delay: which stretch, and when it goes.
    @State private var pendingSkip: (start: Int64, at: Date)?
    /// Subtitle search (Jellyfin's providers): the results, and what's going on.
    @State private var foundSubtitles: [JellyfinClient.RemoteSubtitle] = []
    @State private var searchingSubtitles = false
    @State private var downloadingSubtitle: String?
    @State private var subtitleNotice: String?
    /// The separate subtitle files the video had (a downloaded one is the new index).
    @State private var knownSubtitles: Set<Int> = []
    /// Sleep timer: a time to stop at, or the end of this episode; the sound fades before it pauses.
    @State private var sleepAt: Date?
    @State private var sleepAtEnd = false
    @State private var fadingOut = false
    /// "1080p HEVC", from the file's video stream.
    @State private var quality: String?
    /// A control's menu is open: the controls stay up until it's used or the screen is tapped.
    /// How many menu items are on screen: above zero while a menu is open.
    @State private var menuItems = 0
    /// What an open menu shows, kept as it was when it opened: the track lists are published again as
    /// the video plays, and a menu redrawn while open jumped back to its top under your finger.
    private var openMenus: JellyMenuState? { get { heavy.openMenus } nonmutating set { heavy.openMenus = newValue } }
    private var rowForm: JellyRowForm { get { heavy.rowForm } nonmutating set { heavy.rowForm = newValue } }
    private var menuOpen: Bool { menuItems > 0 }
    /// The sleep timer's choice in its menu: -1 off, 0 the end of this video, else minutes.
    @State private var sleepChoice = -1
    /// What a one-finger swipe is doing: brightness (left half, up or down), volume (right half), or
    /// moving through the video (sideways).
    @State private var swipeKind: SwipeKind?
    @State private var swipeArea = CGSize.zero
    /// The video's frame rate, from the server (0 when it doesn't say): Auto upscaling skips 50/60 fps.
    @State private var frameRate: Double = 0
    /// Playback info over the corner (More → Playback info).
    @State private var showsInfo = false
    /// Who decodes the video (More → Decoder): the engine's choice, or the app's own decoder.
    @State private var decodePath: DecodePath = .automatic
    /// What the upscaler is doing now (nil when it isn't running).
    @State private var upscale: UpscaleStatus?
    /// Stretches already skipped on their own (each once, so going back into one plays it).
    @State private var skipped: Set<Int64> = []
    /// The chosen subtitle's styles, when it's an ASS/SSA track.
    @State private var assSheet: JellyASSSheet?
    @State private var advancedTrack: String?
    private var subtitleIdentity: String { current.id + "|" + String(activeSubtitle ?? -1) }
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private enum Panel { case episodes, chapters, advanced, subtitleSearch }
    private enum SwipeKind { case brightness, volume, seek }

    /// mpv, the second engine (More → Decoder → mpv), and whether this video plays on it.
    @StateObject private var mpv = JellyMPV()
    @State private var usesMPV: Bool
    /// The video the engine has opened. Between a switch and the next video opening, the last one
    /// is still playing: its time mustn't mark the new one watched or be saved as its place.
    @State private var openedID: String?
    /// Hold for 2x's tap, made and readied before it's needed: making it at the moment of the speed
    /// change held up the main thread then, which on the app's own decoder costs frames.
    @State private var holdTap = UIImpactFeedbackGenerator(style: .light)
    /// The show's own aspect ratio (Preferences → Remember aspect ratio per show), nil for your default.
    @State private var showFill: JellyFill?
    /// Counts the starts again: mpv on a new output (its view follows this), or the video opened once more.
    @State private var startRun = 0
    /// The video mpv was started again for after it didn't start (see watchMPVStart).
    @State private var mpvRetriedFor: String?
    /// Where the other engine was when you switched (the next start begins there).
    @State private var switchAt: Double?
    /// mpv's smooth motion: 0 (off), 60 or 120 Hz, kept for every video.
    @AppStorage(JellyPrefs.mpvSmoothKey) private var smoothRate = 0
    /// mpv's Super Resolution: "off", "fsr" or "anime" (More → Super resolution), kept for every video.
    @AppStorage(JellyPrefs.mpvSuperResolutionKey) private var superResolution = "off"
    @State private var refresh = JellyRefreshRate()
    @Environment(\.scenePhase) private var scenePhase

    /// The player's larger values (a whole Jellyfin item is hundreds of bytes, and there were several),
    /// kept out of the view's own storage: SwiftUI copies the view as it draws (each menu action took a
    /// copy), and with them inside, the copies ran past the main thread's stack: a crash on opening a
    /// video. The names above read and write them here.
    @State private var heavy: JellyPlayerStore
    init(playback: JellyPlayback) {
        _heavy = State(initialValue: JellyPlayerStore(current: playback))
        _usesMPV = State(initialValue: JellyMPVChoice.isOn(playback.id))
        // AetherEngine's own decoder when that's the default engine (Settings → JellySpace → Engines).
        _decodePath = State(initialValue: JellyDecoder.preferred.path)
        _showFill = State(initialValue: Self.savedFill(playback.item))
    }

    /// The aspect ratio: this show's (Preferences → Remember aspect ratio per show), else your default.
    private var fill: JellyFill { showFill ?? JellyFill(rawValue: fillRaw) ?? .fit }
    /// The aspect ratio kept for the show playing, when Preferences keeps one per show.
    static func savedFill(_ item: JellyfinClient.Item) -> JellyFill? {
        guard JellyPreferences.fillPerShow, let show = item.SeriesId,
              let saved = UserDefaults.standard.string(forKey: JellyPreferences.fillKey(show: show)) else { return nil }
        return JellyFill(rawValue: saved)
    }
    private var nextEpisode: JellyfinClient.Item? {
        guard current.queue.isEmpty else { return JellyQueue.after(current.id, in: current.queue) }
        return Self.nextEpisode(after: current.item, season: season, following: following)
    }
    private var previousEpisode: JellyfinClient.Item? {
        guard current.queue.isEmpty else { return JellyQueue.before(current.id, in: current.queue) }
        return JellyQueue.before(current.item, season: season)
    }

    static func nextEpisode(after item: JellyfinClient.Item, season: [JellyfinClient.Item],
                            following: JellyfinClient.Item?) -> JellyfinClient.Item? {
        guard item.kind == "Episode", item.SeriesId != nil else { return nil }
        let last = item.IndexNumber.map { JellyDiary.numbers($0, to: item.IndexNumberEnd).upperBound }
        if let number = last, let seasonID = item.SeasonId,
           let inSeason = season.filter({
               $0.SeasonId == seasonID && $0.SeriesId == item.SeriesId && ($0.IndexNumber ?? 0) > number
           }).min(by: { ($0.IndexNumber ?? 0) < ($1.IndexNumber ?? 0) }) {
            return inSeason
        }
        guard let following, following.Id != item.Id, following.SeriesId == item.SeriesId else { return nil }
        if let current = item.ParentIndexNumber, let next = following.ParentIndexNumber, next < current { return nil }
        if following.SeasonId == item.SeasonId, let number = last, (following.IndexNumber ?? 0) <= number { return nil }
        return following
    }

    /// The player, with live translation and the rating card added on (kept apart from the player's
    /// own long body, which the compiler checks in one go).
    var body: some View {
        // Casting to a Chromecast: the player is a remote for the TV (the phone plays nothing).
        // (Kept while the remote closes: the TV lets go a moment later, and the phone mustn't start
        // playing meanwhile.)
        Group {
            if JellyCast.shared.connected || castClosing {
                JellyCastRemote(playback: current, handoff: openedID == current.id ? exactTime : nil) {
                    castClosing = true
                    leave()
                }
            } else {
                AnyView(localPlayer)
            }
        }
        .jellyFaceLock()
    }
    private var localPlayer: some View {
        AnyView(player)
            // The rating card, once per video (not again on a decoder switch or a seek).
            .task(id: current.id) { await showRatingCard() }
            // Live subtitle translation (the translator runs itself, with languages already on the phone).
            .onChange(of: activeSubtitle) { _, id in translator.reset(language: subtitleTracks.first { $0.id == id }?.language) }
            .onChange(of: current.id) { _, _ in translator.reset(language: nil) }
            .onChange(of: translator.translating) { _, on in translationChanged(on) }
            // Locked again (back after the time chosen): the video stops behind the cover instead of
            // playing on, sound and all, until Face ID.
            .onChange(of: JellyFaceLock.shared.unlocked) { _, open in
                if !open, UserDefaults.standard.bool(forKey: JellyPrefs.faceLockKey) { enginePause() }
            }
            .onChange(of: appDrawsMPVSubtitles, initial: true) { _, drawn in mpv.setTextHidden(drawn, look: subtitleLook) }
            .onChange(of: translator.problem) { _, text in if let text { show(text) } }
            // mpv reads its lines out as text only while a translation language is chosen.
            .onChange(of: wantsMPVText, initial: true) { _, wanted in mpv.watchesText = wanted }
    }
    /// Translating started or stopped: mpv's own text hidden or back, and the tag for a moment.
    private func translationChanged(_ on: Bool) {
        translationHideTask?.cancel()
        withAnimation { translatedTag = on }
        guard on else { return }
        translationHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation { translatedTag = false }
        }
    }
    /// The subtitles (the player's own, translated ones, mpv's translated line) and the Translated tag.
    private var subtitleLayer: some View {
        GeometryReader { safe in
            // Above the bar and the title while the controls show.
            let lift: CGFloat = showsControls && failure == nil ? (verticalSizeClass == .compact ? 72 : 96) : 0
            ZStack {
                JellySubtitles(cues: cues, clock: subtitleClock, delay: subtitleDelay, look: subtitleLook, insets: safe.safeAreaInsets,
                               fill: fill, videoPixels: videoSize, pixelAspect: usesMPV ? 1 : CGFloat(engine?.sourceVideoPixelAspectRatio ?? 1),
                               originalSize: CGSize(width: videoSize.width / displayScale, height: videoSize.height / displayScale),
                               sheet: subtitleLook.styled == "mine" ? nil : assSheet, lift: lift,
                               translated: translator.translating ? translator.lines : nil)
                // mpv's line, translated (mpv draws its own see-through meanwhile).
                if appDrawsMPVSubtitles, !mpvLine.isEmpty {
                    JellyTranslatedLine(text: translator.translating ? (translator.lines[mpvLine] ?? mpvLine) : mpvLine,
                                        look: subtitleLook, insets: safe.safeAreaInsets, lift: lift)
                }
                if translatedTag { translatedLabel(bottom: safe.safeAreaInsets.bottom) }
                if !usesMPV, heavy.secondSubtitle != nil {
                    JellySecondSubtitle(cues: heavy.secondCues, clock: subtitleClock, delay: subtitleDelay, look: subtitleLook, insets: safe.safeAreaInsets,
                                        lowered: showsControls && failure == nil ? (verticalSizeClass == .compact ? 56 : 78) : 0)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsControls)
            .ignoresSafeArea()
        }.allowsHitTesting(false)
    }
    private func translatedLabel(bottom: CGFloat) -> some View {
        Label("Translated from " + translator.sourceName, systemImage: "translate")
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10).frame(height: 24).background(.black.opacity(0.5), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, max(bottom, 10)).transition(.opacity)
    }
    /// The rating card at the top corner, while it shows.
    @ViewBuilder private var ratingLayer: some View {
        if showsRating, let ratingInfo, !showsControls, !screenLocked, failure == nil {
            JellyRatingCardView(info: ratingInfo)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 16).padding(.leading, verticalSizeClass == .compact ? 8 : 20).padding(.trailing, 60)
                .transition(.opacity).allowsHitTesting(false)
        }
    }

    /// The player: its layers, then what it does as it opens, plays and closes. Its parts are wrapped
    /// (AnyView) so the player's type stays shallow: written out whole it was hundreds of levels deep,
    /// and Swift working it out on the first frame ran an iPhone's 1 MB main-thread stack out (the
    /// crash on opening a video; the Simulator's 8 MB hid it).
    private var player: some View {
        AnyView(playerTasks)
            .task(id: thumbnailIndex) { await loadThumbnail(thumbnailIndex) }
            .task(id: state == .playing) {
                // Your place, saved every 15 seconds while it plays.
                guard state == .playing else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, state == .playing else { return }
                    guard failure == nil, openedID == current.id else { continue }
                        heavy.reopenedAfterLoss = false
                        if heavy.movedItself { JellyMPVChoice.set(current.id, usesMPV) }
                    savePlace()
                    report("progress")
                }
            }
            .onChange(of: state) { _, now in
                if now == .playing { scheduleHide() }
                if now == .paused || now == .playing { report("progress") }
                if now == .paused { savePlace() }
                updateSystem()
                if now == .ended {
                    guard openedID == current.id, failure == nil else { return }
                    if duration > 0, exactTime < duration * 0.9, !writes.completed {
                        stopped("The stream ended early.")
                        return
                    }
                    reachedEnd(exactTime, ended: true)
                }
                // Not while the sleep timer is ending this episode.
                if now == .ended, autoplay, !fadingOut, !sleepAtEnd, nextEpisode != nil, countdown == nil { startCountdown() }
                if now == .ended { askForRating() }
            }
            // A film's credits: few wait for the very end.
            .onChange(of: activeSegment?.kind == "Outro" && current.item.kind == "Movie") { _, credits in if credits { askForRating() } }
            .onChange(of: current.id) { _, _ in withAnimation { heavy.endCard = nil } }
            .onChange(of: enhanceWanted, initial: true) { _, _ in enhance() }
            .onChange(of: state) { _, _ in enhance() }
            .onDisappear { heavy.enhancer.stop(); heavy.glow.stop(); JellyOwnSubtitle.clear() }
            .fileImporter(isPresented: Binding(get: { heavy.pickingFile }, set: { heavy.pickingFile = $0 }), allowedContentTypes: JellyOwnSubtitle.types) { picked in
                if case .success(let url) = picked { Task { await openOwnSubtitle(url) } }
            }
    }
    private var playerLayers: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if usesMPV {
                AnyView(mpvPicture)
            } else if let engine {
                AnyView(picture(engine))
                AnyView(enhanceLayer).opacity(leaving && stillShown ? 0 : 1)
            }
            Group { overPicture }.opacity(leaving ? 0 : 1).allowsHitTesting(!leaving)
        }
    }
    /// Everything over the picture, each in the screen's own place.
    @ViewBuilder private var overPicture: some View {
        AnyView(subtitleLayer)
        // One finger: tap for the controls, double tap 15 seconds back (left) or on (right), hold
        // for 2x, swipe sideways to move through the video, up or down for brightness (left) or
        // volume (right). Two fingers: tap to pause or play, pinch for Fill or Fit.
        JellyGestureLayer(
            tap: {
                touched()
                closeMenus()
                withAnimation(.easeInOut(duration: 0.2)) { showsControls.toggle() }
                if showsControls { scheduleHide() }
            },
            fingers: { fingers($0, at: $1) },
            doubleTap: { left in skip(Double(left ? -skipSeconds : skipSeconds)) },
            twoFingerTap: { togglePlay() },
            hold: { began in if began { startHold() } else { endHold() } },
            pan: { phase in panned(phase) },
            pinch: { scale in
                if scale > 1.15, fill != .fill { setFill(.fill) }
                else if scale < 0.87, fill != .fit { setFill(.fit) }
            }
        )
        .ignoresSafeArea().allowsHitTesting(!screenLocked)
        if swipeKind == .seek, let scrub {
            seekCard(scrub)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, showsControls ? (verticalSizeClass == .compact ? 150 : 190) : 34)
                .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsControls)
                .transition(.opacity).allowsHitTesting(false)
        }
        // A two-finger tap pauses or plays without a sign over the picture (the controls' own play
        // button shows which, when they're up).
        if buffering, !showsControls, failure == nil {
            ProgressView().controlSize(.large).tint(.white).allowsHitTesting(false)
        }
        JellyVolumeView(volume: volume).frame(width: 1, height: 1).opacity(0.01).allowsHitTesting(false)
        // With the controls up, the bars at the edges already show a swipe, and the volume buttons.
        if let level, !(level.symbol.hasPrefix("sun") ? levelsUp : volumeUp) {
            levelHUD(level).transition(.opacity).allowsHitTesting(false)
        }
        if showsInfo, !usesMPV, let engine, failure == nil, !screenLocked {
            JellyPlaybackInfo(engine: engine, serverFrameRate: frameRate, enhancer: heavy.enhancer)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, verticalSizeClass == .compact ? 64 : 110).padding(.trailing, 16)
                .allowsHitTesting(false)
        }
        // Holding plays at 2x either way; the badge shows only with the controls up.
        if holding, showsControls {
            Label("2x", systemImage: "forward.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 16).frame(height: 38).glassEffect(.regular, in: Capsule())
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 18).transition(.opacity).allowsHitTesting(false)
        }
        AnyView(ratingLayer)
        if let skipFlash {
            JellySeekArrows(forward: skipFlash > 0, tap: skipTaps)
                .frame(maxWidth: .infinity, alignment: skipFlash < 0 ? .leading : .trailing)
                .padding(.horizontal, verticalSizeClass == .compact ? 130 : 44)
                .allowsHitTesting(false)
        }
        if screenLocked {
            AnyView(lockedLayer)
        } else {
            // The controls stay built and only fade: building them again on every tap (their glass
            // included) held up the picture for a moment as they came back.
            let controlsUp = (showsControls || failure != nil) && panel != .advanced
            Group { AnyView(controls); AnyView(centerControls) }
                .opacity(controlsUp ? 1 : 0).allowsHitTesting(controlsUp || controlsFading).accessibilityHidden(!controlsUp)
            AnyView(levelBars)
        }
        if let segment = activeSegment, panel == nil, countdown == nil, failure == nil, !screenLocked {
            if skipMode(segment.kind) == .button { AnyView(skipButton(segment)).transition(.opacity) }
            else if let pendingSkip, pendingSkip.start == segment.StartTicks { AnyView(autoSkipButton(segment, at: pendingSkip.at)).transition(.opacity) }
        }
        // Locked, they show but take no touches (the lock's own button is under them).
        if let countdown, let next = nextEpisode { AnyView(upNext(next, in: countdown)).allowsHitTesting(!screenLocked) }
        if let card = heavy.endCard, stillWatching == nil, panel == nil, failure == nil, !screenLocked { AnyView(endCard(card)).transition(.opacity) }
        if let next = stillWatching { AnyView(stillWatchingCard(next)).allowsHitTesting(!screenLocked).transition(.opacity) }
        if let panel {
            if panel == .advanced { AnyView(advancedCard).transition(.opacity) }
            else if panel == .episodes { AnyView(episodesPanel).transition(.opacity) }
            else { AnyView(panelView(panel)).transition(.opacity) }
        }
        if let notice {
            Text(notice).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 34).background(.black.opacity(0.7), in: Capsule())
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, 14).transition(.opacity).allowsHitTesting(false)
        }
    }
    /// The layers with how the player opens and closes, and what follows the decoder's settings.
    private var playerTasks: some View {
        AnyView(playerLayers)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        // The menus (Liquid Glass) dark over the picture, as the controls are.
        .preferredColorScheme(.dark)
        .onAppear {
            if Haptics.enabled { holdTap.prepare() }
            brightnessLevel = Double(JellyScreen.brightness)
            // Turned as it opens, not once the video has loaded (lists come without the picture's size).
            turnToPicture(Self.expectedSize(current.item))
        }
        .onChange(of: videoSize) { _, size in turnToPicture(size) }
        .onDisappear {
            unlockHideTask?.cancel()
            translationHideTask?.cancel()
            if let brightnessAtOpen { JellyScreen.brightness = brightnessAtOpen }
            heavy.loadID = UUID()
            countdownTask?.cancel()
            report("stop")
            savePlace()
            // Where it was, so a Chromecast taking over starts there.
            if JellyCast.shared.connected, openedID == current.id {
                JellyCast.shared.handoff = (current.id, exactTime, current.source, .now)
            }
            engine?.stop()
            mpv.stop()
            endTranscode()
            translator.close()
            tidyDownload()
            heavy.system.end()
            // The sound let go, so music that was playing before carries on (not while JellySpace's
            // own music plays).
            if !JellyMusic.shared.playing { JellyAudioSession.release() }
            refresh.hold(0)
            OrientationLock.set(.portrait, turnTo: .portrait)
        }
        .task(id: current.id + (usesMPV ? "|mpv" : "|") + "\(startRun)") { await start() }
        // mpv's output follows smooth motion and Super Resolution (AVFoundation without them, the
        // GPU with either).
        .onChange(of: mpvOnGPU) { _, _ in moveMPVOutput() }
        // mpv's smooth motion holds the screen at its rate while it plays.
        // Set again when it's changed, and when the phone gets hot or goes into Low Power Mode (off
        // then, back after).
        .task(id: usesMPV ? "\(activeSmooth)|\(activeSuperResolution)" : "") {
            refresh.hold(usesMPV && state == .playing ? activeSmooth : 0)
            if usesMPV {
                mpv.setSmooth(activeSmooth, fps: frameRate)
                mpv.setSuperResolution(activeSuperResolution)
            }
        }
        // Paused (or ended), the screen's rate is let go: it was held at 60 or 120 Hz while nothing moved.
        .onChange(of: state == .playing) { _, playing in if usesMPV { refresh.hold(playing ? activeSmooth : 0) } }
        .onChange(of: JellyPower.shared.constrained) { _, constrained in easeOff(constrained) }
        .onChange(of: scenePhase) { _, phase in sceneChanged(phase) }
    }
    /// Leaving the app and coming back to it.
    private func sceneChanged(_ phase: ScenePhase) {
        if phase != .active, !heavy.dimmedAway, let brightnessAtOpen {
            // Your own brightness back while you're away: iOS keeps what an app sets until the phone locks, and
            // takes no change once the app is in the background (so as it leaves, not after).
            heavy.dimmedAway = true
            JellyScreen.brightness = brightnessAtOpen
        }
        switch phase {
        case .background:
            savePlace()
            // mpv's Metal layer can't draw in the background: the picture goes off there (the sound plays on).
            // (In Picture in Picture its window still shows it.)
            if usesMPV, !pip.active { mpv.showVideo(false) }
        case .active:
            if heavy.dimmedAway {
                heavy.dimmedAway = false
                let now = JellyScreen.brightness
                if let brightnessAtOpen, abs(now - brightnessAtOpen) < 0.02 {
                    JellyScreen.brightness = CGFloat(brightnessLevel)
                } else {
                    // Changed meanwhile (in Control Center): yours stays.
                    brightnessAtOpen = nil
                    brightnessLevel = Double(now)
                }
            }
            if usesMPV { mpv.showVideo(true) } else { restoreVideo() }
            if failure == Self.lostConnection { connectionLost() }
        default:
            break
        }
    }
    /// AetherEngine lets go of a video left paused in the background (fifteen seconds on, so nothing of it
    /// crosses a suspension) and has to open it again before it can play: until then Play did nothing. Opened
    /// where it was, still paused, as Sodalite does; a play pressed meanwhile counts (the engine keeps it).
    private func restoreVideo(playing: Bool = false) {
        guard !usesMPV, let engine, engine.needsForegroundVideoRestore, !heavy.restoring else { return }
        heavy.restoring = true
        Task {
            // A failure is said by the engine's own state (see engineState).
            _ = try? await engine.reloadAtCurrentPosition { $0.autoplay = playing }
            heavy.restoring = false
        }
    }
    /// AetherEngine's state as the player shows it. A seek on its way keeps the play or pause it was in, as
    /// Sodalite has it (the button turned to Play during every seek); a failure mid-video says why.
    private func engineState(_ now: PlaybackState) {
        guard now != .seeking else { return }
        took(now)
        if now == .playing { pip.rebuildIfNeeded() }
        if case .error(let reason) = now, heavy.loading == 0, openedID == current.id { stopped(reason) }
    }
    /// AetherEngine gave up mid-video (it stayed on its last picture, with a Play that did nothing): its reason,
    /// unless the server turns out to be gone, or the file.
    private func stopped(_ reason: String) {
        failure = "The video stopped: " + reason
        let id = current.id, run = startRun, url = current.url, load = heavy.loadID
        Task {
            let served = await Self.served(url)
            guard current.id == id, startRun == run, heavy.loadID == load, failure != nil else { return }
            if served == .unreachable { connectionLost() }
            if served == .missing { failure = Self.missingFile }
        }
    }
    /// Probe only the failed file. A manual retry, episode change, casting or dismissal
    /// invalidates the load before any late answer can start playback.
    private func connectionLost() {
        failure = Self.lostConnection
        stopCountdown()
        guard !heavy.recovering, !heavy.reopenedAfterLoss, scenePhase == .active else { return }
        heavy.recovering = true
        let load = heavy.loadID, id = current.id, url = current.url
        let position = openedID == id && (!usesMPV || mpv.hasLoaded) ? exactTime : heavy.openingPosition
        Task {
            defer { if heavy.loadID == load { heavy.recovering = false } }
            @MainActor func valid() -> Bool {
                !Task.isCancelled && heavy.loadID == load && current.id == id && scenePhase == .active
                    && failure == Self.lostConnection && !JellyCast.shared.connected
            }
            for delay in [2, 5, 10] {
                try? await Task.sleep(for: .seconds(delay))
                guard valid() else { return }
                // You left home (or came back) mid-video: the server's other address.
                await JellyRoute.shared.check()
                guard valid() else { return }
                if let now = JellySpace.client, now.place == current.client.place, now.base != current.client.base,
                   var moved = JellySpace.playback(current.item, client: now, source: current.source), await Self.served(moved.url) == .here {
                    guard valid() else { return }
                    moved.queue = current.queue
                    current = moved
                    heavy.reopenedAfterLoss = true
                    reopen(at: position)
                    return
                }
                let answer = await Self.served(url)
                guard valid() else { return }
                switch answer {
                case .here:
                    heavy.reopenedAfterLoss = true
                    reopen(at: position)
                    return
                case .missing: failure = Self.missingFile; return
                case .refused: failure = "Jellyfin refused playback. Check the connection and sign-in."; return
                case .unreachable: continue
                }
            }
        }
    }

    static let lostConnection = "The connection to your server was lost."
    static let missingFile = "This file isn’t available on the server right now. Its drive may be unplugged."
    /// The engine playing is in another state. A sleep timer that ran out while it was paused is over (it
    /// paused the video again eight seconds after you played it).
    private func took(_ now: PlaybackState) {
        if state == .paused, now == .playing, let sleepAt, sleepAt <= .now, !fadingOut { setSleep(nil) }
        // It plays after all (a failure another decoder got past).
        if now == .playing, failure != nil { failure = nil }
        state = now
    }

    @ViewBuilder private func picture(_ engine: AetherEngine) -> some View {
        let surface = AetherPlayerSurface(engine: engine)
            .opacity(leaving && stillShown ? 0 : 1)
            .overlay {
                JellyStillSurface(view: heavy.outgoingStill).opacity(stillShown ? 1 : 0).allowsHitTesting(false)
            }
            .onReceive(engine.$hasFirstFrameReadyForDisplay) { nextFrame($0) }
            .onReceive(engine.$state) { engineState($0) }
            .onReceive(engine.clock.$currentTime) { seconds in tick(seconds) }
            // The subtitles' clock only while some show (it redrew them ten times a second for nothing).
            .onReceive(engine.clock.$sourceTime) { seconds in if activeSubtitle != nil || heavy.secondSubtitle != nil { subtitleClock.time = seconds } }
            .onReceive(engine.$duration) { duration = $0 }
            .onReceive(engine.$audioTracks) { tracks in
                // Made smaller by the server, only one sound comes: the file's own list stands in.
                guard heavy.transcode == nil else { audioTracks = Self.soundTracks(loadedInfo?.info, source: current.source); return }
                audioTracks = tracks; pickRememberedAudio(tracks)
            }
            .onReceive(engine.$subtitleTracks) { tracks in
                subtitleTracks = tracks
                assSheet = JellyASSSheet(tracks.first { $0.id == activeSubtitle }?.assHeader)
                pickDefaultSubtitle(tracks)
                pickRememberedSecond(tracks)
            }
            .onReceive(engine.$secondarySubtitleCues) { heavy.secondCues = $0 }
            .onReceive(engine.$activeAudioTrackIndex) { activeAudio = heavy.transcode == nil ? $0 : heavy.transcode?.audio }
            .onReceive(engine.$activeSubtitleTrackIndex) { index in
                activeSubtitle = index
                assSheet = JellyASSSheet(subtitleTracks.first { $0.id == index }?.assHeader)
            }
            .onReceive(engine.$subtitleCues) { incoming in
                cues = incoming
                guard !usesMPV, assSheet != nil, subtitleLook.styled != "mine", advancedTrack != subtitleIdentity,
                      incoming.contains(where: { $0.text.map(JellyASSSheet.needsAdvancedRenderer) == true }) else { return }
                advancedTrack = subtitleIdentity
                show("Complex subtitles detected. More → Use mpv for subtitles", for: 6)
            }
            .onReceive(engine.$softwarePiPSource) { _ in pip.rebuild() }
            .onReceive(engine.$sourceVideoWidth) { videoSize.width = CGFloat($0) }
            .onReceive(engine.$sourceVideoHeight) { videoSize.height = CGFloat($0) }
            .onReceive(engine.$isBuffering) { buffering = $0 }
            .onReceive(engine.$activeUpscale) { status in
                if status?.disabledReason != nil, upscale?.disabledReason == nil { show("Upscaling paused for this video") }
                upscale = status
            }
            // How far it's loaded: on the bar's clock (it came about ten times a second and redrew the
            // whole player with it), and only as it moves by half a second.
            .onReceive(engine.clock.$bufferedPosition) { value in
                if abs(value - barClock.buffered) >= 0.5 || value < barClock.buffered { barClock.buffered = value }
            }
            .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume).receive(on: DispatchQueue.main)) { volumeChanged($0) }
        if fill == .original, videoSize.width > 0, videoSize.height > 0 {
            // Its own pixel size: one video pixel per screen pixel, cropped if it's bigger than the screen.
            surface.frame(width: videoSize.width / displayScale, height: videoSize.height / displayScale)
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped().ignoresSafeArea()
        } else {
            surface.ignoresSafeArea()
        }
    }

    /// mpv's picture, with its clock, tracks and size fed into the same state as AetherEngine's (mpv
    /// draws the subtitles itself, so none come through for the player's own).
    private var mpvPicture: some View {
        JellyMPVSurface(player: mpv, smooth: activeSmooth, gpu: mpvOnGPU, fill: fill)
            .id(startRun)
            .onReceive(mpv.$state) { now in
                took(now)
                if now == .playing || now == .paused { pip.use(mpv: mpv, layer: mpv.pictureLayer) }
                pip.changed()
            }
            // mpv draws its own subtitles (and the app's, translated or filled, follow its line), so the
            // player's subtitle clock isn't needed here.
            .onReceive(mpv.$time) { seconds in tick(seconds); pip.follow(seconds) }
            .onReceive(mpv.$duration) { seconds in duration = seconds; updateSystem(duration: seconds); pip.changed() }
            .onReceive(mpv.$buffering) { buffering = $0; updateSystem(stalled: $0) }
            .onReceive(mpv.$audioTracks) { tracks in audioTracks = tracks; pickRememberedAudio(tracks) }
            .onReceive(mpv.$subtitleTracks) { tracks in subtitleTracks = tracks; pickDefaultSubtitle(tracks); pickRememberedSecond(tracks) }
            .onReceive(mpv.$audioID) { activeAudio = $0 }
            .onReceive(mpv.$subtitleID) { activeSubtitle = $0 }
            .onReceive(mpv.$subtitleText) { text in
                mpvLine = JellyPlainLines.plain(text)
                if translator.wanted { translator.want([mpvLine]) }
            }
            .onReceive(mpv.$videoSize) { size in if size.width > 0, size.height > 0 { videoSize = size } }
            .onReceive(mpv.$failure) { reason in if let reason { mpvFailed(reason) } }
            .onReceive(AVAudioSession.sharedInstance().publisher(for: \.outputVolume).receive(on: DispatchQueue.main)) { volumeChanged($0) }
            .ignoresSafeArea()
    }

    /// The engine's clock, ten times a second. The progress bar follows it on its own clock, ten times
    /// a second while the controls show (once with them hidden, so the screen can rest at the video's
    /// own rate); the player's `time` once a second, for what reads it (the skip buttons, the end, the
    /// sleep timer). The whole player redrawing ten times a second rebuilt every button and menu with
    /// it, so a menu tapped while a video played often didn't open, or closed again.
    private func tick(_ seconds: Double) {
        let barStep = showsControls || scrub != nil ? 0.1 : 1
        if abs(seconds - barClock.time) >= barStep - 0.01 || seconds < barClock.time { barClock.time = seconds }
        if abs(seconds - time) >= 0.99 || seconds < time { time = seconds }
        reachedEnd(seconds); autoSkip(); checkSleep()
        if !usesMPV, translator.due(at: subtitleClock.time, count: cues.count) { feedTranslator() }
    }
    /// The rating card: read as the video opens; shown a second after it starts playing (waiting up to
    /// a minute for that), for six seconds. Off in Settings → JellySpace → Playback.
    private func showRatingCard() async {
        showsRating = false
        ratingInfo = nil
        guard UserDefaults.standard.object(forKey: JellyPrefs.ratingCardKey) as? Bool ?? true else { return }
        let item = current.item
        guard ["Movie", "Episode", "Video", "MusicVideo"].contains(item.kind),
              let info = await JellyRatingCard.load(item, client: current.client) else { return }
        var waited = 0
        while state != .playing, waited < 240, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            waited += 1
        }
        guard !Task.isCancelled, state == .playing else { return }
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        ratingInfo = info
        withAnimation(.easeInOut(duration: 0.4)) { showsRating = true }
        try? await Task.sleep(for: .seconds(6))
        withAnimation(.easeInOut(duration: 0.6)) { showsRating = false }
    }
    /// The next text lines (from a second ago on) handed to the translator, the soonest first.
    private func feedTranslator() {
        let from = subtitleClock.time - subtitleDelay - 1
        let texts = cues.filter { $0.endTime >= from }.sorted { $0.startTime < $1.startTime }.prefix(40).compactMap { cue -> String? in
            if case .image = cue.body { return JellyPlainLines.readText(cue, look: subtitleLook) }
            return cue.text.map(JellyPlainLines.plain)
        }
        translator.want(texts)
    }

    // The engine playing now: AetherEngine, or mpv.
    private func enginePlay() {
        if usesMPV { mpv.play() }
        else if engine?.needsForegroundVideoRestore == true { restoreVideo(playing: true) }
        else { engine?.play() }
    }
    private func enginePause() { if usesMPV { mpv.pause() } else { engine?.pause() } }
    private func engineRate(_ rate: Float) {
        guard usesMPV else { engine?.setRate(rate); return }
        mpv.setRate(rate)
        updateSystem(rate: rate)
    }
    /// mpv's lock-screen card (AetherEngine keeps its own), as it plays, pauses, moves or changes speed.
    private func updateSystem(position: Double? = nil, duration length: Double? = nil, rate: Float? = nil, stalled: Bool? = nil) {
        guard usesMPV else { return }
        // Waiting for the network, the card's time stands still too.
        heavy.system.update(playing: state == .playing, position: position ?? exactTime, duration: length ?? duration,
                            rate: (stalled ?? buffering) ? 0 : Double(rate ?? (holding ? 2 : speed)))
    }
    private func engineVolume(_ value: Float) { if usesMPV { mpv.setVolume(value) } else { engine?.volume = value } }
    private func engineAudio(_ id: Int) { if usesMPV { mpv.selectAudio(id) } else { engine?.selectAudioTrack(index: id) } }
    private func engineSubtitle(_ id: Int?) {
        if usesMPV { mpv.selectSubtitle(id) } else if let id { engine?.selectSubtitleTrack(index: id) } else { engine?.clearSubtitle() }
    }
    private func engineSubtitleDelay(_ seconds: Double) { if usesMPV { mpv.setSubtitleDelay(seconds) } else { engine?.setSoftwareSubtitleDelay(seconds) } }
    private func engineAudioDelay(_ seconds: Double) { if usesMPV { mpv.setAudioDelay(seconds) } else { engine?.setAudioDelay(seconds) } }

    /// Double tap: 15 seconds back or on, with three arrows running that way on that side (each tap
    /// runs them again; they go a moment after the last).
    private func skip(_ seconds: Double) {
        guard canSkip else { touched(); return }
        jump(seconds)
        skipTaps += 1
        let tap = skipTaps
        skipFlash = seconds
        Task { try? await Task.sleep(for: .milliseconds(900)); if skipTaps == tap { skipFlash = nil } }
    }
    /// Two-finger tap: pause or play, quietly (no sign over the picture).
    private func togglePlay() {
        touched()
        guard state == .playing || state == .paused else { return }
        if state == .playing { enginePause() } else { enginePlay() }
    }
    /// Hold: 2x while the finger stays down.
    private func startHold() {
        touched()
        guard holdOn, !holding, state == .playing, swipeKind == nil else { return }
        // The speed first, then the tap and the "2x" badge on the next turn of the main thread, so
        // nothing else runs at the moment the engine re-times its frames (the engine's own re-sync
        // is a tiny hitch on AetherEngine's routes; mpv paces frames itself and has none).
        engineRate(2)
        holding = true
        DispatchQueue.main.async {
            guard Haptics.enabled else { return }
            holdTap.impactOccurred()
            holdTap.prepare()
        }
    }
    private func endHold() {
        guard holding else { return }
        engineRate(speed)
        holding = false
    }

    /// A one-finger swipe. Sideways: through the video (the whole width is three minutes, so a short
    /// swipe is a fine move), shown on a card and played from where you let go. Up or down: brightness
    /// on the left, volume on the right (the whole height is 0 to full; swipes from the very top or
    /// bottom edge are the system's).
    private func panned(_ phase: JellyPan) {
        switch phase {
        case .began(let at, let velocity, let area):
            touched()
            guard !holding else { return }
            swipeArea = area
            if abs(velocity.x) > abs(velocity.y) {
                guard swipeSeekOn, duration > 0, state != .loading, state != .idle else { return }
                swipeKind = .seek
                swipeStart = time
                scrub = time
            } else {
                guard swipeLevelsOn, at.y > 44, at.y < area.height - 44 else { return }
                let brightness = at.x < area.width / 2
                if brightness, brightnessAtOpen == nil { brightnessAtOpen = JellyScreen.brightness }
                swipeKind = brightness ? .brightness : .volume
                swipeStart = brightness ? Double(JellyScreen.brightness) : Double(volume.level)
            }
        case .changed(let move):
            guard let kind = swipeKind, let start = swipeStart else { return }
            if kind == .seek {
                scrub = min(max(0, start + Double(move.x) * 180 / Double(max(1, swipeArea.width))), duration)
            } else {
                let value = min(1, max(0, start - Double(move.y / max(1, swipeArea.height * 0.85))))
                if kind == .brightness { JellyScreen.brightness = CGFloat(value); brightnessLevel = value } else { volume.set(Float(value)); heavy.volumeLevel = value; heavy.volumeSetAt = .now }
                levelTask?.cancel()
                level = (kind == .brightness ? "sun.max.fill" : Self.speaker(value), value)
            }
        case .ended, .cancelled:
            if swipeKind == .seek {
                if case .cancelled = phase {
                    // iOS took the touch (a swipe home, a call's banner): the video stays where it was.
                    scrub = nil
                    scheduleHide()
                } else if let target = scrub {
                    Task { await seek(target); if scrub == target { scrub = nil }; scheduleHide() }
                }
            } else if swipeKind != nil {
                hideLevel()
            }
            withAnimation(.easeOut(duration: 0.2)) { swipeKind = nil }
            swipeStart = nil
        }
    }
    /// While swiping sideways: the thumbnail there (when the server has them), where you are of how
    /// long, and how far you've moved, on a glass capsule.
    private func seekCard(_ target: Double) -> some View {
        let change = target - (swipeStart ?? target)
        return VStack(spacing: 8) {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 200, height: thumbnailHeight * 200 / 160).clipShape(RoundedRectangle(cornerRadius: 12))
            }
            VStack(spacing: 1) {
                Text(Self.clock(target) + " / " + Self.clock(duration)).font(.system(size: 22, weight: .semibold)).monospacedDigit()
                Text((change < 0 ? "−" : "+") + Self.offset(abs(change))).font(.system(size: 15, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white.opacity(0.6))
            }
            .foregroundStyle(.white).padding(.horizontal, 24).padding(.vertical, 9)
            .glassEffect(.regular, in: Capsule())
        }
    }
    /// How far a swipe moves: "01:10", "1:02:05".
    static func offset(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let whole = Int(seconds.rounded())
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60) : String(format: "%02d:%02d", whole / 60, whole % 60)
    }
    /// The level goes a moment after its last change.
    private func hideLevel() {
        levelTask?.cancel()
        levelTask = Task { try? await Task.sleep(for: .milliseconds(900)); if !Task.isCancelled { withAnimation { level = nil } } }
    }
    private static func speaker(_ level: Double) -> String { level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill" }
    /// The phone's volume buttons: the bar at the right, as a swipe's (the player's hidden volume view keeps
    /// the system's own away, so pressing them showed nothing).
    private func volumeChanged(_ value: Float) {
        let before = heavy.volumeSeen
        heavy.volumeSeen = value
        // (Not the phone's echo of a drag, a step behind the finger; once it has rested, the bar is what the
        // phone says, a volume button pressed just after included.)
        if heavy.volumeDragged { settleVolume() } else { heavy.volumeLevel = Double(value) }
        // Not as the video opens (the phone says its volume again as the sound starts), nor a swipe's own.
        guard let before, abs(before - value) > 0.001, swipeKind != .volume, openedID == current.id, state == .playing || state == .paused else { return }
        level = (Self.speaker(Double(value)), Double(value))
        hideLevel()
    }
    private func settleVolume() {
        heavy.volumeSettling?.cancel()
        heavy.volumeSettling = Task {
            while heavy.volumeDragged { try? await Task.sleep(for: .milliseconds(60)); if Task.isCancelled { return } }
            if let seen = heavy.volumeSeen { heavy.volumeLevel = Double(seen) }
        }
    }
    /// The level as a standing bar at the middle of its side: brightness on the left, volume on the
    /// right (the side the swipe is on), the icon above it.
    private func levelHUD(_ level: (symbol: String, value: Double)) -> some View {
        let brightness = level.symbol.hasPrefix("sun")
        let height: CGFloat = verticalSizeClass == .compact ? 130 : 170
        return VStack(spacing: 12) {
            Image(systemName: level.symbol).font(.system(size: 17, weight: .semibold)).frame(height: 22)
            Capsule().fill(.white.opacity(0.25)).frame(width: 6, height: height)
                .overlay(alignment: .bottom) { Capsule().fill(.white).frame(width: 6, height: height * level.value) }
        }
        .foregroundStyle(.white).padding(.vertical, 16).frame(width: 44).glassEffect(.regular, in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: brightness ? .leading : .trailing)
        .padding(.horizontal, 24)
    }

    // MARK: Orientation and locks

    /// Closes the player. Sideways, the screen turns upright first and the player goes then, as an upright one
    /// does: closed while it turned, iOS sent it tumbling into a corner over the page (owner's recording).
    private func leave() {
        guard OrientationLock.current != .portrait else { OrientationLock.leaving(); dismiss(); return }
        guard !leaving else { return }
        withAnimation(.easeOut(duration: 0.12)) { leaving = true }
        Task {
            await holdPicture()
            OrientationLock.set(.portrait, turnTo: .portrait)
            for _ in 0..<20 where OrientationLock.current != .portrait { try? await Task.sleep(for: .milliseconds(40)) }
            try? await Task.sleep(for: .milliseconds(320))
            dismiss()
        }
    }

    /// The picture as it is, in the view that turns along with the screen (the video's own layer took its new,
    /// small size at once and turned after). Not waited for long: without it, it turns as it did.
    private func holdPicture() async {
        guard !usesMPV, let engine else { return }
        let still = heavy.outgoingStill
        still.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
        heavy.stillAwaitsNext = false; heavy.leavingHeld = nil
        Task { heavy.leavingHeld = await engine.holdOutgoingPicture(on: still) }
        for _ in 0..<12 where heavy.leavingHeld == nil { try? await Task.sleep(for: .milliseconds(20)) }
        if heavy.leavingHeld == true { stillShown = true }
    }

    /// The picture's size before the video has loaded. Jellyfin's lists leave it out: films, episodes and
    /// trailers are taken as wide (a tall one turns upright once it's known), anything else waits for its own.
    static func expectedSize(_ item: JellyfinClient.Item) -> CGSize {
        if let width = item.Width, let height = item.Height, width > 0, height > 0 { return CGSize(width: width, height: height) }
        return ["Movie", "Episode", "Trailer"].contains(item.kind) ? CGSize(width: 16, height: 9) : .zero
    }
    /// With rotation locked, the picture's own way up: upright for a tall video, sideways otherwise.
    private func turnToPicture(_ size: CGSize) {
        guard rotationLocked, !heavy.rotationHeld, !leaving, size.width > 0, size.height > 0 else { return }
        let upright = size.height > size.width * 1.05
        OrientationLock.set(upright ? .portrait : .landscape, turnTo: upright ? .portrait : .landscape)
    }
    /// Lock: stays as it is now. Unlock: turns with the phone.
    private func toggleRotation() {
        rotationLocked.toggle()
        // Locked by you, it stays that way for whatever plays next (another quality's size turned it again).
        heavy.rotationHeld = rotationLocked
        if rotationLocked {
            let now = OrientationLock.current
            OrientationLock.set(now, turnTo: now)
            show("Rotation locked")
        } else {
            OrientationLock.set(.allButUpsideDown, turnTo: .allButUpsideDown)
            show("Rotation unlocked")
        }
        scheduleHide()
    }
    private func lockScreen() {
        guard heavy.turnLock() else { return }
        closeMenus()
        withAnimation(.easeInOut(duration: 0.2)) { screenLocked = true; showsControls = false; panel = nil }
        flashUnlock()
    }
    private func flashUnlock() {
        unlockHideTask?.cancel()
        withAnimation { unlockShown = true }
        unlockHideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, !heavy.fingerDown else { return }
            withAnimation { unlockShown = false }
        }
    }

    /// Brightness in the middle of the left edge, volume in the middle of the right (owner's idea and drawing,
    /// 24 December 2026): drag either, or swipe up and down on its half as before. Upright they stand on the
    /// picture, between the edge and the skip buttons; sideways a little above the middle, clear of Skip Intro.
    private var levelBars: some View {
        let compact = verticalSizeClass == .compact, barUp = levelsUp, volumeUp = self.volumeUp
        let loud = heavy.volumeLevel
        return ZStack {
            levelBar(loud: false, symbol: "sun.max", value: brightnessLevel) { setBrightness($0) }
                .accessibilityLabel("Brightness").accessibilityIdentifier("jellyspace-brightness")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            levelBar(loud: true, symbol: loud <= 0 ? "speaker.slash.fill" : loud < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill", value: loud) { setVolume($0) }
                .accessibilityLabel("Volume").accessibilityIdentifier("jellyspace-volume")
                .opacity(volumeUp ? 1 : 0).allowsHitTesting(volumeUp).accessibilityHidden(!volumeUp)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, compact ? 30 : 0).offset(y: compact ? -28 : 0)
        .ignoresSafeArea(edges: .vertical)
        .opacity(barUp ? 1 : 0).allowsHitTesting(barUp).accessibilityHidden(!barUp)
    }
    private var levelsUp: Bool { showsControls && failure == nil && panel == nil }
    /// Not under what else comes up at the right (a change of volume shows on the bar in the middle then).
    private var volumeUp: Bool { levelsUp && !showsInfo && countdown == nil && heavy.endCard == nil && stillWatching == nil }
    private func levelBar(loud: Bool, symbol: String, value: Double, set: @escaping (Double) -> Void) -> some View {
        let length: CGFloat = verticalSizeClass == .compact ? 110 : 130
        return VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: loud ? 14 : 18, weight: .medium)).contentTransition(.symbolEffect(.replace)).frame(width: 26, height: 20)
            ZStack(alignment: .bottom) {
                Capsule().fill(.white.opacity(0.3)).frame(width: 4)
                Capsule().fill(.white).frame(width: 4, height: length * min(1, max(0, value)))
            }
            .frame(width: 36, height: length)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in set(1 - Double(drag.location.y / length)) }
                    .onEnded { _ in scheduleHide() }
            )
        }
        .foregroundStyle(.white).shadow(color: .black.opacity(0.45), radius: 6)
        .accessibilityElement().accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { set(value + 0.1) } else if direction == .decrement { set(value - 0.1) }
            scheduleHide()
        }
    }
    private func setVolume(_ value: Double) {
        let level = min(1, max(0, value))
        heavy.volumeLevel = level; heavy.volumeSetAt = .now
        volume.set(Float(level))
        touched()
        scheduleHide()
    }
    private func setBrightness(_ value: Double) {
        let level = min(1, max(0, value))
        if brightnessAtOpen == nil { brightnessAtOpen = JellyScreen.brightness }
        brightnessLevel = level
        JellyScreen.brightness = CGFloat(level)
        touched()
        // Four seconds from the last move (a drag iOS takes away has no end to start them).
        scheduleHide()
    }
    private func pillButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
    /// Locked: a tap anywhere shows the unlock button for a few seconds.
    private var lockedLayer: some View {
        ZStack {
            Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { flashUnlock() }
            if unlockShown {
                // A tap shows the closed lock where the lock button always is (top right, left of
                // the close button's place), at its size; tapping it unlocks.
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    Button {
                        guard heavy.turnLock() else { return }
                        unlockHideTask?.cancel()
                    withAnimation(.easeInOut(duration: 0.2)) { screenLocked = false; unlockShown = false; showsControls = true }
                        scheduleHide()
                    } label: {
                        Image(systemName: "lock.fill").font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(.black.opacity(0.78), in: Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.5))).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Unlock screen").accessibilityIdentifier("jellyspace-unlock")
                    Color.clear.frame(width: 44, height: 44)
                }
                .shadow(color: .black.opacity(0.45), radius: 6)
                .padding(.horizontal, verticalSizeClass == .compact ? 28 : 16).padding(.top, 10)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
            }
        }
    }

    /// The controls fade on their own after a few seconds of playing.
    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, state == .playing, panel == nil, scrub == nil, !menuOpen, !heavy.fingerDown, showsControls else { return }
            controlsFading = true
            withAnimation(.easeInOut(duration: 0.3)) { showsControls = false } completion: { if !heavy.fingerDown { controlsFading = false } }
        }
    }
    /// A control was used as the controls faded: they come back.
    private func stayUp() {
        guard controlsFading else { return }
        controlsFading = false
        withAnimation(.easeInOut(duration: 0.15)) { showsControls = true }
    }
    /// A finger went down on the player or left it. Nothing goes from under one: a button that did
    /// lost its tap, and the next touch landed on the picture or the bar.
    private func fingers(_ down: Bool, at moment: TimeInterval) {
        heavy.fingerDown = down
        if !down, controlsFading {
            // Pressed as the controls faded: its button takes the press first, then they're gone.
            Task { try? await Task.sleep(for: .milliseconds(120)); if !heavy.fingerDown { controlsFading = false } }
        }
        if down {
            heavy.touchedAt = moment
            hideTask?.cancel()
            if screenLocked { unlockHideTask?.cancel() }
        } else if screenLocked {
            if unlockShown { flashUnlock() }
        } else if showsControls { scheduleHide() }
    }

    // MARK: Starting, switching and finishing

    private func start() async {
        guard !Task.isCancelled else { return }
        let run = UUID(), playback = current, onMPV = usesMPV, revision = startRun
        heavy.loadID = run
        heavy.recovering = false
        downloadingSubtitle = nil; searchingSubtitles = false; subtitleNotice = nil
        foundSubtitles = []
        func active() -> Bool {
            !Task.isCancelled && heavy.loadID == run && current.id == playback.id
                && usesMPV == onMPV && startRun == revision
        }
        // An interrupted load must not deliver events to a new playback.
        if !usesMPV, heavy.loading != 0 {
            engine?.stop()
            engine = nil
        }
        if !usesMPV, engine == nil { engine = try? AetherEngine() }
        if !usesMPV, engine == nil { failure = "The player couldn’t start."; return }
        // A paused song's engine would answer the lock screen's buttons together with mpv.
        if usesMPV { JellyMusic.shared.stepAside() } else { JellyMusic.shared.pause(); heavy.system.end() }
        if !usesMPV { pip.mpv = nil; pip.engine = engine }
        // The same video moving to the other engine keeps what was found for it (the skip stretches,
        // chapters, thumbnails, the next episode and the file's details): only the engine changes.
        let handingOver = switchAt != nil && loadedInfo?.id == current.id
        let keepPaused = handingOver && heavy.keepPaused
        openedID = nil
        cues = []; assSheet = nil; mpvLine = ""; advancedTrack = nil
        heavy.secondSubtitle = nil; heavy.secondCues = []; heavy.secondPicked = false
        failure = nil; resumedAt = nil; countdown = nil; pickedSubtitle = false; pickedAudio = false
        quality = nil; barClock.buffered = 0; heavy.seekTarget = nil
        if !handingOver {
            // Only a video's own start: a switch of engine in its last tenth logged it as watched again.
            resetCompletion()
            // The episode before, a download watched to its end: the player is done with it.
            if heavy.finishedDownload.map({ $0.id != current.id }) == true { tidyDownload() }
            heavy.detailsFor = nil
            duration = 0
            showFill = Self.savedFill(current.item)
            skipped = []; time = 0; barClock.time = 0
            segments = []; chapters = []; trickplay = nil; thumbnail = nil; sheet = nil; following = nil
        }
        let client = current.client, id = current.id
        // The user Jellyfin keeps your places for (the administrator, else the first), found once.
        let onPhone = current.url.isFileURL
        let user = onPhone ? await JellyDownloads.within(2) { await JellyfinUser.id(client) } : await JellyfinUser.id(client)
        guard active() else { return }
        userID = user
        // Asked together (they went one after another): the file's details and where you stopped,
        // unless Up Next fetched them ahead. The season's episodes come after (only Next Episode and the
        // episode list need them).
        let ready = prefetch?.id == id ? prefetch : nil
        prefetch = nil
        let keptInfo = handingOver ? loadedInfo : nil
        // A download has its details with it, and doesn't wait long for a server that may be out of reach.
        let saved = onPhone ? JellyDownloads.shared.entry(id, at: client.place)?.info : nil
        let askInfo = keptInfo == nil && ready == nil && saved == nil, askPlace = switchAt == nil && resumeOn
        async let infoAsked = Self.fileInfo(client, id: id, user: user, wanted: askInfo)
        async let placeAsked = JellyPlaybackWrites.savedSeconds(client, id: id, user: user, wanted: askPlace, within: onPhone ? 2.5 : nil)
        var startAt: Double?
        var handedOver = false
        if let switchAt {
            self.switchAt = nil
            startAt = switchAt; handedOver = true
        } else if resumeOn {
            startAt = await placeAsked
        }
        guard active() else { return }
        heavy.openingPosition = startAt
        // Chapters, scrubbing thumbnails and separate subtitle files first (the files load with the
        // video); the intro and credits stretches while it loads.
        let extras: JellyfinClient.PlayerInfo?
        if let keptInfo { extras = keptInfo.info } else {
            if let saved { extras = saved } else if let ready { extras = ready.info } else { extras = await infoAsked }
            guard active() else { return }
            loadedInfo = (id, extras)
        }
        if let seasonID = current.item.SeasonId, season.first?.SeasonId != seasonID {
            season = []
            let seriesID = current.item.SeriesId
            Task {
                guard let children = try? await client.children(of: seasonID, user: user),
                      active(), current.item.SeasonId == seasonID, current.item.SeriesId == seriesID else { return }
                season = children.filter { $0.kind == "Episode" && $0.SeasonId == seasonID && $0.SeriesId == seriesID }
            }
        }
        // (Read already for a video only changing engine, unless it changed before they had all come.)
        let stretches: Task<[JellyfinClient.Segment]?, Never>? = handingOver && heavy.detailsFor == id ? nil
            : Task { try? await client.segments(id) }
        defer { stretches?.cancel() }
        // The subtitle delay you last set in this show (Settings → Subtitles → Timing).
        if Self.remembersDelay, let show = current.item.SeriesId {
            subtitleDelay = UserDefaults.standard.double(forKey: Self.delayKey(show))
        }
        var options = LoadOptions()
        options.autoplay = !keepPaused
        // ASS/SSA lines arrive with their styling, drawn by JellyASSLayer.
        options.preserveASSMarkup = true
        // Made smaller by the server for a slow connection (AetherEngine only), when the file is bigger than that.
        let sent = onPhone || usesMPV ? .original : (heavy.quality ?? JellyQuality.chosen(metered: JellyRoute.shared.metered))
        let smaller = Self.transcode(extras, quality: sent, playback: current, audio: heavy.transcodeAudio ?? wantedAudioStream(extras), client: client)
        endTranscode()
        heavy.transcode = smaller
        options.externalSubtitles = onPhone ? JellyDownloads.shared.subtitles(id, at: client.place)
            : Self.subtitleStreams(extras, source: current.source, item: id, client: client, all: smaller != nil).map { $0.track }
        knownSubtitles = Set(Self.subtitleStreams(extras, source: current.source, item: id, client: client).map { $0.index })
        expectedSubtitleFiles = options.externalSubtitles.count
        subtitleFallbackShown = false
        // The fonts the styled subtitles are drawn in, from inside the video (mpv reads them itself).
        if !usesMPV {
            let fonts = Self.fontFiles(extras, source: current.source, item: id, client: client)
            if !fonts.isEmpty { Task { await JellyASSFonts.shared.load(fonts) } }
        }
        pendingSkip = nil
        quality = Self.qualityName(extras, source: current.source)
        // Upscaling as Infuse does it: Apple's super resolution and MetalFX for every kind of video (no
        // separate network for anime: on a 1080p episode it cost about a third of each frame and a few
        // hundred megabytes), and on Auto not for 50/60 fps.
        frameRate = Self.frameRate(extras, source: current.source)
        if usesMPV {
            // mpv: the file through its own reader, with the picture, subtitle look, speed and audio
            // delay set as it opens. The sound plays as a film's should (on with the ringer off, on in
            // the background), which AetherEngine otherwise sets up.
            // Off the main thread (it can take seconds there); the file opens once it's set.
            await JellyAudioSession.activate()
            // Closed (or moved on) while it was being set: nothing opens.
            guard active() else { return }
            var settings = JellyMPV.fillSettings(fill)
                + subtitleLook.mpvSettings
            settings += [("speed", String(speed)), ("audio-delay", String(audioDelay)), ("sub-delay", String(subtitleDelay)), ("sid", "no"), ("pause", keepPaused ? "yes" : "no")]
            // The next episodes played on mpv open on it too (one AetherEngine couldn't open: once it plays).
            if !heavy.movedItself { JellyMPVChoice.set(current.id, true) }
            let resume = Self.startPosition(startAt, transferred: handedOver)
            mpv.open(current.url, start: resume, subtitles: options.externalSubtitles, settings: settings)
            openedID = current.id
            let mpvPlayer = mpv
            heavy.system.begin(nowPlayingInfo(nil), skip: Double(skipSeconds),
                               actions: .init(play: { mpvPlayer.play() }, pause: { mpvPlayer.pause() },
                                              seek: { mpvPlayer.seek(to: $0) }, position: { mpvPlayer.time }))
            // Now the frame rate is known: blend only where the refresh isn't a multiple of it.
            mpv.setSmooth(activeSmooth, fps: frameRate)
            mpv.setSuperResolution(activeSuperResolution)
            if let resume, !handedOver {
                resumedAt = resume
                Task { try? await Task.sleep(for: .seconds(6)); if active() { withAnimation { resumedAt = nil } } }
            }
            report("start")
            watchMPVStart(run: startRun, from: resume)
        } else {
            // Closed, or moved on, while its details came: nothing opens (as on mpv above).
            guard let engine, !Task.isCancelled else { return }
            // An anime's MKV carries its subtitle fonts as attachments, tens of megabytes read before the
            // first frame. The fonts come from Jellyfin instead (JellyASSFonts, fetched alongside and
            // kept), so the file opens without them: a quicker start and less memory (as Swiftly does).
            options.skipsContainerAttachments = true
            // The scrub bar's pictures: Jellyfin's trickplay where the server has made it; else
            // AetherEngine's own, a sparse set of stills across the file read while the link is idle
            // (with Seek previews off, or the server's in use, that reader isn't started).
            options.generatesBackgroundScrubPreviews = seekPreviews && smaller == nil && (onPhone || extras?.Trickplay?.isEmpty ?? true)
            // As Sodalite (AetherEngine's own Jellyfin app) opens a file on the server: the first read
            // capped at 16 MB and 10 seconds (the engine reads up to 50 MB and 60 s, slow where a file
            // ends in sparse picture subtitles or cover art); not for a link to elsewhere (.strm).
            if current.item.Path?.hasPrefix("http") != true {
                options.probesize = 16 * 1024 * 1024
                options.maxAnalyzeDuration = 10 * 1_000_000
            }
            // Closing the player keeps what this video fetched, so Resume plays it from the phone
            // (Sodalite; AetherEngine deletes it on any other load, or after an hour).
            options.retainsSessionCacheAfterStop = true
            // Subtitles in Picture in Picture, AirPlay and on a screen by cable, where the player's own
            // can't draw: the engine serves them as a track iOS draws, chosen while the video is away
            // (JellyPiP). As Sodalite: eager readers, the default track in your subtitle language.
            options.prepareNativeSubtitles = true
            options.eagerNativeSubtitleReaders = true
            if let language = UserDefaults.standard.string(forKey: JellySubtitlePrefs.languageKey), !language.isEmpty {
                options.nativeSubtitlePreferredLanguages = JellySubtitlePick.forms(language)
            }
            // Audio in your language from the first frame, chosen as mpv's is (carried over from the
            // other player, else what you picked in this show or anywhere, then Preferences). Picked
            // after the load instead, AetherEngine reloads the video to switch (a re-buffer at the start).
            let audioWanted = audioLanguagesWanted()
            if !audioWanted.isEmpty {
                // Each in all its forms ("ger", "deu", "de"): files tag languages either way.
                options.preferredAudioLanguages = audioWanted.flatMap(JellySubtitlePick.forms)
                pickedAudio = true
                carriedTracks?.audio = nil
            }
            options.upscalesLowResolutionVideo = upscaleWanted
            options.upscaleScaler = .automatic
            // 1080p too on Always (JellyUpscale.upscalesFullHD).
            options.upscalesFullHDVideo = upscaleWanted && upscaleMode.upscalesFullHD
            // Picture subtitles read as text on the phone, to be drawn in your look (Settings → Subtitles).
            options.recognizesBitmapSubtitleText = subtitleLook.pictures == "mine"
            options.preferredDecodePath = decodePath
            options.audioShaping = Self.shaping(dialogue: dialogueBoost, night: nightMode, boost: volumeBoost)
            upscale = nil
            engine.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
            // The picture is the bare video layer (no AVKit view), so the engine turns the sound on itself
            // before it plays, and again after a call or another app's sound ends.
            engine.nativeAudioSessionActivationEnabled = true
            // Picture subtitles (PGS) are kept decoded either side of the playhead as far as a subtitle
            // delay can reach; the delay control stops at 15 s, so that's all that's kept (the default 60 s
            // of full-colour pictures each way, on a busy track, is enough to run the phone out of memory).
            engine.maximumSubtitleOffsetSeconds = 15
            // The lock screen and Control Center: the title, its poster, play/pause and skipping.
            engine.ownsSoftwareNowPlaying = true
            engine.ownsVideoNowPlayingSession = true
            engine.ownsVideoNowPlayingCommands = true
            engine.remoteSkipInterval = Double(skipSeconds)
            engine.setNowPlayingInfo(nowPlayingInfo(nil))
            let load = heavy.beganLoad()
            defer { heavy.endedLoad(load) }
            do {
                // (AVPlayer reads the server's pieces itself.)
                if smaller != nil { options.nativeRemoteHLS = true }
                let address = smaller?.url ?? playback.url
                if let startAt = Self.startPosition(startAt, transferred: handedOver) {
                    try await engine.load(url: address, startPosition: startAt, options: options)
                    guard active() else { return }
                    if !handedOver { resumedAt = startAt }
                    Task { try? await Task.sleep(for: .seconds(6)); if active() { withAnimation { resumedAt = nil } } }
                } else {
                    try await engine.load(url: address, options: options)
                    guard active() else { return }
                }
                heavy.endedLoad(load)
                guard !Task.isCancelled else { return }
                openedID = current.id
                if keepPaused { engine.pause() } else { engine.play() }
                report("start")
                if speed != 1 { engine.setRate(speed) }
                if audioDelay != 0 { engine.setAudioDelay(audioDelay) }
                if subtitleDelay != 0 { engine.setSoftwareSubtitleDelay(subtitleDelay) }
            } catch {
                guard active() else { return }
                let reason = FriendlyError.message(error)
                await couldNotOpen(reason, onMPV: false)
                return
            }
        }
        if let stretches {
            // Each only for the video it was asked for: Next pressed meanwhile brings its own.
            let read = Self.merged((await stretches.value) ?? [])
            guard active() else { return }
            segments = read
            chapters = (extras?.Chapters ?? []).sorted { $0.StartPositionTicks < $1.StartPositionTicks }
            if !onPhone, let entry = extras?.Trickplay?.first {
                let sorted = entry.value.values.sorted { $0.Width < $1.Width }
                if let pick = sorted.first(where: { $0.Width >= 240 }) ?? sorted.last { trickplay = (pick, entry.key) }
            }
            if segments.isEmpty, introDB {
                let found = Self.merged(await introDBSegments(client: client, user: user))
                guard active() else { return }
                segments = found
            }
            if current.item.kind == "Episode", let series = current.item.SeriesId {
                let next = try? await client.episode(after: id, series: series, user: user)
                guard active() else { return }
                following = next
            }
            heavy.detailsFor = id
        }
        if let url = JellySpace.poster(current.item, base: client.base), let art = await JellyfinPosterCache.shared.image(url), active() {
            if usesMPV { heavy.system.show(nowPlayingInfo(art)) } else { engine?.setNowPlayingInfo(nowPlayingInfo(art)) }
        }
    }

    /// What the server says of the file itself, for a video that didn't open: it's there, it's missing (a
    /// drive unplugged), it isn't given out, or the server can't be reached. Only the answer's head is read.
    enum Served { case here, missing, refused, unreachable }
    static func served(_ url: URL) async -> Served {
        if url.isFileURL { return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? .here : .missing }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        guard let (body, answer) = try? await URLSession.shared.bytes(for: request) else { return .unreachable }
        body.task.cancel()
        return served((answer as? HTTPURLResponse)?.statusCode ?? 0)
    }
    static func served(_ status: Int) -> Served {
        switch status {
        case 200..<300: .here
        case 404: .missing
        case 408, 502, 503, 504: .unreachable
        default: .refused
        }
    }
    /// The engine couldn't open this video. Where the server has the file and gives it out, it's the engine
    /// that can't play it, and the other one tries (mpv and AetherEngine each play files the other doesn't).
    private func couldNotOpen(_ reason: String, onMPV: Bool) async {
        guard !Task.isCancelled else { return }
        let id = current.id, run = startRun, load = heavy.loadID
        let served = await Self.served(current.url)
        guard !Task.isCancelled, heavy.loadID == load, current.id == id, startRun == run, usesMPV == onMPV, !onMPV || mpv.failure != nil else { return }
        switch served {
        case .missing: failure = Self.missingFile
        case .unreachable: connectionLost()
        case .refused: failure = reason
        case .here: if !moveOver(toMPV: !onMPV, because: reason) { failure = reason }
        }
    }
    /// mpv says it failed. A connection it lost isn't a file it can't open.
    private func mpvFailed(_ reason: String) {
        guard usesMPV else { return }
        if reason == Self.lostConnection { connectionLost(); return }
        guard mpv.cannotOpen else { stopped(reason); return }
        Task { await couldNotOpen(reason, onMPV: true) }
    }
    /// The other engine takes this video by itself, once for each. Kept for it only once it has played
    /// there for a while (see the place saved as it plays).
    private func moveOver(toMPV: Bool, because reason: String) -> Bool {
        guard heavy.movedFor != current.id else { return false }
        heavy.movedFor = current.id
        heavy.movedItself = true
        handOver()
        if toMPV {
            JellyMPV.log.notice("AetherEngine couldn't open a video, so mpv takes it: \(reason, privacy: .private)")
            engine?.stop()
        } else {
            mpv.stop()
            decodePath = JellyDecoder.preferred.path
        }
        usesMPV = toMPV
        show(toMPV ? "AetherEngine couldn't open this video, so it's on mpv now" : "mpv couldn't play this video, so it's on AetherEngine now: " + reason, for: 8)
        return true
    }
    /// Overlapping stretches of one kind (two plugins timing the same intro) as one.
    static func merged(_ segments: [JellyfinClient.Segment]) -> [JellyfinClient.Segment] {
        var out: [JellyfinClient.Segment] = []
        for segment in segments.sorted(by: { $0.StartTicks < $1.StartTicks }) {
            if let last = out.last, last.kind == segment.kind, segment.StartTicks <= last.EndTicks {
                out[out.count - 1] = JellyfinClient.Segment(kind: last.kind, start: Double(last.StartTicks) / 10_000_000,
                                                            end: Double(max(last.EndTicks, segment.EndTicks)) / 10_000_000)
            } else {
                out.append(segment)
            }
        }
        return out
    }

    /// "4K HEVC", "1080p H.264": the file's picture size and codec.
    static func qualityName(_ info: JellyfinClient.PlayerInfo?, source: String?) -> String? {
        let sources = info?.MediaSources ?? []
        guard let video = (sources.first { $0.Id == source } ?? sources.first)?.MediaStreams?.first(where: { $0.kind == "Video" }) else { return nil }
        let width = video.Width ?? 0, height = video.Height ?? 0
        let size: String? = width >= 3800 || height >= 2100 ? "4K" : width >= 1900 || height >= 1000 ? "1080p"
            : width >= 1260 || height >= 700 ? "720p" : height > 0 ? "\(height)p" : nil
        let codec = video.Codec.map { $0.lowercased() == "h264" ? "H.264" : $0.uppercased() }
        let name = [size, codec].compactMap { $0 }.joined(separator: " ")
        return name.isEmpty ? nil : name
    }

    /// The video's separate subtitle files (.srt, .ass, .vtt and the like next to it), as tracks the
    /// player loads with the video. Picture subtitles in a separate file (.sup) are left out.
    static func subtitleFiles(_ info: JellyfinClient.PlayerInfo?, source chosen: String?, item: String, client: JellyfinClient) -> [ExternalSubtitleTrack] {
        subtitleStreams(info, source: chosen, item: item, client: client).map { $0.track }
    }
    /// The video as the server makes it smaller: its address, the server's name for the work, and the sound in it.
    struct Transcode {
        let url: URL
        let session: String
        let quality: JellyQuality
        let audio: Int?
    }
    private static func transcode(_ info: JellyfinClient.PlayerInfo?, quality: JellyQuality, playback: JellyPlayback, audio: Int?, client: JellyfinClient) -> Transcode? {
        let sources = info?.MediaSources ?? []
        guard quality != .original, let source = sources.first(where: { $0.Id == playback.source }) ?? sources.first else { return nil }
        let video = source.MediaStreams?.first { $0.kind == "Video" }
        guard quality.helps(height: video?.Height, bitrate: source.Bitrate) else { return nil }
        let session = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return client.transcodeURL(playback.id, source: source.Id, quality: quality, audio: audio, session: session)
            .map { Transcode(url: $0, session: session, quality: quality, audio: audio) }
    }
    /// The sound to have the server send: your language's, else the file's default.
    private func wantedAudioStream(_ info: JellyfinClient.PlayerInfo?) -> Int? {
        let tracks = Self.soundTracks(info, source: current.source)
        for language in audioLanguagesWanted() { if let track = Self.audio(in: language, of: tracks) { return track.id } }
        return tracks.first(where: \.isDefault)?.id ?? tracks.first?.id
    }
    /// The file's sound tracks by their number in it (a smaller copy holds only the one asked for).
    static func soundTracks(_ info: JellyfinClient.PlayerInfo?, source: String?) -> [TrackInfo] {
        let sources = info?.MediaSources ?? []
        return ((sources.first { $0.Id == source } ?? sources.first)?.MediaStreams ?? []).filter { $0.kind == "Audio" }.map {
            let name = $0.DisplayTitle ?? ""
            return TrackInfo(id: $0.Index, name: name, codec: $0.Codec ?? "", language: $0.Language, channels: 0, isDefault: $0.IsDefault == true,
                             isForced: false, isHearingImpaired: false, isCommentary: JellyMPV.isCommentary(name), isVisualImpaired: JellyMPV.isDescription(name), isExternal: false)
        }
    }
    private func endTranscode() {
        guard let old = heavy.transcode else { return }
        heavy.transcode = nil
        let client = current.client
        Task { await client.stopTranscode(session: old.session) }
    }
    /// Quality changed for this video (and the next ones in this player): it opens again where it was.
    private func setQuality(_ quality: JellyQuality) {
        menuUsed()
        guard quality != heavy.transcode?.quality ?? .original else { return }
        // The file is no bigger than that: it plays on (it was opened again, the same as before).
        if heavy.transcode == nil, let info = loadedInfo, info.id == current.id, info.info != nil,
           Self.transcode(info.info, quality: quality, playback: current, audio: nil, client: current.client) == nil {
            heavy.quality = quality
            show("This video is already smaller than " + quality.title)
            return
        }
        heavy.quality = quality
        show("Quality: " + quality.title)
        reopen(at: nil)
    }
    /// The fonts inside the video (an anime's MKV carries the ones its subtitles are styled in).
    static func fontFiles(_ info: JellyfinClient.PlayerInfo?, source chosen: String?, item: String, client: JellyfinClient) -> [JellyASSFonts.File] {
        let sources = info?.MediaSources ?? []
        guard let source = sources.first(where: { $0.Id == chosen }) ?? sources.first, let sourceID = source.Id else { return [] }
        return (source.MediaAttachments ?? []).compactMap { attachment -> JellyASSFonts.File? in
            let name = attachment.FileName ?? "font-\(sourceID)-\(attachment.Index)"
            let kind = "\(attachment.MimeType ?? "") \(attachment.Codec ?? "")".lowercased()
            let fileType = URL(fileURLWithPath: name).pathExtension.lowercased()
            guard ["ttf", "otf", "ttc", "otc"].contains(fileType) || kind.contains("font") || kind.contains("truetype") || kind.contains("opentype") else { return nil }
            return client.attachmentURL(item, source: sourceID, index: attachment.Index).map { JellyASSFonts.File(name: name, url: $0) }
        }
    }
    /// `all`: the ones inside the video too (made smaller, it's sent without them).
    static func subtitleStreams(_ info: JellyfinClient.PlayerInfo?, source chosen: String?, item: String,
                                client: JellyfinClient, all: Bool = false) -> [(index: Int, track: ExternalSubtitleTrack)] {
        let sources = info?.MediaSources ?? []
        guard let source = sources.first(where: { $0.Id == chosen }) ?? sources.first, let sourceID = source.Id else { return [] }
        return (source.MediaStreams ?? []).compactMap { stream -> (index: Int, track: ExternalSubtitleTrack)? in
            guard stream.kind == "Subtitle", all || stream.IsExternal == true else { return nil }
            let codec = (stream.Codec ?? "").lowercased()
            let format: String
            switch codec {
            case "ass", "ssa": format = "ass"
            case "webvtt", "vtt": format = "vtt"
            case "pgssub", "pgs", "sup", "dvdsub", "dvd_subtitle", "vobsub", "dvbsub": return nil
            default: format = "srt"
            }
            guard let url = client.subtitleURL(item, source: sourceID, index: stream.Index, format: format) else { return nil }
            return (stream.Index, ExternalSubtitleTrack(url: url, name: stream.DisplayTitle, language: stream.Language,
                                                        isForced: stream.IsForced == true, isDefault: stream.IsDefault == true, formatHint: format))
        }
    }

    private func nowPlayingInfo(_ artwork: UIImage?) -> [String: Any] {
        let item = current.item
        var info: [String: Any] = [MPMediaItemPropertyTitle: item.Name ?? current.title]
        if item.kind == "Episode" {
            if let show = item.SeriesName { info[MPMediaItemPropertyArtist] = show }
            let place = [item.ParentIndexNumber.map { "Season \($0)" }, item.IndexNumber.map { "Episode \($0)" }].compactMap { $0 }.joined(separator: " · ")
            if !place.isEmpty { info[MPMediaItemPropertyAlbumTitle] = place }
        }
        if let artwork {
            let picture = artwork
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: picture.size) { @Sendable _ in picture }
        }
        return info
    }

    // MARK: Intro and credits, chapters, thumbnails

    /// The intro, recap, preview or credits stretch playing now (not in its last second).
    private var activeSegment: JellyfinClient.Segment? {
        let ticks = Int64(time * 10_000_000)
        return segments.first {
            ["Intro", "Recap", "Outro", "Preview", "Commercial"].contains($0.kind) && skipMode($0.kind) != .off
                && $0.StartTicks <= ticks && ticks < $0.EndTicks - 10_000_000
        }
    }
    /// Off, a button, or skipped on its own (Settings → JellySpace); previews and ads get the button.
    private func skipMode(_ kind: String) -> JellySkipMode {
        let raw: String = switch kind {
        case "Intro": skipIntro
        case "Recap": skipRecap
        case "Outro": skipCredits
        default: JellySkipMode.button.rawValue
        }
        return JellySkipMode(rawValue: raw) ?? .button
    }
    /// Automatic: past the stretch as it starts (the credits go to the next episode when that's on).
    private func autoSkip() {
        // Not while the sleep timer fades out: skipping the credits went on to the next episode first.
        guard scrub == nil, state == .playing, !fadingOut, let segment = activeSegment, skipMode(segment.kind) == .auto,
              !skipped.contains(segment.StartTicks) else {
            if pendingSkip != nil, activeSegment?.StartTicks != pendingSkip?.start { pendingSkip = nil }
            return
        }
        // With a delay (Settings → JellySpace), a countdown button first, which can skip now or cancel.
        if skipDelay > 0 {
            if pendingSkip?.start != segment.StartTicks {
                withAnimation { pendingSkip = (segment.StartTicks, Date.now.addingTimeInterval(Double(skipDelay))) }
                return
            }
            guard let pendingSkip, Date.now >= pendingSkip.at else { return }
        }
        skipNow(segment, automatic: true)
    }
    /// Past the stretch (the credits go to the next episode when that's on).
    private func skipNow(_ segment: JellyfinClient.Segment, automatic: Bool) {
        skipped.insert(segment.StartTicks)
        withAnimation { pendingSkip = nil }
        if segment.kind == "Outro", automatic ? autoplay : true, let next = nextEpisode {
            // A long outro can begin before the usual 90% threshold.
            reachedEnd(exactTime, skippingCredits: true)
            if automatic { autoAdvance(next) } else { play(next) }
            return
        }
        Task { await seek(Double(segment.EndTicks) / 10_000_000) }
        if automatic { show(segment.kind == "Intro" ? "Skipped intro" : segment.kind == "Recap" ? "Skipped recap" : "Skipped credits") }
    }
    /// "Skipping intro in 2": a tap skips now; Cancel lets it play.
    private func autoSkipButton(_ segment: JellyfinClient.Segment, at moment: Date) -> some View {
        let left = max(1, Int(ceil(moment.timeIntervalSinceNow)))
        let what = segment.kind == "Intro" ? "intro" : segment.kind == "Recap" ? "recap" : "credits"
        return HStack(spacing: 10) {
            Button { skipped.insert(segment.StartTicks); withAnimation { pendingSkip = nil } } label: {
                Text("Cancel").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 44).background(.black.opacity(0.55), in: Capsule()).contentShape(Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-skip-cancel")
            Button { skipNow(segment, automatic: true) } label: {
                Label("Skipping \(what) in \(left)", systemImage: "forward.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 18).frame(height: 44).background(.white, in: Capsule()).contentShape(Capsule())
            }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-skip-auto")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 28).padding(.bottom, skipHeight)
    }
    /// IntroDB's times (by the show's IMDb id and the episode, or the film's) when Jellyfin has none.
    private func introDBSegments(client: JellyfinClient, user: String?) async -> [JellyfinClient.Segment] {
        let item = current.item
        if item.kind == "Episode", let series = item.SeriesId, let season = item.ParentIndexNumber, let number = item.IndexNumber {
            guard let imdb = (try? await client.item(series))?.ProviderIds?["Imdb"] else { return [] }
            return await IntroDB.segments(imdb: imdb, season: season, episode: number)
        }
        if item.kind == "Movie", let imdb = item.ProviderIds?["Imdb"] { return await IntroDB.segments(imdb: imdb, season: nil, episode: nil) }
        return []
    }
    /// With the controls up, just over the progress bar: sideways it covered the button that goes forward.
    private var skipHeight: CGFloat { showsControls ? (verticalSizeClass == .compact ? 84 : 160) : 36 }
    /// Skip Intro (Recap, Preview); in the credits, Next Episode when there is one, else Skip Credits.
    private func skipButton(_ segment: JellyfinClient.Segment) -> some View {
        let next = segment.kind == "Outro" ? nextEpisode : nil
        return Button { skipNow(segment, automatic: false) } label: {
            Label(next != nil ? "Next Episode" : Self.skipName(segment.kind), systemImage: next != nil ? "forward.end.fill" : "forward.fill")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                .padding(.horizontal, 18).frame(height: 44).background(.white, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityIdentifier("jellyspace-skip")
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.trailing, 28).padding(.bottom, skipHeight)
    }
    private static func skipName(_ kind: String) -> String {
        switch kind { case "Intro": "Skip Intro"; case "Recap": "Skip Recap"; case "Outro": "Skip Credits"; case "Preview": "Skip Preview"; default: "Skip" }
    }
    private var currentChapter: Int { chapters.lastIndex { Double($0.StartPositionTicks) / 10_000_000 <= time } ?? 0 }

    /// Which scrubbing thumbnail the bar is on while you drag it.
    /// Jellyfin's thumbnails count from 0; AetherEngine's (no trickplay on the server) are negative,
    /// one per `enginePreviewStep` seconds of the bar, so the two never share a number.
    private var thumbnailIndex: Int? {
        guard seekPreviews, let scrub else { return nil }
        if let trickplay {
            return min(Int(scrub * 1000) / max(1, trickplay.info.Interval), max(0, trickplay.info.ThumbnailCount - 1))
        }
        // AetherEngine's pictures, else a frame read from the file itself (mpv's videos too).
        return -1 - Int(max(0, scrub) / Self.enginePreviewStep)
    }
    /// How far apart AetherEngine's pictures are asked for along the bar.
    private static let enginePreviewStep: Double = 2
    private var thumbnailHeight: CGFloat {
        guard let info = trickplay?.info, info.Width > 0 else {
            // AetherEngine's picture keeps its own shape (16:9 until one comes).
            if let thumbnail, thumbnail.size.width > 0 { return 160 * thumbnail.size.height / thumbnail.size.width }
            return 90
        }
        return 160 * CGFloat(info.Height) / CGFloat(info.Width)
    }
    /// AetherEngine's picture at a point of the bar: from what's downloaded around where you are, else
    /// its stills across the file (one about a minute apart, read in the background).
    ///
    /// One picture is read at a time and each read finishes: the next point asked for waits and is
    /// read straight after (only the newest). Before, every new point cancelled the read in hand, and
    /// a drag asks for a new point on almost every move, so a picture showed only when the finger
    /// stood still. A miss keeps the last picture while it's within a minute and a half of the point.
    private func requestEnginePreview(_ seconds: Double) {
        heavy.previewWanted = seconds
        guard heavy.previewReading == nil else { return }
        heavy.previewReading = Task { @MainActor in
            defer { heavy.previewReading = nil }
            while let target = heavy.previewWanted {
                heavy.previewWanted = nil
                guard seekPreviews, scrub != nil else { return }
                // What AetherEngine has (from what's downloaded, or its stills a minute apart) when it's
                // close to the point; else the frame there read straight from the file on the server,
                // so a point nothing has reached yet shows at once.
                var image: CGImage?, at: Double?
                var engineFrame: ScrubFrame?
                if !usesMPV, let engine {
                    engineFrame = await engine.scrubPreviewFrame(atSeconds: target, refined: false, maxWidth: 320, isCancelled: { false })
                }
                if let frame = engineFrame, abs(frame.actualSeconds - target) <= 20 {
                    image = frame.image; at = frame.actualSeconds
                } else if let still = await previewExtractor().thumbnail(at: target, maxWidth: 320) {
                    image = still; at = target
                } else if let frame = engineFrame, abs(frame.actualSeconds - target) <= 90 {
                    image = frame.image; at = frame.actualSeconds
                }
                // Let go of the bar meanwhile: nothing to show.
                guard scrub != nil else { return }
                if let image, let at {
                    thumbnail = UIImage(cgImage: image)
                    heavy.previewShownAt = at
                } else if heavy.previewWanted == nil, let shown = heavy.previewShownAt, abs(shown - target) > 90 {
                    thumbnail = nil
                    heavy.previewShownAt = nil
                }
            }
        }
    }
    /// The reader that takes single frames straight from this video's file on the server (its own
    /// connection, opened on first use and closed after a short idle); a new one for each video.
    private func previewExtractor() -> FrameExtractor {
        if let kept = heavy.previewExtractor, heavy.previewExtractorURL == current.url { return kept }
        if let old = heavy.previewExtractor { Task { await old.shutdown() } }
        let extractor = FrameExtractor(url: current.url)
        heavy.previewExtractor = extractor
        heavy.previewExtractorURL = current.url
        return extractor
    }
    /// The thumbnail cut from its sheet (each sheet holds TileWidth x TileHeight of them).
    private func loadThumbnail(_ index: Int?) async {
        guard let index else {
            thumbnail = nil
            heavy.previewWanted = nil; heavy.previewShownAt = nil
            return
        }
        if index < 0 { requestEnginePreview(Double(-1 - index) * Self.enginePreviewStep); return }
        guard let trickplay else { thumbnail = nil; return }
        let info = trickplay.info, perSheet = max(1, info.TileWidth * info.TileHeight)
        let number = index / perSheet
        if sheet?.index != number {
            guard let url = current.client.trickplayURL(current.id, width: info.Width, sheet: number, source: trickplay.source),
                  let fetched = try? await URLSession.shared.data(from: url), (fetched.1 as? HTTPURLResponse)?.statusCode == 200,
                  let loaded = UIImage(data: fetched.0), !Task.isCancelled else { return }
            sheet = (number, loaded)
        }
        guard let picture = sheet?.image.cgImage else { return }
        let spot = index % perSheet
        let rect = CGRect(x: (spot % max(1, info.TileWidth)) * info.Width, y: (spot / max(1, info.TileWidth)) * info.Height, width: info.Width, height: info.Height)
        if let cut = picture.cropping(to: rect) { thumbnail = UIImage(cgImage: cut) }
    }

    // MARK: Remembered audio and subtitles

    /// Your remembered audio or subtitle language. Carried across a show's episodes (Preferences):
    /// what you picked in this show, and nothing for a film or a show you haven't picked in (your
    /// defaults then apply). Otherwise your last choice anywhere.
    private func remembered(_ kind: String) -> String? { JellyTracks.remembered(kind, show: current.item.SeriesId) }
    private func remember(_ kind: String, _ value: String) { JellyTracks.remember(kind, value, show: current.item.SeriesId) }
    /// The audio languages to start in, best first, as pickRememberedAudio chooses: the one carried
    /// over from the other player alone; else what you picked (in this show, or anywhere), then
    /// Preferences. Empty: the file's own default.
    private func audioLanguagesWanted() -> [String] {
        if let carried = carriedTracks?.audio, !carried.isEmpty { return [carried] }
        var wanted: [String] = []
        if rememberTracks, let language = remembered("audioLanguage") { wanted.append(language) }
        for language in JellyPreferences.audioLanguages where !wanted.contains(language) { wanted.append(language) }
        return wanted
    }
    private func pickRememberedAudio(_ tracks: [TrackInfo]) {
        guard !pickedAudio, !tracks.isEmpty else { return }
        pickedAudio = true
        // Just switched engine: the language that was playing.
        if let carried = carriedTracks?.audio {
            carriedTracks?.audio = nil
            if let track = Self.audio(in: carried, of: tracks), track.id != activeAudio { engineAudio(track.id) }
            return
        }
        // What you picked (in this show, or anywhere), then your default languages (Preferences),
        // else the file's own default, which is already playing.
        var wanted: [String] = []
        if rememberTracks, let language = remembered("audioLanguage") { wanted.append(language) }
        wanted += JellyPreferences.audioLanguages
        for language in wanted {
            guard let track = Self.audio(in: language, of: tracks) else { continue }
            if track.id != activeAudio { engineAudio(track.id) }
            return
        }
    }
    /// The film's own sound in a language: never its commentary or its audio description.
    static func audio(in language: String, of tracks: [TrackInfo]) -> TrackInfo? {
        tracks.first { JellySubtitlePick.same($0.language, language) && !$0.isCommentary && !$0.isVisualImpaired }
    }

    /// The next episode on its own (after the countdown, or past the credits): first "Are you still
    /// watching?" when enough have started like that in a row with no touch between (Settings →
    /// JellySpace).
    private func autoAdvance(_ next: JellyfinClient.Item) {
        if stillWatchingAfter > 0, autoplayStreak >= stillWatchingAfter {
            countdown = nil
            enginePause()
            withAnimation(.easeInOut(duration: 0.25)) { stillWatching = next; showsControls = false }
            return
        }
        let streak = autoplayStreak + 1
        play(next)
        autoplayStreak = streak
    }
    /// Any touch on the player: someone's watching.
    private func touched() { autoplayStreak = 0 }
    /// The rating card in the corner, over what's left of the picture (beside Up Next, or above it upright).
    private func endCard(_ card: JellyEndCard.Subject) -> some View {
        let compact = verticalSizeClass == .compact
        return JellyEndCard(subject: card, touched: { touched(); if countdown != nil { stopCountdown() } },
                            close: { withAnimation(.easeOut(duration: 0.2)) { heavy.endCard = nil } })
            .id(card.route)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.horizontal, compact ? 28 : 16)
            .padding(.bottom, (showsControls ? (compact ? 110 : 150) : 34) + (!compact && countdown != nil ? 150 : 0))
            .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: showsControls)
    }
    /// A film's end (or its credits), or a season's: how was it? Once for each video, and only for a title
    /// the diary can keep.
    private func askForRating() {
        let playing = current
        guard UserDefaults.standard.object(forKey: JellyPrefs.endRatingKey) as? Bool ?? true, heavy.endCardFor != playing.id,
              openedID == playing.id, !sleepAtEnd, !fadingOut else { return }
        heavy.endCardFor = playing.id
        let next = nextEpisode, diary = store
        // A shuffled show has no season's end.
        if playing.item.kind == "Episode", !playing.queue.isEmpty { return }
        Task {
            var ids = heavy.showIDs?.id == playing.item.SeriesId ? heavy.showIDs?.ids : nil
            if playing.item.kind == "Episode", next?.SeasonId != playing.item.SeasonId, ids == nil, let show = playing.item.SeriesId {
                ids = (try? await playing.client.item(show))??.ProviderIds
                heavy.showIDs = (show, ids)
            }
            guard current.id == playing.id, let card = JellyEndCard.subject(playing.item, next: next, series: ids, store: diary) else { return }
            withAnimation(.smooth(duration: 0.3)) { heavy.endCard = card }
        }
    }

    // MARK: Picture enhancements

    @AppStorage(JellyPrefs.aiMotionKey) private var aiMotion = false
    @AppStorage(JellyPrefs.hdrBoostKey) private var hdrBoost = false
    @AppStorage(JellyPrefs.glowKey) private var glowOn = false
    private struct EnhanceWanted: Equatable {
        var enhance: JellyEnhancer.Wanted
        var glow: Bool
        var away: Bool
        var heavy: Bool
        var fit: Bool
    }
    private var enhanceWanted: EnhanceWanted {
        EnhanceWanted(enhance: .init(motion: aiMotion, hdr: hdrBoost, sdr: engine?.sourceVideoFormat == .sdr, size: videoSize, fps: frameRate,
                                     constrained: JellyPower.shared.constrained, video: usesMPV ? "" : (openedID ?? "")),
                      glow: glowOn, away: pip.active || scenePhase == .background, heavy: heavy.enhancer.tooHeavy, fit: fill == .fit)
    }
    /// AI motion, HDR boost and the glow follow the video, their settings, the phone's heat, and Picture in
    /// Picture or AirPlay (where the player's own picture is what's shown).
    private func enhance() {
        let wanted = enhanceWanted
        let item = usesMPV || openedID != current.id || wanted.away || engine?.currentAVPlayer?.isExternalPlaybackActive == true
            || engine?.nativePlayerLayer == nil ? nil : engine?.currentAVPlayerItem
        if usesMPV || openedID == nil { heavy.enhancer.stop() } else { heavy.enhancer.update(wanted.enhance, item: item, playing: state == .playing) }
        heavy.glow.run(on: wanted.glow && wanted.fit && !wanted.enhance.constrained ? item : nil, video: videoSize)
    }
    /// The enhanced picture over the player's own, and the glow in the bars around them.
    private var enhanceLayer: some View {
        ZStack {
            JellyEnhanceSurface(enhancer: heavy.enhancer, fill: fill).opacity(heavy.enhancer.visible && fill != .original ? 1 : 0)
            if glowOn, fill == .fit { JellyGlowSurface(glow: heavy.glow).transition(.opacity) }
        }
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
    private func setEnhance(motion: Bool? = nil, hdr: Bool? = nil) {
        menuUsed()
        if let motion { aiMotion = motion }
        if let hdr { hdrBoost = hdr }
        let name = motion != nil ? "AI motion" : "HDR boost", on = motion ?? hdr ?? false
        guard on else { show(name + " off"); return }
        enhance()
        // On, or why it isn't for this video.
        let note = heavy.enhancer.plan.note
        let running = motion != nil ? heavy.enhancer.plan.motion : heavy.enhancer.plan.hdr
        show(running ? name + " on" : note.map { $0.contains(name) ? $0 : name + " " + $0 } ?? name + " on")
    }

    // MARK: Second subtitles, and your own file

    /// The second language, at the top (mpv draws its own there).
    private func pickSecondSubtitle(_ id: Int) {
        menuUsed()
        heavy.secondPicked = true
        let track = subtitleTracks.first { $0.id == id }
        setSecondSubtitle(track?.id)
        heavy.secondKey = track.map(Self.subtitleKey) ?? "off"
        remember("secondSubtitle", heavy.secondKey ?? "off")
    }
    private func setSecondSubtitle(_ id: Int?) {
        heavy.secondSubtitle = id
        if usesMPV { mpv.selectSecondSubtitle(id) }
        else if let id { engine?.selectSecondarySubtitleTrack(index: id) }
        else { engine?.clearSecondarySubtitle(); heavy.secondCues = [] }
    }
    /// The second language you had on (the last episode's, or this show's), once its track is here.
    private func pickRememberedSecond(_ tracks: [TrackInfo]) {
        guard !heavy.secondPicked, !tracks.isEmpty else { return }
        guard let key = heavy.secondKey ?? (rememberTracks ? remembered("secondSubtitle") : nil), key != "off" else { return }
        guard let track = Self.subtitle(matching: key, name: "", in: tracks.filter { !Self.isPicture($0) }) else { return }
        heavy.secondPicked = true
        heavy.secondKey = key
        setSecondSubtitle(track.id)
    }
    /// Subtitles that are pictures (Blu-ray's and DVD's) can't be a second line of text.
    static func isPicture(_ track: TrackInfo) -> Bool {
        let codec = track.codec.lowercased()
        return ["pgs", "dvd", "dvb", "xsub", "vobsub"].contains { codec.contains($0) }
    }
    /// A subtitle file from Files, on this video now (your server isn't changed).
    private func openOwnSubtitle(_ url: URL) async {
        let id = current.id, onMPV = usesMPV
        do {
            let track = try await JellyOwnSubtitle.copy(url)
            guard current.id == id, usesMPV == onMPV else { return }
            pickedSubtitle = true
            if usesMPV { mpv.addSubtitle(track.url, name: track.name, language: track.language) }
            else if let added = engine?.addExternalSubtitleTrack(track) { engine?.selectSubtitleTrack(index: added.id) }
            show("Subtitles on: " + (track.name ?? url.lastPathComponent))
        } catch {
            show(FriendlyError.message(error))
        }
    }

    /// "Are you still watching?": keep watching (the next episode), or stop (close the player).
    private func stillWatchingCard(_ next: JellyfinClient.Item) -> some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()
            VStack(spacing: 10) {
                Text("Are you still watching?").font(.system(size: 22, weight: .bold))
                Text([JellyQueue.place(next, from: current.item).map { "Up next: " + $0 }, next.Name].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                HStack(spacing: 12) {
                    Button {
                        withAnimation { stillWatching = nil }
                        play(next)
                    } label: {
                        Label("Keep watching", systemImage: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                            .padding(.horizontal, 20).frame(height: 44).background(.white, in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-still-watching")
                    Button { leave() } label: {
                        Text("Stop").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 22).frame(height: 44).glassEffect(.regular.interactive(), in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-still-watching-stop")
                }.padding(.top, 8)
            }
            .foregroundStyle(.white).padding(28)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }
    /// Another episode in the same player: your place in this one is kept first.
    private func play(_ item: JellyfinClient.Item) {
        autoplayStreak = 0
        report("stop")
        savePlace()
        countdown = nil; panel = nil
        guard var next = JellySpace.playback(item, client: current.client) else { return }
        // The server needn't go on making this one smaller while the next one's details load.
        endTranscode()
        // A shuffled show carries on in its order; an episode picked from elsewhere leaves it.
        if current.queue.contains(where: { $0.Id == item.Id }) { next.queue = current.queue }
        heavy.transcodeAudio = nil
        countdownTask?.cancel()
        openedID = nil
        heavy.openingPosition = nil; switchAt = nil; carriedTracks = nil
        heavy.keepPaused = false; heavy.reopenedAfterLoss = false; heavy.movedFor = nil; mpvRetriedFor = nil
        // The last video stops while the next one's details load.
        enginePause()
        // On the engine that episode was set (or moved) to; else the one playing now, unless this video
        // was only there because its own couldn't play it: then your default again.
        if item.SeasonId != current.item.SeasonId || item.SeriesId != current.item.SeriesId { season = [] }
        following = nil
        heavy.loadID = UUID()
        let onMPV = JellyMPVChoice.own(item.Id) ?? (heavy.movedItself ? JellyDecoder.preferred == .mpv : usesMPV)
        if onMPV != usesMPV {
            if usesMPV { mpv.stop() } else { engine?.stop() }
            // The old engine's tracks go (a number of theirs could pass for one of the new engine's).
            audioTracks = []; subtitleTracks = []; activeAudio = nil; activeSubtitle = nil
            if !onMPV { decodePath = JellyDecoder.preferred.path }
            usesMPV = onMPV
        }
        heavy.movedItself = false
        // Staying on AetherEngine: this episode's last picture stays up while the next one loads, then
        // fades as its first frame shows (not black between them).
        guard !usesMPV, let engine else { current = next; return }
        let still = heavy.outgoingStill
        still.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
        heavy.stillAwaitsNext = false
        let transition = heavy.loadID
        Task {
            let held = await engine.holdOutgoingPicture(on: still)
            guard heavy.loadID == transition, !usesMPV else { return }
            if held {
                heavy.stillAwaitsNext = true; heavy.stillSawReset = false
                stillShown = true
            }
            current = next
        }
    }
    /// The next episode's first frame is up (after its load reset it): the held picture fades out.
    private func nextFrame(_ ready: Bool) {
        guard heavy.stillAwaitsNext else { return }
        guard ready else { heavy.stillSawReset = true; return }
        guard heavy.stillSawReset else { return }
        heavy.stillAwaitsNext = false
        withAnimation(.easeOut(duration: 0.35)) { stillShown = false }
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            // A newer hold went up meanwhile: that one's to keep.
            if !heavy.stillAwaitsNext { engine?.releaseOutgoingPicture() }
        }
    }

    private func startCountdown() {
        prefetchNext()
        countdown = countdownSeconds
        countdownTask?.cancel()
        // With the phone locked the sound has just stopped, and iOS would put the app to sleep before the
        // next episode starts: it's asked for the time (and a few seconds for the opening).
        let hold = JellyBackgroundTime("JellySpace Up Next")
        countdownTask = Task {
            defer { Task { try? await Task.sleep(for: .seconds(8)); hold.end() } }
            while let left = countdown, left > 0 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, countdown != nil else { return }
                countdown = left - 1
            }
            if countdown == 0, let next = nextEpisode { autoAdvance(next) }
        }
    }
    /// Moved back from the end (as Streamyfin does it): Up Next goes, and comes again at the end.
    private func stopCountdown() {
        countdownTask?.cancel()
        withAnimation { countdown = nil }
    }

    // MARK: Sleep timer

    /// The fade starts eight seconds before the time (or before the credits, or the last ten seconds,
    /// at the end of an episode).
    private func checkSleep() {
        guard !fadingOut, state == .playing, sleepAt != nil || sleepAtEnd else { return }
        if let sleepAt, Date.now >= sleepAt.addingTimeInterval(-8) { fadeOut(); return }
        if sleepAtEnd, duration > 0 {
            let credits = segments.first { $0.kind == "Outro" }.map { Double($0.StartTicks) / 10_000_000 }
            if time >= min(credits ?? .infinity, duration - 10) - 8 { fadeOut() }
        }
    }
    /// The sound down to nothing over eight seconds, then paused (and the sound put back).
    private func fadeOut() {
        fadingOut = true
        Task {
            for step in 1...16 {
                try? await Task.sleep(for: .milliseconds(500))
                guard fadingOut else { engineVolume(1); return }
                engineVolume(max(0, 1 - Float(step) / 16))
            }
            enginePause()
            engineVolume(1)
            countdown = nil
            fadingOut = false; sleepAt = nil; sleepAtEnd = false; sleepChoice = -1
            show("Sleep timer: paused")
        }
    }
    private func setSleep(_ minutes: Int?) {
        fadingOut = false
        engineVolume(1)
        sleepAtEnd = minutes == 0
        sleepChoice = minutes ?? -1
        sleepAt = minutes.flatMap { $0 > 0 ? Date.now.addingTimeInterval(Double($0) * 60) : nil }
        show(minutes == nil ? "Sleep timer off" : minutes == 0 ? "Sleeps at the end of this episode" : "Sleeps in \(minutes ?? 0) min")
    }
    /// The moon and time left, by the battery, while a sleep timer is on.
    @ViewBuilder private var sleepBadge: some View {
        if sleepAtEnd || sleepAt != nil {
            HStack(spacing: 3) {
                Image(systemName: "moon.zzz.fill")
                if let sleepAt { Text(timerInterval: Date.now...max(Date.now, sleepAt), countsDown: true).monospacedDigit() }
            }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
            .accessibilityElement(children: .ignore).accessibilityLabel("Sleep timer on")
        }
    }

    /// Where you are, to Jellyfin (not in the last 10% once it's marked watched: it starts over then).
    /// The engine's own clock this moment (the player's `time` follows it only once a second while the
    /// controls are hidden).
    private var exactTime: Double {
        let now = usesMPV ? mpv.time : (engine?.clock.currentTime ?? time)
        return now.isFinite && now > 0 ? now : time
    }
    private func savePlace() {
        let at = exactTime
        guard openedID == current.id, let user = userID, at > 5 else { return }
        writes.save(current.client, id: current.id, user: user, position: at, duration: duration)
    }

    /// A download watched to its end goes once the player is done with it, when Settings says so.
    private func tidyDownload() {
        guard let done = heavy.finishedDownload else { return }
        heavy.finishedDownload = nil
        JellyDownloads.shared.tidyUp(done.id, at: done.place)
    }
    /// At 90%: played in Jellyfin, watched in the diary, once.
    private func reachedEnd(_ seconds: Double, skippingCredits: Bool = false, ended: Bool = false) {
        guard openedID == current.id, failure == nil else { return }
        if skippingCredits { writes.skippedCreditsAt = seconds }
        guard !writes.completed, !completing, Date.now >= retryCompletionAt,
              skippingCredits || JellyDiary.finished(seconds, duration: duration, ended: ended) else { return }
        completing = true
        let client = current.client, id = current.id, user = userID, item = current.item
        let run = completionID
        // A download is watched from now on, whether or not the server has heard (only the last of a run of
        // episodes was marked, and only once it had).
        if current.url.isFileURL {
            JellyDownloads.shared.finished(id, at: client.place)
            heavy.finishedDownload = (id, client.place)
        }
        if diaryOn && !diaryAttempted {
            diaryAttempted = true
            let diary = store
            Task {
                let note = await JellyDiary.finish(id, item: item, client: client, store: diary).message
                guard completionID == run, current.id == id else { return }
                show(note.isEmpty ? "Diary update failed. Check your watch history before retrying." : note)
            }
        }
        guard let user else {
            completing = false
            retryCompletionAt = .now.addingTimeInterval(15)
            show("Couldn’t confirm playback without a Jellyfin user.")
            return
        }
        let retry = retryCompletionAt != .distantPast, session = writes, onPhone = current.url.isFileURL
        session.enqueue(id) {
            defer { if completionID == run { completing = false } }
            do {
                // A lost response can mean Played already succeeded. Never blindly add a second play.
                var played = false
                for attempt in 0..<3 {
                    do {
                        if !played && (retry || attempt > 0) {
                            played = try await client.userData(id, user: user).Played == true
                        }
                        if !played { try await client.markPlayed(id, user: user); played = true }
                        try await client.savePosition(id, user: user, seconds: 0)
                        JellyPlaybackWrites.clearBookmark(client, id, user)
                        break
                    } catch {
                        guard attempt < 2 else { throw error }
                        try await Task.sleep(for: .seconds(2))
                    }
                }
                session.completed = true
            } catch {
                // A download, with the server out of reach: it's told once it answers again.
                if onPhone {
                    JellyDownloads.shared.owe(id, client: client, user: user)
                    session.completed = true
                    return
                }
                guard completionID == run else { return }
                retryCompletionAt = .now.addingTimeInterval(15)
                show("Jellyfin completion is unconfirmed. Retrying while playback continues.")
            }
        }
    }

    /// Tells Jellyfin what's playing (signed in only: the server's API key has no user to report as).
    private func report(_ event: String) {
        guard JellyAccount.token != nil, openedID == current.id, exactTime.isFinite, exactTime < Double(Int64.max) / 10_000_000 else { return }
        let client = current.client, id = current.id, source = current.source, at = exactTime, paused = state == .paused
        let session = writes, receipt = UUID(), transcode = heavy.transcode?.session
        session.latestReport = receipt
        session.enqueue(id) {
            if event == "progress" && (session.completed || session.latestReport != receipt) { return }
            await client.report(event, item: id, source: source, seconds: at, paused: paused, transcode: transcode)
        }
    }

    private func show(_ text: String, for seconds: Double = 4) {
        noticeID += 1
        let id = noticeID
        withAnimation { notice = text }
        // Only the latest notice clears it, so an earlier one's timer can't cut a newer one short.
        Task { try? await Task.sleep(for: .seconds(seconds)); withAnimation { if noticeID == id { notice = nil } } }
    }

    /// Your remembered subtitle language (or off); else what Settings → Subtitles asks for (your
    /// languages, forced only, or none; else the file's default), once when the tracks first arrive.
    private func pickDefaultSubtitle(_ tracks: [TrackInfo]) {
        guard !pickedSubtitle, !tracks.isEmpty else { return }
        // Just switched player: what was on. Else what you picked last time (in this show, or anywhere).
        let wanted: (key: String, name: String)?
        if let carried = carriedTracks?.subtitle {
            wanted = (carried, carriedTracks?.subtitleName ?? "")
        } else if rememberTracks, let saved = remembered("subtitleLanguage") {
            wanted = (saved, remembered("subtitleName") ?? "")
        } else {
            wanted = nil
        }
        if wanted?.key == "off" {
            settleSubtitle()
            engineSubtitle(nil)
            return
        }
        if let wanted, let track = Self.subtitle(matching: wanted.key, name: wanted.name, in: tracks) {
            settleSubtitle()
            if track.id != activeSubtitle { engineSubtitle(track.id) }
            return
        }
        // Not here yet: on mpv the separate subtitle files come after the video opens. Until they
        // have, the file's own (or your languages) show, and the list is looked at again.
        if wanted != nil, usesMPV, tracks.filter(\.isExternal).count < expectedSubtitleFiles {
            if !subtitleFallbackShown, let track = JellySubtitlePick.choose(tracks) { engineSubtitle(track.id) }
            subtitleFallbackShown = true
            return
        }
        settleSubtitle()
        guard !subtitleFallbackShown else { return }
        // Preferences: your languages, forced only, or none.
        if let track = JellySubtitlePick.choose(tracks) {
            engineSubtitle(track.id)
        }
    }
    /// The subtitles chosen for this video: no more looking (and a switch's carried choice used up).
    private func settleSubtitle() {
        pickedSubtitle = true
        carriedTracks?.subtitle = nil
    }

    // MARK: Controls

    private var playingNow: Bool { state == .playing }
    /// Nothing to control yet: it's opening, or it failed and what to do about it is being worked out.
    private var waiting: Bool {
        switch state {
        case .loading, .idle, .error: true
        default: false
        }
    }

    /// Netflix's arrangement: the title at the top left (Jellyfin's mark, the episode or film, and under
    /// it the show, or the film's year and quality); Picture in Picture, AirPlay, Cast, the lock and close at the top
    /// right; back, play and on in the middle; the red bar with the time left; then More, Speed,
    /// Episodes (a film's Chapters), Audio & Subtitles and Next Episode, each with its name (just the symbols upright,
    /// where the names don't fit).
    private var controls: some View {
        let compact = verticalSizeClass == .compact
        let side: CGFloat = compact ? 28 : 16
        let titleSide = HStack(alignment: .center, spacing: 10) {
            Image("jellyfin-mark").resizable().scaledToFit().frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(playerTitle).font(.system(size: 17, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                if !infoLine.isEmpty {
                    Text(infoLine).font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            // Hung under it, so the buttons beside it stay where they are as signs come and go. (From a line at its
            // foot: an alignment guide inside an `if` counts for nothing here, and they sat on the title.)
            .overlay(alignment: .bottomLeading) {
                if compact { Color.clear.frame(height: 0).overlay(alignment: .topLeading) { pictureSigns.padding(.top, 5) } }
            }
        }
        let buttonSide = HStack(alignment: .center, spacing: 10) {
            AnyView(sleepBadge)
            // The status bar's battery, the number inside it: as narrow upright as sideways.
            if batteryOn { JellyBattery() }
            if pip.available {
                topIcon("pip.enter", label: "Picture in Picture") { pip.start() }.accessibilityIdentifier("jellyspace-pip")
            }
            // AirPlay sideways (upright there's no room), and for a picture AVPlayer plays: nothing else can go to a TV.
            JellyTVButtons(airPlay: compact && !usesMPV && engine?.nativePlayerLayer != nil)
            topIcon("lock.open", label: "Lock screen") { lockScreen() }.accessibilityIdentifier("jellyspace-lock-screen")
            topIcon("xmark", label: "Close player") { leave() }.accessibilityIdentifier("jellyspace-close")
        }
        return VStack(spacing: 0) {
            // The time now at the top middle: sideways between the title and the buttons (each side
            // takes half of what's left, so it stays in the middle), upright just under them.
            Group {
                if compact {
                    HStack(alignment: .center, spacing: 10) {
                        titleSide.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(spacing: 1) { JellyClock(); endsLine }
                        buttonSide.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                } else {
                    VStack(spacing: 2) {
                        HStack(alignment: .center, spacing: 10) { titleSide; Spacer(minLength: 10); buttonSide }
                        HStack(alignment: .firstTextBaseline, spacing: 8) { JellyClock(); endsLine }
                        pictureSigns.padding(.top, 6)
                    }
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 6)
            .padding(.horizontal, side).padding(.top, 10)
            Spacer(minLength: 0)
            if let resumedAt {
                // Sideways it starts clear of the brightness bar's foot.
                resumePill(resumedAt).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, side)
                    .padding(.leading, verticalSizeClass == .compact ? 56 : 0).padding(.bottom, 8)
            }
            // The bar, red as far as you've watched, and the time left beside it (a tap shows the whole
            // length instead).
            HStack(spacing: 14) {
                // Where you are, at the bar's left (the time left, or the length, at its right).
                JellyTimeElapsed(clock: barClock, scrub: scrub)
                    .accessibilityIdentifier("jellyspace-time-elapsed")
                JellyScrubber(clock: barClock, duration: duration, marks: chapterMarks, stretches: coloredStretches,
                              tint: Self.red, knob: Self.red, scrub: $scrub, released: { scheduleHide() }) { target in
                    // Only its own: a drag begun before this one landed keeps the bar.
                    Task { await seek(target); if scrub == target { scrub = nil }; scheduleHide() }
                }
                .overlay(alignment: .topLeading) { AnyView(scrubPreview) }
                .disabled(duration <= 0)
                .onChange(of: scrub == nil) { _, still in if !still { stayUp() } }
                Button { stayUp(); timeMode = timeMode == "total" ? "left" : "total"; scheduleHide() } label: {
                    JellyTimeLeft(clock: barClock, duration: duration, scrub: scrub, total: timeMode == "total")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(timeMode == "total" ? "Length" : "Time left").accessibilityValue(endsText)
                .accessibilityIdentifier("jellyspace-time-left")
            }
            .padding(.horizontal, side)
            AnyView(bottomRow).padding(.horizontal, side).padding(.bottom, compact ? 4 : 10)
        }
        .background {
            LinearGradient(stops: [.init(color: .black.opacity(0.82), location: 0),
                                   .init(color: .black.opacity(0.60), location: 0.13), .init(color: .clear, location: 0.34),
                                   .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.63), location: 0.76),
                                   .init(color: .black.opacity(0.88), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea().allowsHitTesting(false)
        }
    }
    static let red = Color(red: 0.9, green: 0.04, blue: 0.08)
    /// More, Speed, Episodes, Audio & Subtitles and Next Episode, named where they fit.
    private var bottomRow: some View {
        let menus = openMenus ?? menuState, form = rowForm
        // Always the one row, only drawn wider or narrower. (As three rows to choose from, what changed while
        // one was away never reached its menus: Audio & Subtitles opened without the video's own.)
        // The strip is as wide as the screen gives it, whatever the buttons need: measured by the buttons
        // themselves, names too long for an upright screen counted as fitting, and pushed every control off
        // both sides (owner's screenshot, 24 Dec 2026).
        return Color.clear.frame(maxWidth: .infinity).frame(height: 44)
            .overlay { bottomButtons(menus, labelled: form.labelled, spacing: form.spacing) }
            .background {
                let titles = bottomTitles(menus)
                ZStack {
                    ForEach(JellyRowForm.allCases, id: \.self) { form in
                        HStack(spacing: form.spacing) {
                            ForEach(titles, id: \.title) { JellyMenuParts.label($0.symbol, $0.title, labelled: form.labelled) }
                        }.fixedSize().onGeometryChange(for: CGFloat.self) { $0.size.width } action: { heavy.rowNeeds[form] = $0; fitRow() }
                    }
                }.hidden().accessibilityHidden(true).allowsHitTesting(false)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { heavy.rowSpace = $0; fitRow() }
    }
    /// The widest form there's room for. (Asked of ViewThatFits through a preference, the answer never came:
    /// the row stayed named on an upright screen.)
    private func fitRow() {
        guard heavy.rowSpace > 0 else { return }
        let form = JellyRowForm.allCases.first { (heavy.rowNeeds[$0] ?? 0) <= heavy.rowSpace } ?? .symbols
        if form != rowForm { rowForm = form }
    }
    /// The buttons as they look, for trying what fits.
    private func bottomTitles(_ menus: JellyMenuState) -> [(symbol: String, title: String)] {
        var titles = [("ellipsis.circle", "More"), ("gauge.with.dots.needle.67percent", "Speed (" + Self.speedName(Float(menus.speed)) + ")")]
        if current.item.kind == "Episode" { titles.append(("rectangle.stack", "Episodes")) }
        else if chapters.count > 1 { titles.append(("list.bullet", "Chapters")) }
        titles.append(("captions.bubble", "Audio & Subtitles"))
        if nextEpisode != nil { titles.append(("forward.end", "Next Episode")) }
        return titles.map { (symbol: $0.0, title: $0.1) }
    }
    private func bottomButtons(_ menus: JellyMenuState, labelled: Bool, spacing: CGFloat) -> some View {
        let actions = menuActions
        return HStack(spacing: spacing) {
            JellyMoreMenu(state: menus, actions: actions, labelled: labelled).steady()
            JellySpeedMenu(state: menus, actions: actions, labelled: labelled).steady()
            if current.item.kind == "Episode" {
                barButton("rectangle.stack", title: "Episodes", labelled: labelled) { openEpisodes() }
                    .accessibilityIdentifier("jellyspace-episodes")
            }
            // An episode's row is full: its chapters are in More.
            if current.item.kind != "Episode", chapters.count > 1 {
                barButton("list.bullet", title: "Chapters", labelled: labelled) { openPanel(.chapters) }
                    .accessibilityIdentifier("jellyspace-chapters")
            }
            JellyTracksMenu(state: menus, actions: actions, labelled: labelled).steady()
            if let next = nextEpisode {
                barButton("forward.end", title: "Next Episode", labelled: labelled) { play(next) }.accessibilityIdentifier("jellyspace-next")
            }
        }
        .fixedSize()
    }
    private func barButton(_ symbol: String, title: String, labelled: Bool, action: @escaping () -> Void) -> some View {
        Button { stayUp(); touched(); action(); scheduleHide() } label: { JellyMenuParts.label(symbol, title, labelled: labelled) }
            .buttonStyle(.plain).accessibilityLabel(title)
    }
    /// One of the top right's symbols.
    private func topIcon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button { stayUp(); touched(); action(); scheduleHide() } label: {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                .frame(width: 38, height: 38).background(.black.opacity(0.58), in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
    /// Back, play and on, in the middle of the whole screen (not of the space between the top and
    /// bottom rows, which aren't the same height); the error or the spinner there instead.
    private var centerControls: some View {
        Group {
            if let failure {
                failureCard(failure)
            } else if waiting {
                ProgressView().controlSize(.large).tint(.white)
            } else {
                // The skip length in the arrows where there's a symbol for it (5, 10, 15, 30, 45, 60, 75, 90).
                let numbered = [5, 10, 15, 30, 45, 60, 75, 90].contains(skipSeconds)
                HStack(spacing: verticalSizeClass == .compact ? 130 : 56) {
                    transport(numbered ? "gobackward.\(skipSeconds)" : "gobackward", label: "Back \(skipSeconds) seconds") { jump(Double(-skipSeconds)) }
                    Button {
                        stayUp()
                        touched()
                        if state == .ended { replay() }
                        else if playingNow { enginePause() } else { enginePlay() }
                        scheduleHide()
                    } label: {
                        Group {
                            if buffering { ProgressView().controlSize(.large).tint(.white) }
                            else {
                                Image(systemName: playingNow ? "pause.fill" : state == .ended ? "arrow.counterclockwise" : "play.fill")
                                    .font(.system(size: 52, weight: .semibold)).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 84, height: 84).background(.black.opacity(0.52), in: Circle()).contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.35), radius: 8)
                    }.buttonStyle(.plain).accessibilityLabel(playingNow ? "Pause" : "Play")
                    transport(numbered ? "goforward.\(skipSeconds)" : "goforward", label: "Forward \(skipSeconds) seconds") { jump(Double(skipSeconds)) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    /// What went wrong, and what to do about it: the video tried again where it was, or on the other decoder.
    private func failureCard(_ text: String) -> some View {
        VStack(spacing: 14) {
            Text(text).font(.system(size: 14)).foregroundStyle(.white).multilineTextAlignment(.center)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { failureButtons }
                VStack(spacing: 10) { failureButtons }
            }
        }
        .padding(18).frame(maxWidth: 520).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 24)
    }
    @ViewBuilder private var failureButtons: some View {
        Button { touched(); retry() } label: {
            Label("Try again", systemImage: "arrow.clockwise").font(.system(size: 15, weight: .bold)).foregroundStyle(.black)
                .fixedSize().padding(.horizontal, 20).frame(height: 44).background(.white, in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-try-again")
        Button { touched(); setDecoder(otherDecoder) } label: {
            Text(usesMPV ? "Play on AetherEngine" : "Play on mpv").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .fixedSize().padding(.horizontal, 20).frame(height: 44).background(.white.opacity(0.18), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-other-decoder")
    }
    /// The decoder to try instead: mpv, or AetherEngine as it's set by default.
    private var otherDecoder: JellyDecoder { usesMPV ? (JellyDecoder.preferred == .app ? .app : .auto) : .mpv }
    /// The video again in this player: where it was, or (it never opened) as it opens by itself.
    private func retry() { heavy.reopenedAfterLoss = false; reopen(at: nil) }

    // MARK: Menus

    /// What the menus show now (they redraw only when this changes, not on every tick of playback).
    private var menuState: JellyMenuState {
        let subtitles = Self.names(subtitleTracks, audio: false).map { JellyTrackChoice(id: $0.id, label: $0.label) }
        let pictures = Set(subtitleTracks.filter { Self.isPicture($0) }.map(\.id))
        return JellyMenuState(subtitles: subtitles,
                       audio: audioTracks.count > 1 ? Self.names(audioTracks, audio: true).map { JellyTrackChoice(id: $0.id, label: $0.label) } : [],
                       subtitle: activeSubtitle ?? -1, audioTrack: activeAudio ?? -1, sleep: sleepChoice, speed: Double(speed),
                       upscale: upscaleMode, episode: current.item.kind == "Episode",
                       dialogue: dialogueBoost, night: nightMode, boost: volumeBoost,
                       fill: fill, pictures: pictureChoices, rotationLocked: rotationLocked, info: showsInfo,
                       chapters: current.item.kind == "Episode" && chapters.count > 1,
                       advancedSubtitles: !usesMPV && advancedTrack == subtitleIdentity, decoder: usesMPV ? .mpv : (decodePath == .software ? .app : .auto), mpv: usesMPV, smooth: smoothRate,
                       superResolution: superResolution,
                       second: subtitles.filter { !pictures.contains($0.id) },
                       secondSubtitle: heavy.secondSubtitle ?? -1, previous: previousEpisode != nil,
                       motion: aiMotion, hdr: hdrBoost, glow: glowOn, canSmooth: JellyEnhancer.canSmooth, canHDR: JellyEnhancer.canHDR,
                       quality: usesMPV || current.url.isFileURL ? nil : heavy.transcode?.quality ?? .original)
    }
    /// What the menus' choices do.
    /// The menus' actions. They reach the player through one shared copy of it (`me`): each of these
    /// closures took its own copy of the whole view before, all at once on the main thread's stack (the
    /// crash on opening a video, with the larger values in the view).
    private var menuActions: JellyMenuActions { Self.menuActions(JellyPlayerRef(self)) }
    private static func menuActions(_ me: JellyPlayerRef) -> JellyMenuActions {
        JellyMenuActions(
            opened: { me.view.menuShown() },
            closed: { me.view.menuGone() },
            sleep: { choice in me.view.menuUsed(); me.view.setSleep(choice < 0 ? nil : choice) },
            speed: { value in me.view.menuUsed(); me.view.speed = Float(value); me.view.engineRate(Float(value)) },
            upscale: { mode in me.view.menuUsed(); me.view.setUpscale(mode) },
            subtitle: { id in me.view.pickSubtitle(id) },
            audio: { id in me.view.pickAudio(id) },
            second: { id in me.view.pickSecondSubtitle(id) },
            openFile: { me.view.menuUsed(); me.view.heavy.pickingFile = true },
            previous: { me.view.menuUsed(); if let before = me.view.previousEpisode { me.view.play(before) } },
            motion: { on in me.view.setEnhance(motion: on) },
            hdr: { on in me.view.setEnhance(hdr: on) },
            glow: { on in
                me.view.menuUsed()
                withAnimation(.easeInOut(duration: 0.3)) { me.view.glowOn = on }
                me.view.show(on ? "Ambient glow on" : "Ambient glow off")
            },
            quality: { me.view.setQuality($0) },
            download: { me.view.openPanel(.subtitleSearch) },
            chapters: { me.view.openPanel(.chapters) },
            advanced: { me.view.openPanel(.advanced) },
            dialogue: { level in
                me.view.menuUsed(); me.view.dialogueBoost = level
                me.view.applySound("Dialogue boost: " + (JellySound.dialogue.first { $0.1 == level }?.0 ?? "Off"))
            },
            night: { on in me.view.menuUsed(); me.view.nightMode = on; me.view.applySound(on ? "Night mode on" : "Night mode off") },
            boost: { percent in
                me.view.menuUsed(); me.view.volumeBoost = percent
                me.view.applySound("Volume boost: " + (JellySound.boost.first { $0.1 == percent }?.0 ?? "Off"))
            },
            fill: { next in me.view.menuUsed(); me.view.setFill(next) },
            rotation: { me.view.menuUsed(); me.view.toggleRotation() },
            info: { on in me.view.menuUsed(); withAnimation(.easeInOut(duration: 0.2)) { me.view.showsInfo = on } },
            decoder: { path in me.view.menuUsed(); me.view.setDecoder(path) },
            superResolution: { mode in
                me.view.menuUsed(); me.view.superResolution = mode
                let power = JellyPower.shared
                let name = JellyPlayerView.superResolutions.first { $0.1 == mode }?.0 ?? mode
                me.view.show(mode == "off" ? "Super Resolution off" : power.constrained ? "Super Resolution: \(name), paused " + power.reason : "Super Resolution: " + name)
            },
            smooth: { rate in
                me.view.menuUsed(); me.view.smoothRate = rate
                let power = JellyPower.shared
                me.view.show(rate == 0 ? "Smooth motion off" : power.constrained ? "Smooth motion: \(rate) Hz, paused " + power.reason : "Smooth motion: \(rate) Hz")
            })
    }
    /// A subtitle picked (-1 for off): turned on, and its language remembered.
    private func pickSubtitle(_ id: Int) {
        menuUsed()
        // Your own pick ends the wait for the remembered one.
        pickedSubtitle = true
        guard id != (activeSubtitle ?? -1) else { return }
        if id >= 0 {
            engineSubtitle(id)
            if let track = subtitleTracks.first(where: { $0.id == id }) {
                // Its language (or, a track with none, its name) and its name: of two English tracks,
                // Full and Signs & Songs, the next episode takes the same one.
                let key = Self.subtitleKey(track)
                if !key.isEmpty { remember("subtitleLanguage", key) }
                remember("subtitleName", track.name)
            }
        } else {
            engineSubtitle(nil)
            remember("subtitleLanguage", "off")
        }
    }
    private func pickAudio(_ id: Int) {
        menuUsed()
        guard id != activeAudio, let track = audioTracks.first(where: { $0.id == id }) else { return }
        if let language = track.language { remember("audioLanguage", language) }
        guard heavy.transcode == nil else {
            // The server sends another sound: the video opens again with it.
            heavy.transcodeAudio = id
            reopen(at: nil)
            return
        }
        engineAudio(id)
    }
    /// A menu opened: the controls stay up meanwhile.
    private func menuShown() {
        stayUp()
        touched()
        if openMenus == nil { openMenus = menuState }
        menuItems += 1
        hideTask?.cancel()
    }
    /// A menu's items left the screen: once none are left, the controls hide as usual.
    private func menuGone() {
        menuItems = max(0, menuItems - 1)
        if menuItems == 0 { openMenus = nil; scheduleHide() }
    }
    /// A choice made in a menu (which closes it).
    private func menuUsed() {
        closeMenus()
        scheduleHide()
    }
    /// Every menu closed: the next one shows what's true then.
    private func closeMenus() {
        menuItems = 0
        openMenus = nil
    }
    private func openPanel(_ next: Panel) {
        closeMenus()
        hideTask?.cancel()
        withAnimation { panel = next }
    }

    /// Advanced options: the subtitle and audio delays and subtitle downloads, on a glass card over
    /// the corner (a tap anywhere else closes it).
    private var advancedCard: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.black.opacity(0.32).ignoresSafeArea().onTapGesture { closePanel() }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Advanced options").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    Spacer(minLength: 12)
                    Button { closePanel() } label: {
                        Image(systemName: "xmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(.white.opacity(0.15), in: Circle()).frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close")
                }
                // Whole when there's room; else the rows scroll under the title (sideways it's short).
                ViewThatFits(in: .vertical) {
                    advancedRows
                    ScrollView { advancedRows }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                }
            }
            .padding(18).frame(maxWidth: 330)
            .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 26))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26))
            .padding(.horizontal, 24).padding(.vertical, 22)
        }
        .accessibilityIdentifier("jellyspace-advanced")
    }

    /// Advanced options' rows: the subtitles' size, height, translation and delay; the sound's delay;
    /// subtitle downloads.
    private var advancedRows: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !subtitleTracks.isEmpty {
                subtitleSizeControl
                subtitlePositionControl
                translateControl
                delayControl("Subtitle delay", value: subtitleDelay, step: Self.delayStep) { setSubtitleDelay($0) }
            }
            delayControl("Audio delay", value: audioDelay) { audioDelay = $0; engineAudioDelay($0) }
            Button { withAnimation { panel = .subtitleSearch } } label: {
                Label("Download subtitles", systemImage: "arrow.down.circle").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).frame(height: 36).background(.white.opacity(0.15), in: Capsule()).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("jellyspace-download-subtitles")
        }
    }

    /// "Resumed at 10:55 · Start over": a tap plays from the beginning.
    private func resumePill(_ at: Double) -> some View {
        Button { Task { await seek(0) }; withAnimation { resumedAt = nil } } label: {
            Text("Resumed at \(Self.clock(at)) · Start over").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 30).contentShape(Capsule())
        }
        .buttonStyle(.plain).glassEffect(.regular.interactive(), in: Capsule())
        .accessibilityIdentifier("jellyspace-start-over").transition(.opacity)
    }
    /// "S1:E3 “The Man with the Umbrella”" for an episode; a film's name.
    private var playerTitle: String {
        let item = current.item
        guard item.kind == "Episode" else { return item.Name ?? current.title }
        let place = [item.ParentIndexNumber.map { "S\($0)" }, item.IndexNumber.map { "E\($0)" }].compactMap { $0 }.joined(separator: ":")
        return [place.isEmpty ? nil : place, item.Name.map { "“" + $0 + "”" }].compactMap { $0 }.joined(separator: " ")
    }
    /// The show's name for an episode; "2000 · Drama · 1080p HEVC" for a film.
    private var infoLine: String {
        let item = current.item
        return item.kind == "Episode" ? (item.SeriesName ?? "")
            : [item.ProductionYear.map(String.init), item.Genres?.first, quality].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
    /// The video's own height, only while the upscaler is running.
    private var upscaledFrom: Int? {
        guard !usesMPV, let upscale, upscale.disabledReason == nil, upscale.sourceSize.height > 0 else { return nil }
        return Int(upscale.sourceSize.height)
    }
    private var pictureSigns: some View {
        JellyPictureSigns(enhancer: usesMPV ? nil : heavy.enhancer, enhanced: fill != .original, upscaledFrom: upscaledFrom, fps: frameRate, smooth: usesMPV ? activeSmooth : 0,
                          resolution: usesMPV ? Self.superResolutions.first { $0.1 == activeSuperResolution && $0.1 != "off" }?.0 : nil)
    }
    /// Where the video is and which audio and subtitles are on, for the player that takes it over
    /// (the other engine, or mpv on its other output): it opens there, in the same languages (the
    /// tracks number differently on each).
    private func handOver() {
        let hasPosition = openedID == current.id && (!usesMPV || mpv.hasLoaded)
        if hasPosition { heavy.keepPaused = state == .paused }
        switchAt = hasPosition ? max(0, exactTime) : (switchAt ?? heavy.openingPosition)
        openedID = nil
        heavy.loadID = UUID()
        cues = []; assSheet = nil; mpvLine = ""

        // Subtitles as they're remembered: the language (a track with none, its name) and the name.
        let subtitle = activeSubtitle.flatMap { id in subtitleTracks.first { $0.id == id } }
        // Not made yet (a video that never opened), it isn't "off": the other player chooses as it would
        // have, or takes what was carried to this one.
        let before = carriedTracks
        let audio: String? = audioTracks.first { $0.id == activeAudio }?.language ?? before?.audio
        if pickedSubtitle {
            carriedTracks = (audio: audio, subtitle: subtitle.map(Self.subtitleKey) ?? "off", subtitleName: subtitle?.name ?? "")
        } else {
            carriedTracks = (audio: audio, subtitle: before?.subtitle, subtitleName: before?.subtitleName ?? "")
        }
        // The old player's tracks and choices go: the new one's arrive with the video (left, a track
        // number of the old could pass for the new one's and a switch be skipped).
        audioTracks = []; subtitleTracks = []; activeAudio = nil; activeSubtitle = nil
    }
    /// How a subtitle track is remembered: its language, or (none, or "und") its name.
    static func subtitleKey(_ track: TrackInfo) -> String {
        if let language = track.language, !language.isEmpty, language != "und" { return language }
        return track.name.isEmpty ? "" : "name:" + track.name
    }
    /// The track that matches a remembered or carried one: by language (or name), and of several the
    /// one with the same name, else a full one before a forced one.
    static func subtitle(matching key: String, name: String, in tracks: [TrackInfo]) -> TrackInfo? {
        guard !key.isEmpty else { return nil }
        let matching = key.hasPrefix("name:") ? tracks.filter { "name:" + $0.name == key } : tracks.filter { JellySubtitlePick.same($0.language, key) }
        return matching.first { !name.isEmpty && $0.name == name } ?? matching.first { !$0.isForced } ?? matching.first
    }
    /// Smooth motion turned on or off (by you, or by the phone getting hot): mpv moves between its
    /// AVFoundation output and the GPU one, which only the GPU can blend frames on. That's a new
    /// view and a new mpv, opened where the video was.
    /// mpv opened but nothing came for 20 seconds (no picture, no error: the Simulator QA run caught it
    /// once in ten opens, a spinner for good): mpv starts again where it was, once; then the error.
    private func watchMPVStart(run: Int, from start: Double?) {
        let id = current.id, load = heavy.loadID
        Task {
            try? await Task.sleep(for: .seconds(20))
            // mpv opened the file but the picture hasn't moved from where it started (a file it can't
            // play here, though AetherEngine can): the video moves to AetherEngine at that place. A
            // network wait (buffering) gets twenty seconds more first. Not after you paused it.
            for wait in [0, 20] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                // Stuck means the clock isn't moving now: it was "still before where it opened", so
                // Start over (or skipping back) in the first 20 s moved a video that played fine.
                let before = mpv.time
                try? await Task.sleep(for: .seconds(2))
                guard heavy.loadID == load, usesMPV, startRun == run, current.id == id, mpv.hasLoaded, mpv.failure == nil, failure == nil,
                      mpv.state != .paused, mpv.state != .ended, scrub == nil, abs(mpv.time - before) < 0.25 else { break }
                if mpv.buffering {
                    if wait == 0 { continue }
                    // Check the file before switching engines. A stalled stream can
                    // recover while the probe is in flight or the user may have paused.
                    let answer = await Self.served(current.url)
                    guard !Task.isCancelled, heavy.loadID == load, usesMPV, startRun == run, current.id == id,
                          scenePhase == .active, !JellyCast.shared.connected, mpv.hasLoaded, mpv.buffering,
                          mpv.failure == nil, failure == nil, mpv.state != .paused, mpv.state != .ended,
                          scrub == nil, abs(mpv.time - before) < 0.25 else { return }
                    switch answer {
                    case .unreachable: connectionLost()
                    case .missing: failure = Self.missingFile
                    case .refused: failure = "Jellyfin refused playback. Check the connection and sign-in."
                    case .here:
                        if mpvRetriedFor == id {
                            failure = "The video is still buffering. Try again."
                        } else {
                            mpvRetriedFor = id
                            reopen(at: before > 0 ? before : start)
                        }
                    }
                    return
                }
                JellyMPV.log.error("mpv opened but didn't play in \(20 + wait, privacy: .public) s: \(mpv.diagnosis, privacy: .public)")
                let reason = mpv.lastMessage ?? "nothing played"
                if !moveOver(toMPV: false, because: reason) { failure = "This video couldn’t be played: " + reason }
                return
            }
            // mpv's own state: once the player has closed, mpv has stopped (idle), so nothing happens.
            guard heavy.loadID == load, usesMPV, startRun == run, current.id == id, !mpv.hasLoaded, mpv.failure == nil, failure == nil, mpv.state == .loading else { return }
            JellyMPV.log.error("mpv didn't start in 20 s (run \(run, privacy: .public)): \(mpv.diagnosis, privacy: .public)")
            // Once a video: the next episode gets its own try.
            if mpvRetriedFor == id {
                failure = "The video didn't start."
                return
            }
            mpvRetriedFor = id
            switchAt = start ?? 0
            mpv.stop()
            startRun += 1
        }
    }
    private func moveMPVOutput() {
        guard usesMPV, mpv.running || state != .idle else { return }
        handOver()
        mpv.stop()
        startRun += 1
    }

    /// Auto or the app's own decoder: the video reloads where it is on the new one. mpv: the video
    /// moves to the mpv player where it is (and opens there from then on).
    private func setDecoder(_ choice: JellyDecoder) {
        heavy.movedItself = false
        if (choice == .mpv) != usesMPV {
            // The other engine takes over where this one is, and this video opens on it from now on.
            handOver()
            JellyMPVChoice.set(current.id, choice == .mpv)
            if choice == .mpv { engine?.stop() } else { mpv.stop() }
            decodePath = choice.path
            show("Decoder: " + choice.title)
            usesMPV = choice == .mpv
            return
        }
        guard choice != .mpv else { return }
        let path = choice.path
        guard path != decodePath else { return }
        decodePath = path
        show("Decoder: " + choice.title)
        guard let engine, state != .idle, state != .loading else { return }
        Task { _ = try? await engine.reloadAtCurrentPosition { $0.preferredDecodePath = path } }
    }
    /// Turned on or off mid-video: the video reloads where it is with the new setting.
    /// mpv's smooth motion as it runs now: off while the phone is hot or in Low Power Mode.
    private var activeSmooth: Int { JellyPower.shared.constrained ? 0 : smoothRate }
    /// mpv's Super Resolution as it runs now: off while the phone is hot or in Low Power Mode.
    private var activeSuperResolution: String { JellyPower.shared.constrained ? "off" : superResolution }
    /// The Picture choices: all of them on both players (on mpv, Fill and Original use the GPU output).
    private var pictureChoices: [JellyFill] { JellyFill.allCases }
    /// Whether mpv needs its GPU output: smooth motion or Super Resolution on, or the picture filled
    /// or at its own size. Through AVFoundation the subtitles are composited into the frames, which
    /// Fill would crop (and the layer has no pixel-for-pixel size); on the GPU they're placed on what's
    /// shown. So AVFoundation, the coolest way, plays fitted pictures.
    private var mpvOnGPU: Bool {
        activeSmooth > 0 || activeSuperResolution != "off" || fill == .original || (fill == .fill && gpuZoom)
    }
    /// The app draws mpv's subtitle line (mpv's own drawn see-through): while translating, or filled on
    /// AVFoundation (GPU Enabled Zoom off), where mpv's, in the frames, would be cropped with them.
    private var appDrawsMPVSubtitles: Bool { usesMPV && (translator.translating || (fill == .fill && !mpvOnGPU)) }
    /// mpv reads its lines out as text: for translating (from the language being chosen) or for the
    /// app to draw them.
    private var wantsMPVText: Bool { !translator.target.isEmpty || appDrawsMPVSubtitles }
    /// Whether this video is upscaled: by the setting, but on Auto not while the phone is hot or in
    /// Low Power Mode (Always means always).
    private var upscaleWanted: Bool { upscaleAllowed(upscaleMode) }
    private func upscaleAllowed(_ mode: JellyUpscale) -> Bool {
        mode.applies(frameRate: frameRate) && !(mode == .auto && JellyPower.shared.constrained)
    }
    /// The phone got hot or went into Low Power Mode (or back): smooth motion follows by itself
    /// (activeSmooth); upscaling on Auto is turned off for the rest of this video (not back on as it
    /// cools, which would reload the video again and again).
    private func easeOff(_ constrained: Bool) {
        let reason = JellyPower.shared.reason
        if constrained, usesMPV, smoothRate > 0 || superResolution != "off" {
            show((smoothRate > 0 && superResolution != "off" ? "Smooth motion and Super Resolution" : smoothRate > 0 ? "Smooth motion" : "Super Resolution")
                 + " paused " + reason, for: 3)
        }
        guard constrained, !usesMPV, upscaleMode == .auto, let upscale, upscale.disabledReason == nil,
              let engine, state != .idle, state != .loading else { return }
        show("Upscaling paused " + reason, for: 3)
        Task { _ = try? await engine.reloadAtCurrentPosition { $0.upscalesLowResolutionVideo = false; $0.upscalesFullHDVideo = false } }
    }
    private func setUpscale(_ mode: JellyUpscale) {
        guard mode != upscaleMode else { return }
        let before = upscaleAllowed(upscaleMode), after = upscaleAllowed(mode)
        let fullHDBefore = before && upscaleMode.upscalesFullHD, fullHD = after && mode.upscalesFullHD
        upscaleMode = mode
        show(mode == .auto && !after ? "Upscaling: Auto (not for this video now)" : "Upscaling: " + mode.title)
        // Only a change that turns it on or off for this video reloads it (for a 1080p video, Always
        // and Auto differ too: Always upscales it).
        guard before != after || (fullHDBefore != fullHD && Self.isFullHD(videoSize)), let engine, state != .idle, state != .loading else { return }
        Task {
            _ = try? await engine.reloadAtCurrentPosition { options in
                options.upscalesLowResolutionVideo = after
                options.upscaleScaler = .automatic
                options.upscalesFullHDVideo = fullHD
            }
        }
    }
    /// The sizes AetherEngine's 1080p upscaling takes: bigger than 720p, at most 1920x1080 (cropped rips too).
    static func isFullHD(_ size: CGSize) -> Bool {
        (size.width > 1280 || size.height > 720) && size.width <= 1920 && size.height <= 1080
    }
    /// Dialogue boost, night mode and volume boost, as the engine's audio shaping: the dialogue lift
    /// in dB; night mode's compressor (whispers up, explosions down); a boost as a plain gain into the
    /// engine's limiter (+100% is twice as loud, about +6 dB), on top of night mode's when both are on.
    static func shaping(dialogue: Int, night: Bool, boost: Int) -> AudioShaping {
        let boostDB = boost > 0 ? 20 * log10(1 + Double(boost) / 100) : 0
        var compressor: AudioShaping.Compressor?
        if night {
            var nightly = AudioShaping.Compressor.night
            nightly.makeupGainDB = min(24, nightly.makeupGainDB + boostDB)
            compressor = nightly
        } else if boostDB > 0 {
            compressor = AudioShaping.Compressor(thresholdDB: 0, ratio: 1, makeupGainDB: boostDB)
        }
        return AudioShaping(dialogueGainDB: Double(dialogue), compressor: compressor)
    }
    /// A sound setting changed mid-video: the engine rebuilds the audio where it is.
    private func applySound(_ note: String) {
        show(note)
        guard let engine, state != .idle, state != .loading else { return }
        engine.setAudioShaping(Self.shaping(dialogue: dialogueBoost, night: nightMode, boost: volumeBoost))
    }
    /// The video stream's frame rate (0 when the server doesn't say).
    static func frameRate(_ info: JellyfinClient.PlayerInfo?, source: String?) -> Double {
        let sources = info?.MediaSources ?? []
        let video = (sources.first { $0.Id == source } ?? sources.first)?.MediaStreams?.first { $0.kind == "Video" }
        return video?.RealFrameRate ?? 0
    }
    /// " · ends 11:42 PM", at the speed it plays.
    private var endsText: String {
        guard duration > 0 else { return "" }
        let left = max(0, duration - (scrub ?? time)) / Double(max(0.1, speed))
        return " · ends " + Date.now.addingTimeInterval(left).diaryTime()
    }
    @ViewBuilder private var endsLine: some View {
        if let left = JellyEndsLine.left(duration: duration, time: scrub ?? time, speed: speed), state != .ended { JellyEndsLine(left: left) }
    }
    private var chapterMarks: [Double] {
        chapters.map { Double($0.StartPositionTicks) / 10_000_000 }.filter { $0 > 1 && $0 < duration - 1 }
    }
    /// The intro (green), recap (purple) and credits (orange) on the bar.
    private var coloredStretches: [JellyStretch] {
        segments.compactMap { segment in
            let color: Color
            switch segment.kind {
            case "Intro": color = Color(red: 0.25, green: 0.8, blue: 0.55)
            case "Recap": color = Color(red: 0.65, green: 0.45, blue: 0.95)
            case "Outro": color = .orange
            default: return nil
            }
            let from = Double(segment.StartTicks) / 10_000_000, to = Double(segment.EndTicks) / 10_000_000
            return to > from ? JellyStretch(range: from...to, color: color) : nil
        }
    }
    /// The thumbnail and time over the bar while you drag it.
    @ViewBuilder private var scrubPreview: some View {
        if let scrub, duration > 0, swipeKind != .seek {
            GeometryReader { proxy in
                let x = min(max(80, proxy.size.width * scrub / duration), max(80, proxy.size.width - 80))
                VStack(spacing: 4) {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 160, height: thumbnailHeight).clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.85), lineWidth: 1.5))
                    }
                    Text(Self.clock(scrub)).font(.system(size: 13, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(height: 22).background(.black.opacity(0.6), in: Capsule())
                }
                .position(x: x, y: -((thumbnail == nil ? 22 : thumbnailHeight + 26) / 2 + 6))
            }.allowsHitTesting(false)
        }
    }
    private func cycleFill() {
        let all = pictureChoices
        setFill(all[(all.firstIndex(of: fill).map { $0 + 1 } ?? 0) % all.count])
    }
    private func setFill(_ next: JellyFill) {
        // For this video, and kept for its show when Preferences says so. Never your default: that's
        // Preferences → Default aspect ratio (a pinch used to rewrite it), so the next video starts there.
        if JellyPreferences.fillPerShow, let show = current.item.SeriesId {
            UserDefaults.standard.set(next.rawValue, forKey: JellyPreferences.fillKey(show: show))
        }
        showFill = next
        engine?.videoGravity = next == .fill ? .resizeAspectFill : .resizeAspect
        mpv.setFill(next)
        show(next.rawValue, for: 1.2)
        scheduleHide()
    }

    /// "Up next" over the end of an episode: it plays after the countdown unless you cancel.
    private func upNext(_ next: JellyfinClient.Item, in seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Up next in \(seconds)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.75))
            Text([JellyQueue.place(next, from: current.item), next.Name].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
            HStack(spacing: 10) {
                Button { play(next) } label: {
                    Label("Play now", systemImage: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 14).frame(height: 34).background(.white, in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain)
                Button { countdown = nil } label: {
                    Text("Cancel").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).frame(height: 34).background(.white.opacity(0.18), in: Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain)
            }
        }.padding(16).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(.trailing, 28).padding(.bottom, showsControls ? 160 : 40)
    }

    // MARK: Panels

    @ViewBuilder private func panelView(_ panel: Panel) -> some View {
        ZStack {
            Color.black.opacity(0.85).ignoresSafeArea().onTapGesture { closePanel() }
            VStack(spacing: 16) {
                switch panel {
                case .episodes: EmptyView()
                case .chapters: chaptersContent
                case .subtitleSearch: subtitleSearchContent
                case .advanced: EmptyView()
                }
                // Chapters close by their title.
                if panel != .chapters {
                    Button { closePanel() } label: {
                        Text("Close").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 22).frame(height: 38).background(.white.opacity(0.15), in: Capsule()).contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 40).padding(.vertical, 20)
        }
    }

    /// Subtitles from the server's providers (OpenSubtitles), in a language; a tap saves one on the
    /// server and turns it on.
    private var subtitleSearchContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Download subtitles").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                Spacer(minLength: 12)
                JellySubtitleLanguageMenu(selected: subtitleLanguage) { subtitleLanguage = $0 }.steady()
            }
            if searchingSubtitles {
                ProgressView().tint(.white).frame(maxWidth: .infinity, minHeight: 80)
            } else if foundSubtitles.isEmpty {
                Text(subtitleNotice ?? "None found").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(foundSubtitles) { found in
                            Button {
                                let run = heavy.loadID
                                Task { await download(found, run: run) }
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(found.Name ?? "Subtitle").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                                        Text([found.ProviderName, found.Format?.uppercased(), found.DownloadCount.map { "\($0) downloads" }].compactMap { $0 }.joined(separator: " · "))
                                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                    }
                                    Spacer(minLength: 8)
                                    if downloadingSubtitle == found.Id { ProgressView().tint(.white) }
                                    else if found.IsHashMatch == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Matches this file") }
                                }.frame(minHeight: 48).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(downloadingSubtitle != nil)
                        }
                    }
                }.frame(maxHeight: 200)
                if let subtitleNotice { Text(subtitleNotice).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)) }
            }
        }
        .frame(maxWidth: 560)
        .task(id: current.id + subtitleLanguage + String(startRun) + String(usesMPV)) { await searchSubtitles() }
    }
    /// mpv's Super Resolution choices (More menu).
    static let superResolutions: [(String, String)] = [("Off", "off"), ("FSR", "fsr"), ("Anime4K", "anime")]
    static let subtitleLanguages: [(String, String)] = [
        ("English", "eng"), ("Hindi", "hin"), ("Spanish", "spa"), ("French", "fre"), ("German", "ger"), ("Italian", "ita"),
        ("Portuguese", "por"), ("Russian", "rus"), ("Japanese", "jpn"), ("Korean", "kor"), ("Chinese", "chi"), ("Arabic", "ara"),
        ("Turkish", "tur"), ("Indonesian", "ind"), ("Thai", "tha"), ("Vietnamese", "vie"), ("Dutch", "dut"), ("Polish", "pol")
    ]
    private func searchSubtitles() async {
        searchingSubtitles = true; subtitleNotice = nil
        let run = heavy.loadID, language = subtitleLanguage
        defer { if !Task.isCancelled, run == heavy.loadID, language == subtitleLanguage { searchingSubtitles = false } }
        do {
            let results = try await current.client.searchSubtitles(current.id, language: language)
                .sorted { ($0.IsHashMatch == true ? 1 : 0, $0.DownloadCount ?? 0) > ($1.IsHashMatch == true ? 1 : 0, $1.DownloadCount ?? 0) }
            guard !Task.isCancelled, run == heavy.loadID, language == subtitleLanguage else { return }
            foundSubtitles = results
        } catch {
            guard !Task.isCancelled, run == heavy.loadID, language == subtitleLanguage else { return }
            foundSubtitles = []
            if !Task.isCancelled { subtitleNotice = FriendlyError.message(error) }
        }
    }
    /// Saved on the server, then (once Jellyfin lists it with the video) added here and turned on.
    private func download(_ found: JellyfinClient.RemoteSubtitle, run: UUID) async {
        guard run == heavy.loadID, downloadingSubtitle == nil, openedID == current.id else { return }
        let playback = current, user = userID, decoder = usesMPV
        func active() -> Bool {
            !Task.isCancelled && run == heavy.loadID && current.id == playback.id && usesMPV == decoder
        }
        downloadingSubtitle = found.Id; subtitleNotice = nil
        defer { if run == heavy.loadID { downloadingSubtitle = nil } }
        let client = current.client, id = current.id
        do {
            try await client.downloadSubtitle(id, subtitle: found.Id)
        } catch {
            guard active() else { return }
            subtitleNotice = FriendlyError.message(error)
            return
        }
        for _ in 0..<8 {
            try? await Task.sleep(for: .seconds(1))
            guard active() else { return }
            let info = try? await client.playerInfo(id, user: user)
            guard active() else { return }
            let files = Self.subtitleStreams(info, source: playback.source, item: id, client: client)
            if let fresh = files.first(where: { !knownSubtitles.contains($0.index) }) {
                knownSubtitles = Set(files.map { $0.index })
                if usesMPV {
                    mpv.addSubtitle(fresh.track.url, name: fresh.track.name, language: fresh.track.language)
                    if let language = fresh.track.language { remember("subtitleLanguage", language) }
                } else if let added = engine?.addExternalSubtitleTrack(fresh.track) {
                    engine?.selectSubtitleTrack(index: added.id)
                    if let language = added.language { remember("subtitleLanguage", language) }
                }
                closePanel()
                show("Subtitles added")
                return
            }
        }
        guard active() else { return }
        subtitleNotice = "Saved on the server. It shows next time you open the video."
    }

    /// −0.1 s, the delay (a tap puts it back to 0), +0.1 s.
    private func delayControl(_ title: String, value: Double, step: Double = 0.1, set: @escaping (Double) -> Void) -> some View {
        // Kept to the step's own precision (0.05 s steps to hundredths).
        let places = step < 0.1 ? 100.0 : 10.0
        let format = step < 0.1 ? "%+.2fs" : "%+.1fs"
        return HStack(spacing: 8) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            delayStep("minus", label: title + " earlier") { set(max(-15, ((value - step) * places).rounded() / places)) }
            Button { set(0) } label: {
                Text(value == 0 ? "0.0s" : String(format: format, value)).font(.system(size: 13, weight: .bold)).monospacedDigit()
                    .foregroundStyle(.white).frame(minWidth: 58, minHeight: 30)
            }.buttonStyle(.plain)
            delayStep("plus", label: title + " later") { set(min(15, ((value + step) * places).rounded() / places)) }
        }
    }
    /// The subtitle delay's step and memory (Settings → Subtitles → Timing).
    private static var delayStep: Double {
        let step = UserDefaults.standard.double(forKey: JellySubtitlePrefs.delayStepKey)
        return step > 0 ? step : 0.1
    }
    private static var remembersDelay: Bool {
        UserDefaults.standard.object(forKey: JellySubtitlePrefs.rememberDelayKey) as? Bool ?? true
    }
    private static func delayKey(_ show: String) -> String { "jellyspace.subtitleDelay." + show }
    /// Sets the subtitle delay, kept for this show when Settings says to.
    private func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = seconds
        engineSubtitleDelay(seconds)
        if Self.remembersDelay, let show = current.item.SeriesId { UserDefaults.standard.set(seconds, forKey: Self.delayKey(show)) }
    }
    /// The subtitles' size, here as in Settings (and kept there): a slider from half to double.
    private var subtitleSizeControl: some View {
        let size = Binding<Double>(get: { subtitleLook.size }, set: { value in
            subtitleLook.size = value
            UserDefaults.standard.set(value, forKey: JellyPrefs.subtitleSizeKey)
            if usesMPV { mpv.setSubtitleLook(subtitleLook) }
        })
        return HStack(spacing: 10) {
            Text("Subtitle size").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Slider(value: size, in: 0.5...2, step: 0.05).tint(.white)
                .accessibilityLabel("Subtitle size").accessibilityValue("\(Int((subtitleLook.size * 100).rounded())) percent")
            Text("\(Int((subtitleLook.size * 100).rounded()))%").font(.system(size: 13, weight: .bold)).monospacedDigit()
                .foregroundStyle(.white).frame(minWidth: 44, alignment: .trailing)
        }
    }
    /// How high the subtitles sit, here as in Settings (and kept there): from the bottom up to a
    /// quarter of the screen.
    private var subtitlePositionControl: some View {
        let raise = Binding<Double>(get: { subtitleLook.raise }, set: { value in
            subtitleLook.raise = value
            UserDefaults.standard.set(value, forKey: JellyPrefs.subtitleRaiseKey)
            if usesMPV { mpv.setSubtitleLook(subtitleLook) }
        })
        return HStack(spacing: 10) {
            Text("Subtitle position").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Slider(value: raise, in: 0...0.25, step: 0.01).tint(.white)
                .accessibilityLabel("Subtitle position").accessibilityValue("\(Int((subtitleLook.raise * 100).rounded())) percent up")
            Text("\(Int((subtitleLook.raise * 100).rounded()))%").font(.system(size: 13, weight: .bold)).monospacedDigit()
                .foregroundStyle(.white).frame(minWidth: 44, alignment: .trailing)
        }.accessibilityIdentifier("jellyspace-subtitle-position")
    }
    /// Translate: Off, or the language the subtitles are translated into as they play, on the phone.
    private var translateControl: some View {
        HStack(spacing: 10) {
            Text("Translate").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Spacer(minLength: 8)
            // Its own view, drawn again only when the language or the list changes (see JellyTranslateMenu).
            JellyTranslateMenu(target: translator.target, targetName: translator.targetName, choices: translator.choices) { [translator] code in
                translator.setTarget(code)
            }
            .steady()
        }
        .task { await translator.loadChoices() }
    }
    private func delayStep(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 36, height: 30).background(Color.white.opacity(0.15), in: Capsule()).frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }

    /// The chapters as pictures; the one playing outlined, a tap jumps there.
    private var chaptersContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Chapters").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
                Spacer(minLength: 12)
                Button { closePanel() } label: {
                    Text("Close").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 34).background(.white.opacity(0.15), in: Capsule())
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Close chapters")
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                            let start = Double(chapter.StartPositionTicks) / 10_000_000
                            let here = index == currentChapter
                            Button { touched(); Task { await seek(start) }; closePanel() } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ZStack {
                                        Rectangle().fill(.white.opacity(0.1))
                                        JellyImage(url: chapter.ImageTag.flatMap { JellyfinClient.imageURL(base: current.client.base, item: current.id, type: "Chapter/\(index)", tag: $0, width: 400) })
                                    }
                                    .frame(width: 176, height: 99).clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(here ? Self.red : .clear, lineWidth: 2.5))
                                    Text(chapter.Name ?? "Chapter \(index + 1)").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).shelfNameLines()
                                    Text(Self.clock(start)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
                                }.frame(width: 176, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).id(index)
                        }
                    }
                }.scrollIndicators(.hidden).onAppear { reader.scrollTo(currentChapter, anchor: .center) }
            }
        }
    }

    /// The season's episodes: the one playing marked, a tap plays another.
    /// Episodes: opens on the season playing, scrolled to this episode; the show's seasons load behind.
    private func openEpisodes() {
        panelSeasonID = current.item.SeasonId
        panelEpisodes = season
        withAnimation { panel = .episodes }
        // The season playing hadn't loaded (or has no id): fetched here.
        if season.isEmpty, let seasonID = current.item.SeasonId {
            let client = current.client, user = userID
            panelLoading = true
            Task {
                let found = ((try? await client.children(of: seasonID, user: user)) ?? []).filter { $0.kind == "Episode" }
                if panelSeasonID == seasonID { panelEpisodes = found }
                panelLoading = false
            }
        }
        guard panelSeasons.isEmpty, let series = current.item.SeriesId else { return }
        let client = current.client, user = userID
        Task {
            // Specials (season 0) last, as on the show's page.
            panelSeasons = ((try? await client.seasons(of: series, user: user)) ?? []).sorted {
                ($0.IndexNumber.map { $0 == 0 ? Int.max : $0 } ?? Int.max - 1) < ($1.IndexNumber.map { $0 == 0 ? Int.max : $0 } ?? Int.max - 1)
            }
        }
    }
    private func pickPanelSeason(_ id: String) {
        guard id != panelSeasonID, let series = current.item.SeriesId else { return }
        panelSeasonID = id
        panelEpisodes = []
        panelLoading = true
        let client = current.client, user = userID
        Task {
            let found = (try? await client.episodes(of: series, season: id, user: user)) ?? []
            // A season picked meanwhile wins.
            guard panelSeasonID == id else { return }
            panelEpisodes = found
            panelLoading = false
        }
    }
    private func closePanel() {
        withAnimation { panel = nil }
        scheduleHide()
    }
    /// The Episodes panel, as Netflix has it: the season (a menu when there are more) and how many are
    /// left, then the episodes as cards you scroll sideways, the playing one outlined.
    private var episodesPanel: some View {
        let client = current.client
        let shown = panelEpisodes
        let left = shown.filter { $0.UserData?.Played != true }.count
        let compact = verticalSizeClass == .compact
        let side: CGFloat = compact ? 28 : 16
        let seasonName = panelSeasons.first { $0.Id == panelSeasonID }?.Name
            ?? current.item.ParentIndexNumber.map { "Season \($0)" } ?? "Episodes"
        return ZStack(alignment: .top) {
            Color.black.opacity(0.9).ignoresSafeArea().onTapGesture { closePanel() }
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    if panelSeasons.count > 1 {
                        JellySeasonMenu(seasons: panelSeasons.map { JellySeasonChoice(id: $0.Id, name: $0.Name ?? "Season") },
                                        selected: panelSeasonID ?? "", title: seasonName) { pickPanelSeason($0) }
                            .steady()
                    } else {
                        Text(seasonName).font(.system(size: 18, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                    }
                    if !shown.isEmpty {
                        Text(left == 0 ? "All watched" : left == shown.count ? shown.count.counted("episode", "episodes") : "\(shown.count) episodes · \(left) left")
                            .font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button { closePanel() } label: {
                        Image(systemName: "xmark").font(.system(size: 20, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Close episodes")
                }
                .padding(.horizontal, side)
                if shown.isEmpty {
                    Group {
                        if panelLoading { ProgressView().tint(.white) }
                        else { Text("No episodes here.").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7)) }
                    }.frame(maxWidth: .infinity).frame(height: 160)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 14) {
                                ForEach(shown, id: \.Id) { episodeCard($0, client: client, width: compact ? 220 : 200).id($0.Id) }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .contentMargins(.horizontal, side, for: .scrollContent)
                        // Room for the playing card's outline, which sits just outside the card (the
                        // scroll area clips at its edges, which cut the outline's top off).
                        .contentMargins(.vertical, 4, for: .scrollContent)
                        .onAppear { proxy.scrollTo(current.id, anchor: .center) }
                    }
                }
            }
            .padding(.top, 12)
        }
        .accessibilityIdentifier("jellyspace-episodes-panel")
    }
    /// One episode: its still (a play sign on it, a tick once watched, the red line as far as you've
    /// watched), "3. Name", its length or what's left, and its story in three lines.
    private func episodeCard(_ episode: JellyfinClient.Item, client: JellyfinClient, width: CGFloat) -> some View {
        let playingThis = episode.Id == current.id
        let watched = episode.UserData?.Played == true
        let minutes = episode.RunTimeTicks.map { Int($0 / 600_000_000) } ?? 0
        let percent = episode.UserData?.PlayedPercentage ?? 0
        let done = playingThis && duration > 0 ? time / duration : watched ? 1 : percent / 100
        var meta: [String] = minutes > 0 ? [DiaryDate.duration(minutes)] : []
        if playingThis, duration > 0 {
            meta.append(DiaryDate.duration(max(1, Int((duration - time) / 60))) + " left")
        } else if !watched, percent > 0, minutes > 0 {
            meta.append(DiaryDate.duration(max(1, Int(Double(minutes) * (1 - percent / 100)))) + " left")
        }
        let name = [episode.IndexNumber.map { "\($0)." }, episode.Name].compactMap { $0 }.joined(separator: " ")
        return Button {
            if playingThis { closePanel() } else { panel = nil; play(episode) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Color.white.opacity(0.08).frame(width: width, height: width * 9 / 16)
                    .overlay {
                        JellyImage(url: JellyfinClient.posterURL(base: client.base, item: episode.Id, tag: episode.ImageTags?["Primary"])
                                   ?? JellySpace.poster(episode, base: client.base))
                    }
                    .overlay {
                        if !watched || playingThis {
                            Image(systemName: "play.fill").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 38, height: 38).background(.black.opacity(0.5), in: Circle())
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if playingThis {
                            Text("Playing").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 6).frame(height: 18).background(Self.red, in: RoundedRectangle(cornerRadius: 3)).padding(6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if watched, !playingThis {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 20, height: 20).background(.black.opacity(0.6), in: Circle()).padding(6)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if done > 0 { Rectangle().fill(Self.red).frame(width: width * min(1, done), height: 3) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        if playingThis { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(.white, lineWidth: 2).padding(-4) }
                    }
                Text(name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).shelfNameLines().padding(.top, 8)
                if !meta.isEmpty {
                    Text(meta.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                }
                if let overview = episode.Overview.map(JellySpace.plainText), !overview.isEmpty {
                    Text(overview).font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)).lineLimit(3).multilineTextAlignment(.leading)
                }
            }
            .frame(width: width, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel((playingThis ? "Playing: " : "Play ") + name)
        .accessibilityIdentifier("jellyspace-panel-episode-" + episode.Id)
    }

    /// "English · AC3 5.1", "Japanese (Forced)", or the track's own name.
    /// The tracks by name, each one's own: a second "Spanish" is "Spanish 2".
    static func names(_ tracks: [TrackInfo], audio: Bool) -> [(id: Int, label: String)] {
        Array(zip(tracks.map(\.id), numbered(tracks.map { label($0, audio: audio) }))).map { (id: $0.0, label: $0.1) }
    }
    static func numbered(_ labels: [String]) -> [String] {
        var times: [String: Int] = [:]
        return labels.map { label in
            times[label, default: 0] += 1
            guard let time = times[label], time > 1 else { return label }
            // After the language: "Spanish 2 · SRT".
            var parts = label.components(separatedBy: " · ")
            parts[0] += " \(time)"
            return parts.joined(separator: " · ")
        }
    }
    /// A name without the website it came from: "English - MoviesMod.org" is "English". (It was on every
    /// subtitle, which then took two lines each.)
    static func withoutSites(_ name: String) -> String {
        guard name.contains(".") else { return name }
        var left = name
        for word in name.split(whereSeparator: { " []()|,:/·–".contains($0) }) {
            let parts = word.split(separator: ".")
            guard parts.count > 1, let end = parts.last?.lowercased(), siteEndings.contains(end),
                  parts.dropLast().allSatisfy({ part in part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && part.contains(where: \.isLetter) }) else { continue }
            left = left.replacingOccurrences(of: String(word), with: "")
        }
        guard left != name else { return name }
        for empty in ["https://", "http://", "[]", "()"] { left = left.replacingOccurrences(of: empty, with: "") }
        return left.split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–·,:|"))
    }
    private static let siteEndings: Set<String> = ["com", "org", "net", "info", "biz", "io", "co", "me", "tv", "cc", "to", "in", "ws", "xyz", "site", "online", "club", "mx", "lol", "vip", "pro", "link", "fun", "icu", "top", "app", "dev", "se", "ru", "is"]
    static func label(_ track: TrackInfo, audio: Bool) -> String {
        let language = track.language.flatMap { Locale.current.localizedString(forLanguageCode: $0) }, name = withoutSites(track.name)
        var parts = [language ?? (name.isEmpty ? "Track \(track.id)" : name)]
        if audio {
            parts.append([track.codec.uppercased(), track.channels > 0 ? Self.channels(track.channels) : nil].compactMap { $0 }.joined(separator: " "))
        } else if let language {
            parts.append(Self.rest(of: name, after: [language, track.language ?? ""]))
        }
        var text = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        if track.isForced { text += " (Forced)" }
        if track.isCommentary { text += " (Commentary)" }
        if audio, track.isVisualImpaired { text += " (Audio description)" }
        return text
    }
    /// What a subtitle's name says besides its language: "Spanish - SUBRIP - External" is "SUBRIP - External"
    /// and "ENG (srt)" is "SRT" (the menu said the language twice).
    static func rest(of name: String, after known: [String]) -> String {
        for word in known where !word.isEmpty && name.lowercased().hasPrefix(word.lowercased()) {
            let left = name.dropFirst(word.count)
            guard left.first?.isLetter != true else { continue }
            let rest = left.trimmingCharacters(in: CharacterSet(charactersIn: " -–·,:"))
            let bare = rest.hasPrefix("(") && rest.hasSuffix(")") ? String(rest.dropFirst().dropLast()) : rest
            return bare.count <= 4 ? bare.uppercased() : bare
        }
        return name
    }
    static func channels(_ count: Int) -> String {
        switch count { case 1: "Mono"; case 2: "Stereo"; case 6: "5.1"; case 8: "7.1"; default: "\(count)ch" }
    }
    static func speedName(_ rate: Float) -> String {
        rate == 1 ? "1x" : String(format: rate == rate.rounded() ? "%.0fx" : "%gx", rate)
    }

    /// Back or on: the round arrow with the seconds in it.
    private func transport(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button { stayUp(); action() } label: {
            Image(systemName: symbol).font(.system(size: 38, weight: .regular)).foregroundStyle(.white)
                .frame(width: 64, height: 64).background(.black.opacity(0.52), in: Circle()).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label)
    }
    /// Whether there's a video to move in. Not before it has opened: its length isn't known then, and a
    /// double tap as it loaded went to 0, so the place you were at was lost.
    private var canSkip: Bool { duration > 0 && openedID == current.id && heavy.loading == 0 && failure == nil }
    private func jump(_ seconds: Double) {
        touched()
        guard canSkip else { return }
        // From where the last one is going: quick ones add up, though the clock moves only as it lands.
        let target = min(max(0, (heavy.seekTarget ?? exactTime) + seconds), duration)
        Task { await seek(target) }
        scheduleHide()
    }
    private func seek(_ seconds: Double) async {
        guard failure == nil else { return }
        let back = duration <= 0 || seconds < duration - 5
        if countdown != nil, back { stopCountdown() }
        heavy.seeks += 1
        let mine = heavy.seeks
        heavy.seekTarget = seconds
        if usesMPV {
            mpv.seek(to: seconds)
            // mpv stays paused after its end: moved back from there, it plays on.
            if state == .ended, back { mpv.play() }
            updateSystem(position: seconds)
            // Its clock is there a moment later.
            Task { try? await Task.sleep(for: .milliseconds(400)); if heavy.seeks == mine { heavy.seekTarget = nil } }
            return
        }
        defer { if heavy.seeks == mine { heavy.seekTarget = nil } }
        guard let engine else { return }
        // AetherEngine's end is final (it takes no seek): moved back from there, the video opens again at
        // that place.
        if state == .ended {
            if back { reopen(at: seconds) }
            return
        }
        // Nor to the very end, where it would rest paused with nothing after it, and Play would start over:
        // the last second plays, and the end comes as it always does.
        _ = await engine.seek(to: Self.landing(seconds, of: duration))
    }
    /// An explicit transfer overrides the normal resume threshold, including the first second.
    nonisolated static func startPosition(_ seconds: Double?, transferred: Bool) -> Double? {
        guard let seconds, seconds.isFinite, seconds > (transferred ? 0 : 30) else { return nil }
        return seconds
    }

    /// Where a move lands on AetherEngine: never in the last second.
    static func landing(_ seconds: Double, of duration: Double) -> Double {
        duration > 2 ? min(seconds, duration - 1) : seconds
    }
    /// The video opened again in this player, from here (nil: as it opens by itself): after its end or a
    /// failure. What was found for it, and the audio and subtitles that were on, stay.
    private func reopen(at seconds: Double?) {
        handOver()
        if let seconds { switchAt = max(0, seconds) }
        if usesMPV { mpv.stop() }
        startRun += 1
    }
    /// From the beginning after the end: another viewing.
    private func resetCompletion() {
        completionID = UUID()
        writes = JellyPlaybackWrites()
        completing = false
        diaryAttempted = false
        retryCompletionAt = .distantPast
    }
    private func replay() {
        skipped = []
        if countdown != nil { stopCountdown() }
        if usesMPV {
            mpv.seek(to: 0)
            mpv.play()
            updateSystem(position: 0)
            // A last tick from the end may still come, and would count this one as watched at once.
            let id = current.id, run = completionID
            Task {
                try? await Task.sleep(for: .seconds(1))
                if current.id == id, completionID == run { resetCompletion() }
            }
        } else {
            resetCompletion()
            reopen(at: 0)
        }
    }
    /// Prefetch file details only. Another device may update the bookmark before the episode starts.
    private func prefetchNext() {
        guard let next = nextEpisode, prefetch?.id != next.Id else { return }
        let client = current.client, user = userID, id = next.Id
        Task {
            let fetched = JellyPrefetch(id: id, info: await Self.fileInfo(client, id: id, user: user, wanted: true))
            if nextEpisode?.Id == id { prefetch = fetched }
        }
    }
    nonisolated private static func fileInfo(_ client: JellyfinClient, id: String, user: String?, wanted: Bool) async -> JellyfinClient.PlayerInfo? {
        guard wanted else { return nil }
        return try? await client.playerInfo(id, user: user)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let whole = Int(seconds)
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// The progress bar: a thin line with a dot (both grow while you drag), the part already loaded in
/// a lighter band, small ticks at the chapters, and the credits in orange.
private struct JellyScrubber: View {
    /// Its own clock (the player's redraws only once a second).
    let clock: JellyPlayClock
    private var time: Double { clock.time }
    private var buffered: Double { clock.buffered }
    let duration: Double
    let marks: [Double]
    let stretches: [JellyStretch]
    let tint: Color
    var knob: Color = .white
    @Binding var scrub: Double?
    /// iOS took the touch before it was let go (a swipe home from the bar).
    var released: () -> Void = {}
    /// A finger is on the bar. SwiftUI puts this back however the drag goes away; a cancelled one has no
    /// end of its own, and the bar stayed where the finger had been, with the controls up for good.
    @GestureState private var touching = false
    @State private var committed = false
    let commit: (Double) -> Void

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width), total = max(duration, 1)
            let shown = scrub ?? time, dragging = scrub != nil
            let at = width * min(1, max(0, shown / total))
            // Until the video's length is known (while it loads) only the empty track: the stretches,
            // marks and buffer are in seconds and, measured against nothing, ran far past the screen.
            let known = duration > 0
            let part = { (seconds: Double) in min(1, max(0, seconds / total)) }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                if known {
                    Rectangle().fill(.white.opacity(0.38)).frame(width: width * part(buffered))
                    ForEach(stretches.indices, id: \.self) { index in
                        let stretch = stretches[index]
                        let from = part(stretch.range.lowerBound), to = max(from, part(stretch.range.upperBound))
                        Rectangle().fill(stretch.color.opacity(0.85))
                            .frame(width: max(2, width * (to - from)))
                            .offset(x: width * from)
                    }
                }
                Rectangle().fill(tint).frame(width: at)
                if known {
                    ForEach(marks.indices, id: \.self) { index in
                        Rectangle().fill(.black.opacity(0.6)).frame(width: 2).offset(x: width * part(marks[index]) - 1)
                    }
                }
            }
            .frame(width: width, height: dragging ? 8 : 4, alignment: .leading).clipShape(Capsule())
            .overlay(alignment: .leading) {
                Circle().fill(knob).frame(width: dragging ? 18 : 12, height: dragging ? 18 : 12).offset(x: at - (dragging ? 9 : 6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, touching, _ in touching = true }
                    .onChanged { drag in
                        guard duration > 0 else { return }
                        guard !JellyTouch.leftBar(drag.translation) else { scrub = nil; return }
                        scrub = min(max(0, drag.location.x / width), 1) * duration
                    }
                    .onEnded { drag in
                        // Left the bar: where the video was, as when iOS takes the touch.
                        guard duration > 0, !JellyTouch.leftBar(drag.translation) else { return }
                        let target = min(max(0, drag.location.x / width), 1) * duration
                        committed = true
                        scrub = target
                        commit(target)
                    }
            )
            .onChange(of: touching) { _, touching in
                if touching { committed = false; return }
                guard !committed else { return }
                scrub = nil
                released()
            }
            .animation(.easeOut(duration: 0.15), value: dragging)
        }
        .frame(height: 30)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(JellyPlayerView.clock(time))
        .accessibilityAdjustableAction { direction in
            if direction == .increment { commit(min(duration, time + 10)) } else if direction == .decrement { commit(max(0, time - 10)) }
        }
    }
}

/// A one-finger swipe as the touch layer reports it: where it started, which way it was going and
/// the area's size; then how far it has moved; then the end.
private enum JellyPan {
    case began(CGPoint, CGPoint, CGSize)
    case changed(CGPoint)
    case ended
    case cancelled
}

/// The player's touches, read by UIKit's recognizers (SwiftUI has no two-finger tap, and these sort
/// out taps, double taps, holds, swipes and pinches between them reliably).
private struct JellyGestureLayer: UIViewRepresentable {
    let tap: () -> Void
    let fingers: (_ down: Bool, _ at: TimeInterval) -> Void
    let doubleTap: (_ leftHalf: Bool) -> Void
    let twoFingerTap: () -> Void
    let hold: (_ began: Bool) -> Void
    let pan: (JellyPan) -> Void
    let pinch: (_ scale: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> JellyTouchView {
        let view = JellyTouchView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let coordinator = context.coordinator
        view.watch.changed = { [weak coordinator] down, moment in coordinator?.layer.fingers(down, moment) }
        let double = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.doubleTapped(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        single.require(toFail: double)
        let twoFingers = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.twoFingerTapped))
        twoFingers.numberOfTouchesRequired = 2
        let press = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held(_:)))
        press.minimumPressDuration = 0.4
        press.allowableMovement = 24
        let swipe = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.panned(_:)))
        swipe.maximumNumberOfTouches = 1
        let squeeze = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.pinched(_:)))
        for recognizer in [double, single, twoFingers, press, swipe, squeeze] as [UIGestureRecognizer] {
            view.addGestureRecognizer(recognizer)
        }
        return view
    }
    func updateUIView(_ view: JellyTouchView, context: Context) { context.coordinator.layer = self }

    @MainActor final class Coordinator: NSObject {
        var layer: JellyGestureLayer
        init(_ layer: JellyGestureLayer) { self.layer = layer }
        @objc func tapped() { layer.tap() }
        @objc func doubleTapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view else { return }
            layer.doubleTap(gesture.location(in: view).x < view.bounds.midX)
        }
        @objc func twoFingerTapped() { layer.twoFingerTap() }
        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            switch gesture.state {
            case .began: layer.hold(true)
            case .ended, .cancelled, .failed: layer.hold(false)
            default: break
            }
        }
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                let now = gesture.location(in: view), moved = gesture.translation(in: view)
                layer.pan(.began(CGPoint(x: now.x - moved.x, y: now.y - moved.y), gesture.velocity(in: view), view.bounds.size))
            case .changed: layer.pan(.changed(gesture.translation(in: view)))
            case .ended: layer.pan(.ended)
            case .cancelled, .failed: layer.pan(.cancelled)
            default: break
            }
        }
        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .ended { layer.pinch(gesture.scale) }
        }
    }
}

/// A double tap's sign: three small solid arrows, no backing, lighting up one after another in the
/// direction of the jump (80 ms apart), then fading out in the same order, all within 0.9 s.
private struct JellySeekArrows: View {
    let forward: Bool
    /// The tap it belongs to: a new one starts the run again.
    let tap: Int
    @State private var start = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(start)
            HStack(spacing: 1) {
                ForEach(0..<3, id: \.self) { slot in
                    // The first to light is the one the jump starts from.
                    let order = forward ? slot : 2 - slot
                    Image(systemName: forward ? "arrowtriangle.forward.fill" : "arrowtriangle.backward.fill")
                        .font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                        .opacity(reduceMotion ? (elapsed < 0.7 ? 1 : 0) : Self.opacity(elapsed, order: order))
                }
            }
            .shadow(color: .black.opacity(0.45), radius: 4)
        }
        .onChange(of: tap) { _, _ in start = .now }
        .accessibilityHidden(true)
    }
    /// In over 60 ms, 80 ms after the one before; out over 180 ms, from 0.42 s, in the same order.
    static func opacity(_ elapsed: Double, order: Int) -> Double {
        let appear = Double(order) * 0.08, fade = 0.42 + Double(order) * 0.1
        if elapsed < appear { return 0 }
        if elapsed < appear + 0.06 { return (elapsed - appear) / 0.06 }
        if elapsed < fade { return 1 }
        return max(0, 1 - (elapsed - fade) / 0.18)
    }
}

/// An intro, recap or credits stretch on the bar, in its colour.
struct JellyStretch {
    let range: ClosedRange<Double>
    let color: Color
}

/// The time now, at the top middle of the player (12 or 24 hour, as the phone is set).
private struct JellyClock: View {
    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(context.date, format: .dateTime.hour().minute())
                .font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
                .lineLimit(1).fixedSize()
        }
        .accessibilityIdentifier("jellyspace-clock")
    }
}

/// The phone's battery, by the player's top buttons.
private struct JellyBattery: View {
    @State private var level = UIDevice.current.batteryLevel
    @State private var charging = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    var body: some View {
        Group {
            if level >= 0 {
                JellyBatteryGlyph(level: CGFloat(level), fill: fill)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Battery \(Int((level * 100).rounded())) percent" + (charging ? ", charging" : ""))
            } else {
                // Until monitoring is on, iOS reports the level as unknown (-1). Something has to be
                // here for onAppear to run and turn it on: with nothing, it never appeared, never
                // turned monitoring on, and the battery never showed.
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .onAppear { UIDevice.current.isBatteryMonitoringEnabled = true; read() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in read() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in read() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in read() }
    }
    /// As the status bar colours it: green charging, yellow in Low Power Mode, red at 20% or less, else white.
    private var fill: Color {
        if charging { return Color(red: 0.2, green: 0.78, blue: 0.35) }
        if lowPower { return Color(red: 1, green: 0.8, blue: 0) }
        if level <= 0.2 { return Color(red: 1, green: 0.23, blue: 0.19) }
        return .white
    }
    private func read() {
        level = UIDevice.current.batteryLevel
        charging = [.charging, .full].contains(UIDevice.current.batteryState)
        lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

/// The status bar's battery: the number inside a battery filled to the level, dark over the fill
/// and light over the rest, with the terminal nub.
private struct JellyBatteryGlyph: View {
    let level: CGFloat
    let fill: Color
    private static let size = CGSize(width: 31, height: 15)
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        let filled = Self.size.width * min(1, max(0.06, level))
        let number = Text("\(Int((level * 100).rounded()))").font(.system(size: 11.5, weight: .bold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.7).frame(width: Self.size.width, height: Self.size.height)
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                shape.fill(.white.opacity(0.32))
                number.foregroundStyle(.white)
                ZStack(alignment: .leading) {
                    Rectangle().fill(fill)
                    number.foregroundStyle(.black.opacity(0.85))
                }
                .mask(alignment: .leading) { Rectangle().frame(width: filled) }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(shape)
            RoundedRectangle(cornerRadius: 1, style: .continuous).fill(level >= 1 ? fill : .white.opacity(0.32))
                .frame(width: 2, height: 5)
        }
        .fixedSize()
    }
}

/// The system's AirPlay button.
/// AirPlay and Cast at the top of the player, each unless turned off (Settings → JellySpace → Playback).
/// A view of their own, so the settings don't add to the player view's size.
private struct JellyTVButtons: View {
    /// AirPlay can take this picture now.
    let airPlay: Bool
    @AppStorage(JellyPrefs.castButtonKey) private var castButton = true
    @AppStorage(JellyPrefs.airPlayButtonKey) private var airPlayButton = true

    var body: some View {
        if airPlay, airPlayButton {
            JellyAirPlayButton().frame(width: 44, height: 44).accessibilityIdentifier("jellyspace-airplay")
        }
        if castButton {
            JellyCastButton().frame(width: 44, height: 44).accessibilityIdentifier("jellyspace-cast")
        }
    }
}

private struct JellyAirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .systemBlue
        picker.prioritizesVideoDevices = true
        return picker
    }
    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

/// The clock the subtitles follow (the engine's picture time), apart from the player's so its ticks
/// redraw only the subtitles.
@MainActor @Observable final class JellySubtitleClock {
    var time: Double = 0
}

/// One shared copy of the player, for its menus' actions (see JellyPlayerView.menuActions).
@MainActor fileprivate final class JellyPlayerRef {
    let view: JellyPlayerView
    init(_ view: JellyPlayerView) { self.view = view }
}

/// The player's larger values (see JellyPlayerView.heavy).
@MainActor @Observable fileprivate final class JellyPlayerStore {
    var current: JellyPlayback
    @ObservationIgnored var loadID = UUID()
    @ObservationIgnored var openingPosition: Double?
    @ObservationIgnored var keepPaused = false
    /// A finger is on the screen (JellyFingerWatch).
    @ObservationIgnored var fingerDown = false
    /// When the last finger landed, the one Lock last took, and when the screen was last locked or unlocked.
    @ObservationIgnored var touchedAt: TimeInterval?
    @ObservationIgnored private var turnTouch: TimeInterval?
    @ObservationIgnored private var lockTurned: TimeInterval?
    /// Whether this press may lock or unlock (JellyTouch.lockGap).
    func turnLock() -> Bool {
        let moment = JellyTouch.moment(touch: touchedAt, used: turnTouch, now: ProcessInfo.processInfo.systemUptime)
        turnTouch = touchedAt
        guard JellyTouch.mayTurn(lockTurned, at: moment) else { return false }
        lockTurned = moment
        return true
    }
    /// You locked the way up yourself: a picture's shape no longer turns it.
    @ObservationIgnored var rotationHeld = false
    /// A download that reached its end while it plays here.
    @ObservationIgnored var finishedDownload: (id: String, place: String)?
    @ObservationIgnored var recovering = false
    @ObservationIgnored var reopenedAfterLoss = false
    var subtitleLook = JellySubtitleLook.current
    var ratingInfo: JellyRatingInfo?
    var stillWatching: JellyfinClient.Item?
    var following: JellyfinClient.Item?
    var loadedInfo: (id: String, info: JellyfinClient.PlayerInfo?)?
    var carriedTracks: (audio: String?, subtitle: String?, subtitleName: String)?
    var prefetch: JellyPrefetch?
    var trickplay: (info: JellyfinClient.PlayerInfo.TrickplayInfo, source: String)?
    var sheet: (index: Int, image: UIImage)?
    var openMenus: JellyMenuState?
    /// How the bottom row is drawn: what fits.
    var rowForm = JellyRowForm.wide
    @ObservationIgnored var rowNeeds: [JellyRowForm: CGFloat] = [:]
    @ObservationIgnored var rowSpace: CGFloat = 0
    /// Where AetherEngine holds an episode's last picture while the next one loads.
    let outgoingStill = AetherStillView(frame: .zero)
    /// A held picture waits for the next episode's first frame (seen reset by its load first).
    @ObservationIgnored var stillAwaitsNext = false
    /// As the player closes sideways: whether its picture is held (nil until it's known).
    @ObservationIgnored var leavingHeld: Bool?
    @ObservationIgnored var stillSawReset = false
    /// Seek previews from AetherEngine: the newest point waiting to be read, the read in hand, and
    /// where the picture on screen is from.
    @ObservationIgnored var previewWanted: Double?
    @ObservationIgnored var previewReading: Task<Void, Never>?
    @ObservationIgnored var previewShownAt: Double?
    /// Single frames read straight from the file (a point nothing has reached yet), for this video.
    @ObservationIgnored var previewExtractor: FrameExtractor?
    @ObservationIgnored var previewExtractorURL: URL?
    /// This video moved to the other engine by itself, because its own couldn't play it (the next one
    /// isn't, for that).
    @ObservationIgnored var movedItself = false
    /// The video that last happened to: once each.
    @ObservationIgnored var movedFor: String?
    /// The load AetherEngine is on (0: none): its failure is the load's to say, not the player's.
    @ObservationIgnored var loading = 0
    @ObservationIgnored private var loads = 0
    func beganLoad() -> Int { loads += 1; loading = loads; return loads }
    func endedLoad(_ load: Int) { if loading == load { loading = 0 } }
    /// The video whose skip stretches, chapters, thumbnails and next episode have all been read.
    @ObservationIgnored var detailsFor: String?
    /// Where a seek on its way is going, and how many there have been.
    @ObservationIgnored var seekTarget: Double?
    @ObservationIgnored var seeks = 0
    /// AetherEngine is opening a video again that it let go of in the background.
    @ObservationIgnored var restoring = false
    /// Your own brightness is back while you're out of the app.
    @ObservationIgnored var dimmedAway = false
    /// The phone's volume as last heard of.
    @ObservationIgnored var volumeSeen: Float?
    /// What the volume bar shows, and when a finger last set it.
    var volumeLevel = 0.5
    @ObservationIgnored var volumeSetAt: ContinuousClock.Instant?
    var volumeDragged: Bool { volumeSetAt.map { $0.duration(to: .now) < .milliseconds(300) } ?? false }
    @ObservationIgnored var volumeSettling: Task<Void, Never>?
    /// mpv's lock-screen card and buttons, calls, headphones and the screen kept on.
    let system = JellyMPVSystem()
    /// AI motion and HDR boost, and the glow around the picture.
    let enhancer = JellyEnhancer()
    let glow = JellyGlow()
    /// The second subtitles: the track showing, its lines, and the language kept for the next episode
    /// (nil: not chosen yet, as remembered).
    var secondSubtitle: Int?
    var secondCues: [SubtitleCue] = []
    @ObservationIgnored var secondKey: String?
    @ObservationIgnored var secondPicked = false
    /// The rating card at the end, and the video it was shown for (once each).
    var endCard: JellyEndCard.Subject?
    @ObservationIgnored var endCardFor: String?
    /// The show's ids, for rating it after a season's last episode.
    /// Made smaller by the server now, the quality picked in this player, and the sound picked with it.
    var transcode: JellyPlayerView.Transcode?
    @ObservationIgnored var quality: JellyQuality?
    @ObservationIgnored var transcodeAudio: Int?
    @ObservationIgnored var showIDs: (id: String, ids: [String: String]?)?
    /// Picking a subtitle file in Files.
    var pickingFile = false
    init(current: JellyPlayback) {
        self.current = current
        if let plan = current.tracks { carriedTracks = (plan.audio, plan.subtitle, plan.subtitleName) }
    }
}

/// Time asked of iOS to finish something with the app away, given back when it's done or iOS wants it.
@MainActor private final class JellyBackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.end()
            }
        }
    }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The next episode's details, fetched ahead during Up Next.
private struct JellyPrefetch {
    let id: String
    let info: JellyfinClient.PlayerInfo?
}

/// The progress bar's clock (see the player's tick).
@MainActor @Observable final class JellyPlayClock {
    var time: Double = 0
    /// How far the video has loaded, in seconds.
    var buffered: Double = 0
}

/// A menu's button, drawn again only when its == says it changed. `.equatable()` alone doesn't hold in
/// the first seconds after a launch: SwiftUI doesn't ask == yet, so every tick of the video rebuilt an
/// open menu and sent it back to its top. What's drawn here comes from one object that stays the same.
@MainActor @Observable fileprivate final class SteadyMenuBox<Menu: View & Equatable> {
    var menu: Menu
    init(_ menu: Menu) { self.menu = menu }
}
private struct SteadyMenuContent<Menu: View & Equatable>: View {
    let box: SteadyMenuBox<Menu>
    var body: some View { box.menu }
}
struct SteadyMenu<Menu: View & Equatable>: View {
    private let menu: Menu
    @State private var box: SteadyMenuBox<Menu>
    init(_ menu: Menu) { self.menu = menu; _box = State(initialValue: SteadyMenuBox(menu)) }
    var body: some View {
        SteadyMenuContent(box: box).onChange(of: menu) { _, new in if box.menu != new { box.menu = new } }
    }
}
extension View where Self: Equatable {
    func steady() -> SteadyMenu<Self> { SteadyMenu(self) }
}

/// Translate's language menu, apart from the player: it's drawn again only when the language or the
/// list changes. iOS greys out an open menu's items and drops their taps when the button behind it
/// is rebuilt, and the player redraws as the video plays (Streamyfin keeps its menus apart the same
/// way).
private struct JellyTranslateMenu: View, Equatable {
    let target: String
    let targetName: String
    let choices: [JellyTranslator.Choice]
    let choose: @MainActor (String) -> Void

    nonisolated static func == (lhs: JellyTranslateMenu, rhs: JellyTranslateMenu) -> Bool {
        lhs.target == rhs.target && lhs.targetName == rhs.targetName && lhs.choices == rhs.choices
    }

    var body: some View {
        Menu {
            Picker("Translate subtitles", selection: Binding(get: { target }, set: { choose($0) })) {
                Text("Off").tag("")
                ForEach(choices) { choice in Text(choice.name).tag(choice.id) }
            }
        } label: {
            Label(targetName, systemImage: "translate").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 14).frame(height: 36).background(.white.opacity(0.15), in: Capsule()).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Translate subtitles").accessibilityValue(targetName)
        .accessibilityIdentifier("jellyspace-translate-subtitles")
    }
}

/// The time left (or the length) beside the bar, on the bar's clock.
private struct JellyTimeLeft: View {
    let clock: JellyPlayClock
    let duration: Double
    let scrub: Double?
    let total: Bool

    var body: some View {
        // The time left with a minus, as players show it; the length plain.
        Text(total ? JellyPlayerView.clock(duration) : "-" + JellyPlayerView.clock(max(0, duration - (scrub ?? clock.time))))
            .font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(.white)
            .frame(minHeight: 30).contentShape(Rectangle())
    }
}

/// Where you are in the video (or where the bar is being dragged to), at the bar's left. A view of
/// its own, so the clock ticking redraws just this.
private struct JellyTimeElapsed: View {
    let clock: JellyPlayClock
    let scrub: Double?
    var body: some View {
        Text(JellyPlayerView.clock(max(0, scrub ?? clock.time)))
            .font(.system(size: 14, weight: .medium)).monospacedDigit().foregroundStyle(.white)
            .frame(minHeight: 30)
            .accessibilityLabel("Position")
    }
}

/// The subtitles on screen now: follows the subtitle clock and hands the lines showing to the
/// canvas, which is drawn again only when they change (not ten times a second).
private struct JellySubtitles: View {
    let cues: [SubtitleCue]
    let clock: JellySubtitleClock
    let delay: Double
    var look = JellySubtitleLook()
    var insets = EdgeInsets()
    var fill = JellyFill.fit
    var videoPixels = CGSize.zero
    var pixelAspect: CGFloat = 1
    var originalSize = CGSize.zero
    var sheet: JellyASSSheet? = nil
    var lift: CGFloat = 0
    /// Translated lines by their original text, while translating (they show as plain text).
    var translated: [String: String]? = nil

    var body: some View {
        let time = clock.time - delay
        let now = cues.filter { $0.startTime <= time && time < $0.endTime }
        var swap: [String: String] = [:]
        if let translated {
            for cue in now {
                if let text = cue.text.map(JellyPlainLines.plain) ?? JellyPlainLines.readText(cue, look: look), let done = translated[text] { swap[text] = done }
            }
        }
        return JellySubtitleCanvas(now: now, look: look, insets: insets, fill: fill, videoPixels: videoPixels,
                                   pixelAspect: pixelAspect, originalSize: originalSize, sheet: translated == nil ? sheet : nil, lift: lift, replace: swap)
            .equatable()
    }
}

/// The subtitles showing: text cues at the bottom (styled ones where their script puts them),
/// picture cues (PGS, DVD) where the file places them on its canvas.
private struct JellySubtitleCanvas: View, Equatable {
    let now: [SubtitleCue]
    /// The look from Settings → JellySpace → Subtitles (size, font, colours, edge, box, height).
    var look = JellySubtitleLook()
    var insets = EdgeInsets()
    var fill = JellyFill.fit
    /// The video's coded size in pixels (what a picture cue's canvas maps onto).
    var videoPixels = CGSize.zero
    /// How much wider than its pixels the video is shown (a DVD's aren't square).
    var pixelAspect: CGFloat = 1
    var originalSize = CGSize.zero
    /// Styled (ASS) subtitles' sheet; nil draws them as plain text.
    var sheet: JellyASSSheet? = nil
    /// The room the controls take while they show.
    var lift: CGFloat = 0
    /// Lines shown translated: the translation by the original text.
    var replace: [String: String] = [:]

    nonisolated static func == (lhs: JellySubtitleCanvas, rhs: JellySubtitleCanvas) -> Bool {
        // Whole cues: a picture cue comes again, same id, once its words are read.
        lhs.now == rhs.now && lhs.look == rhs.look && lhs.insets == rhs.insets && lhs.fill == rhs.fill
            && lhs.videoPixels == rhs.videoPixels && lhs.pixelAspect == rhs.pixelAspect && lhs.originalSize == rhs.originalSize && lhs.lift == rhs.lift && lhs.sheet == rhs.sheet
            && lhs.replace == rhs.replace
    }

    var body: some View {
        GeometryReader { proxy in
            let up = proxy.size.height * look.raise + (look.lift ? lift : 0)
            let safe = CGRect(x: insets.leading + 8, y: insets.top + 8, width: proxy.size.width - insets.leading - insets.trailing - 16,
                              height: max(0, proxy.size.height - insets.top - insets.bottom - 16 - up))
            ZStack {
                ForEach(now) { cue in
                    // (Read as text only where plain lines are drawn: never with a styled sheet up.)
                    if case .image(let picture) = cue.body, sheet != nil || JellyPlainLines.readText(cue, look: look) == nil {
                        let frame = Self.keep(Self.place(picture, in: proxy.size, fill: fill, videoPixels: videoPixels, originalSize: originalSize), inside: safe)
                        Image(decorative: picture.cgImage, scale: 1).resizable()
                            .frame(width: frame.width, height: frame.height).position(x: frame.midX, y: frame.midY)
                    }
                }
                if let sheet {
                    let events = now.compactMap { cue -> String? in
                        if case .image = cue.body { return nil }
                        return cue.text
                    }
                    if !events.isEmpty {
                        JellyASSLayer(events: events, sheet: sheet, size: proxy.size, safe: safe, fill: fill, originalSize: originalSize,
                                      video: CGSize(width: videoPixels.width * pixelAspect, height: videoPixels.height),
                                      userScale: look.styledSize ? look.size : 1)
                    }
                }
                let points = max(12, JellySubtitleLook.points(screenHeight: proxy.size.height, size: look.size))
                let blocks = sheet != nil ? [] : JellyPlainLines.blocks(JellyPlainLines.lines(now, replace: replace, look: look, points: points))
                let low: CGFloat = max(proxy.size.height * 0.07, insets.bottom + 12) + up
                // At the top, clear of the title while the controls show.
                let high: CGFloat = max(proxy.size.height * 0.07, insets.top + 12) + (look.lift && lift > 0 ? 44 : 0)
                ForEach(blocks, id: \.alignment) { block in
                    JellyPlainSubtitle(text: block.text, look: look, points: points, styled: block.styled)
                        .padding(.leading, max(40, insets.leading + 16)).padding(.trailing, max(40, insets.trailing + 16))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: JellyASSLayer.anchor(block.alignment))
                        .padding(.bottom, block.alignment <= 3 ? low : 0)
                        .padding(.top, block.alignment >= 7 ? high : 0)
                }
            }
        }
    }
    /// A picture cue's rectangle on screen. Its position is a fraction (0 to 1) of its canvas (the
    /// disc's, say 1920x1080); the canvas lies across the video's full width, centred up and down (a
    /// cropped rip's canvas is taller than the video), and the video is shown fitted, filled or at its
    /// own size. AetherEngine's own compositor maps it the same way.
    static func place(_ picture: SubtitleImage, in size: CGSize, fill: JellyFill, videoPixels: CGSize, originalSize: CGSize) -> CGRect {
        let canvas = picture.canvasSize.width > 0 && picture.canvasSize.height > 0 ? picture.canvasSize : videoPixels
        let video = videoPixels.width > 0 && videoPixels.height > 0 ? videoPixels : canvas
        guard video.width > 0, video.height > 0, canvas.width > 0, canvas.height > 0 else { return .zero }
        // The picture as it is shown.
        let shown: CGSize
        switch fill {
        case .fit, .fill:
            let scale = fill == .fit ? min(size.width / video.width, size.height / video.height) : max(size.width / video.width, size.height / video.height)
            shown = CGSize(width: video.width * scale, height: video.height * scale)
        case .original:
            shown = originalSize.width > 0 && originalSize.height > 0 ? originalSize
                : CGSize(width: video.width * min(size.width / video.width, size.height / video.height), height: video.height * min(size.width / video.width, size.height / video.height))
        }
        let frame = CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height)
        let scale = frame.width / canvas.width
        let spot = picture.position
        return CGRect(x: frame.minX + spot.minX * canvas.width * scale,
                      y: frame.midY + (spot.minY * canvas.height - canvas.height / 2) * scale,
                      width: spot.width * canvas.width * scale,
                      height: spot.height * canvas.height * scale)
    }
    /// Moved (and if need be shrunk) to lie within the screen's safe area: never cut off by the edges,
    /// the camera or a zoomed picture.
    static func keep(_ rect: CGRect, inside safe: CGRect) -> CGRect {
        guard rect.width > 0, rect.height > 0, safe.width > 0, safe.height > 0 else { return rect }
        let shrink = min(1, safe.width / rect.width, safe.height / rect.height)
        var out = CGRect(x: rect.midX - rect.width * shrink / 2, y: rect.midY - rect.height * shrink / 2, width: rect.width * shrink, height: rect.height * shrink)
        out.origin.x = min(max(out.minX, safe.minX), safe.maxX - out.width)
        out.origin.y = min(max(out.minY, safe.minY), safe.maxY - out.height)
        return out
    }
}

/// The last episode's picture, which AetherEngine holds over the video while the next one loads.
private struct JellyStillSurface: UIViewRepresentable {
    let view: AetherStillView
    func makeUIView(context: Context) -> AetherStillView { view }
    func updateUIView(_ view: AetherStillView, context: Context) {}
}

/// The screen's brightness (put back when the player closes).
@MainActor enum JellyScreen {
    static var brightness: CGFloat {
        get { screen?.brightness ?? 0.5 }
        set { screen?.brightness = newValue }
    }
    /// How much brighter than its normal white the screen can go: at most, and at this moment.
    static var potentialHeadroom: CGFloat { screen?.potentialEDRHeadroom ?? 1 }
    static var headroom: CGFloat { screen?.currentEDRHeadroom ?? 1 }
    private static var screen: UIScreen? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }
}

/// The phone's volume, changed through a hidden system volume view (iOS has no other way to set it;
/// while that view is on screen the system's own volume badge stays away).
@MainActor final class JellyVolume {
    lazy var view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    var level: Float { slider?.value ?? AVAudioSession.sharedInstance().outputVolume }
    func set(_ value: Float) { slider?.value = value }
    private var slider: UISlider? { view.subviews.compactMap { $0 as? UISlider }.first }
}
private struct JellyVolumeView: UIViewRepresentable {
    let volume: JellyVolume
    func makeUIView(context: Context) -> MPVolumeView { volume.view }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// The Jellyfin user whose places and plays JellySpace keeps: the administrator (else the first
/// user), found once and remembered.
@MainActor enum JellyfinUser {
    private static let key = "jellyspace.userID"
    private static let serverKey = "jellyspace.userServer"
    /// Watch as this user (Settings → JellySpace, with the server's API key).
    static func choose(_ id: String, server: String) {
        UserDefaults.standard.set(id, forKey: key)
        UserDefaults.standard.set(server, forKey: serverKey)
    }
    static func cached(_ client: JellyfinClient) -> String? {
        if let other = JellyServers.shared.other(client.place) { return other.userID }
        if let signedIn = JellyAccount.userID { return signedIn }
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: serverKey) == client.place else { return nil }
        return defaults.string(forKey: key)
    }
    static func id(_ client: JellyfinClient) async -> String? {
        // A download from another of your servers: who's signed in there.
        if let other = JellyServers.shared.other(client.place) { return other.userID }
        // Signed in as a user: that user.
        if let signedIn = JellyAccount.userID { return signedIn }
        let defaults = UserDefaults.standard, server = client.place
        // Kept for one server: connecting another finds that server's user afresh.
        if let saved = defaults.string(forKey: key), !saved.isEmpty, defaults.string(forKey: serverKey) == server { return saved }
        guard let users = try? await client.users(), let user = users.first(where: { $0.Policy?.IsAdministrator == true }) ?? users.first else { return nil }
        guard !Task.isCancelled, let active = JellySpace.client, active.base == client.base, active.key == client.key else { return nil }
        if let selected = cached(client) { return selected }
        defaults.set(user.Id, forKey: key)
        defaults.set(server, forKey: serverKey)
        return user.Id
    }
}

/// Picture in Picture for whichever path AetherEngine plays on: its own player layer (native) or
/// the software path's sample-buffer source. Starts on its own when you leave the app mid-film.
@MainActor @Observable final class JellyPiP: NSObject, AVPictureInPictureControllerDelegate {
    @ObservationIgnored weak var engine: AetherEngine?
    /// mpv, while the video plays on it: its frames go through a sample-buffer layer too.
    @ObservationIgnored weak var mpv: JellyMPV?
    @ObservationIgnored private var controller: AVPictureInPictureController? { didSet { if available != (controller != nil) { available = controller != nil } } }
    private(set) var available = false
    /// The video is in the window.
    private(set) var active = false
    @ObservationIgnored private var feed: JellyMPVPiPFeed?

    /// What the controller was built for (the software source or the native layer), so the same one
    /// isn't built again: the engine republishes on every change, a track or setting included.
    @ObservationIgnored private var builtFor: ObjectIdentifier?

    /// mpv's picture (nil on its GPU output, which no window can take).
    func use(mpv: JellyMPV, layer: AVSampleBufferDisplayLayer?) {
        engine = nil
        guard let layer, AVPictureInPictureController.isPictureInPictureSupported() else { release(); self.mpv = mpv; return }
        if self.mpv === mpv, controller != nil, builtFor == ObjectIdentifier(layer) { return }
        release()
        self.mpv = mpv
        let feed = JellyMPVPiPFeed(mpv: mpv, layer: layer)
        self.feed = feed
        controller = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: feed))
        builtFor = ObjectIdentifier(layer)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }
    /// Played, paused, moved or its length came: the window's buttons and bar follow. A moment later: mpv says so
    /// just before it changes, and the window asked then was told how it was (▶ over a video that played, and "LIVE").
    func changed() {
        guard feed != nil else { return }
        Task { @MainActor [weak self] in self?.controller?.invalidatePlaybackState() }
    }
    /// The window counts on by itself from what it was last told: told again when that's off (a jump, another speed).
    func follow(_ time: Double) { if active, feed?.isOff(from: time) == true { changed() } }
    func rebuildIfNeeded() { if controller == nil { rebuild() } }
    func rebuild() {
        guard let engine, AVPictureInPictureController.isPictureInPictureSupported() else { release(); return }
        let target: AnyObject? = engine.softwarePiPSource ?? engine.nativePlayerLayer
        if let target, controller != nil, builtFor == ObjectIdentifier(target) { return }
        // The old controller goes first (its delegate off, its window closed when it isn't this one's).
        release()
        if let software = engine.softwarePiPSource {
            controller = software.makePictureInPictureController()
        } else if let layer = engine.nativePlayerLayer {
            controller = AVPictureInPictureController(contentSource: .init(playerLayer: layer))
        }
        builtFor = controller == nil ? nil : target.map(ObjectIdentifier.init)
        controller?.delegate = self
        controller?.canStartPictureInPictureAutomaticallyFromInline = true
    }
    private func release() {
        controller?.delegate = nil
        if controller?.isPictureInPictureActive == true { controller?.stopPictureInPicture() }
        controller = nil
        builtFor = nil
        feed = nil
        mpv?.inWindow = false
        mpv = nil
        active = false
    }
    func start() { controller?.startPictureInPicture() }

    // In the window, iOS draws the subtitles (the engine's own track); back in the app, the player's
    // own again, so they're never drawn twice (as Sodalite switches them).
    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            active = true
            engine?.pictureInPictureActive = true
            engine?.setNativeSubtitleRendering(true)
            // Opened by leaving the app, mpv's picture may be off already.
            mpv?.inWindow = true
            mpv?.showVideo(true)
            changed()
        }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        MainActor.assumeIsolated { stopped() }
    }
    /// It never opened: nothing is in the window.
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: any Error) {
        MainActor.assumeIsolated { stopped() }
    }
    /// Back to the app: the player is still there to go back into.
    nonisolated func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController,
                                                restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(true)
    }
    private func stopped() {
        active = false
        engine?.pictureInPictureActive = false
        engine?.setNativeSubtitleRendering(false)
        mpv?.leftWindow()
    }
}

/// Picture in Picture's questions about mpv's video, and its buttons.
@MainActor final class JellyMPVPiPFeed: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate {
    private weak var mpv: JellyMPV?
    private weak var layer: AVSampleBufferDisplayLayer?
    /// Where the video's 0 was on the layer's clock when the window last asked.
    private var start: Double?
    init(mpv: JellyMPV, layer: AVSampleBufferDisplayLayer) { self.mpv = mpv; self.layer = layer }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        MainActor.assumeIsolated { if playing { mpv?.play() } else { mpv?.pause() } }
    }
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        MainActor.assumeIsolated {
            guard let mpv, let layer, mpv.duration > 0 else { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
            let range = Self.range(now: CMTimebaseGetTime(layer.sampleBufferRenderer.timebase).seconds, time: mpv.time, duration: mpv.duration)
            start = range.start.seconds
            return range
        }
    }
    /// Whether the window's place, counted on from what it was told, isn't the video's any more. (Paused, it stands still.)
    func isOff(from time: Double) -> Bool {
        guard let start, let layer, mpv?.state == .playing else { return false }
        return Self.isOff(now: CMTimebaseGetTime(layer.sampleBufferRenderer.timebase).seconds, start: start, time: time)
    }
    static func isOff(now: Double, start: Double, time: Double) -> Bool { now.isFinite && abs(now - start - time) > 0.75 }
    /// The whole video on the layer's own clock, which needn't start at the video's 0.
    static func range(now: Double, time: Double, duration: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: (now.isFinite ? now : 0) - time, preferredTimescale: 600), duration: CMTime(seconds: duration, preferredTimescale: 600))
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool {
        MainActor.assumeIsolated { mpv?.state != .playing }
    }
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion: @escaping @Sendable () -> Void) {
        MainActor.assumeIsolated { if let mpv { mpv.seek(to: mpv.time + interval.seconds) } }
        completion()
    }
}

// MARK: The player's menus

/// One audio or subtitle track as a menu shows it.
private struct JellyTrackChoice: Equatable, Sendable {
    let id: Int
    let label: String
}

/// What the player's menus show. The menus are views of their own that redraw only when this
/// changes: built inside the player, which redraws many times a second while it plays, an open menu
/// was rebuilt under the finger (submenus folded shut, choices were missed).
private struct JellyMenuState: Equatable, Sendable {
    var subtitles: [JellyTrackChoice]
    var audio: [JellyTrackChoice]
    var subtitle: Int
    var audioTrack: Int
    var sleep: Int
    var speed: Double
    var upscale: JellyUpscale
    var episode: Bool
    var dialogue: Int
    var night: Bool
    var boost: Int
    var fill: JellyFill
    /// The Picture choices this player can show (mpv through AVFoundation: Fit and Fill).
    var pictures: [JellyFill]
    var rotationLocked: Bool
    var info: Bool
    /// Chapters in More (an episode's, whose bottom row is full).
    var chapters: Bool
    var advancedSubtitles: Bool
    var decoder: JellyDecoder
    var mpv: Bool
    var smooth: Int
    var superResolution: String
    /// The tracks a second line can show, and the one it does.
    var second: [JellyTrackChoice]
    var secondSubtitle: Int
    /// There's an episode before this one.
    var previous: Bool
    var motion: Bool
    var hdr: Bool
    var glow: Bool
    /// What this iPhone can do.
    var canSmooth: Bool
    var canHDR: Bool
    /// How the server sends it (nil: a download, or mpv).
    var quality: JellyQuality?
}

/// What the menus' choices do (closures: they play no part in deciding a redraw).
private struct JellyMenuActions {
    let opened: () -> Void
    let closed: () -> Void
    let sleep: (Int) -> Void
    let speed: (Double) -> Void
    let upscale: (JellyUpscale) -> Void
    let subtitle: (Int) -> Void
    let audio: (Int) -> Void
    let second: (Int) -> Void
    let openFile: () -> Void
    let previous: () -> Void
    let motion: (Bool) -> Void
    let hdr: (Bool) -> Void
    let glow: (Bool) -> Void
    let quality: (JellyQuality) -> Void
    let download: () -> Void
    let chapters: () -> Void
    let advanced: () -> Void
    let dialogue: (Int) -> Void
    let night: (Bool) -> Void
    let boost: (Int) -> Void
    let fill: (JellyFill) -> Void
    let rotation: () -> Void
    let info: (Bool) -> Void
    let decoder: (JellyDecoder) -> Void
    let superResolution: (String) -> Void
    let smooth: (Int) -> Void
}

/// The bottom row: named and spaced out; named and closer together (a longer name, "Speed (1.25x)", doesn't
/// squeeze them down to symbols); then just the symbols.
private enum JellyRowForm: CaseIterable {
    case wide, close, symbols
    var labelled: Bool { self != .symbols }
    var spacing: CGFloat { switch self { case .wide: 28; case .close: 14; case .symbols: 4 } }
}

@MainActor private enum JellyMenuParts {
    /// A button in the bottom row: its symbol and, where there's room, its name.
    static func label(_ symbol: String, _ title: String, labelled: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 20, weight: .medium))
            if labelled { Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1) }
        }
        .foregroundStyle(.white).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        .shadow(color: .black.opacity(0.45), radius: 6)
    }
}

/// More: the picture, the sound, how it plays, then Previous episode, Chapters and Advanced options. (Speed and
/// Audio & Subtitles have buttons of their own; the subtitles' look is in Settings → JellySpace.)
/// Every setting works one way (owner, 25 Dec 2026): its name with what it's set to, as in "Speed (1x)", and a ›
/// that opens its choices, On and Off too. (Some opened On and Off, others switched at a tap, and one changed
/// its name.)
private struct JellyMoreMenu: View, Equatable {
    let state: JellyMenuState
    let actions: JellyMenuActions
    let labelled: Bool
    nonisolated static func == (lhs: JellyMoreMenu, rhs: JellyMoreMenu) -> Bool { lhs.state == rhs.state && lhs.labelled == rhs.labelled }

    var body: some View {
        Menu {
            if state.advancedSubtitles {
                Button("Use mpv for subtitles", systemImage: "captions.bubble") { actions.decoder(.mpv) }
            }
            Group {
                picture
                if !state.mpv { sound }
                playing
                Section {
                    if state.previous {
                        Button { actions.previous() } label: { Label("Previous episode", systemImage: "backward.end") }
                    }
                    if state.chapters {
                        Button { actions.chapters() } label: { Label("Chapters", systemImage: "list.bullet") }
                    }
                    Button { actions.advanced() } label: { Label("Advanced options", systemImage: "slider.horizontal.3") }
                }
            }
            .onAppear { actions.opened() }.onDisappear { actions.closed() }
        } label: {
            JellyMenuParts.label("ellipsis.circle", "More", labelled: labelled)
        }
        .menuOrder(.fixed).menuIndicator(.hidden)
        .accessibilityLabel("More").accessibilityIdentifier("jellyspace-settings")
    }
    private var picture: some View {
        Section {
            choice("Size", state.fill.symbol, state.fill, state.pictures.map { ($0.rawValue, $0) }, actions.fill)
            if state.mpv {
                choice("Smooth motion", "wand.and.sparkles", state.smooth, [("Off", 0), ("60 Hz", 60), ("120 Hz", 120)], actions.smooth)
                choice("Super resolution", "sparkles", state.superResolution, JellyPlayerView.superResolutions, actions.superResolution)
            } else {
                choice("Upscaling", "sparkles", state.upscale, JellyUpscale.allCases.map { ($0.title, $0) }, actions.upscale)
                if state.canSmooth { onOff("AI motion", "wand.and.sparkles", state.motion, actions.motion) }
                if state.canHDR { onOff("HDR boost", "sun.max", state.hdr, actions.hdr) }
                onOff("Ambient glow", "light.max", state.glow, actions.glow)
            }
        }
    }
    private var sound: some View {
        Section {
            choice("Dialogue boost", "person.wave.2", state.dialogue, JellySound.dialogue, actions.dialogue)
            onOff("Night mode", "moon.stars", state.night, actions.night)
            choice("Volume boost", "speaker.plus", state.boost, JellySound.boost, actions.boost)
        }
    }
    private var playing: some View {
        Section {
            if let quality = state.quality {
                choice("Quality", "antenna.radiowaves.left.and.right", quality, JellyQuality.allCases.map { ($0.title, $0) }, actions.quality)
            }
            choice("Decoder", "cpu", state.decoder, JellyDecoder.allCases.map { ($0.title, $0) }, actions.decoder)
            choice("Sleep timer", "moon.zzz", state.sleep, [("Off", -1), ("15 minutes", 15), ("30 minutes", 30), ("60 minutes", 60),
                                                            (state.episode ? "End of episode" : "End of film", 0)], actions.sleep)
            onOff("Rotation lock", state.rotationLocked ? "lock.rotation" : "lock.rotation.open", state.rotationLocked) { locked in
                if locked != state.rotationLocked { actions.rotation() }
            }
            if !state.mpv { onOff("Playback info", "info.circle", state.info, actions.info) }
        }
    }
    private func choice<Value: Hashable>(_ name: String, _ symbol: String, _ value: Value, _ choices: [(String, Value)], _ set: @escaping (Value) -> Void) -> some View {
        JellyMoreRow.choice(name, symbol, value, choices, set)
    }
    private func onOff(_ name: String, _ symbol: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        choice(name, symbol, on, [("Off", false), ("On", true)], set)
    }
}

/// A row of the player's menus: "Upscaling (Auto)", "Quality (1080p)", "Audio (Japanese)", short enough for one line.
enum JellyMoreRow {
    static func title(_ name: String, _ value: String?) -> String {
        guard let value else { return name }
        let short = value.components(separatedBy: " · ")[0].replacingOccurrences(of: " minutes", with: " min").replacingOccurrences(of: "End of ", with: "end of ")
        return name + " (" + short + ")"
    }
    /// The row, opening its choices.
    @MainActor static func choice<Value: Hashable>(_ name: String, _ symbol: String, _ value: Value, _ choices: [(String, Value)], _ set: @escaping (Value) -> Void) -> some View {
        Picker(selection: Binding(get: { value }, set: { set($0) })) {
            ForEach(choices, id: \.1) { Text($0.0).tag($0.1) }
        } label: {
            Label(title(name, choices.first { $0.1 == value }?.0), systemImage: symbol)
        }.pickerStyle(.menu)
    }
}

/// Small signs under the title for what's changing the picture as it plays (owner, 25 Dec 2026): "From 720p" while
/// it's upscaled, "24 → 48 fps", "SDR → HDR". Only what's really working on this video, not what's only turned on.
/// A view of its own: what it watches changes on its own, and the player isn't drawn again for it.
struct JellyPictureSigns: View {
    /// AI motion and HDR boost; nil on mpv.
    let enhancer: JellyEnhancer?
    /// The enhanced picture is the one shown (at its original size it's the player's own).
    let enhanced: Bool
    let upscaledFrom: Int?
    let fps: Double
    /// mpv's own: frames a second (0: off), and what sharpens the picture.
    let smooth: Int
    let resolution: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Sign: Equatable, Identifiable {
        let symbol: String, text: String, spoken: String
        var id: String { symbol }
    }
    static func signs(upscaledFrom: Int?, fps: Double, motion: Bool, hdr: Bool, smooth: Int, resolution: String?) -> [Sign] {
        var signs: [Sign] = []
        if let upscaledFrom, upscaledFrom > 0 { signs.append(Sign(symbol: "sparkles", text: "From \(upscaledFrom)p", spoken: "Upscaled from \(upscaledFrom)p")) }
        else if let resolution { signs.append(Sign(symbol: "sparkles", text: resolution, spoken: "Super resolution, " + resolution)) }
        let from = Int(fps.rounded()), to = motion ? Int((fps * 2).rounded()) : smooth
        if to > from, motion || smooth > 0 {
            signs.append(Sign(symbol: "wand.and.sparkles", text: from > 0 ? "\(from) → \(to) fps" : "\(to) fps", spoken: from > 0 ? "\(from) to \(to) frames a second" : "\(to) frames a second"))
        }
        if hdr { signs.append(Sign(symbol: "sun.max", text: "SDR → HDR", spoken: "SDR to HDR")) }
        return signs
    }
    var body: some View {
        let working = enhanced && enhancer?.visible == true
        let signs = Self.signs(upscaledFrom: upscaledFrom, fps: fps, motion: working && enhancer?.plan.motion == true, hdr: working && enhancer?.plan.hdr == true,
                               smooth: smooth, resolution: resolution)
        HStack(spacing: 5) {
            ForEach(signs) { sign in
                HStack(spacing: 4) {
                    Image(systemName: sign.symbol).font(.system(size: 9, weight: .bold))
                    Text(sign.text).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                }
                .foregroundStyle(.white).padding(.horizontal, 7).frame(height: 19).background(.white.opacity(0.18), in: Capsule())
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
        }
        .fixedSize().animation(reduceMotion ? nil : .snappy(duration: 0.25), value: signs)
        .accessibilityElement(children: .ignore).accessibilityHidden(signs.isEmpty)
        .accessibilityLabel(signs.map(\.spoken).joined(separator: ", ")).accessibilityIdentifier("jellyspace-signs")
    }
}

/// Speed (1x).
private struct JellySpeedMenu: View, Equatable {
    let state: JellyMenuState
    let actions: JellyMenuActions
    let labelled: Bool
    nonisolated static func == (lhs: JellySpeedMenu, rhs: JellySpeedMenu) -> Bool { lhs.state.speed == rhs.state.speed && lhs.labelled == rhs.labelled }

    var body: some View {
        let name = JellyPlayerView.speedName(Float(state.speed))
        Menu {
            Group {
                Picker(selection: Binding(get: { state.speed }, set: { actions.speed($0) })) {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { Text(JellyPlayerView.speedName(Float($0))).tag($0) }
                } label: { Text("Speed") }.pickerStyle(.inline)
            }
            .onAppear { actions.opened() }.onDisappear { actions.closed() }
        } label: {
            JellyMenuParts.label("gauge.with.dots.needle.67percent", "Speed (" + name + ")", labelled: labelled)
        }
        .menuOrder(.fixed).menuIndicator(.hidden)
        .accessibilityLabel("Speed, " + name).accessibilityIdentifier("jellyspace-speed")
    }
}

/// Audio & Subtitles: the audio, the subtitles and a second line of them, a row each that opens its tracks, as
/// More's settings do (owner, 25 Dec 2026: ten subtitles ran into the audio in one list, with nothing to say
/// which was which); then the subtitles' size and timing, and more of them to download or open.
private struct JellyTracksMenu: View, Equatable {
    let state: JellyMenuState
    let actions: JellyMenuActions
    let labelled: Bool
    nonisolated static func == (lhs: JellyTracksMenu, rhs: JellyTracksMenu) -> Bool { lhs.state == rhs.state && lhs.labelled == rhs.labelled }

    var body: some View {
        Menu {
            Group {
                Section {
                    if !state.audio.isEmpty {
                        JellyMoreRow.choice("Audio", "speaker.wave.2", state.audioTrack, state.audio.map { ($0.label, $0.id) }, actions.audio)
                    }
                    if !state.subtitles.isEmpty {
                        JellyMoreRow.choice("Subtitles", "captions.bubble", state.subtitle, off + state.subtitles.map { ($0.label, $0.id) }, actions.subtitle)
                    }
                    if state.second.count > 1 || state.secondSubtitle >= 0 {
                        JellyMoreRow.choice("Second subtitles", "text.line.first.and.arrowtriangle.forward", state.secondSubtitle, off + state.second.map { ($0.label, $0.id) }, actions.second)
                    }
                }
                Section {
                    if !state.subtitles.isEmpty {
                        Button { actions.advanced() } label: { Label("Subtitle size and timing", systemImage: "textformat.size") }
                    }
                    Button { actions.download() } label: { Label("Download subtitles", systemImage: "arrow.down.circle") }
                    Button { actions.openFile() } label: { Label("Open a subtitle file", systemImage: "folder") }
                }
            }
            .onAppear { actions.opened() }.onDisappear { actions.closed() }
        } label: {
            JellyMenuParts.label("captions.bubble", "Audio & Subtitles", labelled: labelled)
        }
        .menuOrder(.fixed).menuIndicator(.hidden)
        .accessibilityLabel("Audio and subtitles").accessibilityIdentifier("jellyspace-tracks")
    }
    private var off: [(String, Int)] { [("Off", -1)] }
}

/// The Download subtitles panel's language: its own view, so the menu isn't rebuilt (and sent back
/// to its top) by every tick of the video while it's open.
private struct JellySubtitleLanguageMenu: View, Equatable {
    let selected: String
    let pick: (String) -> Void
    nonisolated static func == (lhs: JellySubtitleLanguageMenu, rhs: JellySubtitleLanguageMenu) -> Bool {
        lhs.selected == rhs.selected
    }

    var body: some View {
        let languages = JellyPlayerView.subtitleLanguages
        Menu {
            Picker("Language", selection: Binding(get: { selected }, set: { pick($0) })) {
                ForEach(languages, id: \.1) { Text($0.0).tag($0.1) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(languages.first { $0.1 == selected }?.0 ?? selected)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold))
            }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: 32).background(.white.opacity(0.15), in: Capsule())
        }.accessibilityIdentifier("jellyspace-subtitle-language")
    }
}

/// One of the show's seasons in the Episodes panel's menu.
private struct JellySeasonChoice: Equatable, Sendable {
    let id: String
    let name: String
}

/// The Episodes panel's season: a menu of the show's seasons (its own view, so it isn't rebuilt under
/// the finger while the video plays).
private struct JellySeasonMenu: View, Equatable {
    let seasons: [JellySeasonChoice]
    let selected: String
    let title: String
    let pick: (String) -> Void
    nonisolated static func == (lhs: JellySeasonMenu, rhs: JellySeasonMenu) -> Bool {
        lhs.seasons == rhs.seasons && lhs.selected == rhs.selected && lhs.title == rhs.title
    }

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { selected }, set: { pick($0) })) {
                ForEach(seasons, id: \.id) { Text($0.name).tag($0.id) }
            } label: { Text("Season") }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold))
            }
            .font(.system(size: 18, weight: .bold)).foregroundStyle(.white).frame(minHeight: 44).contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Season: " + title).accessibilityIdentifier("jellyspace-panel-season")
    }
}
