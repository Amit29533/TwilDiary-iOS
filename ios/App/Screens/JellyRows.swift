import SwiftUI
import TwilDiaryCore

// MARK: The rows JellySpace's pages share

/// A row's heading, and beside it whatever opens the whole of it.
struct JellyRowHeading<More: View>: View {
    let title: String
    @ViewBuilder var more: () -> More
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // As the diary's own headings; a long one ("Recently added · Home Videos") gets a little smaller first.
            Text(title).lineLimit(1).minimumScaleFactor(0.72).shelfHeading().contentTransition(.opacity)
            Spacer(minLength: 8)
            more()
        }
    }
}
extension JellyRowHeading where More == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// A row of posters under its heading, with the app's round › to the whole of it.
struct JellyPosterRow<Route: Hashable>: View {
    let title: String
    let items: [JellyfinClient.Item]
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    var more: Route?
    /// What the arrow is called, when it isn't "View more" of the row.
    var moreLabel: String? = nil
    /// By item id: a badge on the poster ("2 left"), your own rating, or the line under the name.
    var badges: [String: String] = [:]
    var ratings: [String: Double] = [:]
    var lines: [String: String] = [:]
    @PosterSizing private var posterSize
    @AppStorage(JellyPrefs.captionsKey) private var captions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            JellyRowHeading(title: title) {
                if let more { SectionMoreLink(label: moreLabel ?? "View more " + title, value: more, identifier: "jellyspace-more-" + title) }
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: captions ? 12 : 6) {
                    ForEach(items, id: \.Id) { item in
                        JellyTile(item: item, client: client, playing: $playing, home: true, badge: badges[item.Id], ownRating: ratings[item.Id], line: lines[item.Id])
                            .frame(width: posterSize.homeWidth * (captions ? 1 : 1.2))
                    }
                }
            }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
}

/// One of your diary's rows (JellyPicker), its › opening every title in it.
struct JellyPickRowView: View {
    let row: JellyPickRow
    /// Another heading ("Top picks in Films").
    var title: String? = nil
    let client: JellyfinClient
    @Binding var playing: JellyPlayback?
    var lines: [String: String] = [:]
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"

    var body: some View {
        let hidden = JellyHidden.decode(hiddenRaw), edits = JellyServerEdits.shared
        let items = row.items.filter { hidden[$0.Id] == nil && !edits.isDeleted($0) }
        if !items.isEmpty {
            let name = title ?? row.title
            JellyPosterRow(title: name, items: items, client: client, playing: $playing,
                           more: JellyShelfRoute(title: name, ids: items.map(\.Id)), badges: row.badges, ratings: row.ratings, lines: lines)
        }
    }
}

/// "1h 31m" under each film of a row about length.
enum JellyRowLines {
    static func lengths(_ items: [JellyfinClient.Item]) -> [String: String] {
        Dictionary(items.compactMap { item in
            item.RunTimeTicks.map { (item.Id, DiaryDate.duration(Int($0 / 600_000_000))) }
        }, uniquingKeysWith: { first, _ in first })
    }
    /// "S3" under a show you're partway through: the season of its next episode, where Home knows it.
    @MainActor static func seasons(_ items: [JellyfinClient.Item]) -> [String: String] {
        let next = JellyHomeCache.nextUp + JellyHomeCache.resume
        return Dictionary(items.compactMap { item in
            next.first { $0.SeriesId == item.Id }?.ParentIndexNumber.map { (item.Id, "S\($0)") }
        }, uniquingKeysWith: { first, _ in first })
    }
}

/// A few tiles two across, always drawn. (In a lazy grid the first row could stay empty after scrolling
/// down and back up: Library came back without Films and Shows.)
struct JellyTwoColumns: Layout {
    var spacing: CGFloat = 12
    private func rows(_ subviews: Subviews, column: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { start in
            subviews[start..<min(start + 2, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        }
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 0)).width
        guard !subviews.isEmpty, width.isFinite else { return CGSize(width: width.isFinite ? width : 320, height: 0) }
        let heights = rows(subviews, column: max(0, (width - spacing) / 2))
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(heights.count - 1))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = max(0, (bounds.width - spacing) / 2)
        var y = bounds.minY
        for (row, height) in rows(subviews, column: column).enumerated() {
            for place in row * 2..<min(row * 2 + 2, subviews.count) {
                subviews[place].place(at: CGPoint(x: bounds.minX + CGFloat(place % 2) * (column + spacing), y: y), proposal: ProposedViewSize(width: column, height: height))
            }
            y += height + spacing
        }
    }
}

/// The genres as picture tiles, two across.
struct JellyGenreTiles: View {
    let tiles: [JellyGenreTile]
    let client: JellyfinClient
    /// One library's own page keeps to that library.
    var library: String? = nil
    var body: some View {
        JellyTwoColumns {
            ForEach(tiles) { tile in
                NavigationLink(value: JellyListRoute(kind: .genre, name: tile.name, library: library)) {
                    JellyPictureTile(title: tile.name, item: tile.cover, client: client, height: 92)
                }
                .buttonStyle(.springPress).accessibilityIdentifier("jellyspace-genre-tile-" + tile.name)
            }
        }
    }
}

/// A name (and a line) over a title's wide picture; plain, with a symbol, without one.
struct JellyPictureTile: View {
    let title: String
    var detail: String? = nil
    var item: JellyfinClient.Item? = nil
    var symbol: String? = nil
    let client: JellyfinClient
    var height: CGFloat = 104
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Studio.corner(14), style: .continuous)
        let picture = item.flatMap { JellySpace.wideImage($0, base: client.base) }
        VStack(alignment: .leading, spacing: 0) {
            if picture == nil, let symbol {
                Image(systemName: symbol).font(.app(size: 20, weight: .medium)).foregroundStyle(ThemeStore.accent)
            }
            Spacer(minLength: 0)
            Text(title).font(.app(size: 17, weight: .bold)).foregroundStyle(picture == nil ? HomeStyle.primary : .white).lineLimit(1)
            if let detail {
                Text(detail).font(.app(size: 13, weight: .medium)).foregroundStyle(picture == nil ? HomeStyle.secondary : .white.opacity(0.78))
                    .lineLimit(1).contentTransition(.numericText())
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
        .background {
            if let picture {
                ZStack {
                    HomeStyle.card
                    JellyImage(url: picture)
                    // (Dark enough under the name on a white picture too, and with larger text, which reaches higher.)
                    LinearGradient(stops: [.init(color: .black.opacity(0.04), location: 0), .init(color: .black.opacity(0.48), location: 0.5), .init(color: .black.opacity(0.8), location: 1)], startPoint: .top, endPoint: .bottom)
                }
            } else { ThemeStore.current.native ? Color(uiColor: .secondarySystemBackground) : HomeStyle.card }
        }
        .clipShape(shape).contentShape(shape)
        .accessibilityElement(children: .ignore).accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A chip on glass, for a tag. (What a page shows is chosen with `UnderlinedTabs`.)
struct JellyChip: View {
    let text: Text
    var body: some View {
        let ink = HomeStyle.primary
        text.font(.app(size: 14, weight: .semibold)).foregroundStyle(ink).lineLimit(1)
            .padding(.horizontal, 16).frame(height: 36)
            .glassEffect(.regular.interactive(), in: Capsule())
            .overlay { Capsule().strokeBorder(ink.opacity(0.18), lineWidth: 0.5) }
            .contentShape(Capsule())
    }
}

/// A small hop as something's switched on (a heart, a bookmark, a tick); nothing as it goes off, nor with
/// Reduce Motion.
private struct JellySwitchedOn: ViewModifier {
    let on: Bool
    @State private var hops = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content.symbolEffect(.bounce.up, options: .nonRepeating, value: hops)
            .onChange(of: on) { _, now in if now, !reduceMotion { hops += 1 } }
    }
}
extension View {
    func jellyHop(on: Bool) -> some View { modifier(JellySwitchedOn(on: on)) }
}

/// Keeps the rows picked from your diary up to date while a JellySpace page is open: after a change in
/// the diary, in what's hidden or recommended from, and when the library has been read again.
private struct JellyPickRefresh: ViewModifier {
    @Environment(DiaryStore.self) private var store
    @AppStorage(JellyPrefs.hiddenKey) private var hiddenRaw = "{}"
    @AppStorage(JellyRecommendOff.key) private var offRaw = ""
    @AppStorage(JellyLessLike.key) private var lessRaw = "{}"
    func body(content: Content) -> some View {
        content.task(id: [store.homeWorkspaceRevision.uuidString, hiddenRaw, offRaw, lessRaw, String(JellyIndexStore.Signal.shared.count), String(JellyServers.shared.turn)]) {
            guard let client = JellySpace.client else { return }
            let user = await JellyfinUser.id(client)
            await JellyPickStore.shared.restore(client: client, user: user)
            guard !Task.isCancelled else { return }
            await JellyPickStore.shared.refresh(client: client, user: user, store: store)
        }
    }
}
extension View {
    func jellyPicks() -> some View { modifier(JellyPickRefresh()) }

    /// A root page of JellySpace: its large name (or anything else) in the top bar's row on the left.
    func jellyTabTitle<Title: View>(@ViewBuilder _ title: () -> Title) -> some View {
        modifier(JellyTabTitle(title: title()))
    }
    func jellyTabTitle(_ name: String) -> some View {
        jellyTabTitle {
            Text(name).font(.app(size: 28, weight: .bold)).tracking(-0.4)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("jellyspace-tab-title")
        }
    }
}

/// The bar turns what's in it light over a dark poster, though its own haze stays the page's colour: in Light
/// "JellySpace" went white on white as the top poster passed under it. The name keeps the page's own colour.
private struct JellyTabTitle<Title: View>: ViewModifier {
    let title: Title
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let color = UIColor(HomeStyle.primary).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
        content.navigationBarTitleDisplayMode(.inline).toolbar {
            ToolbarItem(placement: .topBarLeading) { title.foregroundStyle(Color(uiColor: color)).fixedSize() }.sharedBackgroundVisibility(.hidden)
        }
    }
}

/// A root page's scroll: its tab tapped again takes it back to the top.
struct JellyTabScroll<Content: View>: View {
    let tab: AppTab
    var artworkUnderBar = false
    @ViewBuilder let content: () -> Content
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ScrollViewReader { proxy in
            EdgeToEdgeScroll(artworkUnderBar: artworkUnderBar) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("top")
                    content()
                }
            }
            .onChange(of: router.spaceTopRevision) { _, _ in
                guard router.selectedTab == tab else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { proxy.scrollTo("top", anchor: .top) }
            }
        }
    }
}
