#if DEBUG
import Foundation
import TwilDiaryCore

/// People and characters made to break their page (`--ui-profile-format=cast:990001`): names, places, dates and lists
/// that are far too long, missing, odd or in another script. Screen tests only.
enum PersonCases {
    static func isCase(_ id: Int) -> Bool { (990_000..<993_000).contains(id) }
    private static let longPlace = "Llanfairpwllgwyngyllgogerychwyrndrobwllllantysiliogogogoch, Isle of Anglesey, Gwynedd, Wales, United Kingdom of Great Britain and Northern Ireland"
    private static let longFilm = "Dr. Strangelove or: How I Learned to Stop Worrying and Love the Bomb"
    private static let prose = "A performer whose career has run from small stages to very large pictures. The parts have been comic, tragic and everything between, and the reviews mostly kind.\n\nA second paragraph goes on about the early years, a third about what came after, and none of it fits in three lines."

    /// The title a page was opened from, and the part.
    static func source(_ id: Int) -> (String, String?)? {
        switch id {
        case 990_001: (longFilm, "Group Captain Lionel Mandrake / President Merkin Muffley / Dr. Strangelove / Major T. J. Kong (voice) (uncredited)")
        case 990_003: ("Up", "Self - Guest")
        case 990_005: ("The Boxtrolls", "Snatcher (voice)")
        case 990_006: ("Inception", "Director")
        case 990_007: ("Donaudampfschifffahrtsgesellschaftskapitän", "Donaudampfschifffahrtsgesellschaftskapitänsmütze")
        case 990_008: ("الرسالة", "حمزة")
        case 992_001: ("Boruto: Naruto Next Generations", nil)
        case 992_005: ("A Letter to Momo", nil)
        default: nil
        }
    }
    /// The same person's page on TMDB, for a voice actor whose page has both.
    static func tmdb(_ id: Int) -> Int? { id == 991_001 ? 990_009 : id == 991_004 ? 990_010 : nil }

    private struct Person {
        var name: String
        var gender = 0
        var born: String? = nil
        var died: String? = nil
        var place = ""
        var department = "Acting"
        var bio = ""
        var aliases: [String] = []
        var photo = true
        var shows = 0
        var movies = 0
        var titles: [String] = ["The Clockmaker"]
        var job = ""
    }
    private static func make(_ id: Int) -> Person? {
        switch id {
        // Everything too long at once.
        case 990_001: Person(name: "Krungthep Bovornsathit-Wannaphongphaisansakul na Ayutthaya", gender: 1, born: "1943-09-30", died: "2024-12-28", place: longPlace,
                             bio: prose + " An Academy Award, a Golden Globe, an Emmy, a BAFTA, a Grammy, a Tony Award, a Screen Actors Guild prize, a Critics' Choice, a Baeksang, a Blue Dragon, the Japan Academy, a Seiyu Award, Cannes, the Volpi Cup, a Silver Bear, a Saturn Award and an Annie Award.",
                             aliases: (1...19).map { "Another Rather Long Stage Name Number \($0)" } + ["กรุงเทพ บวรสถิตย์-วรรณพงษ์ไพศาลสกุล ณ อยุธยา"], shows: 1251, movies: 1432,
                             titles: [longFilm, "Birds of Prey (and the Fantabulous Emancipation of One Harley Quinn)", "It"])
        // Nothing but a name.
        case 990_002: Person(name: "Cher", gender: 1, photo: false)
        // One letter, one line, one fact.
        case 990_003: Person(name: "L", born: "1979-10-31", bio: "A detective.", movies: 1)
        // One word wider than the page.
        case 990_004: Person(name: "Wolfeschlegelsteinhausenbergerdorffwelchevoralternwaren", gender: 2, born: "1943-00-00", place: "Bergedorf (now Hamburg, Germany", bio: "Short.", shows: 1)
        // An everyday one, with everything.
        case 990_005: Person(name: "Ben Kingsley", gender: 2, born: "1943-12-31", place: "Snainton, North Riding of Yorkshire, England, UK",
                             bio: "Sir Ben Kingsley (born Krishna Pandit Bhanji; 31 December 1943) is an English actor. He has received accolades throughout his career spanning five decades, including an Academy Award, a Grammy Award, a BAFTA Award and two Golden Globes, and was nominated for an Emmy.",
                             aliases: ["Sir Ben Kingsley", "Krishna Pandit Bhanji", "Krishna Bhanji"], shows: 42, movies: 151)
        // Behind the camera, and gone.
        case 990_006: Person(name: "Helena Bonham Carter-Nolan Jr.", born: "1901-02-28", died: "2000-02-29", place: "London", department: "Visual Effects Supervision", bio: prose, movies: 3, job: "Director")
        // Words German wide.
        case 990_007: Person(name: "Arnold Schwarzenegger", gender: 2, born: "1947-07-30", place: "Donaudampfschifffahrtsgesellschaft", bio: "Rindfleischetikettierungsüberwachungsaufgabenübertragungsgesetz.", aliases: ["Donaudampfschifffahrtsgesellschaftskapitänswitwe"], shows: 3, movies: 3)
        // Written from right to left.
        case 990_008: Person(name: "محمد عبد الرحمن الشريف", gender: 2, born: "1932-04-10", died: "2015-07-10", place: "الإسكندرية، مصر", bio: "ممثل مصري شارك في أفلام كثيرة في مصر وخارجها، وحصل على جوائز عديدة خلال مسيرة طويلة امتدت لأكثر من ستين عاما على الشاشة والمسرح والتلفزيون، ثم عاد إلى بلده.", aliases: ["Mohamed Abdelrahman El-Sherif", "عمر"], shows: 2, movies: 2)
        case 990_009: Person(name: "Karen Miyama", gender: 1, born: "1996-12-12", place: "Higashimurayama, Tokyo, Japan", bio: "Karen Miyama is a Japanese actress and voice actress.", aliases: ["美山 加恋", "Miyama Karen"], shows: 36, movies: 32)
        case 990_010: Person(name: "Nobody Listed", photo: false)
        default: nil
        }
    }
    static func person(_ id: Int) throws -> PersonResponse? {
        guard let one = make(id) else { return nil }
        func credit(_ index: Int, tv: Bool) -> [String: Any] {
            ["id": (tv ? 800_000 : 810_000) + index, "mediaType": tv ? "tv" : "movie", "name": one.titles[index % one.titles.count] + (index < one.titles.count ? "" : " \(index)"),
             "year": index % 9 == 8 ? NSNull() : 2024 - index % 60 as Any, "overview": "", "posterPath": index % 5 == 4 ? NSNull() : "/poster\(index).jpg" as Any, "backdropPath": index == 0 ? "/backdrop.jpg" as Any : NSNull(),
             "rating": index % 7 == 6 ? 0 : 7.3, "votes": 1000 - min(999, index), "genres": ["Drama"], "source": "tmdb", "inLibraryId": NSNull(),
             "character": one.job.isEmpty ? (index % 4 == 3 ? "" : "Part \(index) / A Second Part With a Long Name") : "", "job": one.job, "popularity": 10, "episodeCount": tv ? 12 as Any : NSNull()]
        }
        let photos: [[String: Any]] = one.photo ? [["path": "/portrait.jpg", "kind": "portrait", "aspectRatio": 0.667], ["path": "/still.jpg", "kind": "still", "aspectRatio": 1.778]] : []
        let person: [String: Any] = ["id": id, "name": one.name, "biography": one.bio, "birthday": one.born as Any? ?? NSNull(), "deathday": one.died as Any? ?? NSNull(), "aliases": one.aliases,
                                     "birthplace": one.place, "department": one.department, "profilePath": one.photo ? "/portrait.jpg" as Any : NSNull(), "photos": photos, "gender": one.gender,
                                     "credits": (0..<one.shows).map { credit($0, tv: true) } + (0..<one.movies).map { credit($0, tv: false) }]
        return try JSONDecoder().decode(PersonResponse.self, from: JSONSerialization.data(withJSONObject: ["person": person, "stale": false]))
    }

    /// Titles on a server: one for one person, very many for another.
    static func server(_ id: Int) -> JellyPersonLinks.Found? {
        let names = id == 990_005 ? ["Schindler’s List"] : id == 990_001 ? [longFilm, "Birds of Prey (and the Fantabulous Emancipation of One Harley Quinn)", "It"] : []
        guard !names.isEmpty else { return nil }
        let items = names.enumerated().compactMap { index, name in
            try? JSONDecoder().decode(JellyfinClient.Item.self, from: JSONSerialization.data(withJSONObject: ["Id": "case-\(index)", "Type": "Movie", "Name": name]))
        }
        return JellyPersonLinks.Found(id: "case", name: "Case", count: id == 990_005 ? 1 : 1204, titles: items)
    }

    static func voice(_ id: Int) -> AniVoiceActorDetail? {
        func roles(_ count: Int, long: Bool = false) -> [AniRole] {
            (0..<count).map { index in
                AniRole(character: AniPerson(id: 700_000 + index, name: long && index.isMultiple(of: 2) ? "Rudeus Greyrat of the Superd Village Number \(index)" : "Fern \(index)", image: index % 3 == 2 ? nil : "asset:severance"), animeID: 600_000 + index,
                        anime: long && index.isMultiple(of: 2) ? "Rascal Does Not Dream of a Knapsack Kid and Everything After" : "Frieren", cover: "asset:frieren", year: 2023, role: "MAIN", rating: index % 4 == 3 ? nil : 8.6,
                        banner: index == 0 ? "asset:frieren-backdrop" : nil)
            }
        }
        let sites = (1...11).map { "[Site \($0)](https://example\($0).com/profile)" }.joined(separator: " | ")
        return switch id {
        // Two sources, every fact, a page of links.
        case 991_001: AniVoiceActorDetail(id: id, name: "Karen Miyama", native: "美山加恋", image: "asset:severance",
                                          description: "__Height:__ 152.5 cm (5'0\")\n__Agency:__ Gekidan Tohai\n__Hobbies:__ Drawing, Singing, Watching very long films about boats\n\n\(sites) | [Twitter](https://x.com/reference) | [Instagram](https://instagram.com/reference)\n\n\(prose)",
                                          age: 30, birthday: "12 December 1996", homeTown: "Higashimurayama, Tokyo", yearsActive: [2002], favourites: 12_345_678, roles: roles(30, long: true), gender: "Female")
        // Only the name's original writing, and years on and off.
        case 991_002: AniVoiceActorDetail(id: id, name: "ศิริลักษณ์ ผ่องโชค-วิจิตรวาทการ", native: "ศิริลักษณ์ ผ่องโชค-วิจิตรวาทการ", image: nil, description: "", age: nil, birthday: nil,
                                          homeTown: "Omiya (Currently Saitama), Saitama Prefecture, Japan", yearsActive: [1978, 1984, 1991, 2003, 2011, 2019], favourites: 1, roles: roles(1))
        // Nothing at all.
        case 991_003: AniVoiceActorDetail(id: id, name: "X", native: nil, image: nil, description: "", age: nil, birthday: nil, homeTown: nil, yearsActive: [], favourites: nil, roles: [])
        case 991_004: AniVoiceActorDetail(id: id, name: "花澤香菜", native: "花澤香菜", image: "asset:night", description: "~!Only a spoiler.!~", age: 37, birthday: "25 February", homeTown: "東京都", yearsActive: [2003, 2026], favourites: 0, roles: roles(3), gender: "Female")
        default: nil
        }
    }

    static func character(_ id: Int) -> AniCharacterDetail? {
        func seen(_ count: Int, voices: Int, title: String = "Frieren: Beyond Journey’s End") -> [AniAppearance] {
            (0..<count).map { index in
                AniAppearance(id: 610_000 + index, title: index == 0 ? title : title + " \(index)", cover: index % 4 == 3 ? nil : "asset:frieren", year: index % 5 == 4 ? nil : 2023, role: index == 0 ? "MAIN" : "SUPPORTING",
                              voiceActor: index < voices ? AniPerson(id: 620_000 + index, name: index.isMultiple(of: 2) ? "Kana Ichinose" : "Maria-Magdalena von Hohenzollern-Sigmaringen", image: index == 1 ? nil : "asset:severance", language: index == 0 ? "Japanese" : "Portuguese") : nil,
                              rating: 8.6, banner: index == 0 ? "asset:night-backdrop" : nil)
            }
        }
        return switch id {
        // Ages, heights and birthdays as fans write them.
        case 992_001: AniCharacterDetail(id: id, name: "Sasuke Uchiha", native: "うちはサスケ", alternative: ["Sharingan no Sasuke", "佐助"], image: "asset:severance",
                                         description: "__Height:__ 150.8-153.2 cm (Part I), 168-175 cm (Part II), 182 cm (Boruto)\n__Affiliation:__ Konohagakure, Team 7, Otogakure, Taka, Akatsuki\n\n\(prose)", gender: "Male",
                                         age: "12-13 (Part I), 16-17 (Part II), 32-33 (Boruto: Naruto Next Generations)", birthday: "23 July", bloodType: "AB", favourites: 58_214, appearances: seen(20, voices: 8))
        // A spoiler and nothing else to say.
        case 992_002: AniCharacterDetail(id: id, name: "Monkey D. Luffy", native: nil, alternative: [], image: "asset:night", description: "~!All of it is a spoiler.!~", gender: nil, age: nil, birthday: nil, bloodType: nil, favourites: nil, appearances: [])
        case 992_003: AniCharacterDetail(id: id, name: "フリーレン・ザ・スレイヤー・オブ・デーモンズ", native: "フリーレン・ザ・スレイヤー・オブ・デーモンズ", alternative: [], image: nil, description: "", gender: "Non-binary", age: nil, birthday: nil, bloodType: nil, favourites: nil, appearances: seen(1, voices: 0))
        case 992_004: AniCharacterDetail(id: id, name: "Rudeus Greyrat of the Superd Village of the Demon Continent", native: "ルーデウス・グレイラット", alternative: ["Rudy"], image: "asset:severance", description: "Short.", gender: "Male", age: "1000+", birthday: "1 January", bloodType: nil, favourites: 1, appearances: seen(1, voices: 1, title: "Mushoku Tensei: Jobless Reincarnation Season 2 Part 2: The Labyrinth and Everything Under It"))
        // The everyday one.
        case 992_005: AniCharacterDetail(id: id, name: "Momo Miyaura", native: "宮浦もも", alternative: [], image: "asset:severance", description: "", gender: nil, age: nil, birthday: nil, bloodType: nil, favourites: 9, appearances: seen(1, voices: 1, title: "A Letter to Momo"))
        default: nil
        }
    }
}
#endif
