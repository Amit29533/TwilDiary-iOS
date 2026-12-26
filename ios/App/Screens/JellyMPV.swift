import os
import SwiftUI
import UIKit
import AVFoundation
import VideoToolbox
import AetherEngine
import MPVKitAV

// MARK: Which engine a video plays on

/// The engine each video opens on: the default (Settings → JellySpace → Engines), unless you moved
/// that video to the other one (More → Decoder), which it then keeps. Only videos that differ from
/// the default are listed.
enum JellyMPVChoice {
    private static let mpvKey = "jellyspace.mpvItems"
    private static let appKey = "jellyspace.appItems"
    static func isOn(_ id: String) -> Bool { own(id) ?? (JellyDecoder.preferred == .mpv) }
    /// The engine set for this very video (true: mpv), nil when it follows the default.
    static func own(_ id: String) -> Bool? {
        let defaults = UserDefaults.standard
        if (defaults.stringArray(forKey: mpvKey) ?? []).contains(id) { return true }
        if (defaults.stringArray(forKey: appKey) ?? []).contains(id) { return false }
        return nil
    }
    static func set(_ id: String, _ on: Bool) {
        let byDefault = JellyDecoder.preferred == .mpv
        update(mpvKey) { ids in if on && !byDefault { ids.insert(id) } else { ids.remove(id) } }
        update(appKey) { ids in if !on && byDefault { ids.insert(id) } else { ids.remove(id) } }
    }
    /// How many videos keep an engine of their own.
    static var count: Int {
        let defaults = UserDefaults.standard
        return (defaults.stringArray(forKey: mpvKey) ?? []).count + (defaults.stringArray(forKey: appKey) ?? []).count
    }
    static func forgetAll() {
        UserDefaults.standard.removeObject(forKey: mpvKey)
        UserDefaults.standard.removeObject(forKey: appKey)
    }
    private static func update(_ key: String, _ change: (inout Set<String>) -> Void) {
        var ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        let before = ids
        change(&ids)
        guard ids != before else { return }
        UserDefaults.standard.set(Array(ids).sorted(), forKey: key)
    }
}

/// The Decoder choice: AetherEngine picking (Auto), AetherEngine's own decoder (App), or mpv.
enum JellyDecoder: String, CaseIterable, Sendable {
    case auto, app, mpv
    var title: String {
        switch self {
        case .auto: "Auto"
        case .app: "AetherEngine"
        case .mpv: "mpv"
        }
    }
    var path: DecodePath { self == .app ? .software : .automatic }
    /// The default engine (Settings → JellySpace → Engines).
    static var preferred: JellyDecoder { JellyDecoder(rawValue: UserDefaults.standard.string(forKey: JellyPrefs.engineKey) ?? "") ?? .auto }
}

// MARK: mpv

/// What the event thread hands to the main actor.
private enum JellyMPVChange: Sendable {
    case time(Double), duration(Double), paused(Bool), buffering(Bool), ended(Bool)
    case width(Int), height(Int)
    case tracks(audio: [TrackInfo], subtitles: [TrackInfo], aid: Int?, sid: Int?)
    case subtitleText(String)
    case loaded
    case log(String), failed(String)
    /// The file's connection was given up on (see JellyMPVFeed).
    case lost
}

/// mpv's handle, for the event thread (its client API may be called from any thread).
private struct JellyMPVHandle: @unchecked Sendable {
    let raw: OpaquePointer
    /// The layer mpv draws into, held until mpv has shut down: vo_avfoundation doesn't retain it, and
    /// the view can go before mpv's last frame does.
    let layer: CALayer?
    /// How reading the file goes. mpv's protocol handler has it unretained, so it lives as long as mpv.
    let feed: JellyMPVFeed
}

/// Whether the file's connection was given up on. mpv takes a read that fails for the end of the file,
/// so its "end" is checked against this: a dropped connection isn't the end of the episode.
final class JellyMPVFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var gaveUp = false
    var lost: Bool {
        get { lock.withLock { gaveUp } }
        set { lock.withLock { gaveUp = newValue } }
    }
}

/// What to do about a video layer, from what it says of itself.
enum JellyLayerRecovery: Equatable {
    /// Nothing wrong; iOS took the video away and gives it back at a flush; the same, but nothing shows it now
    /// (flushed once it can be seen: before that the next frame fails it again); or it failed some other way.
    case none, flush, wait, resetDecoder
    static func action(failed: Bool, requiresFlush: Bool, seen: Bool) -> JellyLayerRecovery {
        if requiresFlush { return seen ? .flush : .wait }
        return failed ? .resetDecoder : .none
    }
}

/// libmpv as the player's second engine: the file, its clock, its tracks (as AetherEngine's
/// TrackInfo, so the player's menus and remembered languages work as they are). The picture goes
/// to an AVSampleBufferDisplayLayer (vo_avfoundation: VideoToolbox's frames shown as they are, as
/// AVPlayer and AetherEngine show video), or, with smooth motion on, is drawn through Vulkan into a
/// Metal layer (gpu-next, which can blend frames). Events are read on a thread of their own and
/// published on the main actor. mpv draws the subtitles itself.
@MainActor final class JellyMPV: ObservableObject {
    @Published private(set) var state: PlaybackState = .idle
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var buffering = false
    @Published private(set) var audioTracks: [TrackInfo] = []
    @Published private(set) var subtitleTracks: [TrackInfo] = []
    @Published private(set) var audioID: Int?
    @Published private(set) var subtitleID: Int?
    /// The subtitle line showing now, as plain text (for translating it).
    @Published private(set) var subtitleText = ""
    /// While subtitles are translated: mpv draws its text see-through (picture subtitles still show).
    private var hidesText = false
    /// Whether mpv sends its subtitle lines as text (sub-text): only while a translation language is
    /// chosen, as reading them out costs work on every line (measured with styled subtitles).
    var watchesText = false {
        didSet { if watchesText != oldValue { applyTextWatch() } }
    }
    /// sub-text's own observation id (the others share 0), so it can be stopped on its own.
    private static let textWatch: UInt64 = 1
    @Published private(set) var videoSize = CGSize.zero
    /// Why the video didn't open, in mpv's words (with its latest warning or error).
    @Published private(set) var failure: String?
    /// The failure is a file it couldn't open (not a connection it lost, or one that failed later on).
    private(set) var cannotOpen = false

    private var handle: JellyMPVHandle?
    /// Let go of without stop() (the player torn down another way): mpv is told to quit all the same, so
    /// its thread, handle and layer don't live on (the event thread frees mpv once it has quit).
    deinit {
        if let handle { Self.calls.async { mpv_command_string(handle.raw, "quit") } }
    }
    private var loaded = false, paused = false, ended = false
    private var log: [String] = []
    /// A file asked for before the picture was up; loaded once it is.
    private var pending: (url: URL, start: Double?, subtitles: [ExternalSubtitleTrack], settings: [(String, String)])?
    /// Jellyfin's separate subtitle files, added once the video has opened.
    private var pendingSubtitles: [ExternalSubtitleTrack] = []

    /// The checks on the GPU output's size (see fitGPUOutput).
    private var fitting: Task<Void, Never>?
    /// The picture's shape is set by hand (see resetOutput).
    private var aspectHeld = false
    /// The picture is on (off in the background).
    private var videoOn = true
    /// Paused by the app being left, not by you (see `showVideo`).
    private var pausedAway = false

    var running: Bool { handle != nil }
    /// Subtitles composited into the frames unless set otherwise (Engines → Subtitles in the picture):
    /// on a phone; the Simulator has no VideoToolbox for it.
    #if targetEnvironment(simulator)
    nonisolated static let compositesByDefault = false
    #else
    nonisolated static let compositesByDefault = true
    #endif
    /// The file has opened (its first frame or its length came).
    var hasLoaded: Bool { loaded }
    /// mpv's last warning or error, if any.
    var lastMessage: String? { log.last }
    /// Where mpv is, for the log when it doesn't start.
    var diagnosis: String { "handle \(handle != nil), pending \(pending != nil), loaded \(loaded), state \(state)" }
    /// mpv's lifecycle in the system log (Console, or `log show --predicate 'subsystem == "com.amit29533.TwilDiary.mpv"'`).
    nonisolated static let log = Logger(subsystem: "com.amit29533.TwilDiary.mpv", category: "player")

    /// The picture's layer when mpv shows frames through AVFoundation (nil: drawn on the GPU).
    private weak var sampleLayer: AVSampleBufferDisplayLayer?
    /// Watches that layer for a failure (a black picture) to recover from.
    private var layerWatch: NSKeyValueObservation?
    /// Super Resolution's shaders ("off", "fsr", "anime"), used whenever mpv is on the GPU output.
    private var superResolution = "off"
    /// Recoveries tried for this video (at most three; see resetDecoder).
    private var decoderResets = 0
    private static let maxDecoderResets = 3
    /// Standard definition through the deinterlacing filter (see updateDeinterlace).
    private var deinterlacing = false
    /// VideoToolbox's decoder now: zero-copy, or (for the deinterlacing filter) copying.
    private var hardwareDecoder: String { deinterlacing ? "videotoolbox-copy" : "videotoolbox" }

    /// The codecs this phone decodes in hardware, asked of VideoToolbox once (as IINA does): an AV1
    /// file on a phone without AV1 hardware goes straight to software instead of failing in
    /// hardware first (a black flash and a decoder reset). Codecs it can't ask about stay in. In the
    /// Simulator (no hardware decoding at all) it stays "all", as before.
    private static let hardwareCodecs: String = {
        let asked: [(String, [CMVideoCodecType])] = [
            ("h264", [kCMVideoCodecType_H264]), ("hevc", [kCMVideoCodecType_HEVC]), ("av1", [kCMVideoCodecType_AV1]),
            ("vp9", [kCMVideoCodecType_VP9]), ("mpeg2video", [kCMVideoCodecType_MPEG2Video]), ("mpeg4", [kCMVideoCodecType_MPEG4Video]),
            ("prores", [kCMVideoCodecType_AppleProRes422, kCMVideoCodecType_AppleProRes4444]),
        ]
        let supported = asked.filter { $0.1.contains(where: VTIsHardwareDecodeSupported) }.map(\.0)
        guard !supported.isEmpty else { return "all" }
        return (supported + ["mpeg1video", "vc1", "wmv3"]).joined(separator: ",")
    }()

    /// mpv on this layer (an AVSampleBufferDisplayLayer, or a Metal layer for smooth motion); a
    /// file asked for already is loaded now.
    func start(layer: CALayer, smooth: Int) {
        Self.log.notice("start: layer \(layer is CAMetalLayer ? "metal" : "sample", privacy: .public), handle \(self.handle != nil), pending \(self.pending != nil)")
        guard handle == nil else { return }
        guard let raw = mpv_create() else { cannotOpen = true; failure = "mpv couldn't be created."; return }
        mpv_request_log_messages(raw, "warn")
        var wid = Int64(Int(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        mpv_set_option(raw, "wid", MPV_FORMAT_INT64, &wid)
        let sample = layer as? AVSampleBufferDisplayLayer
        sampleLayer = sample
        // The layer's renderer reports a failure (since iOS 18 the status is the renderer's), from
        // whichever thread it's on: back to the main actor to act.
        layerWatch = sample?.sampleBufferRenderer.observe(\.status, options: [.new]) { @Sendable [weak self] renderer, _ in
            guard renderer.status == .failed else { return }
            Task { @MainActor in self?.recoverLayer() }
        }
        // AVFoundation: the decoded frames go to the display layer untouched, with no GPU pass per
        // frame. Its options straight after vo, where Streamyfin found they must be. The subtitles
        // composited into the frames on a device, as Streamyfin ships it (they show in Picture in
        // Picture too; the player keeps this output to fitted pictures, so they aren't cropped). The
        // Simulator has no VideoToolbox for that, so an overlay there. `jellyspace.mpv.compositeOSD`
        // overrides it (the performance run compares both).
        let defaults = UserDefaults.standard
        let composite = defaults.object(forKey: JellyPrefs.mpvCompositeKey) != nil ? defaults.bool(forKey: JellyPrefs.mpvCompositeKey) : Self.compositesByDefault
        let output: [(String, String)] = sample != nil
            ? [("vo", "avfoundation"), ("avfoundation-composite-osd", composite ? "yes" : "no"), ("hwdec", "videotoolbox")]
            : [("vo", "gpu-next"), ("gpu-api", "vulkan"), ("gpu-context", "moltenvk"), ("hwdec", "videotoolbox")]
        let options: [(String, String)] = output + [
            ("hwdec-codecs", Self.hardwareCodecs), ("keep-open", "yes"), ("input-default-bindings", "no"), ("input-vo-keyboard", "no"), ("osc", "no"),
            ("sub-auto", "no"), ("subs-fallback", "yes"), ("audio-display", "no"),
            // Arabic and Hebrew lines in styled subtitles in the order their authors' tools showed them
            // (Streamyfin sets it).
            ("sub-vsfilter-bidi-compat", "yes"),
            // Streamyfin's defaults: 10 seconds ahead, within 150 MB ahead and 50 MB behind. The cache
            // stays on outright, as before: Streamyfin's "auto" means on for network streams, and ours
            // comes through the app's own reader, not mpv's network code.
            ("cache", "yes"), ("cache-secs", "10"), ("demuxer-max-bytes", "150MiB"), ("demuxer-max-back-bytes", "50MiB"),
            // Behind, frames are dropped at the decoder first (lighter), then at the output.
            ("framedrop", "decoder+vo"),
            // On the GPU (smooth motion), lighter drawing than mpv's defaults, which are made for a
            // desktop GPU: spline36 for the picture (sharp, one pass), bilinear for colour, and none of
            // the extra passes (linear light, sigmoid, HDR peak measuring each frame, debanding). On a
            // phone's dense screen they look the same. A decoder that can't use VideoToolbox falls
            // back to software rather than failing.
            ("scale", "spline36"), ("dscale", "mitchell"), ("cscale", "bilinear"),
            ("correct-downscaling", "no"), ("linear-downscaling", "no"), ("sigmoid-upscaling", "no"),
            ("hdr-compute-peak", "no"), ("deband", "no"), ("hwdec-software-fallback", "yes"),
        ]
        for (name, value) in options { mpv_set_option_string(raw, name, value) }
        if sample == nil {
            for (name, value) in Self.smoothOptions(smooth, fps: videoFPS) { mpv_set_option_string(raw, name, value) }
            mpv_set_option_string(raw, "glsl-shaders", Self.shaders(superResolution))
        }
        Self.prepareFonts(raw)
        let started = mpv_initialize(raw)
        guard started >= 0 else {
            cannotOpen = true
            failure = "mpv didn't start: " + String(cString: mpv_error_string(started))
            mpv_terminate_destroy(raw)
            return
        }
        let observed: [(String, mpv_format)] = [
            ("time-pos", MPV_FORMAT_DOUBLE), ("duration", MPV_FORMAT_DOUBLE), ("pause", MPV_FORMAT_FLAG),
            ("paused-for-cache", MPV_FORMAT_FLAG), ("eof-reached", MPV_FORMAT_FLAG),
            ("width", MPV_FORMAT_INT64), ("height", MPV_FORMAT_INT64),
            ("track-list", MPV_FORMAT_NONE), ("aid", MPV_FORMAT_NONE), ("sid", MPV_FORMAT_NONE),
        ]
        for (name, format) in observed { mpv_observe_property(raw, 0, name, format) }
        if watchesText { mpv_observe_property(raw, Self.textWatch, "sub-text", MPV_FORMAT_STRING) }
        let feed = JellyMPVFeed()
        Self.addJellyfinProtocol(raw, feed: feed)
        let handle = JellyMPVHandle(raw: raw, layer: layer, feed: feed)
        self.handle = handle
        videoOn = true
        Self.readEvents(handle) { [weak self] change in
            guard let self, self.handle?.feed === feed else { return }
            self.apply(change)
        }
        if let pending {
            self.pending = nil
            load(pending.url, start: pending.start, subtitles: pending.subtitles, settings: pending.settings)
        }
    }

    /// Plays this file (from `start` seconds) with these mpv settings, now or once the picture is up.
    func open(_ url: URL, start: Double?, subtitles: [ExternalSubtitleTrack], settings: [(String, String)]) {
        Self.log.notice("open: \(self.handle == nil ? "waits for the picture" : "loads now", privacy: .public)")
        if handle == nil {
            pending = (url, start, subtitles, settings)
            updateState()
        } else {
            load(url, start: start, subtitles: subtitles, settings: settings)
        }
    }

    /// A file on the phone mpv opens itself; the server's go through the app's own reader.
    nonisolated static func path(_ url: URL) -> String {
        url.isFileURL ? url.path(percentEncoded: false) : JellyMPVStream.scheme + url.absoluteString
    }
    private func load(_ url: URL, start: Double?, subtitles: [ExternalSubtitleTrack], settings: [(String, String)]) {
        loaded = false; ended = false; paused = false; failure = nil; cannotOpen = false; log = []
        handle?.feed.lost = false
        decoderResets = 0; pausedAway = false
        // The last file's deinterlacing off first: the filter and decoder mode outlive a loadfile, and
        // the filter can't take the next file's zero-copy frames (mpv would drop it with errors).
        if deinterlacing {
            deinterlacing = false
            set("vf", "")
            set("hwdec", hardwareDecoder)
        }
        // The last file's shape isn't this one's.
        releaseAspect()
        subtitleText = ""; buffering = false
        time = start ?? 0; duration = 0; audioTracks = []; subtitleTracks = []; audioID = nil; subtitleID = nil
        pendingSubtitles = subtitles
        updateState()
        for (name, value) in settings { set(name, value) }
        layerZooms()
        if !settings.contains(where: { $0.0 == "pause" }) { set("pause", "no") }
        var command = ["loadfile", Self.path(url), "replace"]
        if let start, start.isFinite, start > 0 { command += ["-1", "start=\(start)"] }
        self.command(command)
    }

    /// Closes the file and mpv; the event thread frees it once it has shut down.
    func stop() {
        Self.log.notice("stop: handle \(self.handle != nil), pending \(self.pending != nil)")
        pending = nil
        loaded = false
        // Its failure goes with it: it would pass for the next start's.
        failure = nil; cannotOpen = false
        let stopping = handle
        handle = nil
        fitting?.cancel()
        aspectHeld = false
        layerWatch?.invalidate()
        layerWatch = nil
        showing?.cancel()
        inWindow = false
        sampleLayer = nil
        updateState()
        // After everything already sent (the same queue); the event thread frees mpv once it has quit.
        if let stopping { Self.calls.async { mpv_command_string(stopping.raw, "quit") } }
    }

    func play() { pausedAway = false; set("pause", "no") }

    /// mpv's Metal output reads the layer's size only as it sets itself up for a video, and isn't told of
    /// a change after that. Set up while the phone was still upright, it went on drawing the upright
    /// picture, in the left part of the screen, once the player had turned (fine after a restart).
    /// Plezy's mpv asks the layer for its size as it plays; MPVKit's doesn't, so it's done from here:
    /// as a video starts and whenever the view's size changes, the size mpv draws at is compared with
    /// the layer's for a few seconds, and where they differ mpv is made to set its output up again.
    fileprivate func fitGPUOutput() {
        guard handle?.layer is CAMetalLayer else { return }
        fitting?.cancel()
        fitting = Task { @MainActor [weak self] in
            var wrong = 0
            for check in 0..<20 {
                try? await Task.sleep(for: .milliseconds(check == 0 ? 60 : 250))
                guard !Task.isCancelled, let self else { return }
                let drawn = await self.drawnSize()
                guard !Task.isCancelled, let layer = self.handle?.layer as? CAMetalLayer else { return }
                JellyMPVSurfaceView.fit(layer)
                // No output yet (still opening), or none now (in the background).
                guard let drawn else { continue }
                if Self.same(drawn, layer.drawableSize) {
                    wrong = 0
                    self.releaseAspect()
                    if check >= 6 { return }
                } else {
                    // At once, again a second later, and then the output from the start.
                    switch wrong {
                    case 0, 5: self.resetOutput(wrong == 0 ? 1 : 2)
                    case 10: if self.videoOn { self.set("vid", "no"); self.set("vid", "auto") }
                    default: break
                    }
                    wrong += 1
                }
            }
            self?.releaseAspect()
        }
    }
    /// The size mpv draws at (nil: it has no output, or hasn't drawn anything yet).
    private func drawnSize() async -> CGSize? {
        guard let handle else { return nil }
        return await withCheckedContinuation { done in
            Self.calls.async {
                let width = Self.int(handle.raw, "osd-width") ?? 0, height = Self.int(handle.raw, "osd-height") ?? 0
                done.resume(returning: width > 1 && height > 1 ? CGSize(width: width, height: height) : nil)
            }
        }
    }
    /// mpv sets its output up again when the picture's shape changes: it's given its own, off by too
    /// little to see, until the size is right (releaseAspect). Unlike the output from the start, the
    /// decoder and the output stay as they are.
    private func resetOutput(_ step: Int) {
        guard let handle else { return }
        aspectHeld = true
        Self.calls.async {
            guard let width = Self.int(handle.raw, "video-params/w"), let height = Self.int(handle.raw, "video-params/h"),
                  let shape = Self.nudged(width: width, height: height, pixel: Self.string(handle.raw, "video-params/par").flatMap { Double($0) } ?? 1, step: step)
            else { return }
            Self.log.notice("the output is set up again at the layer's size (try \(step, privacy: .public))")
            mpv_set_property_string(handle.raw, "video-aspect-override", String(shape))
        }
    }
    /// The picture's shape from the file again (a recording's may change on the way).
    private func releaseAspect() {
        guard aspectHeld else { return }
        aspectHeld = false
        set("video-aspect-override", "no")
    }
    /// The same size, but for a pixel's rounding.
    nonisolated static func same(_ a: CGSize, _ b: CGSize) -> Bool { abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2 }
    /// The picture's shape (its pixels may not be square), a hair wider.
    nonisolated static func nudged(width: Int, height: Int, pixel: Double, step: Int) -> Double? {
        guard width > 0, height > 0, pixel > 0, pixel.isFinite else { return nil }
        return Double(width) / Double(height) * pixel * (1 + Double(step) * 0.0000125)
    }

    // MARK: The picture back after the app was away

    /// Picture in Picture's window shows the video, whatever the app is doing.
    var inWindow = false { didSet { if inWindow != oldValue { pictureMayShow() } } }
    private var showing: Task<Void, Never>?
    /// The layer can be seen, or can again: the app is back, or the window opened or closed. Looked at now and
    /// over the next seconds, as iOS can take a moment to give the video back.
    func pictureMayShow() {
        guard sampleLayer != nil else { return }
        showing?.cancel()
        showing = Task { @MainActor [weak self] in
            for wait in [0, 150, 350, 500, 1_000, 1_500] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let self else { return }
                self.recoverLayer()
            }
        }
    }
    /// The window has closed and the picture is the player's again.
    func leftWindow() {
        inWindow = false
        flushPicture()
        pictureMayShow()
    }
    private var layerSeen: Bool {
        inWindow || (sampleLayer?.delegate as? UIView)?.window?.windowScene?.activationState == .foregroundActive
    }
    /// The layer stopped showing frames. When iOS took the video away (the app off the screen, or Picture in
    /// Picture), the layer shows nothing mpv sends until it's flushed, as Apple says and Streamyfin does; anything
    /// else is the decoder's.
    private func recoverLayer() {
        guard handle != nil, let renderer = sampleLayer?.sampleBufferRenderer else { return }
        switch JellyLayerRecovery.action(failed: renderer.status == .failed, requiresFlush: renderer.requiresFlushToResumeDecoding, seen: layerSeen) {
        case .none, .wait: break
        case .flush:
            Self.log.notice("the picture's layer was interrupted: flushed")
            flushPicture()
        case .resetDecoder: resetDecoder()
        }
    }
    private func flushPicture() {
        guard handle != nil, let renderer = sampleLayer?.sampleBufferRenderer else { return }
        renderer.flush()
        // Paused, mpv sends no frame by itself: the one it's on, again.
        if paused, loaded { command(["seek", "0", "relative", "exact"]) }
    }

    /// The video layer failed for good (the picture goes black): memory ran short, or a codec the phone can't
    /// decode in hardware fails it at once. (iOS taking the video away is recoverLayer's: it used up these tries,
    /// and the video then stayed on software.) The decoder goes to software and back to VideoToolbox, which builds a new
    /// one. At most three times a video, as Streamyfin found: where hardware can't take the codec
    /// at all, the last try stays on software, which plays (more slowly) instead of failing again
    /// and again.
    private func resetDecoder() {
        guard handle != nil else { return }
        decoderResets += 1
        guard decoderResets <= Self.maxDecoderResets else { return }
        set("hwdec", "no")
        // Back to VideoToolbox a moment later: set straight after "no", mpv can take the two changes
        // together and never build the new decoder.
        if decoderResets < Self.maxDecoderResets {
            let hardware = hardwareDecoder
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.set("hwdec", hardware)
            }
        }
    }

    /// Fallback fonts for the subtitles, from the app (Noto: Latin, Greek and Cyrillic, Arabic,
    /// Hebrew, Devanagari, and Chinese, Japanese and Korean). libass asks iOS for a font that has a
    /// missing letter and then opens it as a file, but since iOS 18 the system's Chinese, Japanese and
    /// Korean font is where apps can't read it, so those letters showed as boxes (Streamyfin #1789).
    /// The fonts go in mpv's config folder: fonts/ (checked letter by letter) and subfont.ttf (the
    /// last resort, the CJK font). Links, not copies, made again when an update moves the app.
    nonisolated private static func prepareFonts(_ raw: OpaquePointer) {
        let manager = FileManager.default
        guard let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let config = support.appending(path: "mpv", directoryHint: .isDirectory)
        let fonts = config.appending(path: "fonts", directoryHint: .isDirectory)
        guard (try? manager.createDirectory(at: fonts, withIntermediateDirectories: true)) != nil else { return }
        func link(_ name: String, _ kind: String, at target: URL) {
            guard let source = Bundle.main.url(forResource: name, withExtension: kind) else { return }
            let wanted = source.path(percentEncoded: false)
            if (try? manager.destinationOfSymbolicLink(atPath: target.path(percentEncoded: false))) == wanted { return }
            try? manager.removeItem(at: target)
            try? manager.createSymbolicLink(atPath: target.path(percentEncoded: false), withDestinationPath: wanted)
        }
        for name in ["NotoSans-Regular", "NotoSansArabic-Regular", "NotoSansHebrew-Regular", "NotoSansDevanagari-Regular"] {
            link(name, "ttf", at: fonts.appending(path: name + ".ttf"))
        }
        link("NotoSansCJKsc-Regular", "otf", at: config.appending(path: "subfont.ttf"))
        mpv_set_option_string(raw, "config", "yes")
        mpv_set_option_string(raw, "config-dir", config.path(percentEncoded: false))
    }
    func pause() { pausedAway = false; set("pause", "yes") }
    func seek(to seconds: Double) { command(["seek", String(max(0, seconds)), "absolute"]) }
    func setRate(_ value: Float) { set("speed", String(value)) }
    /// 0 to 1, as AetherEngine's volume (the sleep timer's fade).
    func setVolume(_ value: Float) { set("volume", String(Int((max(0, min(1, value)) * 100).rounded()))) }
    func selectAudio(_ id: Int) { set("aid", String(id)) }
    func selectSubtitle(_ id: Int?) { set("sid", id.map(String.init) ?? "no") }
    /// A second language's line, which mpv puts at the top.
    func selectSecondSubtitle(_ id: Int?) { set("secondary-sid", id.map(String.init) ?? "no") }
    /// The layer its frames are shown in through AVFoundation, for Picture in Picture (nil on the GPU output).
    var pictureLayer: AVSampleBufferDisplayLayer? { sampleLayer }
    func setAudioDelay(_ seconds: Double) { set("audio-delay", String(seconds)) }
    func setSubtitleDelay(_ seconds: Double) { set("sub-delay", String(seconds)) }
    /// A subtitle file found later (downloaded), added and shown.
    func addSubtitle(_ url: URL, name: String?, language: String?) {
        // (A file of your own is on the phone: mpv opens it itself.)
        command(["sub-add", Self.path(url), "select", name ?? "Subtitles", language ?? ""])
    }
    /// Fit, Fill (cropped to the screen) or Original (one video pixel per screen pixel).
    func setFill(_ fill: JellyFill) {
        for (name, value) in Self.fillSettings(fill) { set(name, value) }
        // Through AVFoundation the layer itself fits or fills the picture.
        sampleLayer?.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
        layerZooms()
    }
    /// On AVFoundation the layer zooms, so mpv mustn't as well (the picture would fill twice over).
    private func layerZooms() {
        guard sampleLayer != nil else { return }
        set("panscan", "0.0")
        set("video-unscaled", "no")
    }
    nonisolated static func fillSettings(_ fill: JellyFill) -> [(String, String)] {
        // Filled, the picture is cropped top and bottom, and libass would place the subtitles on the
        // whole (uncropped) video, the bottom lines under the screen's edge. Given the screen's
        // margins it places them on what's shown instead, as Infuse does.
        [("video-unscaled", fill == .original ? "yes" : "no"), ("panscan", fill == .fill ? "1.0" : "0.0"),
         ("sub-ass-force-margins", fill == .fill ? "yes" : "no"), ("sub-use-margins", "yes")]
    }
    /// The subtitles' look from JellySpace's settings, mid-video (as the size changes in the player).
    func setSubtitleLook(_ look: JellySubtitleLook) {
        for (name, value) in look.mpvSettings { set(name, value) }
        if hidesText { hideText() }
    }
    /// Subtitles translated: mpv keeps reading its lines (sub-text) but draws them see-through, and the
    /// player draws the translation in their place. Off: the look back.
    func setTextHidden(_ hidden: Bool, look: JellySubtitleLook) {
        guard hidden != hidesText else { return }
        hidesText = hidden
        setSubtitleLook(look)
    }
    /// Standard definition (576 lines or fewer: DVDs, TV recordings) is deinterlaced, as Streamyfin
    /// does it: mpv's AVFoundation output shows what the decoder gives it, so interlaced video
    /// showed comb lines. The filter only touches frames marked interlaced (progressive video
    /// passes unchanged) and needs frames in memory, so VideoToolbox decodes in its copying mode for
    /// it, cheap at this size; anything bigger keeps zero-copy and no filter.
    private func updateDeinterlace(height: Int) {
        guard handle != nil, height > 0 else { return }
        let wanted = height <= 576
        guard wanted != deinterlacing else { return }
        deinterlacing = wanted
        // After the decoder resets gave up on hardware, software stays (its frames take the filter as
        // they are): only the filter changes then.
        let onHardware = decoderResets < Self.maxDecoderResets
        if wanted {
            // The copying decoder first: the filter can't take zero-copy frames.
            if onHardware { set("hwdec", hardwareDecoder) }
            set("vf", "lavfi=[bwdif=mode=send_frame:deint=interlaced]")
        } else {
            set("vf", "")
            if onHardware { set("hwdec", hardwareDecoder) }
        }
    }
    private func applyTextWatch() {
        guard let handle else { return }
        let watch = Self.textWatch
        if watchesText {
            Self.calls.async { mpv_observe_property(handle.raw, watch, "sub-text", MPV_FORMAT_STRING) }
        } else {
            Self.calls.async { _ = mpv_unobserve_property(handle.raw, watch) }
            if !subtitleText.isEmpty { subtitleText = "" }
        }
    }
    private func hideText() {
        for (name, value) in [("sub-color", "#00000000"), ("sub-border-color", "#00000000"), ("sub-shadow-offset", "0"),
                              ("sub-back-color", "#00000000"), ("sub-ass-override", "force")] { set(name, value) }
    }
    /// The picture off in the background (mpv's Metal layer can't draw there) and back.
    func showVideo(_ on: Bool) {
        // With no sound to go on with, mpv takes a picture turned off for the end of the video ("The stream ended
        // early" on coming back): it waits paused instead, and goes on once it's seen again.
        if on, pausedAway { play() }
        if !on, audioID == nil {
            if state == .playing { pause(); pausedAway = true }
            return
        }
        videoOn = on
        set("vid", on ? "auto" : "no")
        // The phone may have turned meanwhile.
        if on { fitGPUOutput(); pictureMayShow() }
    }

    /// Smooth motion at 60 or 120 Hz (0 off): frames timed to the screen's refresh, so pans and
    /// handheld shots don't judder. Where the refresh is a whole multiple of the video's rate (120 Hz
    /// for 24 fps, 60 or 120 for 30 and 60) each frame simply holds for the same number of refreshes,
    /// judder-free with nothing to compute; only where it isn't (60 Hz for 24 fps) are frames blended,
    /// with the cheapest blend there is (oversample).
    func setSmooth(_ rate: Int, fps: Double = 0) {
        videoFPS = fps
        // Only the GPU output times frames to the screen; AVFoundation's layer does that itself.
        guard sampleLayer == nil else { return }
        for (name, value) in Self.smoothOptions(rate, fps: fps) { set(name, value) }
    }
    /// Super Resolution: AMD's FSR (light, any video) or Anime4K (line art: the same small network
    /// AetherEngine's line-art upscaling runs), as mpv user shaders. They need the GPU output, which
    /// the player moves mpv to while it's on; they run only where the picture is scaled up 1.2x or
    /// more (720p and below on a phone), so a 1080p video costs nothing extra.
    func setSuperResolution(_ mode: String) {
        superResolution = mode
        guard sampleLayer == nil else { return }
        set("glsl-shaders", Self.shaders(mode))
    }
    nonisolated static func shaders(_ mode: String) -> String {
        let names: [String] = switch mode {
        case "fsr": ["FSR"]
        case "anime": ["Anime4K_Clamp_Highlights", "Anime4K_Restore_CNN_S", "Anime4K_Upscale_CNN_x2_S"]
        default: []
        }
        return names.compactMap { Bundle.main.path(forResource: $0, ofType: "glsl") }.joined(separator: ":")
    }
    /// The video's frame rate as the server reports it (0: not known yet).
    private var videoFPS = 0.0
    nonisolated static func smoothOptions(_ rate: Int, fps: Double) -> [(String, String)] {
        guard rate > 0 else { return [("interpolation", "no"), ("video-sync", "audio")] }
        let ratio = fps > 1 ? Double(rate) / fps : 0
        // 23.976 fps at 120 Hz is 5.005 refreshes a frame: display-resample plays it 0.1% faster to fit.
        let whole = ratio >= 1 && abs(ratio - ratio.rounded()) < 0.02
        return [("display-fps-override", String(rate)), ("video-sync", "display-resample"),
                ("interpolation", whole ? "no" : "yes"), ("tscale", "oversample")]
    }

    /// Every call into a running mpv goes through this queue, in order and off the main thread, as
    /// Streamyfin's player sends them. mpv's AVFoundation output sets its layer up on the main thread
    /// as a video starts; a call made from the main thread at that moment waited on mpv while mpv
    /// waited on the main thread: the player froze on its spinner (now and then, at 0% CPU).
    nonisolated private static let calls = DispatchQueue(label: "twildiary.jellyspace.mpv", qos: .userInitiated)

    private func set(_ name: String, _ value: String) {
        guard let handle else { return }
        Self.calls.async { mpv_set_property_string(handle.raw, name, value) }
    }

    private func command(_ args: [String]) {
        guard let handle else { return }
        Self.calls.async {
            var cargs: [UnsafePointer<CChar>?] = args.map { UnsafePointer(strdup($0)) } + [nil]
            defer { for pointer in cargs { free(UnsafeMutablePointer(mutating: pointer)) } }
            let result = mpv_command(handle.raw, &cargs)
            // Only which command it was: its arguments hold the file's address and key.
            if result < 0 { Self.log.error("\(args.first ?? "", privacy: .public) failed: \(String(cString: mpv_error_string(result)), privacy: .public)") }
        }
    }

    private func updateState() {
        let now: PlaybackState
        if !loaded { now = handle == nil && pending == nil ? .idle : .loading }
        else if ended { now = .ended }
        else if paused { now = .paused }
        else { now = .playing }
        if now != state { state = now }
    }

    private func apply(_ change: JellyMPVChange) {
        switch change {
        case .time(let value): if value.isFinite && value >= 0 { time = value }
        case .duration(let value): if value.isFinite && value >= 0 { duration = value }
        case .paused(let value): paused = value; updateState()
        case .buffering(let value): buffering = value
        case .ended(let value): ended = value; updateState()
        case .width(let value): if videoSize.width != CGFloat(value) { videoSize.width = CGFloat(value) }
        case .height(let value):
            if videoSize.height != CGFloat(value) { videoSize.height = CGFloat(value) }
            updateDeinterlace(height: value)
            fitGPUOutput()
        case .tracks(let audio, let subtitles, let aid, let sid):
            if audio.map(\.id) != audioTracks.map(\.id) { audioTracks = audio }
            if subtitles.map(\.id) != subtitleTracks.map(\.id) { subtitleTracks = subtitles }
            if aid != audioID { audioID = aid }
            if sid != subtitleID { subtitleID = sid }
        case .subtitleText(let text):
            if text != subtitleText { subtitleText = text }
        case .log(let line):
            log = Array((log + [line]).suffix(4))
            // mpv's warnings and errors in the phone's log too (Console), for a video it can't play.
            Self.log.notice("mpv: \(line, privacy: .public)")
        case .failed(let reason):
            cannotOpen = !loaded
            failure = ([reason] + log.suffix(1)).joined(separator: "\n")
        case .lost:
            cannotOpen = false
            Self.log.error("the connection was given up on at \(self.time, privacy: .public) s")
            failure = "The connection to your server was lost."
        case .loaded:
            loaded = true; buffering = false
            updateState()
            if hidesText { hideText() }
            for subtitle in pendingSubtitles {
                command(["sub-add", JellyMPVStream.scheme + subtitle.url.absoluteString, "auto", subtitle.name ?? "Subtitles", subtitle.language ?? ""])
            }
            pendingSubtitles = []
        }
    }

    /// jellyfin://<address>: mpv reads the file through JellyMPVStream (the FFmpeg mpv runs on in this
    /// app is AetherEngine's, which has no network of its own).
    nonisolated private static func addJellyfinProtocol(_ raw: OpaquePointer, feed: JellyMPVFeed) {
        mpv_stream_cb_add_ro(raw, "jellyfin", Unmanaged.passUnretained(feed).toOpaque()) { user, uri, info in
            guard let user, let uri, let info else { return MPV_ERROR_LOADING_FAILED.rawValue }
            let text = String(cString: uri)
            guard text.hasPrefix(JellyMPVStream.scheme), let url = URL(string: String(text.dropFirst(JellyMPVStream.scheme.count))),
                  let stream = JellyMPVStream(url: url, feed: Unmanaged<JellyMPVFeed>.fromOpaque(user).takeUnretainedValue())
            else { return MPV_ERROR_LOADING_FAILED.rawValue }
            info.pointee.cookie = Unmanaged.passRetained(stream).toOpaque()
            info.pointee.read_fn = { cookie, buffer, count in
                guard let cookie, let buffer else { return -1 }
                return Unmanaged<JellyMPVStream>.fromOpaque(cookie).takeUnretainedValue().read(into: buffer, count: count)
            }
            info.pointee.seek_fn = { cookie, offset in
                guard let cookie else { return Int64(MPV_ERROR_GENERIC.rawValue) }
                return Unmanaged<JellyMPVStream>.fromOpaque(cookie).takeUnretainedValue().seek(to: offset)
            }
            info.pointee.size_fn = { cookie in
                guard let cookie else { return Int64(MPV_ERROR_UNSUPPORTED.rawValue) }
                return Unmanaged<JellyMPVStream>.fromOpaque(cookie).takeUnretainedValue().length
            }
            info.pointee.cancel_fn = { cookie in
                guard let cookie else { return }
                Unmanaged<JellyMPVStream>.fromOpaque(cookie).takeUnretainedValue().cancel()
            }
            info.pointee.close_fn = { cookie in
                guard let cookie else { return }
                Unmanaged<JellyMPVStream>.fromOpaque(cookie).release()
            }
            return 0
        }
    }

    // MARK: The event thread

    nonisolated private static func readEvents(_ handle: JellyMPVHandle, deliver: @escaping @Sendable @MainActor (JellyMPVChange) -> Void) {
        let thread = Thread {
            var lastTime = -1.0
            while true {
                guard let event = mpv_wait_event(handle.raw, -1)?.pointee else { continue }
                if event.event_id == MPV_EVENT_SHUTDOWN { break }
                var change: JellyMPVChange?
                switch event.event_id {
                case MPV_EVENT_FILE_LOADED:
                    lastTime = -1
                    change = .loaded
                case MPV_EVENT_LOG_MESSAGE:
                    if let message = event.data?.assumingMemoryBound(to: mpv_event_log_message.self).pointee,
                       let prefix = message.prefix, let level = message.level, let text = message.text {
                        let line = "[\(String(cString: prefix))] \(String(cString: level)): \(String(cString: text))"
                        change = .log(line.replacing(/(?i)api_?key=[^&\s]+/, with: "ApiKey=…").trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                case MPV_EVENT_END_FILE:
                    if let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee, end.reason == MPV_END_FILE_REASON_ERROR {
                        change = .failed("mpv couldn't open this video: " + String(cString: mpv_error_string(end.error)))
                    }
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self).pointee,
                          let cName = property.name else { break }
                    let name = String(cString: cName)
                    let number = property.format == MPV_FORMAT_DOUBLE ? property.data?.assumingMemoryBound(to: Double.self).pointee : nil
                    let flag = property.format == MPV_FORMAT_FLAG ? property.data.map { $0.assumingMemoryBound(to: Int32.self).pointee != 0 } : nil
                    let integer = property.format == MPV_FORMAT_INT64 ? property.data.map { Int($0.assumingMemoryBound(to: Int64.self).pointee) } : nil
                    let string = property.format == MPV_FORMAT_STRING
                        ? property.data?.assumingMemoryBound(to: UnsafeMutablePointer<CChar>?.self).pointee.map { String(cString: $0) } : nil
                    switch name {
                    case "time-pos":
                        // Ten times a second, as AetherEngine's clock.
                        if let number, abs(number - lastTime) >= 0.1 { lastTime = number; change = .time(number) }
                    case "duration": if let number { change = .duration(number) }
                    case "pause": if let flag { change = .paused(flag) }
                    case "paused-for-cache": if let flag { change = .buffering(flag) }
                    // The end, unless reading the file was given up on (which mpv takes for the end).
                    case "eof-reached": change = flag == true && handle.feed.lost ? JellyMPVChange.lost : JellyMPVChange.ended(flag ?? false)
                    case "width": if let integer { change = .width(integer) }
                    case "height": if let integer { change = .height(integer) }
                    case "track-list", "aid", "sid": change = Self.tracks(handle.raw)
                    case "sub-text": change = .subtitleText(string ?? "")
                    default: break
                    }
                default:
                    break
                }
                if let change {
                    DispatchQueue.main.async { MainActor.assumeIsolated { deliver(change) } }
                }
            }
            mpv_terminate_destroy(handle.raw)
            // mpv is gone: the layer it drew into can go too (let go of on the main thread, as views are).
            DispatchQueue.main.async { withExtendedLifetime(handle) {} }
        }
        thread.name = "mpv events"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    /// The audio and subtitle tracks, read from mpv's track list.
    nonisolated private static func tracks(_ raw: OpaquePointer) -> JellyMPVChange {
        var audio: [TrackInfo] = [], subtitles: [TrackInfo] = []
        var aid: Int?, sid: Int?
        let count = int(raw, "track-list/count") ?? 0
        for index in 0..<count {
            let base = "track-list/\(index)/"
            guard let type = string(raw, base + "type"), let id = int(raw, base + "id") else { continue }
            let name = string(raw, base + "title") ?? ""
            let track = TrackInfo(id: id, name: name, codec: string(raw, base + "codec") ?? "",
                                  language: string(raw, base + "lang"), channels: int(raw, base + "demux-channel-count") ?? 0,
                                  isDefault: string(raw, base + "default") == "yes", isForced: string(raw, base + "forced") == "yes",
                                  isHearingImpaired: string(raw, base + "hearing-impaired") == "yes",
                                  isCommentary: Self.isCommentary(name),
                                  isVisualImpaired: string(raw, base + "visual-impaired") == "yes" || Self.isDescription(name),
                                  isExternal: string(raw, base + "external") == "yes")
            let selected = string(raw, base + "selected") == "yes"
            switch type {
            case "audio": audio.append(track); if selected { aid = id }
            case "sub": subtitles.append(track); if selected { sid = id }
            default: break
            }
        }
        return .tracks(audio: audio, subtitles: subtitles, aid: aid, sid: sid)
    }
    /// mpv doesn't say which tracks are commentaries (nor, in most files, which describe the picture for
    /// people who can't see it), so they're known by their names.
    nonisolated static func isCommentary(_ name: String) -> Bool { name.localizedCaseInsensitiveContains("commentary") }
    nonisolated static func isDescription(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("audio description") || name.localizedCaseInsensitiveContains("descriptive audio")
    }
    nonisolated private static func string(_ raw: OpaquePointer, _ name: String) -> String? {
        guard let value = mpv_get_property_string(raw, name) else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }
    nonisolated private static func int(_ raw: OpaquePointer, _ name: String) -> Int? {
        var value: Int64 = 0
        return mpv_get_property(raw, name, MPV_FORMAT_INT64, &value) >= 0 ? Int(value) : nil
    }
}

/// A file on the server as mpv reads it: ranges of it fetched over HTTP as mpv asks (4 MB at a
/// time; mpv's own cache reads ahead of the picture). A separate subtitle file comes whole. mpv calls
/// read, seek and size from one thread, and cancel from any.
final class JellyMPVStream: @unchecked Sendable {
    static let scheme = "jellyfin://"
    private static let chunk: Int64 = 4 << 20

    private let url: URL
    private var position: Int64 = 0
    /// The file's length (-1 until the server has said).
    private(set) var length: Int64 = -1
    /// The pieces fetched last, most recently read last. One piece at a time wasn't enough: in a file
    /// whose audio and video lie far apart, mpv reads from two places in turn, and every turn fetched
    /// 4 MB again for a few kilobytes: the video never started (nothing loaded ahead on the bar)
    /// while AetherEngine, reading its own way, played it. Eight pieces (32 MB) hold both places.
    private var pieces: [(start: Int64, data: Data)] = []
    private static let keptPieces = 8
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    private var isCancelled: Bool { lock.withLock { cancelled } }
    /// Wakes a wait between two tries (see fetch) when mpv cancels.
    private let wake = DispatchSemaphore(value: 0)
    private let feed: JellyMPVFeed?
    /// A separate subtitle file: Jellyfin converts it and sends it whole (its subtitle route takes no
    /// ranges and answers 200), so asking for a range of it never worked and none loaded on mpv.
    private let whole: Bool
    static func servedWhole(_ url: URL) -> Bool { url.path(percentEncoded: false).contains("/Subtitles/") }
    /// How long a dropped connection is tried again for: as long as mpv's own network streams wait
    /// (its network-timeout). mpv plays what it has read ahead, then shows it's loading.
    private static let patience: TimeInterval = 60

    /// Opens it with its first piece (which also gives its length); nil when the server won't serve it.
    init?(url: URL, feed: JellyMPVFeed? = nil) {
        self.url = url
        self.feed = feed
        whole = Self.servedWhole(url)
        guard let first = fetch(from: 0, patient: false) else { return nil }
        if !first.isEmpty { pieces = [(0, first)] }
    }

    func read(into out: UnsafeMutablePointer<CChar>, count: UInt64) -> Int64 {
        if length >= 0, position >= length { return 0 }
        let piece: (start: Int64, data: Data)
        if let at = pieces.firstIndex(where: { position >= $0.start && position < $0.start + Int64($0.data.count) }) {
            piece = pieces.remove(at: at)
        } else {
            guard let data = fetch(from: position, patient: true) else {
                // Given up on, not asked to stop: mpv would take it for the end of the file.
                if !whole, !isCancelled { feed?.lost = true }
                return -1
            }
            if !whole { feed?.lost = false }
            if data.isEmpty { return 0 }
            piece = (position, data)
        }
        pieces.append(piece)
        if pieces.count > Self.keptPieces { pieces.removeFirst() }
        let offset = Int(position - piece.start)
        let taken = min(Int(min(count, UInt64(Int.max))), piece.data.count - offset)
        piece.data.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { memcpy(out, base + offset, taken) }
        }
        position += Int64(taken)
        return Int64(taken)
    }

    func seek(to offset: Int64) -> Int64 {
        guard offset >= 0, length < 0 || offset <= length else { return Int64(MPV_ERROR_GENERIC.rawValue) }
        position = offset
        return offset
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = task
        lock.unlock()
        running?.cancel()
        wake.signal()
    }

    static func validRange(_ response: HTTPURLResponse, start: Int64, limit: Int) -> (count: Int, total: Int64?)? {
        guard response.statusCode == 206, start >= 0, response.expectedContentLength <= Int64(limit),
              let range = response.value(forHTTPHeaderField: "Content-Range"),
              range.lowercased().hasPrefix("bytes ") else { return nil }
        let parts = range.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, Int64(bounds[0]) == start, let end = Int64(bounds[1]),
              end >= start, end - start < Int64(limit) else { return nil }
        let total = Int64(parts[1])
        guard parts[1] == "*" || (total ?? 0) > end else { return nil }
        return (Int(end - start) + 1, total)
    }

    /// The piece starting here (empty past the end); nil when it couldn't be had. While it plays
    /// (`patient`) a dropped connection, or a server busy or restarting, is tried again, a little longer
    /// apart each time.
    private func fetch(from start: Int64, patient: Bool) -> Data? {
        let until = Date.now.addingTimeInterval(Self.patience)
        var pause = 1.0
        while true {
            switch ask(from: start) {
            case .piece(let data): return data
            case .refused: return nil
            case .dropped:
                guard !isCancelled, Date.now < until, patient || (!whole && pause <= 1) else { return nil }
                _ = wake.wait(timeout: .now() + pause)
                pause = min(pause * 2, 8)
            }
        }
    }
    private enum Answer { case piece(Data), refused, dropped }
    /// Asks the server once.
    private func ask(from start: Int64) -> Answer {
        if isCancelled { return .refused }
        var request = URLRequest(url: url)
        if !whole {
            guard start <= Int64.max - Self.chunk else { return .refused }
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            request.setValue("bytes=\(start)-\(start + Self.chunk - 1)", forHTTPHeaderField: "Range")
        }
        // A range is the piece asked for and no more; a subtitle file comes whole (a few MB at most).
        let result = JellyMPVFetch(start: whole ? nil : start, limit: whole ? 32 << 20 : Int(Self.chunk))
        let task = JellyMPVLoader.shared.start(request, result)
        // A cancel that came between the check above and this was missed (there was no task to cancel
        // yet), and the reader waited out the whole request: applied now.
        lock.lock(); self.task = task; let late = cancelled; lock.unlock()
        if late { task.cancel() }
        result.done.wait()
        lock.lock(); self.task = nil; lock.unlock()
        guard let response = result.response, !result.failed else { return .dropped }
        // Busy, or restarting behind a proxy: worth asking again.
        if [408, 429, 500, 502, 503, 504].contains(response.statusCode) { return .dropped }
        // More than was asked for (stopped as it came): not a piece to play from.
        if result.oversized { return .refused }
        let body: Data? = result.data
        if whole {
            guard (200..<300).contains(response.statusCode), let data = body else { return .refused }
            length = Int64(data.count)
            // All of it is the first piece; nothing follows it.
            return .piece(start == 0 ? data : Data())
        }
        if response.statusCode == 416 {
            guard let header = response.value(forHTTPHeaderField: "Content-Range"),
                  header.lowercased().hasPrefix("bytes */"), let total = Int64(header.dropFirst(8)),
                  total >= 0, start >= total, length < 0 || length == total else { return .refused }
            length = total
            return .piece(Data())
        }
        guard let range = Self.validRange(response, start: start, limit: Int(Self.chunk)),
              let data = body else { return .refused }
        guard data.count == range.count else { return data.count < range.count ? .dropped : .refused }
        if let total = range.total {
            guard length < 0 || length == total else { return .refused }
            length = total
        }
        return .piece(data)
    }
}

/// One answer from the server, handed from URLSession's thread to the reading one (which waits on
/// `done`).
private final class JellyMPVFetch: @unchecked Sendable {
    /// A range was asked for: only a 206 is let in.
    let start: Int64?
    /// The most bytes it may bring.
    let limit: Int
    var data = Data()
    var response: HTTPURLResponse?
    var failed = false
    /// Stopped at its headers (not a range answer) or as it passed `limit`.
    var stopped = false
    var oversized = false
    let done = DispatchSemaphore(value: 0)
    init(start: Int64?, limit: Int) { self.start = start; self.limit = limit }
}

/// The reader's requests, checked as their answers come instead of once they've arrived whole. A range
/// asked for and answered with anything but 206 (a server or proxy sending the whole movie with 200) is
/// cancelled at its headers, and no answer may grow past what was asked for: the 4 MB request used to
/// take the whole file into memory before its status was looked at.
private final class JellyMPVLoader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = JellyMPVLoader()
    private(set) var session: URLSession!
    private let lock = NSLock()
    private var fetches: [Int: JellyMPVFetch] = [:]

    private override init() {
        super.init()
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }
    func start(_ request: URLRequest, _ fetch: JellyMPVFetch) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.withLock { fetches[task.taskIdentifier] = fetch }
        task.resume()
        return task
    }
    private func fetch(for task: URLSessionTask) -> JellyMPVFetch? { lock.withLock { fetches[task.taskIdentifier] } }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let fetch = fetch(for: dataTask) else { return .cancel }
        let http = response as? HTTPURLResponse
        fetch.response = http
        let promised = response.expectedContentLength
        if let start = fetch.start {
            guard let http, let range = JellyMPVStream.validRange(http, start: start, limit: fetch.limit),
                  promised < 0 || promised == Int64(range.count) else { fetch.stopped = true; return .cancel }
        }
        if promised > Int64(fetch.limit) { fetch.stopped = true; fetch.oversized = true; return .cancel }
        return .allow
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let fetch = fetch(for: dataTask) else { return }
        guard !fetch.stopped, data.count <= fetch.limit - fetch.data.count else {
            fetch.stopped = true; fetch.oversized = true
            dataTask.cancel()
            return
        }
        fetch.data.append(data)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let fetch = lock.withLock({ fetches.removeValue(forKey: task.taskIdentifier) }) else { return }
        fetch.failed = error != nil && !fetch.stopped
        fetch.done.signal()
    }
}

/// Holds the screen at a refresh rate while smooth motion is on (a display link asking for it; the
/// frames themselves come from mpv). 0 lets iOS choose again.
@MainActor final class JellyRefreshRate {
    private var link: CADisplayLink?
    private let target = JellyRefreshTarget()

    func hold(_ rate: Int) {
        link?.invalidate()
        link = nil
        guard rate > 0 else { return }
        target.owner = self
        let link = CADisplayLink(target: target, selector: #selector(JellyRefreshTarget.tick(_:)))
        let hz = Float(rate)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        link.add(to: .main, forMode: .common)
        self.link = link
    }
}
private final class JellyRefreshTarget: NSObject {
    /// The holder: once it's gone without letting the rate go (a player torn down another way), the
    /// link ends itself, instead of holding the screen at 120 Hz for as long as the app ran.
    weak var owner: JellyRefreshRate?
    @objc func tick(_ link: CADisplayLink) { if owner == nil { link.invalidate() } }
}

/// The Metal layer mpv draws into. MoltenVK sets a 1×1 drawable to finish a presentation early, which
/// flickers and can stick; such sizes are ignored (mpv's own workaround).
final class JellyMPVLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
    }
}

final class JellyMPVSurfaceView: UIView {
    override class var layerClass: AnyClass { JellyMPVLayer.self }
    /// Tells the player of a new size (mpv doesn't hear of it: see fitGPUOutput).
    var resized: (() -> Void)?
    private var laidOut = CGSize.zero
    /// The drawable follows the view's size: it's set once as mpv starts, and once MoltenVK has set it
    /// iOS stops following the view.
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let layer = layer as? CAMetalLayer else { return }
        Self.fit(layer)
        guard bounds.size != laidOut else { return }
        laidOut = bounds.size
        resized?()
    }
    /// The drawable at the layer's size in pixels (a no-op when it already is).
    static func fit(_ layer: CAMetalLayer) {
        let size = CGSize(width: (layer.bounds.width * layer.contentsScale).rounded(), height: (layer.bounds.height * layer.contentsScale).rounded())
        if size.width > 1, size.height > 1, size != layer.drawableSize { layer.drawableSize = size }
    }
}

/// The view AVFoundation shows mpv's frames in.
final class JellyMPVSampleView: UIView {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
}

/// The picture: a view backed by an AVSampleBufferDisplayLayer (or, with smooth motion on, a Metal
/// layer), mpv started on it. A change between the two needs a new view and a new mpv: the player
/// gives the surface a new identity and opens the video again where it was.
struct JellyMPVSurface: UIViewRepresentable {
    let player: JellyMPV
    let smooth: Int
    /// The GPU output (smooth motion or Super Resolution on), else AVFoundation's.
    let gpu: Bool
    let fill: JellyFill
    @Environment(\.displayScale) private var displayScale

    func makeUIView(context: Context) -> UIView {
        if gpu {
            let view = JellyMPVSurfaceView()
            view.backgroundColor = .black
            if let layer = view.layer as? CAMetalLayer {
                layer.contentsScale = displayScale
                layer.framebufferOnly = true
                layer.backgroundColor = UIColor.black.cgColor
                view.resized = { [weak player] in player?.fitGPUOutput() }
                player.start(layer: layer, smooth: smooth)
            }
            return view
        }
        let view = JellyMPVSampleView()
        view.backgroundColor = .black
        if let layer = view.layer as? AVSampleBufferDisplayLayer {
            layer.backgroundColor = UIColor.black.cgColor
            layer.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
            player.start(layer: layer, smooth: 0)
        }
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {
        (view.layer as? AVSampleBufferDisplayLayer)?.videoGravity = fill == .fill ? .resizeAspectFill : .resizeAspect
    }
}
