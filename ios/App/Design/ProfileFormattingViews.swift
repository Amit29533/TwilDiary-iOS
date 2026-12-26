import SwiftUI
import UIKit

struct ProfileFact: Identifiable {
    let id: String
    let icon: String
    let label: String
    let value: String
    let wide: Bool
    init?(id: String, icon: String, label: String, value: String?, wide: Bool = false) {
        guard let value = ProfileText.line(value) else { return nil }
        self.id = id; self.icon = icon; self.label = label; self.value = value; self.wide = wide
    }
}

/// "Source: Wikipedia" under a bio, in place of the credit sentence.
struct ProfileSourceNote: View {
    let source: String
    var body: some View {
        Text("Source: " + source).font(.app(size: 13)).foregroundStyle(.secondary).accessibilityIdentifier("profile-biography-source")
    }
}

/// A profile page's card (facts, other names, biography): the original dark card, or Native's card
/// (Liquid Glass on the portrait-tinted page).
struct ProfileCardSurface: ViewModifier {
    func body(content: Content) -> some View {
        if ThemeStore.current.native {
            content.nativeCard(radius: 20)
        } else {
            content.background(Color(themed: "#141418"), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(HomeStyle.outline(0.08)))
        }
    }
}

/// "Also known as …" in one grey line under the biography; "More" lists every name, to read or copy. Names the
/// biography's opening already gives aren't said twice.
struct ProfileAliases: View {
    let names: PersonOtherNames
    @State private var expanded = false
    var body: some View {
        if !names.shown.isEmpty {
            ProfileBiography(text: AttributedString("Also known as " + names.line), expanded: $expanded, identifier: "profile-aliases", collapsedLines: 2,
                             size: 14.5, quiet: true, title: "Other names", whole: AttributedString(names.all.joined(separator: "\n")))
        }
    }
}

struct PersonOtherNames {
    let all: [String]
    let shown: [String]
    init(_ values: [String], excluding: [String], prose: String) {
        func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
        all = ProfileText.aliases(values, excluding: excluding)
        // What about three lines hold: a name further down isn't on the page.
        let opening = plain(String(prose.prefix(150)))
        shown = all.filter { !opening.contains(plain($0)) }
    }
    /// A name stays on one line where it can.
    var line: String {
        shown.map { name in
            guard name.count <= 26 else { return name }
            return name.contains(" ") ? name.replacingOccurrences(of: " ", with: "\u{00A0}")
                : name.unicodeScalars.allSatisfy { $0.value > 0x2E80 } ? name.map(String.init).joined(separator: "\u{2060}") : name
        }.joined(separator: ", ")
    }
}

struct ProfileCardCaption: View {
    let title: String
    var secondary = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Group {
            if secondary {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            } else {
                Text.shelfTitle(title).font(.app(size: 14, weight: .semibold))
                    .foregroundStyle(.primary).shelfNameLines()
            }
        }.fixedSize(horizontal: false, vertical: true).accessibilityLabel(title)
    }
}

struct ProfileShelf<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        if typeSize.isAccessibilitySize { LazyVStack(alignment: .leading, spacing: 16) { content } }
        else {
            // Past the page's margins to the screen's edges, as the cast rows run.
            ScrollView(.horizontal) { LazyHStack(alignment: .top, spacing: 12) { content } }.scrollIndicators(.hidden).scrollClipDisabled()
        }
    }
}

struct ProfileMediaRow: View {
    let image: String?
    let name: String
    var detail: String? = nil
    var score: Double? = nil
    var provider: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Artwork(path: image, title: name).frame(width: 64, height: 96).clipShape(RoundedRectangle(cornerRadius: Studio.corner(10)))
            VStack(alignment: .leading, spacing: 6) {
                Text(name).font(.app(size: 18, weight: .semibold)).lineLimit(1).accessibilityLabel(name)
                if let detail = ProfileText.line(detail) {
                    Text(detail).font(.app(size: 15)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let score, score > 0 {
                    Label {
                        Text(score, format: .number.precision(.fractionLength(1)))
                    } icon: { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                    .font(.app(size: 15, weight: .medium))
                    .accessibilityLabel(Text("\(provider ?? "Community") rating \(score, format: .number.precision(.fractionLength(1))) out of 10"))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading).foregroundStyle(.primary)
            // Plain buttons otherwise expose only the union of the artwork/text
            // bounds, leaving the trailing whitespace outside the row's action.
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}

/// What a page's About holds; the page leaves the section out when there's nothing.
struct PersonAboutText {
    var prose = AttributedString()
    var source: String? = nil
    var names = PersonOtherNames([], excluding: [], prose: "")
    var awards: [String] = []
    /// What AniList's description lists besides its prose: labelled fields, bulleted sections, links to other pages.
    /// (Their own sites are round buttons under the facts.)
    var facts: [ProfileFormattedBiography.Fact] = []
    var sections: [ProfileFormattedBiography.Section] = []
    var references: [ProfileReferenceLink] = []
    var hasText: Bool { !prose.characters.isEmpty || !names.shown.isEmpty || !awards.isEmpty }
    var isEmpty: Bool { !hasText && facts.isEmpty && sections.isEmpty && references.isEmpty }
}
struct ProfileAbout: View {
    let about: PersonAboutText
    var biographyID = "profile-biography"
    @State private var expanded = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("About").shelfHeading()
                ProfileBiography(text: about.prose, expanded: $expanded, identifier: biographyID)
                if !about.prose.characters.isEmpty, let source = about.source { ProfileSourceNote(source: source) }
                ProfileAliases(names: about.names)
                ProfileAwards(awards: about.awards)
            }
            // Then what the description lists, each kind in its own card.
            if !about.facts.isEmpty { ProfileHighlights(facts: about.facts).accessibilityIdentifier("profile-additional-details") }
            ForEach(about.sections) { section in ProfileSectionCard(section: section) }
            if !about.references.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RELATED PROFILES AND TITLES").font(.app(size: 13, weight: .bold)).foregroundStyle(Color(themed: "#a9a7b6"))
                    InlineFlowLayout(spacing: 12, rowSpacing: 4) {
                        ForEach(about.references) { link in
                            Link(destination: link.url) { Text(link.title).font(.body.weight(.medium)).underline()
                                    .padding(.horizontal, 6).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                                .buttonStyle(.plain).foregroundStyle(Color(themed: "#e6e2ec"))
                                .accessibilityIdentifier("profile-reference-" + link.id)
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Highlights (owner's request): the description's common fields, picked out by kind

/// One card per kind of field (Profile, Affiliations, Role and rank, Powers and abilities, Family
/// and relations, Likes and hobbies, More details), in that order.
struct ProfileHighlights: View {
    let facts: [ProfileFormattedBiography.Fact]
    var body: some View {
        let groups = Dictionary(grouping: facts, by: \.kind).sorted { $0.key < $1.key }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups, id: \.key) { kind, facts in
                ProfileHighlightCard(title: kind.title, icon: kind.icon) {
                    ForEach(facts) { fact in
                        VStack(alignment: .leading, spacing: 8) {
                            // A card with one field named like the card needs no second label.
                            if facts.count > 1 || !(kind == .affiliation || kind == .relations || fact.label.lowercased() == kind.title.lowercased()) {
                                Text(fact.label.uppercased()).font(.app(size: 11, weight: .bold)).tracking(0.4).foregroundStyle(Color(themed: "#a9a7b6"))
                            }
                            if kind == .relations { ProfileRelations(items: fact.items) } else { ProfileValue(fact: fact) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .contain).accessibilityIdentifier("profile-detail-" + fact.id)
                    }
                }
            }
        }
    }
}

/// The highlight container: a small tinted tile with the kind's symbol, its title, then its content.
struct ProfileHighlightCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.chipText)
                    .frame(width: 30, height: 30).background(HomeStyle.chip, in: RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
                Text(title).font(.app(size: 16, weight: .bold)).foregroundStyle(HomeStyle.primary)
            }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            content
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(20)
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(HomeStyle.cardBorder, lineWidth: HomeStyle.hairline))
    }
}

/// A field's value: short items as chips, longer ones as a dotted list, prose as text.
private struct ProfileValue: View {
    let fact: ProfileFormattedBiography.Fact
    var body: some View {
        let items = fact.items
        if items.allSatisfy({ ProfileFormattedBiography.Fact.visible($0).count <= 34 }) {
            InlineFlowLayout(spacing: 6, rowSpacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in ProfileChip(markdown: item) }
            }
        } else if items.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Circle().fill(HomeStyle.chipText).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { @Sendable size in size[.bottom] + 4 }
                        ProfileRichText(markdown: item)
                    }
                }
            }
        } else {
            ProfileRichText(markdown: fact.markdown)
        }
    }
}

/// "[Loid Forger](…) (Adoptive Father)": the name (still a link) with the relation under it.
private struct ProfileRelations: View {
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 { Rectangle().fill(Color(themed: "#1c1c23")).frame(height: HomeStyle.hairline) }
                let (name, relation) = Self.split(item)
                HStack(spacing: 12) {
                    Image(systemName: "person.fill").font(.app(size: 13)).foregroundStyle(HomeStyle.chipText)
                        .frame(width: 32, height: 32).background(HomeStyle.round, in: Circle()).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AniListText.formatted(name, hideSpoilers: false)).font(.app(size: 15, weight: .semibold))
                            .foregroundStyle(HomeStyle.primary).tint(HomeStyle.primary).lineLimit(1)
                        if let relation { Text(relation).font(.app(size: 13)).foregroundStyle(Color(themed: "#a9a7b6")).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                }.padding(.vertical, 8)
            }
        }
    }
    static func split(_ item: String) -> (String, String?) {
        guard let match = item.firstMatch(of: /^(.*\S)\s*\(([^()]{1,60})\)\s*$/), !String(match.1).hasSuffix("](") else { return (item, nil) }
        return (String(match.1), String(match.2).prefix(1).uppercased() + String(match.2).dropFirst())
    }
}

private struct ProfileChip: View {
    let markdown: String
    var body: some View {
        Text(AniListText.formatted(markdown, hideSpoilers: false)).font(.app(size: 14, weight: .semibold))
            .foregroundStyle(HomeStyle.primary).tint(HomeStyle.chipText).lineLimit(1)
            .padding(.horizontal, 12).frame(minHeight: 32)
            .pillSurface(border: nil)
            .overlay(Capsule().strokeBorder(HomeStyle.dateChipBorder, lineWidth: HomeStyle.hairline))
    }
}

private struct ProfileRichText: View {
    let markdown: String
    var body: some View {
        Text(AniListText.formatted(markdown, hideSpoilers: false)).font(.app(size: 15)).lineSpacing(2)
            .foregroundStyle(HomeStyle.primary).tint(HomeStyle.chipText).fixedSize(horizontal: false, vertical: true)
    }
}

/// A bulleted part of a description ("Awards", "Trivia", "Non-anime roles") as its own card:
/// the first four items; "Show all" opens the whole list in a sheet, so the page never grows long
/// or jumps when it's closed again.
struct ProfileSectionCard: View {
    let section: ProfileFormattedBiography.Section
    @State private var all = false
    var body: some View {
        ProfileHighlightCard(title: section.title, icon: section.icon) {
            VStack(alignment: .leading, spacing: 9) {
                items(Array(section.items.prefix(4)))
                if section.items.count > 4 {
                    Button("Show all \(section.items.count)") { all = true }
                        .font(.app(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.chipText).buttonStyle(.plain).frame(minHeight: 36)
                        .accessibilityIdentifier("profile-section-all-" + section.id)
                }
            }
        }.accessibilityIdentifier("profile-section-" + section.id)
            .sheet(isPresented: $all) {
                NavigationStack {
                    ScrollView { items(section.items).padding(.horizontal, 20).padding(.vertical, 12) }
                        .background(Color(themed: "#111116"))
                        .navigationTitle(section.title).navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { all = false } } }
                }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
    }
    private func items(_ list: [String]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Circle().fill(HomeStyle.chipText).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { @Sendable size in size[.bottom] + 4 }
                    ProfileRichText(markdown: item)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Awards a TMDB biography mentions, in one gold line.
struct ProfileAwards: View {
    let awards: [String]
    var body: some View {
        if !awards.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "trophy.fill").font(.app(size: 13)).foregroundStyle(Color(webHex: "#f5c451"))
                Text(awards.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: "\u{00A0}· ")).font(.app(size: 15)).lineSpacing(3)
                    .foregroundStyle(Color(webHex: "#f0dba6")).fixedSize(horizontal: false, vertical: true)
            }.padding(.top, 2).accessibilityElement(children: .ignore).accessibilityLabel("Awards: " + awards.joined(separator: ", "))
                .accessibilityAddTraits(.isStaticText).accessibilityIdentifier("profile-awards")
        }
    }
}
