import SwiftUI
import WebKit

/// Cines' one video player: YouTube's own embedded player (the IFrame API) in a web view, as
/// YouTube's terms allow; nothing is downloaded. Set up as YouTubePlayerKit 2.0.5 sets its player
/// up: the page is loaded with `https://<bundle id>` as its address and that same `origin` given to
/// the player (YouTube refuses embeds that don't say which app they're in), inline playback, and no
/// tap needed to start. One web view serves the whole feed: the page on screen holds it and a swipe
/// loads the next video into it, rather than a web view per clip.
///
/// No YouTube controls or buttons over the video (owner's call, 25 Nov 2026), done the way
/// youtube_player_flutter 4.0.0 does it on iOS (`PlayerHost.swift`, `frame_script.dart`,
/// `element.dart`): YouTube's controls are off and taps don't reach its player ("custom controls":
/// the page's own tap pauses and plays), and a style sheet injected into YouTube's embed frame at
/// document start (a WKUserScript in every frame, so it never flashes) hides YouTube's own parts:
/// its logo, title, channel, Share, Watch later, "More videos", related videos, end screen and info
/// cards (youtube_player_flutter's list), plus the controls bars, big play button and spinner
/// (added here; not in its list). YouTube doesn't document these names, so one may stop matching
/// when YouTube changes its player, and hiding them is outside YouTube's terms (a personal app).
@MainActor @Observable final class CinesPlayer {
    /// The video playing (or about to).
    private(set) var current: String?
    private(set) var progress: Double = 0
    /// How much of the clip has played, 0 to 1, and more once it goes round again.
    private(set) var watched: Double = 0
    /// The clip's length in seconds (0 until YouTube says).
    private(set) var duration: Double = 0
    private(set) var playing = false { didSet { if !playing { sincePlay = 0; if pictured != .none { pictured = .none } } } }
    /// Whether the video's own picture has come. It says it's playing up to a second before (26 Dec 2026: the clip's
    /// still went at once, and a blur was left in its place): the still stays under it a while longer.
    enum Picture { case none, coming, there }
    private(set) var pictured = Picture.none
    /// Seconds played since it last started.
    @ObservationIgnored private var sincePlay = 0.0
    /// Paused (a tap, or leaving the page).
    private(set) var paused = false
    /// The clips the player refused (embedding switched off, removed).
    private(set) var refused = Set<String>()
    var muted = true { didSet { if muted != oldValue { run(muted ? "player.mute()" : "player.unMute()") } } }
    /// Starts again at its end, as a reel does (Cines); off for a title's trailer, which then ends.
    var loops = true
    /// Played to its end (with `loops` off).
    private(set) var ended = false
    /// Twice as fast, while a finger holds the video.
    var fast = false { didSet { if fast != oldValue { run("player.setPlaybackRate(\(fast ? 2 : 1))") } } }
    /// Sound on as soon as it plays (YouTube's player often won't start unmuted on its own, so it
    /// starts muted and turns the sound on once it's playing).
    var unmutesOnStart = false
    /// Asks YouTube to play again whenever it holds the video loaded but unstarted or cued (a title's
    /// trailer sometimes loaded and then sat waiting for a tap inside the video).
    var keepsStarting = false

    @ObservationIgnored private var ready = false
    @ObservationIgnored private var started = false
    /// Kept here: a web view holds its delegate weakly.
    @ObservationIgnored private lazy var watcher = CinesPageWatcher(owner: self)
    @ObservationIgnored private var away = false
    @ObservationIgnored private var made: WKWebView?
    /// Where the player belongs while a page over that one has it.
    @ObservationIgnored fileprivate(set) weak var home: UIView?
    /// Loads the page again when it doesn't get ready (see waitForPage).
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var tries = 0
    /// Reloads of a clip that hasn't played since.
    @ObservationIgnored private var stuck = 0
    /// Where the clip was as iOS closed the page, in seconds.
    @ObservationIgnored private var resumeAt = 0.0
    /// Each clip handed to the page, by number: what the page still says of the one before isn't about this one.
    @ObservationIgnored private var turn = 0
    /// The clip is in the page (one asked for while the page is out of sight waits until it's back).
    @ObservationIgnored private var loaded = false
    /// Seconds of the clip that played, and where it was last heard to be: a drag along the bar isn't watching.
    @ObservationIgnored private var played = 0.0
    @ObservationIgnored private var heardAt = 0.0
    /// How long each load of the page may take to get ready, in seconds. After the last, it goes on
    /// only for a clip that's wanted now.
    @ObservationIgnored var patience: [Double] = [6, 10, 20]
    /// The page (a test gives its own).
    @ObservationIgnored var page: () -> String = { CinesPlayer.html }
    /// Made on first use, then kept for the whole feed.
    var web: WKWebView {
        if let made { return made }
        let web = makeWeb()
        made = web
        return web
    }

    /// Back into its own page, a moment before the one over it goes (the page itself hears of it only then).
    func goHome() {
        guard let home, let made, made.superview !== home else { return }
        home.addSubview(made)
        home.setNeedsLayout()
    }

    static var origin: String { "https://" + (Bundle.main.bundleIdentifier?.lowercased() ?? "twildiary") }

    /// Plays a clip (muted until Sound is turned on).
    /// The video's picture is up: playing for a moment already (YouTube reports playing a little
    /// before its first frames, black until then).
    var pictureShowing: Bool { playing && progress * duration > 0.3 }
    func play(_ id: String) {
        guard id != current else { if !away { resume() }; return }
        fast = false
        current = id
        stuck = 0
        resumeAt = 0
        progress = 0
        watched = 0; played = 0; heardAt = 0
        duration = 0
        playing = false
        paused = false
        ended = false
        loaded = false
        guard ready else { start(); return }
        load(id)
    }
    /// The page and YouTube's player loaded ahead, nothing played (a title page with a trailer
    /// gets it ready, so a tap starts the video at once).
    func prepare() { start() }
    /// The clip loaded again from the start and asked to play (a start YouTube didn't take).
    func reload() {
        guard let current else { return }
        ended = false
        guard ready else { start(); return }
        // Loaded again twice and still not playing: the page itself anew, not the same player once more.
        stuck += 1
        guard stuck < 3 else { stuck = 0; freshPage(); return }
        load(current)
        run("player.playVideo()")
    }
    /// To this point of the clip (0 to 1): the bar at the bottom, dragged.
    func seek(to fraction: Double) {
        guard duration > 0 else { return }
        let value = min(1, max(0, fraction))
        progress = value
        heardAt = value * duration
        run("player.seekTo(\(value * duration), true)")
    }
    /// Once more from the start (a clip that played to its end).
    func replay() {
        guard current != nil, !away else { return }
        ended = false; paused = false
        run("player.seekTo(0, true);player.playVideo()")
    }
    func toggle() {
        guard current != nil else { return }
        if paused { resume() } else { paused = true; run("player.pauseVideo()") }
    }
    /// Leaving the page (a title's page pushed over it, or back to Home).
    func leave() {
        away = true
        run("player.pauseVideo()")
    }
    func back() {
        guard away else { return }
        away = false
        resume()
    }
    func stop() {
        run("player.stopVideo()")
        // Nothing the page says from here on counts, nor may it turn the sound on.
        turn += 1
        loaded = false
        unmutesOnStart = false
        current = nil
        progress = 0
        playing = false; paused = false; ended = false
    }
    private func resume() {
        paused = false; ended = false
        // The page went meanwhile (see pageClosed): loaded again, it plays the clip by itself.
        guard ready else { if current != nil { start() }; return }
        // Asked for while it was out of sight: now.
        guard loaded else { if let current { load(current, at: resumeAt) }; return }
        run("player.playVideo()")
    }
    private func load(_ id: String, at seconds: Double = 0) {
        // Out of sight, nothing starts: YouTube often let the pause sent after it go, and it played on, heard
        // from another page.
        guard !away else { resumeAt = seconds; loaded = false; return }
        resumeAt = 0
        loaded = true
        turn += 1
        heardAt = seconds
        // The id was checked against YouTube's id characters when the feed read it.
        run("turn=\(turn);player.loadVideoById('\(id)',\(max(0, seconds)));" + (muted ? "player.mute();" : "player.unMute();"))
    }
    private func run(_ script: String) {
        guard ready else { return }
        web.evaluateJavaScript("try{" + script + "}catch(e){}", completionHandler: nil)
    }

    // MARK: The page

    private func start() {
        guard !started, !ready else { return }
        started = true
        web.loadHTMLString(page(), baseURL: URL(string: Self.origin))
        waitForPage(patience[min(tries, patience.count - 1)])
    }
    /// The page isn't always ready in the end: YouTube's script didn't load, or its player never
    /// answered. Every retry asked a page that wasn't there, so no trailer started until the app was
    /// opened again. It's loaded again instead, with longer to get ready each time.
    private func waitForPage(_ seconds: Double) {
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, !self.ready else { return }
            self.started = false
            self.tries += 1
            if self.tries < self.patience.count || (self.current != nil && !self.away) { self.start() } else { self.tries = 0 }
        }
    }
    /// iOS closed the web page (it does, for memory, mostly in the background). The player went on as
    /// if it were there, and nothing played again.
    fileprivate func pageClosed() {
        resumeAt = progress * duration
        playing = false
        freshPage(wanted: current != nil && !paused && !away)
    }
    private func freshPage(wanted: Bool = true) {
        waiting?.cancel()
        ready = false; started = false; tries = 0; loaded = false
        if wanted { start() }
    }
    fileprivate func received(_ body: Any) {
        guard let message = body as? [String: Any], let event = message["e"] as? String else { return }
        // About the clip before, or one that's been stopped (an error of its blocked the next clip for good).
        if ["state", "time", "error"].contains(event) {
            guard current != nil, loaded else { return }
            if let number = message["n"] as? Int, number != turn { return }
        }
        switch event {
        case "ready":
            ready = true
            waiting?.cancel(); waiting = nil; tries = 0
            if let current { load(current, at: resumeAt) }
        case "state":
            let state = message["v"] as? Int ?? -1
            if state == 1, away { run("player.pauseVideo()"); return } // started after you'd left the page
            if state == 1 { // playing
                playing = true; paused = false; stuck = 0
                if unmutesOnStart { unmutesOnStart = false; muted = false }
            }
            if state == 2 { paused = true } // paused (YouTube's own button, or leaving the page)
            // Loaded but not started (-1) or cued (5): asked to play at once, not at the next retry.
            if keepsStarting, state == -1 || state == 5, current != nil, !away { run("player.playVideo()") }
            if state == 0 {
                // The last moment, which no report came for.
                count(to: duration)
                heardAt = 0
                // Ended: again from the start, as a reel does; a trailer just ends.
                if loops { if !away { run("player.seekTo(0, true);player.playVideo()") } } else { ended = true; playing = false }
            }
        case "time":
            guard let time = message["t"] as? Double, let duration = message["d"] as? Double, duration > 0 else { return }
            if self.duration != duration { self.duration = duration }
            let value = min(1, max(0, time / duration))
            if abs(value - progress) > 0.002 { progress = value }
            count(to: time)
        case "error":
            if let current { refused.insert(current); CinesFeed.markFailed(current) }
        case "apiFailed":
            // No connection, not a refusal (that sent a title's trailer to YouTube's site, and Cines
            // through its clips one after the other): asked for again shortly.
            if !ready { waitForPage(min(2 * Double(tries + 1), patience[min(tries, patience.count - 1)])) }
        default: break
        }
    }

    /// What played since the last report (they come at least twice a second): a jump along the bar doesn't count.
    private func count(to time: Double) {
        let step = time - heardAt
        heardAt = time
        guard step > 0, step < 2.5, duration > 0 else { return }
        played += step
        watched = played / duration
        guard playing, pictured != .there else { return }
        sincePlay += step
        let next: Picture = sincePlay > 1.5 ? .there : sincePlay > 0.3 ? .coming : .none
        if next != pictured { pictured = next }
    }

    private func makeWeb() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsPictureInPictureMediaPlayback = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.preferences.isTextInteractionEnabled = false
        configuration.userContentController.add(CinesMessages(owner: self), name: "cines")
        configuration.userContentController.addUserScript(WKUserScript(source: Self.frameScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = watcher
        web.isOpaque = false
        // Clear, so the title's picture shows round the video where YouTube leaves it bare.
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.bounces = false
        // To the screen's edges: it kept clear of the notch and the home bar, and a clip turned
        // sideways came out smaller than the screen.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        // Taps and swipes belong to the feed (a tap pauses), not to YouTube's player.
        web.isUserInteractionEnabled = false
        web.accessibilityElementsHidden = true
        return web
    }

    /// YouTube's parts to hide, as youtube_player_flutter names them (`element.dart`): logo, watch on
    /// YouTube, title, channel, Share, Watch later, Copy link, "More videos", related videos, end
    /// screen, info cards, context menu. Then ours: the controls bars and their shading, the big play
    /// button, the play/pause flash, YouTube's spinner, the "paid promotion" and branding marks.
    private static let hidden = [
        ".ytp-youtube-button", ".ytp-watermark", ".ytp-small-redirect",
        ".ytp-impression-link", ".watch-on-youtube-button-wrapper",
        ".ytp-title-text", ".ytp-title-link", ".ytmVideoInfoVideoTitle", ".ytwPlayerFullscreenTopControlsFullscreenControlsVideoTitle",
        ".ytp-title-channel", ".ytp-title-channel-logo", ".ytmVideoInfoChannelTitle", ".ytmVideoInfoChannelContainer",
        ".ytp-share-button", ".ytp-watch-later-button", ".ytp-copylink-button", ".fullscreen-action-menu .icon-link",
        ".ytp-pause-overlay", ".ytp-pause-overlay-container", ".fullscreen-watch-next-entrypoint-wrapper",
        "ytm-fullscreen-related-videos-entry-point-view-model", ".ytFullscreenVideoRecommendationsHost",
        ".ytp-videowall-still", ".ytp-modern-videowall-still", ".ytp-suggestion-link", ".ytp-ce-video", ".ytp-ce-playlist",
        ".ytFullscreenVideoRecommendationsRecommendation",
        ".ytp-endscreen-content", ".ytp-ce-element", ".ytp-cards-button", ".ytp-cards-teaser", ".ytp-contextmenu",
        // Not in youtube_player_flutter's list:
        ".ytp-chrome-top", ".ytp-chrome-bottom", ".ytp-gradient-top", ".ytp-gradient-bottom", ".ytp-title",
        ".ytp-large-play-button", ".ytp-bezel", ".ytp-bezel-text-wrapper", ".ytp-spinner", ".ytp-cued-thumbnail-overlay",
        ".ytp-paid-content-overlay", ".iv-branding", ".branding-img-container", ".ytp-overflow-button",
    ]

    /// Runs in every frame from its start; does anything only in YouTube's embed frame, where it adds
    /// the style sheet (and adds it again if the page replaces it). As youtube_player_flutter's
    /// `frame_script.dart`, with the video filling its frame.
    private static var frameScript: String {
        let selectors = hidden.joined(separator: ",")
        return #"""
        (function(){
          var w=window;
          if(w===w.top||w.__cinesFrame||!/^\/embed\//.test(location.pathname)||!/^www\.youtube(-nocookie)?\.com$/.test(location.hostname))return;
          w.__cinesFrame=true;
          var css='SELECTORS{display:none!important}'+
            '.html5-video-player>:not(.html5-video-container){display:none!important}'+
            // Whatever the player is made of (iPhones get YouTube's mobile player, whose play/pause
            // and Share have other names, so they still showed): nothing in the frame is drawn but
            // the video itself (a hidden box's child can still be shown, so the video stays).
            'body *{visibility:hidden!important}video{visibility:visible!important}'+
            '.html5-video-container{width:100%!important;height:100%!important}'+
            // From the frame's own corner: YouTube's iPhone player moves itself clear of the Dynamic Island, and a
            // video over the whole screen sat 59 points to the right (owner's screenshot).
            'video.html5-main-video{position:fixed!important;width:100vw!important;height:100vh!important;left:0!important;top:0!important;margin:0!important;transform:none!important;object-fit:contain!important}';
          function add(){
            var d=document;if(d.getElementById('__cines'))return;
            var s=d.createElement('style');s.id='__cines';s.textContent=css;
            (d.head||d.documentElement).appendChild(s);
          }
          add();
          document.addEventListener('DOMContentLoaded',add);
          w.addEventListener('load',add);
          if(w.MutationObserver){new MutationObserver(add).observe(document.documentElement,{childList:true});}
        })();
        """#.replacingOccurrences(of: "SELECTORS", with: selectors)
    }

    /// The page: YouTube's player, its events sent to the app, and its place in the video every
    /// 0.4 s while it plays (only then: the timer ran all the time, also in the trailer player kept
    /// loaded behind every title page).
    private static var html: String {
        """
        <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover">
        <style>html,body{margin:0;padding:0;background:transparent;width:100%;height:100%;overflow:hidden}#player{position:absolute;top:0;left:0;width:100%;height:100%}</style>
        </head><body><div id="player"></div><script>
        var player,ready=false,tick=null,turn=0;
        function send(m){m.n=turn;try{window.webkit.messageHandlers.cines.postMessage(m)}catch(e){}}
        var tag=document.createElement('script');tag.src="https://www.youtube.com/iframe_api";tag.onerror=function(){send({e:'apiFailed'})};document.head.appendChild(tag);
        function onYouTubeIframeAPIReady(){
          player=new YT.Player('player',{width:'100%',height:'100%',
            playerVars:{playsinline:1,controls:0,rel:0,fs:0,iv_load_policy:3,disablekb:1,enablejsapi:1,autoplay:1,mute:1,origin:'\(origin)'},
            events:{onReady:function(){ready=true;send({e:'ready'})},
                    onStateChange:function(ev){send({e:'state',v:ev.data});if(ev.data==1){if(!tick)tick=setInterval(report,400)}else if(tick){clearInterval(tick);tick=null}},
                    onError:function(ev){send({e:'error',v:ev.data})}}});
        }
        function report(){if(ready&&player.getDuration&&player.getPlayerState()==1){var d=player.getDuration();if(d>0)send({e:'time',t:player.getCurrentTime(),d:d})}}
        </script></body></html>
        """
    }
}

/// The page's messages, held weakly: the web view's content controller keeps its handlers.
@MainActor private final class CinesMessages: NSObject, WKScriptMessageHandler {
    weak var owner: CinesPlayer?
    init(owner: CinesPlayer) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.received(message.body)
    }
}

/// Hears that iOS closed the web page's process.
@MainActor private final class CinesPageWatcher: NSObject, WKNavigationDelegate {
    weak var owner: CinesPlayer?
    init(owner: CinesPlayer) { self.owner = owner }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { owner?.pageClosed() }
}

/// Where the player shows: the page on screen holds the one web view. `holds`: false while another page
/// over this one has it (it stays here until that one takes it, so the video is never missing between).
/// `visits`: that other page, which gives it back as it closes (`goHome`).
struct CinesPlayerHost: UIViewRepresentable {
    let player: CinesPlayer
    var holds = true
    var visits = false
    func makeUIView(context: Context) -> UIView {
        let view = Place()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        attach(to: view)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { attach(to: view) }
    private func attach(to view: UIView) {
        guard holds else { return }
        if !visits { player.home = view }
        let web = player.web
        guard web.superview !== view else { return }
        view.addSubview(web)
        view.setNeedsLayout()
    }
    /// Fits the player once it has a size of its own. (A new place has none yet: the player, made that
    /// small for a moment, was black until it had drawn itself again.)
    private final class Place: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            guard !bounds.isEmpty else { return }
            for web in subviews where web.frame != bounds { web.frame = bounds }
        }
    }
}
