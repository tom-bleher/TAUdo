import AppKit
import EventKit
import Foundation
import Observation
import OSLog

@MainActor
@Observable
final class AppModel {
    static let log = Logger(subsystem: "io.github.tombleher.TAUdo", category: "sync")
    var data: AppData { didSet { save() } }
    var now = Date()
    var feedError: String?
    /// The feed error is about the link itself (rejected, expired), not the network: connecting again fixes it.
    var feedNeedsReconnect = false
    /// Set when the last bookmark click didn't get through; cleared by the next one that does.
    var bookmarkProblem: BookmarkProblem?
    var calendarStatus: String?
    /// Calendars TAUdo may write to (empty until calendar access is granted).
    var calendarChoices: [CalendarSync.Choice] = []
    /// Set while waiting for the export link to be copied in the browser.
    var connectStatus: String?
    /// What each course's folder tells (its TAU course codes), by course id.
    var files: [UUID: CourseFiles] = [:]
    /// Set if the saved state couldn't be read at launch.
    var loadError: String?
    /// While the panel is open the menu bar label is frozen: macOS closes a menu bar panel
    /// when its status item changes size underneath it.
    private(set) var panelOpen = false
    private var frozenLabel = MenuLabel(overdue: 0, title: nil)

    private let calendar = CalendarSync()
    private var loop: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var refreshAgain = false
    /// Alarms are stripped from the calendar once after calendar sync is turned off.
    private var calendarAlarmsCleared = false
    private let persist: Bool
    /// Off when the saved file exists but couldn't be read or backed up: it's never overwritten.
    private var saving = true

    static let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TAUdo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("state.json")
    }()

    init(data: AppData? = nil, persist: Bool = true) {
        self.persist = persist
        if let data { self.data = data; return }
        let raw: Data
        do { raw = try Data(contentsOf: Self.fileURL) }
        catch CocoaError.fileReadNoSuchFile { self.data = .initial; save(); return }
        catch {
            // There, but not readable right now (permissions, disk): never replace it. Work in memory only.
            self.data = .initial
            saving = false
            loadError = String(localized: "TAUdo couldn't open your saved data, so changes aren't saved until you restart it. The file is at \(Self.fileURL.path).")
            return
        }
        do {
            self.data = try Self.decoder.decode(AppData.self, from: raw)
            save()  // persist defaults filled in for new fields (e.g. the bookmark secret)
        }
        catch {
            // Never silently replace your progress: keep the unreadable file next to the new one.
            let stamp = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-")
            let backup = Self.fileURL.deletingLastPathComponent().appendingPathComponent("state.unreadable-\(stamp).json")
            self.data = .initial
            if (try? FileManager.default.copyItem(at: Self.fileURL, to: backup)) != nil {
                loadError = String(localized: "Your saved data couldn't be read, so TAUdo started fresh. The old file is kept at \(backup.path).")
                save()
            } else {
                saving = false
                loadError = String(localized: "TAUdo couldn't open your saved data, so changes aren't saved until you restart it. The file is at \(Self.fileURL.path).")
            }
        }
    }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let started = Date()
                await self.refresh()
                // Check each minute, so a new refresh interval applies right away.
                while !Task.isCancelled, Date().timeIntervalSince(started) < Double(max(5, self.data.settings.refreshMinutes) * 60) {
                    try? await Task.sleep(for: .seconds(60))
                }
            }
        }
        Task { [weak self] in
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)); self?.now = .now }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.now = .now; await self?.refresh() }
        }
        // A calendar account added in System Settings (e.g. Google) shows up in the calendar picker right away.
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshCalendarChoices() }
        }
        // New users are asked in the welcome window; existing ones at launch (asks only once).
        if data.settings.notifications && data.onboarded { Task { _ = await Notifier.requestAuthorization() } }
        if !persist { Task { await scanFiles() } }
        Notifier.sound = data.settings.notificationSound
        if persist { BrowserHost.refresh() }
        push()
    }

    // MARK: Persistence

    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.prettyPrinted, .sortedKeys]; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    private func save() {
        guard persist, saving, let raw = try? Self.encoder.encode(data) else { return }
        // The export link is a bearer token for your Moodle calendar: keep the file private.
        FileManager.default.createFile(atPath: Self.fileURL.path, contents: raw, attributes: [.posixPermissions: 0o600])
    }

    // MARK: Sync

    var syncing: Bool { syncTask != nil }

    /// Syncs Moodle, exams and course files. Returns once the data reflects everything changed before the call:
    /// a refresh requested mid-sync (e.g. a new export link) runs the sync once more and waits for that.
    func refresh() async {
        guard persist else { return }
        if let running = syncTask { refreshAgain = true; await running.value; return }
        let task = Task { await sync() }
        syncTask = task
        await task.value
    }

    private func sync() async {
        defer { syncTask = nil }
        repeat {
            refreshAgain = false
            let url = data.settings.exportURL
            if !url.isEmpty {
                do {
                    let events = try await MoodleFeed.fetch(url)
                    if data.losesDeadlines(events, now: .now) {
                        feedError = String(localized: "Moodle's calendar came without your upcoming deadlines, so TAUdo kept the ones it had. If they were really cancelled, hide them from the list.")
                        feedNeedsReconnect = false
                    } else {
                        announce(data.mergeFeed(events, now: .now))
                        data.lastSync = .now
                        feedError = nil
                    }
                } catch {
                    feedError = error.localizedDescription
                    feedNeedsReconnect = error is MoodleFeed.FeedError
                }
            } else {
                feedError = nil
            }
            await refreshExams()
            await scanFiles()
            data.autoLinkCourses(files: files)
            await organizeDownloads()
        } while refreshAgain
        now = .now
        push()
    }

    /// Exam dates from Arazim, fetched at most daily (the catalog is a few MB).
    /// On failure the last known dates stay.
    private func refreshExams() async {
        guard data.settings.fetchExams, data.examsFetched.map({ Date().timeIntervalSince($0) > 86400 }) ?? true else { return }
        let current = Arazim.semester(start: data.settings.semesterStart)
        data.dropOldExams(now: .now)
        for (semester, keys) in data.examCatalogs(now: .now) {
            guard let (body, resp) = try? await MoodleFeed.session.data(from: Arazim.catalogURL(semester)),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let fresh = try? await Task.detached(priority: .utility, operation: { try Arazim.exams(catalog: body, moodleKeys: keys) }).value
            else { continue }
            // The semester changed meanwhile: the queued refresh fetches the right catalogs.
            guard Arazim.semester(start: data.settings.semesterStart) == current else { return }
            announce(data.mergeExams(fresh, semester: semester, keys: keys, now: .now), exams: true)
            data.examsFetched = .now
        }
    }

    /// Fetches exam dates now rather than within a day (turned on, or a new semester).
    func refetchExams() {
        data.examsFetched = nil
        Task { await refresh() }
    }

    /// Indexes course folders off the main thread.
    func scanFiles() async {
        let folders = data.courses.compactMap { c in data.folder(for: c).map { (c.id, $0) } }
        let result = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: folders.map { ($0.0, CourseFiles.scan($0.1)) })
        }.value
        if result != files { files = result }
    }

    /// Alerts for deadlines Moodle just posted or moved, or exams whose dates changed.
    private func announce(_ c: AppData.FeedChanges, exams: Bool = false) {
        guard data.settings.notifications, data.settings.alertChanges else { return }
        let name = { (e: MoodleEvent) in self.data.courseIndex(for: e).map { self.data.courses[$0].name } ?? self.data.courseLabel(e.courseKey) }
        let when = { (e: MoodleEvent) in e.due.medium(time: !e.isAllDay) }
        if c.added.count > 3, !exams {
            Notifier.post(String(localized: "\(c.added.count) new deadlines on Moodle"),
                          c.added.map { "• \(Classifier.cleanTitle($0.summary)) · \(name($0))" }.joined(separator: "\n"))
        } else {
            for e in c.added {
                Notifier.post(String(localized: "New: \(Classifier.cleanTitle(e.summary))"),
                              name(e) + " · " + (exams ? when(e) : String(localized: "Due \(when(e))")), id: "new." + e.uid)
            }
        }
        for m in c.moved {
            let was = m.from.medium(time: !m.event.isAllDay)
            Notifier.post(String(localized: "Moved: \(Classifier.cleanTitle(m.event.summary))"),
                          name(m.event) + " · " + (exams ? String(localized: "Now \(when(m.event)) (was \(was))") : String(localized: "Now due \(when(m.event)) (was \(was))")),
                          id: "moved." + m.event.uid)
        }
        for e in c.removed {
            Notifier.post(String(localized: "No longer listed: \(Classifier.cleanTitle(e.summary))"),
                          name(e) + " · " + String(localized: "It was \(when(e)). Check with the university."), id: "removed." + e.uid)
        }
    }

    /// Refreshes when opening the panel if the data is older than 10 minutes.
    func refreshIfStale() {
        if data.lastSync.map({ Date().timeIntervalSince($0) > 600 }) ?? true { Task { await refresh() } }
    }

    private var moodleHost: String { URL(string: data.settings.moodleBaseURL)?.host ?? "moodle.tau.ac.il" }
    private var connectTask: Task<Void, Never>?

    /// Opens Moodle's export page in the default browser and takes the link as soon as it's copied.
    func connect() {
        let base = data.settings.moodleBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let url = URL(string: base + "/calendar/export.php") { NSWorkspace.shared.open(url) }
        connectStatus = String(localized: "In the browser: log in, choose All events and a custom range, click Get calendar URL, then copy the link.")
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let host = self?.moodleHost,
                  let link = await MoodleConnect.watchClipboard(host: host, until: .now.addingTimeInterval(15 * 60)) else {
                if !Task.isCancelled { self?.connectStatus = nil }
                return
            }
            self?.setExportLink(link)
            await self?.refresh()
        }
    }

    private func setExportLink(_ link: String) {
        connectTask?.cancel()
        data.settings.exportURL = link
        connectStatus = nil
        feedError = nil
    }

    struct BookmarkProblem: Equatable {
        var text: String
        /// Installing the bookmark again fixes it (otherwise clicking it again might).
        var reinstall: Bool
    }

    /// taudo://sync from the bookmarklet.
    func handle(_ url: URL) {
        guard url.scheme == "taudo", url.host == "sync" else { return }
        // Only accept data from this install's bookmark, for the configured Moodle site. The page always says it's
        // done, so a rejection is said here.
        guard let p = MoodleConnect.payload(from: url) else {
            return bookmarkFailed(String(localized: "TAUdo couldn't read what the bookmark sent"),
                                  String(localized: "Reload the Moodle page and click the bookmark again."), reinstall: false)
        }
        guard URL(string: p.base)?.host == moodleHost, p.key == data.settings.syncKey else {
            return bookmarkFailed(String(localized: "This TAUdo bookmark is out of date"),
                                  String(localized: "Install it again from Settings › Moodle › Install sync bookmark…"), reinstall: true)
        }
        bookmarkProblem = nil
        data.usesExtension = p.auto != nil
        data.settings.moodleBaseURL = p.base
        // A new course: get its exams now rather than within a day.
        if let courses = p.courses, !Set(courses.keys).isSubset(of: data.moodleCourseNames.keys) { data.examsFetched = nil }
        data.moodleCourseNames.merge(p.courses ?? [:]) { _, new in new }
        // Per course: one whose page didn't load this time keeps its last one.
        data.moodlePages.merge(p.validPages) { _, new in new }
        data.autoLinkCourses(files: files)
        // nil: the bookmark couldn't check (or, before version 4, doesn't), so nothing was learned about submissions.
        let checked = p.submitted != nil
        if checked, p.partial != true { data.lastStatusCheck = .now }
        if let t = p.took { Self.log.notice("bookmark sync took \(t.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value) ms" }.joined(separator: ", "), privacy: .public)") }
        // Replace per course: a course whose block didn't answer this time keeps its last list.
        data.recordings.merge(p.validRecordings.filter { !$0.value.isEmpty }) { _, new in new }
        if data.usesExtension {
            // Firefox updates it within a day; if that didn't happen, the panel says so.
            if (p.v ?? 1) < MoodleConnect.bookmarkVersion {
                bookmarkProblem = BookmarkProblem(text: String(localized: "TAUdo's Firefox extension is out of date."), reinstall: true)
            }
        } else if !p.checksSubmissions {
            // Stays in the panel: until it's replaced, nothing you hand in gets marked.
            bookmarkFailed(String(localized: "This TAUdo bookmark is too old to check submissions"),
                           String(localized: "Install the new one and delete the old one from your browser."), reinstall: true)
        } else if (p.v ?? 1) < MoodleConnect.bookmarkVersion {
            Notifier.post(String(localized: "Update your TAUdo bookmark"),
                          String(localized: "The new bookmark also finds submissions with a due date far ahead. Install it again from Settings › Moodle, and delete the old one."), id: "bookmark.old")
        }
        if let dl = p.download, dl.count > 0 {
            data.downloads.removeAll { $0.courseID == dl.courseID }
            data.downloads.append(DownloadManifest(courseID: dl.courseID, name: dl.name, sections: dl.sections ?? [:], count: dl.count))
            watchDownloads()
        }
        if let s = p.exportURL, let link = MoodleConnect.exportLink(s, host: moodleHost) { setExportLink(link) }
        // Mark what's submitted right away, and again once the feed is fetched: a first sync (or one with a new link)
        // brings the deadlines the report is about.
        let ids = Set(p.submitted ?? [])
        let marked = data.applySubmissions(ids)
        push()
        Task {
            await refresh()
            let later = data.applySubmissions(ids)
            // Remember links for the events TAUdo has, dropping those of events that are gone.
            let known = Set(data.events.compactMap(\.moodleEventID).map(String.init))
            data.moodleLinks = data.moodleLinks.merging(p.validLinks(host: moodleHost)) { _, new in new }.filter { known.contains($0.key) }
            push()
            if p.auto == true {
                // Nobody asked: only say what's new. If it couldn't check, it tries again by itself.
                if !(marked + later).isEmpty { reportSubmissions(marked + later) }
            } else if !checked && p.checksSubmissions {
                bookmarkFailed(String(localized: "Couldn't check submissions on Moodle"),
                               String(localized: "Reload the Moodle page and click the bookmark again."), reinstall: false)
            } else if checked {
                reportSubmissions(marked + later)
            }
        }
    }

    private func bookmarkFailed(_ title: String, _ body: String, reinstall: Bool) {
        bookmarkProblem = BookmarkProblem(text: title + ". " + body, reinstall: reinstall)
        Notifier.post(title, body, id: "bookmark.result")
    }

    /// What a bookmark click changed, so "nothing happened" can't be mistaken for a sync that didn't work.
    private func reportSubmissions(_ marked: [Deadline]) {
        guard data.settings.notifications else { return }
        if marked.isEmpty {
            Notifier.post(String(localized: "Checked Moodle: nothing new submitted"),
                          String(localized: "An assignment counts once Moodle says Submitted for grading."), id: "bookmark.result")
        } else {
            Notifier.post(String(localized: "Marked as submitted"),
                          marked.map { "• \($0.title) · \(courseName($0))" }.joined(separator: "\n"), id: "bookmark.result")
        }
    }

    /// Connects the Firefox extension to this TAUdo and opens Firefox's prompt to install it.
    func installExtension() {
        guard let firefox = BrowserHost.firefox else { return }
        do { try BrowserHost.register() }
        catch { bookmarkProblem = BookmarkProblem(text: error.localizedDescription, reinstall: true); return }
        NSWorkspace.shared.open([BrowserHost.download], withApplicationAt: firefox, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Course downloads

    private var downloadWatch: Task<Void, Never>?

    /// Files the bookmark's downloads as they land in ~/Downloads (checks every few seconds for 5 minutes).
    func watchDownloads() {
        downloadWatch?.cancel()
        downloadWatch = Task { [weak self] in
            for _ in 0..<100 {
                guard let self, !Task.isCancelled else { return }
                await self.organizeDownloads()
                if self.data.downloads.isEmpty { return }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// Where a downloaded course goes: its tracked course's folder, else <coursework folder>/<course>,
    /// else ~/Downloads/TAUdo/<course>.
    func folder(for m: DownloadManifest) -> URL {
        let course = data.course(matching: m.name).map { data.courses[$0] }
        if let course, let f = data.folder(for: course) { return f }
        let name = DownloadOrganizer.name(course?.name ?? AppData.readableName(m.name), or: "Course \(m.courseID)")
        let root = data.settings.courseworkFolder.isEmpty
            ? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].appendingPathComponent("TAUdo")
            : URL(fileURLWithPath: (data.settings.courseworkFolder as NSString).expandingTildeInPath)
        return root.appendingPathComponent(name, isDirectory: true)
    }

    /// Set while files are being filed: the download watcher and the sync both ask, and two runs at once would
    /// race on the same files.
    private var organizing = false

    func organizeDownloads() async {
        guard !data.downloads.isEmpty, !organizing else { return }
        organizing = true; defer { organizing = false }
        let jobs = data.downloads.map { ($0, folder(for: $0)) }
        let moved = await Task.detached(priority: .utility) { DownloadMover.run(jobs) }.value
        for (m, folder) in jobs {
            let n = moved[m.courseID] ?? 0
            // The same download, not a newer one of the course started meanwhile (its count starts afresh).
            guard n > 0, let i = data.downloads.firstIndex(where: { $0.courseID == m.courseID && $0.started == m.started }) else { continue }
            data.downloads[i].filed += n
            let total = data.downloads[i].filed
            // One notification per course download, updated as files arrive.
            Notifier.post(String(localized: "Saved \(total) files from \(AppData.readableName(m.name))"),
                          folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"), id: "dl.\(m.courseID)", open: folder)
            if total >= data.downloads[i].count { data.downloads.remove(at: i) }
        }
        // Give up on downloads that never arrived.
        data.downloads.removeAll { Date().timeIntervalSince($0.started) > 7 * 86400 }
    }

    /// Pushes current state to Apple Calendar and reminders. Debounced: clicking through cubes triggers one push.
    func push() {
        let previous = pushTask
        previous?.cancel()
        pushTask = Task { [weak self] in
            // One push at a time: a superseded one stops early, and this one starts after it.
            await previous?.value
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, !Task.isCancelled, persist else { return }
            let s = data.settings
            Notifier.sound = s.notificationSound
            // With calendar sync working, the calendar's alerts remind you (and reach your iPhone via iCloud).
            // If it failed, TAUdo's own reminders do; and on the day itself where the calendar can't.
            var alerts = CalendarAlerts.none
            if s.calendarSync {
                calendarAlarmsCleared = false
                alerts = await syncCalendar()
            } else if let id = s.calendarID, calendar.hasAccess, !calendarAlarmsCleared {
                // Sync was turned off: leave the events, but drop their alerts so you aren't reminded twice.
                calendarAlarmsCleared = true
                do { try calendar.removeAlarms(fromCalendar: id) }
                catch { calendarStatus = String(localized: "Calendar sync failed: \(error.localizedDescription)") }
            }
            // Read after the awaits above, so course indices match the courses as they are now.
            let deadlines = data.deadlines()
            let names = Dictionary(deadlines.map { ($0.id, self.courseName($0)) }, uniquingKeysWith: { a, _ in a })
            let links = Dictionary(deadlines.map { ($0.id, self.data.moodleURL(for: $0.event)) }, uniquingKeysWith: { a, _ in a })
            let leads = { (d: Deadline) -> [Int] in
                switch alerts {
                case _ where !s.notifications: []
                case .none: s.reminderMinutes
                case .beforeTheDay: AllDay.onTheDay(leadMinutes: s.reminderMinutes, due: d.due, day: AllDay.day(of: d.event, isDeadline: true))
                case .all: []
                }
            }
            await Notifier.reschedule(.init(deadlines: deadlines, courseName: { names[$0.id] ?? "" }, leadMinutes: leads,
                                            digestHour: s.notifications ? s.digestHour : nil, link: { links[$0.id] ?? nil }))
        }
    }

    /// Which reminders the calendar gives.
    private enum CalendarAlerts { case none, beforeTheDay, all }

    /// Mirrors the deadlines into the calendar. Returns which of its alerts will fire (none if it didn't work).
    private func syncCalendar() async -> CalendarAlerts {
        do {
            if !calendar.hasAccess, !(try await calendar.requestAccess()) {
                calendarStatus = String(localized: "No calendar access. Allow TAUdo in System Settings › Privacy & Security › Calendars.")
                return .none
            }
            let cal = try calendar.calendar(id: data.settings.calendarID, name: data.settings.calendarName)
            refreshCalendarChoices()
            if data.settings.calendarID != cal.calendarIdentifier { data.settings.calendarID = cal.calendarIdentifier }
            // Read after the access prompt, so course indices match the courses as they are now.
            let onTheDay = CalendarSync.alertsOnTheDay(cal)
            let r = try calendar.sync(plannedEvents(data.deadlines(), alertsOnTheDay: onTheDay), into: cal, keepBefore: data.settings.semesterStart)
            calendarStatus = String(localized: "Calendar “\(cal.title)” is up to date") + (r.created + r.updated + r.deleted > 0 ? " " + Lang.ltr("(+\(r.created) ~\(r.updated) −\(r.deleted))") : "")
            return onTheDay ? .all : .beforeTheDay
        } catch {
            calendarStatus = String(localized: "Calendar sync failed: \(error.localizedDescription)")
            return .none
        }
    }

    func refreshCalendarChoices() {
        calendarChoices = calendar.hasAccess ? calendar.writableCalendars() : []
    }

    /// Moves TAUdo's events to another calendar (nil: a new calendar of its own), clearing them from the old one.
    func useCalendar(_ id: String?) {
        let old = data.settings.calendarID
        guard id != old else { return }
        if let old, calendar.hasAccess {
            do { try calendar.removeOurEvents(fromCalendar: old) }
            catch { calendarStatus = String(localized: "Calendar sync failed: \(error.localizedDescription)") }
        }
        data.settings.calendarID = id
        push()
    }

    func plannedEvents(_ deadlines: [Deadline], alertsOnTheDay: Bool = true) -> [CalendarSync.Planned] {
        let byUID = Dictionary(deadlines.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let s = data.settings
        // Courses you said aren't yours and deadlines you hid stay out of the calendar too.
        let hidden = data.ignoredCourseKeys
        var events = data.events
            .filter { !($0.courseKey.map(hidden.contains) ?? false) && !data.hiddenUIDs.contains($0.uid) }
            .filter { s.calendarIncludesAllEvents || byUID[$0.uid] != nil }
        events += deadlines.filter(\.isExtra).map(\.event)
        return events.map { e in
            let d = byUID[e.uid]
            let course: String? = (d?.courseIndex ?? data.courseIndex(for: e)).map { data.courses[$0].name } ?? e.courseKey.map(data.courseLabel)
            var title = (course.map { "[\($0)] " } ?? "") + Classifier.cleanTitle(e.summary)
            if let d { title = (d.isDone ? "✅ " : d.due < now ? "🔴 " : "⬜ ") + title }
            // All-day events on the day they fall; the time goes in the title.
            let moment = d != nil ? e.due : e.start
            let day = AllDay.day(of: e, isDeadline: d != nil)
            if !e.isAllDay { title += " · " + AllDay.time(moment, day: day) }
            let leads = alertsOnTheDay ? s.reminderMinutes
                : s.reminderMinutes.filter { !AllDay.onTheDay(leadMinutes: s.reminderMinutes, due: e.due, day: day).contains($0) }
            let alarms = d.map { $0.isDone ? [] : AllDay.alarms(leadMinutes: leads, due: e.due, day: day) } ?? []
            return .init(uid: e.uid, title: title, start: day, end: day,
                         isAllDay: true, notes: e.description, url: data.moodleURL(for: e), alarms: alarms)
        }
    }

    // MARK: Menu bar label

    struct MenuLabel: Equatable { var overdue: Int; var title: String? }

    var menuLabel: MenuLabel {
        if panelOpen { return frozenLabel }
        let title: String? = switch data.settings.menuBar {
        case .icon: nil
        case .timeLeft: next.map { Self.remaining($0.due, now: now) }
        case .deadline: next.map(menuTitle)
        }
        return MenuLabel(overdue: overdueCount, title: title)
    }

    func panelDidOpen() { frozenLabel = menuLabel; panelOpen = true }
    func panelDidClose() { panelOpen = false }

    // MARK: Derived

    var deadlines: [Deadline] { data.deadlines() }

    private var due: [Deadline] { data.dueDeadlines() }

    /// Upcoming exams, for the Exams tab; one under way stays until it ends.
    var exams: [Deadline] { deadlines.filter { $0.isExam && $0.event.end >= now } }

    /// Not done and missed within the last week.
    var overdue: [Deadline] {
        due.filter { !$0.isDone && $0.due < now && $0.due > now.addingTimeInterval(-7 * 86400) }
    }

    /// Open deadlines shown in the panel: upcoming ones, plus overdue ones if you chose to see them.
    var open: [Deadline] {
        (data.settings.showOverdue ? overdue : []) + due.filter { !$0.isDone && $0.due >= now }
    }

    var next: Deadline? { open.first { $0.due >= now } }

    /// Moodle deadlines of the last week that passed since the bookmark last checked submissions and aren't ticked:
    /// whether they were handed in is known only once the bookmark is clicked again.
    var uncheckedSubmissions: [Deadline] {
        let since = max(data.lastStatusCheck ?? .distantPast, now.addingTimeInterval(-7 * 86400))
        return deadlines.filter { !$0.isDone && !$0.isExtra && !$0.isExam && $0.due < now && $0.due > since }
    }

    /// "Submissions checked 2 days ago": when the bookmark last told TAUdo what you've handed in.
    var submissionsStatus: String {
        data.lastStatusCheck.map { String(localized: "Submissions checked \($0.relative(to: now))") }
            ?? String(localized: "Submissions never checked")
    }

    /// Your Moodle's dashboard, to click the bookmark on.
    func openMoodle() {
        let base = data.settings.moodleBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if let url = URL(string: base + "/my/") { NSWorkspace.shared.open(url) }
    }

    /// Ticked deadlines that are still current (due within the last week or later), so a tick can be undone.
    var completed: [Deadline] {
        due.filter { $0.isDone && $0.due > now.addingTimeInterval(-7 * 86400) }
    }
    /// Shown in the menu bar only when overdue deadlines are shown.
    var overdueCount: Int { data.settings.showOverdue ? overdue.count : 0 }

    func courseName(_ d: Deadline) -> String {
        d.courseIndex.flatMap { data.courses.indices.contains($0) ? data.courses[$0].name : nil } ?? data.courseLabel(d.event.courseKey)
    }

    var unlinkedMoodleCourses: [String] { data.unlinkedCourseKeys }

    /// Set to show the "New Semester" sheet in Settings › General.
    var startingSemester = false

    func start(_ s: Semester, archiving finished: Set<UUID>) {
        data.start(s, archiving: finished)
        push()
    }

    func addCourse(fromMoodle key: String) {
        data.addCourse(fromMoodle: key)
        push()
    }

    /// "Not my course": its deadlines stop showing (undo in Settings › Moodle).
    func ignore(moodleCourse key: String) {
        data.ignoredCourseKeys.insert(key)
        push()
    }

    func finishOnboarding() { data.onboarded = true }

    /// Asks for TAUdo's window from outside SwiftUI (launch, reopen); the menu bar label opens it.
    private(set) var windowRequests = 0
    func showWindow() { windowRequests += 1 }

    /// Moodle courses you said aren't yours that still have events in the feed (last year's don't count).
    var hiddenCourseCount: Int {
        data.ignoredCourseKeys.intersection(data.events.compactMap(\.courseKey)).count
    }

    /// Deadlines hidden one by one with "Hide (not mine)" that are still in the feed.
    var hiddenDeadlineCount: Int { data.hiddenUIDs.intersection((data.events + data.exams).map(\.uid)).count }

    func showHiddenDeadlines() {
        data.hiddenUIDs = []
        push()
    }

    func show(moodleCourse key: String) {
        data.ignoredCourseKeys.remove(key)
        push()
    }

    /// An exam or deadline of your own, added from the panel or Settings.
    func addDeadline(title: String, due: Date, courseID: UUID?) {
        data.manual.append(ManualDeadline(title: title, due: due, courseID: courseID))
        push()
    }

    func link(_ key: String, to courseID: UUID) {
        guard let i = data.courses.firstIndex(where: { $0.id == courseID }) else { return }
        data.courses[i].moodleKey = key
        push()
    }

    /// e.g. "Calculus HW 4 · 2d"
    func menuTitle(_ d: Deadline) -> String {
        let course = courseName(d).split(separator: " ").first.map(String.init) ?? ""
        let what = d.isExam ? String(localized: "Exam") : Classifier.assignmentNumber(d.event.summary).map { String(localized: "HW \($0)") } ?? String(d.title.prefix(14))
        return [course, what].filter { !$0.isEmpty }.joined(separator: " ") + " · " + Self.remaining(d.due, now: now)
    }

    static func remaining(_ due: Date, now: Date) -> String {
        let s = due.timeIntervalSince(now)
        if s < 0 { return String(localized: "overdue") }
        if s < 3600 { return String(localized: "\(max(1, Int(s / 60)))m", comment: "minutes left") }
        if s < 86400 { return String(localized: "\(Int(s / 3600))h", comment: "hours left") }
        return String(localized: "\(Int(s / 86400))d", comment: "days left")
    }

    // MARK: Actions

    func cycle(_ ci: Int, _ ti: Int, _ i: Int) {
        data.courses[ci].tracks[ti].cells[i] = data.courses[ci].tracks[ti].cells[i].next
        push()
    }

    func set(_ ci: Int, _ ti: Int, _ i: Int, _ s: CellState) {
        data.courses[ci].tracks[ti].cells[i] = s
        push()
    }

    /// "The class is here": stores the difference from the computed position, so it keeps advancing.
    func setClassPosition(_ ci: Int, _ ti: Int, to pos: Int) {
        var t = data.courses[ci].tracks[ti]
        t.classOffset = 0
        let computed = Pacing.classPosition(t, links: data.homeworkLinks(course: ci), settings: data.settings, now: now)
        data.courses[ci].tracks[ti].classOffset = pos - computed
    }

    func markDone(uid: String) {
        guard let d = deadlines.first(where: { $0.id == uid }), !d.isDone else { return }
        data.setDone(d, true)
        push()
    }

    func toggle(_ d: Deadline) {
        data.setDone(d, !d.isDone)
        push()
    }

    func hide(_ d: Deadline) {
        if d.isManual { data.manual.removeAll { $0.uid == d.id } } else { data.hiddenUIDs.insert(d.id) }
        push()
    }
}
