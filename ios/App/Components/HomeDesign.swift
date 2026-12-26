import SwiftUI
import TwilDiaryCore

/// Home, to the owner's design file ("Home Redesign – 2 · Home with watch data"): exact sizes,
/// colours, radii and spacing at a 390 pt wide phone.
/// The shared colours, from the theme on screen (`ThemePalette`).
enum HomeStyle {
    static var primary: Color { ThemeStore.current.primary }
    static var secondary: Color { ThemeStore.current.secondary }
    static var muted: Color { ThemeStore.current.muted }
    static var soft: Color { ThemeStore.current.soft }
    static var card: Color { ThemeStore.current.card }
    static var cardBorder: Color { ThemeStore.current.cardBorder }
    static var round: Color { ThemeStore.current.round }
    static var chip: Color { ThemeStore.current.chip }
    static var chipText: Color { ThemeStore.current.chipText }
    static var dateChipBorder: Color { ThemeStore.current.dateChipBorder }
    static var dateChipText: Color { ThemeStore.current.dateChipText }
    static var shortcut: Color { ThemeStore.current.shortcut }
    static var shortcutBorder: Color { ThemeStore.current.shortcutBorder }
    /// Strong text that was drawn white on the dark themes: the system label in Native (dark on light).
    /// Text over artwork stays `.white`.
    static var ink: Color { ThemeStore.current.native ? Color(uiColor: .label) : .white }
    /// A faint outline round a card, chip or tile; none in Native, as iOS Settings draws none (owner's request).
    static func outline(_ opacity: Double) -> Color { ThemeStore.current.native ? .clear : Color.primary.opacity(opacity) }
    static let match = Color(webHex: "#7be495")
    static let hairline: CGFloat = 0.67
}

/// 22 pt bold section title with its round 36 pt controls on the right.
struct HomeSectionHeader<Trailing: View>: View {
    let title: String
    var icon: String? = nil
    var subtitle: String? = nil
    @ViewBuilder let trailing: Trailing
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    // "cinemind": CineMind's animated glass orb (Recommended), else an SF Symbol.
                    if icon == "cinemind" { CineMindOrb(size: 24) }
                    else if let icon { Image(systemName: icon).font(.app(size: 18, weight: .semibold)).foregroundStyle(theme.accent).frame(width: 20, height: 20).accessibilityHidden(true) }
                    Text(title).shelfHeading()
                }
                if let subtitle { Text(subtitle).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) { trailing }
        }.frame(minHeight: Gap.headingRow).accessibilityElement(children: .contain)
    }
}

/// The 36 pt round control: a chevron (see all) or a layout icon.
struct HomeRoundIcon: View {
    var system: String = "chevron.right"
    var selected = false
    var body: some View {
        // See all is the one round button every section uses.
        if system == "chevron.right" {
            RoundChevron()
        } else if ThemeStore.current.native {
            NativeRoundGlass(system: system, selected: selected)
        } else { classic }
    }
    private var classic: some View {
        // Layout switches stay grey whichever layout is on (never the accent tint).
        Image(systemName: system).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.dateChipText)
            .frame(width: 36, height: 36).background(HomeStyle.round, in: Circle())
            .frame(width: 44, height: 44).contentShape(Circle())
    }
}

/// Explore, Canvas and Cines: a picture with the name on it (owner, 25 Dec 2026: the coloured tiles looked
/// strange in the app). Its icon on a plain card while the diary has no pictures yet.
struct HomeShortcut: View {
    let name: String
    let icon: String
    var pictures: [String] = []
    /// Cines plays: a small ▶ in the corner.
    var plays = false
    @MainActor private static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Studio.corner(18), style: .continuous) }
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if pictures.isEmpty {
                HomeStyle.shortcut
                DiaryIcon(name: icon, size: 22).foregroundStyle(HomeStyle.secondary).padding(11)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 1.5) {
                    ForEach(Array(pictures.enumerated()), id: \.offset) { _, picture in
                        Artwork(path: picture, initialsOnly: false, plainPlaceholder: true).frame(maxWidth: .infinity)
                    }
                }.background(.black)
                LinearGradient(stops: [.init(color: .black.opacity(0.06), location: 0.2), .init(color: .black.opacity(0.78), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            HStack(spacing: 4) {
                Text(name).font(.app(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if plays, !pictures.isEmpty { Image(systemName: "play.fill").font(.app(size: 11)) }
            }.foregroundStyle(pictures.isEmpty ? HomeStyle.primary : .white).padding(.horizontal, 11).padding(.bottom, 9)
        }.frame(maxWidth: .infinity).frame(height: 80)
            .clipShape(Self.shape)
            .overlay(Self.shape.strokeBorder(pictures.isEmpty ? HomeStyle.shortcutBorder : .white.opacity(0.16), lineWidth: 0.7))
            .contentShape(Self.shape)
            .accessibilityElement(children: .ignore).accessibilityLabel(name)
    }
}

/// An order that is another one each day, and the same all day.
enum DailyOrder {
    /// Where `text` comes on `day`. (The day was mixed in last and hardly counted: the same few came first
    /// day after day.)
    static func rank(_ text: String, day: String) -> UInt64 {
        var value = (day + "|" + text).utf8.reduce(14_695_981_039_346_656_037 as UInt64) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }
}

/// What Home's three buttons show: Explore today's pick from your Planned (the one at the top of Explore),
/// Canvas three of your posters, Cines one of the trailers it showed last. Others each day.
struct ShortcutPictures: Equatable {
    var explore: [String] = []
    var canvas: [String] = []
    var cines: [String] = []

    @MainActor private static var kept: (key: String, pictures: ShortcutPictures)?
    /// Worked out once per day and change to the diary, not on every redraw.
    @MainActor static func today(_ store: DiaryStore, now: Date) -> ShortcutPictures {
        let day = DiaryDate.day(now), key = day + "|" + store.homeWorkspaceRevision.uuidString
        if let kept, kept.key == key { return kept.pictures }
        let pictures = make(store.workspace.activeTitles, planned: ExploreContent.heroPicks(store, day: day), trailers: CinesMemory.stills, day: day)
        kept = (key, pictures)
        return pictures
    }
    static func make(_ titles: [MediaTitle], planned: [MediaTitle], trailers: [String], day: String) -> ShortcutPictures {
        func shuffled(_ pictures: [String]) -> [String] {
            var seen = Set<String>()
            return pictures.filter { !$0.isEmpty && seen.insert($0).inserted }.map { ($0, DailyOrder.rank($0, day: day)) }.sorted { $0.1 < $1.1 }.map { $0.0 }
        }
        let wide = shuffled(titles.compactMap(\.backdrop))
        var pictures = ShortcutPictures()
        // The first of today's picks that has a wide picture: the very first is Explore's cover.
        let pick = planned.lazy.compactMap(\.backdrop).first { !$0.isEmpty } ?? wide.first ?? planned.lazy.compactMap(\.poster).first
        pictures.explore = pick.map { [$0] } ?? []
        pictures.canvas = Array(shuffled(titles.compactMap(\.poster)).prefix(3))
        // Before Cines has been opened: a title of yours.
        pictures.cines = (shuffled(trailers).first ?? wide.first { $0 != pick }).map { [$0] } ?? []
        return pictures
    }
}

/// This week: watch time, watches and streak, then the seven days with their bars.
struct HomeWeekCard: View {
    let overview: HomeOverview
    let now: Date
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Watch time large, Watches and Streak small on the right, one bar for this week with a mark at
    /// last week's total, the days, and the empty-week line under a hairline (no box in the card).
    var body: some View {
        let maximum = max(1, overview.days.map(\.minutes).max() ?? 0)
        let lastWeek = overview.lastWeekMinutes
        let scale = Double(max(overview.minutes, lastWeek, 1)) * 1.15
        let fill = Double(overview.minutes) / scale, tick = Double(lastWeek) / scale
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(DiaryDate.duration(overview.minutes)).font(.app(size: 36, weight: .bold)).tracking(-0.8).foregroundStyle(theme.accent)
                        .lineLimit(1).minimumScaleFactor(0.6).contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth, value: overview.minutes)
                    Text("Watch time").font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                }.accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                HStack(spacing: 18) {
                    smallMetric(String(overview.watches), "Watches")
                    smallMetric("\(overview.streak) \(overview.streak == 1 ? "day" : "days")", "Streak")
                }.fixedSize() // whole at large text (they broke as "Watche s" and "20 d…"); the watch time gives way
            }
            if lastWeek > 0 || overview.minutes > 0 {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .topLeading) {
                        Capsule().fill(HomeStyle.round).frame(height: 6)
                        Capsule().fill(theme.accent).frame(width: max(overview.minutes > 0 ? 6 : 0, width * fill), height: 6)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.5), value: overview.minutes)
                        if lastWeek > 0 {
                            Capsule().fill(HomeStyle.secondary).frame(width: 2, height: 14).offset(x: width * tick - 1, y: -4)
                            Text("Last week " + DiaryDate.duration(lastWeek)).font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.soft).lineLimit(1).fixedSize()
                                .frame(width: tick >= 0.5 ? width * tick : width, alignment: tick >= 0.5 ? .trailing : .leading)
                                .offset(x: tick >= 0.5 ? 0 : width * tick, y: 16)
                        }
                    }
                }.frame(height: 34).padding(.top, 16)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(lastWeek > 0 ? "\(DiaryDate.duration(overview.minutes)) this week, \(DiaryDate.duration(lastWeek)) last week" : "\(DiaryDate.duration(overview.minutes)) this week")
            }
            dayStrip(maximum: maximum).padding(.top, 12)
            if overview.watches == 0 {
                Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.top, 13)
                Text("Nothing logged yet. Mark an episode to start a streak.").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
                    .lineLimit(2).padding(.top, 12)
            }
        }.padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(24)
    }
    private func smallMetric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value).font(.app(size: 18, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                .contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth, value: value)
            Text(label).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary)
        }.accessibilityElement(children: .combine)
    }
    /// The seven days: letter, date (today circled) and a small bar of that day's watching.
    private func dayStrip(maximum: Int) -> some View {
        HStack(spacing: 0) {
            ForEach(overview.days) { day in
                let today = DiaryDate.calendar().isDate(day.date, inSameDayAs: now)
                NavigationLink(value: HistoryRoute(day: day.date)) {
                    VStack(spacing: 0) {
                        Text(day.date, format: .dateTime.weekday(.narrow)).font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                        Text(day.date, format: .dateTime.day()).font(.app(size: 14, weight: .semibold))
                            .foregroundStyle(today ? HomeStyle.chipText : day.future ? HomeStyle.secondary : HomeStyle.soft)
                            .frame(width: 32, height: 32).background(today ? HomeStyle.chip : .clear, in: Circle())
                            .padding(.top, 7).padding(.bottom, 6)
                        // A day's bar rises when you log something that day, without a bounce; it no
                        // longer grows in every time Home opens (seen many times a day, that read as slow).
                        RoundedRectangle(cornerRadius: 5).fill(HomeStyle.round).frame(width: 14, height: 22)
                            .overlay(alignment: .bottom) {
                                Rectangle().fill(theme.accent).frame(height: day.minutes > 0 ? max(4, 22 * CGFloat(day.minutes) / CGFloat(maximum)) : 0)
                                    .animation(reduceMotion ? nil : .smooth(duration: 0.45), value: day.minutes)
                            }.clipShape(RoundedRectangle(cornerRadius: 5))
                    }.frame(maxWidth: .infinity)
                }.buttonStyle(.plain).disabled(day.future)
                    .accessibilityLabel("\(day.date.formatted(date: .abbreviated, time: .omitted)), " + day.count.counted("watch", "watches"))
            }
        }
    }
}

// Reserve the name itself, not the whole caption. Every date, role and match
// percentage then starts on the same baseline, even when one name wraps.
struct PosterYearAndKind: View {
    let year: Int?
    let kind: String
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let full = [year.map(String.init), kind].compactMap { $0 }.joined(separator: " · ")
        Group {
            if size.isAccessibilitySize {
                Text(full)
            } else {
                ViewThatFits(in: .horizontal) {
                    Text(full).fixedSize()
                    Text(full).lineLimit(1).minimumScaleFactor(0.85)
                    Text(kind)
                }.accessibilityElement(children: .ignore).accessibilityLabel(full)
            }
        }.posterMetadata()
    }
}

private struct PosterMetadata: ViewModifier {
    let tint: Color
    @Environment(\.dynamicTypeSize) private var size
    func body(content: Content) -> some View {
        content.font(.app(size: 13)).foregroundStyle(tint)
            .lineLimit(size.isAccessibilitySize ? nil : 1)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 3)
    }
}

// Keep the leading words of every shelf title and expose the full name to VoiceOver.
extension Text {
    static func shelfTitle(_ name: String) -> some View {
        Text(name).lineLimit(1).allowsTightening(true).truncationMode(.tail)
            .accessibilityLabel(name)
    }
}

private struct ShelfNameLines: ViewModifier {
    func body(content: Content) -> some View {
        content
            .lineLimit(1).truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}
/// A poster's name and the line under it, alike on every shelf and grid; nothing when Posters → Name under posters is off.
struct PosterCaption: View {
    let name: String
    var detail: String? = nil
    var body: some View {
        if TilePrefs.shared.posterCaptions {
            VStack(alignment: .leading, spacing: 0) {
                Text.shelfTitle(name).posterTitle()
                if let detail { Text(detail).posterMetadata() }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
extension View {
    func posterTitle() -> some View {
        font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            .shelfNameLines().padding(.top, Gap.heading)
    }
    func posterMetadata(tint: Color = HomeStyle.secondary) -> some View {
        modifier(PosterMetadata(tint: tint))
    }
    func shelfNameLines() -> some View { modifier(ShelfNameLines()) }
}

/// Use a row for a single planned title so a lone poster does not suggest a scrollable shelf.
struct PlannedTitleRow: View {
    let title: MediaTitle
    let subtitle: String
    var body: some View {
        HStack(spacing: 16) {
            Artwork(path: title.poster, title: title.name, initialsOnly: false, posterScore: title.communityScore)
                .frame(width: 88, height: 132).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
            VStack(alignment: .leading, spacing: 6) {
                Text(title.name).font(.headline).foregroundStyle(HomeStyle.primary)
                Text(subtitle).font(.subheadline).foregroundStyle(HomeStyle.secondary)
                Label("View details", systemImage: "chevron.right").labelStyle(.titleAndIcon)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.tint).padding(.top, 6)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct HomePoster<Badge: View>: View {
    let artwork: String?
    let name: String
    let subtitle: String
    var initialsOnly = false
    /// The title's score, on the top corner (the bottom one is the row's own badge).
    var score: Double? = nil
    /// Studio: Recommended's match, in green at the start of the caption (in place of the pill).
    var match: Int? = nil
    @ViewBuilder var badge: Badge
    @PosterSizing private var posterSize
    private var showsCaption: Bool { TilePrefs.shared.posterCaptions }
    var body: some View {
        let width = posterSize.homeWidth
        VStack(alignment: .leading, spacing: 0) {
            let radius = Studio.corner(Gap.posterCorner)
            Artwork(path: artwork, title: name, initialsOnly: initialsOnly, personPlaceholder: initialsOnly, posterScore: score, scoreCorner: .topLeading).frame(width: width, height: width * 1.5)
                .clipShape(RoundedRectangle(cornerRadius: radius))
                .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(HomeStyle.outline(0.08), lineWidth: HomeStyle.hairline))
                .overlay(alignment: Studio.badgeCorner(.topLeading) == .bottomLeading ? .topLeading : .bottomLeading) { badge }
            if showsCaption {
                Text.shelfTitle(name).posterTitle()
                subtitleText.posterMetadata()
            }
        }.frame(width: width, alignment: .leading).accessibilityElement(children: .combine)
    }
    @Environment(\.dynamicTypeSize) private var captionSize
    @ViewBuilder private var subtitleText: some View {
        let compact = subtitle.replacingOccurrences(of: "Anime movie · ", with: "Anime · ")
        let first = subtitle.components(separatedBy: " · ").first ?? subtitle
        if let match {
            let percent = Text("\(match)% match").foregroundStyle(Color(uiColor: .systemGreen))
            let full = subtitle.isEmpty ? percent : Text("\(percent) · \(subtitle)")
            if captionSize.isAccessibilitySize { full }
            else {
                ViewThatFits(in: .horizontal) {
                    full.fixedSize()
                    Text("\(percent) · \(first)").fixedSize()
                    percent
                }.accessibilityElement(children: .ignore).accessibilityLabel(full)
            }
        } else if captionSize.isAccessibilitySize {
            Text(subtitle)
        } else {
            ViewThatFits(in: .horizontal) {
                Text(subtitle).fixedSize()
                Text(compact).fixedSize()
                Text(subtitle.components(separatedBy: " · ").last ?? subtitle)
            }.accessibilityElement(children: .ignore).accessibilityLabel(subtitle)
        }
    }
}
extension HomePoster where Badge == EmptyView {
    init(artwork: String?, name: String, subtitle: String, initialsOnly: Bool = false, score: Double? = nil) {
        self.artwork = artwork; self.name = name; self.subtitle = subtitle; self.initialsOnly = initialsOnly; self.score = score; self.match = nil; self.badge = EmptyView()
    }
}

/// "94% match" on a dark frosted pill.
struct HomeMatchBadge: View {
    let percent: Int
    var body: some View {
        HStack(spacing: 3) { Text("\(percent)%"); Text("match") }
            .font(.app(size: 12, weight: .bold)).foregroundStyle(HomeStyle.match)
            .padding(.horizontal, 9).frame(height: 24)
            .background(.ultraThinMaterial, in: Capsule()).background(HomeStyle.card.opacity(0.72), in: Capsule())
            .environment(\.colorScheme, .dark) // in Light too: green on a white pill couldn't be read
            .padding(9).accessibilityLabel("\(percent) percent match")
    }
}

/// New episodes: a wide picture with the day on it, once, and the name and episode over its foot (owner's choice,
/// 25 Dec 2026; the day was there as "Today" and as "Fri, 25 Dec").
struct HomeNewEpisodeCard: View {
    let item: HomeOverview.Upcoming
    static let size = CGSize(width: 284, height: 172)
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Studio.corner(20), style: .continuous), today = item.daysAway == 0
        Artwork(path: item.title.backdrop ?? item.title.poster, title: item.title.name, initialsOnly: false)
            .frame(width: Self.size.width, height: Self.size.height)
            .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.25), location: 0), .init(color: .clear, location: 0.35), .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom) }
            .overlay(alignment: .topLeading) {
                Text(Self.day(item)).font(.app(size: 13, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minHeight: 28)
                    .background { if today { Capsule().fill(Color(themed: "#e5334a")) } else { Capsule().fill(.black.opacity(0.55)) } }.padding(12)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title.name).font(.app(size: 18, weight: .bold)).tracking(-0.2).foregroundStyle(.white).lineLimit(1)
                    Text("S\(item.episode.season) E\(item.episode.number)").font(.app(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.82)).monospacedDigit()
                }.shadow(color: .black.opacity(0.5), radius: 5).padding(.horizontal, 15).padding(.bottom, 13)
            }
            .clipShape(shape).overlay(shape.strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline)).contentShape(shape)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.title.name), S\(item.episode.season) E\(item.episode.number), \(Self.day(item))")
    }
    /// "Today", "Tomorrow", the day's name for a week, then "27 Oct".
    static func day(_ item: HomeOverview.Upcoming) -> String {
        switch item.daysAway {
        case 0: "Today"
        case 1: "Tomorrow"
        case 2...6: item.date.formatted(.dateTime.weekday(.wide))
        default: item.date.formatted(.dateTime.day().month(.abbreviated))
        }
    }
}

/// New episodes as a list: the same facts in an 82 pt row.
struct HomeNewEpisodeRow: View {
    let item: HomeOverview.Upcoming
    var body: some View {
        HomeRow(artwork: item.title.backdrop ?? item.title.poster, name: item.title.name,
                chip: "S\(item.episode.season) · E\(item.episode.number)",
                detail: nil, date: HomeNewEpisodeCard.day(item))
    }
}

/// Recently watched: thumbnail, name, "S1 · E2–E5" chip and the day.
struct HomeRow: View {
    let artwork: String?
    let name: String
    let chip: String
    let detail: String?
    let date: String?
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Artwork(path: artwork, title: name, initialsOnly: false).frame(width: 96, height: 64).clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1).multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    Text(chip).font(.app(size: 13, weight: .bold)).foregroundStyle(HomeStyle.chipText).lineLimit(1)
                        .padding(.horizontal, 8).frame(height: 22).background(HomeStyle.chip, in: RoundedRectangle(cornerRadius: 8))
                    if let detail { Text(detail).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary).lineLimit(1) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let date { Text(date).font(.app(size: 13)).foregroundStyle(HomeStyle.soft).lineLimit(1).padding(.top, 4) }
        }.padding(9).frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .cardSurface(20)
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
            .contentShape(RoundedRectangle(cornerRadius: 20))
            .accessibilityElement(children: .combine)
    }
}

/// Studio's Recently watched row (inside one shared card): a small still, the name, what was
/// watched in grey ("Movie", "S1 · E1–E12") and the day ("Today", "Wednesday", "18 Dec").
struct StudioRecentRow: View {
    let group: RecentWatchGroup
    let now: Date
    var body: some View {
        HStack(spacing: 12) {
            Artwork(path: group.title.backdrop ?? group.title.poster, title: group.title.name, initialsOnly: false)
                .frame(width: 68, height: 42).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title.name).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(1)
                Text(group.episodeText)
                    .font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let day = group.day(now: now) {
                Text(day).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1).layoutPriority(1)
            }
        }.padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

/// Recently watched as cards: a 236 pt card like New episodes.
struct HomeRecentCard: View {
    let group: RecentWatchGroup
    let now: Date
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(path: group.title.backdrop ?? group.title.poster, title: group.title.name, initialsOnly: false)
                .frame(width: 236, height: 133).clipped()
            VStack(alignment: .leading, spacing: 9) {
                Text(group.title.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.primary).shelfNameLines()
                HStack(spacing: 6) {
                    Text(group.episodeText).font(.app(size: 13, weight: .bold)).foregroundStyle(HomeStyle.chipText)
                        .padding(.horizontal, 9).frame(height: 24).background(HomeStyle.chip, in: RoundedRectangle(cornerRadius: 8))
                    // The date on the episode line, as on New episodes.
                    if let day = group.day(now: now) {
                        Text("· " + day).font(.app(size: 13, weight: .medium)).foregroundStyle(HomeStyle.soft).lineLimit(1).minimumScaleFactor(0.9)
                    }
                    Spacer(minLength: 0)
                }
            }.padding(.horizontal, 15).padding(.top, 13).padding(.bottom, 14)
        }.frame(width: 236, alignment: .top)
            .background(HomeStyle.card).clipShape(RoundedRectangle(cornerRadius: 22))
            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
            .accessibilityElement(children: .combine)
    }
}
