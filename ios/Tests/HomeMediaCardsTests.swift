import XCTest
import SwiftUI
import UIKit
import TwilDiaryCore
@testable import TwilDiary

final class HomeMediaCardsTests: XCTestCase {
    private let now = DiaryDate.parse("2026-10-23T12:00:00Z")!

    private struct PosterFixture: View {
        @Namespace private var tile
        let capture: (Namespace.ID) -> Void

        var body: some View {
            let _ = capture(tile)
            Color.clear.frame(width: 1, height: 1)
        }
    }

    @MainActor private func sourceID() throws -> Namespace.ID {
        var result: Namespace.ID?
        let host = UIHostingController(rootView: PosterFixture { result = $0 })
        _ = host.sizeThatFits(in: CGSize(width: 44, height: 44))
        return try XCTUnwrap(result)
    }

    // MARK: Explore, Canvas and Cines

    /// Their pictures come from the diary, are others each day, and never leave a button empty for long.
    @MainActor func testTheThreeButtonsPictures() throws {
        func title(_ id: Int, poster: Bool = true, wide: Bool = true) throws -> MediaTitle {
            var object: [String: Any] = ["id": "t\(id)", "name": "T\(id)", "category": "movie", "overview": "", "genres": [], "status": "planned", "favorite": false, "notes": ""]
            if poster { object["poster"] = "/p\(id).jpg" }; if wide { object["backdrop"] = "/b\(id).jpg" }
            return try JSONDecoder().decode(MediaTitle.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let titles = try (1...30).map { try title($0) }, trailers = (1...6).map { "/trailer\($0).jpg" }
        let first = ShortcutPictures.make(titles, planned: [titles[4], titles[9]], trailers: trailers, day: "2026-12-25")
        XCTAssertEqual(first.explore, ["/b5.jpg"], "the title at the top of Explore")
        XCTAssertEqual(Set(first.canvas).count, 3); XCTAssertTrue(first.canvas.allSatisfy { $0.hasPrefix("/p") })
        XCTAssertEqual(first.cines.count, 1); XCTAssertTrue(trailers.contains(first.cines[0]))
        XCTAssertEqual(first, ShortcutPictures.make(titles, planned: [titles[4], titles[9]], trailers: trailers, day: "2026-12-25"), "the same all day")
        let days = (1...9).map { ShortcutPictures.make(titles, planned: [], trailers: trailers, day: "2026-12-0\($0)") }
        XCTAssertGreaterThan(Set(days.map(\.explore)).count, 4); XCTAssertGreaterThan(Set(days.map(\.canvas)).count, 6); XCTAssertGreaterThan(Set(days.map(\.cines)).count, 2)
        // Today's pick has no wide picture: the next one's.
        XCTAssertEqual(ShortcutPictures.make(titles, planned: [try title(40, wide: false), titles[2]], trailers: [], day: "a").explore, ["/b3.jpg"])
        // Cines not opened yet: a title of yours, not Explore's.
        let fresh = ShortcutPictures.make(titles, planned: [], trailers: [], day: "a")
        XCTAssertEqual(fresh.cines.count, 1); XCTAssertNotEqual(fresh.cines, fresh.explore)
        XCTAssertEqual(ShortcutPictures.make([], planned: [], trailers: [], day: "a"), ShortcutPictures(), "an empty diary has none")
        // The rest of Explore's cover changes from day to day too: the same seven came every day.
        var workspace = Workspace(); workspace.titles = titles
        let covers = (1...9).map { ExploreContent.heroPicks(workspace, day: "2026-12-0\($0)").dropFirst().map(\.id) }
        XCTAssertGreaterThan(Set(covers).count, 7); XCTAssertGreaterThan(Set(covers.flatMap { $0 }).count, 20, "most titles get their turn")
        // Cines remembers a few, one a title, and forgets a hidden one.
        var lines: [String] = []
        for n in 1...20 { lines = CinesMemory.adding("/a\(n)|x.jpg", of: "tv:\(n)", to: lines) }
        XCTAssertEqual(lines.count, 12); XCTAssertEqual(lines.last, "tv:20|/a20|x.jpg")
        XCTAssertEqual(CinesMemory.adding("/new.jpg", of: "tv:15", to: lines).filter { $0.hasPrefix("tv:15|") }, ["tv:15|/new.jpg"])
    }

    /// A poster opens its title inside its tab, so the tab bar stays and each tab keeps its place.
    @MainActor func testAPosterOpensInsideItsTab() throws {
        let router = AppRouter()
        router.selectedTab = .home
        router.paths[.home] = NavigationPath([AppDestination.explore])
        let source = try sourceID(), first = PosterOpening(destination: .saved("first"), source: source)
        router.openFromPoster("first", source: source)
        XCTAssertEqual(router.paths[.home], { var path = NavigationPath([AppDestination.explore]); path.append(first); return path }())
        router.openFromPoster("first", source: source)
        XCTAssertEqual(router.paths[.home]?.count, 2, "a second tap on the way in isn't another page")
        router.openFromPoster(SavedTitleRoute(id: "second", season: 2), source: try sourceID())
        XCTAssertEqual(router.paths[.home]?.count, 3)
        // Another tab and back: still there.
        router.selectedTab = .library; XCTAssertNil(router.paths[.library]); router.selectedTab = .home
        XCTAssertEqual(router.paths[.home]?.count, 3)
        XCTAssertTrue(router.goBack()); XCTAssertTrue(router.goBack())
        XCTAssertEqual(router.paths[.home], NavigationPath([AppDestination.explore]))
        router.select(.home); XCTAssertEqual(router.paths[.home]?.isEmpty, true); XCTAssertFalse(router.goBack())
    }

    /// A title added from its page is that page, and goes back into the same poster.
    @MainActor func testAnAddedTitleKeepsItsPoster() throws {
        let router = AppRouter()
        router.selectedTab = .search
        let source = try sourceID()
        router.openFromPoster(CatalogRoute(kind: .movie, id: 25), source: source)
        router.replaceTitle("imported", tab: .search)
        XCTAssertEqual(router.paths[.search], NavigationPath([PosterOpening(destination: .saved("imported"), source: source)]))
        // One further in, opened another way, is replaced as it was.
        router.push(CatalogRoute(kind: .movie, id: 26), tab: .search)
        router.replaceTitle("other", tab: .search)
        XCTAssertEqual(router.paths[.search], { var path = NavigationPath([PosterOpening(destination: .saved("imported"), source: source)]); path.append("other"); return path }())
    }

    @MainActor func testPhotoPullDistinguishesPagingZoomAndDismissal() {
        XCTAssertFalse(PhotoMotion.canBegin(zoom: 2, minimum: 1, velocity: CGPoint(x: 0, y: 200)))
        XCTAssertFalse(PhotoMotion.canBegin(zoom: 1, minimum: 1, velocity: CGPoint(x: 200, y: 100)))
        XCTAssertTrue(PhotoMotion.canBegin(zoom: 1, minimum: 1, velocity: CGPoint(x: 20, y: 120)))
        XCTAssertFalse(PhotoMotion.shouldClose(distance: 50, velocity: 200))
        XCTAssertTrue(PhotoMotion.shouldClose(distance: 120, velocity: 100))
        XCTAssertTrue(PhotoMotion.shouldClose(distance: 20, velocity: 950))
    }

    @MainActor func testShelfNamesUseOneLineAtEveryWidth() {
        for width: CGFloat in [105, 120, 132, 155] {
            func height(_ title: String, _ size: DynamicTypeSize) -> CGFloat {
                let label = Text(title).font(.subheadline.weight(.semibold)).shelfNameLines()
                    .environment(\.dynamicTypeSize, size)
                return UIHostingController(rootView: label)
                    .sizeThatFits(in: CGSize(width: width, height: 1_000)).height
            }
            let short = height("Coraline", .large)
            let wrapped = height("Tinker Bell and the Lost Treasure", .large)
            XCTAssertEqual(short, wrapped, accuracy: 0.5)
            let reference = UIHostingController(rootView: Text("Coraline").font(.subheadline.weight(.semibold)).lineLimit(1).environment(\.dynamicTypeSize, .large))
            XCTAssertEqual(short, reference.sizeThatFits(in: CGSize(width: width, height: 1000)).height, accuracy: 0.5)
            XCTAssertGreaterThan(height("Tinker Bell and the Lost Treasure", .accessibility3), short)
        }
    }

    @MainActor func testWatchedCardFooterFitsGridCellsWithoutExtraEmptyHeight() throws {
        for unknown in [false, true] {
            let entry = try XCTUnwrap(HistoryQuery().entries(in: historyFixture(unknown: unknown)).first)
            let model = HomeEpisodeCardModel(history: entry)
            for width: CGFloat in [146, 164, 200] {
                let home = UIHostingController(rootView: WatchActivityCard(model: model))
                let history = UIHostingController(rootView: HistoryRow(entry: entry, grid: true))
                let proposal = CGSize(width: width, height: 1000)
                let homeSize = home.sizeThatFits(in: proposal)
                let historySize = history.sizeThatFits(in: proposal)
                XCTAssertEqual(homeSize.width, width, accuracy: 1)
                XCTAssertGreaterThan(homeSize.height, 170)
                XCTAssertLessThan(homeSize.height, 215, "No fixed 100-point footer or tall portrait in either watched grid")
                XCTAssertEqual(historySize.width, homeSize.width, accuracy: 1)
                XCTAssertEqual(historySize.height, homeSize.height, accuracy: 1)
            }
        }
    }

    func testUpcomingKeepsTheLinkedEpisodeAndUsesTitleArtworkWithoutSpoilerStills() throws {
        let item = try XCTUnwrap(HomeOverview(workspace: PreviewData.upcomingWorkspace, now: now).upcoming.first { $0.title.id == "again" })
        let model = HomeEpisodeCardModel(upcoming: item)
        XCTAssertEqual(model.id, item.id)
        XCTAssertEqual(model.episode, "S2 · E1")
        XCTAssertEqual(model.artwork, item.title.backdrop ?? item.title.poster)
        XCTAssertEqual(model.date, item.date)
        XCTAssertEqual(model.status, "Tomorrow")
        XCTAssertTrue(model.isUpcoming)
        XCTAssertFalse(model.isRewatch)
        XCTAssertTrue(model.accessibilityLabel.contains("Tomorrow"))
    }
    func testUpcomingStatusFollowsTheOverviewLocalDayWithoutGuessingDates() throws {
        let snapshot = PreviewData.upcomingWorkspace
        let date = try XCTUnwrap(DiaryDate.parse("2026-10-24T12:00:00Z"))
        let today = try XCTUnwrap(HomeOverview(workspace: snapshot, now: date).upcoming.first { $0.title.id == "again" })
        XCTAssertEqual(HomeEpisodeCardModel(upcoming: today).status, "Today")
        let earlier = try XCTUnwrap(HomeOverview(workspace: snapshot, now: now.addingTimeInterval(-86400)).upcoming.first { $0.title.id == "again" })
        XCTAssertEqual(HomeEpisodeCardModel(upcoming: earlier).status, "In 2 days")
    }
    func testHistoryPreservesSeparateEventIdentitiesOrderAndRewatchSemantics() throws {
        let snapshot = try historyFixture(unknown: false)
        let entries = HistoryQuery().entries(in: snapshot)
        XCTAssertEqual(entries.count, 2)
        let models = entries.map(HomeEpisodeCardModel.init(history:))
        XCTAssertEqual(models.map(\.id), entries.map(\.id))
        XCTAssertNotEqual(models[0].id, models[1].id)
        XCTAssertEqual(models[0].name, models[1].name)
        XCTAssertTrue(models.allSatisfy { $0.isRewatch && !$0.isUpcoming && $0.status == "Rewatched" })
        XCTAssertTrue(models.allSatisfy { $0.accessibilityLabel.contains("Rewatched") })
        XCTAssertEqual(models[0].date, DiaryDate.parse(entries[0].event.watchedAt))
    }
    func testUnknownWatchDateStaysUnknownInsteadOfUsingRecordedAt() throws {
        let entry = try XCTUnwrap(HistoryQuery(unknownOnly: true).entries(in: historyFixture(unknown: true)).first)
        let model = HomeEpisodeCardModel(history: entry)
        XCTAssertNotNil(DiaryDate.parse(entry.event.recordedAt))
        XCTAssertNil(model.date)
        XCTAssertEqual(model.dateLabel, "Watch date unknown")
        XCTAssertTrue(model.accessibilityLabel.contains("Watch date unknown"))
    }
    private func historyFixture(unknown: Bool) throws -> Workspace {
        let snapshot = PreviewData.workspace
        let template = try XCTUnwrap(snapshot.events.first)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        let source = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(template)) as? [String: Any])
        object["events"] = (0..<2).map { index in
            var row = source
            row["id"] = "home-history-\(index)"; row["operationId"] = "home-operation-\(index)"; row["revokedAt"] = NSNull()
            row["watchedAt"] = unknown ? NSNull() : "2026-10-\(22 - index)T12:00:00Z" as Any
            return row
        }
        return try JSONDecoder().decode(Workspace.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
