import SwiftUI
import Charts
import TwilDiaryCore

// MARK: Monthly statistics (owner's design, Profile and Statistics board 3)

/// One month of your diary: watch time split into TV and movies, each day's watching, the last
/// twelve months, the month's biggest day, best streak, first and latest watch, and most played.
struct StatsMonth {
    struct Day: Identifiable {
        let date: Date
        let minutes: Int
        let shows: Bool
        let movies: Bool
        var id: Date { date }
        var watched: Bool { shows || movies }
    }
    struct Played: Identifiable {
        let title: MediaTitle
        let count: Int
        let minutes: Int
        var id: String { title.id }
    }
    struct Moment { let title: MediaTitle; let date: Date }
    let start: Date
    let days: [Day]
    let tvMinutes: Int, movieMinutes: Int
    let episodes: Int, shows: Int, movies: Int
    let months: [(start: Date, minutes: Int)]
    let biggest: Day?
    let bestStreak: Int
    let first: Moment?, latest: Moment?
    let mostPlayedShows: [Played], mostPlayedMovies: [Played]
    /// Days so far this month (every day for a past month).
    let elapsed: Int

    /// The whole year (Statistics → Yearly) rather than one month.
    let wholeYear: Bool
    /// Today is in it.
    let isCurrent: Bool
    init(workspace: Workspace, month: Date, now: Date, wholeYear: Bool = false) {
        let calendar = DiaryDate.calendar()
        let begin = calendar.date(from: calendar.dateComponents(wholeYear ? [.year] : [.year, .month], from: month)) ?? month
        start = begin
        self.wholeYear = wholeYear
        let end = calendar.date(byAdding: wholeYear ? .year : .month, value: 1, to: begin) ?? begin
        let titles = Dictionary(workspace.activeTitles.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        struct Dated { let title: MediaTitle; let date: Date; let episode: Bool }
        let all = workspace.activeEvents.compactMap { event -> Dated? in
            guard let title = titles[event.titleId], let date = DiaryDate.watched(event.watchedAt) else { return nil }
            return Dated(title: title, date: date, episode: event.episodeId != nil)
        }
        let minutes: (Dated) -> Int = { max(0, $0.title.runtimeMinutes ?? 0) }
        let inMonth = all.filter { $0.date >= begin && $0.date < end }.sorted { $0.date < $1.date }
        var tv = 0, film = 0, episodes = 0
        var showIDs = Set<String>(), movieIDs = Set<String>()
        var byDay: [Date: (minutes: Int, shows: Bool, movies: Bool)] = [:]
        var plays: [String: (count: Int, minutes: Int)] = [:]
        for item in inMonth {
            let day = calendar.startOfDay(for: item.date)
            var entry = byDay[day] ?? (0, false, false)
            entry.minutes += minutes(item)
            if item.title.isSeries { tv += minutes(item); episodes += item.episode ? 1 : 0; showIDs.insert(item.title.id); entry.shows = true }
            else { film += minutes(item); movieIDs.insert(item.title.id); entry.movies = true }
            byDay[day] = entry
            let played = plays[item.title.id] ?? (0, 0)
            plays[item.title.id] = (played.count + 1, played.minutes + minutes(item))
        }
        tvMinutes = tv; movieMinutes = film; self.episodes = episodes; shows = showIDs.count; movies = movieIDs.count
        let count = calendar.dateComponents([.day], from: begin, to: end).day ?? 30
        let monthDays: [Day] = (0..<count).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: begin) else { return nil }
            let entry = byDay[date]
            return Day(date: date, minutes: entry?.minutes ?? 0, shows: entry?.shows ?? false, movies: entry?.movies ?? false)
        }
        days = monthDays
        let today = calendar.startOfDay(for: now)
        isCurrent = begin <= today && today < end
        elapsed = end <= today ? count : max(0, (calendar.dateComponents([.day], from: begin, to: today).day ?? 0) + 1)
        biggest = monthDays.filter { $0.minutes > 0 }.max { $0.minutes < $1.minutes }
        var best = 0, run = 0
        for day in monthDays { run = day.watched ? run + 1 : 0; best = max(best, run) }
        bestStreak = best
        first = inMonth.first.map { Moment(title: $0.title, date: $0.date) }
        latest = inMonth.last.map { Moment(title: $0.title, date: $0.date) }
        let played = plays.compactMap { id, value in titles[id].map { Played(title: $0, count: value.count, minutes: value.minutes) } }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.minutes > $1.minutes }
        mostPlayedShows = played.filter { $0.title.isSeries }
        mostPlayedMovies = played.filter { !$0.title.isSeries }
        // The twelve months ending with this one; for a year, its own January to December.
        let firstMonth = wholeYear ? begin : (calendar.date(byAdding: .month, value: -11, to: begin) ?? begin)
        // One pass over the watches for all twelve (each month used to go through every watch again).
        let chartEnd = calendar.date(byAdding: .month, value: 12, to: firstMonth) ?? firstMonth
        var byMonth: [Int: Int] = [:]
        func monthKey(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.year, .month], from: date)
            return (parts.year ?? 0) * 12 + (parts.month ?? 1)
        }
        for item in all where item.date >= firstMonth && item.date < chartEnd {
            byMonth[monthKey(item.date), default: 0] += minutes(item)
        }
        months = (0..<12).compactMap { step in
            // Months still to come aren't plotted as zero.
            guard let monthStart = calendar.date(byAdding: .month, value: step, to: firstMonth), monthStart <= now else { return nil }
            return (monthStart, byMonth[monthKey(monthStart)] ?? 0)
        }
    }
    var totalMinutes: Int { tvMinutes + movieMinutes }
    var watchedDays: Int { days.filter(\.watched).count }
}

/// "‹ November 2026 ›": the month shown, between the earliest month with a watch and this month.
struct StatsMonthNavigator: View {
    @Binding var month: Date
    let earliest: Date
    let now: Date
    /// "‹ 2026 ›": steps a year at a time.
    var byYear = false
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let calendar = DiaryDate.calendar()
        let parts: Set<Calendar.Component> = byYear ? [.year] : [.year, .month]
        let unit: Calendar.Component = byYear ? .year : .month
        let shown = calendar.date(from: calendar.dateComponents(parts, from: month)) ?? month
        let current = calendar.date(from: calendar.dateComponents(parts, from: now)) ?? now
        let first = calendar.date(from: calendar.dateComponents(parts, from: earliest)) ?? earliest
        HStack {
            step("chevron.left", enabled: shown > first) { month = calendar.date(byAdding: unit, value: -1, to: month) ?? month }
                .accessibilityLabel(byYear ? "Previous year" : "Previous month")
            Spacer()
            Text(byYear ? String(calendar.component(.year, from: month)) : month.formatted(.dateTime.month(.wide).year()))
                .font(.app(size: 19, weight: .bold)).foregroundStyle(theme.accent)
                .contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth(duration: 0.3), value: month)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            step("chevron.right", enabled: shown < current) { month = calendar.date(byAdding: unit, value: 1, to: month) ?? month }
                .accessibilityLabel(byYear ? "Next year" : "Next month")
        }
    }
    private func step(_ symbol: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.app(size: 15, weight: .semibold)).foregroundStyle(enabled ? HomeStyle.primary : HomeStyle.secondary.opacity(0.5))
                .frame(width: 44, height: 44).background(HomeStyle.round, in: Circle())
                .overlay(Circle().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
        }.buttonStyle(.springPress).disabled(!enabled)
    }
}

/// THIS MONTH (YOUR MONTH for a past one): its watch time, then TV time and movie time (each opens its part of the library).
struct StatsMonthCard: View {
    let month: StatsMonth
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) { DiaryIcon(name: "sparkles", size: 14); Text((month.isCurrent ? "THIS " : "YOUR ") + (month.wholeYear ? "YEAR" : "MONTH")).font(.app(size: 13, weight: .semibold)).tracking(2) }.foregroundStyle(ThemeStore.current.native ? StatsHero.ink.opacity(0.85) : theme.accent.opacity(0.9))
            VStack(alignment: .leading, spacing: 2) {
                Text(longDuration(month.totalMinutes)).font(.app(size: 52, weight: .heavy)).tracking(-1.5).foregroundStyle(StatsHero.ink).lineLimit(1).minimumScaleFactor(0.6)
                    .contentTransition(.numericText()).animation(reduceMotion ? nil : .smooth(duration: 0.3), value: month.totalMinutes)
                Text("of watch time in " + (month.wholeYear ? String(DiaryDate.calendar().component(.year, from: month.start)) : month.start.formatted(.dateTime.month(.wide)))).font(.app(size: 16)).foregroundStyle(StatsHero.ink.opacity(0.75))
            }
            HStack(spacing: 10) {
                Button { router.library("all") } label: {
                    tile("TV time", longDuration(month.tvMinutes), month.episodes == 0 ? (month.isCurrent ? "no episodes yet" : "no episodes") : month.episodes.counted("episode", "episodes") + " · " + month.shows.counted("show", "shows"))
                }.buttonStyle(.springPress)
                Button { router.library("all") } label: {
                    tile("Movie time", longDuration(month.movieMinutes), month.movies == 0 ? (month.isCurrent ? "no movies yet" : "no movies") : month.movies.counted("movie", "movies"))
                }.buttonStyle(.springPress)
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    // Native: a plain card, as the Battery page's (owner's reference for Statistics).
                    if ThemeStore.current.native { Color(uiColor: .secondarySystemBackground) } else {
                        Color(themed: "#2a1f45")
                        RadialGradient(colors: [theme.accent.opacity(0.45), .clear], center: .topLeading, startRadius: 0, endRadius: 320)
                        LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius: 26)).overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(StatsHero.ink.opacity(0.14)))
            .accessibilityElement(children: .contain).accessibilityIdentifier("stats-month")
    }
    private func tile(_ label: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.app(size: 13)).foregroundStyle(StatsHero.ink.opacity(0.75))
            Text(value).font(.app(size: 20, weight: .bold)).foregroundStyle(StatsHero.ink).lineLimit(1).minimumScaleFactor(0.7)
            Text(detail).font(.app(size: 12)).foregroundStyle(StatsHero.ink.opacity(0.7)).lineLimit(1).minimumScaleFactor(0.8)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(HomeStyle.outline(0.14))).contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

/// Over time: watch time per month for the last twelve; tap a month to show it.
struct StatsMonthOverTimeCard: View {
    let month: StatsMonth
    @Binding var selected: Date
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        let hasTime = month.months.contains { $0.minutes > 0 }
        StatsCard(title: "Over time", subtitle: hasTime && month.wholeYear ? "Watch time per month · tap one to open it" : "Watch time per month") {
            if !hasTime {
                Text("No watch time in this period.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                let points = Array(month.months.enumerated())
                let peak = month.months.max { $0.minutes < $1.minutes }
                Chart(points, id: \.offset) { index, item in
                    AreaMark(x: .value("Month", index), y: .value("Minutes", item.minutes)).interpolationMethod(.monotone)
                        .foregroundStyle(LinearGradient(colors: [theme.accent.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Month", index), y: .value("Minutes", item.minutes)).interpolationMethod(.monotone)
                        .lineStyle(StrokeStyle(lineWidth: 2.5)).foregroundStyle(theme.accent)
                    if item.minutes > 0, item.start == peak?.start || index == points.count - 1 {
                        PointMark(x: .value("Month", index), y: .value("Minutes", item.minutes)).symbolSize(60).foregroundStyle(theme.accent)
                            .annotation(position: .top) { Text(longDuration(item.minutes).components(separatedBy: " ").first ?? "").font(.app(size: 12, weight: .bold)).foregroundStyle(HomeStyle.ink) }
                    }
                }.chartYAxis(.hidden).chartXAxis(.hidden).frame(height: 150)
                    .chartOverlay { _ in
                        HStack(spacing: 0) {
                            ForEach(points, id: \.offset) { _, item in
                                Button { selected = item.start } label: { Color.clear.contentShape(Rectangle()) }.buttonStyle(.plain)
                                    .accessibilityLabel(item.start.formatted(.dateTime.month(.wide).year()) + ", " + longDuration(item.minutes))
                            }
                        }
                    }
                // "Oct", "Dec", "Feb"… on every other month (single letters like O N D J read as code), always
                // the last month, which is highlighted.
                HStack(spacing: 0) {
                    ForEach(points, id: \.offset) { index, item in
                        let last = index == points.count - 1
                        let labelled = last || (points.count - 1 - index).isMultiple(of: 2)
                        Text(labelled ? item.start.formatted(.dateTime.month(.abbreviated)) : "")
                            .font(.app(size: 11, weight: last ? .bold : .regular)).lineLimit(1).fixedSize()
                            .foregroundStyle(last ? theme.accent : .secondary).frame(maxWidth: .infinity)
                    }
                }.accessibilityHidden(true)
            }
        }
    }
}

/// Your days: the month as a calendar, each watched day filled (shows, movies or both); the
/// biggest day ringed. A day opens its watches.
struct StatsYourDaysCard: View {
    let month: StatsMonth
    let now: Date
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    private let movie = Color(themed: "#f2b45a")
    var body: some View {
        let calendar = DiaryDate.calendar()
        let lead = (calendar.component(.weekday, from: month.start) + 5) % 7
        StatsCard(title: "Your days") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 8) {
                ForEach(["M", "T", "W", "T", "F", "S", "S"].indices, id: \.self) { index in
                    Text(["M", "T", "W", "T", "F", "S", "S"][index]).font(.app(size: 12)).foregroundStyle(.secondary)
                }
                ForEach(0..<lead, id: \.self) { _ in Color.clear.frame(height: 40) }
                ForEach(month.days) { day in cell(day, calendar: calendar) }
            }
            // One line (owner's request); it shrinks a little on narrow phones rather than wrapping.
            HStack(spacing: 10) {
                legend(Circle().fill(theme.accent), "Shows"); legend(Circle().fill(movie), "Movies")
                legend(Circle().fill(HomeStyle.ink), "Both"); legend(Circle().fill(Color.primary.opacity(0.1)), "None")
                legend(Circle().strokeBorder(HomeStyle.ink, lineWidth: 1.5), "Binge day")
            }.lineLimit(1).minimumScaleFactor(0.75).frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(month.watchedDays) of \(month.elapsed)").font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
                Text("Days you watched").font(.app(size: 13)).foregroundStyle(.secondary)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityElement(children: .combine)
        }
    }
    private func cell(_ day: StatsMonth.Day, calendar: Calendar) -> some View {
        let fill: Color = day.shows && day.movies ? HomeStyle.ink : day.shows ? theme.accent : day.movies ? movie : Color.primary.opacity(0.07)
        let biggest = day.date == month.biggest?.date
        let future = day.date > calendar.startOfDay(for: now)
        return NavigationLink(value: HistoryRoute(day: day.date)) {
            Text(day.date.formatted(.dateTime.day())).font(.app(size: 14, weight: day.watched ? .bold : .regular))
                .foregroundStyle(day.watched ? (day.shows && day.movies ? (ThemeStore.current.native ? Color(uiColor: .systemBackground) : .black) : ThemeStore.current.accentInk) : HomeStyle.secondary)
                .frame(width: 40, height: 40).background(fill, in: Circle())
                .overlay { if biggest { Circle().strokeBorder(HomeStyle.ink, lineWidth: 2).padding(-3) } }
                .opacity(future ? 0.35 : 1)
        }.buttonStyle(.plain).disabled(!day.watched)
            .accessibilityLabel(day.date.formatted(date: .abbreviated, time: .omitted) + (day.watched ? ", " + DiaryDate.duration(day.minutes) : ", no watch"))
    }
    private func legend<S: View>(_ swatch: S, _ label: String) -> some View {
        HStack(spacing: 4) { swatch.frame(width: 9, height: 9); Text(label).font(.app(size: 12)).foregroundStyle(.secondary).fixedSize() }
    }
}

/// The month's Hall of fame: biggest day, best streak (as dots), first and latest watch.
struct StatsMonthHallOfFame: View {
    @PosterSizing private var posterSize
    let month: StatsMonth
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        if month.biggest != nil || month.first != nil {
            StatsCard(title: "Hall of fame") {
                // One card, its rows divided by thin lines (a card each read as separate buttons).
                StatsGroupedCard {
                    if let day = month.biggest {
                        NavigationLink(value: HistoryRoute(day: day.date)) {
                            row("calendar-days", "Binge day", day.date.formatted(.dateTime.day().month(.abbreviated).year()), longDuration(day.minutes))
                        }.buttonStyle(.plain)
                    }
                    if month.bestStreak > 0 {
                        if month.biggest != nil { StatsGroupDivider(inset: 66) }
                        StatsStreakRow(days: month.bestStreak)
                    }
                    if let first = month.first, let latest = month.latest {
                        if month.biggest != nil || month.bestStreak > 0 { StatsGroupDivider() }
                        HStack(spacing: 10) {
                            moment(first)
                            VStack(spacing: 6) {
                                Text(StatsHallOfFameCard.span(first.date, latest.date)).font(.app(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                                HStack(spacing: 0) { Circle().fill(theme.accent).frame(width: 8, height: 8); Rectangle().fill(theme.accent.opacity(0.5)).frame(height: 2); Circle().fill(theme.accent).frame(width: 8, height: 8) }
                            }.frame(maxWidth: .infinity)
                            moment(latest)
                        }.padding(14)
                    }
                }
            }
        }
    }
    private func row(_ icon: String, _ label: String, _ detail: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            DiaryIcon(name: icon, size: 17).foregroundStyle(theme.accent).frame(width: 40, height: 40).background(theme.accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.app(size: 14)).foregroundStyle(.secondary)
                Text(detail).font(.app(size: 17, weight: .bold)).foregroundStyle(HomeStyle.ink)
            }
            Spacer()
            Text(value).font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
        }.padding(14).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
    private func moment(_ value: StatsMonth.Moment) -> some View {
        CardLink(value: value.title.id) {
            VStack(spacing: 6) {
                Artwork(path: value.title.poster, title: value.title.name, initialsOnly: false).frame(width: posterSize.small, height: posterSize.smallHeight).clipShape(RoundedRectangle(cornerRadius: 9))
                Text(value.date.formatted(.dateTime.day().month(.abbreviated))).font(.app(size: 12)).foregroundStyle(.secondary)
            }
        }.buttonStyle(.plain)
    }
}

/// "Best streak · ••• · 3 days": the streak with one dot per day (at most 14).
struct StatsStreakRow: View {
    let days: Int
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        HStack(spacing: 12) {
            DiaryIcon(name: "activity", size: 17).foregroundStyle(theme.accent).frame(width: 40, height: 40).background(theme.accent.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text("Best streak").font(.app(size: 14)).foregroundStyle(.secondary)
                HStack(spacing: 3) { ForEach(0..<min(days, 14), id: \.self) { _ in Circle().fill(theme.accent).frame(width: 6, height: 6) } }
            }
            Spacer()
            Text(days.counted("day", "days")).font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
        }.padding(14).accessibilityElement(children: .combine)
    }
}

// MARK: Library tab additions (board 6)

/// Faces of all time: the people in the most titles you've watched (Cast or Voice), from the
/// same ranking Favourites uses; each opens their page.
struct StatsFacesCard: View {
    @State private var voice = false
    var body: some View {
        StatsCard {
            HStack {
                Text("Faces of all time").font(.app(size: 22, weight: .bold)).foregroundStyle(HomeStyle.ink)
                Spacer()
                StatsSmallSwitch(selection: $voice, first: "Cast", second: "Voice", label: "Faces")
            }
            MostWatchedCast(kind: voice ? .voice : .cast, heading: nil, round: true).id(voice)
        }
    }
}

/// Studios: the production companies behind the most titles you've watched (from TMDB's
/// details for each title, read on this iPhone). Each opens the company's titles.
struct StatsStudiosCard: View {
    @Environment(DiaryStore.self) private var store
    typealias Row = (company: TitleCompany, count: Int, movie: Bool)
    @State private var rows: [Row] = []
    @State private var failed = false
    @State private var retry = 0
    @State private var loaded = false
    @State private var all = false
    @AppStorage("theme") private var theme = DiaryTheme.twilight
    var body: some View {
        StatsCard(title: "Studios") {
            if !loaded && rows.isEmpty {
                DiaryLoadingPlaceholder(label: "Counting studios", layout: .bars(rows: 5))
            } else if !loaded {
                Label("Updating studios…", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else if failed {
                HStack {
                    Text(rows.isEmpty ? "Couldn’t load studios." : "Some studios couldn’t refresh.").font(.subheadline)
                    Spacer()
                    Button("Retry") { retry += 1 }.frame(minHeight: 44)
                }
            } else if rows.isEmpty {
                Text("No studios yet.").font(.subheadline).foregroundStyle(.secondary)
            }
            let most = max(1, rows.first?.count ?? 1)
            ForEach(all ? rows : Array(rows.prefix(5)), id: \.company.key) { row in
                NavigationLink(value: CompanyRoutes.explore(row.company, kind: row.movie ? .movie : .tv)) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.company.name).font(.app(size: 15, weight: .bold)).foregroundStyle(HomeStyle.ink).lineLimit(1)
                            Spacer()
                            Text("\(row.count)").font(.app(size: 13)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Capsule().fill(Color.primary.opacity(0.08)).frame(height: 8)
                            .overlay(alignment: .leading) { GeometryReader { proxy in Capsule().fill(theme.accent).frame(width: proxy.size.width * CGFloat(row.count) / CGFloat(most)) } }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityElement(children: .combine)
            }
            if rows.count > 5 {
                Button { withAnimation(.smooth(duration: 0.25)) { all.toggle() } } label: {
                    HStack(spacing: 4) { Text(all ? "Show fewer" : "+\(rows.count - 5) more"); Image(systemName: all ? "chevron.up" : "chevron.right").contentTransition(.symbolEffect(.replace)).font(.app(size: 11, weight: .bold)) }
                        .font(.app(size: 14, weight: .semibold)).foregroundStyle(theme.accent).frame(minHeight: 36)
                }.buttonStyle(.plain)
            }
        }.task(id: Request(session: store.sessionRevision, routes: routes, retry: retry)) {
            await load(routes, session: store.sessionRevision)
        }
    }
    private struct Request: Equatable {
        let session: UUID
        let routes: [CatalogRoute]
        let retry: Int
    }
    private var routes: [CatalogRoute] {
        store.memoized("stats.studioRoutes") {
            var plays: [String: Int] = [:]
            for event in store.activeEvents { plays[event.titleId, default: 0] += 1 }
            return store.activeTitles.filter { $0.tmdbId != nil && plays[$0.id] != nil }
                .sorted { (plays[$0.id] ?? 0) > (plays[$1.id] ?? 0) }.prefix(40)
                .compactMap { title in
                    title.tmdbId.map { CatalogRoute(kind: title.isSeries ? .tv : .movie, id: $0) }
                }
        }
    }
    // Rebuild in diary order so parallel responses don't change which browse route wins a tie.
    static func ranked(_ routes: [CatalogRoute], extras: [CatalogRoute: TitleExtras]) -> [Row] {
        var counts: [String: Row] = [:]
        for route in routes {
            guard let value = extras[route] else { continue }
            for company in value.companies where !company.isNetwork {
                let entry = counts[company.key] ?? (company, 0, route.kind == .movie)
                counts[company.key] = (company, entry.count + 1, entry.movie)
            }
        }
        return counts.values.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            if $0.company.name != $1.company.name { return $0.company.name < $1.company.name }
            return $0.company.key < $1.company.key
        }
    }
    private func load(_ routes: [CatalogRoute], session: UUID) async {
        guard !Task.isCancelled, store.sessionRevision == session else { return }
        var results: [CatalogRoute: TitleExtras] = [:]
        var seen = Set<CatalogRoute>()
        let unique = routes.filter { seen.insert($0).inserted }
        for route in unique { results[route] = TitleExtrasCache.cached(route) }
        rows = Self.ranked(routes, extras: results)
        loaded = false
        failed = false
        // load() returns fresh hits immediately and revalidates expired entries.
        // Give uncached titles the first slots and limit parallel requests to four.
        let queue = unique.filter { results[$0] == nil } + unique.filter { results[$0] != nil }
        let diary = store
        await withTaskGroup(of: (CatalogRoute, TitleExtras?).self) { group in
            var remaining = queue.makeIterator()
            for _ in 0..<4 {
                guard let route = remaining.next() else { break }
                group.addTask { (route, try? await TitleExtrasCache.load(store: diary, route: route)) }
            }
            var completed = 0
            for await (route, value) in group {
                guard !Task.isCancelled, diary.sessionRevision == session else { group.cancelAll(); return }
                if let value { results[route] = value } else { failed = true }
                completed += 1
                if rows.isEmpty || completed.isMultiple(of: 8) { rows = Self.ranked(routes, extras: results) }
                if let next = remaining.next() {
                    group.addTask { (next, try? await TitleExtrasCache.load(store: diary, route: next)) }
                }
            }
        }
        guard !Task.isCancelled, diary.sessionRevision == session else { return }
        rows = Self.ranked(routes, extras: results)
        loaded = true
    }
}
