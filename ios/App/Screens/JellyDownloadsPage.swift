import SwiftUI

// MARK: Downloads (owner's drawing, 24 December 2026: a row of posters in My List, as the other rows)

/// Every title on the phone.
struct JellyDownloadsRoute: Hashable {}
/// One show's episodes on the phone.
struct JellyDownloadedShowRoute: Hashable { let id: String; let name: String }

/// One poster: a film or video, or a show with every episode of it on the phone.
struct JellyDownloadTitle: Identifiable {
    let id: String
    /// Never empty; a show's in order.
    let entries: [JellyDownload]
    var first: JellyDownload { entries[0] }
    var show: Bool { first.item.kind == "Episode" }
    var name: String { (show ? first.item.SeriesName : nil) ?? first.item.Name ?? "Video" }

    static func key(_ entry: JellyDownload) -> String {
        guard entry.item.kind == "Episode", let show = entry.item.SeriesId ?? entry.item.SeriesName else { return entry.id }
        // Each server's episodes under a poster of their own (removing it takes only those).
        return "show-" + show + "@" + entry.place
    }
    /// Its id without the server's address, for the screen tests.
    var mark: String { id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id }
    /// The newest download first.
    static func all(_ list: [JellyDownload]) -> [Self] {
        Dictionary(grouping: list, by: key).map { Self(id: $0.key, entries: JellyDownloadsPage.ordered($0.value)) }
            .sorted { one, two in
                let first = one.added, second = two.added
                return first == second ? one.id < two.id : first > second
            }
    }
    private var added: Date { entries.map(\.added).max() ?? .distantPast }

    /// The whole poster's: under way while any of it is.
    var state: JellyDownload.State {
        let states = entries.map(\.state)
        return [.loading, .waiting, .paused, .failed].first { states.contains($0) } ?? .done
    }
    private var bytes: Int64 { entries.reduce(0) { $0 + ($1.state == .done ? max($1.bytes, $1.total) : $1.bytes) } }
    private var total: Int64 { entries.reduce(0) { $0 + max($1.bytes, $1.total) } }
    var share: Double { total > 0 ? min(1, Double(bytes) / Double(total)) : 0 }

    /// "2.1 GB", "3 episodes · 4.1 GB", "1.9 of 4.9 GB", "2 of 3 episodes".
    var line: String {
        let whole = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        if show, entries.count > 1 {
            let done = entries.count { $0.state == .done }, some = "\(done) of \(entries.count) episodes"
            return switch state {
            case .done: "\(entries.count) episodes · " + whole
            case .paused: "Paused · \(done) of \(entries.count)"
            default: some
            }
        }
        switch state {
        case .done:
            guard show, let number = first.item.IndexNumber else { return whole }
            let season = first.item.ParentIndexNumber ?? 1
            return (season == 1 ? "Episode \(number)" : "S\(season) E\(number)") + " · " + whole
        case .loading: return Self.part(bytes, of: total) ?? "Starting"
        case .waiting: return first.note ?? "Waiting"
        case .paused: return ["Paused", Self.part(bytes, of: total)].compactMap { $0 }.joined(separator: " · ")
        case .failed: return first.note ?? "Couldn’t download"
        }
    }
    /// The line without a show's size.
    var shortLine: String { show && state == .done ? line.components(separatedBy: " · ").first ?? line : line }
    /// "1.9 of 4.9 GB": one unit for both, short enough for under a poster.
    static func part(_ bytes: Int64, of total: Int64) -> String? {
        guard total > 0 else { return nil }
        let large = total >= 1_000_000_000, unit = large ? 1_000_000_000.0 : 1_000_000.0, places = large ? 1 : 0
        let number = { (value: Int64) in (Double(value) / unit).formatted(.number.precision(.fractionLength(places))) }
        return number(bytes) + " of " + number(total) + (large ? " GB" : " MB")
    }
    /// What ▶ plays: the first one here you haven't seen (all seen: the first).
    var next: JellyDownload? {
        let here = entries.filter { $0.state == .done }
        return here.first { !$0.watched } ?? here.first
    }
    /// Its server is the one JellySpace is on, so its page can open.
    @MainActor var reachable: Bool { JellySpace.client?.place == first.place }
}

/// My List's row of them (none downloaded: no row).
struct JellyDownloadsRow: View {
    @Binding var playing: JellyPlayback?
    @PosterSizing private var posterSize
    @AppStorage(JellyPrefs.captionsKey) private var captions = true
    var body: some View {
        let titles = JellyDownloadTitle.all(JellyDownloads.shared.list)
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                JellyRowHeading(title: "Downloads") { SectionMoreLink(label: "View more Downloads", value: JellyDownloadsRoute(), identifier: "jellyspace-downloads") }
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: captions ? 12 : 6) {
                        ForEach(titles) { title in
                            JellyDownloadTile(title: title, playing: $playing).frame(width: posterSize.homeWidth * (captions ? 1 : 1.2))
                                .transition(.scale(scale: 0.85).combined(with: .opacity))
                        }
                    }
                }.scrollIndicators(.hidden).scrollClipDisabled()
            }
        }
    }
}

/// Its poster as in the other rows, with ▶ (or the ring filling as it comes) on its corner. A tap opens a
/// film's page, or a show's downloaded episodes; held, it plays, opens or removes.
struct JellyDownloadTile: View {
    let title: JellyDownloadTitle
    @Binding var playing: JellyPlayback?
    @Environment(AppRouter.self) private var router
    private var captions: Bool { TilePrefs.shared.jellyCaptions }
    private var corner: CGFloat { Studio.corner(captions ? Gap.posterCorner : 5) }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            link
            JellyDownloadControl(state: title.state, share: title.share, name: title.name, onPoster: true) { act() }
        }
        .contextMenu { menu }
        .animation(.smooth(duration: 0.3), value: title.state)
        .accessibilityElement(children: .contain).accessibilityIdentifier("jellyspace-download-" + title.mark)
    }
    @ViewBuilder private var link: some View {
        if title.show {
            NavigationLink(value: JellyDownloadedShowRoute(id: title.id, name: title.name)) { face }.buttonStyle(.springPress)
        } else if title.first.item.kind == "Movie", title.reachable {
            CardLink(value: JellyDetailRoute(id: title.first.id, name: title.name)) { face }.buttonStyle(.springPress)
        } else {
            // A home video, or from a server that isn't in use: it has no page here, so it plays.
            Button { play() } label: { face }.buttonStyle(.springPress).disabled(title.next == nil)
        }
    }
    private var face: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    let base = JellyServers.shared.client(title.first.place)?.base ?? URL(string: title.first.place)
                    JellyArt(urls: base.flatMap { JellySpace.poster(title.first.item, base: $0) }.map { [$0] } ?? [], shape: .portrait) {
                        Artwork(path: nil, title: title.name, initialsOnly: false)
                    }
                }
                .overlay { Color.black.opacity(title.state == .done ? 0 : 0.5) }
                .clipShape(RoundedRectangle(cornerRadius: corner)).posterArtwork()
                .overlay { RoundedRectangle(cornerRadius: corner).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline) }
            if captions {
                Text(title.name).posterTitle()
                // On a narrow poster a show's episodes, without their size (it was cut off).
                ViewThatFits(in: .horizontal) {
                    Text(title.line).monospacedDigit().posterMetadata().fixedSize()
                    Text(title.shortLine).monospacedDigit().posterMetadata()
                }
            }
        }.contentShape(Rectangle())
    }
    @ViewBuilder private var menu: some View {
        if title.next != nil { Button("Play", systemImage: "play.fill") { play() } }
        switch title.state {
        case .loading, .waiting: Button("Pause", systemImage: "pause.fill") { act() }
        case .paused: Button("Carry on", systemImage: "arrow.down") { act() }
        case .failed: Button("Try again", systemImage: "arrow.clockwise") { act() }
        case .done: EmptyView()
        }
        if title.reachable {
            if title.show, let series = title.first.item.SeriesId {
                Button("Open show", systemImage: "info.circle") { router.push(JellyDetailRoute(id: series, name: title.name), tab: router.selectedTab) }
            } else if title.first.item.kind == "Movie" {
                Button("Open film", systemImage: "info.circle") { router.push(JellyDetailRoute(id: title.first.id, name: title.name), tab: router.selectedTab) }
            }
        }
        Button(title.entries.count > 1 ? "Remove \(title.entries.count) episodes" : title.state == .done ? "Remove download" : "Cancel download", systemImage: "trash", role: .destructive) {
            withAnimation(.smooth) { for entry in title.entries { JellyDownloads.shared.remove(entry.id) } }
        }
    }
    private func play() { playing = title.next.flatMap(JellyDownloadsPage.playback) }
    private func act() {
        let downloads = JellyDownloads.shared
        switch title.state {
        case .done: play()
        case .loading, .waiting: for entry in title.entries where entry.state == .loading || entry.state == .waiting { downloads.pause(entry.id) }
        case .paused, .failed: for entry in title.entries where entry.state == .paused || entry.state == .failed { downloads.resume(entry.id) }
        }
    }
}

/// Everything on the phone, in the same posters.
struct JellyDownloadsPage: View {
    @State private var playing: JellyPlayback?
    @State private var confirmAll = false
    @AppStorage(JellyPrefs.captionsKey) private var captions = true

    static func summary(_ list: [JellyDownload], used: Int64) -> String {
        guard !list.isEmpty else { return "None" }
        return "\(list.count) " + (list.count == 1 ? "video" : "videos") + " · " + ByteCountFormatter.string(fromByteCount: used, countStyle: .file)
    }
    /// Films and other videos by name, episodes by show, then in order.
    nonisolated static func ordered(_ list: [JellyDownload]) -> [JellyDownload] {
        list.sorted { one, two in
            let first = one.item.SeriesName ?? one.item.Name ?? "", second = two.item.SeriesName ?? two.item.Name ?? ""
            let names = first.localizedStandardCompare(second)
            if names != .orderedSame { return names == .orderedAscending }
            return (one.item.ParentIndexNumber ?? 0, one.item.IndexNumber ?? 0) < (two.item.ParentIndexNumber ?? 0, two.item.IndexNumber ?? 0)
        }
    }
    /// From the phone, whichever of your servers it came from (none left: it still plays).
    /// Never streamed instead: with its file gone, the row says so.
    static func playback(_ entry: JellyDownload) -> JellyPlayback? {
        guard JellyDownloads.shared.check(entry) else { return nil }
        let client = JellyServers.shared.client(entry.place) ?? URL(string: entry.place).map { JellyfinClient(base: $0, key: "") }
        return client.flatMap { JellySpace.playback(entry.item, client: $0) }
    }

    var body: some View {
        let downloads = JellyDownloads.shared, titles = JellyDownloadTitle.all(downloads.list)
        Group {
            if titles.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle").font(.app(size: 34, weight: .light)).foregroundStyle(HomeStyle.secondary)
                    Text("No downloads").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                    Text("Hold a film or episode and choose Download.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                }.multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 80)
            } else {
                EdgeToEdgeScroll(frosted: true) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("\(titles.count) " + (titles.count == 1 ? "title" : "titles") + " · " + ByteCountFormatter.string(fromByteCount: downloads.used, countStyle: .file))
                            .font(.app(size: 14)).monospacedDigit().foregroundStyle(HomeStyle.secondary)
                            .accessibilityIdentifier("jellyspace-downloads-total")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: captions ? 12 : 6, alignment: .top), count: 3), alignment: .leading, spacing: captions ? 18 : 6) {
                            ForEach(titles) { JellyDownloadTile(title: $0, playing: $playing).transition(.scale(scale: 0.85).combined(with: .opacity)) }
                        }
                    }.padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 110)
                }
            }
        }
        .diaryScreenBackground()
        .jellyFaceLock().jellyPage()
        .diaryPageNavigation("Downloads")
        .toolbar {
            if !titles.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { Button("Remove all", systemImage: "trash", role: .destructive) { confirmAll = true } } label: { Image(systemName: "ellipsis") }
                        .accessibilityLabel("More")
                }
            }
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Remove all", role: .destructive) { withAnimation(.smooth) { downloads.removeAll() } }
        }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }
}

/// A show's episodes on the phone: a tap plays one, a swipe removes it.
struct JellyDownloadedShowPage: View {
    let route: JellyDownloadedShowRoute
    @State private var playing: JellyPlayback?
    @Environment(\.dismiss) private var dismiss
    @Environment(AppRouter.self) private var router

    var body: some View {
        let title = JellyDownloadTitle.all(JellyDownloads.shared.list).first { $0.id == route.id }
        List {
            if let title {
                Text(title.line).font(.app(size: 14)).monospacedDigit().foregroundStyle(HomeStyle.secondary).downloadRow(bottom: 6)
                let seasons = Set(title.entries.compactMap(\.item.ParentIndexNumber)).count
                ForEach(title.entries) { entry in
                    JellyDownloadRow(entry: entry, season: seasons > 1) { playing = JellyDownloadsPage.playback(entry) }.downloadRow(bottom: 8)
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { withAnimation(.smooth) { JellyDownloads.shared.remove(entry.id) } }.tint(.red) }
                }
                if title.reachable, let series = title.first.item.SeriesId {
                    Button { router.push(JellyDetailRoute(id: series, name: title.name), tab: router.selectedTab) } label: {
                        HStack {
                            Text("Open the show’s page").font(.app(size: 16)).foregroundStyle(HomeStyle.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                        }.padding(.horizontal, 16).frame(height: 50).background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous)).contentShape(Rectangle())
                    }.buttonStyle(.springPress).accessibilityIdentifier("jellyspace-downloaded-show").downloadRow(bottom: 8)
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 10)
        .contentMargins(.bottom, 100, for: .scrollContent)
        .diaryScreenBackground()
        .jellyFaceLock().jellyPage()
        .navigationTitle(route.name).navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
        // The last one removed: back to where it was opened from.
        .onChange(of: title == nil) { _, gone in if gone, playing == nil { dismiss() } }
        .onChange(of: playing == nil) { _, closed in if closed, title == nil { dismiss() } }
        .steadyCover(item: $playing) { JellyPlayerView(playback: $0) }
    }
}
private extension View {
    func downloadRow(bottom: CGFloat) -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: bottom, trailing: 14))
    }
}

/// An episode: its picture, name and size, and ▶ or its ring.
private struct JellyDownloadRow: View {
    let entry: JellyDownload
    /// Its season said too (more than one is here).
    let season: Bool
    let play: () -> Void
    var body: some View {
        let item = entry.item, name = item.Name ?? "Episode"
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    let base = JellyServers.shared.client(entry.place)?.base ?? URL(string: entry.place)
                    Color.clear.frame(width: 138, height: 78)
                        .overlay {
                            ZStack {
                                Rectangle().fill(HomeStyle.card)
                                JellyArt(urls: base.map { JellySpace.widePictures(item, base: $0) } ?? [], shape: .landscape) { Color.clear }
                            }
                        }
                        .overlay { Color.black.opacity(entry.state == .done ? 0 : 0.4) }
                        .clipShape(RoundedRectangle(cornerRadius: Studio.corner(12), style: .continuous)).posterArtwork()
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.IndexNumber.map { "\($0). " + name } ?? name).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        Text((season ? item.ParentIndexNumber.map { "Season \($0) · " } ?? "" : "") + entry.line).font(.app(size: 13)).monospacedDigit().foregroundStyle(HomeStyle.secondary).lineLimit(2)
                            .contentTransition(.numericText())
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(entry.state != .done)
            JellyDownloadControl(state: entry.state, share: entry.share, name: name) {
                switch entry.state {
                case .done: play()
                case .loading, .waiting: JellyDownloads.shared.pause(entry.id)
                case .paused, .failed: JellyDownloads.shared.resume(entry.id)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: entry.state)
        .accessibilityElement(children: .contain).accessibilityIdentifier("jellyspace-download-" + entry.id)
    }
}

/// The ring filling as it comes (a tap pauses), an arrow to carry on, or ▶ when it's here.
struct JellyDownloadControl: View {
    let state: JellyDownload.State
    let share: Double
    let name: String
    /// On a poster's corner: over a dark frosted circle, whatever the picture.
    var onPoster = false
    let tap: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: tap) {
            ZStack {
                if onPoster { Circle().fill(.ultraThinMaterial).overlay(Circle().fill(.black.opacity(0.25))).environment(\.colorScheme, .dark) }
                else { Circle().fill(HomeStyle.card) }
                if state != .done {
                    Circle().stroke(.white.opacity(0.22), lineWidth: 3).padding(1.5)
                    Circle().trim(from: 0, to: share).stroke(ThemeStore.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)).padding(1.5)
                        .animation(reduceMotion ? nil : .linear(duration: 0.5), value: share)
                }
                Image(systemName: symbol).font(.app(size: state == .done ? 14 : 12, weight: .bold)).foregroundStyle(onPoster ? .white : HomeStyle.primary)
                    .offset(x: state == .done ? 1 : 0).contentTransition(.symbolEffect(.replace))
            }.frame(width: 34, height: 34).frame(width: 48, height: 48).contentShape(Rectangle())
        }
        .buttonStyle(.springPress)
        .accessibilityLabel(label + " " + name).accessibilityValue(state == .done ? "" : "\(Int(share * 100)) percent")
    }
    private var symbol: String {
        switch state {
        case .done: "play.fill"
        case .loading, .waiting: "pause.fill"
        case .paused: "arrow.down"
        case .failed: "arrow.clockwise"
        }
    }
    private var label: String {
        switch state {
        case .done: "Play"
        case .loading, .waiting: "Pause download of"
        case .paused: "Carry on downloading"
        case .failed: "Try again to download"
        }
    }
}

/// Download, or take it off the phone again, in a title's menu.
struct JellyDownloadButton: View {
    let item: JellyfinClient.Item
    var body: some View {
        if JellyDownloads.downloadable(item) {
            let downloads = JellyDownloads.shared
            if let entry = downloads.entry(item.Id) {
                Button(entry.state == .done ? "Remove download" : "Cancel download", systemImage: entry.state == .done ? "trash" : "xmark.circle") { downloads.remove(entry.id) }
            } else {
                Button("Download", systemImage: "arrow.down.circle") {
                    guard let client = JellySpace.client else { return }
                    downloads.add(item, client: client)
                    Haptics.play(.light)
                }
            }
        }
    }
}

/// At an episode's right: an arrow to download it, a ring filling as it comes (a tap pauses it or carries
/// on), and a filled tick once it's on the phone (a tap asks before removing it).
struct JellyEpisodeDownload: View {
    let item: JellyfinClient.Item
    var body: some View {
        let downloads = JellyDownloads.shared, entry = downloads.entry(item.Id), name = item.Name ?? "episode"
        Group {
            if let entry, entry.state == .done {
                Menu {
                    Button("Remove download", systemImage: "trash", role: .destructive) { downloads.remove(entry.id) }
                } label: { face(entry) }
                .accessibilityLabel(name + ", downloaded")
            } else {
                Button { tap(entry) } label: { face(entry) }
                    .buttonStyle(.springPress)
                    .accessibilityLabel(label(entry) + " " + name).accessibilityValue(entry.map { "\(Int($0.share * 100)) percent" } ?? "")
            }
        }
        .accessibilityIdentifier("jellyspace-episode-download-" + item.Id)
    }
    private func tap(_ entry: JellyDownload?) {
        let downloads = JellyDownloads.shared
        switch entry?.state {
        case nil:
            guard let client = JellySpace.client else { return }
            downloads.add(item, client: client)
            Haptics.play(.light)
        case .loading, .waiting: if let entry { downloads.pause(entry.id) }
        case .paused, .failed: if let entry { downloads.resume(entry.id) }
        case .done: break
        }
    }
    private func face(_ entry: JellyDownload?) -> some View {
        JellyDownloadFace(state: entry?.state, share: entry?.share ?? 0, plain: HomeStyle.secondary, done: ("checkmark.circle.fill", ThemeStore.accent))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    private func label(_ entry: JellyDownload?) -> String { JellyDownloadFace.label(entry?.state) }
}

/// A download's sign: an arrow in a circle, a ring filling as it comes, or that it's here.
struct JellyDownloadFace: View {
    let state: JellyDownload.State?
    let share: Double
    let plain: Color
    let done: (symbol: String, colour: Color)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let under = state != nil && state != .done
        ZStack {
            if under {
                Circle().stroke(HomeStyle.secondary.opacity(0.35), lineWidth: 2.4)
                Circle().trim(from: 0, to: share).stroke(ThemeStore.accent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .linear(duration: 0.5), value: share)
            }
            Image(systemName: symbol).font(.app(size: under ? 10 : 22, weight: under ? .heavy : .regular))
                .foregroundStyle(state == .done ? done.colour : plain).contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 24, height: 24).animation(.smooth(duration: 0.3), value: state)
    }
    private var symbol: String {
        switch state {
        case nil: "arrow.down.circle"
        case .done: done.symbol
        case .loading, .waiting: "pause.fill"
        case .paused: "arrow.down"
        case .failed: "arrow.clockwise"
        }
    }
    static func label(_ state: JellyDownload.State?) -> String {
        switch state {
        case nil, .done: "Download"
        case .loading, .waiting: "Pause download of"
        case .paused: "Carry on downloading"
        case .failed: "Try again to download"
        }
    }
}

/// Download on a film's or show's page, under the story (owner, 25 Dec 2026: in Share's place, which went to
/// •••). A film downloads at a tap; a tap then pauses it or carries on. A show asks what: the next
/// episode, or what's left of the season shown.
struct JellyTitleDownload: View {
    let name: String
    let series: Bool
    /// The film, or the episodes of the season shown.
    let items: [JellyfinClient.Item]
    /// The show's next episode to watch.
    var next: JellyfinClient.Item? = nil
    private var downloads: JellyDownloads { .shared }

    /// All of them as one.
    struct Summary: Equatable {
        var state: JellyDownload.State?
        var share = 0.0
        /// The word under the sign.
        var title = "Download"
    }
    static func summary(_ entries: [JellyDownload], of count: Int, series: Bool) -> Summary {
        guard !entries.isEmpty else { return Summary() }
        let here = entries.filter { $0.state == .done }.count, coming = entries.filter { $0.state != .done }
        if coming.isEmpty { return here >= count ? Summary(state: .done, share: 1, title: "Downloaded") : Summary(title: "\(here) of \(count)") }
        let share = entries.map { $0.state == .done ? 1 : $0.share }.reduce(0, +) / Double(entries.count)
        let state: JellyDownload.State = coming.contains { $0.state == .loading || $0.state == .waiting } ? .loading
            : coming.contains { $0.state == .failed } ? .failed : .paused
        if series { return Summary(state: state, share: share, title: "\(here) of \(entries.count)") }
        let title = switch state { case .paused: "Paused"; case .failed: "Try again"; default: "\(Int(share * 100))%" }
        return Summary(state: state, share: share, title: title)
    }

    var body: some View {
        let entries = items.compactMap { downloads.entry($0.Id) }, now = Self.summary(entries, of: items.count, series: series)
        Group {
            if series || now.state == .done {
                Menu { if series { choices(entries, now) } else { remove(entries) } } label: { face(now) }.menuOrder(.fixed)
                    .accessibilityLabel((now.state == .done ? "Downloaded, " : "Download ") + name)
            } else {
                Button { tap(entries.first) } label: { face(now) }.buttonStyle(.springPress)
                    .accessibilityLabel(JellyDownloadFace.label(now.state) + " " + name)
            }
        }.accessibilityValue(["Download", "Downloaded"].contains(now.title) ? "" : now.title).accessibilityIdentifier("jellyspace-detail-download")
    }
    private func face(_ now: Summary) -> some View {
        VStack(spacing: 6) {
            JellyDownloadFace(state: now.state, share: now.share, plain: HomeStyle.primary, done: ("arrow.down.circle.fill", HomeStyle.primary)).frame(height: 26)
            Text(now.title).underButton()
        }.frame(maxWidth: .infinity).padding(.vertical, 4).contentShape(Rectangle())
    }
    private func tap(_ entry: JellyDownload?) {
        switch entry?.state {
        case nil: add(items)
        case .loading, .waiting: if let entry { downloads.pause(entry.id) }
        case .paused, .failed: if let entry { downloads.resume(entry.id) }
        case .done: break
        }
    }
    private func add(_ items: [JellyfinClient.Item]) {
        guard let client = JellySpace.client else { return }
        downloads.add(items, client: client)
        Haptics.play(.light)
    }
    /// What's left to watch of the season shown, all of it once you've seen it, without what's here already.
    static func wanted(_ episodes: [JellyfinClient.Item], has: (String) -> Bool) -> [JellyfinClient.Item] {
        let left = episodes.filter { $0.UserData?.Played != true }
        return (left.isEmpty ? episodes : left).filter { !has($0.Id) }
    }
    @ViewBuilder private func choices(_ entries: [JellyDownload], _ now: Summary) -> some View {
        let wanted = Self.wanted(items) { downloads.entry($0) != nil }
        if let next, downloads.entry(next.Id) == nil {
            let place = [next.ParentIndexNumber.map { "S\($0)" }, next.IndexNumber.map { "E\($0)" }].compactMap { $0 }.joined(separator: " ")
            Button("Download " + (place.isEmpty ? "next episode" : place), systemImage: "arrow.down.circle") { add([next]) }.accessibilityIdentifier("jellyspace-download-next")
        }
        if !wanted.isEmpty, !(wanted.count == 1 && wanted.first?.Id == next?.Id) {
            // Short, so the menu keeps it on one line.
            Button(wanted.count == items.count ? "Download season" : "Download \(wanted.count) left", systemImage: "square.and.arrow.down.on.square") { add(wanted) }
                .accessibilityIdentifier("jellyspace-download-season")
        }
        let coming = entries.filter { $0.state != .done }
        if !coming.isEmpty {
            if now.state == .loading {
                Button("Pause downloads", systemImage: "pause") { for entry in coming where entry.state != .failed { downloads.pause(entry.id) } }
            } else {
                Button("Carry on downloading", systemImage: "arrow.clockwise") { for entry in coming { downloads.resume(entry.id) } }
            }
        }
        if !entries.isEmpty { Divider(); remove(entries) }
    }
    private func remove(_ entries: [JellyDownload]) -> some View {
        Button(series ? "Remove season’s downloads" : "Remove download", systemImage: "trash", role: .destructive) { for entry in entries { downloads.remove(entry.id) } }
    }
}
