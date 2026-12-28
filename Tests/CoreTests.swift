import JavaScriptCore
import XCTest

final class ICSTests: XCTestCase {
    let sample = [
        "BEGIN:VCALENDAR", "PRODID:-//Moodle Pty Ltd//NONSGML Moodle Version 2024100700//EN",
        "BEGIN:VEVENT", "UID:4242@moodle.tau.ac.il",
        "SUMMARY:תרגיל בית 3 - טורי פורייה\\, חלק א is due",
        "DESCRIPTION:הגשה ב-PDF\\nראו https://moodle.tau.ac.il/2026/mod/assign/view.php?id=77 לפ",
        " רטים",
        "CLASS:PUBLIC", "LAST-MODIFIED:20261101T100000Z",
        "DTSTART:20261125T215900Z", "DTEND:20261125T215900Z",
        "CATEGORIES:0321-2113-01",
        "BEGIN:VALARM", "TRIGGER:-PT15M", "DESCRIPTION:ignore me", "END:VALARM",
        "END:VEVENT",
        "BEGIN:VEVENT", "UID:4243@moodle.tau.ac.il", "SUMMARY:תרגול 4",
        "DTSTART;TZID=Asia/Jerusalem:20261126T140000", "DTEND;TZID=Asia/Jerusalem:20261126T150000",
        "END:VEVENT",
        "BEGIN:VEVENT", "UID:4244@moodle.tau.ac.il", "SUMMARY:Holiday", "DTSTART;VALUE=DATE:20261201", "END:VEVENT",
        "BEGIN:VEVENT", "SUMMARY:no uid, dropped", "DTSTART:20261201T000000Z", "END:VEVENT",
        "END:VCALENDAR",
    ].joined(separator: "\r\n")

    func testParse() throws {
        let ev = ICS.parse(sample)
        XCTAssertEqual(ev.count, 3)
        let hw = ev[0]
        XCTAssertEqual(hw.summary, "תרגיל בית 3 - טורי פורייה, חלק א is due")
        XCTAssertEqual(hw.courseKey, "0321-2113-01")
        XCTAssertEqual(hw.moodleEventID, 4242)
        XCTAssertTrue(hw.description.hasSuffix("לפרטים"), "folded line joined")
        XCTAssertTrue(hw.description.contains("\n"))
        XCTAssertEqual(hw.url, "https://moodle.tau.ac.il/2026/mod/assign/view.php?id=77")
        XCTAssertEqual(hw.due, ISO8601DateFormatter().date(from: "2026-11-25T21:59:00Z"))
        // Israel is UTC+2 in November.
        XCTAssertEqual(ev[1].start, ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z"))
        XCTAssertTrue(ev[2].isAllDay)
    }
}

final class ClassifierTests: XCTestCase {
    func testProblemSets() {
        for s in ["תרגיל בית 3 is due", "Problem Set 4 is due", "HW 2", "מטלה 1", "בוחן אמצע", "Exam A", "מבחן מועד א"] {
            XCTAssertTrue(Classifier.isProblemSet(summary: s), s)
        }
        for s in ["תרגול 4", "הרצאה 12", "Lecture 3", "Zoom office hours"] {
            XCTAssertFalse(Classifier.isProblemSet(summary: s), s)
        }
    }

    /// A class session named after the homework it covers isn't a deadline, unless something is handed in there.
    func testSessionsAboutHomework() {
        for s in ["תרגול 5 - פתרון תרגיל בית 4", "הרצאה 3 - הסבר על תרגיל 2", "Recitation 5 - HW 4 solutions"] {
            XCTAssertFalse(Classifier.isProblemSet(summary: s), s)
        }
        for s in ["תרגול 5 - הגשת תרגיל בית 4", "Recitation 5 - HW 4 due", "יש להגיש את 'תרגול 3 - תרגיל בית'"] {
            XCTAssertTrue(Classifier.isProblemSet(summary: s), s)
        }
    }

    func testNumbers() {
        XCTAssertEqual(Classifier.assignmentNumber("תרגיל בית 3 - טורי פורייה is due"), 3)
        XCTAssertEqual(Classifier.assignmentNumber("תרגיל מס' 12"), 12)
        XCTAssertEqual(Classifier.assignmentNumber("Problem Set 05 is due"), 5)
        XCTAssertEqual(Classifier.assignmentNumber("HW #4"), 4)
        XCTAssertEqual(Classifier.assignmentNumber("גיליון 2"), 2)
        XCTAssertNil(Classifier.assignmentNumber("תרגול 4"))
        XCTAssertNil(Classifier.assignmentNumber("Exam 2026"))
    }

    func testCleanTitle() {
        XCTAssertEqual(Classifier.cleanTitle("Problem Set 4 is due"), "Problem Set 4")
        XCTAssertEqual(Classifier.cleanTitle("תרגיל 2 - יש להגיש"), "תרגיל 2")
        XCTAssertTrue(Classifier.isExam("בוחן אמצע") == false && Classifier.isExam("מבחן מועד א"))
    }
}

final class ProgressTests: XCTestCase {
    let now = ISO8601DateFormatter().date(from: "2026-11-24T10:00:00Z")!

    func testDeadlinesLinkToCubes() {
        let d = Demo.data(now: now)
        let dl = d.deadlines()
        // Methods (course 0) HW 7 was seeded "t" (to do) → linked, not done; HW 8 linked too.
        let hw7 = dl.first { $0.title == "תרגיל בית 7" }!
        XCTAssertEqual(hw7.courseIndex, 0)
        XCTAssertEqual(hw7.cell?.index, 6)
        XCTAssertFalse(hw7.isDone)
        XCTAssertFalse(dl.contains { $0.title.hasPrefix("הרצאה") }, "lectures aren't deadlines")
        XCTAssertTrue(dl.contains { $0.isManual && $0.title == "מבחן אמצע" })
        XCTAssertEqual(dl.map(\.due), dl.map(\.due).sorted())
    }

    func testSubmissionsApplyOnce() {
        var d = Demo.data(now: now)
        d.applySubmissions([9002])   // Methods HW 8
        XCTAssertEqual(d.courses[0].tracks[2].cells[7], .done)
        XCTAssertTrue(d.deadlines().first { $0.event.moodleEventID == 9002 }!.isDone)
        // Untick by hand; the same report must not re-tick it. The cube keeps its state.
        d.setDone(d.deadlines().first { $0.event.moodleEventID == 9002 }!, false)
        d.applySubmissions([9002])
        XCTAssertFalse(d.deadlines().first { $0.event.moodleEventID == 9002 }!.isDone)
        XCTAssertEqual(d.courses[0].tracks[2].cells[7], .done)
        // An exam has no cube: it is tracked by UID instead.
        d.applySubmissions([9006])
        XCTAssertTrue(d.doneUIDs.contains("9006@moodle.tau.ac.il"))
    }

    func testClassPosition() {
        var s = Settings()
        s.semesterStart = Settings.day(2026, 10, 18)
        let lec = Track(name: "Lecture", kind: .lecture, count: 25, perWeek: 2)
        // 5 weeks + ~2.4 days after start → ceil(5.35 * 2) = 11 lectures held.
        XCTAssertEqual(Pacing.classPosition(lec, links: [:], settings: s, now: s.semesterStart.addingTimeInterval((35 + 2.4) * 86400)), 11)
        var shifted = lec; shifted.classOffset = -2
        XCTAssertEqual(Pacing.classPosition(shifted, links: [:], settings: s, now: s.semesterStart.addingTimeInterval((35 + 2.4) * 86400)), 9)
        XCTAssertEqual(Pacing.classPosition(lec, links: [:], settings: s, now: s.semesterStart.addingTimeInterval(-86400)), 0)
        XCTAssertEqual(Pacing.classPosition(lec, links: [:], settings: s, now: Settings.day(2027, 6, 1)), 25)

        let hw = Track(name: "Homework", kind: .homework, count: 13, perWeek: 1)
        let e = { (days: Double) in MoodleEvent(uid: "x", summary: "", start: self.now.addingTimeInterval(days * 86400), end: self.now.addingTimeInterval(days * 86400)) }
        XCTAssertEqual(Pacing.classPosition(hw, links: [0: e(-10), 1: e(-3), 2: e(4)], settings: s, now: now), 2)
    }

    func testYouVsClass() {
        let t = Track(name: "L", kind: .lecture, count: 10, perWeek: 2, cells: Course.seed("ddd.r..s"))
        XCTAssertEqual(Pacing.yourPosition(t), 8)
        var c = Course(name: "c", pace: .selfStudy, tracks: [t])
        var s = Settings()
        s.semesterStart = Settings.day(2026, 10, 1)
        c.targetDate = Settings.day(2026, 10, 11)
        XCTAssertEqual(Pacing.plannedPosition(t, course: c, classPos: 3, settings: s, now: Settings.day(2026, 10, 6)), 3, "self-study off")
        s.selfStudy = true
        XCTAssertEqual(Pacing.plannedPosition(t, course: c, classPos: 3, settings: s, now: Settings.day(2026, 10, 6)), 5)
        c.pace = .withClass
        XCTAssertEqual(Pacing.plannedPosition(t, course: c, classPos: 3, settings: s, now: Settings.day(2026, 10, 6)), 3)
    }

    func testSelfStudySettingMigrates() throws {
        let raw = { (pace: String, setting: String) in
            Data(#"{"settings":{\#(setting)},"courses":[{"name":"X","pace":"\#(pace)","tracks":[]}]}"#.utf8)
        }
        XCTAssertTrue(try JSONDecoder().decode(AppData.self, from: raw("selfStudy", "")).settings.selfStudy, "already in use: stays on")
        XCTAssertFalse(try JSONDecoder().decode(AppData.self, from: raw("withClass", "")).settings.selfStudy)
        XCTAssertFalse(try JSONDecoder().decode(AppData.self, from: raw("selfStudy", #""selfStudy":false"#)).settings.selfStudy, "explicit off wins")
    }
}

final class PersistenceTests: XCTestCase {
    /// The semester's end follows its start into another semester, and is 13 weeks on even across daylight saving.
    func testSemesterEndFollowsStart() throws {
        var s = Settings()
        s.semesterStart = Settings.day(2026, 10, 18); s.semesterEnd = Settings.day(2027, 1, 17)
        s.fitSemesterEnd()
        XCTAssertEqual(s.semesterEnd, Settings.day(2027, 1, 17), "within the semester: kept")
        s.semesterStart = Settings.day(2027, 3, 14)
        s.fitSemesterEnd()
        XCTAssertEqual(s.semesterEnd, Settings.day(2027, 6, 13), "start moved past the end")
        s.semesterStart = Settings.day(2026, 10, 18)
        s.fitSemesterEnd()
        XCTAssertEqual(s.semesterEnd, Settings.day(2027, 1, 17), "start moved far back")
        let raw = #"{"semesterStart":"2027-03-13T22:00:00Z","semesterEnd":"2027-01-16T22:00:00Z"}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(Settings.self, from: Data(raw.utf8)).semesterEnd, Settings.day(2027, 6, 13), "saved end before start")
    }

    func testDecodesOldOrPartialState() throws {
        let raw = #"{"courses":[{"name":"X","tracks":[{"name":"Lecture","cells":["done"]}]}],"settings":{"exportURL":"u"}}"#
        let d = try JSONDecoder().decode(AppData.self, from: Data(raw.utf8))
        XCTAssertEqual(d.settings.exportURL, "u")
        XCTAssertEqual(d.settings.refreshMinutes, 60)
        XCTAssertEqual(d.courses[0].tracks[0].perWeek, 1)
        XCTAssertTrue(d.events.isEmpty)
    }

    func testRoundTrip() throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let d = Demo.data(now: Date(timeIntervalSince1970: 1_800_000_000))
        let back = try dec.decode(AppData.self, from: enc.encode(d))
        XCTAssertEqual(back.courses, d.courses)
        XCTAssertEqual(back.events, d.events)
        XCTAssertEqual(back.manual, d.manual)
    }
}

final class ConnectTests: XCTestCase {
    let host = "moodle.tau.ac.il"

    func testExportLink() {
        let good = "webcal://moodle.tau.ac.il/calendar/export_execute.php?userid=4711&authtoken=abc"
        XCTAssertEqual(MoodleConnect.exportLink(good, host: host),
                       "https://moodle.tau.ac.il/calendar/export_execute.php?userid=4711&authtoken=abc&preset_what=all&preset_time=custom")
        XCTAssertNil(MoodleConnect.exportLink("https://moodle.tau.ac.il/calendar/export_execute.php?userid=1&authtoken=abc", host: host), "guest")
        XCTAssertNil(MoodleConnect.exportLink("https://evil.example/calendar/export_execute.php?userid=5&authtoken=abc", host: host))
        XCTAssertNil(MoodleConnect.exportLink("https://moodle.tau.ac.il/my/", host: host))
    }

    /// A link copied with a narrower choice ("This week", "User events") still gets every deadline.
    func testExportLinkPresets() throws {
        let base = "https://moodle.tau.ac.il/calendar/export_execute.php?userid=4711&authtoken=abc"
        XCTAssertEqual(try MoodleFeed.normalize(base + "&preset_what=user&preset_time=weeknow").absoluteString,
                       base + "&preset_what=all&preset_time=custom")
        XCTAssertEqual(try MoodleFeed.normalize(base + "&preset_what=all&preset_time=recentupcoming").absoluteString,
                       base + "&preset_what=all&preset_time=recentupcoming", "the bookmark's fallback range stays")
    }

    func testPayload() throws {
        let json = #"{"key":"k","base":"https://moodle.tau.ac.il","exportURL":null,"v":4,"submitted":[1,3],"courses":{"0321-1":"Physics"}}"#
        var c = URLComponents(string: "taudo://sync")!
        c.queryItems = [URLQueryItem(name: "d", value: json)]
        let p = try XCTUnwrap(MoodleConnect.payload(from: c.url!))
        XCTAssertEqual(p.submitted, [1, 3])
        XCTAssertEqual(p.key, "k")
        XCTAssertEqual(p.courses?["0321-1"], "Physics")
        XCTAssertNil(MoodleConnect.payload(from: URL(string: "taudo://other?d=x")!))
    }

    /// Deadlines open their Moodle page: the activity the bookmark linked, else Moodle's calendar on that day.
    func testMoodleLinks() throws {
        var c = URLComponents(string: "taudo://sync")!
        c.queryItems = [URLQueryItem(name: "d", value: #"{"base":"x","v":4,"links":{"#
            + #""9448":"https://moodle.tau.ac.il/mod/assign/view.php?id=77","1":"https://evil.example/mod/x","#
            + #""2":"https://moodle.tau.ac.il/login/logout.php","x":"https://moodle.tau.ac.il/mod/quiz/view.php?id=1"}}"#)]
        let p = try XCTUnwrap(MoodleConnect.payload(from: c.url!))
        XCTAssertEqual(p.validLinks(host: "moodle.tau.ac.il"), ["9448": "https://moodle.tau.ac.il/mod/assign/view.php?id=77"])

        var d = AppData(courses: [])
        d.moodleLinks = p.validLinks(host: "moodle.tau.ac.il")
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let ev = { (uid: String) in MoodleEvent(uid: uid, summary: "HW", start: at, end: at) }
        XCTAssertEqual(d.moodleURL(for: ev("9448@moodle.tau.ac.il"))?.absoluteString, "https://moodle.tau.ac.il/mod/assign/view.php?id=77")
        XCTAssertEqual(d.moodleURL(for: ev("9449@moodle.tau.ac.il"))?.absoluteString,
                       "https://moodle.tau.ac.il/calendar/view.php?view=day&time=1800000000#event_9449")
        XCTAssertNil(d.moodleURL(for: ev("arazim-1-א-2027-01-01")))
        XCTAssertNil(d.moodleURL(for: ev("manual-x")))
    }

    /// The panel asks about submissions once a deadline passed since the last check, or when you refresh long after it.
    func testUncheckedSubmissions() {
        let now = Date.now
        var d = AppData.initial
        d.events = [("1", -3600.0), ("2", 7 * 86400.0)].map { id, t in
            MoodleEvent(uid: "\(id)@moodle.tau.ac.il", summary: "יש להגיש את 'תרגיל בית \(id)'", categories: ["0366110001 - חשבון"],
                        start: now.addingTimeInterval(t), end: now.addingTimeInterval(t))
        }
        let ids = { (refreshed: Date?) in d.uncheckedSubmissions(now: now, refreshed: refreshed).compactMap(\.event.moodleEventID) }
        d.lastStatusCheck = now.addingTimeInterval(-86400)
        XCTAssertEqual(ids(nil), [1])
        XCTAssertEqual(ids(now), [1, 2], "handed in early")
        d.lastStatusCheck = now.addingTimeInterval(-600)
        XCTAssertEqual(ids(now), [], "just checked")
    }

    /// Bookmarks before version 4 inferred "submitted" from Moodle's to-do list, which also drops assignments whose
    /// completion condition (e.g. "view") is met: their reports are ignored.
    func testOldBookmarksReportNoSubmissions() throws {
        var c = URLComponents(string: "taudo://sync")!
        c.queryItems = [URLQueryItem(name: "d", value: #"{"base":"x","v":3,"pendingIDs":[2],"pendingFrom":1000000}"#)]
        let old = try XCTUnwrap(MoodleConnect.payload(from: c.url!))
        XCTAssertNil(old.submitted)
        XCTAssertFalse(old.checksSubmissions, "TAUdo asks for the new bookmark")
        c.queryItems = [URLQueryItem(name: "d", value: #"{"base":"x","v":4,"submitted":[2]}"#)]
        XCTAssertTrue(try XCTUnwrap(MoodleConnect.payload(from: c.url!)).checksSubmissions)
    }

    func testBookmarkletIsValidJavaScript() throws {
        // Decodes the javascript: URL and syntax-checks it with JavaScriptCore.
        let code = try XCTUnwrap(MoodleConnect.bookmarkletURL(key: "k", base: "https://moodle.tau.ac.il/").dropFirst("javascript:".count).removingPercentEncoding)
        XCTAssertTrue(code.contains(#"if (location.origin !== "https:\/\/moodle.tau.ac.il")"#), "only runs on your Moodle")
        XCTAssertNil(code.range(of: #"__[A-Z0-9]+__"#, options: .regularExpression), "every placeholder is filled in")
        XCTAssertTrue(code.contains("const TAUDO_VERSION = \(MoodleConnect.bookmarkVersion);"), "TAUdo asks for the version extension/gather.js has")
        let ctx = try XCTUnwrap(JSContext())
        var error: String?
        ctx.exceptionHandler = { _, e in error = e?.toString() }
        ctx.evaluateScript("new Function(\(String(data: try JSONEncoder().encode(code), encoding: .utf8)!))")
        XCTAssertNil(error)
    }
}

/// Runs extension/gather.js against a pretend Moodle.
final class GatherTests: XCTestCase {
    private func moodle() throws -> JSContext {
        let ctx = try XCTUnwrap(JSContext())
        ctx.exceptionHandler = { _, e in XCTFail(e?.toString() ?? "") }
        ctx.evaluateScript(#"""
            const store = {}, localStorage = {getItem: k => store[k] ?? null, setItem: (k, v) => { store[k] = v; }};
            const performance = Date, setTimeout = () => 0, clearTimeout = () => {};
            class AbortController {}
            class URL { constructor(u) { this.searchParams = {get: k => (u.match(new RegExp("[?&]" + k + "=([^&]*)")) || [])[1]}; } }
            // Assignments 1–3 are due, 3 still on the to-do list; course 10 has recordings, 11 has no Panopto block.
            let asked = [], pending = [3], panoptoDown = false;
            const events = [1, 2, 3].map(id => ({id, url: "https://m/mod/assign/view.php?id=" + id, modulename: "assign", eventtype: "due",
                                                 timestart: Math.floor(Date.now() / 1000) + 86400}));
            const answer = ([method, args]) => {
              switch (method) {
                case "core_calendar_get_action_events_by_timesort": return {data: {events: events.filter(e => pending.includes(e.id))}};
                case "core_calendar_get_calendar_monthly_view": return {data: {weeks: [{days: [{events}]}]}};
                case "core_course_get_enrolled_courses_by_timeline_classification":
                  return {data: {courses: [10, 11].map(id => ({id, shortname: "c" + id}))}};
                case "block_panopto_get_content":
                  asked.push("panopto " + args.courseid);
                  return args.courseid === 10 && !panoptoDown ? {data: {recordings: [{name: "r", viewerurl: "https://p/1"}]}} : {error: true};
                default: return {error: true};
              }
            };
            const fetch = async (url, o = {}) => {
              if (url.includes("/lib/ajax/")) return {json: async () => JSON.parse(o.body).map(c => answer([c.methodname, c.args]))};
              if (url.includes("/mod/assign/")) asked.push("assignment " + new URL(url).searchParams.get("id"));
              return {ok: true, text: async () => '<table class="submissionstatustable"><td class="submissionstatussubmitted">'};
            };
            let got;
            const run = userId => { asked = []; got = null; taudoGather({base: "https://m", sesskey: "s", userId}).then(g => { got = g; }); };
            """#)
        ctx.evaluateScript(MoodleConnect.script("gather"))
        return ctx
    }
    /// One check: what it asked Moodle about each assignment and course, and what it reports as submitted.
    private func check(_ ctx: JSContext, user: Int = 7) -> (asked: [String], submitted: [Int]?) {
        ctx.evaluateScript("run(\(user))")
        let list = { (s: String) in ctx.evaluateScript(s)?.toArray() }
        return ((list("asked.sort()") as? [String]) ?? [], list("got.submitted.sort()") as? [Int])
    }

    /// A second check reads only what's new, and still reports everything submitted.
    func testAsksOnlyWhatsNew() throws {
        let ctx = try moodle()
        var c = check(ctx)
        XCTAssertEqual(c.asked, ["assignment 1", "assignment 2", "panopto 10", "panopto 11"])
        XCTAssertEqual(c.submitted, [1, 2])
        ctx.evaluateScript("pending = []")
        c = check(ctx)
        XCTAssertEqual(c.asked, ["assignment 3", "panopto 10"])
        XCTAssertEqual(c.submitted, [1, 2, 3])
        // A submission taken back returns to the to-do list, and is read again once it leaves it.
        ctx.evaluateScript("pending = [1]")
        XCTAssertEqual(check(ctx).submitted, [2, 3])
        ctx.evaluateScript("pending = []")
        XCTAssertEqual(check(ctx).asked, ["assignment 1", "panopto 10"])
        XCTAssertEqual(check(ctx, user: 8).asked.count, 5, "someone else on this browser")
    }

    /// Courses without Panopto are asked again after a week, and an outage doesn't mark any.
    func testCoursesWithoutPanopto() throws {
        let ctx = try moodle()
        ctx.evaluateScript("panoptoDown = true"); _ = check(ctx)
        ctx.evaluateScript("panoptoDown = false")
        XCTAssertEqual(check(ctx).asked, ["panopto 10", "panopto 11"])
        XCTAssertEqual(check(ctx).asked, ["panopto 10"])
        ctx.evaluateScript("{ const s = JSON.parse(store['taudo.seen']); s.noPanopto[11] -= 8 * 86400000; store['taudo.seen'] = JSON.stringify(s); }")
        XCTAssertEqual(check(ctx).asked, ["panopto 10", "panopto 11"])
    }
}

final class MoodleItemTests: XCTestCase {
    private func place(_ n: String) -> String? {
        MoodleItems.place(n).map { k, p in
            switch p {
            case .number(let n): "\(k.rawValue) \(n)"
            case .week(let w): "\(k.rawValue) week \(w)"
            case .date: "\(k.rawValue) dated"
            case .row: "\(k.rawValue) row"
            }
        }
    }

    /// Names from TAU course pages.
    func testPlaces() {
        XCTAssertEqual(place("הגשת שיעורי בית 7"), "homework 7")
        XCTAssertEqual(place("פתרון שיעורי בית 2"), "homework 2")
        XCTAssertEqual(place("שיעורי בית 6 (שאלות סיכום על מרחבים: 1,2)"), "homework 6")
        XCTAssertEqual(place("תרגיל בית 1 - קבוצות 2 & 3"), "homework 1")
        XCTAssertEqual(place("סקיצת פתרון תרגיל 5"), "homework 5")
        XCTAssertEqual(place("תרגיל בית 3 - להגשה עד 12.11.26"), "homework 3", "a due date doesn't hide the number")
        XCTAssertEqual(place("תרגול 3"), "recitation 3", "תרגול is a recitation, תרגיל homework")
        XCTAssertEqual(place("תירגול 4"), "recitation 4")
        XCTAssertEqual(place("רשימות תרגול 4 מהזום"), "recitation 4")
        XCTAssertEqual(place("Tutorial 4A - find the bugs"), "recitation 4")
        XCTAssertEqual(place("הרצאה 12"), "lecture 12")
        XCTAssertEqual(place("שבוע 3 - תרגול 1"), "recitation week 3", "the week's first recitation isn't recitation 1")
        XCTAssertEqual(place("רשימות שבוע 2"), "lecture week 2")
        XCTAssertEqual(place("רשימות לשבוע 3"), "lecture week 3")
        XCTAssertEqual(place("הקלטת שיעור 20.10.26"), "lecture dated")
        XCTAssertEqual(place("אלגברה לינארית לפיסיקאים - רשימות מתעדכנות"), "lecture row")
        XCTAssertEqual(place("סיכומי הרצאות משנים קודמות"), "lecture row")
        XCTAssertEqual(place("רשימות"), "lecture row")
        XCTAssertEqual(place("רשימות תרגול"), "recitation row")
        XCTAssertNil(place("חשבון דיפרנציאלי ואינטגרלי 1א"))
        XCTAssertNil(place("Safety Tutorial – Noise 2026-2027"))
        XCTAssertNil(place("תיבת הגשה לבוחן בשדות"))
        XCTAssertNil(place("עקרון הפעולה המינימלית -- הרצאה מומלצת של ריצ'רד פיינמן"))
        XCTAssertNil(place("מבחנים ופתרונות"))
        XCTAssertNil(place("רשימות קריאה"), "a reading list isn't lecture notes")
        XCTAssertNil(place("הרצאות העשרה פופולריות לצפיה (כבידה, כאוס)"), "talks to watch aren't the course's lectures")
        XCTAssertEqual(place("סיכומי ההרצאות"), "lecture row")
        XCTAssertEqual(place("תרגיל 3 - שבוע 5"), "homework 3", "the number comes first")
        XCTAssertEqual(place("הרצאה 2 - שבוע 1"), "lecture 2")
        XCTAssertEqual(place("תרגיל בית מספר 3"), "homework 3")
        XCTAssertEqual(place("תרגיל בית מס. 3"), "homework 3")
        XCTAssertEqual(place("פתרון שיעורי הבית 4"), "homework 4")
        XCTAssertEqual(place("הגשת מטלה 2"), "homework 2")
        XCTAssertEqual(place("תרגילים 3"), "homework 3")
        XCTAssertEqual(place("ש״ב 3"), "homework 3")
        XCTAssertEqual(place("Assignment 3"), "homework 3")
    }

    /// Each cube of your courses, from their real Moodle pages.
    func testRealCoursePages() {
        let page = { (lines: String) in
            lines.split(separator: "\n").enumerated().map { i, l in
                let p = l.split(separator: "|", maxSplits: 1).map(String.init)
                return MoodleItem(id: i + 1, module: p[0], name: p[1])
            }
        }
        let perWeek = { (k: TrackKind) in k == .lecture ? 2 : 1 }
        let names = { (c: CubeItems, k: TrackKind, n: Int) in c.items(k, n).map(\.name) }

        let linalg = MoodleItems.byCube(page("""
            resource|על הקורס
            resource|דף הנוסחאות
            resource|אלגברה לינארית לפיסיקאים - רשימות מתעדכנות
            resource|תרגול 7
            resource|שיעורי בית 7
            resource|פתרון שיעורי בית 7
            assign|הגשת שיעורי בית 7
            """), perWeek: perWeek)
        XCTAssertEqual(names(linalg, .homework, 7), ["הגשת שיעורי בית 7", "שיעורי בית 7", "פתרון שיעורי בית 7"])
        XCTAssertEqual(names(linalg, .recitation, 7), ["תרגול 7"])
        XCTAssertEqual(names(linalg, .lecture, 9), ["אלגברה לינארית לפיסיקאים - רשימות מתעדכנות"])

        let mechanics = MoodleItems.byCube(page("""
            folder|רשימות
            resource|תרגול 4
            resource|רשימות תרגול 4 מהזום
            assign|תרגיל בית 4 - קבוצה 4
            resource|פתרון תרגיל בית 4
            """), perWeek: perWeek)
        XCTAssertEqual(names(mechanics, .recitation, 4), ["תרגול 4", "רשימות תרגול 4 מהזום"])
        XCTAssertEqual(names(mechanics, .homework, 4), ["תרגיל בית 4 - קבוצה 4", "פתרון תרגיל בית 4"])
        XCTAssertEqual(names(mechanics, .lecture, 1), ["רשימות"])

        let methods = MoodleItems.byCube(page("""
            resource|תרגול 3
            assign|תרגיל בית 3
            resource|פתרון תרגיל בית 3
            url|שאלון לשבוע 3
            resource|רשימות לשבוע 3
            """), perWeek: perWeek)
        XCTAssertEqual(names(methods, .lecture, 5), ["שאלון לשבוע 3", "רשימות לשבוע 3"], "week 3 is lectures 5–6")
        XCTAssertEqual(names(methods, .lecture, 6), ["שאלון לשבוע 3", "רשימות לשבוע 3"])
        XCTAssertEqual(names(methods, .lecture, 7), [])
        XCTAssertEqual(names(methods, .homework, 3), ["תרגיל בית 3", "פתרון תרגיל בית 3"])

        let calculus = MoodleItems.byCube(page("""
            resource|סיכומי הרצאות משנים קודמות
            url|הקלטת שיעור 20.10.26
            url|הקלטת שיעור 22.10.26
            url|הקלטת שיעור 29.10.26
            url|הקלטת שיעור 3.11.26
            resource|תרגול 2
            assign|תרגיל בית 2
            url|שבוע 2 - תרגול 1
            url|שבוע 2 - תרגול 2
            """), perWeek: perWeek)
        XCTAssertEqual(names(calculus, .lecture, 1), ["הקלטת שיעור 20.10.26", "סיכומי הרצאות משנים קודמות"])
        XCTAssertEqual(names(calculus, .lecture, 4), ["הקלטת שיעור 3.11.26", "סיכומי הרצאות משנים קודמות"], "by date, not by name")
        XCTAssertEqual(names(calculus, .recitation, 2), ["תרגול 2", "שבוע 2 - תרגול 1", "שבוע 2 - תרגול 2"])
        XCTAssertEqual(names(calculus, .recitation, 1), [])
        XCTAssertEqual(names(calculus, .homework, 2), ["תרגיל בית 2"])
    }

    func testPagesFromBookmark() throws {
        let json = #"{"base":"https://moodle.tau.ac.il","v":7,"pages":{"0321 - X":{"id":42,"items":["#
            + #"{"id":"284247","module":"assign","name":"הגשת שיעורי בית 7"},{"id":5,"module":"../x","name":"תרגול 1"}]},"#
            + #""bad":{"id":1,"items":[{"id":"x","module":"url","name":"a"}]}}}"#
        var c = URLComponents(string: "taudo://sync")!
        c.queryItems = [URLQueryItem(name: "d", value: json)]
        let p = try XCTUnwrap(MoodleConnect.payload(from: c.url!))
        XCTAssertEqual(p.validPages["0321 - X"]?.items.map(\.id), [284247], "Moodle's string ids; a module type must fit in a URL path")
        XCTAssertNil(p.validPages["bad"], "a page that can't be read is left out, not the whole sync")

        var d = AppData(courses: [Course(name: "X", tracks: [])])
        d.courses[0].moodleKey = "0321 - X"
        d.moodlePages = p.validPages
        XCTAssertEqual(d.moodleCourseURL(d.courses[0])?.absoluteString, "https://moodle.tau.ac.il/course/view.php?id=42")
        let item = try XCTUnwrap(d.moodleItems(for: d.courses[0]).items(.homework, 7).first)
        XCTAssertEqual(d.moodleURL(item)?.absoluteString, "https://moodle.tau.ac.il/mod/assign/view.php?id=284247")
        // A deadline the calendar gave no link opens its assignment, found by name on its course page.
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let e = MoodleEvent(uid: "9@moodle.tau.ac.il", summary: "יש להגיש את 'הגשת שיעורי בית 7'", categories: ["0321 - X"], start: at, end: at)
        XCTAssertEqual(d.moodleURL(for: e)?.absoluteString, "https://moodle.tau.ac.il/mod/assign/view.php?id=284247")
    }
}

final class CourseFilesTests: XCTestCase {
    func testScanAndLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        func touch(_ p: String) throws {
            let u = root.appendingPathComponent(p)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: u.path, contents: Data())
        }
        try touch("videos/bar-sinai/03 - 0366110001 - Calculus 1a for Physics.mkv")
        try touch("_to_delete/0321999999.pdf")
        let f = CourseFiles.scan(root)
        XCTAssertEqual(f.codes, ["0366110001"], "_to_delete is skipped")

        var d = AppData(courses: [.standard("Calculus for Physics"), .standard("Linear Algebra for Physics"), .standard("Methods in Theoretical Physics 1")])
        let ev = { (key: String) in MoodleEvent(uid: key, summary: "HW 1", categories: [key], start: .now, end: .now) }
        d.events = [ev("0366-1100-01"), ev("0321-1112-01"), ev("9999")]
        d.moodleCourseNames = ["0321-1112-01": "אלגברה לינארית לפיזיקה - Linear Algebra 1 for Physics", "9999": "Physics Lab"]
        d.autoLinkCourses(files: [d.courses[0].id: f])
        XCTAssertEqual(d.courses[0].moodleKey, "0366-1100-01", "by course code in the course's files")
        XCTAssertEqual(d.courses[1].moodleKey, "0321-1112-01", "by name")
        XCTAssertNil(d.courses[2].moodleKey, "no match → stays unlinked")
    }
}

final class NamingTests: XCTestCase {
    func testReadableName() {
        XCTAssertEqual(AppData.readableName("מעבדה בפיזיקה 1 - Physics Lab 1"), "Physics Lab 1")
        XCTAssertEqual(AppData.readableName("חשבון דיפרנציאלי ואינטגרלי 1א לפיזיקה0366110001 - Calculus 1a for Physics"), "Calculus 1a for Physics")
        XCTAssertEqual(AppData.readableName("מכניקה אנליטית"), "מכניקה אנליטית")
    }
}

final class ReviewFixTests: XCTestCase {
    func testClassifierEdgeCases() {
        XCTAssertFalse(Classifier.isExam("מועד אחרון להגשת תרגיל 3"))
        XCTAssertTrue(Classifier.isExam("מבחן מועד א'"))
        XCTAssertFalse(Classifier.isExam("יש להגיש את 'תרגיל 3 מועד ב'"), "an assignment, though it names a sitting")
        XCTAssertFalse(Classifier.isExam("Practice exam is due"))
        XCTAssertTrue(Classifier.isProblemSet(summary: "Practice exam is due"))
        XCTAssertTrue(Classifier.isExam("Midterm"))
        XCTAssertFalse(Classifier.isExam("HW 5 final version"))
        XCTAssertFalse(Classifier.isProblemSet(summary: "Quiz 3 opens"))
        XCTAssertFalse(Classifier.isProblemSet(summary: "בוחן 3 נפתח"))
        XCTAssertTrue(Classifier.isProblemSet(summary: "Quiz 3 closes"))
    }

    func testMergeKeepsPastEvents() {
        let now = Settings.day(2026, 11, 24)
        var d = AppData(courses: [])
        let e = { (uid: String, day: Int) in MoodleEvent(uid: uid, summary: "HW", start: Settings.day(2026, 11, day), end: Settings.day(2026, 11, day)) }
        d.events = [e("old", 2), e("gone-future", 30), e("updated", 10)]
        d.mergeFeed([e("updated", 26), e("new", 28)], now: now)
        XCTAssertEqual(Set(d.events.map(\.uid)), ["old", "updated", "new"], "past kept, future that left the feed dropped")
        XCTAssertEqual(d.events.first { $0.uid == "updated" }?.end, Settings.day(2026, 11, 26), "feed wins")
    }

    /// A past event the feed still covers but no longer has was deleted or replaced (e.g. by an extension): dropped.
    func testMergeDropsReplacedPastEvents() {
        let now = Settings.day(2026, 11, 24)
        var d = AppData(courses: [])
        let e = { (uid: String, day: Int) in MoodleEvent(uid: uid, summary: "HW", start: Settings.day(2026, 11, day), end: Settings.day(2026, 11, day)) }
        d.events = [e("old", 2), e("replaced", 22), e("kept-in-feed", 20)]
        d.mergeFeed([e("kept-in-feed", 20), e("extension", 26)], now: now)
        XCTAssertEqual(Set(d.events.map(\.uid)), ["old", "kept-in-feed", "extension"])
    }

    func testHomeworkMarkerWithOnlyFutureLinks() {
        let now = Settings.day(2026, 11, 24)
        let hw = Track(name: "HW", kind: .homework, count: 13, perWeek: 1)
        let e = MoodleEvent(uid: "x", summary: "", start: now.addingTimeInterval(86400), end: now.addingTimeInterval(86400))
        XCTAssertEqual(Pacing.classPosition(hw, links: [7: e, 8: e], settings: Settings(), now: now), 7)
    }

    func testUnknownStatesDecode() throws {
        let raw = #"{"courses":[{"name":"X","pace":"turbo","tracks":[{"name":"L","kind":"lab","cells":["done","future-state"]}]}]}"#
        let d = try JSONDecoder().decode(AppData.self, from: Data(raw.utf8))
        XCTAssertEqual(d.courses[0].tracks[0].cells, [.done, .empty])
        XCTAssertEqual(d.courses[0].tracks[0].kind, .other)
        XCTAssertEqual(d.courses[0].pace, .withClass)
    }
}

/// Title shapes seen in the real TAU Moodle (Hebrew interface) export.
final class RealMoodleTitleTests: XCTestCase {
    func testHebrewMoodleTitles() {
        let due = "יש להגיש את 'תרגיל בית 3'"
        XCTAssertTrue(Classifier.isProblemSet(summary: due))
        XCTAssertEqual(Classifier.cleanTitle(due), "תרגיל בית 3")
        XCTAssertEqual(Classifier.assignmentNumber(due), 3)

        let hw = "יש להגיש את 'הגשת שיעורי בית 4'"
        XCTAssertEqual(Classifier.cleanTitle(hw), "הגשת שיעורי בית 4")
        XCTAssertEqual(Classifier.assignmentNumber(hw), 4)

        XCTAssertEqual(Classifier.assignmentNumber("יש להגיש את 'תרגיל בית 4 - קבוצה 4'"), 4)

        let quizDue = "תאריך הגשה בוחן חזרה אופציונלי"
        XCTAssertTrue(Classifier.isProblemSet(summary: quizDue))
        XCTAssertEqual(Classifier.cleanTitle(quizDue), "בוחן חזרה אופציונלי")

        XCTAssertFalse(Classifier.isProblemSet(summary: "נפתח ב בוחן חזרה אופציונלי"), "an opening, not a deadline")
    }

    func testCourseKeyLabels() {
        XCTAssertEqual(AppData.readableName("0321213001 - שיטות בפיזיקה עיונית 1"), "שיטות בפיזיקה עיונית 1")
        XCTAssertEqual(AppData.readableName("0366110001 - חשבון דיפרנציאלי ואינטגרלי 1א לפיזיקה"), "חשבון דיפרנציאלי ואינטגרלי 1א לפיזיקה")
    }
}

final class OverdueSettingTests: XCTestCase {
    func testHiddenByDefault() {
        XCTAssertFalse(Settings().showOverdue)
        let d = try! JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
        XCTAssertFalse(d.showOverdue)
    }

    /// The menu bar switch from before 0.3 carries over: off meant the icon alone.
    func testMenuBarSwitchMigrates() throws {
        let decode = { try JSONDecoder().decode(Settings.self, from: Data(($0 as String).utf8)) }
        XCTAssertEqual(try decode("{}").menuBar, .deadline)
        XCTAssertEqual(try decode(#"{"menuBarShowsNext": false}"#).menuBar, .icon)
        XCTAssertEqual(try decode(#"{"menuBarShowsNext": true}"#).menuBar, .deadline)
        XCTAssertEqual(try decode(#"{"menuBarShowsNext": false, "menuBar": "timeLeft"}"#).menuBar, .timeLeft)
        var s = Settings(); s.menuBar = .timeLeft; s.listLimit = 12; s.fetchExams = false
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)), s)
    }
}

final class ExamTabTests: XCTestCase {
    /// Exams live in their own tab, never under Deadlines or in the menu bar.
    func testExamsKeptOutOfDue() {
        var d = AppData(courses: [])
        let now = Settings.day(2026, 11, 24)
        d.examsBySemester["2027a"] = [MoodleEvent(uid: "arazim-1", summary: "בחינה מועד א", start: now + 86400, end: now + 86400)]
        d.events = [MoodleEvent(uid: "hw", summary: "יש להגיש את 'תרגיל בית 1'", start: now + 2 * 86400, end: now + 2 * 86400)]
        XCTAssertEqual(d.deadlines().map(\.id), ["arazim-1", "hw"], "reminders and calendar still get exams")
        XCTAssertEqual(d.dueDeadlines().map(\.id), ["hw"])
    }

    /// A Moodle exam with a length is due when it starts; anything else when it ends.
    func testTimedExamIsDueAtItsStart() {
        let at = Settings.day(2026, 12, 10) + 14 * 3600
        XCTAssertEqual(MoodleEvent(uid: "1", summary: "מבחן אמצע", start: at, end: at + 7200).due, at)
        XCTAssertEqual(MoodleEvent(uid: "2", summary: "תאריך הגשה בוחן 3", start: at, end: at + 7200).due, at + 7200)
        XCTAssertEqual(MoodleEvent(uid: "3", summary: "בחינה מועד א", start: at, end: at + 86399, isAllDay: true).due, at + 86399)
    }

    /// Arazim lists midterms in a special sitting ("מ"), whose title names no exam the classifier knows.
    func testEveryArazimEventIsAnExam() throws {
        let catalog = #"{"03211100": {"exams": [{"moed": "מ", "date": "14/05/2027", "hour": "09:00", "type": "בחינת ביניים"}]}}"#
        var d = AppData(courses: [])
        d.examsBySemester["2027a"] = try Arazim.exams(catalog: Data(catalog.utf8), moodleKeys: ["0321110001 - Algebra"]).flatMap(\.value)
        XCTAssertEqual(d.exams.map(\.summary), ["בחינת ביניים מועד מ"])
        XCTAssertEqual(d.deadlines().map(\.isExam), [true])
        XCTAssertEqual(d.dueDeadlines(), [])
    }
}

final class HomeworkCubeTests: XCTestCase {
    let now = Settings.day(2026, 11, 24)

    func data(_ events: [(String, String, Int)]) -> AppData {
        var d = AppData(courses: [.standard("Course", homework: "")])
        d.courses[0].moodleKey = "K"
        d.events = events.map { uid, title, day in
            MoodleEvent(uid: uid, summary: title, categories: ["K"], start: now + Double(day) * 86400, end: now + Double(day) * 86400)
        }
        return d
    }

    /// Submitting either deadline of a homework number fills its cube; the later one still places the marker and stays open.
    func testLateBoxSharesTheCube() {
        var d = data([("1@x", "יש להגיש את 'תרגיל בית 3'", 1), ("2@x", "יש להגיש את 'תרגיל בית 3 - הגשה מאוחרת'", 10)])
        XCTAssertEqual(d.homeworkLinks(course: 0)[2]?.uid, "2@x")
        XCTAssertEqual(d.deadlines().map(\.cell?.index), [2, 2])
        let marked = d.applySubmissions([1])
        XCTAssertEqual(marked.map(\.id), ["1@x"])
        XCTAssertEqual(d.courses[0].tracks.first { $0.kind == .homework }!.cells[2], .done)
        XCTAssertFalse(d.deadlines().first { $0.id == "2@x" }!.isDone, "a sibling may be a separate hand-in")
    }

    /// A hidden deadline (another group's) never takes the cube.
    func testHiddenDeadlineDoesNotTakeTheCube() {
        var d = data([("1@x", "יש להגיש את 'תרגיל בית 4 - קבוצה 1'", 1), ("2@x", "יש להגיש את 'תרגיל בית 4 - קבוצה 2'", 3)])
        d.hiddenUIDs = ["2@x"]
        XCTAssertEqual(d.homeworkLinks(course: 0)[3]?.uid, "1@x")
        d.applySubmissions([1])
        XCTAssertEqual(d.courses[0].tracks.first { $0.kind == .homework }!.cells[3], .done)
        XCTAssertTrue(d.applySubmissions([1]).isEmpty, "each report applies once")
    }
}

final class SubmittedVsSolvedTests: XCTestCase {
    func testDoneCubeDoesNotHideDeadline() {
        let now = Settings.day(2026, 11, 24)
        var d = Demo.data(now: now)
        // Methods HW 6 is done in the seed (studied ahead); this year's HW 6 deadline must still show.
        d.events.append(MoodleEvent(uid: "hw6", summary: "יש להגיש את 'תרגיל בית 6'", categories: [d.courses[0].moodleKey!], start: now + 86400, end: now + 86400))
        let hw6 = d.deadlines().first { $0.id == "hw6" }!
        XCTAssertEqual(hw6.cell?.index, 5)
        XCTAssertFalse(hw6.isDone)
    }
}

final class AlertTests: XCTestCase {
    let now = Settings.day(2026, 11, 24).addingTimeInterval(9 * 3600)
    func ev(_ uid: String, _ title: String, days: Double, key: String = "K") -> MoodleEvent {
        MoodleEvent(uid: uid, summary: title, categories: [key], start: now + days * 86400, end: now + days * 86400)
    }

    func testFeedChanges() {
        var d = AppData(courses: [])
        XCTAssertEqual(d.mergeFeed([ev("a", "HW 1", days: 2)], now: now), .init(), "first sync announces nothing")
        let c = d.mergeFeed([ev("a", "HW 1", days: 3), ev("b", "HW 2", days: 5), ev("lec", "Lecture 4", days: 1),
                             ev("ign", "HW 9", days: 2, key: "X")], now: now)
        XCTAssertEqual(c.moved.map(\.event.uid), ["a"])
        XCTAssertEqual(c.added.map(\.uid).sorted(), ["b", "ign"])
        d.ignoredCourseKeys = ["X"]
        let c2 = d.mergeFeed([ev("a", "HW 1", days: 3), ev("b", "HW 2", days: 5), ev("new-ign", "HW 10", days: 4, key: "X")], now: now)
        XCTAssertTrue(c2.added.isEmpty && c2.moved.isEmpty, "ignored courses and unchanged deadlines stay quiet")
    }

    func testDigest() {
        let mk = { (title: String, hours: Double, done: Bool) in
            Deadline(event: MoodleEvent(uid: title, summary: title, start: self.now + hours * 3600, end: self.now + hours * 3600), courseIndex: nil, cell: nil, isDone: done)
        }
        let list = [mk("today-open", 5, false), mk("tomorrow-open", 30, false), mk("today-done", 6, true), mk("later", 80, false)]
        let t = Digest.text(list, morning: now, courseName: { _ in "Course" })
        XCTAssertNotNil(t)
        XCTAssertTrue(t!.body.contains("today-open") && t!.body.contains("tomorrow-open"))
        XCTAssertFalse(t!.body.contains("today-done"), "done deadlines are left out")
        XCTAssertFalse(t!.body.contains("later"), "only today and tomorrow")
        XCTAssertNil(Digest.text([mk("later", 80, false)], morning: now, courseName: { _ in "" }))
    }
}

final class DownloadTests: XCTestCase {
    func testParse() {
        XCTAssertEqual(DownloadOrganizer.parse("TAUdo__123__4__הרצאה 3.pdf"), .init(courseID: 123, section: "4", name: "הרצאה 3.pdf"))
        XCTAssertEqual(DownloadOrganizer.parse("TAUdo__123__all__course.zip")?.section, "all")
        XCTAssertEqual(DownloadOrganizer.parse("TAUdo__9__0__a__b.pdf")?.name, "a__b.pdf")
        XCTAssertNil(DownloadOrganizer.parse("TAUdo__123__4__file.pdf.crdownload"), "still downloading")
        XCTAssertNil(DownloadOrganizer.parse("lecture.pdf"))
        XCTAssertNil(DownloadOrganizer.parse("TAUdo__x__4__file.pdf"))
    }

    func testMover() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let downloads = root.appendingPathComponent("Downloads"), course = root.appendingPathComponent("Course")
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String = "x") throws { try Data(text.utf8).write(to: downloads.appendingPathComponent(name)) }
        try write("TAUdo__7__1__notes.pdf")
        try write("TAUdo__7__2__notes.pdf", "different")
        try write("TAUdo__8__1__other-course.pdf")
        try write("TAUdo__7__1__big.pdf.crdownload")
        try write("unrelated.pdf")
        // A folder zip, as Moodle's download_folder.php sends it.
        let staging = root.appendingPathComponent("stage/Problem sets")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("q".utf8).write(to: staging.appendingPathComponent("ps1.pdf"))
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", staging.path, downloads.appendingPathComponent("TAUdo__7__2__Problem sets.zip").path]
        try zip.run(); zip.waitUntilExit()

        let m = DownloadManifest(courseID: 7, name: "Course", sections: ["1": "Week 1: intro", "2": "שבוע 2"], count: 3)
        let moved = DownloadMover.run([(m, course)], downloads: downloads, now: Date().addingTimeInterval(10))
        XCTAssertEqual(moved[7], 3)
        XCTAssertTrue(fm.fileExists(atPath: course.appendingPathComponent("Moodle/01 Week 1- intro/notes.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: course.appendingPathComponent("Moodle/02 שבוע 2/notes.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: course.appendingPathComponent("Moodle/02 שבוע 2/Problem sets/ps1.pdf").path), "zip unpacked")
        XCTAssertTrue(fm.fileExists(atPath: downloads.appendingPathComponent("TAUdo__8__1__other-course.pdf").path), "unknown course left alone")
        XCTAssertTrue(fm.fileExists(atPath: downloads.appendingPathComponent("unrelated.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: downloads.appendingPathComponent("TAUdo__7__1__big.pdf.crdownload").path))
        XCTAssertFalse(fm.fileExists(atPath: downloads.appendingPathComponent("TAUdo__7__2__Problem sets.zip").path))
    }
}

final class DownloadSafetyTests: XCTestCase {
    func testRedownloadNeverOverwritesYourFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let downloads = root.appendingPathComponent("Downloads"), course = root.appendingPathComponent("Course")
        let section = course.appendingPathComponent("Moodle/01 Intro/Starter")
        try fm.createDirectory(at: section, withIntermediateDirectories: true)
        try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
        try Data("my edited work".utf8).write(to: section.appendingPathComponent("main.tex"))
        try Data("same".utf8).write(to: section.appendingPathComponent("same.txt"))
        try Data("v1".utf8).write(to: section.appendingPathComponent("hw.txt"))
        // The lecturer's zip again: original main.tex (different content) and an unchanged file.
        let stage = root.appendingPathComponent("stage")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        try Data("template".utf8).write(to: stage.appendingPathComponent("main.tex"))
        try Data("same".utf8).write(to: stage.appendingPathComponent("same.txt"))
        try Data("v2".utf8).write(to: stage.appendingPathComponent("hw.txt"))
        let zip = Process(); zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zip.arguments = ["-c", "-k", stage.path, downloads.appendingPathComponent("TAUdo__7__1__Starter.zip").path]
        try zip.run(); zip.waitUntilExit()
        // Firefox: an empty placeholder next to the .part being written.
        try Data().write(to: downloads.appendingPathComponent("TAUdo__7__1__slides.pdf"))
        try Data("partial".utf8).write(to: downloads.appendingPathComponent("TAUdo__7__1__slides.pdf.part"))

        let m = DownloadManifest(courseID: 7, name: "Course", sections: ["1": "Intro"], count: 2)
        let moved = DownloadMover.run([(m, course)], downloads: downloads, now: Date().addingTimeInterval(10))
        XCTAssertEqual(moved[7], 1)
        XCTAssertEqual(try String(contentsOf: section.appendingPathComponent("main.tex"), encoding: .utf8), "my edited work")
        XCTAssertEqual(try String(contentsOf: section.appendingPathComponent("main 2.tex"), encoding: .utf8), "template")
        XCTAssertFalse(fm.fileExists(atPath: section.appendingPathComponent("same 2.txt").path), "identical re-download isn't duplicated")
        XCTAssertEqual(try String(contentsOf: section.appendingPathComponent("hw 2.txt"), encoding: .utf8), "v2", "same size, new content is kept")
        XCTAssertTrue(fm.fileExists(atPath: downloads.appendingPathComponent("TAUdo__7__1__slides.pdf").path), "in-progress download left alone")
    }

    func testNamesNeverComeOutEmpty() {
        XCTAssertEqual(DownloadOrganizer.name("..", or: "file"), "file")
        XCTAssertEqual(DownloadOrganizer.name("a/b:c", or: "file"), "a-b-c")
        XCTAssertEqual(DownloadOrganizer.safe(""), "", "section titles may be empty")
    }

    /// Downloading the course again doesn't pile up copies of a file you changed.
    func testRepeatedRedownloadAddsOneCopy() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("annotated".utf8).write(to: dir.appendingPathComponent("slides.pdf"))
        for i in 0..<3 {
            let src = dir.appendingPathComponent("download-\(i)")
            try Data("original".utf8).write(to: src)
            try DownloadMover.place(src, at: dir.appendingPathComponent("slides.pdf"))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir.path).sorted(), ["slides 2.pdf", "slides.pdf"])
    }

    func testCourseMatchingKeepsNumbers() {
        var d = AppData(courses: [.standard("פיזיקה 1"), .standard("פיזיקה 2")])
        XCTAssertEqual(d.course(matching: "0321111101 - פיזיקה 2"), 1)
        XCTAssertEqual(d.course(matching: "0321111001 - פיזיקה 1"), 0)
        XCTAssertNil(d.course(matching: "פיזיקה"), "ambiguous")
        d.courses[0].moodleKey = "0321111001 - פיזיקה 1"
        XCTAssertEqual(d.course(matching: "פיזיקה 1"), 0, "exact link wins")
    }

    func testDueGroups() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 22))!
        func group(_ hours: Double) -> DueGroup { DueGroup.of(now.addingTimeInterval(hours * 3600), now: now, calendar: cal) }
        XCTAssertEqual(group(-1), .overdue)
        XCTAssertEqual(group(1), .today)
        // Three hours from 22:00 is already tomorrow's date, even though it's under a day away.
        XCTAssertEqual(group(3), .tomorrow)
        XCTAssertEqual(group(25), .tomorrow)
        XCTAssertEqual(group(27), .thisWeek)
        XCTAssertEqual(group(6 * 24), .thisWeek)
        XCTAssertEqual(group(7 * 24), .later)
        XCTAssertEqual(group(2), .today, "due at midnight: the end of today, as in the calendar")
    }

    func testAutoLinkSkipsIgnoredCourses() {
        var d = AppData(courses: [Course.standard("Linear Algebra")])
        d.events = [MoodleEvent(uid: "1", summary: "HW 1", categories: ["0366111101 - Linear Algebra 1a"], start: .now, end: .now)]
        d.ignoredCourseKeys = ["0366111101 - Linear Algebra 1a"]
        d.autoLinkCourses(files: [:])
        XCTAssertNil(d.courses[0].moodleKey)
        d.ignoredCourseKeys = []
        d.autoLinkCourses(files: [:])
        XCTAssertEqual(d.courses[0].moodleKey, "0366111101 - Linear Algebra 1a")
    }

    /// A deadline at midnight is in the digest of the day it ends, not the day after.
    func testDigestMidnight() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        let morning = cal.date(from: DateComponents(year: 2026, month: 11, day: 23, hour: 8))!
        let midnight = cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!
        let d = Deadline(event: MoodleEvent(uid: "m", summary: "HW 1", start: midnight, end: midnight), courseIndex: nil, cell: nil, isDone: false)
        XCTAssertEqual(Digest.text([d], morning: morning, courseName: { _ in "" }, calendar: cal)?.body.hasPrefix(String(localized: "Today:")), true)
        XCTAssertNil(Digest.text([d], morning: midnight + 8 * 3600, courseName: { _ in "" }, calendar: cal), "already past")
    }

    func testArazimExams() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ICS.defaultTimeZone
        let oct = cal.date(from: DateComponents(year: 2026, month: 10, day: 18))!
        let mar = cal.date(from: DateComponents(year: 2027, month: 3, day: 14))!
        XCTAssertEqual(Arazim.catalogURL(Arazim.semester(start: oct)).lastPathComponent, "courses-2027a.json")
        XCTAssertEqual(Arazim.catalogURL(Arazim.semester(start: mar)).lastPathComponent, "courses-2027b.json")
        XCTAssertEqual(Arazim.courseNumber(moodleKey: "0366110001 - חשבון"), "03661100")
        XCTAssertNil(Arazim.courseNumber(moodleKey: "General"))

        // A midterm and a final in the same moed, and an exam with no time.
        let json = #"{"03661100": {"name": "x", "exams": [{"moed": "א", "date": "08/03/2027", "hour": "09:00", "type": "בחינה סופית"},"#
            + #"{"moed": "א", "date": "23/11/2026", "hour": "08:00", "type": "בחינת ביניים"},"#
            + #"{"moed": "ב", "date": "02/04/2027", "hour": "", "type": ""}]}, "03211100": {"name": "y"}}"#
        let found = try Arazim.exams(catalog: Data(json.utf8), moodleKeys: ["0366110001 - חשבון", "0321110001 - אלגברה"])
        XCTAssertEqual(Array(found.keys), ["0366110001 - חשבון"], "a course without exams is left out")
        let ex = found["0366110001 - חשבון"]!
        XCTAssertEqual(ex.map(\.uid), ["arazim-03661100-א-2027-03-08", "arazim-03661100-א-2026-11-23", "arazim-03661100-ב-2027-04-02"])
        XCTAssertEqual(ex[0].due, cal.date(from: DateComponents(year: 2027, month: 3, day: 8, hour: 9)))
        XCTAssertEqual(ex[0].courseKey, "0366110001 - חשבון")
        // Two Moodle groups of one course: listed once, under the group you track.
        var g = AppData(courses: [])
        g.examsBySemester["2027a"] = try Arazim.exams(catalog: Data(json.utf8), moodleKeys: ["0366110001 - חשבון", "0366110002 - חשבון"]).sorted { $0.key < $1.key }.flatMap(\.value)
        XCTAssertEqual(g.exams.count, 6)
        XCTAssertEqual(Set(g.deadlines().compactMap(\.event.courseKey)), ["0366110001 - חשבון"])
        g.addCourse(fromMoodle: "0366110002 - חשבון")
        XCTAssertEqual(g.deadlines().map(\.event.courseKey), Array(repeating: "0366110002 - חשבון", count: 3))
        g.ignoredCourseKeys = ["0366110002 - חשבון"]
        XCTAssertEqual(Set(g.deadlines().compactMap(\.event.courseKey)), ["0366110001 - חשבון"])
        XCTAssertTrue(ex.allSatisfy { Classifier.isExam($0.summary) })
        // No time: all day, and not overdue until the day is over.
        XCTAssertTrue(ex[2].isAllDay)
        XCTAssertEqual(ex[2].start, cal.date(from: DateComponents(year: 2027, month: 4, day: 2)))
        XCTAssertEqual(ex[2].due, cal.date(from: DateComponents(year: 2027, month: 4, day: 2, hour: 23, minute: 59, second: 59)))

        var d = AppData(courses: [])
        d.examsBySemester["2027a"] = ex
        d.ignoredCourseKeys = ["0366110001 - חשבון"]
        XCTAssertTrue(d.deadlines().isEmpty)
        // Turning Arazim off hides its exams without forgetting them.
        d.ignoredCourseKeys = []
        XCTAssertEqual(d.deadlines().count, 3)
        d.settings.fetchExams = false
        XCTAssertTrue(d.deadlines().isEmpty)
    }

    func testAllDayEvents() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        func at(_ d: Int, _ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
        // An evening deadline sits on its own day; a midnight one ends the day before.
        XCTAssertEqual(AllDay.day(of: at(3, 23, 29), isDeadline: true, calendar: cal), at(3, 0, 0))
        XCTAssertEqual(AllDay.day(of: at(4, 0, 0), isDeadline: true, calendar: cal), at(3, 0, 0))
        XCTAssertEqual(AllDay.day(of: at(4, 0, 0), isDeadline: false, calendar: cal), at(4, 0, 0))
        XCTAssertEqual(AllDay.time(at(3, 23, 29), day: at(3, 0, 0), calendar: cal), "23:29")
        XCTAssertEqual(AllDay.time(at(4, 0, 0), day: at(3, 0, 0), calendar: cal), "24:00")
        // Alerts still fire 1 day and 3 hours before 23:29.
        let due = at(3, 23, 29), day = at(3, 0, 0)
        let fire = AllDay.alarms(leadMinutes: [1440, 180], due: due, day: day).map { day.addingTimeInterval(-$0) }
        XCTAssertEqual(fire, [at(2, 23, 29), at(3, 20, 29)])
    }
}

final class RecordingTests: XCTestCase {
    private func rec(_ name: String, _ host: String = "tau.cloud.panopto.eu") -> Recording {
        Recording(name: name, url: URL(string: "https://\(host)/Panopto/Pages/Viewer.aspx?id=\(UUID().uuidString)")!)
    }

    func testNumbersAndKinds() {
        XCTAssertEqual(Recordings.number("07 - מכניקה אנליטית - תרגול 07"), 7)
        XCTAssertEqual(Recordings.number("שיטות בפיזיקה עיונית 1 - הרצאה 12"), 12, "the keyword beats the course's number")
        XCTAssertEqual(Recordings.number("Lecture #3 (2026-11-03)"), 3)
        XCTAssertEqual(Recordings.number("שיעור 04"), 4)
        XCTAssertNil(Recordings.number("שיטות בפיזיקה עיונית 1 - 03/11/2026"), "a date isn't a session number")
        XCTAssertNil(Recordings.number("0366110001 - חשבון דיפרנציאלי"))
        XCTAssertEqual(Recordings.kind("07 - מכניקה אנליטית - תרגול 07"), .recitation)
        XCTAssertEqual(Recordings.kind("Tutorial 2"), .recitation)
        XCTAssertEqual(Recordings.kind("הרצאה 5"), .lecture)
        XCTAssertNil(Recordings.number("05.03.2024 הרצאה"), "a leading date isn't a session number")
        XCTAssertNil(Recordings.number("12/03 Lecture"))
        XCTAssertNil(Recordings.number("שיעור 5.3"))
        XCTAssertEqual(Recordings.kind("הרצאה 5 - פתרון תרגול"), .lecture, "the row comes from the word by the number")
        XCTAssertEqual(Recordings.number("הרצאה 5 - פתרון תרגול"), 5)
    }

    /// Recitations named with Hebrew ordinals, and the weekday after them (Linear Algebra for Physics).
    func testOrdinals() {
        XCTAssertEqual(Recordings.number("תרגול שביעי יום חמישי"), 7)
        XCTAssertEqual(Recordings.kind("תרגול שביעי יום חמישי"), .recitation)
        XCTAssertEqual(Recordings.number("יום חמישי תרגול חמישי"), 5, "the weekday before the word doesn't count")
        XCTAssertEqual(Recordings.number("תרגול שני יום רביעי"), 2)
        XCTAssertEqual(Recordings.number("תרגול ראשון יום חמישי"), 1)
        XCTAssertEqual(Recordings.number("הרצאה שנייה"), 2)
        XCTAssertEqual(Recordings.number("תרגול אחד עשר"), 11)
        XCTAssertNil(Recordings.number("שעת הוכחות"))
        XCTAssertNil(Recordings.number("שיטות 1 ימי רביעי"), "a course number isn't a session number")
        XCTAssertEqual(MoodleItems.place("תרגול שלישי").map { "\($0.kind)" }, "recitation")
    }

    /// Lecture recordings without numbers are numbered in date order: Panopto lists newest first.
    func testUnnumberedLecturesInDateOrder() {
        let calculus = (1...3).map { _ in rec("0366110001 - חשבון דיפרנציאלי ואינטגרלי 1א לפיזיקה0366110001 - Calculus 1a for Physics") }
        let m = Recordings.byCube(calculus)
        XCTAssertEqual(m[.lecture]?[1], [calculus[2]], "the last listed is the oldest")
        XCTAssertEqual(m[.lecture]?[3], [calculus[0]])

        // Methods: lectures by weekday, recitations numbered newest first.
        let methods = [rec("שיטות 1 ימי חמישי"), rec("תרגול 2"), rec("שיטות 1 ימי רביעי"), rec("תרגול 1"), rec("שיטות ימי רביעי")]
        let mm = Recordings.byCube(methods)
        XCTAssertEqual(mm[.lecture]?[1], [methods[4]])
        XCTAssertEqual(mm[.lecture]?[3], [methods[0]])
        XCTAssertEqual(mm[.recitation]?[2], [methods[1]])

        // In a folder kept in its own order (oldest first), the numbered recordings show it.
        let ordered = [rec("תרגול 1"), rec("שיטות ימי רביעי"), rec("תרגול 2"), rec("שיטות ימי חמישי")]
        XCTAssertEqual(Recordings.byCube(ordered)[.lecture]?[1], [ordered[1]])

        // Numbered lectures: the unnumbered ones stay on the course only.
        let linalg = [rec("שיעור 2 - 21.10.2026: העתקות ושדות"), rec("שעת הוכחות"), rec("שיעור 1 - 19.10.2026: קבוצות והעתקות")]
        XCTAssertEqual(Recordings.placed(linalg).map(\.number), [2, nil, 1])
    }

    func testByCubeAndOrder() {
        let list = [rec("תרגול 2"), rec("הרצאה 10"), rec("הרצאה 2"), rec("סיכום הקורס"), rec("הרצאה 2 - חלק ב")]
        let m = Recordings.byCube(list)
        XCTAssertEqual(m[.lecture]?[2]?.map(\.name), ["הרצאה 2", "הרצאה 2 - חלק ב"])
        XCTAssertEqual(m[.recitation]?[2]?.count, 1)
        XCTAssertEqual(Recordings.sorted(list).map(\.recording.name), ["הרצאה 2", "הרצאה 2 - חלק ב", "הרצאה 10", "תרגול 2", "סיכום הקורס"])
    }

    /// The bookmark's list keeps only https Panopto viewer links, per course.
    func testPayloadRecordings() throws {
        let json = #"{"base": "https://moodle.tau.ac.il", "submitted": [], "v": 4, "recordings": {"0321 - X": ["#
            + #"["הרצאה 1", "https://tau.cloud.panopto.eu/Panopto/Pages/Viewer.aspx?id=abc"], ["evil", "https://evil.example/x"],"#
            + #"["plain", "http://tau.cloud.panopto.eu/x"], ["short"]]}}"#
        var c = URLComponents(string: "taudo://sync")!
        c.queryItems = [URLQueryItem(name: "d", value: json)]
        let p = try XCTUnwrap(MoodleConnect.payload(from: c.url!))
        XCTAssertEqual(p.v, 4)
        XCTAssertEqual(p.validRecordings["0321 - X"]?.map(\.name), ["הרצאה 1"])
        XCTAssertFalse(Recordings.valid(rec("x", "panopto.eu.evil.com")))
    }
}

final class LangTests: XCTestCase {
    /// From a day on, "ago" counts calendar days, not 24-hour spans.
    func testRelativeCountsCalendarDays() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 16))!
        let ago = { (hours: Double) in now.addingTimeInterval(-hours * 3600).relative(to: now) }
        XCTAssertEqual(ago(41), ago(48), "late on the 26th is as long ago as that afternoon")
        XCTAssertNotEqual(ago(41), ago(24))
        XCTAssertNotEqual(ago(20), ago(24), "within a day it's hours")
    }

    func testJoinedFollowsFirstPiece() {
        XCTAssertEqual(Lang.isRightToLeft("0366 - אלגברה"), true)
        XCTAssertEqual(Lang.isRightToLeft("Physics 1"), false)
        XCTAssertNil(Lang.isRightToLeft("23:59"))
        XCTAssert(Lang.joined("אלגברה לינארית", "13 Dec at 23:59").hasPrefix("\u{200F}"))
        XCTAssert(Lang.joined("Linear Algebra", "13 Dec at 23:59").hasPrefix("\u{200E}"))
    }
}

/// Changing semesters, faulty calendars and moved exams must not lose anything you still need.
final class SemesterTests: XCTestCase {
    let day = 86400.0
    let key = "0366110001 - חשבון"
    let now = Settings.day(2027, 1, 31)

    func exam(_ moed: String, _ at: Date, key: String? = nil) -> MoodleEvent {
        MoodleEvent(uid: "arazim-03661100-\(moed)-\(Int(at.timeIntervalSince1970 / day))", summary: "בחינה סופית מועד \(moed)",
                    categories: [key ?? self.key], start: at, end: at)
    }
    func homework(_ n: Int, _ at: Date) -> MoodleEvent {
        MoodleEvent(uid: "\(n)@moodle.tau.ac.il", summary: "יש להגיש את 'תרגיל בית \(n)'", categories: [key], start: at, end: at)
    }
    /// Fall 2026–27 with one course, its two exams (מועד ב after spring starts) and a homework.
    func fall() -> AppData {
        var d = AppData(courses: [])
        d.addCourse(fromMoodle: key)
        d.events = [homework(3, now + 2 * day)]
        d.examsBySemester["2027a"] = [exam("א", Settings.day(2027, 2, 7)), exam("ב", Settings.day(2027, 4, 2))]
        return d
    }

    func testNextSemester() {
        let fall = Semester.known[0]
        XCTAssertEqual(Semester.next(after: fall.start).start, Settings.day(2027, 3, 9))
        XCTAssertEqual(Semester.next(after: fall.start + 7 * day).start, Settings.day(2027, 3, 9), "a start set a week late")
        let later = Semester.next(after: Settings.day(2027, 3, 9))
        XCTAssertEqual(Arazim.semester(start: later.start), "2028a", "past the known ones: a guess in the right semester")
        XCTAssertGreaterThan(later.end, later.start)
        XCTAssertFalse(self.fall().isNewSemesterDue(now: Settings.day(2027, 2, 20)), "still exams")
        XCTAssertTrue(self.fall().isNewSemesterDue(now: Settings.day(2027, 3, 3)))
    }

    func testExamsSurviveNewSemester() {
        var d = fall()
        let course = d.courses[0].id
        d.courses[0].tracks[0].cells[0] = .done
        d.setDone(d.deadlines().first { !$0.isExtra }!, true)
        d.start(.next(after: d.settings.semesterStart), archiving: [course])
        d.dropOldExams(now: now)
        XCTAssertEqual(d.deadlines().filter { $0.isExam }.count, 2, "fall's exams stay")
        // Both catalogs are asked: spring's has nothing for the course, fall's still counts.
        XCTAssertEqual(d.examCatalogs(now: now).map(\.semester), ["2027a"], "no spring courses yet")
        d.addCourse(fromMoodle: "0366120001 - חשבון 2")
        XCTAssertEqual(d.examCatalogs(now: now).map(\.semester), ["2027b", "2027a"])
        XCTAssertEqual(d.examCatalogs(now: now).map(\.keys), [["0366120001 - חשבון 2"], [key]])
        XCTAssertEqual(d.mergeExams([:], semester: "2027b", keys: ["0366120001 - חשבון 2"], now: now), .init())
        XCTAssertEqual(d.exams.count, 2)
        // The finished course: out of the list, named, not asked about, its late homework still done.
        XCTAssertEqual(d.courses.map(\.moodleKey), ["0366120001 - חשבון 2"])
        XCTAssertEqual(d.unlinkedCourseKeys, [])
        XCTAssertEqual(d.courseLabel(key), "חשבון")
        XCTAssertTrue(d.deadlines().first { !$0.isExtra }!.isDone)
        // Once they're over, fall's are forgotten.
        d.dropOldExams(now: Settings.day(2027, 4, 5))
        XCTAssertEqual(d.exams.count, 2, "kept as history while spring runs")
        d.settings.semesterStart = Settings.day(2027, 10, 31)
        d.dropOldExams(now: Settings.day(2027, 11, 5))
        XCTAssertTrue(d.exams.isEmpty)
        d.restore(course)
        XCTAssertEqual(d.courses.last?.tracks[0].cells[0], .done)
        XCTAssertTrue(d.pastCourses.isEmpty)
    }

    /// A course with nothing in Moodle's calendar gets its exams too, but only in the semester you're enrolled in it.
    func testExamsOfCourseWithoutEvents() throws {
        var d = fall()
        let quiet = "0321112101 - Computers for Physics"
        d.moodleCourseNames = [quiet: quiet]
        let keys = d.examCatalogs(now: now)[0].keys
        XCTAssertEqual(keys, [key, quiet])
        let catalog = #"{"03211121": {"exams": [{"moed": "ב", "date": "18/04/2027", "hour": "09:00", "type": "בחינה סופית"}]}}"#
        _ = d.mergeExams(try Arazim.exams(catalog: Data(catalog.utf8), moodleKeys: keys), semester: "2027a", keys: keys, now: now)
        XCTAssertEqual(d.deadlines().filter { $0.isExam && $0.event.courseKey == quiet }.count, 1)
        XCTAssertEqual(d.unlinkedCourseKeys, [], "an exam alone doesn't ask you to add the course")
        d.start(.next(after: d.settings.semesterStart), archiving: [])
        XCTAssertFalse(d.examCatalogs(now: now)[0].keys.contains(quiet))
        XCTAssertTrue(d.exams.contains { $0.courseKey == quiet }, "its exam ahead stays")
    }

    /// Putting a course away before the semester's name changes (midway, or for the summer semester) keeps its exams too.
    func testExamsSurviveArchivingWithinSemester() {
        var d = fall()
        let both = d.exams
        d.addCourse(fromMoodle: "0366120001 - חשבון 2")
        d.manual = [ManualDeadline(title: "מבחן בעל פה", due: now + 9 * day, courseID: d.courses[0].id)]
        d.start(Semester(start: d.settings.semesterStart, end: d.settings.semesterEnd), archiving: [d.courses[0].id])
        let c = d.examCatalogs(now: now)
        XCTAssertEqual(c.map(\.semester), ["2027a"])
        XCTAssertEqual(c[0].keys, [key, "0366120001 - חשבון 2"])
        XCTAssertEqual(d.mergeExams([key: both], semester: "2027a", keys: c[0].keys, now: now), .init())
        XCTAssertEqual(d.exams, both)
        XCTAssertEqual(d.courseLabel(d.deadlines().first(where: \.isManual)?.event.courseKey), "חשבון", "your own exam keeps its course")
        // A start set to the wrong year, then put right.
        d.settings.semesterStart = Settings.day(2025, 10, 18)
        d.dropOldExams(now: now)
        XCTAssertEqual(d.exams, both)
    }

    func testMergeExams() {
        var d = fall()
        let a = d.exams[0], b = d.exams[1], moved = exam("א", Settings.day(2027, 2, 9))
        XCTAssertEqual(d.mergeExams([:], semester: "2027a", keys: [key], now: now), .init())
        XCTAssertEqual(d.exams, [a, b], "a catalog without the course doesn't erase its dates")
        var c = d.mergeExams([key: [moved, b]], semester: "2027a", keys: [key], now: now)
        XCTAssertEqual(c, .init(moved: [.init(event: moved, from: a.due)]))
        XCTAssertEqual(d.exams, [moved, b])
        c = d.mergeExams([key: [moved]], semester: "2027a", keys: [key], now: now)
        XCTAssertEqual(c, .init(removed: [b]))
        c = d.mergeExams([key: [moved, b]], semester: "2027a", keys: [key], now: now)
        XCTAssertEqual(c, .init(added: [b]))
        XCTAssertEqual(d.mergeExams([key: [moved, b]], semester: "2027a", keys: [key], now: now), .init())
        // A hidden exam stays hidden when it moves, and a past one says nothing.
        d.hiddenUIDs = [moved.uid]
        XCTAssertEqual(d.mergeExams([key: [a, b]], semester: "2027a", keys: [key], now: now), .init())
        XCTAssertTrue(d.hiddenUIDs.contains(a.uid))
        XCTAssertEqual(d.mergeExams([key: [exam("א", Settings.day(2027, 2, 8)), b]], semester: "2027a", keys: [key], now: Settings.day(2027, 2, 20)), .init())
        // A course's first exams aren't news; two groups of one course give one alert.
        var g = AppData(courses: [])
        let other = "0366110002 - חשבון"
        XCTAssertEqual(g.mergeExams([key: [a], other: [exam("א", a.start, key: other)]], semester: "2027a", keys: [key, other], now: now), .init())
        XCTAssertEqual(g.mergeExams([key: [moved], other: [exam("א", moved.start, key: other)]], semester: "2027a", keys: [key, other], now: now).moved.count, 1)
    }

    func testEmptyFeedKeepsDeadlines() {
        var d = fall()
        XCTAssertTrue(d.losesDeadlines([], now: now))
        XCTAssertTrue(d.losesDeadlines([homework(1, now - 3 * day)], now: now), "only past events")
        XCTAssertFalse(d.losesDeadlines([homework(4, now + 9 * day)], now: now), "one was replaced: believable")
        XCTAssertFalse(d.losesDeadlines([homework(3, now - day)], now: now), "moved into the past")
        XCTAssertFalse(AppData(courses: []).losesDeadlines([], now: now), "a new account with nothing yet")
        XCTAssertFalse(d.losesDeadlines([], now: now + 5 * day), "nothing was ahead")
        d.hiddenUIDs = Set(d.events.map(\.uid))
        XCTAssertFalse(d.losesDeadlines([], now: now), "hiding them is the way out")
    }

    func testOldStateKeepsItsExams() throws {
        let raw = #"{"settings":{"semesterStart":"2026-10-17T21:00:00Z"},"courses":[],"exams":[{"uid":"arazim-1","summary":"בחינה","description":"","categories":[],"start":"2027-02-07T07:00:00Z","end":"2027-02-07T07:00:00Z","isAllDay":false}]}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        var d = try dec.decode(AppData.self, from: Data(raw.utf8))
        XCTAssertEqual(d.examsBySemester["2027a"]?.map(\.uid), ["arazim-1"])
        d.pastCourses = [.standard("X")]
        let back = try dec.decode(AppData.self, from: enc.encode(d))
        XCTAssertEqual(back.examsBySemester, d.examsBySemester)
        XCTAssertEqual(back.pastCourses, d.pastCourses)
    }

    /// Google can't hold alerts after midnight of the day itself: those are TAUdo's.
    func testRemindersOnTheDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let day = cal.startOfDay(for: now)
        let evening = day + 23.5 * 3600, morning = day + 9 * 3600
        XCTAssertEqual(AllDay.onTheDay(leadMinutes: [1440, 180, 60], due: evening, day: day), [180, 60])
        XCTAssertEqual(AllDay.onTheDay(leadMinutes: [1440, 600, 60], due: morning, day: day), [60])
    }
}

final class BrowserHostTests: XCTestCase {
    func testMessages() throws {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(BrowserHost.frame(["auto": true, "submitted": [47015]]))
        XCTAssertEqual(BrowserHost.read(pipe.fileHandleForReading)?["submitted"] as? [Int], [47015])
        pipe.fileHandleForWriting.write(Data([0xff, 0xff, 0xff, 0x7f]))
        XCTAssertNil(BrowserHost.read(pipe.fileHandleForReading), "too long")
    }

    func testLink() throws {
        let state = Data(#"{"settings":{"syncKey":"secret"},"courses":[]}"#.utf8)
        // The key is this install's, whatever the message says.
        let url = try XCTUnwrap(BrowserHost.link(["base": "https://moodle.tau.ac.il", "auto": true, "partial": true, "submitted": [47015], "key": "x", "courses": ["A": "חשבון & עוד + 1"]], state: state))
        let p = try XCTUnwrap(MoodleConnect.payload(from: url))
        XCTAssertEqual(p.key, "secret")
        XCTAssertEqual(p.submitted, [47015])
        XCTAssertEqual(p.auto, true); XCTAssertEqual(p.partial, true)
        XCTAssertEqual(p.courses, ["A": "חשבון & עוד + 1"])
        XCTAssertFalse(url.absoluteString.contains("%5C/"), "slashes aren't escaped: they'd push a full message over the limit")
        XCTAssertNil(BrowserHost.link([:], state: Data("{}".utf8)))
    }
}
