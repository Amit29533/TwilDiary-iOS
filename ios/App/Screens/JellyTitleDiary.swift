import AetherEngine
import SwiftUI
import TwilDiaryCore

// MARK: A JellySpace title in your diary

/// A title page's side of your diary: your rating, when you last watched it, and saving Rate and
/// Planned from JellySpace.
@MainActor enum JellyTitleDiary {
    static func route(_ detail: JellyfinClient.Detail) -> CatalogRoute? {
        guard detail.kind == "Movie" || detail.kind == "Series", let id = JellyDiaryLink.tmdb(detail.ProviderIds) else { return nil }
        return CatalogRoute(kind: detail.kind == "Movie" ? .movie : .tv, id: id)
    }
    /// The diary's own copy, when it has one.
    static func title(_ detail: JellyfinClient.Detail, store: DiaryStore) -> MediaTitle? {
        guard let route = route(detail) else { return nil }
        return title(route, name: detail.Name ?? "", store: store)
    }
    static func title(_ route: CatalogRoute, name: String, store: DiaryStore) -> MediaTitle? {
        store.libraryIdentity(CatalogItem(id: route.id, mediaType: route.kind, name: name)).flatMap { store.title($0) }
    }
    /// "Last watched 12 Nov" (with the year when it isn't this one), "Watched 3 times"; nil for no watch.
    static func watchLine(_ title: MediaTitle, store: DiaryStore) -> String? {
        let events = store.titleScope(title.id).activeEvents
        guard !events.isEmpty else { return nil }
        guard let last = events.compactMap(\.watchedAt).max().flatMap({ DiaryDate.parse($0) }) else {
            return title.isSeries ? nil : "Watched"
        }
        let date = Self.day(last, now: store.now)
        return !title.isSeries && events.count > 1 ? "Watched \(events.count) times · \(date)" : "Last watched \(date)"
    }
    /// The day alone, for under the tick: "27 Apr 2021", "Today".
    static func lastWatched(_ title: MediaTitle, store: DiaryStore) -> String? {
        guard let last = store.titleScope(title.id).activeEvents.compactMap(\.watchedAt).max().flatMap({ DiaryDate.parse($0) }) else { return nil }
        let day = Self.day(last, now: store.now)
        return day.prefix(1).uppercased() + day.dropFirst()
    }
    nonisolated static func day(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
        return date.formatted(sameYear ? style.day().month(.abbreviated) : style.day().month(.abbreviated).year())
    }
    /// Titles on their way into the diary. The stars and the watch itself both ask as a film ends, and
    /// adding it a second time put it back to Planned, its watch gone.
    private static var adding: [CatalogRoute: Task<String?, any Error>] = [:]
    /// The diary's copy, added first when it has none (as + Add does in Search).
    static func ensure(_ route: CatalogRoute, name: String, store: DiaryStore) async throws -> MediaTitle? {
        if let title = title(route, name: name, store: store) { return title }
        let work: Task<String?, any Error>
        if let under = adding[route] { work = under } else {
            work = Task {
                defer { adding[route] = nil }
                let found = try await store.browse(route)
                // Added by hand while it was looked up.
                if let title = title(route, name: name, store: store) { return title.id }
                return await add(found.details, store: store)
            }
            adding[route] = work
        }
        guard let id = try await work.value else { return nil }
        return store.title(id)
    }
    /// Added, and in the diary on screen: that's rebuilt in the background, so asking for the title at
    /// once found nothing, and a first rating said it couldn't be added.
    static func add(_ details: CatalogDetails, store: DiaryStore) async -> String? {
        guard let id = await store.importTitle(details, category: details.suggestedCategory) else { return nil }
        await store.waitForTitle(id)
        return id
    }
    /// Your rating, 1–10 whole (nil clears it). Says why when it couldn't be saved.
    static func rate(_ route: CatalogRoute, name: String, _ value: Int?, store: DiaryStore) async -> String? {
        do {
            // Nothing to clear on a title the diary hasn't got.
            if value == nil, title(route, name: name, store: store) == nil { return nil }
            guard let added = try await ensure(route, name: name, store: store) else { return store.error ?? "Couldn’t add it to your diary." }
            // The watch itself can be on its way in as the film ends: the rating waits its turn.
            if store.busy { _ = await store.readyToRecord() }
            let title = store.title(added.id) ?? added
            let score: Any = value.map { Double(min(10, max(1, $0))) } ?? NSNull()
            return await store.patch(title, values: ["score": score], expectedVersion: title.version) ? nil : store.error ?? "Couldn’t save your rating."
        } catch { return FriendlyError.message(error) }
    }
    /// Planned on or off. A title you've started keeps its watches: it isn't put back to Planned here.
    static func plan(_ route: CatalogRoute, name: String, store: DiaryStore) async -> String? {
        do {
            if let title = title(route, name: name, store: store) {
                if title.status == "planned" { return await store.trash(title) ? nil : store.error ?? "Couldn’t change it." }
                guard store.titleScope(title.id).activeEvents.isEmpty else { return nil }
                return await store.setStatus(title, status: "planned") ? nil : store.error ?? "Couldn’t change it."
            }
            return try await ensure(route, name: name, store: store) == nil ? store.error ?? "Couldn’t add it to your diary." : nil
        } catch { return FriendlyError.message(error) }
    }
}

// MARK: Rating

/// Ten stars you tap or slide across; the star under your finger grows and each step is felt.
struct JellyStars: View {
    @Binding var value: Int
    /// Your finger lifted: the rating to keep.
    let done: (Int) -> Void
    @State private var sliding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The star under a point on the row.
    nonisolated static func star(at x: CGFloat, width: CGFloat) -> Int {
        guard width > 0 else { return 1 }
        return min(10, max(1, Int(x / (width / 10)) + 1))
    }
    var body: some View {
        GeometryReader { box in
            HStack(spacing: 0) {
                ForEach(1...10, id: \.self) { star in
                    let on = star <= value
                    Image(systemName: on ? "star.fill" : "star")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(on ? Color(themed: "#f5c451") : Color.primary.opacity(0.28))
                        .scaleEffect(sliding && star == value && !reduceMotion ? 1.35 : 1, anchor: .bottom)
                        .frame(width: box.size.width / 10, height: box.size.height)
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: value)
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: sliding)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { sliding = true; value = Self.star(at: $0.location.x, width: box.size.width) }
                .onEnded { sliding = false; value = Self.star(at: $0.location.x, width: box.size.width); done(value) })
        }
        .frame(height: 44)
        .haptic(.selection, trigger: value) { _, _ in sliding }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your rating out of 10").accessibilityValue(value == 0 ? "Not rated" : "\(value)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(10, value + 1)
            case .decrement: value = max(1, value - 1)
            @unknown default: return
            }
            done(value)
        }
        .accessibilityIdentifier("jellyspace-rate-stars")
    }
}

/// Rate, from a title page: the number, the stars, and Clear. Saved as your finger lifts.
struct JellyRateSheet: View {
    let name: String
    let route: CatalogRoute
    let saved: Double?
    @State private var value = 0
    @State private var saving: Task<Void, Never>?
    @State private var problem: String?
    @State private var perfect = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(DiaryStore.self) private var store

    var body: some View {
        VStack(spacing: 14) {
            Text(name).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value == 0 ? "–" : "\(value)").font(.app(size: 44, weight: .bold)).monospacedDigit()
                    .contentTransition(.numericText(value: Double(value))).animation(.snappy(duration: 0.2), value: value)
                    .starBurst(trigger: perfect)
                Text("/10").font(.app(size: 17, weight: .medium)).foregroundStyle(HomeStyle.secondary)
            }.foregroundStyle(HomeStyle.primary).accessibilityHidden(true)
            JellyStars(value: $value) { keep($0) }
            if let problem {
                Text(problem).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).multilineTextAlignment(.center)
            }
            HStack {
                Button("Clear") { value = 0; keep(nil) }.disabled(value == 0).accessibilityIdentifier("jellyspace-rate-clear")
                Spacer()
                Button("Done") { dismiss() }.fontWeight(.semibold).accessibilityIdentifier("jellyspace-rate-done")
            }.font(.app(size: 16))
        }
        .padding(.horizontal, 20).padding(.top, 26).padding(.bottom, 8)
        .frame(maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(problem == nil ? 262 : 296)]).presentationDragIndicator(.visible)
        .onAppear { value = saved.map { Int($0.rounded()) } ?? 0 }
    }
    /// One save at a time, the newest last (the diary refuses a second while the first is on its way).
    private func keep(_ rating: Int?) {
        if rating == 10 { perfect += 1 }
        let before = saving
        saving = Task {
            await before?.value
            problem = await JellyTitleDiary.rate(route, name: name, rating, store: store)
        }
    }
}

// MARK: Audio and subtitles chosen before Play

/// The languages to start a video in, chosen on its page.
struct JellyTrackPlan: Equatable, Sendable {
    /// A language code (nil: as Preferences and the file say).
    var audio: String?
    /// The audio track's own name, of several in one language.
    var audioName = ""
    /// A subtitle's key (see JellyPlayerView.subtitleKey), or "off".
    var subtitle: String?
    var subtitleName = ""
}

@MainActor enum JellyTracks {
    /// Your remembered audio or subtitle choice. Carried across a show's episodes (Preferences): what
    /// you picked in this show, and nothing for a film or a show you haven't picked in (your defaults
    /// then apply). Otherwise your last choice anywhere.
    static func remembered(_ kind: String, show: String?) -> String? {
        let defaults = UserDefaults.standard
        if JellyPreferences.perShow {
            guard let show else { return nil }
            return defaults.string(forKey: "jellyspace.\(kind).\(show)")
        }
        return defaults.string(forKey: "jellyspace.\(kind)")
    }
    static func remember(_ kind: String, _ value: String, show: String?) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: JellyPrefs.rememberTracksKey) as? Bool ?? true else { return }
        defaults.set(value, forKey: "jellyspace.\(kind)")
        if let show { defaults.set(value, forKey: "jellyspace.\(kind).\(show)") }
    }
    private static var remembers: Bool { UserDefaults.standard.object(forKey: JellyPrefs.rememberTracksKey) as? Bool ?? true }

    /// The file's tracks as the players know them, numbered in their order here.
    static func tracks(_ streams: [JellyfinClient.Detail.Stream], _ kind: String) -> [TrackInfo] {
        streams.filter { $0.kind == kind }.enumerated().map { place, stream in
            let name = stream.Title ?? ""
            return TrackInfo(id: place, name: name, codec: stream.Codec ?? "", language: stream.Language, channels: stream.Channels ?? 0,
                             isDefault: stream.IsDefault == true, isForced: stream.IsForced == true,
                             isHearingImpaired: stream.IsHearingImpaired == true, isCommentary: JellyMPV.isCommentary(name),
                             isVisualImpaired: JellyMPV.isDescription(name), isExternal: stream.IsExternal == true)
        }
    }
    /// The audio Play starts in: your remembered language, your default ones, else the file's own.
    static func audio(_ tracks: [TrackInfo], show: String?) -> TrackInfo? {
        var wanted: [String] = []
        if remembers, let language = remembered("audioLanguage", show: show) { wanted.append(language) }
        wanted += JellyPreferences.audioLanguages
        for language in wanted { if let track = JellyPlayerView.audio(in: language, of: tracks) { return track } }
        return tracks.first(where: \.isDefault) ?? tracks.first
    }
    /// The subtitle Play starts with (nil: none).
    static func subtitle(_ tracks: [TrackInfo], show: String?) -> TrackInfo? {
        if remembers, let saved = remembered("subtitleLanguage", show: show) {
            if saved == "off" { return nil }
            if let track = JellyPlayerView.subtitle(matching: saved, name: remembered("subtitleName", show: show) ?? "", in: tracks) { return track }
        }
        return JellySubtitlePick.choose(tracks)
    }
    static func language(_ track: TrackInfo) -> String? {
        track.language.flatMap { $0.isEmpty || $0 == "und" ? nil : Locale.current.localizedString(forLanguageCode: $0) }
    }
    /// "English 5.1 · English subtitles".
    static func line(audio: TrackInfo?, subtitle: TrackInfo?, hasSubtitles: Bool) -> String {
        var parts: [String] = []
        if let audio {
            let sound = audio.channels > 0 ? JellyPlayerView.channels(audio.channels) : nil
            let name = JellyPlayerView.withoutSites(audio.name)
            parts.append([language(audio) ?? (name.isEmpty ? "Audio" : name), sound].compactMap { $0 }.joined(separator: " "))
        }
        if let subtitle {
            let name = JellyPlayerView.withoutSites(subtitle.name)
            parts.append((language(subtitle) ?? (name.isEmpty ? "With" : name)) + (subtitle.isForced ? " forced subtitles" : " subtitles"))
        } else if hasSubtitles {
            parts.append("No subtitles")
        }
        return parts.joined(separator: " · ")
    }
}

/// Under Trailer: what Play will sound and read like, and a menu to choose.
struct JellyTracksLine: View {
    let audio: [TrackInfo]
    let subtitles: [TrackInfo]
    @Binding var plan: JellyTrackPlan?
    /// The show whose episodes share the choice.
    let show: String?
    /// The picture, first on the line: "1080p", "4K Dolby Vision".
    var quality: String? = nil

    private var line: String {
        [quality, JellyTracks.line(audio: audioNow, subtitle: subtitleNow, hasSubtitles: !subtitles.isEmpty)].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
    private var audioNow: TrackInfo? {
        if let language = plan?.audio {
            let named = audio.first { JellySubtitlePick.same($0.language, language) && $0.name == plan?.audioName }
            if let track = named ?? JellyPlayerView.audio(in: language, of: audio) { return track }
        }
        return JellyTracks.audio(audio, show: show)
    }
    private var subtitleNow: TrackInfo? {
        if let key = plan?.subtitle {
            if key == "off" { return nil }
            if let track = JellyPlayerView.subtitle(matching: key, name: plan?.subtitleName ?? "", in: subtitles) { return track }
        }
        return JellyTracks.subtitle(subtitles, show: show)
    }

    var body: some View {
        if audio.count > 1 || !subtitles.isEmpty {
            Menu {
                let sounds = JellyPlayerView.names(audio, audio: true).map { ($0.label, $0.id) }
                let words = [("Off", -1)] + JellyPlayerView.names(subtitles, audio: false).map { ($0.label, $0.id) }
                if audio.count > 1, !subtitles.isEmpty {
                    // A row each, as in the player's menu: in one list nothing said which was which.
                    JellyMoreRow.choice("Audio", "speaker.wave.2", audioNow?.id ?? -1, sounds) { chooseAudio($0) }
                    JellyMoreRow.choice("Subtitles", "captions.bubble", subtitleNow?.id ?? -1, words) { chooseSubtitle($0) }
                } else if subtitles.isEmpty {
                    Picker("Audio", selection: Binding(get: { audioNow?.id ?? -1 }, set: { chooseAudio($0) })) {
                        ForEach(sounds, id: \.1) { Text($0.0).tag($0.1) }
                    }.pickerStyle(.inline)
                } else {
                    Picker("Subtitles", selection: Binding(get: { subtitleNow?.id ?? -1 }, set: { chooseSubtitle($0) })) {
                        ForEach(words, id: \.1) { Text($0.0).tag($0.1) }
                    }.pickerStyle(.inline)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(line).lineLimit(1).minimumScaleFactor(0.85)
                        .contentTransition(.opacity)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.app(size: 11, weight: .semibold))
                }
                .font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).frame(minHeight: 32).contentShape(Rectangle())
            }
            .accessibilityLabel("Audio and subtitles").accessibilityValue(line)
            .accessibilityIdentifier("jellyspace-detail-tracks")
        } else if !line.isEmpty {
            // One audio and no subtitles: nothing to choose.
            Text(line).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1).minimumScaleFactor(0.85).frame(minHeight: 32)
        }
    }
    private func chooseAudio(_ id: Int) {
        guard let track = audio.first(where: { $0.id == id }), let language = track.language else { return }
        var next = plan ?? JellyTrackPlan()
        next.audio = language; next.audioName = track.name
        withAnimation(.snappy(duration: 0.2)) { plan = next }
        JellyTracks.remember("audioLanguage", language, show: show)
    }
    private func chooseSubtitle(_ id: Int) {
        var next = plan ?? JellyTrackPlan()
        if let track = subtitles.first(where: { $0.id == id }) {
            let key = JellyPlayerView.subtitleKey(track)
            next.subtitle = key.isEmpty ? nil : key; next.subtitleName = track.name
            if !key.isEmpty { JellyTracks.remember("subtitleLanguage", key, show: show) }
            JellyTracks.remember("subtitleName", track.name, show: show)
        } else {
            next.subtitle = "off"; next.subtitleName = ""
            JellyTracks.remember("subtitleLanguage", "off", show: show)
        }
        withAnimation(.snappy(duration: 0.2)) { plan = next }
    }
}

// MARK: Scores

/// Your rating (a tap changes it), then two public scores, each with its mark, and "+4" for the rest, which open in
/// place (owner, 25 Dec 2026: all six in a row was too much). MDBList's when it's connected, else the server's own.
struct JellyScoresLine: View {
    let mine: Double?
    let scores: [MDBListSyncEngine.SourceScore]
    /// The server's: the community's out of 10 and the critics' in percent.
    var community: Double? = nil
    var critics: Double? = nil
    let rate: () -> Void
    @State private var open = false

    struct Entry: Identifiable, Equatable { let id: String; let text: String }
    static func entries(_ scores: [MDBListSyncEngine.SourceScore]) -> [Entry] {
        var seen = Set<String>()
        let all = scores.map { RatingsStrip<EmptyView>.canonical($0.source) }
        return scores.compactMap { score in
            let key = RatingsStrip<EmptyView>.canonical(score.source)
            guard !RatingsStrip<EmptyView>.isExtra(key, among: all), let text = RatingsStrip<EmptyView>.text(source: key, value: score.value, score: score.score), seen.insert(key).inserted else { return nil }
            return Entry(id: key, text: text)
        }.sorted { order($0.id) < order($1.id) }
    }
    /// The first two are the ones shown: IMDb and Rotten Tomatoes, or MyAnimeList, which only has anime.
    private static func order(_ source: String) -> Int {
        ["imdb", "myanimelist", "tomatoes", "popcorn", "metacritic", "metacriticuser", "letterboxd", "trakt", "tmdb", "rogerebert"].firstIndex(of: source) ?? 99
    }
    /// How many show at first: two, or all three ("+1" would take as much room as the score).
    static func shown(of count: Int) -> Int { count <= 3 ? count : 2 }

    var body: some View {
        let entries = Self.entries(scores), first = Self.shown(of: entries.count), more = entries.count - first
        let own = mine.flatMap { $0 > 0 ? $0 : nil }
        if own != nil || !entries.isEmpty || (community ?? 0) > 0 || (critics ?? 0) > 0 {
            InlineFlowLayout(spacing: 16, rowSpacing: 0) {
                if let own {
                    Button(action: rate) {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill").font(.app(size: 13))
                            Text(own.formatted(.number.precision(.fractionLength(0...1)))).monospacedDigit().contentTransition(.numericText(value: own))
                        }.font(.app(size: 15, weight: .bold)).foregroundStyle(Color(themed: "#f5c451")).modifier(ScoreHeight())
                    }.buttonStyle(.springPress).accessibilityLabel("Your rating, " + own.formatted()).accessibilityHint("Changes it").accessibilityIdentifier("jellyspace-detail-my-rating")
                }
                if entries.isEmpty {
                    if let community, community > 0 {
                        HStack(spacing: 4) { Image(systemName: "star.fill").font(.app(size: 12)).foregroundStyle(HomeStyle.secondary); number(String(format: "%.1f", community)) }
                            .modifier(ScoreHeight()).accessibilityElement(children: .ignore).accessibilityLabel(String(format: "Community score %.1f", community))
                    }
                    if let critics, critics > 0 {
                        HStack(spacing: 5) { Circle().fill(Color(red: 0.98, green: 0.2, blue: 0.04)).frame(width: 9, height: 9); number("\(Int(critics))%") }
                            .modifier(ScoreHeight()).accessibilityElement(children: .ignore).accessibilityLabel("Critics \(Int(critics))%")
                    }
                }
                ForEach(open ? entries : Array(entries.prefix(first))) { entry in
                    HStack(spacing: 6) {
                        RatingSourceMark(source: entry.id).frame(width: entry.id == "imdb" ? 30 : 18, height: 18)
                        number(entry.text)
                    }
                    .modifier(ScoreHeight()).onTapGesture { if more > 0 { toggle() } }
                    .accessibilityElement(children: .ignore).accessibilityLabel(RatingsStrip<EmptyView>.name(entry.id) + " " + entry.text)
                }
                if more > 0 {
                    Button(action: toggle) {
                        Text(open ? "Less" : "+\(more)").font(.app(size: 15, weight: .medium)).foregroundStyle(HomeStyle.secondary).monospacedDigit().frame(minWidth: 30, alignment: .leading).modifier(ScoreHeight())
                    }.buttonStyle(.springPress).accessibilityLabel(open ? "Fewer scores" : "\(more) more scores").accessibilityIdentifier("jellyspace-detail-scores-more")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain).accessibilityIdentifier("jellyspace-detail-scores")
        }
    }
    private func toggle() { withAnimation(.snappy(duration: 0.25)) { open.toggle() } }
    private func number(_ text: String) -> some View {
        Text(text).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).monospacedDigit()
    }
    /// High enough to tap, one line's height for them all.
    private struct ScoreHeight: ViewModifier {
        func body(content: Content) -> some View { content.lineLimit(1).fixedSize().frame(minHeight: 34).contentShape(Rectangle()) }
    }
}
