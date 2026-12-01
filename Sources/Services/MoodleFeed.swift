import Foundation

enum MoodleFeed {
    struct FeedError: LocalizedError { var errorDescription: String? }

    /// Accepts webcal:// or https:// Moodle export links. Always asks for all events, and for a range that reaches past
    /// this week or month (the token doesn't cover these, so a link copied with "This week" still gets everything).
    static func normalize(_ raw: String) throws -> URL {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^webcal://", with: "https://", options: [.regularExpression, .caseInsensitive])
        guard var c = URLComponents(string: s), c.scheme == "https", c.host != nil,
              c.path.hasSuffix("/calendar/export_execute.php") else {
            throw FeedError(errorDescription: String(localized: "Not a Moodle calendar export link (…/calendar/export_execute.php)."))
        }
        var items = c.queryItems ?? []
        guard items.contains(where: { $0.name == "authtoken" }) else { throw FeedError(errorDescription: String(localized: "The export link is incomplete (no authtoken).")) }
        func put(_ name: String, _ value: String, unless keep: Set<String> = []) {
            if let i = items.firstIndex(where: { $0.name == name }) {
                if !keep.contains(items[i].value ?? "") { items[i].value = value }
            } else {
                items.append(.init(name: name, value: value))
            }
        }
        put("preset_what", "all")
        // "recentupcoming" is what the bookmark asks for when the form offers no custom range.
        put("preset_time", "custom", unless: ["custom", "recentupcoming"])
        c.queryItems = items
        return c.url!
    }

    /// Waits for the network instead of failing at once (e.g. on wake, while Wi-Fi reconnects), for up to a minute.
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.waitsForConnectivity = true
        c.timeoutIntervalForResource = 60
        return URLSession(configuration: c)
    }()

    static func fetch(_ exportURL: String) async throws -> [MoodleEvent] {
        var req = URLRequest(url: try normalize(exportURL), timeoutInterval: 20)
        req.setValue("text/calendar", forHTTPHeaderField: "Accept")
        let (data, resp) = try await session.data(for: req)
        if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
            throw FeedError(errorDescription: String(localized: "Moodle returned HTTP \(h.statusCode). The academic year may have changed: reconnect Moodle."))
        }
        let text = String(decoding: data, as: UTF8.self)
        // Checked only without a calendar: an event's text may mention the phrase.
        guard text.contains("BEGIN:VCALENDAR") else {
            if text.range(of: "invalid authentication", options: .caseInsensitive) != nil {
                throw FeedError(errorDescription: String(localized: "Moodle rejected the calendar link. Reconnect Moodle to get a new one."))
            }
            throw FeedError(errorDescription: String(localized: "Moodle returned a web page instead of a calendar. Reconnect Moodle."))
        }
        return ICS.parse(text)
    }
}
