import Foundation

/// A TAU semester: its first and last day.
struct Semester: Equatable, Sendable {
    var start: Date
    var end: Date

    /// From tau.ac.il/calendar. Past these, `next` guesses and you set the dates.
    static let known = [
        Semester(start: Settings.day(2026, 10, 18), end: Settings.day(2027, 1, 18)),
        Semester(start: Settings.day(2027, 3, 9), end: Settings.day(2027, 6, 27)),
    ]

    /// The semester after the one starting on `start`: spring starts about 20 weeks after fall, fall about 33 after spring.
    static func next(after start: Date) -> Semester {
        // Well after it: a start set a few days off is still the same semester.
        if let s = known.first(where: { $0.start > Settings.weeks(8, after: start) }) { return s }
        var s = Settings()
        s.semesterStart = Settings.weeks(Arazim.semester(start: start).hasSuffix("a") ? 20 : 33, after: start)
        s.semesterEnd = s.semesterStart
        s.fitSemesterEnd()
        return Semester(start: s.semesterStart, end: s.semesterEnd)
    }
}

extension AppData {
    var nextSemester: Semester { .next(after: settings.semesterStart) }

    /// The next semester is about to start: time to ask for its dates and courses. (Not when classes end: during the exams
    /// you still use this semester's courses.)
    func isNewSemesterDue(now: Date) -> Bool { now > nextSemester.start.addingTimeInterval(-7 * 86400) }

    /// Starts a semester: sets its dates and moves the finished courses to the past ones, with their progress.
    /// Their exams stay listed (see `examsBySemester`).
    mutating func start(_ s: Semester, archiving finished: Set<UUID>) {
        // Last semester's enrolments: a course given again now would list its exams. The next submission check brings the new ones.
        if Arazim.semester(start: s.start) != Arazim.semester(start: settings.semesterStart) { moodleCourseNames = [:] }
        settings.semesterStart = s.start
        settings.semesterEnd = s.end
        settings.fitSemesterEnd()
        pastCourses += courses.filter { finished.contains($0.id) }
        courses.removeAll { finished.contains($0.id) }
    }

    /// Moodle courses with deadlines that aren't linked to a course yet, neither current nor past.
    var unlinkedCourseKeys: [String] {
        Set(deadlines().filter { $0.courseIndex == nil && !$0.isExtra }.compactMap(\.event.courseKey)).subtracting(pastCourseKeys).sorted()
    }

    /// Brings a past course back.
    mutating func restore(_ id: UUID) {
        courses += pastCourses.filter { $0.id == id }
        pastCourses.removeAll { $0.id == id }
    }

    /// Moodle courses of past courses: late deadlines there don't ask which course they are.
    var pastCourseKeys: Set<String> { Set(pastCourses.compactMap(\.moodleKey)).subtracting(courses.compactMap(\.moodleKey)) }
}
