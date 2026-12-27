import AppKit
import Foundation

/// The Firefox extension's way in. Firefox starts TAUdo's own program with the extension's message on standard input
/// (native messaging), and that hands it to the running app as a taudo:// link, so the browser asks nothing.
enum BrowserHost {
    static let name = "io.github.tombleher.taudo"
    static let extensionID = "taudo@tom-bleher.github.io"
    /// The signed extension: scripts/extension.sh publishes it.
    /// Until it has, Settings doesn't offer it.
    static let isPublished = false
    static let download = URL(string: "https://github.com/tom-bleher/TAUdo/releases/download/extension/taudo.xpi")!

    /// Firefox passes the manifest's path and the extension's ID.
    static var isRequested: Bool { CommandLine.arguments.dropFirst().last == extensionID }

    // MARK: Setup

    static let manifestURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Mozilla/NativeMessagingHosts/\(name).json")

    static func manifest(program: String) -> Data {
        let m: [String: Any] = ["name": name, "description": "TAUdo", "path": program, "type": "stdio", "allowed_extensions": [extensionID]]
        return try! JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Tells Firefox where TAUdo is.
    static func register() throws {
        guard let program = Bundle.main.executablePath else { return }
        try FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manifest(program: program).write(to: manifestURL, options: .atomic)
    }

    /// Keeps that up to date once you've set it up, in case TAUdo moved.
    static func refresh() {
        guard let old = try? Data(contentsOf: manifestURL), let program = Bundle.main.executablePath, old != manifest(program: program) else { return }
        try? register()
    }

    @MainActor static var firefox: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "org.mozilla.firefox") }

    // MARK: One message

    /// Messages are JSON after their length in 4 bytes. TAUdo takes 200 kB, so anything far above that isn't from the extension.
    static func read(_ input: FileHandle) -> [String: Any]? {
        guard let head = try? input.read(upToCount: 4), head.count == 4 else { return nil }
        let n = head.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard n < 1_000_000 else { return nil }
        var body = Data()
        while body.count < n, let more = try? input.read(upToCount: n - body.count), !more.isEmpty { body += more }
        return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    }

    static func frame(_ reply: [String: Any]) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        return Data((0..<4).map { UInt8(truncatingIfNeeded: body.count >> (8 * $0)) }) + body
    }

    /// The link the bookmark would open, with this install's key from its saved state.
    static func link(_ message: [String: Any], state: Data) -> URL? {
        struct State: Decodable { struct S: Decodable { var syncKey: String }; var settings: S }
        guard let key = try? JSONDecoder().decode(State.self, from: state).settings.syncKey else { return nil }
        guard let json = try? JSONSerialization.data(withJSONObject: message.merging(["key": key]) { $1 }, options: .withoutEscapingSlashes) else { return nil }
        var c = URLComponents()
        c.scheme = "taudo"; c.host = "sync"
        c.queryItems = [.init(name: "d", value: String(decoding: json, as: UTF8.self))]
        return c.url
    }

    /// Handles the message and exits. {"ping"} only asks whether TAUdo is open: the extension leaves Moodle alone when it isn't,
    /// and never opens TAUdo by itself.
    @MainActor static func run(state: URL) -> Never {
        let message = read(.standardInput) ?? [:]
        Task {
            let me = ProcessInfo.processInfo.processIdentifier
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .contains { $0.processIdentifier != me && !$0.isTerminated }
            var ok = running || message["auto"] as? Bool == false
            if ok, message["ping"] == nil {
                ok = false
                if let raw = try? Data(contentsOf: state), let url = link(message, state: raw) {
                    let how = NSWorkspace.OpenConfiguration()
                    how.activates = false; how.addsToRecentItems = false
                    ok = (try? await NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: how)) != nil
                }
            }
            FileHandle.standardOutput.write(frame(["ok": ok]))
            exit(0)
        }
        RunLoop.main.run()
        exit(0)
    }
}
