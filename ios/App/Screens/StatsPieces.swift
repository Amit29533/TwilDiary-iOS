import SwiftUI
import TwilDiaryCore

// The parts every Statistics card is made of (owner's design, 24 December 2026): one layer of cards, one kind
// of chart, plain rows with a thin line between them.

enum StatsLook {
    /// The bars that aren't the one that matters.
    static var rest: Color { ThemeStore.current.native ? Color(uiColor: .systemGray3) : ThemeStore.accent.opacity(0.35) }
    /// Movies, and nothing else.
    static var movie: Color { ThemeStore.current.native ? Color(uiColor: .systemOrange) : Color(themed: "#f2b45a") }
}

/// Grey bars, the one that matters in the accent, with what they count above them and their names below.
struct StatsBars: View {
    let values: [Int]
    var best: Int? = nil
    /// Above each bar ("" for none).
    var counts: [String] = []
    /// Below each bar; empty for none (the hours have their own few).
    var labels: [String] = []
    var height: CGFloat = 90
    var spacing: CGFloat = 8
    /// A tap on a bar.
    var tap: ((Int) -> Void)? = nil
    var spoken: (Int) -> String = { _ in "" }
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let most = max(1, values.max() ?? 1)
        HStack(alignment: .bottom, spacing: spacing) {
            ForEach(values.indices, id: \.self) { index in
                let column = VStack(spacing: 4) {
                    if counts.indices.contains(index), !counts[index].isEmpty {
                        Text(counts[index]).font(.app(size: 11, weight: .semibold)).foregroundStyle(index == best ? HomeStyle.ink : .secondary).lineLimit(1).fixedSize()
                    }
                    RoundedRectangle(cornerRadius: spacing < 5 ? 3 : 5, style: .continuous).fill(index == best ? theme.accent : StatsLook.rest)
                        .frame(height: max(4, height * CGFloat(values[index]) / CGFloat(most)))
                    if labels.indices.contains(index) {
                        Text(labels[index]).font(.app(size: 12, weight: index == best ? .semibold : .regular)).foregroundStyle(index == best ? HomeStyle.ink : .secondary).lineLimit(1).fixedSize().padding(.top, 2)
                    }
                }.frame(maxWidth: .infinity)
                if let tap {
                    Button { tap(index) } label: { column.frame(maxHeight: .infinity, alignment: .bottom).contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityElement(children: .ignore).accessibilityLabel(spoken(index)).accessibilityAddTraits(.isButton)
                } else { column }
            }
        }
        .frame(height: height + (counts.isEmpty ? 0 : 18) + (labels.isEmpty ? 0 : 22), alignment: .bottom)
    }
}

/// "Drama ▬▬▬▬ 58% · 348" on one line (stacked at the largest text sizes).
struct StatsShareRow: View {
    let name: String
    /// 0 to 1.
    let share: Double
    let detail: String
    @Environment(\.dynamicTypeSize) private var size
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        Group {
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) { title; Spacer(); value }
                    bar
                }.padding(.vertical, 6)
            } else {
                HStack(spacing: 10) {
                    title.frame(width: 104, alignment: .leading)
                    bar
                    value.frame(width: 76, alignment: .trailing)
                }.frame(minHeight: 36)
            }
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private var title: some View { Text(name).font(.app(size: 14, weight: .medium)).foregroundStyle(HomeStyle.ink).lineLimit(1).minimumScaleFactor(0.8) }
    private var value: some View { Text(detail).font(.app(size: 13)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
    private var bar: some View {
        Capsule().fill(Color.primary.opacity(0.08)).frame(height: 8)
            .overlay(alignment: .leading) { GeometryReader { proxy in Capsule().fill(theme.accent).frame(width: max(share > 0 ? 8 : 0, proxy.size.width * min(1, share))) } }
    }
}

/// A line at a card's foot that opens something: "Busiest · Sat 19 Dec, 3h 20m ›".
struct StatsFootRow: View {
    let text: String
    var detail: String? = nil
    var ink: Color = HomeStyle.ink
    /// Without the thin line over it (a card of its own).
    var plain = false
    var subtitle: String? = nil
    var arrow = true
    var body: some View {
        VStack(spacing: 0) {
            if !plain { StatsLine(ink: ink) }
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).font(.app(size: 15, weight: plain ? .semibold : .medium)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.8)
                    if let subtitle { Text(subtitle).font(.app(size: 13)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 6)
                if let detail { Text(detail).font(.app(size: 14)).foregroundStyle(ink.opacity(0.65)).lineLimit(1) }
                if arrow { Image(systemName: "chevron.right").font(.app(size: 12, weight: .semibold)).foregroundStyle(ink.opacity(0.5)) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
    }
}
struct StatsLine: View {
    var ink: Color = .primary
    var body: some View { Rectangle().fill(ink.opacity(0.1)).frame(height: 0.7) }
}

/// Two or three figures side by side with thin lines between them, no boxes.
struct StatsFigures: View {
    let items: [(value: String, label: String)]
    var ink: Color = HomeStyle.ink
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2) {
                    Text(items[index].value).font(.app(size: 20, weight: .bold)).foregroundStyle(ink).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                    Text(items[index].label).font(.app(size: 13)).foregroundStyle(ink.opacity(0.65)).lineLimit(1).minimumScaleFactor(0.6)
                }
                .padding(.leading, index == 0 ? 0 : 14).padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) { if index > 0 { Rectangle().fill(ink.opacity(0.16)).frame(width: 0.7) } }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Shows and movies as one slim bar, with their shares under it.
struct StatsSplitBar: View {
    let shows: Int
    let movies: Int
    var ink: Color = HomeStyle.ink
    /// With their shares under it (not where both times are written below anyway).
    var named = true
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let total = shows + movies
        if total > 0 {
            let share = Double(shows) / Double(total), percent = Int((share * 100).rounded())
            VStack(spacing: 9) {
                GeometryReader { proxy in
                    let both = shows > 0 && movies > 0, room = proxy.size.width - (both ? 3 : 0)
                    HStack(spacing: both ? 3 : 0) {
                        if shows > 0 { Capsule().fill(theme.accent).frame(width: both ? max(8, min(room - 8, room * share)) : room) }
                        if movies > 0 { Capsule().fill(StatsLook.movie) }
                    }
                }.frame(height: 8)
                if named {
                    HStack(spacing: 8) {
                        key(theme.accent, "Shows \(percent)% · " + longDuration(shows))
                        Spacer(minLength: 0)
                        key(StatsLook.movie, "Movies \(100 - percent)% · " + longDuration(movies))
                    }
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel("Shows \(percent) percent, movies \(100 - percent) percent").accessibilityIdentifier("stats-split")
        }
    }
    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.app(size: 13)).foregroundStyle(ink.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.75)
        }
    }
}

/// A title in a list of them: its poster, name and a line, and a figure at the right.
struct StatsTitleRow<Trailing: View>: View {
    let poster: String?
    let name: String
    let heading: String
    let line: String
    /// The line over the heading ("Binge day" over its date), or under it.
    var lineFirst = false
    @ViewBuilder let trailing: Trailing
    @PosterSizing private var posterSize
    var body: some View {
        HStack(spacing: 13) {
            Artwork(path: poster, title: name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(8), style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if lineFirst { small }
                Text(heading).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink).lineLimit(1).minimumScaleFactor(lineFirst ? 0.7 : 1)
                if !lineFirst { small }
            }
            Spacer(minLength: 8)
            trailing
        }.padding(.vertical, 9).contentShape(Rectangle())
    }
    private var small: some View { Text(line).font(.app(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
}
/// The figure at such a row's right.
struct StatsFigure: View {
    let text: String
    var body: some View { Text(text).font(.app(size: 17, weight: .bold)).monospacedDigit().foregroundStyle(HomeStyle.ink).lineLimit(1) }
}

/// Your first and latest watch with the time between them, along a line.
struct StatsJourneyLine: View {
    let first: MediaTitle, firstDate: Date
    let latest: MediaTitle, latestDate: Date
    var years = true
    @PosterSizing private var posterSize
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        HStack(spacing: 12) {
            moment(first, firstDate)
            VStack(spacing: 7) {
                Text(StatsHallOfFameCard.span(firstDate, latestDate)).font(.app(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                Capsule().fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.35), theme.accent], startPoint: .leading, endPoint: .trailing)).frame(height: 2)
            }.frame(maxWidth: .infinity)
            moment(latest, latestDate)
        }.padding(.top, 12).accessibilityElement(children: .combine)
    }
    private func moment(_ title: MediaTitle, _ date: Date) -> some View {
        CardLink(value: title.id) {
            VStack(spacing: 6) {
                Artwork(path: title.poster, title: title.name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(8), style: .continuous))
                Text(date.formatted(years ? .dateTime.day().month(.abbreviated).year() : .dateTime.day().month(.abbreviated))).font(.app(size: 13)).foregroundStyle(.secondary).fixedSize()
            }
        }.buttonStyle(.plain)
    }
}

enum StatsPace {
    /// "about 6 months": how long planned watching takes at the pace of the last 90 days. Nil without one.
    static func wait(planned: Int, recent: Int, days: Int = 90) -> String? {
        guard planned > 0, recent > 0 else { return nil }
        let left = Double(planned) / (Double(recent) / Double(days))
        switch left {
        case ..<14: return "about " + max(1, Int(left.rounded())).counted("day", "days")
        case ..<60: return "about " + Int((left / 7).rounded()).counted("week", "weeks")
        case ..<700: return "about " + Int((left / 30.4).rounded()).counted("month", "months")
        default: return "about " + Int((left / 365).rounded()).counted("year", "years")
        }
    }
}
