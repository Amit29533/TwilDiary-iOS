import SwiftUI

/// A person on your Jellyfin server, for the diary's profile of them: found by name (their TMDB name,
/// then their other names: "Yu Jae-seok" may be "Yoo Jae-suk" there) and kept only when the TMDB id
/// Jellyfin has for them is this one, so a namesake never counts. Kept while the app runs.
@MainActor enum JellyPersonLinks {
    struct Found: Sendable {
        let id: String
        let name: String
        let count: Int
        let titles: [JellyfinClient.Item]
    }
    /// By TMDB id; a stored nil means looked up and not on the server.
    private static var known: [Int: Found?] = [:]

    static func find(tmdb: Int, names: [String]) async -> Found? {
        if let cached = known[tmdb] { return cached }
        guard let client = JellySpace.client else { return nil }
        var match: JellyfinClient.Item?
        do {
            for name in names.prefix(4) where match == nil {
                match = try await client.person(tmdb: tmdb, name: name)
            }
        } catch {
            // Out of reach (away from home): no card, and asked again next time.
            return nil
        }
        guard let match else { known[tmdb] = .some(nil); return nil }
        let user = await JellyfinUser.id(client)
        // Not read (out of reach): asked again next time, as above. None of theirs: remembered.
        guard let page = try? await client.titles(person: match.Id, user: user) else { return nil }
        guard page.TotalRecordCount > 0 else {
            known[tmdb] = .some(nil)
            return nil
        }
        let found = Found(id: match.Id, name: match.Name ?? names.first ?? "", count: page.TotalRecordCount, titles: page.Items)
        known[tmdb] = found
        return found
    }
}

/// "Schindler's List · On your JellySpace server" on the diary's profile, or how many there are with their names; a tap
/// opens their JellySpace page (only what's on your server).
struct JellyPersonCard: View {
    let found: JellyPersonLinks.Found

    var body: some View {
        let client = JellySpace.client
        NavigationLink(value: JellyListRoute(kind: .person, id: found.id, name: found.name)) {
            HStack(spacing: 13) {
                HStack(spacing: -14) {
                    ForEach(Array(found.titles.prefix(2).enumerated()), id: \.element.Id) { index, title in
                        ZStack {
                            Rectangle().fill(HomeStyle.chip)
                            Image("jellyfin-mark").resizable().scaledToFit().frame(width: 18, height: 18)
                            if let client { JellyImage(url: JellyfinClient.posterURL(base: client.base, item: title.Id, tag: title.ImageTags?["Primary"])) }
                        }.frame(width: 38, height: 57).clipShape(RoundedRectangle(cornerRadius: Studio.corner(7), style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Studio.corner(7), style: .continuous).strokeBorder(HomeStyle.card, lineWidth: found.titles.count > 1 ? 2 : 0))
                            .zIndex(Double(-index))
                    }
                }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    let names = found.titles.compactMap { ProfileText.line($0.Name) }
                    Text(found.count == 1 ? names.first ?? "1 title" : "\(found.count.formatted()) titles").font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(2)
                    Text("On your JellySpace server").font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(1)
                    if found.count > 1, !names.isEmpty { Text(names.prefix(3).joined(separator: ", ")).font(.app(size: 13)).foregroundStyle(HomeStyle.muted).lineLimit(1) }
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ProfileCardSurface())
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens their films and shows on your Jellyfin server")
        .accessibilityIdentifier("person-jellyspace")
    }
}
