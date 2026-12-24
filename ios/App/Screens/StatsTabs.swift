import SwiftUI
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
    /// Small, at the title's right.
    var note: String? = nil
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.app(size: 20, weight: .bold)).foregroundStyle(HomeStyle.ink).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if let note { Text(note).font(.app(size: 13)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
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
    /// Dark under its picture in light mode too, as the words over it are white.
    private var ground: Color { backdrop != nil ? Color(red: 0.11, green: 0.11, blue: 0.118) : ThemeStore.current.native ? Color(uiColor: .secondarySystemBackground) : Color(themed: "#2a1f45") }
    private static let picture: CGFloat = 250
    var body: some View {
        let days = insights.totalMinutes / 1440
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) { DiaryIcon(name: "sparkles", size: 13); Text("YOUR JOURNEY").font(.app(size: 12, weight: .semibold)).tracking(2) }.foregroundStyle(ink.opacity(0.9))
            Text(hours(insights.totalMinutes)).font(.app(size: 48, weight: .heavy)).tracking(-1.8).monospacedDigit().foregroundStyle(ink).lineLimit(1).minimumScaleFactor(0.5).padding(.top, 2)
            Text("total watch time" + (days >= 2 ? " · " + days.counted("day", "days") + " in all" : "")).font(.app(size: 15)).foregroundStyle(ink.opacity(0.85))
            StatsFigures(items: [(insights.episodes.formatted(), "episodes"), (insights.shows.formatted(), "shows"), (insights.movies.formatted(), "movies")], ink: ink).padding(.top, 18)
            if insights.totalMinutes > 0 { StatsSplitBar(shows: insights.showMinutes, movies: insights.movieMinutes, ink: ink).padding(.top, 18) }
            if coverage.total == 0 {
                Text("Log a movie or episode to start your stats.").font(.app(size: 14)).foregroundStyle(ink.opacity(0.85)).padding(.top, 16)
            } else if coverage.unknown > 0 {
                // Undated watches stay out of the charts; this opens them in History to give them dates.
                NavigationLink(value: HistoryRoute(unknown: true)) {
                    StatsFootRow(text: "Review dates", detail: coverage.unknown.counted("undated watch", "undated watches"), ink: ink)
                }.buttonStyle(.springPress).accessibilityLabel("Review dates").accessibilityIdentifier("stats-review-dates").padding(.top, 16)
            }
            // A small data line once there are watches (a full bar under it told you nothing).
            if coverage.total > 0 {
                HStack {
                    Text("\(coverage.dated.formatted()) watches dated")
                    Spacer(minLength: 6)
                    if coverage.missingRuntime > 0 { Text("\(coverage.missingRuntime.formatted()) no runtime") }
                }.font(.app(size: 12.5)).foregroundStyle(ink.opacity(0.6)).lineLimit(1).minimumScaleFactor(0.8).padding(.top, coverage.unknown > 0 ? 2 : 14)
            }
            if coverage.future > 0 {
                Text(coverage.future.counted("future-dated watch waits for its", "future-dated watches wait for their") + " watch day")
                    .font(.app(size: 12)).foregroundStyle(ink.opacity(0.6)).padding(.top, 6)
            }
        }.padding(.horizontal, 18).padding(.bottom, 16).padding(.top, backdrop != nil ? 122 : 18).frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) {
                ZStack(alignment: .top) {
                    ground
                    if let backdrop {
                        // Your last title's picture, sharp at the top and gone where the figures start.
                        Color.clear.frame(height: Self.picture).overlay { Artwork(path: backdrop, title: "", initialsOnly: false, alignment: .top) }.clipped().accessibilityHidden(true)
                        LinearGradient(stops: [.init(color: ground.opacity(0.12), location: 0), .init(color: ground.opacity(0.35), location: 0.36), .init(color: ground.opacity(0.8), location: 0.58), .init(color: ground.opacity(0.96), location: 0.8), .init(color: ground, location: 1)],
                                       startPoint: .top, endPoint: .bottom).frame(height: Self.picture)
                    } else if !ThemeStore.current.native {
                        RadialGradient(colors: [theme.accent.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .accessibilityElement(children: .contain).accessibilityIdentifier("stats-journey")
    }
    /// "2,140h", or "15h 58m" while the minutes still say something.
    private func hours(_ minutes: Int) -> String { minutes >= 6_000 ? (minutes / 60).formatted() + "h" : DiaryDate.duration(minutes) }
}

struct StatsPeriodTiles: View {
    let insights: StatsInsights
    /// Their days and months so far, as small shapes.
    var days: [Int] = []
    var months: [Int] = []
    /// This month opens the Monthly view; this year sets Watch time to the year.
    var onMonth: () -> Void = {}
    var onYear: () -> Void = {}
    var body: some View {
        HStack(spacing: 14) {
            Button(action: onMonth) { tile("This month", insights.monthMinutes, insights.monthPlays, days) }.buttonStyle(.springPress).accessibilityIdentifier("stats-this-month")
            Button(action: onYear) { tile("This year", insights.yearMinutes, insights.yearPlays, months) }.buttonStyle(.springPress).accessibilityIdentifier("stats-this-year")
        }
    }
    private func tile(_ label: String, _ minutes: Int, _ plays: Int, _ shape: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.app(size: 14)).foregroundStyle(.secondary)
            Text(longDuration(minutes)).font(.app(size: 24, weight: .bold)).tracking(-0.6).monospacedDigit().foregroundStyle(HomeStyle.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(plays.counted("play", "plays")).font(.app(size: 13)).foregroundStyle(.secondary)
            StatsBars(values: shape.isEmpty ? [0] : shape, best: shape.indices.last, height: 30, spacing: shape.count > 16 ? 1.5 : 3).padding(.top, 10).accessibilityHidden(true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).diaryPanel(padding: 0, radius: 24).contentShape(Rectangle())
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
    var body: some View {
        let years = shown
        if years.count >= 2, years.contains(where: { $0.minutes > 0 }) {
            StatsCard(title: "Over time", note: "Watch time per year") {
                let best = years.indices.max { years[$0].minutes < years[$1].minutes }, few = years.count <= 8
                StatsBars(values: years.map(\.minutes), best: best,
                          counts: years.indices.map { few || $0 == best || $0 == years.count - 1 ? (years[$0].minutes / 60).formatted() + "h" : "" },
                          labels: years.indices.map { few || (years.count - 1 - $0).isMultiple(of: 2) ? "’" + String(years[$0].year % 100).leftPadded(2) : "" },
                          height: 90, spacing: few ? 10 : 5)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Watch time per year")
                    .accessibilityValue(years.map { "\($0.year), " + longDuration($0.minutes) }.joined(separator: "; "))
            }
        }
    }
}
private extension String {
    func leftPadded(_ length: Int) -> String { count >= length ? self : String(repeating: "0", count: length - count) + self }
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
                heading("Time of day", insights.peakHour.map { "Peaks around " + hourLabel($0) })
                VStack(spacing: 6) {
                    StatsBars(values: insights.hours, best: insights.peakHour, height: 84, spacing: 3.5)
                    // (Their few names stand where their hours do.)
                    HStack(spacing: 0) {
                        ForEach(Self.hourMarks(), id: \.self) { mark in Text(Self.hour(mark)).font(.app(size: 12)).foregroundStyle(.secondary).lineLimit(1).fixedSize().frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }.accessibilityElement(children: .ignore).accessibilityLabel("Plays by hour of day")
                heading("Day of week", insights.peakWeekday.map { Self.leaders[$0] + " lead" }).padding(.top, 8)
                StatsBars(values: insights.weekdays, best: insights.peakWeekday, labels: Self.days, height: 64, spacing: 10)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Plays by day of week")
            }
        }
    }
    private func heading(_ text: String, _ note: String?) -> some View {
        HStack {
            Text(text).font(.app(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.ink)
            Spacer()
            if let note { Text(note).font(.app(size: 14)).foregroundStyle(.secondary) }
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

/// The biggest day, and your first and latest watch. (The best streak is "longest", in Your days above.)
struct StatsHallOfFameCard: View {
    let insights: StatsInsights
    /// What you watched most of on the biggest day.
    let bingeTitle: MediaTitle?
    var body: some View {
        if insights.biggestDay != nil || insights.first != nil {
            StatsCard(title: "Hall of fame", spacing: 6) {
                if let day = insights.biggestDay {
                    NavigationLink(value: HistoryRoute(day: day.day)) {
                        StatsTitleRow(poster: bingeTitle?.poster, name: bingeTitle?.name ?? "", heading: day.day.formatted(.dateTime.day().month(.abbreviated).year()), line: "Binge day", lineFirst: true) { StatsFigure(text: longDuration(day.minutes)) }
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
                }
                if let first = insights.first, let latest = insights.latest {
                    if insights.biggestDay != nil { StatsLine() }
                    StatsJourneyLine(first: first.title, firstDate: first.date, latest: latest.title, latestDate: latest.date)
                }
            }
        }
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
    let marathons: [StatsInsights.Marathon]
    var body: some View {
        if !marathons.isEmpty {
            StatsCard(title: "Longest marathons", spacing: 4) {
                ForEach(marathons) { item in
                    if item.id != marathons.first?.id { StatsLine() }
                    CardLink(value: item.title.id) {
                        StatsTitleRow(poster: item.title.poster, name: item.title.name, heading: item.title.name, line: item.day.formatted(.dateTime.day().month(.abbreviated).year())) {
                            StatsFigure(text: item.episodes.counted("episode", "episodes"))
                        }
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
    /// Big numbers on the posters: 1, 2, 3.
    var ranked = false
    var body: some View {
        StatsCard {
            HStack { Text(title).font(.app(size: 20, weight: .bold)).foregroundStyle(HomeStyle.ink); Spacer(); KindSwitch(shows: $shows) }
            if items.isEmpty { Text("Nothing here yet.").font(.subheadline).foregroundStyle(.secondary) }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        CardLink(value: item.title.id) {
                            VStack(alignment: .leading, spacing: 2) {
                                Artwork(path: item.title.poster, title: item.title.name, initialsOnly: false).frame(width: posterSize.shelf, height: posterSize.shelfHeight).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner), style: .continuous))
                                    .overlay(alignment: .bottomLeading) {
                                        if ranked {
                                            Text("\(index + 1)").font(.app(size: 46, weight: .heavy)).tracking(-3).foregroundStyle(.white)
                                                .shadow(color: .black.opacity(0.75), radius: 7, y: 2).offset(x: -3, y: 9).accessibilityHidden(true)
                                        }
                                    }
                                Text(item.title.name).font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.ink).lineLimit(1).padding(.top, 6)
                                Text([item.badge, item.detail].compactMap { $0 }.joined(separator: " · ")).font(.app(size: 12.5)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                            }.frame(width: posterSize.shelf, alignment: .leading)
                        }.buttonStyle(.springPress).accessibilityLabel((ranked ? "\(index + 1), " : "") + item.title.name + ", " + item.badge)
                    }
                }.padding(.horizontal, 18)
            }.scrollIndicators(.hidden).padding(.horizontal, -18)
        }
    }
}

struct StatsRatingsCard: View {
    let insights: StatsInsights
    var body: some View {
        if insights.ratedCount > 0 {
            StatsCard(title: "Your ratings", note: insights.ratedCount.counted("title", "titles")) {
                let most = insights.ratingCounts.max() ?? 0
                HStack(alignment: .bottom, spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(figure(insights.average)).font(.app(size: 34, weight: .bold)).tracking(-1.2).monospacedDigit().foregroundStyle(HomeStyle.ink)
                        Text("average").font(.app(size: 14)).foregroundStyle(.secondary)
                    }.fixedSize().accessibilityElement(children: .combine)
                    StatsBars(values: insights.ratingCounts, best: insights.ratingCounts.firstIndex(of: most),
                              counts: insights.ratingCounts.map { $0 > 0 ? $0.formatted() : "" }, labels: (1...10).map(String.init), height: 78, spacing: 5)
                        .accessibilityElement(children: .ignore).accessibilityLabel("Your ratings from 1 to 10")
                        .accessibilityValue(insights.ratingCounts.enumerated().filter { $0.element > 0 }.map { "\($0.offset + 1): \($0.element)" }.joined(separator: ", "))
                }
                StatsFigures(items: [(figure(insights.movieAverage), "Movies average"), (figure(insights.showAverage), "Shows average")]).padding(.top, 2)
            }
        }
    }
    private func figure(_ value: Double?) -> String { value.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "—" }
}

struct StatsDecadesCard: View {
    let decades: [StatsInsights.Decade]
    var body: some View {
        if !decades.isEmpty {
            StatsCard(title: "Through the decades", note: "Titles by release") {
                let shown = Array(decades.suffix(6)), most = shown.map(\.count).max() ?? 0
                StatsBars(values: shown.map(\.count), best: shown.firstIndex { $0.count == most }, counts: shown.map { $0.count.formatted() }, labels: shown.map { "\(String($0.decade))s" }, height: 84, spacing: 12)
                    // (One or two decades don't make blocks across the card.)
                    .frame(maxWidth: shown.count < 4 ? CGFloat(shown.count) * 84 : .infinity, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Titles by release decade")
                    .accessibilityValue(shown.map { "\($0.decade)s, \($0.count)" }.joined(separator: "; "))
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
                // (Your average ratings are in Taste, under Your ratings.)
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
