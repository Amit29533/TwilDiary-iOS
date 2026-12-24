import SwiftUI
import TwilDiaryCore

/// The existing ranking projection, kept separate from its shelf/list layout.
struct RankedRow: Identifiable, Hashable {
    let id: Int
    let name: String
    let detail: String?
    let image: String?
    let number: Int
    let count: String
    let extra: String?
}

enum RankedProfileDestination: Hashable {
    case cast(Int)
    case character(Int)
    case voice(VoiceActorRoute)
}

struct RankedPerson: Identifiable, Hashable {
    let row: RankedRow
    let destination: RankedProfileDestination
    var id: Int { row.id }

    static func diary(_ row: RankedRow, voice: Bool, staffID: Int? = nil) -> Self {
        Self(row: row, destination: voice
             ? .voice(VoiceActorRoute(id: staffID, name: row.name, tmdbID: row.id, watchedCount: row.number)) : .cast(row.id))
    }
    static func aniList(_ row: RankedRow, voice: Bool) -> Self {
        Self(row: row, destination: voice
             ? .voice(VoiceActorRoute(id: row.id, name: row.name, watchedCount: row.number)) : .character(row.id))
    }
}

/// Carry the confirmed snapshot and provider identities into View all. Opening
/// the complete list never repeats the server ranking or AniList name lookup.
struct PeopleRankingRoute: Hashable {
    let category: String
    let identifier: String
    let people: [RankedPerson]
    var status: String? = nil
    /// "AniList" when the ranking comes from your AniList profile (shown as a pill).
    var source: String? = nil
}

/// The heart on a person's card: outlined until hearted, then filled lilac. Tapping adds or removes
/// them from Favourites at once.
struct FavouriteHeartButton: View {
    let kind: Favourite.Kind
    let ref: Int
    let name: String
    let image: String?
    let subtitle: String?
    var size: CGFloat = 34
    var tinted = false
    @Environment(DiaryStore.self) private var store
    @State private var feedback = 0
    var body: some View {
        let saved = FavouritesStore.shared.contains(kind, ref)
        Button {
            FavouritesStore.shared.toggle(kind, ref: ref, name: name, image: image, subtitle: subtitle, store: store)
            feedback += 1
        } label: {
            Image(systemName: saved ? "heart.fill" : "heart").contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: saved).font(.app(size: size * 0.46, weight: .semibold))
                .foregroundStyle(saved ? HomeStyle.chipText : .white)
                .frame(width: size, height: size)
                .background(tinted ? AnyShapeStyle(HomeStyle.chip) : AnyShapeStyle(Color.black.opacity(0.55)), in: Circle())
                .frame(width: max(44, size), height: max(44, size)).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(saved ? "Remove " + name + " from favourites" : "Add " + name + " to favourites")
            .accessibilityValue(saved ? "Saved" : "Not saved").haptic(.selection, trigger: feedback)
    }
}

extension RankedPerson {
    /// What a heart on this person saves: cast by TMDB id, characters and voice actors by AniList id.
    var favourite: (kind: Favourite.Kind, ref: Int)? {
        switch destination {
        case .cast(let id): (.cast, id)
        case .character(let id): (.character, id)
        case .voice(let route): route.id.map { (.voice, $0) }
        }
    }
}

struct MostWatchedSection<Content: View>: View {
    var heading: String? = "Most watched"
    var user: String? = nil
    var ranking: PeopleRankingRoute? = nil
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if heading != nil || !(ranking?.people.isEmpty ?? true) {
            HStack(spacing: 8) {
                if let heading {
                    Text(heading).font(.app(size: 24, weight: .bold)).tracking(-0.4).foregroundStyle(HomeStyle.primary).lineLimit(1)
                        .accessibilityValue(ranking?.status ?? "").accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 4)
                if let ranking, !ranking.people.isEmpty {
                    SectionMoreLink(label: "View all \(ranking.people.count)", value: ranking, identifier: ranking.identifier + "-more")
                }
            }
            }
            content
        }
    }
}

/// A diary ranking can arrive before AniList resolves the staff identity.
/// Never save a TMDB person ID as an AniList favourite.
private struct VoiceFavouriteLookup: View {
    let row: RankedRow
    @Environment(DiaryStore.self) private var store
    @State private var checking = false
    @State private var unavailable = false
    @State private var match: AniPerson?
    var body: some View {
        if let match {
            FavouriteHeartButton(kind: .voice, ref: match.id, name: row.name, image: row.image, subtitle: row.detail)
        } else {
            Button { checking = true } label: {
                Group {
                    if checking { ProgressView().tint(.white) }
                    else { Image(systemName: "heart").font(.app(size: 16, weight: .semibold)) }
                }.foregroundStyle(.white).frame(width: 34, height: 34)
                    .background(.black.opacity(0.55), in: Circle()).frame(width: 44, height: 44)
            }.buttonStyle(.plain).disabled(checking)
                .accessibilityLabel("Find " + row.name + " on AniList for favourites")
                .task(id: checking) {
                    guard checking else { return }
                    defer { checking = false }
                    #if DEBUG
                    if store.isPreview { unavailable = true; return }
                    #endif
                    let found = await AniListClient.shared.staff(named: [row.name])
                    guard !Task.isCancelled else { return }
                    guard let actor = found[row.name] else { unavailable = true; return }
                    match = actor
                    if !FavouritesStore.shared.contains(.voice, actor.id) {
                        FavouritesStore.shared.toggle(.voice, ref: actor.id, name: row.name, image: row.image, subtitle: row.detail, store: store)
                    }
                }
                .alert("Couldn’t match this voice actor on AniList", isPresented: $unavailable) {
                    Button("OK", role: .cancel) {}
                } message: { Text("Try again later or open their profile to check their details.") }
        }
    }
}

struct MostWatchedShelf: View {
    let ranking: PeopleRankingRoute
    /// Large round photos with name and count, side by side, then a round See all (Statistics, 24 Dec 2026).
    var round = false
    var body: some View {
        if round { roundRow } else { shelf }
    }
    private var roundRow: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(ranking.people.prefix(8))) { person in
                    RankedPersonLink(person: person, identifier: ranking.identifier) {
                        VStack(spacing: 3) {
                            Artwork(path: person.row.image, title: person.row.name, alignment: .top).frame(width: Self.face, height: Self.face).clipShape(Circle())
                                .overlay(Circle().strokeBorder(HomeStyle.outline(0.1))).padding(.bottom, 4)
                            Text(person.row.name).font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.primary)
                                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
                            Text(person.row.count).font(.app(size: 12.5)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
                        }.frame(width: Self.face + 6).contentShape(Rectangle()).accessibilityElement(children: .combine)
                    }
                }
                NavigationLink(value: ranking) {
                    VStack(spacing: 7) {
                        Image(systemName: "arrow.right").font(.app(size: 20, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                            .frame(width: Self.face, height: Self.face).background(HomeStyle.round, in: Circle())
                            .overlay(Circle().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
                        Text("See all").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                    }.frame(width: Self.face + 6).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("See all \(ranking.people.count)").accessibilityIdentifier(ranking.identifier + "-more")
            }.padding(.horizontal, 18)
        }.scrollIndicators(.hidden).padding(.horizontal, -18)
    }
    private static let face: CGFloat = 78
    private var shelf: some View {
        return ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(Array(ranking.people.enumerated()), id: \.element.id) { index, person in
                    RankedPersonLink(person: person, identifier: ranking.identifier) {
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear.aspectRatio(0.83, contentMode: .fit)
                                .overlay { Artwork(path: person.row.image, title: person.row.name, personPlaceholder: true, alignment: .top) }
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(HomeStyle.outline(0.08)))
                                .overlay(alignment: .topLeading) {
                                    Text("#\(index + 1)").font(.app(size: 12, weight: .bold)).monospacedDigit()
                                        .foregroundStyle(ThemeStore.current.accentInk).padding(.horizontal, 8).frame(height: 24)
                                        .background(LinearGradient(colors: [ThemeStore.current.accentTop, ThemeStore.current.accentBottom], startPoint: .top, endPoint: .bottom), in: Capsule())
                                        .padding(8)
                                }
                                .padding(.bottom, 6)
                            Text(person.row.name).font(.app(size: 16, weight: .bold)).foregroundStyle(HomeStyle.primary)
                                .shelfNameLines()
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.row.count)
                                // Keep the next section fixed across tabs. Only voice actors
                                // have a second statistic, separate from the one-line name.
                                if let extra = person.row.extra { Text(extra) }
                                else { Text(" ").accessibilityHidden(true) }
                            }.font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }.multilineTextAlignment(.leading).contentShape(Rectangle())
                            .accessibilityElement(children: .combine)
                    }
                    .overlay(alignment: .topTrailing) {
                        if let saved = person.favourite {
                            FavouriteHeartButton(kind: saved.kind, ref: saved.ref, name: person.row.name, image: person.row.image, subtitle: person.row.detail)
                                .padding(1)
                        } else if case .voice = person.destination {
                            VoiceFavouriteLookup(row: person.row).padding(1)
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in min(150, max(100, (width - 36) / 2.85)) }
                }
            }.scrollTargetLayout()
        }.scrollTargetBehavior(.viewAligned).scrollIndicators(.hidden)
            .accessibilityIdentifier(ranking.identifier + "-shelf")
    }
}

private struct RankedPersonLink<Label: View>: View {
    let person: RankedPerson
    let identifier: String
    @ViewBuilder let label: Label
    var body: some View {
        Group {
            switch person.destination {
            case .cast(let id): NavigationLink(value: PersonRoute(id: id)) { label }
            case .character(let id): NavigationLink(value: CharacterRoute(id: id)) { label }
            case .voice(let route): NavigationLink(value: route) { label }
            }
        }.buttonStyle(.plain).accessibilityIdentifier(identifier + "-" + String(person.id))
    }
}

struct PeopleRankingView: View {
    let route: PeopleRankingRoute
    var body: some View {
        EdgeToEdgeScroll(frosted: true) {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Text(route.category).font(.app(size: 34, weight: .bold)).tracking(-0.8).foregroundStyle(HomeStyle.primary)
                        .lineLimit(1).minimumScaleFactor(0.8).accessibilityIdentifier("people-ranking-category")
                }.padding(.bottom, 4)
                if let status = route.status { Text(status).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary) }
                ForEach(Array(route.people.enumerated()), id: \.element.id) { index, person in
                    RankedPersonLink(person: person, identifier: "ranking-" + route.identifier) {
                        HStack(alignment: .center, spacing: 14) {
                            Text(String(index + 1)).font(.app(size: 22, weight: .bold)).monospacedDigit()
                                .foregroundStyle(index < 3 ? HomeStyle.chipText : HomeStyle.secondary).frame(width: 30)
                            Artwork(path: person.row.image, title: person.row.name, alignment: .top).frame(width: 52, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(person.row.name).font(.app(size: 18, weight: .bold)).foregroundStyle(HomeStyle.primary).lineLimit(1).truncationMode(.tail)
                                if let detail = person.row.detail, !detail.isEmpty {
                                    Text(detail).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1).truncationMode(.tail)
                                }
                                Text([person.row.count, person.row.extra].compactMap { $0 }.joined(separator: " · "))
                                    .font(.app(size: 13, weight: .bold)).foregroundStyle(HomeStyle.chipText).lineLimit(1)
                                    .padding(.horizontal, 10).frame(height: 26).background(HomeStyle.chip, in: Capsule())
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.secondary)
                        }.padding(.horizontal, 14).padding(.vertical, 12)
                            .cardSurface(22)
                            .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
                            .multilineTextAlignment(.leading).contentShape(Rectangle()).accessibilityElement(children: .combine)
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 100)
        }.diaryScreenBackground().tint(Color(themed: "#e6e2ec"))
            .navigationTitle("Most watched").navigationBarTitleDisplayMode(.inline).toolbar(.visible, for: .navigationBar)
    }
}
