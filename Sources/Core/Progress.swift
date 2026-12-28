import Foundation

/// A Moodle deadline, linked to a homework cube when its course and number can be matched.
struct Deadline: Identifiable, Hashable, Sendable {
    struct Cell: Hashable, Sendable { var track: Int; var index: Int }

    var event: MoodleEvent
    var courseIndex: Int?
    /// The matching homework cube.
    var cell: Cell?
    var isDone: Bool

    var id: String { event.uid }
    var due: Date { event.due }
    var title: String { Classifier.cleanTitle(event.summary) }
    /// Everything from Arazim is an exam, whatever its title ("בחינת ביניים מועד מ" has no word the classifier knows).
    var isExam: Bool { isArazim || Classifier.isExam(event.summary) }
    var isManual: Bool { event.uid.hasPrefix("manual-") }
    var isArazim: Bool { event.uid.hasPrefix("arazim-") }
    /// Not from the Moodle feed: added by hand or from Arazim.
    var isExtra: Bool { isManual || isArazim }
}

extension AppData {
    func courseIndex(for e: MoodleEvent) -> Int? {
        guard let key = e.courseKey else { return nil }
        return courses.firstIndex { $0.moodleKey == key }
    }

    /// Deadlines in the feed, minus courses you said aren't yours.
    var problemSets: [MoodleEvent] {
        events.filter { !($0.courseKey.map(ignoredCourseKeys.contains) ?? false) }
            .filter { Classifier.isProblemSet(summary: $0.summary, description: $0.description) }
    }

    /// Moodle courses in the feed (each Moodle course is one CATEGORIES value), excluding ignored and past ones.
    var moodleCourseKeys: [String] {
        Set(events.compactMap(\.courseKey)).subtracting(ignoredCourseKeys).subtracting(pastCourseKeys).sorted()
    }

    /// A new tracked course for a Moodle course, already linked, named like Moodle names it.
    mutating func addCourse(fromMoodle key: String) {
        guard !courses.contains(where: { $0.moodleKey == key }) else { return }
        var c = Course.standard(courseLabel(key))
        c.moodleKey = key
        courses.append(c)
    }

    /// The course's deadlines you haven't hidden that belong to a homework cube (by their number), as (cube index, event).
    private func homeworkEvents(course ci: Int) -> [(index: Int, event: MoodleEvent)] {
        guard let key = courses[ci].moodleKey,
              let hw = courses[ci].tracks.firstIndex(where: { $0.kind == .homework }) else { return [] }
        return problemSets.compactMap { e in
            guard e.courseKey == key, !hiddenUIDs.contains(e.uid), let n = Classifier.assignmentNumber(e.summary),
                  n <= courses[ci].tracks[hw].count else { return nil }
            return (n - 1, e)
        }
    }

    /// Homework cube index → Moodle deadline, per course. With duplicates (e.g. a late-submission box), the last due date
    /// wins: it places the class marker and is what the cube opens.
    func homeworkLinks(course ci: Int) -> [Int: MoodleEvent] {
        var out: [Int: MoodleEvent] = [:]
        for (i, e) in homeworkEvents(course: ci) where out[i].map({ $0.due <= e.due }) ?? true { out[i] = e }
        return out
    }

    func deadlines() -> [Deadline] {
        // Every deadline with a cube's number gets that cube, so submitting any of them fills it.
        var linked: [String: (Int, Int, Int)] = [:]  // uid → (course, track, cell)
        for ci in courses.indices {
            guard let hw = courses[ci].tracks.firstIndex(where: { $0.kind == .homework }) else { continue }
            for (i, e) in homeworkEvents(course: ci) { linked[e.uid] = (ci, hw, i) }
        }
        // An exam is listed under each Moodle group of its course: keep the one you track, else the first one shown.
        let tracked = Set((courses + pastCourses).compactMap(\.moodleKey))
        let shown = settings.fetchExams ? self.exams.filter { !($0.courseKey.map(ignoredCourseKeys.contains) ?? false) } : []
        let isTracked = { (e: MoodleEvent) in e.courseKey.map(tracked.contains) ?? false }
        var examUIDs = Set<String>()
        let exams = (shown.filter(isTracked) + shown.filter { !isTracked($0) }).filter { examUIDs.insert($0.uid).inserted }
        let moodle = (problemSets + exams).filter { !hiddenUIDs.contains($0.uid) }.map { e in
            // Done means submitted (ticked here or reported by Moodle), not "solved": when you study ahead,
            // a cube can be done long before this year's deadline is handed in.
            if let (ci, t, i) = linked[e.uid] {
                return Deadline(event: e, courseIndex: ci, cell: .init(track: t, index: i), isDone: doneUIDs.contains(e.uid))
            }
            return Deadline(event: e, courseIndex: courseIndex(for: e), cell: nil, isDone: doneUIDs.contains(e.uid))
        }
        let own = manual.map { m in
            // A past course isn't in the list any more: name it, or the deadline would show under "Other".
            Deadline(event: MoodleEvent(uid: m.uid, summary: m.title, categories: pastCourses.filter { $0.id == m.courseID }.map(\.name), start: m.due, end: m.due),
                     courseIndex: courses.firstIndex { $0.id == m.courseID }, cell: nil, isDone: doneUIDs.contains(m.uid))
        }
        return (moodle + own).sorted { $0.due < $1.due }
    }

    /// What the Deadlines tab and the menu bar list: exams have their own tab.
    /// (Reminders and the calendar include exams.)
    func dueDeadlines() -> [Deadline] {
        deadlines().filter { !$0.isExam }
    }

    /// Moodle deadlines that aren't ticked but may have been handed in, which only another submission check can tell: those
    /// of the last week that passed since the last check, and the upcoming ones too if you refreshed over an hour after it.
    func uncheckedSubmissions(now: Date, refreshed: Date?) -> [Deadline] {
        let checked = lastStatusCheck ?? .distantPast
        let since = max(checked, now.addingTimeInterval(-7 * 86400))
        let asked = refreshed.map { $0.timeIntervalSince(checked) > 3600 } ?? false
        return dueDeadlines().filter { !$0.isDone && !$0.isExtra && $0.due > since && ($0.due < now || asked) }
    }

    /// Applies Moodle "submitted" reports: marks newly submitted deadlines done, never undoes anything.
    /// Each deadline is applied once, so unticking one by hand sticks. Returns the deadlines it marked done.
    @discardableResult
    mutating func applySubmissions(_ ids: Set<Int>) -> [Deadline] {
        var marked: [Deadline] = []
        for d in deadlines() {
            guard let id = d.event.moodleEventID, ids.contains(id), !submittedIDs.contains(id) else { continue }
            submittedIDs.insert(id)
            if !d.isDone { setDone(d, true); marked.append(d) }
        }
        return marked
    }

    /// What changed in a feed refresh, for alerts.
    struct FeedChanges: Equatable {
        /// An event and when it was due before.
        struct Move: Equatable { var event: MoodleEvent; var from: Date }
        /// Upcoming deadlines that weren't in the feed before.
        var added: [MoodleEvent] = []
        /// Upcoming deadlines whose due time changed.
        var moved: [Move] = []
        /// Upcoming exams that are no longer listed.
        var removed: [MoodleEvent] = []
    }

    /// Whether a calendar from Moodle has nothing ahead and doesn't mention upcoming deadlines TAUdo knows: more likely a
    /// fault than every one of them deleted at once, and merging it would delete them here and in your calendar.
    /// (Deadlines you hide don't count, which is the way out if they really are gone.)
    func losesDeadlines(_ fresh: [MoodleEvent], now: Date) -> Bool {
        guard !fresh.contains(where: { $0.end > now }) else { return false }
        let ids = Set(fresh.map(\.uid)).union(hiddenUIDs)
        return problemSets.contains { $0.end > now && !ids.contains($0.uid) }
    }

    /// Moodle's export only looks back a few days, so keep earlier events from this semester:
    /// past homework stays linked to its cube and the class marker stays put. A past event missing from the part of
    /// the past the feed still covers (from its earliest event on) was deleted or replaced (e.g. by an extension): dropped.
    @discardableResult
    mutating func mergeFeed(_ fresh: [MoodleEvent], now: Date) -> FeedChanges {
        let old = Dictionary(events.map { ($0.uid, $0) }, uniquingKeysWith: { a, _ in a })
        var changes = FeedChanges()
        // The first sync has nothing to compare with: don't announce the whole semester.
        if !old.isEmpty {
            let ignored = ignoredCourseKeys
            for e in fresh where e.due > now && Classifier.isProblemSet(summary: e.summary, description: e.description)
                && !(e.courseKey.map(ignored.contains) ?? false) {
                if let o = old[e.uid] {
                    if abs(o.due.timeIntervalSince(e.due)) > 60 { changes.moved.append(.init(event: e, from: o.due)) }
                } else {
                    changes.added.append(e)
                }
            }
        }
        let ids = Set(fresh.map(\.uid))
        let covered = min(now, fresh.map(\.end).min() ?? now)
        let kept = events.filter { !ids.contains($0.uid) && $0.end < covered && $0.end >= settings.semesterStart }
        events = (fresh + kept).sorted { $0.start < $1.start }
        return changes
    }

    /// Marks a deadline submitted (or not). Submitting also fills its homework cube; unticking leaves the cube alone.
    mutating func setDone(_ d: Deadline, _ done: Bool) {
        if done { doneUIDs.insert(d.id) } else { doneUIDs.remove(d.id) }
        if done, let ci = d.courseIndex, let c = d.cell, [.empty, .todo].contains(courses[ci].tracks[c.track].cells[c.index]) {
            courses[ci].tracks[c.track].cells[c.index] = .done
        }
    }
}

enum Pacing {
    /// How many sessions of this track the class has held by `now`.
    /// Homework uses Moodle due dates when linked; everything else is estimated from the weekly rate,
    /// plus the track's manual offset (for holidays and cancelled classes).
    static func classPosition(_ t: Track, links: [Int: MoodleEvent], settings s: Settings, now: Date) -> Int {
        let base: Int
        if t.kind == .homework, !links.isEmpty {
            // Last homework already due; if none is in the feed, the class is just before the first upcoming one.
            base = links.filter { $0.value.due <= now }.keys.max().map { $0 + 1 } ?? links.keys.min() ?? 0
        } else {
            base = sessions(perWeek: t.perWeek, from: s.semesterStart, to: min(now, s.semesterEnd))
        }
        return min(t.count, max(0, base + t.classOffset))
    }

    /// Sessions held between start and `to`, counting the first session on day one.
    static func sessions(perWeek: Int, from start: Date, to: Date) -> Int {
        guard to > start, perWeek > 0 else { return 0 }
        let weeks = to.timeIntervalSince(start) / (7 * 86400)
        return Int((weeks * Double(perWeek)).rounded(.up))
    }

    /// The furthest item you've got past (done / revisit / skipped).
    static func yourPosition(_ t: Track) -> Int {
        (t.cells.lastIndex { $0.isPassed } ?? -1) + 1
    }

    /// Where you should be: the class position, or for self-study a straight line to the target date.
    static func plannedPosition(_ t: Track, course: Course, classPos: Int, settings s: Settings, now: Date) -> Int {
        guard s.selfStudy, course.pace == .selfStudy else { return classPos }
        let target = course.targetDate ?? s.semesterEnd
        guard target > s.semesterStart else { return t.count }
        let f = min(1, max(0, now.timeIntervalSince(s.semesterStart) / target.timeIntervalSince(s.semesterStart)))
        return Int((f * Double(t.count)).rounded(.down))
    }

    static func completion(_ c: Course) -> (done: Int, total: Int) {
        let cells = c.tracks.flatMap(\.cells).filter { $0 != .skipped }
        return (cells.filter { $0 == .done }.count, cells.count)
    }
}
