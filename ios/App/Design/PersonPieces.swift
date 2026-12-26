import SwiftUI
import UIKit

// The parts of a person's page (owner's choice, 25 Dec 2026: layout B, the cover on top, the photo on the left and
// a big name beside it). What decides a size or a wording is plain code here, so every awkward case has a test.

/// The name, as large as the room beside the photo takes: its first word on a line of its own, the rest under it.
/// A word is only ever cut when it's wider than the room by itself at the smallest size.
struct PersonNameFit: Equatable {
    let size: CGFloat
    let lines: [String]
    static let smallest: CGFloat = 20
    /// Lines close together, but not where letters carry marks above and below them (Thai, Arabic, Hindi, Vietnamese).
    var spacing: CGFloat { lines.joined().unicodeScalars.contains { (0x0590...0x109F).contains($0.value) || (0x1EA0...0x1EFF).contains($0.value) } ? 0 : -size * 0.12 }

    init(_ name: String, width: CGFloat, scale: CGFloat = TextScale.current) {
        // A little less than the room: Bold Text (iPhone's setting) draws slightly wider than it measures.
        let room = max(60, width) * 0.97, pieces = Self.pieces(name)
        guard !pieces.isEmpty else { size = 43; lines = [name]; return }
        func fits(_ text: String, _ size: CGFloat) -> Bool { Self.width(text, size: size * scale) <= room }
        var best: (score: CGFloat, size: CGFloat, lines: [String])?
        // One word may be larger than a name on two lines.
        for size in stride(from: pieces.dropFirst().contains { !$0.joined } ? 43 : 54, through: Self.smallest, by: -1) {
            guard let (lines, cuts) = Self.wrap(pieces, most: size > 36 ? 2 : size > 27 ? 3 : 4, fits: { fits($0, size) }) else { continue }
            // Two lines at a smaller size before three at a larger one, and a word kept whole before either.
            let score = size - 8 * CGFloat(max(0, lines.count - 2)) - 15 * CGFloat(cuts)
            if best.map({ score > $0.score }) ?? true { best = (score, size, lines) }
        }
        if let best { size = best.size; lines = best.lines; return }
        size = Self.smallest
        var cut = Self.wrap(pieces.flatMap { Self.cut($0) { fits($0, Self.smallest) } }, most: .max, fits: { fits($0, Self.smallest) })?.lines ?? [name]
        if cut.count > 5 { cut = Array(cut.prefix(5)); cut[4] = String(cut[4].dropLast(2)) + "…" }
        lines = cut
    }

    struct Piece: Equatable {
        let text: String
        /// Follows the piece before it without a space ("Gordon-" "Levitt", the letters of a Japanese name).
        let joined: Bool
    }
    static func pieces(_ name: String) -> [Piece] {
        name.split(whereSeparator: \.isWhitespace).flatMap { word -> [Piece] in
            var parts: [String] = [], current = ""
            for letter in word {
                // (Never a line that starts with a mark or a small letter: they stay with the one before.)
                if "・ー、。々」）ッャュョァィゥェォっゃゅょぁぃぅぇぉ".contains(letter), current.isEmpty, !parts.isEmpty { parts[parts.count - 1].append(letter) }
                else if letter.breaksAnywhere { if !current.isEmpty { parts.append(current); current = "" }; parts.append(String(letter)) }
                else { current.append(letter); if letter == "-", current.count > 1 { parts.append(current); current = "" } }
            }
            if !current.isEmpty { parts.append(current) }
            return parts.enumerated().map { Piece(text: $1, joined: $0 > 0) }
        }
    }
    /// The lines, and how many words were cut to make them; nil when they don't fit.
    static func wrap(_ pieces: [Piece], most: Int, fits: (String) -> Bool) -> (lines: [String], cuts: Int)? {
        var lines: [String] = [], line = "", cuts = 0, firstWord = true
        for piece in pieces {
            if !piece.joined, firstWord, !line.isEmpty { lines.append(line); line = ""; firstWord = false }
            let longer = line.isEmpty ? piece.text : line + (piece.joined ? "" : " ") + piece.text
            if fits(longer) { line = longer; continue }
            guard !line.isEmpty, fits(piece.text) else { return nil }
            if piece.joined { cuts += 1 }
            lines.append(line); line = piece.text
            if lines.count >= most { return nil }
        }
        if !line.isEmpty { lines.append(line) }
        return lines.count <= most ? (lines, cuts) : nil
    }
    private static func cut(_ piece: Piece, fits: (String) -> Bool) -> [Piece] {
        guard !fits(piece.text) else { return [piece] }
        var parts: [String] = [], current = ""
        for letter in piece.text {
            if !current.isEmpty, !fits(current + String(letter)) { parts.append(current); current = "" }
            current.append(letter)
        }
        parts.append(current)
        return parts.enumerated().map { Piece(text: $1, joined: $0 > 0 || piece.joined) }
    }
    static func width(_ text: String, size: CGFloat, weight: UIFont.Weight = .bold) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width
    }
}

private extension Character {
    /// Written without spaces: a line may end after any letter.
    var breaksAnywhere: Bool {
        guard let first = unicodeScalars.first?.value else { return false }
        return (0x3040...0x30FF).contains(first) || (0x3400...0x9FFF).contains(first) || (0xAC00...0xD7A3).contains(first) || (0xF900...0xFAFF).contains(first)
    }
}

/// Where the photo and the words sit at this width.
struct PersonHeroFit {
    let photoWidth: CGFloat
    var photoHeight: CGFloat { (photoWidth * 1.45).rounded() }
    /// From the bar's foot to the photo.
    let photoTop: CGFloat
    /// From the photo's top to the name's: the cover shows above it.
    var nameTop: CGFloat { (photoHeight * 0.29).rounded() }
    let textWidth: CGFloat
    let name: PersonNameFit
    static let gap: CGFloat = 14
    /// With the accessibility text sizes the words go under the photo, over the page's whole width.
    init(width: CGFloat, name: String, largeText: Bool = false) {
        photoWidth = min(220, max(116, (width * 0.372).rounded()))
        // An iPad's cover is far taller: more of it shows.
        photoTop = width > 600 ? 125 : 5
        textWidth = max(100, width - Gap.gutter * 2 - (largeText ? 0 : photoWidth + Self.gap))
        self.name = PersonNameFit(name, width: textWidth)
    }
}

/// A birthplace short enough to sit under the name: the town, then the last two parts.
enum PersonPlace {
    /// "Snainton, North Riding of Yorkshire, England, UK" → "Snainton, England, UK". Notes in brackets go
    /// ("[now Austria]"), as do "Prefecture" and a place named twice.
    static func short(_ value: String?) -> String? {
        guard let whole = ProfileText.line(value) else { return nil }
        let plain = whole.replacing(/\s*[(\[（][^)\]）]*[)\]）]?/, with: "")
        var parts: [String] = []
        for part in plain.split(whereSeparator: { ",;，、،".contains($0) }) {
            guard var name = ProfileText.line(String(part)), name.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            if let end = name.range(of: " Prefecture", options: [.caseInsensitive, .anchored, .backwards]) { name.removeSubrange(end) }
            if parts.last?.localizedCaseInsensitiveCompare(name) != .orderedSame { parts.append(name) }
        }
        if parts.count > 3 { parts = [parts[0]] + parts.suffix(2) }
        return parts.isEmpty ? whole : parts.joined(separator: whole.contains("،") ? "، " : ", ")
    }
}

/// What they do, under the name. "Actress" and "Voice actress" for a woman (owner, 25 Dec 2026), by the gender TMDB or
/// AniList has for them: never guessed from a name or a picture, so "Actor" where neither says.
enum PersonRole {
    static func text(voice: Bool, department: String?, tmdbGender: Int?, aniListGender: String?) -> String? {
        let female = switch tmdbGender {
        case 1: true
        case 2, 3: false
        default: aniListGender?.trimmingCharacters(in: .whitespaces).lowercased() == "female"
        }
        if voice { return female ? "Voice actress" : "Voice actor" }
        return department == "Acting" ? (female ? "Actress" : "Actor") : ProfileText.line(department)
    }
}

/// Where you came from, in one blue line ("Voice of Snatcher in The Boxtrolls"); a tap goes back there.
struct PersonSource {
    let title: String
    var role: String? = nil
    /// A job, not a part ("Director").
    var crew = false
    let identifier: String
    let action: () -> Void
    var text: String { Self.text(title: title, role: role, crew: crew) }

    static func text(title: String, role: String?, crew: Bool = false) -> String {
        guard var name = ProfileText.line(role) else { return "From " + title }
        if crew { return name + " · " + title }
        var voice = false
        // "(voice)", "(voice) (uncredited)", "(archive footage)": notes about the part, not its name.
        name = name.replacing(/\s*\(([^()]*)\)/) { match in
            let note = match.1.lowercased()
            if note.contains("voice") { voice = true; return "" }
            return ["uncredited", "archive", "singing", "motion capture", "credit only", "cameo", "deleted", "segment"].contains { note.contains($0) } ? "" : String(match.0)
        }
        guard let part = ProfileText.line(name) else { return (voice ? "A voice in " : "From ") + title }
        if part.range(of: #"^(?:self|himself|herself|themselves)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return "Appears in " + title }
        return (voice ? "Voice of " : "") + short(part) + " in " + title
    }
    /// Two parts by name and how many more; a very long one ends at a word.
    private static func short(_ part: String) -> String {
        let all = part.components(separatedBy: " / ").compactMap { ProfileText.line($0) }
        let some = all.count > 2 ? all.prefix(2).joined(separator: ", ") + " and \(all.count - 2) more" : all.joined(separator: " and ")
        guard some.count > 48 else { return some }
        let head = some.prefix(46)
        return (head.lastIndex(of: " ").map { String(head[..<$0]) } ?? String(head)).trimmingCharacters(in: .punctuationCharacters) + "…"
    }
}

/// Which facts share a row: as few rows as they fit in, evenly filled ("3 and 2", not "4 and 1"). One too long for any
/// company ("15-17 (Part I), 20 (Part II)") has a row to itself.
enum PersonFactRows {
    struct Cell: Equatable { let index: Int; let width: CGFloat }
    static func arrange(_ widths: [CGFloat], total: CGFloat, most: Int = 4) -> [[Cell]] {
        guard !widths.isEmpty, total > 0 else { return [] }
        // Each way of cutting the list into rows, by which gaps are cut.
        let count = widths.count, tries = count > 12 ? 1 : 1 << (count - 1)
        func rows(_ cuts: Int) -> [Range<Int>] {
            var found: [Range<Int>] = [], start = 0
            for index in 1..<max(1, count) where cuts & (1 << (index - 1)) != 0 { found.append(start..<index); start = index }
            return found + [start..<count]
        }
        func fits(_ row: Range<Int>) -> Bool { row.count == 1 || row.count <= most && widths[row].reduce(0, +) <= total }
        var best: (score: (Int, Int, Int), rows: [Range<Int>])?
        if count <= 12 {
            for cuts in 0..<tries {
                let found = rows(cuts)
                guard found.allSatisfy(fits) else { continue }
                // Fewest rows, then the most even, then the fuller row first.
                let score = (found.count, found.reduce(0) { $0 + $1.count * $1.count }, -found[0].count)
                if best.map({ score < $0.score }) ?? true { best = (score, found) }
            }
        }
        return (best?.rows ?? (0..<count).map { $0..<($0 + 1) }).map { row in
            let used = widths[row].reduce(0, +), even = total / CGFloat(row.count)
            return row.map { index in
                // Equal cells when each fits one; else each its own width and a share of what's left.
                Cell(index: index, width: widths[row].allSatisfy { $0 <= even } ? even : row.count == 1 ? total : widths[index] + (total - used) / CGFloat(row.count))
            }
        }
    }
}

/// Born, age, favourites…: each value over its label, in one card.
struct PersonFactsCard: View {
    let facts: [ProfileFact]
    let width: CGFloat
    init(facts: [ProfileFact], width: CGFloat) {
        // One that needs a row to itself comes after the short ones, or it would leave those alone in rows of their own.
        let long = facts.map { Self.ideal($0) > width * 0.62 }
        self.facts = zip(facts, long).filter { !$0.1 }.map(\.0) + zip(facts, long).filter(\.1).map(\.0)
        self.width = width
    }
    var body: some View {
        let rows = PersonFactRows.arrange(facts.map(Self.ideal), total: width)
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Rectangle().fill(line).frame(height: HomeStyle.hairline).padding(.horizontal, 14) }
                HStack(alignment: .center, spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.index) { place, cell in
                        self.cell(facts[cell.index]).frame(width: cell.width)
                            .overlay(alignment: .leading) { if place > 0 { Rectangle().fill(line).frame(width: HomeStyle.hairline, height: 30) } }
                    }
                }.padding(.vertical, 13)
            }
        }.frame(width: width).modifier(ProfileCardSurface())
    }
    private var line: Color { Color(uiColor: .separator) }
    private func cell(_ fact: ProfileFact) -> some View {
        VStack(spacing: 3) {
            Text(fact.formatted).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary)
            Text(fact.label).font(.app(size: 13)).foregroundStyle(HomeStyle.secondary)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
            .accessibilityElement(children: .ignore).accessibilityLabel(fact.spoken).accessibilityIdentifier(fact.id)
    }
    /// What a fact takes on one line, with its room either side.
    static func ideal(_ fact: ProfileFact) -> CGFloat {
        max(PersonNameFit.width(String(fact.formatted.characters), size: 17 * TextScale.current, weight: .semibold),
            PersonNameFit.width(fact.label, size: 13 * TextScale.current, weight: .regular)).rounded(.up) + 22
    }
}

extension ProfileFact {
    /// AniList writes heights with links and emphasis.
    var formatted: AttributedString { AniListText.formatted(value, hideSpoilers: false) }
    var spoken: String { label + ", " + String(formatted.characters) }
    /// The only fact there is, as a line under the name instead of a card for one: "9 favourites", "Born 12 Dec 1996".
    var line: String {
        let text = String(formatted.characters)
        switch label {
        case "Favourites": return text + (text == "1" ? " favourite" : " favourites")
        case "Gender": return text
        default: return label + " " + text
        }
    }
}

/// "Voiced by" and "Appears in" with one entry: a full row, not a shelf of one.
struct PersonOneRow: View {
    let image: String?
    let name: String
    var detail: String? = nil
    var score: Double? = nil
    var round = false
    var body: some View {
        HStack(spacing: 13) {
            Artwork(path: image, title: name, personPlaceholder: round, alignment: round ? .top : .center)
                .frame(width: round ? 56 : 58, height: round ? 56 : 87).clipShape(RoundedRectangle(cornerRadius: round ? 28 : Studio.corner(9), style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.app(size: 17, weight: .semibold)).foregroundStyle(HomeStyle.primary).lineLimit(3)
                if let detail = ProfileText.line(detail) { Text(detail).font(.app(size: 14)).foregroundStyle(HomeStyle.secondary).lineLimit(2) }
            }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            if let score, score > 0 {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").foregroundStyle(.yellow)
                    Text(score.formatted(.number.precision(.fractionLength(1)))).foregroundStyle(HomeStyle.primary).monospacedDigit()
                }.font(.app(size: 13)).fixedSize()
            }
            Image(systemName: "chevron.right").font(.app(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.muted)
        }.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ProfileCardSurface()).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}
