import CoreText
import SwiftUI
import UIKit

/// An ASS/SSA subtitle track's styles (from its header): sizes, colours, bold and italic, where on
/// the picture each style sits, and the script's canvas size.
struct JellyASSSheet: Equatable, Sendable {
    struct Style: Equatable, Sendable {
        var size: CGFloat = 20
        var colour = Color.white
        var outline = Color.black
        var bold = false
        var italic = false
        /// Numpad layout: 1–3 bottom, 4–6 middle, 7–9 top; left, centre, right.
        var alignment = 2
        var marginL: CGFloat = 10
        var marginR: CGFloat = 10
        var marginV: CGFloat = 10
        /// The style's font (a family name), and its outline and shadow in canvas units.
        var font: String?
        var border: CGFloat = 2
        var shadow: CGFloat = 2
    }
    nonisolated static func needsAdvancedRenderer(_ event: String) -> Bool {
        // Motion, animated transforms, vector clipping, karaoke and positioned drawings.
        let tags = ["\\move(", "\\t(", "\\clip(", "\\iclip(", "\\kf", "\\p1", "\\alpha", "\\fad("]
        return tags.contains { event.contains($0) } || event.localizedCaseInsensitiveContains("mpv")
    }

    var canvas = CGSize(width: 384, height: 288)
    var styles: [String: Style] = [:]

    init?(_ header: String?) {
        guard let header, !header.isEmpty else { return nil }
        var section = "", fields: [String] = []
        var width: CGFloat?, height: CGFloat?
        for raw in header.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { section = line.lowercased(); continue }
            if line.hasPrefix("PlayResX:") { width = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } }
            else if line.hasPrefix("PlayResY:") { height = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)).map { CGFloat($0) } }
            else if section.contains("styles"), line.hasPrefix("Format:") {
                fields = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            } else if section.contains("styles"), line.hasPrefix("Style:"), !fields.isEmpty {
                let values = line.dropFirst(6).split(separator: ",", maxSplits: fields.count - 1, omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                func value(_ name: String) -> String? { fields.firstIndex(of: name).flatMap { values.indices.contains($0) ? values[$0] : nil } }
                var style = Style()
                if let size = value("fontsize").flatMap(Double.init) { style.size = CGFloat(size) }
                if let colour = value("primarycolour").flatMap(Self.colour) { style.colour = colour }
                if let colour = value("outlinecolour").flatMap(Self.colour) { style.outline = colour }
                style.bold = (value("bold").flatMap(Int.init) ?? 0) != 0
                style.italic = (value("italic").flatMap(Int.init) ?? 0) != 0
                if let alignment = value("alignment").flatMap(Int.init), (1...9).contains(alignment) { style.alignment = alignment }
                if let margin = value("marginl").flatMap(Double.init) { style.marginL = CGFloat(margin) }
                if let margin = value("marginr").flatMap(Double.init) { style.marginR = CGFloat(margin) }
                if let margin = value("marginv").flatMap(Double.init) { style.marginV = CGFloat(margin) }
                if let font = value("fontname"), !font.isEmpty { style.font = font }
                if let border = value("outline").flatMap(Double.init) { style.border = CGFloat(border) }
                if let shadow = value("shadow").flatMap(Double.init) { style.shadow = CGFloat(shadow) }
                if let name = value("name") { styles[name] = style }
            }
        }
        // libass's rule: one side given, the other follows the 4:3 default.
        switch (width, height) {
        case let (w?, h?): canvas = CGSize(width: w, height: h)
        case let (w?, nil): canvas = CGSize(width: w, height: w * 3 / 4)
        case let (nil, h?): canvas = CGSize(width: h * 4 / 3, height: h)
        default: break
        }
    }

    /// "&H00FFFFFF" (alpha, blue, green, red) as a colour; alpha 00 is solid.
    static func colour(_ text: String) -> Color? {
        let hex = text.uppercased().replacingOccurrences(of: "&H", with: "").replacingOccurrences(of: "&", with: "").replacingOccurrences(of: "H", with: "")
        guard let number = UInt32(hex, radix: 16) else { return nil }
        let alpha = hex.count > 6 ? Double((number >> 24) & 0xFF) : 0
        return Color(red: Double(number & 0xFF) / 255, green: Double((number >> 8) & 0xFF) / 255,
                     blue: Double((number >> 16) & 0xFF) / 255, opacity: 1 - alpha / 255)
    }

    /// One line on screen: its text with styling, where it anchors, and its style's margins.
    struct Line {
        var text: AttributedString
        var alignment: Int
        var position: CGPoint?
        var style: Style
        var marginL: CGFloat
        var marginR: CGFloat
        var marginV: CGFloat
        /// The outline and the shadow's offset on screen, in points.
        var outlineWidth: CGFloat = 0
        var shadowDepth: CGFloat = 0
    }

    /// Reads one raw event ("ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text", or a
    /// whole "Dialogue:" line). Drawings (\p1) are left out; animations and karaoke show as plain text.
    @MainActor func line(_ raw: String, scale: CGFloat) -> Line? {
        var event = raw.trimmingCharacters(in: .whitespaces)
        var dialogue = false
        if event.hasPrefix("Dialogue:") { event = String(event.dropFirst(9)).trimmingCharacters(in: .whitespaces); dialogue = true }
        let parts = event.split(separator: ",", maxSplits: dialogue ? 9 : 8, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == (dialogue ? 10 : 9) else { return nil }
        let offset = dialogue ? 1 : 0
        let base = styles[parts[2 + offset].trimmingCharacters(in: .whitespaces)] ?? styles["Default"] ?? Style()
        func margin(_ index: Int, _ fallback: CGFloat) -> CGFloat {
            let value = CGFloat(Double(parts[index + offset].trimmingCharacters(in: .whitespaces)) ?? 0)
            return value > 0 ? value : fallback
        }
        var result = AttributedString()
        var bold = base.bold, italic = base.italic, colour = base.colour, size = base.size
        var font = base.font, border = base.border, shadow = base.shadow
        var alignment = base.alignment, position: CGPoint?, drawing = false
        var rest = Substring(parts[8 + offset])
        while !rest.isEmpty {
            if rest.first == "{", let close = rest.firstIndex(of: "}") {
                for tag in rest[rest.index(after: rest.startIndex)..<close].split(separator: "\\").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    if tag.hasPrefix("an"), let value = Int(tag.dropFirst(2)), (1...9).contains(value) { alignment = value }
                    else if tag.hasPrefix("pos(") {
                        let numbers = tag.dropFirst(4).dropLast(tag.hasSuffix(")") ? 1 : 0).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                        if numbers.count >= 2 { position = CGPoint(x: numbers[0], y: numbers[1]) }
                    }
                    else if tag == "b1" || (tag.hasPrefix("b") && (Int(tag.dropFirst()) ?? 0) >= 600) { bold = true }
                    else if tag == "b0" { bold = false }
                    else if tag == "i1" { italic = true }
                    else if tag == "i0" { italic = false }
                    else if tag.hasPrefix("1c&H") || tag.hasPrefix("c&H") { colour = Self.colour(String(tag.drop { $0 != "&" })) ?? colour }
                    else if tag.hasPrefix("fs"), let value = Double(tag.dropFirst(2)) { size = CGFloat(value) }
                    else if tag.hasPrefix("p"), let value = Int(tag.dropFirst()) { drawing = value > 0 }
                    else if tag.hasPrefix("fn") { let name = tag.dropFirst(2).trimmingCharacters(in: .whitespaces); font = name.isEmpty ? base.font : name }
                    else if tag.hasPrefix("bord"), let value = Double(tag.dropFirst(4)) { border = CGFloat(value) }
                    else if tag.hasPrefix("shad"), let value = Double(tag.dropFirst(4)) { shadow = CGFloat(value) }
                    else if tag == "r" {
                        bold = base.bold; italic = base.italic; colour = base.colour; size = base.size
                        font = base.font; border = base.border; shadow = base.shadow
                    }
                }
                rest = rest[rest.index(after: close)...]
            } else {
                let end = rest.dropFirst().firstIndex(of: "{") ?? rest.endIndex
                let chunk = String(rest[..<end]).replacingOccurrences(of: "\\N", with: "\n").replacingOccurrences(of: "\\n", with: "\n")
                    .replacingOccurrences(of: "\\h", with: "\u{00A0}")
                if !drawing, !chunk.isEmpty {
                    var run = AttributedString(chunk)
                    run.font = JellyASSFonts.shared.font(font, size: min(max(1, size * scale), 128), bold: bold, italic: italic)
                    run.foregroundColor = colour
                    result += run
                }
                rest = rest[end...]
            }
        }
        guard !result.characters.isEmpty, !String(result.characters).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Line(text: result, alignment: alignment, position: position, style: base,
                    marginL: margin(4, base.marginL), marginR: margin(5, base.marginR), marginV: margin(6, base.marginV),
                    outlineWidth: max(0, border * scale), shadowDepth: max(0, shadow * scale))
    }
}

/// The fonts a video carries for its styled subtitles (an anime's MKV has them attached), fetched
/// from Jellyfin and registered with the app; and each line's font, as libass picks and sizes it:
/// the script's font if the video or the phone has it (else the system font), regular unless the
/// line is bold, and an ASS size meaning the line's full height (ascender to descender), not the
/// letters' em, so the em is that size over the font's height.
@MainActor @Observable final class JellyASSFonts {
    static let shared = JellyASSFonts()
    /// Raised as each font arrives, so subtitles on screen redraw in it.
    private(set) var version = 0
    @ObservationIgnored private var registered: Set<String> = []
    @ObservationIgnored private var resolved: [String: Resolved] = [:]

    struct File: Sendable {
        let name: String
        let url: URL
    }
    private struct Resolved {
        /// The face's PostScript name (nil: the system font).
        let face: String?
        /// Ascender plus descender, per point of em.
        let height: CGFloat
    }

    /// Fetches and registers the fonts not had yet; they're kept on disk, so the next episode (which
    /// usually carries the same ones) has them at once.
    func load(_ files: [File]) async {
        let folder = URL.cachesDirectory.appending(path: "JellyFonts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files where !registered.contains(file.name) {
            let local = folder.appending(path: file.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_"))
            if !FileManager.default.fileExists(atPath: local.path()) {
                guard let fetched = try? await URLSession.shared.data(from: file.url),
                      (fetched.1 as? HTTPURLResponse)?.statusCode == 200,
                      !fetched.0.isEmpty, fetched.0.count < 40_000_000,
                      (try? fetched.0.write(to: local, options: .atomic)) != nil else { continue }
            }
            guard !registered.contains(file.name) else { continue }
            registered.insert(file.name)
            _ = CTFontManagerRegisterFontsForURL(local as CFURL, .process, nil)
            resolved = [:]
            version += 1
        }
    }

    /// A run's font at an ASS size (already scaled to the screen).
    func font(_ name: String?, size: CGFloat, bold: Bool, italic: Bool) -> Font {
        let key = "\(name ?? "")|\(bold)|\(italic)"
        let found = resolved[key] ?? Self.resolve(name, bold: bold, italic: italic)
        resolved[key] = found
        let em = max(10, size / max(0.5, found.height))
        var font = found.face.map { Font.custom($0, fixedSize: em) } ?? Font.system(size: em, weight: bold ? .bold : .regular)
        if italic { font = font.italic() }
        return font
    }

    /// The script's font: a family name (most scripts give one), or one face's full or PostScript
    /// name ("@" in front marks a vertical font, drawn here as the font itself).
    private static func resolve(_ name: String?, bold: Bool, italic: Bool) -> Resolved {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let wanted = String((name ?? "").trimmingCharacters(in: .whitespaces).trimmingPrefix("@"))
        if !wanted.isEmpty {
            let family = UIFontDescriptor(fontAttributes: [.family: wanted])
            let font = UIFont(descriptor: family.withSymbolicTraits(traits) ?? family, size: 100)
            if font.familyName.caseInsensitiveCompare(wanted) == .orderedSame { return Resolved(face: font.fontName, height: height(font)) }
            if let face = UIFont(name: wanted, size: 100) { return Resolved(face: face.fontName, height: height(face)) }
        }
        return Resolved(face: nil, height: height(UIFont.systemFont(ofSize: 100, weight: bold ? .bold : .regular)))
    }
    private static func height(_ font: UIFont) -> CGFloat { (font.ascender - font.descender) / font.pointSize }
}

/// Styled subtitles over the picture: each line where the script puts it (by its alignment and
/// margins, or an exact position), in its colours and sizes, scaled with the picture and kept
/// inside the screen's safe area. Lines sharing a spot stack.
struct JellyASSLayer: View {
    let events: [String]
    let sheet: JellyASSSheet
    let size: CGSize
    let safe: CGRect
    let fill: JellyFill
    let originalSize: CGSize
    /// The video's shape as it is shown (zero: not known yet).
    let video: CGSize
    let userScale: Double

    var body: some View {
        // Drawn again as the video's own fonts arrive.
        let _ = JellyASSFonts.shared.version
        let frame = pictureFrame
        // Sizes go by the picture's height, places across it by its width, as in libass.
        let scale = frame.height / max(1, sheet.canvas.height), across = frame.width / max(1, sheet.canvas.width)
        let lines = events.flatMap { $0.components(separatedBy: "\n") }.compactMap { sheet.line($0, scale: scale * CGFloat(userScale)) }
        let placed = lines.filter { $0.position != nil }
        let grouped = Dictionary(grouping: lines.filter { $0.position == nil }, by: \.alignment)
        ZStack {
            ForEach(grouped.keys.sorted(), id: \.self) { alignment in
                if let group = grouped[alignment], let first = group.first {
                    let anchor = anchorPoint(alignment, first, frame: frame, scale: scale, across: across)
                    let width = max(80, frame.width - (first.marginL + first.marginR) * across)
                    VStack(alignment: Self.horizontal(alignment), spacing: 2) {
                        ForEach(group.indices, id: \.self) { index in styled(group[index]) }
                    }
                    .multilineTextAlignment(Self.textAlignment(alignment))
                    .minimumScaleFactor(0.3)
                    .frame(width: max(1, min(width, safe.width)), alignment: Self.frameAlignment(alignment))
                    .anchored(at: anchor, alignment: Self.anchor(alignment), safe: safe)
                }
            }
            ForEach(placed.indices, id: \.self) { index in
                let line = placed[index]
                let point = CGPoint(x: frame.minX + (line.position?.x ?? 0) * across, y: frame.minY + (line.position?.y ?? 0) * scale)
                styled(line).multilineTextAlignment(Self.textAlignment(line.alignment))
                    .minimumScaleFactor(0.3)
                    .anchored(at: CGPoint(x: min(max(point.x, safe.minX), safe.maxX), y: min(max(point.y, safe.minY), safe.maxY)),
                              alignment: Self.anchor(line.alignment), safe: safe)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    /// A line as libass draws it: a crisp outline of the style's width round the letters (the text
    /// in the outline colour, drawn eight ways round under it), and its shadow offset down and right.
    private func styled(_ line: JellyASSSheet.Line) -> some View {
        let width = min(4, line.outlineWidth), depth = min(4, line.shadowDepth)
        var edge = line.text
        edge.foregroundColor = line.style.outline
        return Text(line.text)
            .background { if width > 0.2 { Self.outline(edge, width: width) } }
            .shadow(color: .black.opacity(depth > 0.2 ? 0.55 : 0), radius: 0.6, x: depth, y: depth)
    }
    private static func outline(_ edge: AttributedString, width: CGFloat) -> some View {
        ZStack {
            ForEach(0..<8, id: \.self) { step in
                let angle = Double(step) * .pi / 4
                Text(edge).offset(x: cos(angle) * width, y: sin(angle) * width)
            }
        }
    }

    private var pictureFrame: CGRect { Self.picture(canvas: sheet.canvas, video: video, in: size, fill: fill, originalSize: originalSize) }
    /// The script's canvas laid over the picture as it is shown: over all of it, whatever the canvas's own
    /// shape (a 16:9 script on a film cropped to 2.40:1, a 4:3 one on a wide episode), as libass has it.
    static func picture(canvas: CGSize, video: CGSize, in size: CGSize, fill: JellyFill, originalSize: CGSize) -> CGRect {
        guard canvas.width > 0, canvas.height > 0 else { return CGRect(origin: .zero, size: size) }
        let shape = video.width > 0 && video.height > 0 ? video : canvas
        let fitted = min(size.width / shape.width, size.height / shape.height)
        // Filled, still the fitted picture, as libass places and sizes them on mpv (given the screen's
        // margins): the same size as fitted and as on mpv, and never under the screen's edge.
        let scale: CGFloat = switch fill {
        case .fit, .fill: fitted
        case .original: originalSize.width > 0 ? originalSize.width / shape.width : fitted
        }
        let shown = CGSize(width: shape.width * scale, height: shape.height * scale)
        return CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height)
    }
    /// Where a block of lines anchors: its margins inside the picture, kept within the safe area.
    private func anchorPoint(_ alignment: Int, _ line: JellyASSSheet.Line, frame: CGRect, scale: CGFloat, across: CGFloat) -> CGPoint {
        let left = max(frame.minX + line.marginL * across, safe.minX), right = min(frame.maxX - line.marginR * across, safe.maxX)
        let x: CGFloat = switch (alignment - 1) % 3 {
        case 0: left
        case 2: right
        default: (left + right) / 2
        }
        let y: CGFloat = switch alignment {
        case 7...9: max(frame.minY + line.marginV * scale, safe.minY)
        case 4...6: frame.midY
        default: min(frame.maxY - line.marginV * scale, safe.maxY)
        }
        return CGPoint(x: x, y: y)
    }
    static func anchor(_ alignment: Int) -> Alignment {
        switch alignment {
        case 1: .bottomLeading
        case 3: .bottomTrailing
        case 4: .leading
        case 5: .center
        case 6: .trailing
        case 7: .topLeading
        case 8: .top
        case 9: .topTrailing
        default: .bottom
        }
    }
    static func horizontal(_ alignment: Int) -> HorizontalAlignment {
        switch (alignment - 1) % 3 { case 0: .leading; case 2: .trailing; default: .center }
    }
    static func textAlignment(_ alignment: Int) -> TextAlignment {
        switch (alignment - 1) % 3 { case 0: .leading; case 2: .trailing; default: .center }
    }
    static func frameAlignment(_ alignment: Int) -> Alignment {
        switch (alignment - 1) % 3 { case 0: .leading; case 2: .trailing; default: .center }
    }
}

private extension View {
    func anchored(at point: CGPoint, alignment: Alignment, safe: CGRect) -> some View {
        JellyCaptionLayout(point: point, alignment: alignment, safe: safe) { self }
    }
}

/// Clamp the whole text block, including off-centre ASS signs, inside the playback controls.
private struct JellyCaptionLayout: Layout {
    let point: CGPoint
    let alignment: Alignment
    let safe: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let limit = ProposedViewSize(width: max(1, safe.width), height: max(1, safe.height * 0.45))
        for view in subviews {
            let size = view.sizeThatFits(limit)
            let dx: CGFloat = alignment.horizontal == .leading ? 0 : alignment.horizontal == .trailing ? 1 : 0.5
            let dy: CGFloat = alignment.vertical == .top ? 0 : alignment.vertical == .bottom ? 1 : 0.5
            let x = max(safe.minX, min(point.x - dx * size.width, safe.maxX - size.width))
            let y = max(safe.minY, min(point.y - dy * size.height, safe.maxY - size.height))
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading, proposal: limit)
        }
    }
}
