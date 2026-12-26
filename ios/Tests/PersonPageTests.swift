import XCTest
import SwiftUI
import UIKit
import TwilDiaryCore
@testable import TwilDiary

/// A person's page in layout B (owner, 25 Dec 2026: "test things massively for this, there's a lot can break at this page"):
/// names, places, dates and facts of every length, at every width and text size the app has.
@MainActor final class PersonPageTests: XCTestCase {
    /// iPhone SE to Pro Max, iPad in a third of the screen to the largest sideways.
    private let widths: [CGFloat] = [320, 360, 375, 390, 393, 402, 414, 420, 430, 440, 507, 744, 820, 1024, 1366]
    private let scales: [CGFloat] = [0.8, 0.85, 0.9, 0.95, 1, 1.08, 1.15, 1.22, 1.28, 1.4]
    private let names = ["L", "Cher", "Yûka", "Zendaya", "Yu Yu", "Duran Duran", "Ben Kingsley", "Robert De Niro", "Karen Miyama", "Momo Miyaura", "Tom Holland", "Mia Goth",
                         "Benedict Cumberbatch", "Arnold Schwarzenegger", "Joseph Gordon-Levitt", "Jean-Claude Van Damme", "Mary Elizabeth Winstead", "Helena Bonham Carter", "Robert Downey Jr.",
                         "Philip Seymour Hoffman", "Chiwetel Ejiofor", "Adewale Akinnuoye-Agbaje", "Rosie Huntington-Whiteley", "Neil deGrasse Tyson", "Monkey D. Luffy", "Sasuke Uchiha", "Kurosaki Ichigo",
                         "Krungthep Bovornsathit-Wannaphongphaisansakul na Ayutthaya", "Wolfeschlegelsteinhausenbergerdorffwelchevoralternwaren", "Rudeus Greyrat of the Superd Village of the Demon Continent",
                         "Pablo Diego José Francisco de Paula Juan Nepomuceno María de los Remedios Cipriano de la Santísima Trinidad Ruiz y Picasso",
                         "花澤香菜", "花澤 香菜", "フリーレン", "フリーレン・ザ・スレイヤー・オブ・デーモンズ", "김수현", "남궁민", "ศิริลักษณ์ ผ่องโชค", "محمد عبد الرحمن الشريف", "Анастасия Константинопольская", "Þórbergur Þórðarson",
                         "Ann-Kathrin -", "- -", "X Æ A-12", "50 Cent", "👩🏽‍🎤 Star", "Dr. Dre", "O'Shea Jackson Sr.", "Jr."]

    func testEveryNameFitsBesideThePhotoAtEveryWidthAndTextSize() {
        for width in widths { for scale in scales { for large in [false, true] {
            let photo = PersonHeroFit(width: width, name: "A", largeText: large)
            XCTAssertGreaterThanOrEqual(photo.textWidth, width == 320 ? 155 : 180, "\(width)")
            XCTAssertLessThanOrEqual(photo.textWidth + (large ? 0 : photo.photoWidth + PersonHeroFit.gap) + Gap.gutter * 2, width + 0.5)
            for name in names {
                let fit = PersonNameFit(name, width: photo.textWidth, scale: scale), what = "\(name) at \(width) × \(scale)"
                XCTAssertFalse(fit.lines.isEmpty, what); XCTAssertLessThanOrEqual(fit.lines.count, 5, what)
                XCTAssertGreaterThanOrEqual(fit.size, PersonNameFit.smallest, what); XCTAssertLessThanOrEqual(fit.size, 54, what)
                for line in fit.lines {
                    XCTAssertFalse(line.trimmingCharacters(in: .whitespaces).isEmpty, what)
                    XCTAssertLessThanOrEqual(PersonNameFit.width(line, size: fit.size * scale), photo.textWidth + (line.hasSuffix("…") ? 24 : 0), "\(line) in \(what)")
                }
                // Every letter is there, in order (only a name past five lines ends in "…").
                func letters(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "…" } }
                let shown = letters(fit.lines.joined())
                if fit.lines.last?.hasSuffix("…") == true { XCTAssertTrue(letters(name).hasPrefix(shown), what); XCTAssertGreaterThan(shown.count, 30, what) }
                else { XCTAssertEqual(shown, letters(name), what) }
            }
        } } }
    }
    func testTheFirstWordHasALineOfItsOwnAndWordsStayWhole() {
        func lines(_ name: String) -> [String] { PersonNameFit(name, width: 205, scale: 1).lines }
        XCTAssertEqual(lines("Robert De Niro"), ["Robert", "De Niro"]); XCTAssertEqual(lines("Ben Kingsley"), ["Ben", "Kingsley"]); XCTAssertEqual(lines("Duran Duran"), ["Duran", "Duran"])
        XCTAssertEqual(lines("Robert Downey Jr."), ["Robert", "Downey Jr."], "Not a line for “Jr.”"); XCTAssertEqual(lines("Monkey D. Luffy"), ["Monkey", "D. Luffy"])
        XCTAssertEqual(lines("Yûka"), ["Yûka"]); XCTAssertEqual(lines("花澤香菜"), ["花澤香菜"]); XCTAssertEqual(lines("花澤 香菜"), ["花澤", "香菜"]); XCTAssertEqual(lines("フリーレン"), ["フリーレン"])
        for name in ["Benedict Cumberbatch", "Arnold Schwarzenegger", "Mary Elizabeth Winstead", "Helena Bonham Carter", "Philip Seymour Hoffman", "Joseph Gordon-Levitt"] {
            let shown = lines(name)
            XCTAssertEqual(shown.joined(separator: " "), name, "No word is cut"); XCTAssertEqual(shown.first, name.components(separatedBy: " ").first)
        }
        // Large where there's room for it.
        XCTAssertGreaterThanOrEqual(PersonNameFit("Yûka", width: 205, scale: 1).size, 50); XCTAssertGreaterThanOrEqual(PersonNameFit("Ben Kingsley", width: 205, scale: 1).size, 38)
        XCTAssertEqual(PersonNameFit("", width: 205).lines, [""]); XCTAssertFalse(PersonNameFit("   ", width: 205).lines.isEmpty)
    }

    func testABirthplaceIsShortButStillThePlace() {
        for (whole, short) in [("Snainton, North Riding of Yorkshire, England, UK", "Snainton, England, UK"), ("Toshima, Tokyo Prefecture, Japan", "Toshima, Tokyo, Japan"),
                               ("Omiya (Currently Saitama), Saitama Prefecture, Japan", "Omiya, Saitama, Japan"), ("Saitama, Saitama Prefecture, Japan", "Saitama, Japan"),
                               ("Königsberg, East Prussia, Germany (now Kaliningrad, Russia)", "Königsberg, East Prussia, Germany"), ("Bergedorf (now Hamburg, Germany", "Bergedorf"),
                               ("Vienna, Austria-Hungary [now Austria]", "Vienna, Austria-Hungary"), ("London", "London"), ("  Paris ,, France , ", "Paris, France"), ("Singapore, singapore", "Singapore"),
                               ("東京都", "東京都"), ("الإسكندرية، مصر", "الإسكندرية، مصر"), ("القاهرة، محافظة القاهرة، الوجه البحري، مصر", "القاهرة، الوجه البحري، مصر"), ("(unknown)", "(unknown)"), ("Rancho Mirage, California, USA", "Rancho Mirage, California, USA"),
                               ("Greenwich Village, New York City, New York, USA", "Greenwich Village, New York, USA"), ("Prefecture", "Prefecture"), ("-", "-"), ("Boston,\nMassachusetts", "Boston, Massachusetts")] {
            XCTAssertEqual(PersonPlace.short(whole), short)
        }
        XCTAssertNil(PersonPlace.short(nil)); XCTAssertNil(PersonPlace.short(" \n "))
    }
    func testTheLineBackToTheTitle() {
        for (role, line) in [("Snatcher (voice)", "Voice of Snatcher in Film"), ("Travis Bickle", "Travis Bickle in Film"), (nil, "From Film"), ("", "From Film"), ("(voice)", "A voice in Film"), ("(uncredited)", "From Film"),
                             ("Self", "Appears in Film"), ("Self - Guest", "Appears in Film"), ("Himself (archive footage)", "Appears in Film"), ("Selfridge", "Selfridge in Film"),
                             ("Emma (Voice) (uncredited)", "Voice of Emma in Film"), ("Emma (voice: English version)", "Voice of Emma in Film"), ("Miles Morales (Spider-Man)", "Miles Morales (Spider-Man) in Film"),
                             ("Jack / Zack", "Jack and Zack in Film"), ("Jack / Zack / The Narrator / A Dog", "Jack, Zack and 2 more in Film")] as [(String?, String)] {
            XCTAssertEqual(PersonSource.text(title: "Film", role: role), line)
        }
        XCTAssertEqual(PersonSource.text(title: "Inception", role: "Director", crew: true), "Director · Inception")
        let long = PersonSource.text(title: "Film", role: "The Man Who Would Not Under Any Circumstances Stop Talking About His Boat")
        XCTAssertTrue(long.hasSuffix("… in Film"), long); XCTAssertLessThan(long.count, 62)
        XCTAssertTrue(PersonSource.text(title: "Film", role: String(repeating: "x", count: 200)).hasSuffix("… in Film"))
    }
    func testActressOnlyWhereItIsSaid() {
        func role(_ department: String? = "Acting", voice: Bool = false, tmdb: Int? = nil, aniList: String? = nil) -> String? { PersonRole.text(voice: voice, department: department, tmdbGender: tmdb, aniListGender: aniList) }
        XCTAssertEqual(role(tmdb: 1), "Actress"); XCTAssertEqual(role(tmdb: 2), "Actor"); XCTAssertEqual(role(tmdb: 3), "Actor"); XCTAssertEqual(role(tmdb: 0), "Actor"); XCTAssertEqual(role(), "Actor")
        XCTAssertEqual(role(voice: true, aniList: "Female"), "Voice actress"); XCTAssertEqual(role(voice: true, aniList: "Male"), "Voice actor"); XCTAssertEqual(role(voice: true), "Voice actor"); XCTAssertEqual(role(voice: true, aniList: "Non-binary"), "Voice actor")
        XCTAssertEqual(role(tmdb: 0, aniList: "Female"), "Actress", "AniList says it where TMDB doesn't"); XCTAssertEqual(role(tmdb: 2, aniList: "Female"), "Actor", "The page's own source first")
        XCTAssertEqual(role("Directing", tmdb: 1), "Directing"); XCTAssertNil(role("")); XCTAssertNil(role(nil))
    }
    func testDatesWithUnknownPartsSayWhatIsKnown() {
        XCTAssertEqual(ProfileDate.short("1943-12-31"), "31 Dec 1943"); XCTAssertEqual(ProfileDate.short("1943-00-00"), "1943"); XCTAssertEqual(ProfileDate.short("1943-06-00"), "June 1943")
        XCTAssertEqual(ProfileDate.short("1943-13-40"), "1943"); XCTAssertEqual(ProfileDate.short("0000-00-00"), "0000-00-00"); XCTAssertEqual(ProfileDate.short("Unknown"), "Unknown")
        XCTAssertEqual(ProfileDate.short("29 February"), "29 Feb"); XCTAssertEqual(ProfileDate.short("2023-02-29"), "February 2023", "A day that never was")
    }

    func testFactsShareRowsEvenlyAndNoneIsSqueezed() {
        func rows(_ widths: [CGFloat], _ total: CGFloat = 365) -> [Int] { PersonFactRows.arrange(widths, total: total).map(\.count) }
        XCTAssertEqual(rows([]), []); XCTAssertEqual(rows([100]), [1]); XCTAssertEqual(rows([90, 90]), [2]); XCTAssertEqual(rows([90, 60, 90, 90]), [4])
        XCTAssertEqual(rows([80, 60, 80, 80, 80]), [3, 2], "Not four and one"); XCTAssertEqual(rows([80, 60, 80, 80, 80, 80]), [3, 3]); XCTAssertEqual(rows([110, 60, 340, 80, 70]), [2, 1, 2], "The long one by itself")
        XCTAssertEqual(rows([900, 900]), [1, 1]); XCTAssertEqual(rows(Array(repeating: 60, count: 7)), [4, 3]); XCTAssertEqual(rows(Array(repeating: 60, count: 20)).reduce(0, +), 20)
        var random = SystemRandomNumberGenerator()
        for _ in 0..<4000 {
            let wide = (0..<Int.random(in: 1...9, using: &random)).map { _ in CGFloat.random(in: 40...420, using: &random) }, total = CGFloat.random(in: 292...1000, using: &random)
            let found = PersonFactRows.arrange(wide, total: total)
            XCTAssertEqual(found.flatMap { $0.map(\.index) }, Array(wide.indices), "Each once, in order")
            for row in found {
                XCTAssertEqual(row.map(\.width).reduce(0, +), total, accuracy: 0.5); XCTAssertLessThanOrEqual(row.count, 4)
                if row.count > 1 { for cell in row { XCTAssertGreaterThanOrEqual(cell.width + 0.5, wide[cell.index]) } }
            }
        }
    }
    func testTheFactsCardIsAsWideAsThePageWhateverTheySay() {
        let long = ["Born", "Died", "Age at death", "Active years", "Favourites", "Height", "Gender"].enumerated().compactMap { index, label in
            ProfileFact(id: label, icon: "person", label: label, value: ["30 September 1943", "29 February 2000 (approximately)", "12-13 (Part I), 16-17 (Part II), 32-33 (Boruto: Naruto Next Generations)", "1978, 1984, 1991, 2003, 2011, 2019", "12,345,678", "150.8-153.2 cm (Part I), [182 cm](https://example.com)", "Non-binary"][index])
        }
        let short = [("Born", "31 Dec 1943"), ("Age", "82")].compactMap { ProfileFact(id: $0, icon: "person", label: $0, value: $1) }
        for width in widths.map({ $0 - 28 }) { for facts in [short, long, Array(long.prefix(3)), Array(long.suffix(1))] {
            let size = UIHostingController(rootView: PersonFactsCard(facts: facts, width: width)).sizeThatFits(in: CGSize(width: width, height: 4000))
            XCTAssertEqual(size.width, width, accuracy: 1); XCTAssertGreaterThan(size.height, 55); XCTAssertLessThan(size.height, 560)
        } }
        XCTAssertEqual(long[5].spoken, "Height, 150.8-153.2 cm (Part I), 182 cm", "The link's address isn't read out")
        func line(_ label: String, _ value: String) -> String? { ProfileFact(id: "x", icon: "x", label: label, value: value)?.line }
        XCTAssertEqual(line("Favourites", "1"), "1 favourite"); XCTAssertEqual(line("Favourites", "9"), "9 favourites"); XCTAssertEqual(line("Born", "12 Dec 1996"), "Born 12 Dec 1996"); XCTAssertEqual(line("Gender", "Female"), "Female")
    }
    func testLongFactsComeAfterTheShortOnesSoThoseShareARow() {
        let facts = [("Birthday", "23 Jul"), ("Age", "12-13 (Part I), 16-17 (Part II), 32-33 (Boruto)"), ("Gender", "Male"), ("Favourites", "58,214"), ("Blood type", "AB")].compactMap { ProfileFact(id: $0, icon: "x", label: $0, value: $1) }
        XCTAssertEqual(PersonFactsCard(facts: facts, width: 365).facts.map(\.label), ["Birthday", "Gender", "Favourites", "Blood type", "Age"])
        XCTAssertEqual(PersonFactRows.arrange(PersonFactsCard(facts: facts, width: 365).facts.map(PersonFactsCard.ideal), total: 365).map(\.count), [4, 1])
        XCTAssertEqual(PersonNameFit("フリーレン・ザ・スレイヤー・オブ・デーモンズ", width: 205, scale: 1).lines.filter { "・ー".contains($0.first!) }, [], "No line starts with a dot")
    }
    func testOtherNamesAreSaidOnceAndNotAgainAfterTheBiography() {
        let ben = PersonOtherNames(["Sir Ben Kingsley", "Krishna Pandit Bhanji", "Krishna Bhanji", "krishna bhanji"], excluding: ["Ben Kingsley"], prose: "Sir Ben Kingsley (born Krishna Pandit Bhanji; 31 December 1943) is an English actor.")
        XCTAssertEqual(ben.shown, ["Krishna Bhanji"]); XCTAssertEqual(ben.all, ["Sir Ben Kingsley", "Krishna Pandit Bhanji", "Krishna Bhanji"])
        XCTAssertEqual(PersonOtherNames(["Rudy"], excluding: [], prose: "").line, "Rudy"); XCTAssertTrue(PersonOtherNames([], excluding: [], prose: "x").shown.isEmpty)
        XCTAssertEqual(PersonOtherNames(["岡部広子"], excluding: [], prose: "").line.filter { $0 != "\u{2060}" }.unicodeScalars.filter { $0.value != 0x2060 }.count, 4)
        XCTAssertTrue(PersonAboutText().isEmpty); XCTAssertFalse(PersonAboutText(awards: ["BAFTA"]).isEmpty)
    }
    /// The hard cases themselves decode, and say what they're there for.
    func testTheHardCasesLoad() throws {
        for id in 990_001...990_010 { let person = try XCTUnwrap(PersonCases.person(id)?.person, "\(id)"); XCTAssertEqual(person.id, id); XCTAssertFalse(person.name.isEmpty) }
        for id in 991_001...991_004 { XCTAssertNotNil(PersonCases.voice(id), "\(id)") }
        for id in 992_001...992_005 { XCTAssertNotNil(PersonCases.character(id), "\(id)") }
        XCTAssertEqual(try PersonCases.person(990_001)?.person.gender, 1); XCTAssertEqual(PersonCases.server(990_001)?.titles.count, 3); XCTAssertNil(try PersonCases.person(5))
    }
}
