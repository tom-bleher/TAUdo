import Foundation

/// A cube's state; a click moves to the next one.
enum CellState: String, Codable, CaseIterable, Sendable {
    case empty = "", done, todo, revisit, skipped

    var next: CellState { let all = Self.allCases; return all[(all.firstIndex(of: self)! + 1) % all.count] }
    var label: String {
        switch self {
        case .empty: String(localized: "Not done")
        case .done: String(localized: "Done")
        case .todo: String(localized: "To do")
        case .revisit: String(localized: "Revisit")
        case .skipped: String(localized: "Skipped")
        }
    }
    /// Counts as "got past this item" when measuring how far you are.
    var isPassed: Bool { self == .done || self == .revisit || self == .skipped }

    /// Unknown values (e.g. from a newer version) read as not done instead of failing the whole file.
    init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .empty }
}

enum TrackKind: String, Codable, CaseIterable, Sendable {
    case lecture, recitation, homework, other

    var label: String {
        switch self {
        case .lecture: String(localized: "Lecture")
        case .recitation: String(localized: "Recitation")
        case .homework: String(localized: "Homework")
        case .other: String(localized: "Other")
        }
    }

    init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .other }
}

struct Track: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var kind: TrackKind
    var cells: [CellState]
    /// Class sessions per week, used to estimate where the class is.
    var perWeek: Int
    /// Manual correction (holidays, cancelled classes) added to the computed class position.
    var classOffset: Int = 0

    init(name: String, kind: TrackKind, count: Int, perWeek: Int, cells: [CellState] = []) {
        self.name = name; self.kind = kind; self.perWeek = perWeek
        self.cells = Array((cells + Array(repeating: .empty, count: max(0, count - cells.count))).prefix(count))
    }

    /// Row label in the panel.
    var shortName: String {
        switch kind {
        case .lecture: String(localized: "Lec", comment: "Short row label for lectures")
        case .recitation: String(localized: "Rec", comment: "Short row label for recitations")
        case .homework: String(localized: "HW", comment: "Short row label for homework")
        case .other: String(name.prefix(4))
        }
    }

    var count: Int {
        get { cells.count }
        set { cells = Array((cells + Array(repeating: .empty, count: max(0, newValue - cells.count))).prefix(max(0, newValue))) }
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decodeIfPresent(TrackKind.self, forKey: .kind) ?? .other
        cells = try c.decodeIfPresent([CellState].self, forKey: .cells) ?? []
        perWeek = try c.decodeIfPresent(Int.self, forKey: .perWeek) ?? 1
        classOffset = try c.decodeIfPresent(Int.self, forKey: .classOffset) ?? 0
    }
}

enum Pace: String, Codable, CaseIterable, Sendable {
    /// Follow the class; anything the class has covered that you haven't is "behind".
    case withClass
    /// Study at your own pace toward a target date; the class position is shown for reference.
    case selfStudy

    var label: String { self == .withClass ? String(localized: "With class") : String(localized: "Self-study") }

    init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .withClass }
}

struct Course: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var pace: Pace = .withClass
    /// Moodle course shortname (the CATEGORIES value in the iCal export).
    var moodleKey: String?
    /// Self-study target: finish everything by this date (defaults to the semester end).
    var targetDate: Date?
    /// Course folder; defaults to <coursework folder>/<course name>.
    var folder: String?
    var tracks: [Track]

    init(name: String, pace: Pace = .withClass, tracks: [Track]) {
        self.name = name; self.pace = pace; self.tracks = tracks
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        pace = try c.decodeIfPresent(Pace.self, forKey: .pace) ?? .withClass
        moodleKey = try c.decodeIfPresent(String.self, forKey: .moodleKey)
        targetDate = try c.decodeIfPresent(Date.self, forKey: .targetDate)
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
    }

    /// Lecture / Recitation / Homework rows for a 13-week TAU semester (2 lectures a week).
    static func standard(_ name: String, pace: Pace = .withClass, lectures: String = "", recitations: String = "", homework: String = "", lectureCount: Int = 26) -> Course {
        Course(name: name, pace: pace, tracks: [
            Track(name: TrackKind.lecture.label, kind: .lecture, count: lectureCount, perWeek: 2, cells: seed(lectures)),
            Track(name: TrackKind.recitation.label, kind: .recitation, count: 13, perWeek: 1, cells: seed(recitations)),
            Track(name: TrackKind.homework.label, kind: .homework, count: 13, perWeek: 1, cells: seed(homework)),
        ])
    }

    /// Cube states from a string, for sample data: d=done t=todo r=revisit s=skipped .=empty
    static func seed(_ s: String) -> [CellState] {
        s.map { ["d": .done, "t": .todo, "r": .revisit, "s": .skipped][$0] ?? .empty }
    }
}

/// What the menu bar shows next to the icon.
enum MenuBarContent: String, Codable, CaseIterable, Sendable {
    /// The icon alone.
    case icon
    /// Time left until the next deadline ("2d").
    case timeLeft
    /// The next deadline and the time left ("Calculus HW 4 · 2d").
    case deadline

    init(from d: Decoder) throws { self = Self(rawValue: try d.singleValueContainer().decode(String.self)) ?? .deadline }
}

struct Settings: Codable, Hashable, Sendable {
    var exportURL: String = ""
    /// The current academic year lives at the root; past years move to /<year>.
    var moodleBaseURL: String = "https://moodle.tau.ac.il"
    var semesterStart: Date = Semester.known[0].start
    var semesterEnd: Date = Semester.known[0].end
    var refreshMinutes: Int = 60
    var calendarSync: Bool = false
    var calendarName: String = "Moodle"
    var calendarID: String?
    /// Also put lectures/recitations/other Moodle events in the calendar, not just deadlines.
    var calendarIncludesAllEvents: Bool = true
    var notifications: Bool = true
    /// Minutes before a deadline to remind you (only while it's not done).
    var reminderMinutes: [Int] = [24 * 60, 3 * 60]
    /// Alert when Moodle posts a new deadline or moves one.
    var alertChanges: Bool = true
    /// Morning summary of today's and tomorrow's deadlines (hour of day; nil = off).
    var digestHour: Int? = 8
    /// Folder holding one subfolder per course (named like the course), where the bookmark files downloaded course files.
    var courseworkFolder: String = ""
    /// Secret baked into the sync bookmark, so other web pages can't send taudo://sync data.
    var syncKey: String = UUID().uuidString
    /// List deadlines that have already passed (hidden by default).
    var showOverdue: Bool = false
    /// What sits next to the menu bar icon.
    var menuBar: MenuBarContent = .deadline
    /// Deadlines listed in the panel before "more…".
    var listLimit: Int = 8
    /// Add exam dates from Arazim's public course catalog.
    var fetchExams: Bool = true
    var notificationSound: Bool = true
    /// Lets courses be studied at your own pace instead of with the class (off: every course follows the class).
    var selfStudy: Bool = false

    init() {}

    private enum LegacyKeys: String, CodingKey { case menuBarShowsNext }

    static func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ICS.defaultTimeZone
        return cal.date(from: DateComponents(year: y, month: m, day: d))!
    }

    /// After the semester's start moves: keep the end within one semester of it (after it, at most 20 weeks on),
    /// else guess a 13-week TAU semester. So moving the start to another semester moves the end along.
    mutating func fitSemesterEnd(maxWeeks: Int = 20) {
        if semesterEnd <= semesterStart || semesterEnd > Self.weeks(maxWeeks, after: semesterStart) {
            semesterEnd = Self.weeks(13, after: semesterStart)
        }
    }

    static func weeks(_ n: Int, after date: Date) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ICS.defaultTimeZone
        return cal.date(byAdding: .weekOfYear, value: n, to: date)!
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let z = Settings()
        exportURL = try c.decodeIfPresent(String.self, forKey: .exportURL) ?? z.exportURL
        moodleBaseURL = try c.decodeIfPresent(String.self, forKey: .moodleBaseURL) ?? z.moodleBaseURL
        semesterStart = try c.decodeIfPresent(Date.self, forKey: .semesterStart) ?? z.semesterStart
        semesterEnd = try c.decodeIfPresent(Date.self, forKey: .semesterEnd) ?? z.semesterEnd
        // An end before the start (moved before this was kept in step) would put every class marker at 0.
        if semesterEnd <= semesterStart { fitSemesterEnd() }
        refreshMinutes = try c.decodeIfPresent(Int.self, forKey: .refreshMinutes) ?? z.refreshMinutes
        calendarSync = try c.decodeIfPresent(Bool.self, forKey: .calendarSync) ?? z.calendarSync
        calendarName = try c.decodeIfPresent(String.self, forKey: .calendarName) ?? z.calendarName
        calendarID = try c.decodeIfPresent(String.self, forKey: .calendarID)
        calendarIncludesAllEvents = try c.decodeIfPresent(Bool.self, forKey: .calendarIncludesAllEvents) ?? z.calendarIncludesAllEvents
        notifications = try c.decodeIfPresent(Bool.self, forKey: .notifications) ?? z.notifications
        reminderMinutes = try c.decodeIfPresent([Int].self, forKey: .reminderMinutes) ?? z.reminderMinutes
        alertChanges = try c.decodeIfPresent(Bool.self, forKey: .alertChanges) ?? z.alertChanges
        digestHour = c.contains(.digestHour) ? try c.decodeIfPresent(Int.self, forKey: .digestHour) : z.digestHour
        // Before 0.3 this was a switch ("menuBarShowsNext"): off meant the icon alone.
        let legacy = try d.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .menuBarShowsNext)
        menuBar = try c.decodeIfPresent(MenuBarContent.self, forKey: .menuBar) ?? (legacy == false ? .icon : z.menuBar)
        listLimit = try c.decodeIfPresent(Int.self, forKey: .listLimit) ?? z.listLimit
        fetchExams = try c.decodeIfPresent(Bool.self, forKey: .fetchExams) ?? z.fetchExams
        notificationSound = try c.decodeIfPresent(Bool.self, forKey: .notificationSound) ?? z.notificationSound
        showOverdue = try c.decodeIfPresent(Bool.self, forKey: .showOverdue) ?? z.showOverdue
        selfStudy = try c.decodeIfPresent(Bool.self, forKey: .selfStudy) ?? z.selfStudy
        courseworkFolder = try c.decodeIfPresent(String.self, forKey: .courseworkFolder) ?? z.courseworkFolder
        syncKey = try c.decodeIfPresent(String.self, forKey: .syncKey) ?? z.syncKey
    }
}

extension AppData {
    /// The course's folder if it exists: its own setting, else <coursework folder>/<name>.
    func folder(for c: Course) -> URL? {
        let path = (c.folder?.isEmpty == false ? c.folder! : (settings.courseworkFolder as NSString).appendingPathComponent(c.name))
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue ? url : nil
    }

    /// The course's pace: with the class unless self-study is turned on.
    func pace(_ c: Course) -> Pace { settings.selfStudy ? c.pace : .withClass }

    /// Where a Moodle event opens: its activity page from the bookmark (by event, else by name on its course page), else a
    /// Moodle link in its description, else Moodle's calendar on its day (which links to the activity). nil for exams from
    /// Arazim and your own deadlines.
    func moodleURL(for e: MoodleEvent) -> URL? {
        let id = e.moodleEventID
        if let u = id.flatMap({ moodleLinks[String($0)] }).flatMap(URL.init(string:)) { return u }
        if id != nil, let items = e.courseKey.flatMap({ moodlePages[$0] })?.items.filter({ $0.matches(e) }),
           let item = items.first(where: \.isSubmission) ?? items.first { return moodleURL(item) }
        if let u = e.url.flatMap(URL.init(string:)) { return u }
        guard let id else { return nil }
        let base = settings.moodleBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "\(base)/calendar/view.php?view=day&time=\(Int(e.start.timeIntervalSince1970))#event_\(id)")
    }

    /// The course's Panopto recordings (from its linked Moodle course).
    func recordings(for c: Course) -> [Recording] {
        c.moodleKey.flatMap { recordings[$0] } ?? []
    }

    /// Display name for a Moodle course key: the linked course, else Moodle's full name, else the key.
    func courseLabel(_ key: String?) -> String {
        guard let key else { return String(localized: "Other") }
        return (courses + pastCourses).first { $0.moodleKey == key }?.name ?? Self.readableName(moodleCourseNames[key] ?? key)
    }

    /// Significant words of a course name for matching: words of 3+ letters plus anything with a digit
    /// ("1", "1א"), so "Physics 1" and "Physics 2" stay different.
    static func nameWords(_ s: String) -> Set<String> {
        Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { ($0.count > 2 || $0.contains(where: \.isNumber)) && !["for", "the", "and"].contains($0) })
    }

    /// The tracked course a Moodle course name belongs to: an exact link first, else the one course whose
    /// name's words all appear in it. nil if none or ambiguous.
    func course(matching moodleName: String) -> Int? {
        let readable = Self.readableName(moodleName)
        if let i = courses.firstIndex(where: { c in
            c.moodleKey.map { Self.readableName($0) == readable || Self.readableName(moodleCourseNames[$0] ?? "") == readable } ?? false
        }) { return i }
        let target = Self.nameWords(moodleName)
        let hits = courses.indices.filter { let w = Self.nameWords(courses[$0].name); return !w.isEmpty && w.isSubset(of: target) }
        return hits.count == 1 ? hits[0] : nil
    }

    /// TAU course names look like "0321213001 - שיטות בפיזיקה עיונית 1" or "Hebrew name - English name":
    /// drop the leading course code, and prefer the English part when there is one.
    static func readableName(_ full: String) -> String {
        let parts = full.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.allSatisfy(\.isNumber) }
        guard !parts.isEmpty else { return full }
        return parts.last(where: { $0.contains { $0.isASCII && $0.isLetter } }) ?? parts.joined(separator: " - ")
    }
}

/// An exam or deadline you add yourself.
struct ManualDeadline: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var title: String
    var due: Date
    var courseID: UUID?

    var uid: String { "manual-\(id.uuidString)" }

    /// A starting date for a new one: two weeks from today at 9:00.
    static func suggestedDue(now: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.startOfDay(for: now).addingTimeInterval(14 * 86400 + 9 * 3600)
    }
}

/// Everything persisted to ~/Library/Application Support/TAUdo/state.json.
struct AppData: Codable, Sendable {
    var courses: [Course]
    var settings = Settings()
    /// Last successfully fetched Moodle feed (kept so the app works offline).
    var events: [MoodleEvent] = []
    var lastSync: Date?
    /// Exam dates from Arazim by semester ("2027a"), and when they were last fetched. The last semester's stay when a new
    /// one starts: its second sittings (מועד ב) come later.
    var examsBySemester: [String: [MoodleEvent]] = [:]
    var examsFetched: Date?
    /// Deadlines you submitted (ticked, or reported by Moodle).
    var doneUIDs: Set<String> = []
    /// Moodle event IDs Moodle reported as submitted (only ever upgrades a cube to done).
    var submittedIDs: Set<Int> = []
    /// Deadlines hidden from the list (e.g. not actually yours to do).
    var hiddenUIDs: Set<String> = []
    var manual: [ManualDeadline] = []
    /// Moodle courses you said aren't yours: their deadlines are ignored.
    var ignoredCourseKeys: Set<String> = []
    /// Courses of earlier semesters, with their progress.
    var pastCourses: [Course] = []
    /// Finished the welcome window.
    var onboarded = false
    /// Course downloads whose files may still arrive in ~/Downloads.
    var downloads: [DownloadManifest] = []
    /// Moodle course shortname → full name (sent by the sync bookmark).
    var moodleCourseNames: [String: String] = [:]
    /// Last time the TAUdo sync bookmarklet reported submission status.
    var lastStatusCheck: Date?
    /// The browser extension reports submissions by itself: nothing to click.
    var usesExtension = false
    /// Panopto recordings by Moodle course shortname (sent by the sync bookmark).
    var recordings: [String: [Recording]] = [:]
    /// Moodle event ID → its activity page (sent by the sync bookmark; the export has no links).
    var moodleLinks: [String: String] = [:]
    /// Moodle course shortname → its course page (sent by the sync bookmark).
    var moodlePages: [String: MoodleCoursePage] = [:]

    init(courses: [Course]) { self.courses = courses }

    private enum SettingKeys: String, CodingKey { case selfStudy }
    private enum LegacyKeys: String, CodingKey { case exams }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        courses = try c.decodeIfPresent([Course].self, forKey: .courses) ?? []
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        // Before the setting existed self-study was always available: keep it on for anyone already using it.
        if (try? c.nestedContainer(keyedBy: SettingKeys.self, forKey: .settings))?.contains(.selfStudy) != true {
            settings.selfStudy = courses.contains { $0.pace == .selfStudy }
        }
        events = try c.decodeIfPresent([MoodleEvent].self, forKey: .events) ?? []
        lastSync = try c.decodeIfPresent(Date.self, forKey: .lastSync)
        examsBySemester = try c.decodeIfPresent([String: [MoodleEvent]].self, forKey: .examsBySemester) ?? [:]
        // Before 0.8 there was one list, of the semester in Settings.
        if let old = try d.container(keyedBy: LegacyKeys.self).decodeIfPresent([MoodleEvent].self, forKey: .exams), !old.isEmpty {
            examsBySemester[Arazim.semester(start: settings.semesterStart)] = old
        }
        examsFetched = try c.decodeIfPresent(Date.self, forKey: .examsFetched)
        doneUIDs = try c.decodeIfPresent(Set<String>.self, forKey: .doneUIDs) ?? []
        submittedIDs = try c.decodeIfPresent(Set<Int>.self, forKey: .submittedIDs) ?? []
        hiddenUIDs = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenUIDs) ?? []
        manual = try c.decodeIfPresent([ManualDeadline].self, forKey: .manual) ?? []
        ignoredCourseKeys = try c.decodeIfPresent(Set<String>.self, forKey: .ignoredCourseKeys) ?? []
        downloads = try c.decodeIfPresent([DownloadManifest].self, forKey: .downloads) ?? []
        pastCourses = try c.decodeIfPresent([Course].self, forKey: .pastCourses) ?? []
        usesExtension = try c.decodeIfPresent(Bool.self, forKey: .usesExtension) ?? false
        // States from before the welcome window existed already have courses: don't onboard them again.
        onboarded = try c.decodeIfPresent(Bool.self, forKey: .onboarded) ?? !courses.isEmpty
        lastStatusCheck = try c.decodeIfPresent(Date.self, forKey: .lastStatusCheck)
        moodleCourseNames = try c.decodeIfPresent([String: String].self, forKey: .moodleCourseNames) ?? [:]
        recordings = try c.decodeIfPresent([String: [Recording]].self, forKey: .recordings) ?? [:]
        moodleLinks = try c.decodeIfPresent([String: String].self, forKey: .moodleLinks) ?? [:]
        moodlePages = try c.decodeIfPresent([String: MoodleCoursePage].self, forKey: .moodlePages) ?? [:]
    }

    /// A fresh install starts empty; the welcome window creates courses from Moodle.
    static var initial: AppData { AppData(courses: []) }
}
