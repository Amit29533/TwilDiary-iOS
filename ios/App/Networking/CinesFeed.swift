import Foundation
import Observation
import TwilDiaryCore

/// Cines' clips (owner's request, 25 Nov 2026: a Reels-like feed of trailers and scenes from
/// shows, movies and anime, each with its title and Add to Planned). Two sources, mixed: the
/// YouTube videos TMDB lists for each title (trailers, teasers, clips, featurettes), and the
/// newest scenes, clips and Shorts of the official channels (`CinesChannels`), each matched to
/// the title it names. They play in YouTube's own embedded player (`CinesPlayer`); nothing is
/// downloaded.
struct CinesClip: Identifiable, Hashable, Sendable {
    /// The YouTube video id.
    let id: String
    let kind: String
    let name: String
    let year: Int?
    let route: CatalogRoute
    let anime: Bool
    let genres: [String]
    let poster: String?
    let backdrop: String?
    /// A YouTube Short: vertical.
    var short = false
    /// The video's own name ("Season 3 | Official Trailer"), when its source says.
    var video: String? = nil
    /// When it was put up ("2026-01-15T…"), when its source says.
    var published: String? = nil
    /// Why it's here ("Because you loved Dark"), its score, and what it's about.
    var why: String? = nil
    var rating: Double? = nil
    var overview: String = ""
    var label: String { anime ? "Anime" : route.kind == .movie ? "Movie" : "Show" }
    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=" + id)! }
    /// Its own still, in the video's place until it plays.
    var still: String {
        #if DEBUG
        if let picture = CinesSample.still(id) { return picture }
        #endif
        return "https://i.ytimg.com/vi/" + id + "/hqdefault.jpg"
    }
    /// "Show · 2021 · Animation, Action"
    var detail: String {
        ([label, year.map(String.init)].compactMap { $0 } + (genres.isEmpty ? [] : [genres.prefix(2).joined(separator: ", ")])).joined(separator: " · ")
    }
}

enum CinesTab: String, CaseIterable, Identifiable, Sendable {
    case forYou, shows, movies, anime
    var id: String { rawValue }
    var name: String {
        switch self {
        case .forYou: "For you"
        case .shows: "Shows"
        case .movies: "Movies"
        case .anime: "Anime"
        }
    }
}

@MainActor @Observable final class CinesFeed {
    private(set) var clips: [CinesClip] = []
    private(set) var loading = false
    private(set) var failure: String?
    /// The last look for more found nothing you haven't had.
    private(set) var dry = false
    /// More clips of a clip's title, which sit sideways from it (`loadSides`).
    private(set) var sides: [String: [CinesClip]] = [:]
    @ObservationIgnored private var sidesAsked = Set<String>()
    /// The channel that posted each clip ("Netflix", "Crunchyroll").
    private(set) var channels: [String: String] = [:]
    /// Clips YouTube said it will play in the app (true) or won't (false).
    @ObservationIgnored private var checked: [String: Bool] = [:]

    let tab: CinesTab
    private var exhausted = false
    private var fills = 0
    /// Titles whose videos couldn't be asked for, and how often: they're tried again.
    private var missed: [CatalogRoute: Int] = [:]
    private var queue: [Candidate] = []
    private var seenTitles = Set<String>()
    private var seenClips = Set<String>()
    private var asking = Set<String>()
    // For you's sources.
    private var mine: [Candidate]?
    private var seeds: [Seed] = []
    private var liked: [(kind: MediaKind, id: Int, name: String)] = []
    private var taste = CinesPicks.Taste()
    /// What the diary says of each title, from the same reading.
    private var signals: [String: JellyTaste.Signal] = [:]
    // The official channels: those still to read (this tab's), and matched clips waiting.
    private var channelsLeft: [CinesChannels.Channel]?
    private var channelClips: [CinesClip] = []
    /// With a YouTube key: how far each channel's uploads and Shorts have been read this time.
    private var channelPages: [String: ChannelPages] = [:]
    /// With a YouTube key: diary titles whose scenes are still to be searched (For you).
    private var sceneTitles: [Candidate]?
    /// TMDB's answer for a name in a video's title, once per name.
    @ObservationIgnored private var named: [String: [Candidate]] = [:]
    @ObservationIgnored private var random = SystemRandomNumberGenerator()
    /// What's been on screen, in this tab, another or on another day.
    @ObservationIgnored let memory: CinesMemory

    init(tab: CinesTab, memory: CinesMemory? = nil) { self.tab = tab; self.memory = memory ?? .shared }

    /// A title to take recommendations from, and how to say so.
    private struct Seed { let route: CatalogRoute; let why: String }

    struct Candidate: Sendable {
        let route: CatalogRoute
        let name: String
        let year: Int?
        let anime: Bool
        let genres: [String]
        let poster: String?
        let backdrop: String?
        let popularity: Double
        /// TMDB's original title (a Japanese channel names the show in Japanese).
        var original: String? = nil
        var rating: Double? = nil
        var votes = 0
        /// "2027-01-14"
        var released: String? = nil
        var overview = ""
        var why: String? = nil
        /// You've seen it: its scenes are fun, its trailer isn't news.
        var watched = false
    }

    /// Clips the player refused (embedding off, removed): left out from now on.
    private static let failedKey = "cines.failed"
    static var failed: Set<String> { Set(UserDefaults.standard.stringArray(forKey: failedKey) ?? []) }
    static func markFailed(_ id: String) {
        var list = UserDefaults.standard.stringArray(forKey: failedKey) ?? []
        guard !list.contains(id) else { return }
        list.append(id)
        UserDefaults.standard.set(Array(list.suffix(300)), forKey: failedKey)
    }

    /// Back after a while: what you've seen leaves, and Cines goes on with new clips. (The app stays in
    /// memory for days, and it opened on the very clip it was left at.)
    func startAfresh() {
        clips.removeAll { memory.seen($0) || !memory.mayShow($0.route) }
        channelClips.removeAll { memory.seen($0) || !memory.mayShow($0.route) }
        mine = nil; sceneTitles = nil; channelsLeft = nil
        seenTitles = []; exhausted = false; fills = 0; missed = [:]
    }
    /// Back on this tab: what you've had in another since leaves it, from the clip you were on down.
    func refresh(keeping id: String?) {
        let at = id.flatMap { id in clips.firstIndex { $0.id == id } } ?? -1
        let left = clips.enumerated().filter { $0.offset <= at || !memory.seen($0.element) && memory.mayShow($0.element.route) }.map(\.element)
        if left.count != clips.count { clips = left }
    }
    /// Not for me: its clips below the one on screen leave this tab (those above stay, so nothing jumps).
    func drop(_ route: CatalogRoute, below id: String? = nil) {
        let at = id.flatMap { id in clips.firstIndex { $0.id == id } } ?? -1
        clips = clips.enumerated().filter { $0.offset <= at || $0.element.route != route }.map(\.element)
        channelClips.removeAll { $0.route == route }
        queue.removeAll { $0.route == route }
    }
    /// Start fresh: this tab from nothing, with what you've had allowed again.
    func reset() {
        clips = []; channelClips = []; queue = []
        mine = nil; sceneTitles = nil; channelsLeft = nil; channelPages = [:]
        seenTitles = []; seenClips = []; sides = [:]; sidesAsked = []
        exhausted = false; fills = 0; missed = [:]; dry = false; failure = nil
    }

    /// More clips when the feed is within a few of its end (and the first ones on opening).
    func loadMore(_ store: DiaryStore) async {
        guard !loading else { return }
        #if DEBUG
        if CinesSample.on { await loadSample(); return }
        #endif
        guard !exhausted || !queue.isEmpty || channelsLeft?.isEmpty == false || !channelClips.isEmpty else { dry = true; return }
        guard let token = TMDBDirect.token(store) else { failure = "Cines needs TMDB. Add a key in Profile → Connections → TMDB."; return }
        loading = true
        defer { loading = false }
        failure = nil; dry = false
        let before = clips.count
        var rounds = 0
        // Off the main thread: it goes through every watch, and more is loaded as you swipe.
        let diary = store.workspace, learned = memory.saved.genres, now = store.now
        (taste, signals) = await Task.detached(priority: .userInitiated) { CinesPicks.read(diary, learned: learned, now: now) }.value
        if tab == .forYou { await searchScenes(store, token: token) }
        // More rounds than it took before: what you've seen is passed over.
        while clips.count < before + 8, rounds < 7, !Task.isCancelled {
            rounds += 1
            // The channels are read alongside TMDB.
            async let channelsRead: Void = readChannels(store, token: token)
            var fetchFailed = false
            if queue.count < 8, !exhausted {
                do { try await fill(store, token: token) }
                catch {
                    fetchFailed = true
                    if !Task.isCancelled, clips.count == before, channelClips.isEmpty { failure = FriendlyError.message(error) }
                }
            }
            var found: [CinesClip] = []
            if !queue.isEmpty {
                let batch = Array(queue.prefix(8))
                queue.removeFirst(batch.count)
                let (clips, unread, problem) = await videos(batch, token: token)
                found = clips
                // The connection dropped: those wait their turn again (they were gone, and the feed said it had
                // come to its end).
                let again = unread.filter { missed[$0.route, default: 0] < 3 }
                for title in again { missed[title.route, default: 0] += 1 }
                queue += again
                if clips.isEmpty, unread.count == batch.count, let problem {
                    fetchFailed = true
                    if !Task.isCancelled, self.clips.count == before, channelClips.isEmpty { failure = FriendlyError.message(problem) }
                }
            }
            await channelsRead
            // Up to four of the channels' clips a round, mixed in with TMDB's.
            let fromChannels = Array(channelClips.prefix(4))
            channelClips.removeFirst(fromChannels.count)
            let failed = Self.failed
            var fresh = Self.mixed(found, fromChannels).filter { clip in
                !failed.contains(clip.id) && memory.mayShow(clip.route) && !memory.seen(clip)
                    && !CinesPicks.had(clip, seenClips.contains)
            }
            if fresh.isEmpty, queue.isEmpty, exhausted, channelsLeft?.isEmpty != false, channelClips.isEmpty { break }
            // With a YouTube key, YouTube says first which of them play here (1 unit a batch), and how
            // long they are: some channels post whole episodes.
            if !fetchFailed, let key = CinesYouTube.key, !fresh.isEmpty,
               let statuses = await CinesYouTube.statuses(fresh.map(\.id), key: key, region: CinesYouTube.region) {
                for (id, status) in statuses {
                    checked[id] = status.playable
                    if !status.playable { Self.markFailed(id) }
                    if let channel = status.channel, !channel.isEmpty { channels[id] = String(channel.prefix(80)) }
                }
                fresh = fresh.filter { clip in
                    guard let status = statuses[clip.id] else { return true }
                    return status.playable && CinesPicks.isClip(clip.video ?? "", seconds: status.seconds)
                }
            }
            // No title twice within a dozen clips, whichever source it came from.
            let next = CinesPicks.spread(fresh, after: clips.suffix(12).map(\.route))
            for clip in next { seenClips.formUnion(CinesPicks.stamps(clip)) }
            clips += next
            // Offline: show what this round found, and try again on the next load rather than now.
            if fetchFailed { break }
        }
        dry = clips.count == before && failure == nil && !Task.isCancelled
    }
    #if DEBUG
    private func loadSample() async {
        loading = true
        defer { loading = false }
        if clips.isEmpty { try? await Task.sleep(for: .seconds(CinesSample.wait)) }
        let more = CinesSample.clips(tab).filter { clip in !clips.contains { $0.id == clip.id } && memory.mayShow(clip.route) && !memory.seen(clip) }
        for clip in more + more.flatMap(CinesSample.sides) { channels[clip.id] = "Studio channel"; checked[clip.id] = true }
        clips += more
        dry = more.isEmpty
    }
    #endif

    /// A title's other clips (its scenes, teasers and featurettes, none you've had), asked for once its own
    /// has been on screen a moment.
    func loadSides(of clip: CinesClip, _ store: DiaryStore) async {
        guard !clip.short, sidesAsked.insert(clip.id).inserted else { return }
        #if DEBUG
        if CinesSample.on { sides[clip.id] = CinesSample.sides(clip); return }
        #endif
        guard let token = TMDBDirect.token(store) else { return }
        guard let data = try? await TMDBDirect.data("\(Self.path(clip.route.kind))/\(clip.route.id)/videos", query: ["include_video_language": clip.anime ? "en,ja" : "en"], token: token) else {
            sidesAsked.remove(clip.id)
            return
        }
        let seen = store.libraryIdentity(CatalogItem(id: clip.route.id, mediaType: clip.route.kind, name: clip.name)).flatMap { store.title($0)?.status } == "completed"
        let title = Candidate(route: clip.route, name: clip.name, year: clip.year, anime: clip.anime, genres: clip.genres, poster: clip.poster, backdrop: clip.backdrop,
                              popularity: 0, rating: clip.rating, overview: clip.overview, why: clip.why, watched: seen)
        var stamps = Set(CinesPicks.stamps(clip)), found: [CinesClip] = []
        let failed = Self.failed
        for other in Self.pick(data, title: title) where found.count < 6 {
            let own = CinesPicks.stamps(other)
            guard !failed.contains(other.id), !memory.seen(other), !CinesPicks.had(other, stamps.contains), CinesPicks.isClip(other.video ?? "", seconds: nil) else { continue }
            stamps.formUnion(own); found.append(other)
        }
        if let key = CinesYouTube.key, !found.isEmpty, let statuses = await CinesYouTube.statuses(found.map(\.id), key: key, region: CinesYouTube.region) {
            for (id, status) in statuses {
                checked[id] = status.playable
                if let channel = status.channel, !channel.isEmpty { channels[id] = String(channel.prefix(80)) }
            }
            found = found.filter { other in statuses[other.id].map { $0.playable && CinesPicks.isClip(other.video ?? "", seconds: $0.seconds) } ?? true }
        } else {
            var playable: [CinesClip] = []
            for other in found where await check(other.id) { playable.append(other) }
            found = playable
        }
        if !found.isEmpty { sides[clip.id] = found }
    }
    /// TMDB's clips with one of the channels' after every second.
    nonisolated private static func mixed(_ clips: [CinesClip], _ channels: [CinesClip]) -> [CinesClip] {
        var out: [CinesClip] = [], left = channels[...]
        for (index, clip) in clips.enumerated() {
            out.append(clip)
            if index % 2 == 1, let next = left.popFirst() { out.append(next) }
        }
        return out + left
    }

    /// Whether YouTube will play a clip inside the app, asked ahead of time: its public oEmbed
    /// lookup refuses a video whose uploader switched embedding off (401, 403) or that was taken
    /// down (404). A refused clip leaves the feed and is left out from then on. When the lookup
    /// can't be made (offline), the clip stays and the player decides.
    @discardableResult func check(_ id: String) async -> Bool {
        if let known = checked[id] { return known }
        guard asking.insert(id).inserted else { return true }
        defer { asking.remove(id) }
        var parts = URLComponents(string: "https://www.youtube.com/oembed")!
        parts.queryItems = [URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=" + id), URLQueryItem(name: "format", value: "json")]
        guard let url = parts.url else { return true }
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, response) = try? await URLSession.shared.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return true }
        let playable = ![401, 403, 404].contains(status)
        // The same lookup names the channel.
        if status == 200, channels[id] == nil, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let author = object["author_name"] as? String, !author.isEmpty {
            channels[id] = String(author.prefix(80))
        }
        checked[id] = playable
        if !playable { refuse(id) }
        return playable
    }
    /// Takes a clip out of the feed (YouTube won't play it here).
    func refuse(_ id: String) {
        checked[id] = false
        Self.markFailed(id)
        clips.removeAll { $0.id == id }
    }

    // MARK: The official channels

    /// The next two channels' videos, each matched to the title it names (TMDB confirming it); this
    /// tab's kind only (a show's clip in Shows, anime in Anime). The channel read longest ago comes
    /// first, and after its newest it goes on from where it was left, today or last week.
    private func readChannels(_ store: DiaryStore, token: String) async {
        guard channelClips.count < 6 else { return }
        if channelsLeft == nil {
            let reads = memory.saved.channelReads, anime = taste.kinds["anime"] ?? 0
            channelsLeft = CinesChannels.all.filter { channel in
                switch tab {
                case .anime: channel.anime
                case .shows, .movies: !channel.anime
                // Anime's channels are a third of them: fewer when your diary has little anime.
                case .forYou: !channel.anime || anime >= 0.25 || Double.random(in: 0..<1) < 0.25
                }
            }.shuffled().sorted { (reads[$0.id] ?? .distantPast) < (reads[$1.id] ?? .distantPast) }
        }
        guard let left = channelsLeft, !left.isEmpty else { return }
        let next = Array(left.prefix(2))
        channelsLeft?.removeFirst(next.count)
        let key = CinesYouTube.key
        let pages = channelPages
        let read = await withTaskGroup(of: (CinesChannels.Channel, [CinesChannels.Video], ChannelPages?).self) { group in
            for channel in next {
                group.addTask {
                    let (videos, after) = await Self.channelVideos(channel, pages: pages[channel.id], key: key)
                    return (channel, videos, after)
                }
            }
            var all: [(CinesChannels.Channel, [CinesChannels.Video], ChannelPages?)] = []
            for await found in group { all.append(found) }
            return all
        }
        var videos: [CinesChannels.Video] = []
        for (channel, found, after) in read {
            videos += found
            // With a key, a channel with older videos left comes round again after the others: first from
            // where it was left last time, then on from there.
            if let after {
                let earlier = channelPages[channel.id] == nil ? memory.saved.channels[channel.id] : nil
                let next = earlier.map { $0.more ? $0 : ChannelPages() } ?? after
                channelPages[channel.id] = next
                if earlier == nil { memory.note(channel.id, after) } else { memory.note(channel.id, nil) }
                if next.more { channelsLeft?.append(channel) }
            } else { memory.note(channel.id, nil) }
        }
        await matchVideos(videos, store: store, token: token)
    }

    /// Matches channel (or search) videos to the titles they name and queues the ones that fit
    /// this tab.
    private func matchVideos(_ videos: [CinesChannels.Video], store: DiaryStore, token: String, kind: String? = nil) async {
        let failed = Self.failed
        let fresh = videos.filter { !failed.contains($0.id) && !seenClips.contains($0.id) && memory.saved.clips[$0.id] == nil && CinesPicks.isClip($0.title, seconds: nil) }
        let names = fresh.map { CinesChannels.names(in: $0.title, short: $0.short) }
        let asks = Array(Set(names.flatMap { $0 })).filter { named[$0] == nil }
        let answers = await withTaskGroup(of: (String, [Candidate]).self) { group in
            for name in asks {
                group.addTask {
                    let found = (try? await Self.titles("search/multi", ["query": name, "include_adult": "false"], kind: nil, token: token)) ?? []
                    return (name, Array(found.prefix(5)))
                }
            }
            var all: [(String, [Candidate])] = []
            for await answer in group { all.append(answer) }
            return all
        }
        for (name, found) in answers { named[name] = found }
        var matched: [CinesClip] = []
        for (video, tries) in zip(fresh, names) {
            guard var title = match(tries, anime: video.channel.anime), fits(title), memory.mayShow(title.route), !Self.underway(title, store) else { continue }
            title.why = reason(title, store)
            channels[video.id] = video.channel.name
            matched.append(Self.clip(video.id, kind: kind ?? Self.kind(video), title: title, short: video.short, video: video.title))
        }
        // A channel posts many of one show at a time (nine of Netflix K-Content's newest fifteen Shorts
        // were one show's): two of a title at most, the best for you first.
        var count: [CatalogRoute: Int] = [:]
        let ranked = matched.shuffled().map { clip in
            (clip, taste.liking(clip.genres, kind: CinesPicks.kind(clip.route.kind == .tv, anime: clip.anime)) + memory.liking(clip.route) * 0.2 + Double.random(in: 0..<0.7))
        }.sorted { $0.1 > $1.1 }.map(\.0)
        channelClips += ranked.filter { clip in count[clip.route, default: 0] += 1; return count[clip.route]! <= 2 }
    }

    /// Why a channel's clip is here: it's in your diary, or of a genre you like.
    private func reason(_ title: Candidate, _ store: DiaryStore) -> String? {
        if let id = store.libraryIdentity(CatalogItem(id: title.route.id, mediaType: title.route.kind, name: title.name)), let status = store.title(id)?.status {
            return status == "planned" ? "On your Planned list" : status == "completed" ? "You’ve watched this" : nil
        }
        let best = title.genres.flatMap(CinesPicks.genres).max { (taste.genres[$0] ?? 0) < (taste.genres[$1] ?? 0) }
        return best.flatMap { (taste.genres[$0] ?? 0) >= 0.3 ? "Because you like " + $0 : nil }
    }

    /// How far a channel's uploads and Shorts have been read with the YouTube key.
    struct ChannelPages: Codable, Sendable {
        var uploads: String?
        var shorts: String?
        var uploadsDone = false
        var shortsDone = false
        var more: Bool { !uploadsDone || !shortsDone }
    }

    /// A channel's next videos: with a key, the next 50 of its uploads and of its Shorts (going
    /// back as far as the channel goes); without one, or if YouTube can't be asked, its feeds' newest.
    nonisolated private static func channelVideos(_ channel: CinesChannels.Channel, pages: ChannelPages?, key: String?) async -> ([CinesChannels.Video], ChannelPages?) {
        guard let key else { return (await CinesChannels.videos(channel), nil) }
        let state = pages ?? ChannelPages()
        let tail = String(channel.id.dropFirst(2))
        async let shorts = page("UUSH" + tail, token: state.shorts, done: state.shortsDone, key: key)
        // Its long videos alone (in the list of all uploads, a Short could pass for a wide clip).
        async let uploads = page("UULF" + tail, token: state.uploads, done: state.uploadsDone, key: key)
        let short = await shorts, upload = await uploads
        if pages == nil, short == nil, upload == nil { return (await CinesChannels.videos(channel), nil) }
        var after = state
        if let short { after.shorts = short.next; after.shortsDone = short.next == nil } else { after.shortsDone = true }
        if let upload { after.uploads = upload.next; after.uploadsDone = upload.next == nil } else { after.uploadsDone = true }
        let shortIDs = Set((short?.videos ?? []).map(\.id))
        var found = (short?.videos ?? []).map { CinesChannels.Video(id: $0.id, title: $0.title, short: true, channel: channel) }
        for video in upload?.videos ?? [] where !shortIDs.contains(video.id) {
            found.append(CinesChannels.Video(id: video.id, title: video.title, short: false, channel: channel))
        }
        return (found, after)
    }
    nonisolated private static func page(_ playlist: String, token: String?, done: Bool, key: String) async -> (videos: [CinesYouTube.Video], next: String?)? {
        if done { return ([], nil) }
        return await CinesYouTube.playlist(playlist, page: token, key: key)
    }

    /// For you with a YouTube key: scenes from one title in your diary each time more clips load
    /// (Planned first), found by a YouTube search (100 units; at most `CinesYouTube.searchesPerDay`).
    /// A video is kept when its title names the show and it isn't a reaction, review, edit or the
    /// like; the official channels' come first.
    private func searchScenes(_ store: DiaryStore, token: String) async {
        guard let key = CinesYouTube.key, channelClips.count < 10 else { return }
        if sceneTitles == nil {
            // Planned, and what you've finished and liked. Not a show you're part-way through: a scene
            // can give away what's ahead.
            let titles = store.workspace.titles.filter { $0.deletedAt == nil && $0.tmdbId != nil }
            let planned = Self.because("On your Planned list", titles.filter { $0.status == "planned" }.shuffled().compactMap(Self.candidate))
            let others = Self.because("You’ve watched this", titles.filter { $0.status == "completed" && ($0.favorite || ($0.score ?? 7) >= 7) }.shuffled().compactMap(Self.candidate))
            sceneTitles = CinesPicks.alternate(planned, others).filter { memory.mayShow($0.route) }.prefix(60).map { $0 }
        }
        guard let title = sceneTitles?.first, CinesYouTube.takeSearch() else { return }
        sceneTitles?.removeFirst()
        let name = title.name
        let found = await CinesYouTube.search(name + (title.anime ? " anime scene" : " scene"), key: key, region: CinesYouTube.region)
        let official = Set(CinesChannels.all.map(\.id))
        let needle = CinesChannels.comparable(name)
        let skip = ["reaction", "react", "review", "explained", "explain", "amv", "edit", "fan made", "fanmade", "theory", "theories",
                    "breakdown", "recap", "ranking", "ranked", "top 10", "top 5", "analysis", "podcast", "parody", "tier list", "meme"]
        let kept = found.filter { video in
            let words = CinesChannels.comparable(video.title)
            return (" " + words + " ").contains(" " + needle + " ") && !skip.contains { (" " + words + " ").contains(" " + $0 + " ") }
                && !seenClips.contains(video.id) && memory.saved.clips[video.id] == nil && !Self.failed.contains(video.id)
                && CinesPicks.isClip(video.title, seconds: nil)
        }.sorted { official.contains($0.channelID) && !official.contains($1.channelID) }.prefix(3)
        let scenes = kept.map { Self.clip($0.id, kind: "Scene", title: title, video: $0.title) }
        for video in kept { if let channel = video.channelTitle { channels[video.id] = channel } }
        channelClips += scenes
    }

    /// The title a video names: among the names in its title, the one TMDB has under that very
    /// name (the most popular when several do), else TMDB's best match when it's close enough
    /// (`CinesChannels.same`). An anime channel's videos match anime only.
    private func match(_ tries: [String], anime: Bool) -> Candidate? {
        var exact: [Candidate] = [], close: [Candidate] = []
        for name in tries {
            let found = (named[name] ?? []).filter { !anime || $0.anime }
            exact += found.filter { CinesChannels.same(name, $0.name, best: false) || $0.original.map { CinesChannels.same(name, $0, best: false) } == true }
            if let best = found.first, CinesChannels.same(name, best.name, best: true) || best.original.map({ CinesChannels.same(name, $0, best: true) }) == true {
                close.append(best)
            }
        }
        return exact.max { $0.popularity < $1.popularity } ?? close.first
    }

    /// Whether a title belongs in this tab.
    private func fits(_ title: Candidate) -> Bool {
        switch tab {
        case .forYou: true
        case .anime: title.anime
        case .shows: !title.anime && title.route.kind == .tv
        case .movies: !title.anime && title.route.kind == .movie
        }
    }

    nonisolated private static func kind(_ video: CinesChannels.Video) -> String {
        let words = CinesChannels.comparable(video.title)
        if words.contains("teaser") { return "Teaser" }
        if words.contains("trailer") { return words.contains("official") ? "Official trailer" : "Trailer" }
        if video.short { return "Short" }
        if words.contains("opening") { return "Opening" }
        return "Clip"
    }

    nonisolated private static func clip(_ id: String, kind: String, title: Candidate, short: Bool = false, video: String? = nil, published: String? = nil) -> CinesClip {
        CinesClip(id: id, kind: kind, name: title.name, year: title.year, route: title.route, anime: title.anime, genres: title.genres,
                  poster: title.poster, backdrop: title.backdrop, short: short, video: video, published: published, why: title.why, rating: title.rating, overview: title.overview)
    }

    // MARK: Titles

    /// The next titles for this tab: from its sources, without those you've seen, hidden or lately had
    /// here, the ones that suit you first (with some chance in it, so no two visits go alike).
    private func fill(_ store: DiaryStore, token: String) async throws {
        fills += 1
        if tab == .forYou { try await fillForYou(store, token: token); return }
        let today = DiaryDate.day(store.now)
        var found: [Candidate] = []
        switch tab {
        case .shows:
            async let trend = source("trending.tv", "trending/tv/week", [:], .tv, last: 10, token: token)
            async let popular = source("popular.tv", "discover/tv", ["sort_by": "popularity.desc", "vote_count.gte": "100", "without_genres": "10763,10764,10766,10767"], .tv, last: 40, token: token)
            async let new = source("new.tv", "discover/tv", ["sort_by": "popularity.desc", "first_air_date.gte": Self.day(today, -45), "first_air_date.lte": Self.day(today, 90)], .tv, last: 5, token: token)
            found = Self.because("Trending", try await trend) + ((try? await popular) ?? []) + Self.dated((try? await new) ?? [], today: today)
        case .movies:
            async let trend = source("trending.movie", "trending/movie/week", [:], .movie, last: 10, token: token)
            async let popular = source("popular.movie", "discover/movie", ["sort_by": "popularity.desc", "vote_count.gte": "300", "include_adult": "false"], .movie, last: 40, token: token)
            async let new = source("new.movie", "discover/movie", ["sort_by": "popularity.desc", "primary_release_date.gte": Self.day(today, -45), "primary_release_date.lte": Self.day(today, 120), "include_adult": "false"], .movie, last: 5, token: token)
            found = Self.because("Trending", try await trend) + ((try? await popular) ?? []) + Self.dated((try? await new) ?? [], today: today)
        default:
            let anime = ["with_genres": "16", "with_original_language": "ja", "sort_by": "popularity.desc", "include_adult": "false"]
            async let shows = source("anime.tv", "discover/tv", anime, .tv, last: 40, token: token)
            async let movies = source("anime.movie", "discover/movie", anime.merging(["vote_count.gte": "50"]) { $1 }, .movie, last: 15, token: token)
            async let new = source("anime.new", "discover/tv", anime.merging(["first_air_date.gte": Self.day(today, -100)]) { $1 }, .tv, last: 4, token: token)
            found = try await shows + ((try? await movies) ?? []) + Self.dated((try? await new) ?? [], today: today)
        }
        if fills >= 60 { exhausted = true }
        choose(14, from: found, store: store)
    }

    /// For you. Each round reads a little from each source and keeps a few of each, so it stays yours
    /// without going stale: titles like ones you loved, your Planned list, what's trending or coming,
    /// highly rated ones in genres you like, and one from outside them.
    private func fillForYou(_ store: DiaryStore, token: String) async throws {
        if mine == nil { prepareForYou(store) }
        let today = DiaryDate.day(store.now)
        let own = Array((mine ?? []).prefix(3))
        mine?.removeFirst(own.count)
        let kind: MediaKind = fills.isMultiple(of: 2) ? .movie : .tv, other: MediaKind = kind == .movie ? .tv : .movie
        let genre = liked.randomElement()
        let away = Self.outside(liked.map(\.name)).randomElement()
        let picks = Array(seeds.shuffled().prefix(3))

        async let trending = source("trending.all", "trending/all/week", [:], nil, last: 8, token: token)
        let field = kind == .movie ? "primary_release_date" : "first_air_date"
        async let soon = source("soon." + kind.rawValue, "discover/" + Self.path(kind),
                                ["sort_by": "popularity.desc", field + ".gte": Self.day(today, -30), field + ".lte": Self.day(today, 100), "include_adult": "false"], kind, last: 4, token: token)
        async let rated = source("rated." + other.rawValue, "discover/" + Self.path(other), ["sort_by": "vote_average.desc", "vote_count.gte": other == .movie ? "1500" : "500", "include_adult": "false"], other, last: 25, token: token)
        var inGenre: [Candidate] = [], surprise: [Candidate] = []
        if let genre {
            inGenre = (try? await source("genre.\(genre.kind.rawValue).\(genre.id)", "discover/" + Self.path(genre.kind), ["with_genres": String(genre.id), "sort_by": "popularity.desc", "vote_count.gte": "150", "vote_average.gte": "6.5", "include_adult": "false"], genre.kind, last: 12, token: token)) ?? []
        }
        if let away {
            surprise = (try? await source("away.\(away.id)", "discover/movie", ["with_genres": String(away.id), "sort_by": "vote_average.desc", "vote_count.gte": "1200", "include_adult": "false"], .movie, last: 6, token: token)) ?? []
        }
        var similar: [[Candidate]] = []
        for seed in picks {
            let more = (try? await source("like.\(seed.route.kind.rawValue).\(seed.route.id)", "\(Self.path(seed.route.kind))/\(seed.route.id)/recommendations", [:],
                                          seed.route.kind, last: 2, token: token)) ?? []
            similar.append(Self.because(seed.why, more))
        }
        var trendingError: Error?
        let trend: [Candidate]
        do { trend = try await trending } catch { trend = []; trendingError = error }
        let coming = Self.dated((try? await soon) ?? [], today: today), top = (try? await rated) ?? []
        if let trendingError, own.isEmpty, coming.isEmpty, top.isEmpty, similar.allSatisfy(\.isEmpty) { throw trendingError }
        if fills >= 80 { exhausted = true }
        var round: [Candidate] = []
        for list in similar { round += pick(2, from: list, store: store) }
        round += pick(2, from: Self.because("Trending", trend), store: store)
        round += pick(2, from: coming, store: store)
        round += pick(1, from: Self.because("Highly rated", top), store: store)
        if let genre { round += pick(2, from: Self.because("Because you like " + genre.name, inGenre), store: store) }
        round += pick(1, from: Self.because("Something different", surprise), store: store)
        round += own.filter { seenTitles.insert(CinesPicks.key($0.route)).inserted }
        queue += CinesPicks.choose(round.count, from: round.shuffled().map { .init(title: $0, score: 0) }, after: Array(queue.suffix(3)), using: &random)
    }

    /// One source's next page (on from the last visit's). A page that couldn't be read is asked for again.
    private func source(_ name: String, _ path: String, _ query: [String: String], _ kind: MediaKind?, last: Int, token: String) async throws -> [Candidate] {
        let place = tab.rawValue + "." + name
        var query = query
        query["page"] = String(memory.nextPage(place, last: last))
        do { return try await Self.titles(path, query, kind: kind, token: token) }
        catch { memory.putBack(place); throw error }
    }
    /// A show you're part-way through, or put aside: its new clips can give away what's ahead.
    private static func underway(_ title: Candidate, _ store: DiaryStore) -> Bool {
        guard let id = store.libraryIdentity(CatalogItem(id: title.route.id, mediaType: title.route.kind, name: title.name)), let status = store.title(id)?.status else { return false }
        return status != "planned" && status != "completed"
    }
    private func choose(_ count: Int, from found: [Candidate], store: DiaryStore) {
        queue += pick(count, from: found, store: store)
    }
    /// The ones that suit, of those not here yet, seen, hidden or resting.
    private func pick(_ count: Int, from found: [Candidate], store: DiaryStore) -> [Candidate] {
        let fresh = found.compactMap { item -> CinesPicks.Pick? in
            guard fits(item), !seenTitles.contains(CinesPicks.key(item.route)), memory.mayShow(item.route) else { return nil }
            var item = item
            if let id = store.libraryIdentity(CatalogItem(id: item.route.id, mediaType: item.route.kind, name: item.name)), let status = store.title(id)?.status {
                // What you're watching, dropped or put aside isn't something to find here.
                guard status == "planned" || status == "completed" && Double.random(in: 0..<1) < 0.2 else { return nil }
                item.watched = status == "completed"
                item.why = status == "planned" ? "On your Planned list" : "You’ve watched this"
            }
            return .init(title: item, score: CinesPicks.score(item, taste: taste, liking: memory.liking(item.route)))
        }
        let chosen = CinesPicks.choose(count, from: fresh, after: Array(queue.suffix(3)), using: &random)
        for item in chosen { seenTitles.insert(CinesPicks.key(item.route)) }
        return chosen
    }
    nonisolated private static func because(_ why: String, _ list: [Candidate]) -> [Candidate] {
        list.map { var item = $0; item.why = why; return item }
    }
    /// "Coming 14 January" or "New": titles just out or on their way.
    nonisolated static func dated(_ list: [Candidate], today: String) -> [Candidate] {
        list.map { item in
            var item = item
            guard let day = item.released, day.count == 10 else { return item }
            if day <= today { item.why = "New" }
            else if let date = DiaryDate.parse(day + "T12:00:00Z") {
                item.why = "Coming " + date.formatted(Date.FormatStyle(timeZone: .gmt).day().month(.wide))
            }
            return item
        }
    }
    nonisolated private static func day(_ today: String, _ days: Int) -> String {
        guard let date = DiaryDate.parse(today + "T12:00:00Z") else { return today }
        return date.addingTimeInterval(Double(days) * 86_400).formatted(.iso8601.year().month().day())
    }
    /// Film genres away from the ones you watch most.
    private static func outside(_ names: [String]) -> [(id: Int, name: String)] {
        let own = Set(names.flatMap(CinesPicks.genres))
        return [("Comedy", 35), ("Crime", 80), ("Documentary", 99), ("Drama", 18), ("Fantasy", 14), ("History", 36), ("Horror", 27), ("Mystery", 9648),
                ("Romance", 10749), ("Science Fiction", 878), ("Thriller", 53), ("War", 10752), ("Western", 37), ("Adventure", 12)]
            .filter { own.isDisjoint(with: CinesPicks.genres($0.0)) }.map { (id: $0.1, name: $0.0) }
    }

    /// Reads your diary once: Planned titles and finished ones you liked (their scenes), the ones to take
    /// recommendations from (loved, or watched lately), and the genres you like most.
    private func prepareForYou(_ store: DiaryStore) {
        let titles = store.workspace.titles.filter { $0.deletedAt == nil && $0.tmdbId != nil }
        let planned = Self.because("On your Planned list", titles.filter { $0.status == "planned" }.shuffled().compactMap(Self.candidate))
        let finished = titles.filter { $0.status == "completed" && ($0.favorite || ($0.score ?? 0) >= 7) }.shuffled().compactMap(Self.candidate).map { item -> Candidate in
            var item = item
            item.watched = true; item.why = "You’ve watched this"
            return item
        }
        // Two you plan for each you've seen.
        var own: [Candidate] = [], plans = planned[...], seen = finished[...]
        while !plans.isEmpty || !seen.isEmpty { own += plans.prefix(2); plans = plans.dropFirst(2); own += seen.prefix(1); seen = seen.dropFirst(1) }
        mine = Array(own.filter { memory.mayShow($0.route) }.prefix(90))

        let strong = titles.compactMap { title -> (MediaTitle, Double)? in
            guard let id = title.tmdbId, ["watching", "completed"].contains(title.status),
                  let weight = signals[JellyTaste.key(id, movie: !title.isSeries)]?.weight, weight > 0.15 else { return nil }
            return (title, weight)
        }.sorted { $0.1 > $1.1 }.prefix(40)
        seeds = strong.compactMap { title, _ in
            title.tmdbId.map { Seed(route: CatalogRoute(kind: title.isSeries ? .tv : .movie, id: $0), why: "Because you " + (title.favorite || (title.score ?? 0) >= 8 ? "loved " : "watched ") + title.name) }
        }
        let top = Set(titles.flatMap(\.genres)).map { name in (name, CinesPicks.genres(name).compactMap { taste.genres[$0] }.max() ?? 0) }
            .filter { $0.1 > 0.2 }.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
        liked = top.flatMap { name -> [(kind: MediaKind, id: Int, name: String)] in
            var found: [(kind: MediaKind, id: Int, name: String)] = []
            if let id = Self.movieGenreIDs[name] { found.append((kind: .movie, id: id, name: name.lowercased())) }
            if let id = Self.tvGenreIDs[name] { found.append((kind: .tv, id: id, name: name.lowercased())) }
            return found
        }
    }

    private static func candidate(_ title: MediaTitle) -> Candidate? {
        guard let id = title.tmdbId else { return nil }
        let anime = title.category.hasPrefix("anime")
        return Candidate(route: CatalogRoute(kind: title.isSeries ? .tv : .movie, id: id), name: title.name, year: title.year, anime: anime,
                         genres: Array(title.genres.filter { $0 != "Animation" || !anime }.prefix(2)),
                         poster: title.poster, backdrop: title.backdrop, popularity: 0, rating: title.communityScore, votes: 200, overview: title.overview)
    }

    nonisolated private static func path(_ kind: MediaKind) -> String { kind == .movie ? "movie" : "tv" }

    /// Genre names (as the diary keeps them) to TMDB's ids, for movies and for TV.
    private static let movieGenreIDs: [String: Int] = [
        "Action": 28, "Action & Adventure": 28, "Adventure": 12, "Animation": 16, "Comedy": 35, "Crime": 80, "Documentary": 99,
        "Drama": 18, "Family": 10751, "Fantasy": 14, "History": 36, "Horror": 27, "Music": 10402, "Mystery": 9648, "Romance": 10749,
        "Science Fiction": 878, "Sci-Fi": 878, "Sci-Fi & Fantasy": 878, "Thriller": 53, "War": 10752, "War & Politics": 10752, "Western": 37,
    ]
    private static let tvGenreIDs: [String: Int] = [
        "Action": 10759, "Action & Adventure": 10759, "Adventure": 10759, "Animation": 16, "Comedy": 35, "Crime": 80, "Documentary": 99,
        "Drama": 18, "Family": 10751, "Kids": 10762, "Mystery": 9648, "Reality": 10764, "Science Fiction": 10765, "Sci-Fi": 10765,
        "Fantasy": 10765, "Sci-Fi & Fantasy": 10765, "War": 10768, "War & Politics": 10768, "Western": 37,
    ]

    nonisolated private static func titles(_ path: String, _ query: [String: String], kind: MediaKind?, token: String) async throws -> [Candidate] {
        let data = try await TMDBDirect.data(path, query: query, token: token)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return (object["results"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["id"] as? Int, id > 0, item["adult"] as? Bool != true else { return nil }
            let media: MediaKind
            if let kind { media = kind }
            else if let type = item["media_type"] as? String, let kind = MediaKind(rawValue: type) { media = kind }
            else { return nil }
            guard let name = (item["name"] ?? item["title"]) as? String, !name.isEmpty else { return nil }
            let date = (item["first_air_date"] ?? item["release_date"]) as? String
            let year = date.flatMap { Int($0.prefix(4)) }
            let genreIDs = item["genre_ids"] as? [Int] ?? []
            let anime = genreIDs.contains(16) && (item["original_language"] as? String) == "ja"
            return Candidate(route: CatalogRoute(kind: media, id: id), name: String(name.prefix(200)), year: year, anime: anime,
                             genres: genreIDs.compactMap { genreNames[$0] }.filter { $0 != "Animation" || !anime },
                             poster: CatalogTools.image(item["poster_path"] as? String, size: "w342"),
                             backdrop: CatalogTools.image(item["backdrop_path"] as? String, size: "w780"),
                             popularity: item["popularity"] as? Double ?? 0,
                             original: (item["original_name"] ?? item["original_title"]) as? String,
                             rating: (item["vote_average"] as? Double).flatMap { $0 > 0 ? $0 : nil }, votes: item["vote_count"] as? Int ?? 0,
                             released: date.flatMap { $0.isEmpty ? nil : $0 }, overview: item["overview"] as? String ?? "")
        }
    }

    // MARK: Videos

    /// One video for each title, read side by side: one you haven't had.
    /// Those that couldn't be asked about come back too, with why.
    private func videos(_ titles: [Candidate], token: String) async -> (clips: [CinesClip], unread: [Candidate], problem: Error?) {
        let answers = await withTaskGroup(of: (Int, Result<[CinesClip], Error>).self) { group in
            for (index, title) in titles.enumerated() {
                group.addTask {
                    let path = "\(title.route.kind == .movie ? "movie" : "tv")/\(title.route.id)/videos"
                    do { return (index, .success(Self.pick(try await TMDBDirect.data(path, query: ["include_video_language": title.anime ? "en,ja" : "en"], token: token), title: title))) }
                    catch { return (index, .failure(error)) }
                }
            }
            var all: [(Int, Result<[CinesClip], Error>)] = []
            for await answer in group { all.append(answer) }
            return all.sorted { $0.0 < $1.0 }
        }
        let failed = Self.failed
        var clips: [CinesClip] = [], unread: [Candidate] = [], problem: Error?
        for (index, answer) in answers {
            switch answer {
            case .success(let list):
                if let clip = list.first(where: { !failed.contains($0.id) && !memory.seen($0) && !CinesPicks.had($0, seenClips.contains) }) { clips.append(clip) }
            case .failure(let error):
                if Self.passes(error) { unread.append(titles[index]); problem = error }
            }
        }
        return (clips, unread, problem)
    }
    /// A failure that may be over the next time: no connection, a busy or failing server (tried three times).
    nonisolated static func passes(_ error: Error) -> Bool {
        !(error is CancellationError)
    }

    nonisolated private static let typeRank = ["Trailer": 0, "Teaser": 1, "Clip": 2, "Featurette": 3, "Opening Credits": 4, "Behind the Scenes": 5]

    /// A title's videos in the order to show them: its trailer first, then its scenes, teasers and the
    /// rest, official and newest first. For a title you've seen, the scenes and no trailer.
    nonisolated static func pick(_ data: Data, title: Candidate) -> [CinesClip] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let videos = (object["results"] as? [[String: Any]] ?? []).compactMap { item -> Video? in
            guard item["site"] as? String == "YouTube", let key = item["key"] as? String,
                  key.range(of: #"^[A-Za-z0-9_-]{6,20}$"#, options: .regularExpression) != nil,
                  let type = item["type"] as? String, typeRank[type] != nil else { return nil }
            // English videos only (owner's call, 25 Nov 2026: Alien came up with Disney+ Japan's
            // trailer); anime may also have Japanese ones, English first.
            let language = item["iso_639_1"] as? String ?? ""
            guard language == "en" || (title.anime && language == "ja") else { return nil }
            return Video(key: key, type: type, name: item["name"] as? String ?? "", official: item["official"] as? Bool ?? false, published: item["published_at"] as? String ?? "", english: language == "en")
        }.sorted {
            if $0.official != $1.official { return $0.official }
            if $0.english != $1.english { return $0.english }
            return $0.published > $1.published
        }
        // One of each kind in turn, so the next time a title comes it's with something else.
        let order = title.watched ? ["Clip", "Featurette", "Behind the Scenes", "Opening Credits"] : ["Trailer", "Clip", "Teaser", "Featurette", "Behind the Scenes", "Opening Credits"]
        var left = order.map { type in videos.filter { $0.type == type } }, chosen: [Video] = []
        while left.contains(where: { !$0.isEmpty }) {
            for index in left.indices where !left[index].isEmpty { chosen.append(left[index].removeFirst()) }
        }
        return chosen.map { clip($0.key, kind: $0.label, title: title, video: $0.name, published: $0.published) }
    }

    /// TMDB's genre ids (the same for every language and stable for years), movie and TV together.
    nonisolated private static let genreNames: [Int: String] = [
        28: "Action", 12: "Adventure", 16: "Animation", 35: "Comedy", 80: "Crime", 99: "Documentary", 18: "Drama",
        10751: "Family", 14: "Fantasy", 36: "History", 27: "Horror", 10402: "Music", 9648: "Mystery", 10749: "Romance",
        878: "Sci-Fi", 10770: "TV Movie", 53: "Thriller", 10752: "War", 37: "Western", 10759: "Action", 10762: "Kids",
        10763: "News", 10764: "Reality", 10765: "Sci-Fi & Fantasy", 10766: "Soap", 10767: "Talk", 10768: "War & Politics",
    ]
}

/// One YouTube video TMDB lists for a title.
private struct Video {
    let key: String
    let type: String
    let name: String
    let official: Bool
    let published: String
    let english: Bool
    var label: String {
        switch type {
        case "Trailer": official ? "Official trailer" : "Trailer"
        case "Teaser": "Teaser"
        case "Clip": "Clip"
        case "Featurette": "Featurette"
        case "Opening Credits": "Opening"
        default: "Behind the scenes"
        }
    }
}

// MARK: A title's trailer

extension CinesFeed {
    /// A title's trailer for its page's cover: TMDB's YouTube trailer (else teaser), official first,
    /// English (anime: Japanese too, English first), the newest.
    static func trailer(tmdb: Int, series: Bool, anime: Bool, token: String) async -> String? {
        let path = "\(series ? "tv" : "movie")/\(tmdb)/videos"
        guard let data = try? await TMDBDirect.data(path, query: ["include_video_language": anime ? "en,ja" : "en"], token: token) else { return nil }
        return bestTrailer(data, anime: anime)
    }
    nonisolated static func bestTrailer(_ data: Data, anime: Bool) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        struct Found { let key: String; let trailer: Bool; let official: Bool; let english: Bool; let published: String }
        let found = (object["results"] as? [[String: Any]] ?? []).compactMap { item -> Found? in
            guard item["site"] as? String == "YouTube", let key = item["key"] as? String,
                  key.range(of: #"^[A-Za-z0-9_-]{6,20}$"#, options: .regularExpression) != nil,
                  let type = item["type"] as? String, type == "Trailer" || type == "Teaser" else { return nil }
            let language = item["iso_639_1"] as? String ?? ""
            guard language == "en" || (anime && language == "ja") else { return nil }
            return Found(key: key, trailer: type == "Trailer", official: item["official"] as? Bool ?? false,
                         english: language == "en", published: item["published_at"] as? String ?? "")
        }
        return found.sorted {
            if $0.official != $1.official { return $0.official }
            if $0.english != $1.english { return $0.english }
            if $0.trailer != $1.trailer { return $0.trailer }
            return $0.published > $1.published
        }.first?.key
    }
}
