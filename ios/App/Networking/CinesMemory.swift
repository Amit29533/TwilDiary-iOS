import Foundation
import TwilDiaryCore

// MARK: What Cines has shown you

/// What Cines has shown you and what you did with it, kept on this iPhone (owner, 24 December 2026: "I
/// keep on seeing same video on them everyday or after few scrolls"). It was only known while the app
/// stayed open, so every launch started again from the same newest uploads and best trailers.
@MainActor final class CinesMemory {
    static let shared: CinesMemory = {
        #if DEBUG
        // The screen tests start with nothing seen, and leave nothing behind.
        if CinesSample.on { CinesSample.forget(); return CinesMemory(file: FileManager.default.temporaryDirectory.appending(path: "cines-sample-" + UUID().uuidString + ".json")) }
        #endif
        return CinesMemory()
    }()

    struct Title: Codable, Equatable, Sendable {
        /// When a clip of it was last on screen, and on how many days so far.
        var last: Date
        var days = 1
        /// Above 0: you watched its clips, planned it or opened it. Below: you swiped them away.
        var liking = 0.0
        /// Not for me.
        var hidden = false
        /// Kept for a hidden title, so it can be listed and brought back.
        var name: String?
        var poster: String?
        var genres: [String]?
    }
    struct Saved: Codable, Sendable {
        /// Clips that were on screen, and trailers under any of their uploads (`CinesPicks.stamps`).
        var clips: [String: Date] = [:]
        var titles: [String: Title] = [:]
        /// What your watching here says of genres, on top of your diary.
        var genres: [String: Double] = [:]
        /// How far each source has been read.
        var pages: [String: Int] = [:]
        var channels: [String: CinesFeed.ChannelPages] = [:]
        var channelReads: [String: Date] = [:]
        var visited: Date?
    }
    private(set) var saved: Saved
    private let file: URL
    private let now: () -> Date

    init(file: URL = URL.applicationSupportDirectory.appending(path: "Local/cines.json"), now: @escaping () -> Date = { .now }) {
        self.file = file
        self.now = now
        saved = BackgroundFiles.load(Saved.self, from: file) ?? Saved()
    }
    private func keep() { BackgroundFiles.save(saved, to: file) }

    /// Whether a title may come up: not hidden, and rested since its last clip.
    func mayShow(_ route: CatalogRoute) -> Bool { CinesPicks.rested(saved.titles[CinesPicks.key(route)], now: now()) }
    func hidden(_ route: CatalogRoute) -> Bool { saved.titles[CinesPicks.key(route)]?.hidden == true }
    /// Whether this very clip was on screen before, or the same trailer from another channel.
    func seen(_ clip: CinesClip) -> Bool { CinesPicks.had(clip) { saved.clips[$0] != nil } }
    func liking(_ route: CatalogRoute) -> Double { saved.titles[CinesPicks.key(route)]?.liking ?? 0 }

    /// On screen for a moment: it won't come again, and its title rests.
    func shown(_ clip: CinesClip) {
        let at = now(), key = CinesPicks.key(clip.route)
        for stamp in CinesPicks.stamps(clip) { saved.clips[stamp] = at }
        var title = saved.titles[key] ?? Title(last: at)
        if !Calendar.current.isDate(title.last, inSameDayAs: at) { title.days += 1 }
        title.last = at
        saved.titles[key] = title
        trim()
        keep()
        Self.keepStill(clip.backdrop ?? clip.still, of: key)
    }

    // MARK: For Home's Cines button

    /// Pictures of the last few trailers, by title, newest last. Apart from the rest, which Home would have
    /// to read whole for them.
    private static let stillsKey = "cines.stills"
    static var stills: [String] { (UserDefaults.standard.stringArray(forKey: stillsKey) ?? []).compactMap { line in line.firstIndex(of: "|").map { String(line[line.index(after: $0)...]) } } }
    static func adding(_ picture: String, of key: String, to lines: [String]) -> [String] {
        Array((lines.filter { !$0.hasPrefix(key + "|") } + [key + "|" + picture]).suffix(12))
    }
    private static func keepStill(_ picture: String, of key: String) {
        UserDefaults.standard.set(adding(picture, of: key, to: UserDefaults.standard.stringArray(forKey: stillsKey) ?? []), forKey: stillsKey)
    }
    private static func dropStill(of key: String) {
        UserDefaults.standard.set((UserDefaults.standard.stringArray(forKey: stillsKey) ?? []).filter { !$0.hasPrefix(key + "|") }, forKey: stillsKey)
    }

    /// Swiped on from a clip: how much of it was watched (more than 1: it went round again) and for how long.
    func left(_ clip: CinesClip, share: Double, seconds: Double) {
        guard let step = CinesPicks.verdict(share: share, seconds: seconds) else { return }
        learn(clip, step)
    }
    func planned(_ clip: CinesClip) { learn(clip, 1) }
    func opened(_ clip: CinesClip) { learn(clip, 0.5) }
    /// Not for me: the title is gone from Cines, and its kind comes less.
    func hide(_ clip: CinesClip) {
        Self.dropStill(of: CinesPicks.key(clip.route))
        guard !hidden(clip.route) else { return }
        learn(clip, -1)
        let key = CinesPicks.key(clip.route)
        var title = saved.titles[key] ?? Title(last: now())
        title.hidden = true; title.name = clip.name; title.poster = clip.poster; title.genres = clip.genres
        saved.titles[key] = title
        keep()
    }
    /// Undo, or Show again: as if it had never been hidden.
    func unhide(_ route: CatalogRoute) {
        let key = CinesPicks.key(route)
        guard var title = saved.titles[key], title.hidden else { return }
        let genres = title.genres ?? []
        title.hidden = false; title.name = nil; title.poster = nil; title.genres = nil
        saved.titles[key] = title
        learn(route, genres, 1)
    }
    /// A title you hid, for the list of them.
    struct Hidden: Identifiable, Equatable { let route: CatalogRoute; let name: String; let poster: String?; var id: String { CinesPicks.key(route) } }
    /// The titles you hid, the latest first.
    var hiddenTitles: [Hidden] {
        saved.titles.filter(\.value.hidden).sorted { $0.value.last > $1.value.last }.compactMap { key, title in
            CinesPicks.route(key).map { Hidden(route: $0, name: title.name ?? "Untitled", poster: title.poster) }
        }
    }
    private func learn(_ clip: CinesClip, _ step: Double) { learn(clip.route, clip.genres, step) }
    private func learn(_ route: CatalogRoute, _ genres: [String], _ step: Double) {
        var title = saved.titles[CinesPicks.key(route)] ?? Title(last: now())
        title.liking = min(3, max(-3, title.liking + step))
        saved.titles[CinesPicks.key(route)] = title
        for genre in Set(genres.flatMap(CinesPicks.genres)) {
            saved.genres[genre] = min(0.6, max(-0.6, (saved.genres[genre] ?? 0) * 0.98 + step * 0.04))
        }
        keep()
    }

    /// A source's next page: on from where it was left, back to the first after `last`.
    func nextPage(_ source: String, last: Int) -> Int {
        let page = (saved.pages[source] ?? 0) % max(1, last) + 1
        saved.pages[source] = page
        keep()
        return page
    }
    /// The page couldn't be read: it's the next one again.
    func putBack(_ source: String) {
        guard let page = saved.pages[source] else { return }
        saved.pages[source] = max(0, page - 1)
        keep()
    }
    func note(_ channel: String, _ pages: CinesFeed.ChannelPages?) {
        if let pages { saved.channels[channel] = pages }
        saved.channelReads[channel] = now()
        keep()
    }
    /// Cines opened. True when it's a new visit (a while since the last), which starts on new clips.
    func visit() -> Bool {
        let fresh = saved.visited.map { now().timeIntervalSince($0) > 20 * 60 } ?? true
        saved.visited = now()
        keep()
        return fresh
    }
    func stay() { saved.visited = now(); keep() }
    /// Start fresh: what you've seen can come again. What you hid stays hidden, and what Cines knows of
    /// your taste stays.
    func startFresh() {
        saved.clips = [:]; saved.pages = [:]; saved.channels = [:]; saved.channelReads = [:]
        saved.titles = saved.titles.mapValues { title in
            var title = title
            title.last = title.hidden ? title.last : .distantPast
            title.days = title.hidden ? title.days : 0
            return title
        }
        keep()
    }

    /// The oldest go once there are thousands.
    private func trim() {
        if saved.clips.count > 6_000 { saved.clips = Dictionary(uniqueKeysWithValues: saved.clips.sorted { $0.value > $1.value }.prefix(5_000).map { ($0.key, $0.value) }) }
        if saved.titles.count > 4_000 {
            saved.titles = Dictionary(uniqueKeysWithValues: saved.titles.sorted { ($0.value.hidden ? .distantFuture : $0.value.last) > ($1.value.hidden ? .distantFuture : $1.value.last) }
                .prefix(3_500).map { ($0.key, $0.value) })
        }
    }
}

// MARK: How clips are picked

/// The rules, apart from the network and the screen.
enum CinesPicks {
    static func key(_ route: CatalogRoute) -> String { route.kind.rawValue + ":" + String(route.id) }
    static func route(_ key: String) -> CatalogRoute? {
        let parts = key.split(separator: ":")
        guard parts.count == 2, let kind = MediaKind(rawValue: String(parts[0])), let id = Int(parts[1]) else { return nil }
        return CatalogRoute(kind: kind, id: id)
    }

    /// What a clip is remembered by: its video, and for a trailer or teaser its title and which one it is
    /// ("season 3", "trailer 2"). TMDB, Netflix and Netflix K-Content each list the same trailer as a
    /// video of their own.
    /// A show's later season has an "Official Trailer" too, with no number in its name: when it was put up
    /// tells them apart ("@2026-01", and the month after for one put up again elsewhere; "@" for one whose
    /// source gives no date).
    static func stamps(_ clip: CinesClip) -> [String] {
        guard let base = trailer(clip) else { return [clip.id] }
        return [clip.id, base] + (months(clip) ?? [""]).map { base + "@" + $0 }
    }
    /// Whether what's kept (`kept`: of a stamp) has this clip, or the same trailer from another channel.
    static func had(_ clip: CinesClip, _ kept: (String) -> Bool) -> Bool {
        if kept(clip.id) { return true }
        guard let base = trailer(clip) else { return false }
        guard clip.route.kind == .tv, let months = months(clip) else { return kept(base) }
        return (months + [""]).contains { kept(base + "@" + $0) }
    }
    private static func months(_ clip: CinesClip) -> [String]? {
        let parts = (clip.published ?? "").prefix(7).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2, (1...12).contains(parts[1]) else { return nil }
        let after = parts[1] == 12 ? (parts[0] + 1, 1) : (parts[0], parts[1] + 1)
        return [(parts[0], parts[1]), after].map { String(format: "%04d-%02d", $0.0, $0.1) }
    }
    private static func trailer(_ clip: CinesClip) -> String? {
        // (Without the title's own name: the 3 in "3 Body Problem" isn't a season.)
        let words = CinesChannels.comparable(clip.video ?? clip.kind).replacingOccurrences(of: CinesChannels.comparable(clip.name), with: " ")
        let kind = clip.kind.lowercased()
        guard kind.contains("trailer") || kind.contains("teaser") else { return nil }
        let numbers = words.split(separator: " ").compactMap { Int($0) }.filter { $0 < 100 }
        let what = kind.contains("teaser") ? "teaser" : words.contains("final trailer") ? "final" : "trailer"
        return key(clip.route) + "|" + what + numbers.map { "|\($0)" }.joined()
    }

    /// Days a title rests after its clip was on screen: longer each time it comes up and isn't taken up.
    static func rest(_ title: CinesMemory.Title) -> Double {
        if title.liking >= 1 { return 2 }
        if title.liking <= -0.75 { return 60 }
        return switch title.days { case ...1: 4; case 2: 10; case 3: 25; default: 60 }
    }
    static func rested(_ title: CinesMemory.Title?, now: Date) -> Bool {
        guard let title else { return true }
        return !title.hidden && now.timeIntervalSince(title.last) >= rest(title) * 86_400
    }

    /// What leaving a clip says: watched most of it, or swiped away at once. Nothing in between.
    static func verdict(share: Double, seconds: Double) -> Double? {
        if share >= 0.9 { return 0.6 }
        if share >= 0.55 || seconds >= 45 { return 0.35 }
        if seconds < 3 { return -0.25 }
        return nil
    }

    /// Whole episodes and films some channels post, and what isn't about a title at all.
    static func isClip(_ title: String, seconds: Int?) -> Bool {
        if let seconds, seconds > 9 * 60 { return false }
        let words = " " + CinesChannels.comparable(title) + " "
        let others = ["full episode", "full movie", "livestream", "live stream", "podcast", "letterboxd", "blu ray", "lyric video", "soundtrack", "countdown"]
        if others.contains(where: { words.contains(" " + $0 + " ") }) { return false }
        // "DANDIVINE - Episode 12 [English Sub]"
        return words.range(of: #" (episode|ep) \d+ (english |eng )?(sub|dub|subbed|dubbed|indo|multi)"#, options: .regularExpression) == nil
    }

    /// One of each in turn.
    static func alternate<Item>(_ a: [Item], _ b: [Item]) -> [Item] {
        var out: [Item] = []
        for index in 0..<max(a.count, b.count) {
            if index < a.count { out.append(a[index]) }
            if index < b.count { out.append(b[index]) }
        }
        return out
    }

    // MARK: Taste

    /// The names TMDB and the diary use for one genre, as one: "Sci-Fi & Fantasy" is both.
    static func genres(_ name: String) -> [String] {
        let plain = name.lowercased().replacingOccurrences(of: "science fiction", with: "sci-fi")
        let parts: [String] = plain.components(separatedBy: " & ").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.filter { !["", "animation", "politics"].contains($0) }
    }
    struct Taste: Sendable {
        /// 1 is the genre (or kind: anime, show, movie) you like most, below 0 ones you don't.
        var genres: [String: Double] = [:]
        var kinds: [String: Double] = [:]
        func liking(_ names: [String], kind: String) -> Double {
            let known = Set(names.flatMap(CinesPicks.genres)).map { genres[$0] ?? 0 }
            let genre = known.isEmpty ? 0 : known.reduce(0, +) / Double(known.count)
            return genre * 0.75 + (kinds[kind] ?? 0) * 0.25
        }
    }
    static func kind(_ series: Bool, anime: Bool) -> String { anime ? "anime" : series ? "show" : "movie" }
    static func taste(_ workspace: Workspace, learned: [String: Double], now: Date) -> Taste { read(workspace, learned: learned, now: now).taste }
    /// Your taste, and what the diary says of each title (worked out once: it goes through every watch).
    static func read(_ workspace: Workspace, learned: [String: Double], now: Date) -> (taste: Taste, signals: [String: JellyTaste.Signal]) {
        let signals = JellyTaste.build(workspace, now: now).signals
        var genre: [String: Double] = [:], kinds: [String: Double] = [:]
        for title in workspace.titles where title.deletedAt == nil {
            guard let tmdb = title.tmdbId, let weight = signals[JellyTaste.key(tmdb, movie: !title.isSeries)]?.weight, weight != 0 else { continue }
            for name in Set(title.genres.flatMap(genres)) { genre[name, default: 0] += weight }
            kinds[kind(title.isSeries, anime: title.category.hasPrefix("anime")), default: 0] += weight
        }
        func scaled(_ values: [String: Double]) -> [String: Double] {
            let most = max(1, values.values.max() ?? 1)
            return values.mapValues { max(-1, $0 / most) }
        }
        var taste = Taste(genres: scaled(genre), kinds: scaled(kinds))
        for (name, step) in learned { taste.genres[name] = min(1, max(-1, (taste.genres[name] ?? 0) + step)) }
        return (taste, signals)
    }

    // MARK: Order

    struct Pick: Sendable {
        let title: CinesFeed.Candidate
        var score: Double
    }
    /// How well a title suits: your taste first, then how good it's rated (few votes count for little).
    static func score(_ title: CinesFeed.Candidate, taste: Taste, liking: Double) -> Double {
        let suits = taste.liking(title.genres, kind: kind(title.route.kind == .tv, anime: title.anime))
        let votes = Double(title.votes), rating = title.rating.map { ($0 * votes + 6.4 * 60) / (votes + 60) } ?? 6.4
        return suits + min(1, max(-1, (rating - 6.4) / 2)) * 0.45 + liking * 0.2
    }
    /// The best of a list by chance, so it isn't the same order every time, each unlike the few before
    /// it: another genre or another kind of title.
    static func choose<R: RandomNumberGenerator>(_ count: Int, from picks: [Pick], after before: [CinesFeed.Candidate] = [], using random: inout R) -> [CinesFeed.Candidate] {
        // Gumbel noise: each is drawn as often as its score deserves.
        var left = picks.map { pick -> Pick in
            let noise = -log(-log(Double.random(in: 0.0001..<0.9999, using: &random)))
            return Pick(title: pick.title, score: pick.score / 0.35 + noise)
        }
        var out: [CinesFeed.Candidate] = []
        while out.count < count, !left.isEmpty {
            let recent = (before + out).suffix(3)
            func cost(_ title: CinesFeed.Candidate) -> Double {
                let names = Set(title.genres.flatMap(genres))
                return recent.reduce(0) { sum, other in
                    let shared = names.intersection(other.genres.flatMap(genres)).count
                    return sum + Double(shared) * 0.45 + (other.route.kind == title.route.kind && other.anime == title.anime ? 0.35 : 0)
                }
            }
            guard let best = left.indices.max(by: { left[$0].score - cost(left[$0].title) < left[$1].score - cost(left[$1].title) }) else { break }
            let title = left.remove(at: best).title
            if !out.contains(where: { $0.route == title.route }) { out.append(title) }
        }
        return out
    }

    /// Clips in an order where no title is near another of its own, and no more than two of a title.
    static func spread(_ clips: [CinesClip], after recent: [CatalogRoute] = [], apart: Int = 12) -> [CinesClip] {
        var left = clips, out: [CinesClip] = [], last = Array(recent.suffix(apart))
        while let at = left.firstIndex(where: { clip in !last.suffix(apart).contains(clip.route) }) {
            let clip = left.remove(at: at)
            out.append(clip); last.append(clip.route)
        }
        return out
    }
}
