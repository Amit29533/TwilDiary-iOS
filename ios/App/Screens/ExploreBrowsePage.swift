import SwiftUI
import TwilDiaryCore

/// Keep the first matching cover in place while filters or pagination update.
struct ExploreBrowseHeader: View {
    let title: String
    var symbol = "safari"
    var emoji: String? = nil
    var subtitle: String? = nil
    var artwork: String? = nil
    /// The title's accessibility identifier, when a page has its own.
    var titleIdentifier: String? = nil
    /// A control beside the title (a layout toggle).
    var accessory: AnyView? = nil
    /// A picture of the page's own across the top (an award ceremony's logo), in place of artwork.
    var banner: AnyView? = nil
    var onTitleBottom: ((CGFloat) -> Void)? = nil
    @State private var cover: String?

    static func artwork(in items: [CatalogItem]) -> String? {
        items.lazy.compactMap { $0.backdrop ?? CatalogTools.image($0.backdropPath, size: "w780") }.first
            ?? items.lazy.compactMap { $0.poster ?? CatalogTools.image($0.posterPath, size: "w780") }.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                LinearGradient(colors: [HomeStyle.chip, HomeStyle.card], startPoint: .topTrailing, endPoint: .bottomLeading)
                if let banner {
                    banner
                } else if let path = cover ?? artwork {
                    Artwork(path: path, title: "", initialsOnly: false)
                } else {
                    Image(systemName: symbol).font(.app(size: 95, weight: .light))
                        .foregroundStyle(HomeStyle.chipText.opacity(0.32))
                        .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 36)
                }
                LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0.56), .clear], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 192)
            .mask(LinearGradient(stops: [.init(color: .white, location: 0),
                                         .init(color: .white, location: 0.55),
                                         .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .accessibilityHidden(true)
            // The picture, then the title on its own (no symbol beside it) and its line underneath.
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        // A tag keeps its emoji (it is part of the tag); a symbol beside the title read as a button.
                        if let emoji { Text(emoji).font(.title2).accessibilityHidden(true) }
                        Text(title).font(.title.bold()).foregroundStyle(HomeStyle.primary)
                            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: {
                                onTitleBottom?($0)
                            }
                            .accessibilityIdentifier(titleIdentifier ?? (emoji == nil ? "explore-browse-title" : "tag-results-title"))
                    }
                    if let accessory { Spacer(minLength: 8); accessory }
                }
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }.padding(.horizontal, Gap.gutter)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: artwork, initial: true) { _, path in
            if cover == nil { cover = path }
        }
    }
}

/// Tile directories can reuse the first visible tile's existing art without a second metadata request.
struct BrowseCoverPreference: PreferenceKey {
    static let defaultValue: String? = nil
    static func reduce(value: inout String?, nextValue: () -> String?) {
        if value == nil { value = nextValue() }
    }
}

struct ExploreBrowsePage<Content: View>: View {
    let title: String
    var symbol = "safari"
    var emoji: String? = nil
    var subtitle: String? = nil
    var artwork: String? = nil
    var titleIdentifier: String? = nil
    var accessory: AnyView? = nil
    var banner: AnyView? = nil
    @ViewBuilder let content: Content
    @State private var tileCover: String?
    @State private var header = CompactHeaderState()

    var body: some View {
        GeometryReader { bounds in
            // The page is laid out below the bar, so its top edge already includes the safe area.
            browseContent(barBottom: bounds.frame(in: .global).minY, width: bounds.size.width)
        }
    }

    private func browseContent(barBottom: CGFloat, width: CGFloat) -> some View {
        EdgeToEdgeScroll(artworkUnderBar: true) {
            VStack(alignment: .leading, spacing: 0) {
                ExploreBrowseHeader(title: title, symbol: symbol, emoji: emoji, subtitle: subtitle,
                                    artwork: artwork ?? tileCover, titleIdentifier: titleIdentifier, accessory: accessory, banner: banner,
                                    onTitleBottom: { bottom in
                                        header.update(ScrollLinkedBarTitle.browseProgress(titleBottom: bottom, barBottom: barBottom))
                                    })
                    .id(title)
                content
                    .onPreferenceChange(BrowseCoverPreference.self) { path in
                        if tileCover == nil { tileCover = path }
                    }
            }
        }
        .diaryScreenBackground().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) { ScrollLinkedBarTitle(resting: "", scrolled: title, state: header, pageWidth: width) }
        }
    }
}
