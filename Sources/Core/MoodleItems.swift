import Foundation

/// An activity or file on a Moodle course page (sent by the sync bookmark). Its page is /mod/<module>/view.php?id=<id>;
/// for an assignment that's where you submit.
struct MoodleItem: Codable, Hashable, Sendable {
    var id: Int
    /// Moodle's module type: assign, resource, url, folder, …
    var module: String
    var name: String

    init(id: Int, module: String, name: String) { self.id = id; self.module = module; self.name = name }

    /// Moodle's course state gives the id as a string ("284247"); older saves have a number.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let number = try? c.decode(Int.self, forKey: .id)
        guard let id = try number ?? Int(c.decode(String.self, forKey: .id)) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: c, debugDescription: "not a number")
        }
        self.id = id
        module = try c.decode(String.self, forKey: .module)
        name = try c.decode(String.self, forKey: .name)
    }

    var isSubmission: Bool { module == "assign" }
    var isSolution: Bool { name.range(of: #"פתרון|solution"#, options: [.regularExpression, .caseInsensitive]) != nil }

    /// Whether `e` is this item's calendar event ("יש להגיש את 'X'", "X is due").
    func matches(_ e: MoodleEvent) -> Bool { Classifier.cleanTitle(e.summary) == name }
}

/// A Moodle course page: its id and its items.
struct MoodleCoursePage: Codable, Hashable, Sendable {
    var id: Int
    var items: [MoodleItem]
}

/// A course page's items by cube.
struct CubeItems: Equatable {
    var cubes: [TrackKind: [Int: [MoodleItem]]] = [:]
    /// Items for a whole row, e.g. the course's lecture notes.
    var rows: [TrackKind: [MoodleItem]] = [:]

    /// The cube's own items, then its row's.
    func items(_ kind: TrackKind, _ number: Int) -> [MoodleItem] { (cubes[kind]?[number] ?? []) + (rows[kind] ?? []) }
}

enum MoodleItems {
    /// Where an item goes in its row.
    enum Place: Equatable {
        /// "תרגול 3", "הגשת שיעורי בית 7"
        case number(Int)
        /// "רשימות שבוע 3", "שבוע 3 - תרגול 1": the week's cubes.
        case week(Int)
        /// "הקלטת שיעור 20.10.26": numbered by date among the row's dated items.
        case date(Date)
        /// "רשימות מתעדכנות", "סיכומי הרצאות": the whole row (not "הרצאות העשרה", talks to watch).
        case row
    }

    /// Words for each row. Homework comes before lectures: "שיעורי בית" starts with "שיעור". תרגיל is homework, תרגול a recitation.
    private static let words: [(TrackKind, String)] = [
        (.homework, #"שיעורי[\s-]*ה?בית|תרגיל(?:ים|י)?(?:\s+ה?בית)?|ש[״"]ב|מטלה|גיליון|\bhomework|\bhw|\bproblem\s*set|\bpset|\bexercise|\bassignment"#),
        (.recitation, #"תי?רגול|\brecitation|\btutorial"#),
        (.lecture, #"הרצאה|שיעור|\blecture"#),
    ]
    /// A number after the word: "תרגול 3", "שיעורי בית מס' 4", "Tutorial 1A", "תרגול שביעי", not a date ("שיעור 20.10.26").
    private static let numbered = words.map { ($0.0, regex("(?:\($0.1))" + SessionNumber.pattern)) }
    private static let word = words.map { ($0.0, regex($0.1)) }
    private static let week = regex(#"(?:שבוע|\bweek)\s*(\d{1,2})(?!\d)"#)
    private static let date = regex(#"(?<![\d./])(\d{1,2})[./](\d{1,2})[./](\d{2}|\d{4})(?![\d./])"#)
    /// Notes for the whole course's lectures: no number at all.
    private static let notes = regex(#"רשימות(?!\s*קריאה)|סיכומי\s*ה?הרצאות|\blecture\s*notes"#)

    /// The row and place an item belongs to, or nil.
    static func place(_ name: String) -> (kind: TrackKind, place: Place)? {
        let kindWord = word.compactMap { k, r in first(r, name).map { ($0.range.location, k) } }.min { $0.0 < $1.0 }?.1
        let hits = numbered.compactMap { k, r -> (Int, TrackKind, Int)? in
            guard let m = first(r, name), let n = SessionNumber.value(m, from: 1, in: name), n > 0 else { return nil }
            return (m.range.location, k, n)
        }
        let numberHit = hits.min { $0.0 < $1.0 }
        // Whichever comes first: "שבוע 3 - תרגול 1" is week 3's first recitation, "תרגיל 3 - שבוע 5" homework 3.
        if let m = first(week, name), let n = int(m, 1, name), n > 0, m.range.location < numberHit?.0 ?? .max {
            return (kindWord ?? .lecture, .week(n))
        }
        if let h = numberHit { return (h.1, .number(h.2)) }
        // A dated lecture or recitation (a recording); a date on homework is its due date, not which one it is.
        if let m = first(date, name), let d = int(m, 1, name), let mo = int(m, 2, name), var y = int(m, 3, name) {
            if y < 100 { y += 2000 }
            guard let kindWord, kindWord != .homework,
                  let at = Calendar(identifier: .gregorian).date(from: DateComponents(timeZone: ICS.defaultTimeZone, year: y, month: mo, day: d))
            else { return nil }
            return (kindWord, .date(at))
        }
        if first(notes, name) != nil, name.range(of: #"\d"#, options: .regularExpression) == nil, kindWord != .homework {
            return (kindWord ?? .lecture, .row)
        }
        return nil
    }

    /// Items by cube: where you submit first, then the rest, solutions last, each in Moodle's order.
    /// `perWeek` gives how many of a row's cubes one week covers.
    static func byCube(_ items: [MoodleItem], perWeek: (TrackKind) -> Int) -> CubeItems {
        let ordered = items.filter(\.isSubmission) + items.filter { !$0.isSubmission && !$0.isSolution }
            + items.filter { !$0.isSubmission && $0.isSolution }
        var out = CubeItems()
        var dated: [TrackKind: [(Date, MoodleItem)]] = [:]
        func add(_ k: TrackKind, _ n: Int, _ i: MoodleItem) { out.cubes[k, default: [:]][n, default: []].append(i) }
        for i in ordered {
            guard let (k, p) = place(i.name) else { continue }
            switch p {
            case .number(let n): add(k, n, i)
            case .week(let w):
                let per = max(1, perWeek(k))
                for n in ((w - 1) * per + 1)...(w * per) { add(k, n, i) }
            case .date(let d): dated[k, default: []].append((d, i))
            case .row: out.rows[k, default: []].append(i)
            }
        }
        // The class's n-th session is its n-th dated item: a session with no item is one the class didn't hold.
        for (k, list) in dated {
            let days = Array(Set(list.map(\.0))).sorted()
            for (d, i) in list { add(k, days.firstIndex(of: d)! + 1, i) }
        }
        return out
    }

    private static func regex(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .caseInsensitive) }
    private static func first(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
    private static func int(_ m: NSTextCheckingResult, _ g: Int, _ s: String) -> Int? {
        Range(m.range(at: g), in: s).flatMap { Int(s[$0]) }
    }
}

extension AppData {
    private var moodleBase: String { settings.moodleBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }

    func moodleURL(_ item: MoodleItem) -> URL? { URL(string: "\(moodleBase)/mod/\(item.module)/view.php?id=\(item.id)") }

    func moodleCourseURL(_ c: Course) -> URL? {
        c.moodleKey.flatMap { moodlePages[$0] }.flatMap { URL(string: "\(moodleBase)/course/view.php?id=\($0.id)") }
    }

    /// The course page's items by cube.
    func moodleItems(for c: Course) -> CubeItems {
        MoodleItems.byCube(c.moodleKey.flatMap { moodlePages[$0]?.items } ?? []) { k in
            c.tracks.first { $0.kind == k }?.perWeek ?? 1
        }
    }
}
