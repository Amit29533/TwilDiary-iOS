#if DEBUG
import Foundation
import TwilDiaryCore

/// `--ui-trackers`: the five trackers as if signed in, for the screen tests: made-up accounts, one that
/// matches the diary, others with differences, edits waiting and edits refused. Nothing is read or sent.
@MainActor enum TrackerSamples {
    static func sign(_ store: DiaryStore) {
        let day = Date.now.addingTimeInterval(-7_300).ISO8601Format()
        func config(_ provider: SyncProviderKind, _ name: String, enabled: Bool = true) -> ExternalProviderConfig {
            ExternalProviderConfig(provider: provider, enabled: enabled, clientId: "sample", accessToken: "sample", username: name, lastSyncedAt: day, refreshToken: "sample",
                                   tokenExpiresAt: Date.now.addingTimeInterval(90 * 86_400).ISO8601Format(), connection: .signIn)
        }
        store.updateProviderConfig(config(.trakt, "sam-watches"))
        store.updateProviderConfig(config(.mdblist, "sam"))
        // A long name, and not sending.
        store.updateProviderConfig(config(.wetrakr, "sam.the.very.long.username.of.wetrakr", enabled: false))
        store.updateProviderConfig(config(.simkl, "Sam W"))

        TraktDirectStore.shared.sample(library(1_222, ratings: 63), report(1_222, .init()))
        TrackerPreviewStore.shared.sample(.mdblist, library(1_218, ratings: 60), report(1_218, .init()))
        var differs = TraktComparison()
        differs.onlyInDiary = (1...30).map { .init(title: "Frieren: Beyond Journey’s End", detail: "Season 1, episode \($0), watched 12 Oct 2026") }
        differs.onlyOnTrakt = [.init(title: "Severance", detail: "Season 2, episode 1, watched 3 Oct 2026")]
        differs.ratingDifferences = [.init(title: "A Deliberately Very Long Title That Must Truncate Somewhere", detail: "Diary 10, WeTrakr 9")]
        differs.unmatchedTraktTitles = 2
        // What WeTrakr lacks of the preview diary, as a real read would plan it.
        let plan = TraktWritePlan.make(library: TraktLibrary(), workspace: PreviewData.designWorkspace, tracker: .wetrakr)
        TrackerPreviewStore.shared.sample(.wetrakr, library(1_190, ratings: 58), report(1_189, differs), plan: plan)
        var few = TraktComparison()
        few.ratingDifferences = [.init(title: "Call of the Night", detail: "Diary 10, Simkl 9")]
        few.plannedDifferences = [.init(title: "Witch Hat Atelier", detail: "Planned in the diary, not on Simkl")]
        TrackerPreviewStore.shared.sample(.simkl, library(1_201, ratings: 61), report(1_201, few))

        SimklAccount.shared.sample(store)
        SimklMirror.shared.sample(waiting: (1...3).map { SimklJob(kind: .watch, tmdb: 209_867, movie: false, anime: true, name: "Frieren", season: 1, number: $0) },
                                  notKept: [SimklNotKept(label: "Pseudo Harem S1 E12", reason: "Simkl has no entry with this episode.", at: .now, reply: "{\"not_found\":{\"shows\":[{\"title\":\"Pseudo Harem\"}]}}")],
                                  filed: [SimklNotKept(label: "Made in Abyss: Dawn of the Deep Soul", reason: "Simkl filed this film as a show.", at: .now)])

        AniListSyncAccount.shared.sample("sam")
        var anime = AniListPlan.Comparison(); anime.matching = 211
        anime.different = [.init(key: "tv:209867", mediaId: 1, title: "Sousou no Frieren", detail: "Diary 12 of 28 watched, AniList 11 of 28")]
        anime.onlyOnAniList = [.init(key: nil, mediaId: 2, title: "Oh My Ghost", detail: "Completed on AniList")]
        AniListSync.shared.sample(anime, .init(seconds: 2.4, requests: 3, entries: 214, byStatus: ["COMPLETED": 151, "CURRENT": 12, "PLANNING": 41, "PAUSED": 6, "DROPPED": 4]),
                                  notKept: [.init(key: "tv:1", label: "The Mentalist", reason: "AniList has no entry for this title.", at: .now)])
    }
    private static func report(_ matching: Int, _ comparison: TraktComparison) -> TraktDirectStore.Report {
        var all = comparison; all.matchingPlays = matching
        return .init(seconds: 1.4, requests: 3, fetched: [], unavailable: [], skipped: 0, comparison: all)
    }
    private static func library(_ plays: Int, ratings: Int) -> TraktLibrary {
        let title = TraktTitleRef(kind: .show, traktId: nil, tmdbId: 209_867, name: "Frieren")
        return TraktLibrary(plays: (1...plays).map { TraktPlay(historyId: Int64($0), title: title, season: 1, episode: $0, watchedAt: nil) },
                            ratings: (1...ratings).map { _ in TraktRating(title: title, rating: 9, ratedAt: nil) }, watchlist: (1...14).map { _ in TraktListed(title: title, listedAt: nil) },
                            fetchedAt: Date.now.addingTimeInterval(-1_500).ISO8601Format())
    }
}
#endif
