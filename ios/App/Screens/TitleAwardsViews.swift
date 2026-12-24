import SwiftUI
import TwilDiaryCore

/// The title page's awards: each ceremony with how many it won and how many more it was
/// nominated for, the most decorated first, and See all for the whole history.
struct TitleAwardsSection: View {
    let route: CatalogRoute
    let title: String
    let imdbID: String?
    @Environment(DiaryStore.self) private var store
    @State private var rows: [TitleAwardsPage.CeremonyCount]
    /// Whether this title's awards have been read (this visit or an earlier one this session).
    @State private var checked: Bool
    /// The rows read before, per title: coming back to a title shows them at once.
    private static var kept: [String: [TitleAwardsPage.CeremonyCount]] = [:]
    private var key: String { String(describing: route) + "|" + (imdbID ?? "") }
    init(route: CatalogRoute, title: String, imdbID: String?) {
        self.route = route; self.title = title; self.imdbID = imdbID
        let saved = Self.kept[String(describing: route) + "|" + (imdbID ?? "")]
        _rows = State(initialValue: saved ?? []); _checked = State(initialValue: saved != nil)
    }

    var body: some View {
        let destination = ShowPageRoute.titleAwards(route, title: title, imdbID: imdbID)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text("Awards and nominations").font(.app(size: 22, weight: .bold)).tracking(-0.22).foregroundStyle(HomeStyle.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                // The round chevron every section uses for "see all".
                SectionMoreLink(label: "See all awards and nominations", value: destination, identifier: "title-awards-all")
            }
            if rows.isEmpty && !checked {
                // While they're read: three rows' room in the card's shape, so the card doesn't push
                // the page down when the ceremonies arrive.
                VStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { index in
                        if index > 0 { Divider().padding(.leading, 44) }
                        HStack(spacing: 8) {
                            Capsule().fill(Color(uiColor: .systemFill)).frame(width: index == 1 ? 150 : 190, height: 10)
                            Spacer(minLength: 8)
                        }.padding(.horizontal, 14).frame(minHeight: 44)
                    }
                }.background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                    .accessibilityElement(children: .ignore).accessibilityLabel("Loading awards")
            } else if rows.isEmpty {
                NavigationLink(value: destination) {
                    Label("View award history", systemImage: "trophy").font(.app(size: 17)).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.prefix(5).enumerated()), id: \.element.ceremony) { index, row in
                        if index > 0 { Divider().padding(.leading, 44) }
                        NavigationLink(value: ShowPageRoute.titleAwards(route, title: title, imdbID: imdbID, ceremony: row.ceremony)) {
                            HStack(spacing: 8) {
                                // The row's place, as the ranked lists elsewhere.
                                Text("\(index + 1).").font(.app(size: 17, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(index < 3 ? HomeStyle.chipText : HomeStyle.secondary)
                                    .frame(width: 24, alignment: .leading)
                                Text(row.ceremony).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                    .lineLimit(1).truncationMode(.tail)
                                Spacer(minLength: 8)
                                if row.wins > 0 { counter("trophy.fill", row.wins, tint: Color(themed: "#e7ca90")) }
                                if row.nominations > 0 { counter("medal", row.nominations, tint: .secondary) }
                            }
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(row.ceremony): \(row.wins) won, \(row.nominations) more nominations")
                        }.buttonStyle(.plain).accessibilityIdentifier("awards-ceremony-" + String(index))
                    }
                }
                .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
            }
        }
        .task(id: [String(describing: route), imdbID ?? ""]) {
            let movie = route.kind == .movie
            let local = (try? await TitleAwardHistory.shared.titleRecords(route)) ?? []
            guard !Task.isCancelled else { return }
            if !local.isEmpty && rows.isEmpty { rows = TitleAwardsPage.ceremonyCounts(AwardNames.merge(archive: local, people: [], movie: movie)) }
            let people = store.isPreview ? [] : ((try? await TitleAwardHistory.shared.peopleRecords(route, imdbID: imdbID)) ?? [])
            guard !Task.isCancelled else { return }
            rows = TitleAwardsPage.ceremonyCounts(AwardNames.merge(archive: local, people: people, movie: movie))
            checked = true
            if Self.kept.count >= 40 { Self.kept.removeAll() }
            Self.kept[key] = rows
        }
    }
}

/// A small counter: the icon and the number in a soft capsule.
private func counter(_ symbol: String, _ count: Int, tint: Color) -> some View {
    HStack(spacing: 4) {
        Image(systemName: symbol).font(.app(size: 13, weight: .semibold)).foregroundStyle(tint)
        Text(count.formatted()).font(.app(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(HomeStyle.primary)
    }.padding(.horizontal, 9).frame(height: 28).background(tint.opacity(0.14), in: Capsule())
}

/// A count beside its icon: "🏆 2", "🎖 3".
private struct AwardCountStyle: LabelStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.app(size: 13, weight: .medium)).foregroundStyle(tint)
            configuration.title.font(.app(size: 15)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

extension TitleAwardsPage {
    struct CeremonyCount: Equatable {
        let ceremony: String
        let wins: Int
        let nominations: Int
    }
    /// The shelf and history both count an award once, even when shared.
    static func results(_ records: [TitleAwardRecord]) -> [TitleAwardRecord] {
        struct Key: Hashable { let edition: AwardEdition; let category: String }
        return Dictionary(grouping: records) { Key(edition: AwardEdition($0), category: $0.category) }
            .compactMap { key, credits in
                guard let first = credits.first else { return nil }
                let won = credits.contains(where: \.won)
                let people = Set(credits.filter { $0.won == won }.compactMap(\.recipient))
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                return TitleAwardRecord(year: first.year, ceremony: key.edition.ceremony, category: key.category,
                                        won: won, recipient: people.isEmpty ? nil : people.joined(separator: ", "))
            }
    }

    static func ceremonyCounts(_ records: [TitleAwardRecord]) -> [CeremonyCount] {
        ceremonies(results(records)).map {
            CeremonyCount(ceremony: $0.name, wins: $0.wins, nominations: $0.rows.count - $0.wins)
        }
    }
}

private struct AwardEdition: Hashable {
    let year: Int?
    let ceremony: String

    init(_ row: TitleAwardRecord) {
        year = row.year
        switch row.ceremony {
        case "Primetime Emmy Award", "Primetime Emmy Awards": ceremony = "Emmy Awards"
        case "Golden Globe Award", "Golden Globe Awards": ceremony = "Golden Globes"
        case "Academy Award": ceremony = "Academy Awards"
        default: ceremony = row.ceremony
        }
    }

    var heading: String { year.map { "\(ceremony) · \($0)" } ?? ceremony }
}

struct TitleAwardsPage: View {
    let route: CatalogRoute
    let title: String
    let imdbID: String?
    @Environment(DiaryStore.self) private var store
    @State private var records: [TitleAwardRecord] = []
    @State private var loading = true
    @State private var issue: String?
    @State private var attempt = 0
    @Environment(\.dynamicTypeSize) private var textSize
    var initialCeremony: String? = nil
    private enum Outcome { case all, wins, nominations }
    @State private var outcome = Outcome.all
    @State private var cover: String?

    /// One ceremony's awards on the page, most decorated ceremony first.
    private struct Ceremony: Identifiable {
        let name: String
        let rows: [TitleAwardRecord]
        var id: String { name }
        var wins: Int { rows.filter(\.won).count }
    }
    private static func ceremonies(_ rows: [TitleAwardRecord]) -> [Ceremony] {
        let short = ["Actor Awards": "SAG Awards", "Academy Awards": "Oscars"]
        return Dictionary(grouping: rows) { AwardEdition($0).ceremony }.map { name, rows in
            Ceremony(name: short[name] ?? name, rows: rows.sorted {
                if ($0.year ?? 0) != ($1.year ?? 0) { return ($0.year ?? 0) > ($1.year ?? 0) }
                if $0.won != $1.won { return $0.won }
                return $0.category.localizedStandardCompare($1.category) == .orderedAscending
            })
        }.sorted {
            if $0.wins != $1.wins { return $0.wins > $1.wins }
            if $0.rows.count != $1.rows.count { return $0.rows.count > $1.rows.count }
            return $0.name < $1.name
        }
    }
    private var filteredGroups: [Ceremony] {
        let results = Self.results(records).filter { outcome == .all || $0.won == (outcome == .wins) }
        var groups = Self.ceremonies(results)
        // Keep the selected ceremony first even when person credits arrive later.
        if let initialCeremony, let index = groups.firstIndex(where: { $0.name == initialCeremony }) {
            let selected = groups.remove(at: index)
            groups.insert(selected, at: 0)
        }
        return groups
    }
    private var savedArtwork: String? {
        store.libraryIdentity(CatalogItem(id: route.id, mediaType: route.kind, name: title)).flatMap { store.title($0) }.flatMap { $0.backdrop ?? $0.poster }
    }
    /// From your diary, else TMDB's picture of the title (a title you're previewing had none).
    private var artwork: String? { savedArtwork ?? cover ?? TitlePageCover.cached(route) }

    var body: some View {
        ExploreBrowsePage(title: "Awards and nominations", symbol: "trophy.fill", subtitle: title, artwork: artwork) {
            LazyVStack(alignment: .leading, spacing: 16) {
                if !records.isEmpty {
                    let counts = Self.ceremonyCounts(records)
                    HStack(spacing: 10) {
                        summaryChip("trophy.fill", counts.map(\.wins).reduce(0, +), "win", "wins", tint: Color(themed: "#e7ca90"))
                        summaryChip("medal", counts.map(\.nominations).reduce(0, +), "nomination", "nominations", tint: .secondary)
                        Spacer(minLength: 0)
                    }
                    NativeSegmentedControl(segments: [
                        NativeSegment(value: Outcome.all, title: "All", id: "awards-filter-all"),
                        NativeSegment(value: Outcome.wins, title: "Wins", id: "awards-filter-wins"),
                        NativeSegment(value: Outcome.nominations, title: "Nominations", id: "awards-filter-nominations")
                    ], selection: $outcome)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Award results")
                    let groups = filteredGroups
                    ForEach(groups) { ceremony in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(ceremony.name).font(.app(size: 20, weight: .bold)).foregroundStyle(HomeStyle.primary).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: 8)
                                // Wins and the other nominations, each with its own icon (as the title page's card).
                                if ceremony.wins > 0 { counter("trophy.fill", ceremony.wins, tint: Color(themed: "#e7ca90")) }
                                if ceremony.rows.count > ceremony.wins { counter("medal", ceremony.rows.count - ceremony.wins, tint: .secondary) }
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(ceremony.rows.enumerated()), id: \.element) { index, row in
                                    if index > 0 { Divider().padding(.horizontal, 12) }
                                    result(row)
                                }
                            }
                            .background(HomeStyle.card, in: RoundedRectangle(cornerRadius: 16))
                            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                        }
                    }
                    if groups.isEmpty && !loading {
                        Text(outcome == .wins ? "No wins" : "No nominations").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if loading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading award credits…").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let issue {
                    if records.isEmpty { RetryNotice(message: issue) { attempt += 1 } }
                    else {
                        // Some awards are here: a quiet line, not a card in the middle of them.
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                            Text("Some people's awards didn't load.").foregroundStyle(.secondary)
                            Button("Try again") { attempt += 1 }.fontWeight(.semibold)
                        }.font(.footnote).accessibilityElement(children: .combine)
                    }
                }
                if !loading && records.isEmpty && issue == nil {
                    ContentUnavailableView("No award records", systemImage: "trophy")
                }
                if !records.isEmpty {
                    Text("TMDB Awards · Wikidata")
                        .font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
        }
        .task(id: attempt) { await load() }
        .task(id: route) { if savedArtwork == nil { cover = await TitlePageCover.load(route, store: store) } }
    }

    private func summaryChip(_ symbol: String, _ count: Int, _ singular: String, _ plural: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.app(size: 14, weight: .semibold)).foregroundStyle(tint)
            Text(count.formatted()).font(.app(size: 17, weight: .bold)).monospacedDigit().foregroundStyle(HomeStyle.primary)
            Text(count == 1 ? singular : plural).font(.app(size: 15)).foregroundStyle(.secondary)
        }.padding(.horizontal, 12).frame(height: 38).background(HomeStyle.card, in: Capsule())
            .overlay(Capsule().strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
            .accessibilityElement(children: .combine)
    }

    /// One award: its year, the category and who it went to, and a trophy (won) or medal.
    private func result(_ row: TitleAwardRecord) -> some View {
        let year = Text(row.year.map(String.init) ?? "—").font(.app(size: 15, weight: .semibold))
            .monospacedDigit().foregroundStyle(.secondary).fixedSize()
        let outcome = Image(systemName: row.won ? "trophy.fill" : "medal").font(.app(size: 17, weight: .semibold))
            .foregroundStyle(row.won ? Color(themed: "#e7ca90") : Color.secondary)
        let details = VStack(alignment: .leading, spacing: 3) {
            Text(row.category).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            if let recipient = row.recipient { Text(recipient).font(.app(size: 15)).foregroundStyle(HomeStyle.secondary) }
        }.fixedSize(horizontal: false, vertical: true)
        return Group {
            if textSize >= .xxxLarge {
                VStack(alignment: .leading, spacing: 6) {
                    HStack { year; Spacer(); outcome }
                    details
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    year
                    details
                    Spacer(minLength: 4)
                    outcome
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([row.year.map(String.init), row.category, row.recipient, row.won ? "won" : "nominated"].compactMap { $0 }.joined(separator: ", "))
    }

    private func load() async {
        loading = true; issue = nil
        var local: [TitleAwardRecord] = []
        var failures: [String] = []
        do { local = try await TitleAwardHistory.shared.titleRecords(route) }
        catch { failures.append("Title awards couldn’t be loaded.") }
        guard !Task.isCancelled else { return }
        let movie = route.kind == .movie
        if records.isEmpty { records = Self.sortedRecords(AwardNames.merge(archive: local, people: [], movie: movie)) }
        var people: [TitleAwardRecord] = []
        if !store.isPreview {
            do { people = try await TitleAwardHistory.shared.peopleRecords(route, imdbID: imdbID) }
            catch { failures.append("Individual award credits couldn’t be loaded.") }
        }
        guard !Task.isCancelled else { return }
        records = Self.sortedRecords(AwardNames.merge(archive: local, people: people, movie: movie))
        issue = failures.isEmpty ? nil : failures.joined(separator: " ")
        loading = false
    }

    static func sortedRecords(_ input: [TitleAwardRecord]) -> [TitleAwardRecord] {
        // A winner is often also listed as a nominee for the same award and recipient.
        var seen = Set<TitleAwardRecord>()
        // Suppress a work-only row when its exact result is explained by named credits.
        func key(_ row: TitleAwardRecord, includeOutcome: Bool, includeRecipient: Bool) -> TitleAwardRecord {
            .init(year: row.year, ceremony: AwardEdition(row).ceremony, category: row.category,
                  won: includeOutcome && row.won, recipient: includeRecipient ? row.recipient : nil)
        }
        let credited = Set(input.filter { $0.year != nil && $0.recipient != nil }
            .map { key($0, includeOutcome: true, includeRecipient: false) })
        return input.sorted {
            if $0.won != $1.won { return $0.won }
            if $0.category != $1.category { return $0.category.localizedStandardCompare($1.category) == .orderedAscending }
            return ($0.recipient ?? "").localizedStandardCompare($1.recipient ?? "") == .orderedAscending
        }.filter {
            guard $0.recipient != nil || !credited.contains(key($0, includeOutcome: true, includeRecipient: false)) else {
                return false
            }
            return seen.insert(key($0, includeOutcome: false, includeRecipient: true)).inserted
        }
    }
}
