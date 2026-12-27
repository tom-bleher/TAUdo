import AppKit
import Foundation

/// Connecting to Moodle through the user's own browser. TAUdo never sees the browser session or password:
/// it gets the calendar export link from the clipboard, or from the "TAUdo sync" bookmarklet via taudo://sync.
enum MoodleConnect {
    /// What the bookmarklet sends from a signed-in Moodle page.
    struct Payload: Decodable {
        /// This install's secret (Settings.syncKey), baked into the bookmark.
        var key: String?
        var base: String
        var exportURL: String?
        /// Moodle event IDs of assignment deadlines whose page says "submitted" (bookmark version 4 and up).
        /// nil if they couldn't be checked: then nothing counts as submitted.
        /// Quizzes aren't checked: a quiz page lists abandoned and never-submitted attempts the same way as finished ones.
        var submitted: [Int]?
        /// Moodle event ID → its activity page, from Moodle's calendar.
        var links: [String: String]?
        /// Course shortname → full name, from Moodle's calendar.
        var courses: [String: String]?
        /// Course shortname → its course page and items (bookmark version 7 and up).
        var pages: [String: Lossy<MoodleCoursePage>]?
        /// Set when the bookmark was clicked on a course page and you chose to download its files.
        var download: Download?
        /// Course shortname → its Panopto recordings as [name, viewer URL]. Only courses whose Panopto block answered.
        var recordings: [String: [[String]]]?
        /// Bookmark version: 2 and up send recordings, 4 and up confirmed submissions. nil before version 2.
        var v: Int?
        /// Whether this bookmark's version checks submissions at all.
        var checksSubmissions: Bool { (v ?? 1) >= 4 }
        /// Sent by the browser extension: whether it checked by itself, or you clicked its button. nil from the bookmark.
        var auto: Bool?
        /// Only says that the assignment you just handed in is submitted, nothing about the others.
        var partial: Bool?
        /// Milliseconds after the click when each part of the sync finished (link, submissions, panopto, download).
        var took: [String: Int]?

        struct Download: Decodable {
            var courseID: Int
            var name: String
            var sections: [String: String]?
            var count: Int
        }

        /// The activity links that are pages of `host`'s Moodle activities, by Moodle event ID.
        func validLinks(host: String) -> [String: String] {
            (links ?? [:]).filter { id, s in
                guard Int(id) != nil, let u = URL(string: s), u.scheme == "https", u.host == host else { return false }
                return u.path.contains("/mod/")
            }
        }

        /// The course pages, keeping items whose module type can be part of a URL path.
        var validPages: [String: MoodleCoursePage] {
            (pages ?? [:]).compactMapValues(\.value).filter { $0.value.id > 0 }.mapValues { page in
                var page = page
                page.items = page.items.prefix(300).filter { i in
                    i.id > 0 && !i.name.isEmpty && !i.module.isEmpty && i.module.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_") }
                }
                return page
            }
        }

        /// The recordings that are Panopto viewer links, by course.
        var validRecordings: [String: [Recording]] {
            (recordings ?? [:]).mapValues { list in
                list.prefix(300).compactMap { p in
                    guard p.count == 2, let url = URL(string: p[1]) else { return nil }
                    let r = Recording(name: p[0].trimmingCharacters(in: .whitespacesAndNewlines), url: url)
                    return Recordings.valid(r) ? r : nil
                }
            }
        }

    }

    /// A part of the payload that decodes to nil instead of failing, so one bad course page can't lose the whole sync.
    struct Lossy<T: Decodable>: Decodable {
        var value: T?
        init(from d: Decoder) { value = try? T(from: d) }
    }

    /// The version of the bookmark this TAUdo makes; older ones are asked to be installed again.
    static let bookmarkVersion = 8

    /// A usable export link for `host`, or nil (wrong site, not an export link, or the guest account).
    static func exportLink(_ s: String, host: String) -> String? {
        guard let url = try? MoodleFeed.normalize(s), url.host == host,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.queryItems?.first(where: { $0.name == "userid" })?.value != "1" else { return nil }
        return url.absoluteString
    }

    static func payload(from url: URL) -> Payload? {
        guard url.scheme == "taudo", url.host == "sync",
              let d = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "d" })?.value
        else { return nil }
        guard d.utf8.count < 200_000, var p = try? JSONDecoder().decode(Payload.self, from: Data(d.utf8)) else { return nil }
        p.submitted = p.submitted.map { Array($0.prefix(2000)) }
        p.links = p.links.map { Dictionary(uniqueKeysWithValues: $0.prefix(2000).map { ($0.key, $0.value) }) }
        return p
    }

    /// Waits for an export link to be copied (Moodle › Calendar › Export › Get calendar URL › copy).
    /// Only looks at the clipboard when it changes, and only until `deadline`.
    static func watchClipboard(host: String, until deadline: Date) async -> String? {
        let pb = NSPasteboard.general
        var seen = pb.changeCount
        while Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            guard pb.changeCount != seen else { continue }
            seen = pb.changeCount
            // Only read the clipboard when it holds a web link, so copied passwords are never read.
            guard await isWebLink(pb) else { continue }
            if let s = pb.string(forType: .string), s.contains("export_execute.php"), let link = exportLink(s, host: host) { return link }
        }
        return nil
    }

    /// Asks macOS whether the clipboard holds a URL without reading it (macOS 15.4+), so copied passwords are
    /// never read and no clipboard-privacy prompt appears. Older systems have no such prompt: read as before.
    private static func isWebLink(_ pb: NSPasteboard) async -> Bool {
        guard #available(macOS 15.4, *) else { return true }
        return (try? await pb.detectedPatterns(for: [\.probableWebURL]).contains(\.probableWebURL)) ?? false
    }

    /// The bookmarklet: runs in a signed-in Moodle tab, reads what TAUdo needs (extension/gather.js and page.js, shared
    /// with the browser extension) and hands it to TAUdo through taudo://sync.
    static let bookmarkletSource = #"""
    (async () => {
      // Only on your Moodle: another page could imitate Moodle's page objects (even URL or JSON), not its address.
      if (location.origin !== __ORIGIN__) { alert(__LOGIN__); return; }
      const cfg = window.M && window.M.cfg;
      if (!cfg || !cfg.sesskey || !document.querySelector('a[href*="/login/logout.php"]')) { alert(__LOGIN__); return; }
    __SCRIPTS__
      await taudoClick({cfg, base: __BASE__, strings: __STRINGS__, send: payload => {
        location.href = "taudo://sync?d=" + encodeURIComponent(JSON.stringify({...payload, key: __KEY__}));
      }});
    })();
    """#

    /// A script from extension/ (in the app's resources, and the test bundle's).
    static func script(_ name: String) -> String {
        guard let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "js"),
              let s = try? String(contentsOf: url, encoding: .utf8) else { fatalError("\(name).js is missing from the app") }
        return s
    }
    private final class BundleToken {}

    /// The bookmark for `base` (your Moodle, e.g. https://moodle.tau.ac.il), carrying your sync key.
    static func bookmarkletURL(key: String, base: String) -> String {
        func js(_ v: some Encodable) -> String { (try? String(data: JSONEncoder().encode(v), encoding: .utf8)) ?? "null" }
        let base = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let origin = URL(string: base).flatMap { u in u.host.map { "\(u.scheme ?? "https")://\($0)" + (u.port.map { ":\($0)" } ?? "") } } ?? base
        // The extension has its own copy of these in extension/_locales.
        let strings = [
            "dir": Lang.isHebrew ? "rtl" : "ltr",
            "ask": String(localized: "TAUdo: download all files from this course to your course folder?"),
            "gathering": String(localized: "Gathering from Moodle…"),
            "done": String(localized: "Done · opening TAUdo"),
            "noCheck": String(localized: "Couldn't check submissions · opening TAUdo"),
            "files": String(localized: "Downloading files {n}/{total}", comment: "Keep {n} and {total} as they are"),
            "sent": String(localized: "{n} files on their way · opening TAUdo", comment: "Keep {n} as it is"),
        ]
        // The scripts go in last: nothing in them is a placeholder.
        let code = bookmarkletSource
            .replacingOccurrences(of: "__ORIGIN__", with: js(origin)).replacingOccurrences(of: "__BASE__", with: js(base))
            .replacingOccurrences(of: "__LOGIN__", with: js(String(localized: "TAUdo: open Moodle and log in first, then click this bookmark again.")))
            .replacingOccurrences(of: "__STRINGS__", with: js(strings)).replacingOccurrences(of: "__KEY__", with: js(key))
            .replacingOccurrences(of: "__SCRIPTS__", with: script("gather") + script("page"))
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.hasPrefix("//") }.joined(separator: "\n")
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-_.!~*'()")
        return "javascript:" + code.addingPercentEncoding(withAllowedCharacters: allowed)!
    }

    /// Writes a small page with the draggable bookmark and opens it in the default browser.
    static func openBookmarkletPage(key: String, base: String) {
        let style = """
        <style>:root{color-scheme:light dark}
        body{font:16px/1.6 -apple-system,system-ui,sans-serif;max-width:560px;margin:4rem auto;padding:0 1.25rem;color:#1d1d1f;background:#fff}
        h1{font-size:1.6rem;margin:0 0 1.25rem}p{color:#424245}ol{padding-inline-start:1.2rem}li{margin:.4rem 0}
        .drag{display:flex;align-items:center;gap:1rem;padding:1.25rem;border:2px dashed #b8c2d6;border-radius:14px;margin-bottom:1.5rem}
        .drag span{color:#6e6e73;font-size:.9rem}
        a.bm{flex:none;padding:.6rem 1.1rem;border-radius:10px;background:#0d2b5c;color:#fff;text-decoration:none;font-weight:600;cursor:grab}
        @media(prefers-color-scheme:dark){body{background:#1c1c1e;color:#f5f5f7}p{color:#c7c7cc}.drag{border-color:#48526a}.drag span{color:#98989d}a.bm{background:#3b6fd4}}
        </style>
        """
        let link = bookmarkletURL(key: key, base: base)
        let html = Lang.isHebrew ? """
        <!doctype html><html dir="rtl" lang="he"><meta charset="utf-8"><title>סימניית הסנכרון של TAUdo</title>\(style)
        <h1>סימניית הסנכרון של TAUdo</h1>
        <div class="drag"><a class="bm" href="\(link)">סנכרון TAUdo</a><span>גררו את הכפתור לסרגל הסימניות שבראש החלון</span></div>
        <ol><li>גררו את הכפתור לסרגל הסימניות (<span dir="ltr">⇧⌘B</span> מציג אותו אם הוא מוסתר).</li>
        <li>פתחו את Moodle והתחברו.</li>
        <li>לחצו על <b>סנכרון TAUdo</b> ואשרו לדפדפן לפתוח את TAUdo.</li></ol>
        <p>הסימנייה קשורה ל־TAUdo שבמחשב הזה, כך שדפים אחרים לא יכולים לשלוח לו נתונים. אל תשתפו אותה.</p>
        <p>TAUdo מקבל את קישור היומן ולומד אילו מטלות כבר הגשתם ואילו הקלטות יש ב־Panopto לכל קורס. לחצו עליה שוב בכל פעם שאתם מגישים משהו: בלי זה TAUdo לא רואה הגשות. מועדי ההגשה מתעדכנים מעצמם.</p>
        <p><b>הורדת חומרי קורס:</b> לחיצה על הסימנייה בדף של קורס מציעה להוריד את כל הקבצים שלו. TAUdo מסדר אותם בתיקיית הקורס, לפי נושאים. ייתכן שהדפדפן יבקש אישור להורדת כמה קבצים.</p>
        """ : """
        <!doctype html><html lang="en"><meta charset="utf-8"><title>TAUdo sync bookmark</title>\(style)
        <h1>TAUdo sync bookmark</h1>
        <div class="drag"><a class="bm" href="\(link)">TAUdo sync</a><span>Drag this button onto the bookmarks bar at the top of the window</span></div>
        <ol><li>Drag the button onto your bookmarks bar. Show the bar with ⇧⌘B if it's hidden.</li>
        <li>Open Moodle and log in.</li>
        <li>Click <b>TAUdo sync</b>. Allow the browser to open TAUdo.</li></ol>
        <p>The bookmark is tied to this Mac's TAUdo, so other pages can't send it data. Don't share it.</p>
        <p>TAUdo then gets your calendar link and learns which assignments you've submitted and which recordings each course has on Panopto. Click it again whenever you hand something in: TAUdo can't see submissions otherwise. Deadlines refresh on their own.</p>
        <p><b>Course materials:</b> click the bookmark on a course page to download all its files. TAUdo files them into the course folder, by section. Your browser may ask to allow multiple downloads.</p>
        """
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TAUdo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("TAUdo sync bookmark.html")
        try? html.write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }
}
