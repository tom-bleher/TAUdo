import Foundation

/// A lecture or recitation recording on Panopto, as listed by the course's Panopto block on Moodle.
struct Recording: Codable, Hashable, Sendable {
    var name: String
    var url: URL
}

/// The number of a session after its word: digits ("תרגול 7", "הרצאה מס' 3") or a Hebrew ordinal ("תרגול שביעי").
enum SessionNumber {
    /// Ordinals 1–13, masculine and feminine ("תרגול שני", "הרצאה שנייה"), longest first so "אחד עשר" wins over "אחד".
    private static let ordinals: [(String, Int)] = [
        ("שלושה עשר", 13), ("שלוש עשרה", 13), ("שנים עשר", 12), ("שתים עשרה", 12), ("אחד עשר", 11), ("אחת עשרה", 11),
        ("ראשונה", 1), ("ראשון", 1), ("שנייה", 2), ("שניה", 2), ("שני", 2), ("שלישית", 3), ("שלישי", 3),
        ("רביעית", 4), ("רביעי", 4), ("חמישית", 5), ("חמישי", 5), ("שישית", 6), ("שישי", 6),
        ("שביעית", 7), ("שביעי", 7), ("שמינית", 8), ("שמיני", 8), ("תשיעית", 9), ("תשיעי", 9), ("עשירית", 10), ("עשירי", 10),
    ]

    /// Two groups to follow a session word: the digits (not a date: "שיעור 20.10.26") or the ordinal (a whole word:
    /// "תרגול שני" but not "תרגול שנייםם").
    static let pattern = #"\s*(?:מס(?:פר|['׳".])?\s*|#\s*)?(?:(\d{1,2})(?!\d)(?![./]\d)|("#
        + ordinals.map(\.0).joined(separator: "|") + #")(?![\p{L}]))"#

    /// The number from a match of `pattern` whose groups start at `group`.
    static func value(_ m: NSTextCheckingResult, from group: Int, in s: String) -> Int? {
        if let g = Range(m.range(at: group), in: s) { return Int(s[g]) }
        guard let g = Range(m.range(at: group + 1), in: s) else { return nil }
        return ordinals.first { $0.0 == String(s[g]) }?.1
    }
}

enum Recordings {
    /// Only Panopto viewer links over https are kept: the list comes from a web page.
    static func valid(_ r: Recording) -> Bool {
        r.url.scheme == "https" && (r.url.host?.hasSuffix(".panopto.eu") == true || r.url.host?.hasSuffix(".panopto.com") == true)
    }

    private static let recitation = try! NSRegularExpression(pattern: #"תי?רגול|recitation|tutorial"#, options: .caseInsensitive)
    /// A word for a class session and its number ("הרצאה 5", "תרגול 07", "Lecture 12", "תרגול שביעי"), not a date ("שיעור 5.3").
    private static let keyed = try! NSRegularExpression(
        pattern: #"(הרצאה|שיעור|תי?רגול|lecture|lesson|class|recitation|tutorial)"# + SessionNumber.pattern, options: .caseInsensitive)
    /// A number leading the name ("07 - Course - …"), not a date ("05.03.2024 הרצאה", "12/03 Lecture").
    private static let leading = try! NSRegularExpression(pattern: #"^\s*(\d{1,2})(?!\d)(?![./-]\d)"#)

    /// Lecture or recitation: from the word the session number belongs to, else from anywhere in the name.
    /// ("הרצאה 5 - פתרון תרגול" is lecture 5.)
    static func kind(_ name: String) -> TrackKind {
        let word = matches(keyed, name).flatMap { Range($0.range(at: 1), in: name) }.map { String(name[$0]) }
        return matches(recitation, word ?? name) == nil ? .lecture : .recitation
    }

    /// The session number in a recording's name, or nil (dates and course numbers don't count).
    static func number(_ name: String) -> Int? {
        if let m = matches(keyed, name), let n = SessionNumber.value(m, from: 2, in: name), n > 0 { return n }
        if let m = matches(leading, name), let g = Range(m.range(at: 1), in: name), let n = Int(name[g]), n > 0 { return n }
        return nil
    }

    /// A recording and the cube it belongs to (nil: only listed on the course).
    struct Placed: Hashable {
        var recording: Recording
        var kind: TrackKind
        var number: Int?
    }

    /// Each recording's row and number. A course whose lecture recordings carry no numbers (all named after the course,
    /// or by weekday) has them numbered in date order: Panopto lists a folder newest first, or in its own order, which
    /// the numbered recordings show.
    static func placed(_ list: [Recording]) -> [Placed] {
        var out = list.map { Placed(recording: $0, kind: kind($0.name), number: number($0.name)) }
        guard !out.contains(where: { $0.kind == .lecture && $0.number != nil }) else { return out }
        let numbers = out.compactMap(\.number)
        let oldestFirst = numbers.count >= 2 && numbers.first! < numbers.last!
        let unnumbered = out.indices.filter { out[$0].kind == .lecture && out[$0].number == nil }
        for (n, i) in (oldestFirst ? unnumbered : unnumbered.reversed()).enumerated() { out[i].number = n + 1 }
        return out
    }

    /// Recordings by row kind and session number.
    static func byCube(_ list: [Recording]) -> [TrackKind: [Int: [Recording]]] {
        var out: [TrackKind: [Int: [Recording]]] = [:]
        for p in placed(list) { if let n = p.number { out[p.kind, default: [:]][n, default: []].append(p.recording) } }
        return out
    }

    /// For the course's menu: lectures, then recitations, each by number, then the rest by name.
    static func sorted(_ list: [Recording]) -> [Placed] {
        placed(list).sorted { a, b in
            switch (a.number, b.number) {
            case let (x?, y?) where x != y || a.kind != b.kind:
                return a.kind != b.kind ? a.kind == .lecture : x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.recording.name.localizedStandardCompare(b.recording.name) == .orderedAscending
            }
        }
    }

    /// A recording named only after its course ("0366110001 - חשבון …"): its number says more than its name.
    static func isCourseTitle(_ name: String) -> Bool { name.range(of: #"\d{8,}"#, options: .regularExpression) != nil }

    private static func matches(_ r: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
    }
}
