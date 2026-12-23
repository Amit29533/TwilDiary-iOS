import SwiftUI
import Charts
import TwilDiaryCore

/// "54d 5h", "6h 20m", "45m": long totals in days and hours.
func longDuration(_ minutes: Int) -> String {
    guard minutes >= 1440 else { return DiaryDate.duration(minutes) }
    let days = minutes / 1440, hours = (minutes % 1440) / 60
    return hours == 0 ? "\(days)d" : "\(days)d \(hours)h"
}

/// The panel every Statistics section sits on.
struct StatsCard<Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if title != nil || subtitle != nil {
                VStack(alignment: .leading, spacing: 3) {
                    if let title { Text(title).font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink) }
                    if let subtitle { Text(subtitle).font(.app(size: 14)).foregroundStyle(.secondary) }
                }
            }
            content
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).diaryPanel(padding: 0, radius: 24)
    }
}

/// Movies | Shows, as the Most played and Highest rated cards switch them: a small segmented
/// control, as Genre mix uses (blue and grey words didn't look tappable).
struct KindSwitch: View {
    @Binding var shows: Bool
    var body: some View {
        StatsSmallSwitch(selection: $shows, first: "Movies", second: "Shows", label: "Kind")
    }
}

/// Two choices in a small segmented control, for a card's header.
struct StatsSmallSwitch: View {
    /// `false` is the first choice, `true` the second.
    @Binding var selection: Bool
    let first: String
    let second: String
    let label: String
    var body: some View {
        Picker(label, selection: $selection) { Text(first).tag(false); Text(second).tag(true) }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
    }
}

/// Rows sharing one card, divided by `StatsGroupDivider`s.
struct StatsGroupedCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A thin line between rows of a `StatsGroupedCard`, inset to line up with the rows' text.
struct StatsGroupDivider: View {
    var inset: CGFloat = 14
    var body: some View {
        Rectangle().fill(Color(uiColor: .separator)).frame(height: 1 / 3).padding(.leading, inset)
    }
}

// MARK: Overview

/// Text on the Statistics summary cards: white on their coloured card, the label colour on Native's plain one.
enum StatsHero {
    static var ink: Color { ThemeStore.current.native ? Color(uiColor: .label) : .white }
}

struct StatsJourneyCard: View {
    let insights: StatsInsights
    let coverage: StatsOverview.Coverage
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(DiaryStore.self) private var store
    /// The picture behind the card: the backdrop of what you watched last, else of what you've
    /// watched most.
    private var backdrop: String? { store.memoized("stats.backdrop") { findBackdrop() } }
    private func findBackdrop() -> String? {
        let events = store.activeEvents
        func art(_ id: String?) -> String? { id.flatMap { store.title($0) }.flatMap { $0.backdrop ?? $0.poster } }
        let last = events.max { ($0.watchedAt ?? $0.recordedAt) < ($1.watchedAt ?? $1.recordedAt) }
        if let picture = art(last?.titleId) { return picture }
        let most = Dictionary(grouping: events, by: \.titleId).max { $0.value.count < $1.value.count }?.key
        return art(most)
    }
    /// White over the picture (on Native too), else the card's own text colour.
    private var ink: Color { backdrop != nil ? .white : StatsHero.ink }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) { DiaryIcon(name: "sparkles", size: 14); Text("YOUR JOURNEY").font(.app(size: 13, weight: .semibold)).tracking(2) }.foregroundStyle(ThemeStore.current.native ? ink.opacity(0.85) : theme.accent.opacity(0.9))
            VStack(alignment: .leading, spacing: 2) {
                Text(longDuration(insights.totalMinutes)).font(.app(size: 52, weight: .heavy)).tracking(-1.5).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.6)
                Text("total watch time · all time").font(.app(size: 16)).foregroundStyle(ink.opacity(0.75))
            }
            HStack(spacing: 10) {
                tile(insights.episodes, "episodes"); tile(insights.shows, "shows"); tile(insights.movies, "movies")
            }
            // A small data line once there are watches (a full bar under it told you nothing).
            if coverage.total > 0 {
                HStack {
                    Text("\(coverage.dated.formatted()) watches dated")
                    Spacer(minLength: 6)
                    if coverage.missingRuntime > 0 { Text("\(coverage.missingRuntime.formatted()) no runtime") }
                }.font(.app(size: 13)).foregroundStyle(ink.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.8)
            }
            if coverage.total == 0 {
                Text("Log a movie or episode to start your stats.").font(.app(size: 14)).foregroundStyle(ink.opacity(0.85))
            } else if coverage.unknown > 0 {
                // Undated watches stay out of the charts; this opens them in History to give them dates.
                NavigationLink(value: HistoryRoute(unknown: true)) {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar.badge.exclamationmark").font(.app(size: 14, weight: .semibold))
                        Text("Review dates").font(.app(size: 14, weight: .semibold))
                        Spacer(minLength: 0)
                        Text(coverage.unknown.counted("undated watch", "undated watches")).font(.app(size: 13)).foregroundStyle(ink.opacity(0.7))
                        Image(systemName: "chevron.right").font(.app(size: 12, weight: .semibold)).foregroundStyle(ink.opacity(0.6))
                    }.foregroundStyle(ink).padding(.horizontal, 14).frame(height: 44)
                        .background(ink.opacity(0.14), in: Capsule()).overlay(Capsule().strokeBorder(ink.opacity(0.14))).contentShape(Capsule())
                }.buttonStyle(.springPress).accessibilityLabel("Review dates").accessibilityIdentifier("stats-review-dates")
            }
            if coverage.future > 0 {
                Text(coverage.future.counted("future-dated watch waits for its", "future-dated watches wait for their") + " watch day")
                    .font(.app(size: 12)).foregroundStyle(ink.opacity(0.6))
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    // Native: a plain card, as the Battery page's (owner's reference for Statistics).
                    if ThemeStore.current.native, backdrop == nil { Color(uiColor: .secondarySystemBackground) } else {
                        Color(themed: "#2a1f45")
                        if let backdrop {
                            // Your last show's picture, dimmed so the numbers stay readable.
                            Artwork(path: backdrop, title: "", initialsOnly: false).accessibilityHidden(true)
                            LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0.76), .black.opacity(0.95)], startPoint: .top, endPoint: .bottom)
                            RadialGradient(colors: [theme.accent.opacity(0.28), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
                        } else {
                            RadialGradient(colors: [theme.accent.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
                            LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                        }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 26)).overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(HomeStyle.outline(0.14)))
            .accessibilityElement(children: .contain).accessibilityIdentifier("stats-journey")
    }
    private func tile(_ value: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted()).font(.app(size: 19, weight: .bold)).foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(label).font(.app(size: 13)).foregroundStyle(ink.opacity(0.7))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(ink.opacity(0.14)))
            .accessibilityElement(children: .combine)
    }
}

struct StatsPeriodTiles: View {
    let insights: StatsInsights
    /// This month opens the Monthly view; this year sets Watch time to the year.
    var onMonth: () -> Void = {}
    var onYear: () -> Void = {}
    var body: some View {
        HStack(spacing: 12) {
            Button(action: onMonth) { tile("This month", insights.monthMinutes, insights.monthPlays) }.buttonStyle(.springPress).accessibilityIdentifier("stats-this-month")
            Button(action: onYear) { tile("This year", insights.yearMinutes, insights.yearPlays) }.buttonStyle(.springPress).accessibilityIdentifier("stats-this-year")
        }
    }
    private func tile(_ label: String, _ minutes: Int, _ plays: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.app(size: 14)).foregroundStyle(.secondary)
            Text(longDuration(minutes)).font(.app(size: 24, weight: .bold)).foregroundStyle(HomeStyle.ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(plays.counted("play", "plays")).font(.app(size: 13)).foregroundStyle(.secondary)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).diaryPanel(padding: 0, radius: 20).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

struct StatsOverTimeCard: View {
    let years: [StatsInsights.YearMinutes]
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    /// From the first year with real watching: a few watches dated decades back (old imports) left
    /// the chart spanning 1970 to now with every year labelled. Years before the first one holding
    /// at least 2% of the busiest year's time are left out.
    private var shown: [StatsInsights.YearMinutes] {
        let busiest = years.map(\.minutes).max() ?? 0
        return Array(years.drop { $0.minutes < max(1, busiest / 50) })
    }
    /// About six labels, evenly spaced, always the last year (dropping a near neighbour of it).
    private var labelled: [Int] {
        let all = shown.map(\.year)
        guard all.count > 6 else { return all }
        let step = Int((Double(all.count) / 6).rounded(.up))
        var indices = Array(stride(from: 0, to: all.count, by: step))
        if let lastPicked = indices.last, lastPicked != all.count - 1 {
            if all.count - 1 - lastPicked < max(1, step / 2) { indices.removeLast() }
            indices.append(all.count - 1)
        }
        return indices.map { all[$0] }
    }
    var body: some View {
        let years = shown
        if years.count >= 2, years.contains(where: { $0.minutes > 0 }) {
            StatsCard(title: "Over time", subtitle: "Watch time per year") {
                let peak = years.max { $0.minutes < $1.minutes }
                Chart(years) { item in
                    AreaMark(x: .value("Year", item.year), y: .value("Minutes", item.minutes)).interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [theme.accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Year", item.year), y: .value("Minutes", item.minutes)).interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2.5)).foregroundStyle(theme.accent)
                    if item.year == peak?.year || item.year == years.last?.year {
                        PointMark(x: .value("Year", item.year), y: .value("Minutes", item.minutes)).symbolSize(60).foregroundStyle(theme.accent)
                            .annotation(position: .top) { Text(longDuration(item.minutes).components(separatedBy: " ").first ?? "").font(.app(size: 12, weight: .bold)).foregroundStyle(HomeStyle.ink) }
                    }
                }.chartYAxis(.hidden)
                    // Quantitative years start the axis at 0 by default, which squeezed every year into the
                    // right edge; the axis now spans the first to the last year with a little room.
                    .chartXScale(domain: Double(years.first?.year ?? 0) - 0.6 ... Double(years.last?.year ?? 0) + 0.6)
                    .chartXAxis { AxisMarks(values: labelled) { value in AxisValueLabel(collisionResolution: .disabled) { Text("'" + String((value.as(Int.self) ?? 0) % 100).leftPadded(2)).font(.app(size: 11)).fixedSize() } } }
                    .frame(height: 170).accessibilityLabel("Watch time per year")
            }
        }
    }
}
private extension String {
    func leftPadded(_ length: Int) -> String { count >= length ? self : String(repeating: "0", count: length - count) + self }
}

struct StatsSplitCard: View {
    let insights: StatsInsights
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let total = max(1, insights.totalMinutes)
        let showShare = Double(insights.showMinutes) / Double(total)
        if insights.totalMinutes > 0 {
            StatsCard(title: "Watch time split", subtitle: "All time") {
                ZStack {
                    Circle().stroke(Color(themed: "#f2b45a"), lineWidth: 22)
                    Circle().trim(from: 0, to: showShare).stroke(theme.accent, style: StrokeStyle(lineWidth: 22, lineCap: .butt)).rotationEffect(.degrees(-90))
                    VStack(spacing: 2) {
                        Text("\(Int((max(showShare, 1 - showShare) * 100).rounded()))%").font(.app(size: 34, weight: .bold)).foregroundStyle(HomeStyle.ink)
                        Text(showShare >= 0.5 ? "Shows" : "Movies").font(.app(size: 15)).foregroundStyle(.secondary)
                    }
                }.frame(width: 170, height: 170).frame(maxWidth: .infinity).padding(.vertical, 6).accessibilityHidden(true)
                StatsGroupedCard {
                    row("Shows", theme.accent, showShare, insights.showMinutes)
                    StatsGroupDivider(inset: 34)
                    row("Movies", Color(themed: "#f2b45a"), 1 - showShare, insights.movieMinutes)
                }
            }
        }
    }
    private func row(_ label: String, _ color: Color, _ share: Double, _ minutes: Int) -> some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 10, height: 10)
            Text(label).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink)
            Spacer()
            Text("\(Int((share * 100).rounded()))% · \(longDuration(minutes))").font(.app(size: 14)).foregroundStyle(.secondary)
        }.padding(14).accessibilityElement(children: .combine)
    }
}

// MARK: Habits

struct StatsWhenCard: View {
    let insights: StatsInsights
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    private static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let leaders = ["Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays", "Sundays"]
    var body: some View {
        if insights.hours.contains(where: { $0 > 0 }) {
            StatsCard(title: "When you watch") {
                HStack {
                    Text("Time of day").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                    Spacer()
                    if let hour = insights.peakHour { Text("Peaks around " + hourLabel(hour)).font(.app(size: 14)).foregroundStyle(.secondary) }
                }
                Chart(Array(insights.hours.enumerated()), id: \.offset) { item in
                    AreaMark(x: .value("Hour", item.offset), y: .value("Plays", item.element)).interpolationMethod(.catmullRom)
                        .foregroundStyle(LinearGradient(colors: [theme.accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Hour", item.offset), y: .value("Plays", item.element)).interpolationMethod(.catmullRom).foregroundStyle(theme.accent)
                }.chartYAxis(.hidden)
                    .chartXAxis { AxisMarks(values: Self.hourMarks()) { value in AxisValueLabel { Text(Self.hour(value.as(Int.self) ?? 0)).font(.app(size: 11)) } } }
                    .frame(height: 130).accessibilityLabel("Plays by hour of day")
                HStack {
                    Text("Day of week").font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                    Spacer()
                    if let day = insights.peakWeekday { Text(Self.leaders[day] + " lead").font(.app(size: 14)).foregroundStyle(.secondary) }
                }.padding(.top, 6)
                let most = max(1, insights.weekdays.max() ?? 1)
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(0..<7, id: \.self) { index in
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 6).fill(index == insights.peakWeekday ? theme.accent : theme.accent.opacity(0.35))
                                .frame(height: max(8, 90 * CGFloat(insights.weekdays[index]) / CGFloat(most)))
                            Text(Self.days[index]).font(.app(size: 12, weight: index == insights.peakWeekday ? .bold : .regular)).foregroundStyle(index == insights.peakWeekday ? HomeStyle.ink : .secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: 116, alignment: .bottom).accessibilityLabel("Plays by day of week")
            }
        }
    }
    private func hourLabel(_ hour: Int) -> String { hour == 0 ? "midnight" : hour == 12 ? "noon" : Self.hour(hour, alone: true) }
    /// The hours named under the chart: every third, or every sixth where they read "12 AM" (eight of
    /// those don't fit, and the last was cut to "9 P…").
    static func hourMarks(locale: Locale = .diaryClock) -> [Int] {
        Array(stride(from: 0, to: 24, by: Int(hour(21, locale: locale)) == nil ? 6 : 3))
    }
    /// "9 PM", or "21" (alone, "21:00") with your 24-hour clock: the chart said 21 and its heading 9 PM.
    static func hour(_ hour: Int, alone: Bool = false, locale: Locale = .diaryClock) -> String {
        let time = Date(timeIntervalSince1970: Double(hour) * 3600)
        let text = time.formatted(Date.FormatStyle(locale: locale, timeZone: .gmt).hour())
        return alone && Int(text) != nil ? text + ":00" : text
    }
}

struct StatsHallOfFameCard: View {
    @PosterSizing private var posterSize
    let insights: StatsInsights
    let longestStreak: Int
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        if insights.biggestDay != nil || insights.first != nil {
            StatsCard(title: "Hall of fame") {
                // One card, its rows divided by thin lines (a card each read as separate buttons).
                StatsGroupedCard {
                    if let day = insights.biggestDay {
                        NavigationLink(value: HistoryRoute(day: day.day)) {
                            row("calendar-days", "Binge day", day.day.formatted(.dateTime.day().month(.abbreviated).year()), longDuration(day.minutes))
                        }.buttonStyle(.plain)
                    }
                    if longestStreak > 0 {
                        if insights.biggestDay != nil { StatsGroupDivider(inset: 66) }
                        StatsStreakRow(days: longestStreak)
                    }
                    if let first = insights.first, let latest = insights.latest {
                        if insights.biggestDay != nil || longestStreak > 0 { StatsGroupDivider() }
                        HStack(spacing: 10) {
                            moment(first)
                            VStack(spacing: 6) {
                                Text(Self.span(first.date, latest.date)).font(.app(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                                HStack(spacing: 0) { Circle().fill(theme.accent).frame(width: 8, height: 8); Rectangle().fill(theme.accent.opacity(0.5)).frame(height: 2); Circle().fill(theme.accent).frame(width: 8, height: 8) }
                            }.frame(maxWidth: .infinity)
                            moment(latest)
                        }.padding(14).accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
    private func row(_ icon: String, _ label: String, _ detail: String?, _ value: String) -> some View {
        HStack(spacing: 12) {
            DiaryIcon(name: icon, size: 17).foregroundStyle(theme.accent).frame(width: 40, height: 40).background(theme.accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.app(size: 14)).foregroundStyle(.secondary)
                if let detail { Text(detail).font(.app(size: 17, weight: .bold)).foregroundStyle(HomeStyle.ink) }
            }
            Spacer()
            Text(value).font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
        }.padding(14).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private func moment(_ value: StatsInsights.Moment) -> some View {
        CardLink(value: value.title.id) {
            VStack(spacing: 6) {
                Artwork(path: value.title.poster, title: value.title.name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: 9))
                Text(value.date.formatted(.dateTime.day().month(.abbreviated).year())).font(.app(size: 12)).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }
    static func span(_ from: Date, _ to: Date) -> String {
        // Calendar days, both ends counted: Oct 4 to Oct 23 is 20 days (matching a 20-day streak).
        let calendar = DiaryDate.calendar()
        let parts = calendar.dateComponents([.year, .month, .day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: to))
        if let years = parts.year, years > 0 { return years.counted("year", "years") }
        if let months = parts.month, months > 0 { return months.counted("month", "months") }
        return (max(0, parts.day ?? 0) + 1).counted("day", "days")
    }
}

struct StatsMarathonsCard: View {
    @PosterSizing private var posterSize
    let marathons: [StatsInsights.Marathon]
    var body: some View {
        if !marathons.isEmpty {
            StatsCard(title: "Longest marathons") {
                ForEach(marathons) { item in
                    CardLink(value: item.title.id) {
                        HStack(spacing: 12) {
                            Artwork(path: item.title.poster, title: item.title.name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title.name).font(.app(size: 16, weight: .semibold)).foregroundStyle(HomeStyle.ink).lineLimit(1)
                                Text(item.day.formatted(.dateTime.day().month(.abbreviated).year())).font(.app(size: 13)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(spacing: 0) {
                                Text("\(item.episodes)").font(.app(size: 24, weight: .bold)).foregroundStyle(HomeStyle.ink)
                                Text("episodes").font(.app(size: 12)).foregroundStyle(.secondary)
                            }
                        }.padding(10).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: Taste

struct StatsPosterItem: Identifiable {
    let title: MediaTitle
    let badge: String
    var detail: String? = nil
    var id: String { title.id }
}

struct StatsPosterRow: View {
    @PosterSizing private var posterSize
    let title: String
    let items: [StatsPosterItem]
    @Binding var shows: Bool
    var body: some View {
        StatsCard {
            HStack { Text(title).font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink); Spacer(); KindSwitch(shows: $shows) }
            if items.isEmpty { Text("Nothing here yet.").font(.subheadline).foregroundStyle(.secondary) }
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(items) { item in
                        CardLink(value: item.title.id) {
                            Artwork(path: item.title.poster, title: item.title.name, initialsOnly: false).frame(width: posterSize.shelf, height: posterSize.shelfHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
                                .overlay(alignment: .bottomLeading) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(item.badge).font(.app(size: 13, weight: .bold))
                                        if let detail = item.detail { Text(detail).font(.app(size: 11)) }
                                    }.foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4).background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 8)).padding(6)
                                }
                        }.buttonStyle(.springPress).accessibilityLabel(item.title.name + ", " + item.badge)
                    }
                }
            }.scrollIndicators(.hidden)
        }
    }
}

struct StatsRatingsCard: View {
    let insights: StatsInsights
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        if insights.ratedCount > 0 {
            StatsCard(title: "Your ratings", subtitle: insights.ratedCount.counted("title", "titles")) {
                let most = max(1, insights.ratingCounts.max() ?? 1)
                let top = insights.ratingCounts.firstIndex(of: most)
                HStack(alignment: .bottom, spacing: 8) {
                    ForEach(0..<10, id: \.self) { index in
                        let count = insights.ratingCounts[index]
                        VStack(spacing: 5) {
                            if count > 0 { Text("\(count)").font(.app(size: 11, weight: .semibold)).foregroundStyle(HomeStyle.ink) }
                            RoundedRectangle(cornerRadius: 5).fill(index == top ? theme.accent : theme.accent.opacity(count > 0 ? 0.55 : 0.12))
                                .frame(height: count > 0 ? max(6, 110 * CGFloat(count) / CGFloat(most)) : 3)
                            Text("\(index + 1)").font(.app(size: 12, weight: index == top ? .bold : .regular)).foregroundStyle(index == top ? HomeStyle.ink : .secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: 150, alignment: .bottom).accessibilityLabel("Your ratings from 1 to 10")
                HStack(spacing: 12) {
                    average("Movies avg", insights.movieAverage)
                    average("Shows avg", insights.showAverage)
                }
            }
        }
    }
    private func average(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.app(size: 14)).foregroundStyle(.secondary)
            Text(value.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—").font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct StatsDecadesCard: View {
    let decades: [StatsInsights.Decade]
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        if !decades.isEmpty {
            StatsCard(title: "Through the decades", subtitle: "Titles by release decade") {
                let most = max(1, decades.map(\.count).max() ?? 1)
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(decades.suffix(6)) { item in
                        VStack(spacing: 6) {
                            Text("\(item.count)").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            RoundedRectangle(cornerRadius: 8).fill(item.count == most ? theme.accent : theme.accent.opacity(0.55))
                                .frame(height: max(6, 110 * CGFloat(item.count) / CGFloat(most)))
                            Text("\(String(item.decade))s").font(.app(size: 12, weight: item.count == most ? .bold : .regular)).foregroundStyle(item.count == most ? HomeStyle.ink : .secondary)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(height: 160, alignment: .bottom).accessibilityLabel("Titles by release decade")
            }
        }
    }
}

// MARK: Library

struct StatsGlanceCard: View {
    let insights: StatsInsights
    var body: some View {
        StatsCard(title: "At a glance") {
            VStack(spacing: 0) {
                if let runtime = insights.averageRuntime { row("Avg runtime", "\(runtime) min") }
                if let movie = insights.longestMovie, let runtime = movie.runtimeMinutes {
                    CardLink(value: movie.id) { row("Longest movie", "\(runtime) min", detail: movie.name, link: true) }.buttonStyle(.plain)
                }
                if let value = insights.movieAverage { row("Movies avg", value.formatted(.number.precision(.fractionLength(1)))) }
                if let value = insights.showAverage { row("Shows avg", value.formatted(.number.precision(.fractionLength(1)))) }
                row("Rewatches", insights.rewatches.formatted())
                if let first = insights.first {
                    CardLink(value: first.title.id) { row("First watch", first.date.formatted(.dateTime.month(.abbreviated).year()), detail: first.title.name, link: true) }.buttonStyle(.plain)
                }
                if let latest = insights.latest {
                    CardLink(value: latest.title.id) { row("Latest watch", latest.date.formatted(.dateTime.month(.abbreviated).year()), detail: latest.title.name, last: true, link: true) }.buttonStyle(.plain)
                }
            }
        }
    }
    private func row(_ label: String, _ value: String, detail: String? = nil, last: Bool = false, link: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.app(size: 16)).foregroundStyle(Color(themed: "#c5c0cf"))
                    if let detail { Text(detail).font(.app(size: 13)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                Text(value).font(.app(size: 18, weight: .bold)).foregroundStyle(HomeStyle.ink).lineLimit(1)
                if link { DiaryIcon(name: "chevron-right", size: 12).foregroundStyle(.secondary) }
            }.padding(.vertical, 12).contentShape(Rectangle())
            if !last { Divider().overlay(Color.primary.opacity(0.07)) }
        }.accessibilityElement(children: .combine)
    }
}
