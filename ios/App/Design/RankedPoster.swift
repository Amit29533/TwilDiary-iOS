import CoreText
import SwiftUI
import TwilDiaryCore

/// A chart's poster with its place as a big outlined number standing behind it (owner's choice for Search, 25 Dec
/// 2026, in place of a small blue badge on the poster).
struct RankedPoster: View {
    let rank: Int
    let item: CatalogItem
    let width: CGFloat
    /// How much of the number shows beside the poster. Two digits need more.
    static func lead(_ rank: Int, width: CGFloat) -> CGFloat { (width * (rank < 10 ? 0.38 : 0.78)).rounded() }

    var body: some View {
        let height = PosterSizes.height(width), lead = Self.lead(rank, width: width)
        Artwork(path: item.artwork, title: item.name, initialsOnly: false)
            .frame(width: width, height: height).clipShape(RoundedRectangle(cornerRadius: Studio.corner(Gap.posterCorner)))
            .padding(.leading, lead)
            .background(alignment: .bottomLeading) {
                RankNumeral(text: String(rank)).fill(Color(uiColor: .secondarySystemBackground))
                    .overlay { RankNumeral(text: String(rank)).stroke(Color(uiColor: .systemGray), style: StrokeStyle(lineWidth: 2.5, lineJoin: .round)) }
                    // The outline's own half, so the row doesn't cut it.
                    .padding(1.5).frame(width: lead + width * 0.7, height: height * 0.58)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(["Number \(rank)", item.name, item.year.map(String.init)].compactMap { $0 }.joined(separator: ", "))
    }
}

/// A number's outline as a shape: as high as its frame, from its left edge.
struct RankNumeral: Shape {
    let text: String
    func path(in rect: CGRect) -> Path {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 200, weight: .black)]))
        let digits = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            guard let value = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] else { continue }
            let font = value as! CTFont, count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &places)
            for (glyph, place) in zip(glyphs, places) {
                if let outline = CTFontCreatePathForGlyph(font, glyph, nil) { digits.addPath(outline, transform: CGAffineTransform(translationX: place.x, y: place.y)) }
            }
        }
        // A digit's strokes are drawn over each other in the font: joined here, or the outline shows where they cross.
        let outline = digits.normalized(using: .winding), box = outline.boundingBoxOfPath
        guard !box.isNull, box.height > 0 else { return Path() }
        // Core Text draws upwards.
        let scale = rect.height / box.height
        return Path(outline).applying(CGAffineTransform(translationX: rect.minX, y: rect.maxY).scaledBy(x: scale, y: -scale).translatedBy(x: -box.minX, y: -box.minY))
    }
}
