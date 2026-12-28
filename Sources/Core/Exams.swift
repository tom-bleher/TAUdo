import Foundation

/// Exam dates from Arazim (arazim-project.com), a student-run mirror of TAU's course catalog.
/// TAU exam dates usually aren't on Moodle.
enum Arazim {
    /// A semester's name, e.g. "2027a" for the one starting October 2026
    /// (TAU names an academic year after the year it ends; "a" is fall, "b" is spring). Names sort in time order.
    static func semester(start: Date) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ICS.defaultTimeZone
        let c = cal.dateComponents([.year, .month], from: start)
        let fall = c.month! >= 8 || c.month! == 1
        let year = c.year! + (c.month! >= 8 ? 1 : 0)
        return "\(year)\(fall ? "a" : "b")"
    }

    static func catalogURL(_ semester: String) -> URL { URL(string: "https://arazim-project.com/data/courses-\(semester).json")! }

    /// "0366110001 - חשבון…" → "03661100": a Moodle shortname starts with the course number and group.
    static func courseNumber(moodleKey: String) -> String? {
        let digits = moodleKey.prefix { $0.isNumber }
        return digits.count >= 8 ? String(digits.prefix(8)) : nil
    }

    private struct Course: Decodable { var exams: [Exam]? }
    private struct Exam: Decodable { var moed: String?; var date: String?; var hour: String?; var type: String? }

    /// One event per exam sitting, by Moodle course; a course the catalog has no exams for is left out. A course number in
    /// more than one Moodle course (two groups) is listed under each of them with the same uid; `AppData.deadlines()`
    /// keeps the one you track. An exam without a time is all-day, due at the end of its day.
    static func exams(catalog: Data, moodleKeys: some Sequence<String>) throws -> [String: [MoodleEvent]] {
        let courses = try JSONDecoder().decode([String: Course].self, from: catalog)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = ICS.defaultTimeZone
        var out: [String: [MoodleEvent]] = [:]
        for key in moodleKeys {
            guard let n = courseNumber(moodleKey: key), let exams = courses[n]?.exams else { continue }
            let events = exams.compactMap { x -> MoodleEvent? in
                guard let day = x.date, let moed = x.moed else { return nil }
                let hour = x.hour.flatMap { $0.isEmpty ? nil : $0 }
                f.dateFormat = hour == nil ? "dd/MM/yyyy" : "dd/MM/yyyy HH:mm"
                guard let at = f.date(from: hour.map { "\(day) \($0)" } ?? day) else { return nil }
                let what = x.type.flatMap { $0.isEmpty ? nil : $0 } ?? "בחינה"
                // A course can have a midterm and a final in the same moed: the date tells them apart.
                let id = day.split(separator: "/").reversed().joined(separator: "-")
                return MoodleEvent(uid: "arazim-\(n)-\(moed)-\(id)", summary: "\(what) מועד \(moed)", categories: [key],
                                   start: at, end: hour == nil ? at.addingTimeInterval(86400 - 1) : at, isAllDay: hour == nil)
            }
            if !events.isEmpty { out[key] = events }
        }
        return out
    }
}

extension AppData {
    /// Every known exam, oldest semester first.
    var exams: [MoodleEvent] { examsBySemester.sorted { $0.key < $1.key }.flatMap(\.value) }

    /// The catalogs to fetch, each with its Moodle courses: this semester's, and others that still have exams ahead.
    func examCatalogs(now: Date) -> [(semester: String, keys: Set<String>)] {
        let current = Arazim.semester(start: settings.semesterStart)
        // Every Moodle course in the feed, ignored ones too: which one an exam shows under is decided when listing.
        // And every one you're enrolled in: a course with nothing in Moodle's calendar has exams too.
        // Past courses only while this semester has exams of theirs (you put one away before the semester's end).
        let listed = Set((examsBySemester[current] ?? []).compactMap(\.courseKey))
        let past = pastCourseKeys
        let keys = Set(courses.compactMap(\.moodleKey)).union(events.compactMap(\.courseKey)).union(moodleCourseNames.keys).subtracting(past).union(past.intersection(listed))
        let others = examsBySemester.filter { $0.key != current && $0.value.contains { $0.end > now } }
        return ([(current, keys)] + others.sorted { $0.key < $1.key }.map { ($0.key, Set($0.value.compactMap(\.courseKey))) })
            .filter { !$0.1.isEmpty }
    }

    /// Takes a semester's exams from its catalog. A course the catalog has no exams for keeps its last known ones: better
    /// a date that may be out of date than an exam that disappears. Returns what changed among the upcoming ones, for alerts
    /// (nothing for a course's first exams).
    mutating func mergeExams(_ fresh: [String: [MoodleEvent]], semester: String, keys: Set<String>, now: Date) -> FeedChanges {
        let old = Dictionary(grouping: examsBySemester[semester] ?? []) { $0.courseKey ?? "" }
        var changes = FeedChanges()
        // Two Moodle groups of a course list the same exam: one alert.
        var seen = Set<String>()
        examsBySemester[semester] = keys.sorted().flatMap { key -> [MoodleEvent] in
            guard let before = old[key] else { return fresh[key] ?? [] }
            guard let new = fresh[key] else { return before }
            // The uid holds the date, so a moved exam is a new one: pair what's gone with what's new under the same name.
            let same = { (a: MoodleEvent, b: MoodleEvent) in a.uid == b.uid && a.start == b.start }
            let gone = before.filter { o in !new.contains { same($0, o) } }.sorted { $0.start < $1.start }
            let added = new.filter { n in !before.contains { same($0, n) } }.sorted { $0.start < $1.start }
            func tell(_ e: MoodleEvent, _ due: Date) -> Bool {
                due > now && !hiddenUIDs.contains(e.uid) && !ignoredCourseKeys.contains(key) && seen.insert(e.uid).inserted
            }
            for name in Set((gone + added).map(\.summary)).sorted() {
                let was = gone.filter { $0.summary == name }, are = added.filter { $0.summary == name }
                for (o, n) in zip(was, are) {
                    if hiddenUIDs.contains(o.uid) { hiddenUIDs.insert(n.uid) }
                    if tell(n, max(o.due, n.due)) { changes.moved.append(.init(event: n, from: o.due)) }
                }
                changes.added += are.dropFirst(was.count).filter { tell($0, $0.due) }
                changes.removed += was.dropFirst(are.count).filter { tell($0, $0.due) }
            }
            return new
        }
        return changes
    }

    /// Drops exams of semesters that are over.
    mutating func dropOldExams(now: Date) {
        let current = Arazim.semester(start: settings.semesterStart), since = min(settings.semesterStart, now)
        examsBySemester = examsBySemester.filter { $0.key == current || $0.value.contains { $0.end >= since } }
    }
}
