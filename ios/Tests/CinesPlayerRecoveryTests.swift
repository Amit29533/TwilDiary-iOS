import XCTest
import WebKit
@testable import TwilDiary

/// The trailer player's web page doesn't always come up, or stay. These use a page of their own in
/// YouTube's place, so they need no network.
@MainActor final class CinesPlayerRecoveryTests: XCTestCase {
    private var window: UIWindow?
    private static let dead = "<html><body></body></html>"
    private static let offline = "<html><body><script>window.webkit.messageHandlers.cines.postMessage({e:'apiFailed'})</script></body></html>"
    /// Answers as YouTube's player does: ready at once, playing when a video is loaded.
    private static let good = """
    <html><body><script>
    var asked=[];function send(m){window.webkit.messageHandlers.cines.postMessage(m)}
    var player={loadVideoById:function(v,s){asked.push(v+'@'+Math.round(s));send({e:'state',v:1});send({e:'time',t:s+30,d:120})},
      playVideo:function(){send({e:'state',v:1})},pauseVideo:function(){send({e:'state',v:2})},stopVideo:function(){},mute:function(){},unMute:function(){}};
    send({e:'ready'})</script></body></html>
    """

    /// Long waits for a page, for a test that counts loads of a good one: on a busy Mac the first web
    /// page of a run can take longer than the short waits, and is then loaded again as it should be.
    private static let patient: [Double] = [45, 45, 45]
    /// A player whose loads get these pages in turn (the last one again after that).
    private func player(_ pages: [String], patience: [Double] = [0.6, 0.8, 1]) throws -> (CinesPlayer, () -> Int) {
        let player = CinesPlayer(), count = Count()
        player.patience = patience
        player.page = { defer { count.loads += 1 }; return pages[min(count.loads, pages.count - 1)] }
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        player.web.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(player.web); window.isHidden = false
        self.window = window
        return (player, { count.loads })
    }
    private final class Count { var loads = 0 }
    private func becomes(_ seconds: Double = 40, _ done: () -> Bool) async throws -> Bool {
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end { if done() { return true }; try await Task.sleep(for: .milliseconds(50)) }
        return done()
    }
    override func tearDown() async throws { window?.isHidden = true; window = nil }

    func testAPageThatNeverGetsReadyIsLoadedAgain() async throws {
        let (player, loads) = try player([Self.dead, Self.dead, Self.good], patience: [0.6, 0.8, 45])
        player.prepare(); player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.playing }
        XCTAssertTrue(started); XCTAssertEqual(loads(), 3)
        player.stop()
    }
    func testNoConnectionIsntARefusal() async throws {
        let (player, _) = try player([Self.offline, Self.offline, Self.good])
        player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.playing }
        XCTAssertTrue(started, "It plays once the connection is back")
        XCTAssertTrue(player.refused.isEmpty, "A refusal opens YouTube, and Cines skips the clip")
        player.stop()
    }
    func testAPageClosedByIOSComesBackWhereItWas() async throws {
        let (player, loads) = try player([Self.good], patience: Self.patient)
        player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.progress > 0 }
        XCTAssertTrue(started); XCTAssertEqual(loads(), 1)
        player.web.navigationDelegate?.webViewWebContentProcessDidTerminate?(player.web)
        XCTAssertFalse(player.playing)
        let back = try await becomes { player.playing }
        XCTAssertTrue(back); XCTAssertEqual(loads(), 2)
        let asked = try await player.web.evaluateJavaScript("asked.join()") as? String
        XCTAssertEqual(asked, "aqz-KE-bpKQ@30")
        player.stop()
    }
    /// Its still stays until the video's own picture has come, and through the clip starting again at its end
    /// (it went as soon as YouTube said "playing": a blur for up to a second, 26 Dec 2026).
    func testTheStillWaitsForTheVideosPicture() async throws {
        let quiet = Self.good.replacingOccurrences(of: "send({e:'time',t:s+30,d:120})", with: "0")
        let (player, _) = try player([quiet], patience: Self.patient)
        func says(_ message: String) async throws { _ = try await player.web.evaluateJavaScript("send({\(message)});0"); try await Task.sleep(for: .milliseconds(120)) }
        player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.playing }
        XCTAssertTrue(started); XCTAssertEqual(player.pictured, .none, "playing, says YouTube: nothing to see yet")
        try await says("e:'time',t:0.4,d:120"); XCTAssertEqual(player.pictured, .coming)
        try await says("e:'time',t:1.2,d:120"); XCTAssertEqual(player.pictured, .coming, "the still under it a while longer")
        try await says("e:'time',t:1.9,d:120"); XCTAssertEqual(player.pictured, .there)
        try await says("e:'state',v:2"); XCTAssertEqual(player.pictured, .there, "paused: the picture stays")
        try await says("e:'state',v:0"); XCTAssertEqual(player.pictured, .there, "round again: no still in between")
        player.play("dQw4w9WgXcQ"); XCTAssertEqual(player.pictured, .none, "another clip")
        player.stop(); XCTAssertEqual(player.pictured, .none)
    }
    /// The player answers but the video never starts: after two reloads of the clip, the page is new.
    func testAPlayerThatNeverPlaysGetsANewPage() async throws {
        let mute = Self.good.replacingOccurrences(of: "send({e:'state',v:1})", with: "0").replacingOccurrences(of: "send({e:'time',t:s+30,d:120})", with: "0")
        let (player, loads) = try player([mute, Self.good], patience: Self.patient)
        player.play("aqz-KE-bpKQ")
        // Until the clip has been asked for once (the page is up).
        for _ in 0..<400 {
            if let asked = try? await player.web.evaluateJavaScript("asked.length") as? Int, asked > 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        player.reload(); player.reload()
        XCTAssertFalse(player.playing); XCTAssertEqual(loads(), 1)
        player.reload()
        let started = try await becomes { player.playing }
        XCTAssertTrue(started); XCTAssertEqual(loads(), 2); XCTAssertTrue(player.refused.isEmpty)
        player.stop()
    }
    func testAPausedClipWaitsForPlayAfterThePageCloses() async throws {
        let (player, loads) = try player([Self.good], patience: Self.patient)
        player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.playing }
        XCTAssertTrue(started)
        player.toggle(); XCTAssertTrue(player.paused)
        player.web.navigationDelegate?.webViewWebContentProcessDidTerminate?(player.web)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(loads(), 1, "Nothing loads for a paused clip")
        player.toggle()
        let back = try await becomes { player.playing }
        XCTAssertTrue(back); XCTAssertEqual(loads(), 2)
        player.stop()
    }
    func testAPageMadeReadyAheadGivesUpAndStartsOverWhenAsked() async throws {
        let (player, loads) = try player([Self.dead, Self.dead, Self.dead, Self.good])
        player.prepare()
        let gaveUp = try await becomes { loads() == 3 }
        XCTAssertTrue(gaveUp)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(loads(), 3, "Nobody asked for a clip")
        player.play("aqz-KE-bpKQ")
        let started = try await becomes { player.playing }
        XCTAssertTrue(started)
        player.stop()
    }
}
