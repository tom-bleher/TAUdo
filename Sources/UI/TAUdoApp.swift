import AppKit
import SwiftUI
import UserNotifications

/// Entry point: the language has to be pinned before SwiftUI loads any strings.
@main
enum Entry {
    @MainActor static func main() {
        if BrowserHost.isRequested { BrowserHost.run(state: AppModel.fileURL) }
        Lang.apply()
        TAUdoApp.main()
    }
}

struct TAUdoApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { AppDelegate.model }

    var body: some Scene {
        MenuBarExtra {
            PanelView().environment(model).environment(\.locale, Lang.locale).environment(\.layoutDirection, Lang.direction)
        } label: {
            MenuBarLabel().environment(model)
        }
        .menuBarExtraStyle(.window)

        SwiftUI.Settings { SettingsView().environment(model).environment(\.locale, Lang.locale).environment(\.layoutDirection, Lang.direction) }

        Window("Welcome to TAUdo", id: "welcome") { WelcomeWindow().environment(model).environment(\.locale, Lang.locale).environment(\.layoutDirection, Lang.direction) }
            .windowResizability(.contentSize)

        Window(Text(verbatim: "TAUdo"), id: AppWindow.id) {
            AppWindow().environment(model).environment(\.locale, Lang.locale).environment(\.layoutDirection, Lang.direction)
        }
        .defaultSize(width: 640, height: 720)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    /// `--demo` uses sample Moodle data in memory and never touches your saved state.
    @MainActor static let model: AppModel = CommandLine.arguments.contains("--demo") ? AppModel(data: Demo.data(now: .now), persist: false) : AppModel()
    private var previewWindow: NSWindow?

    /// "Mark done" on a reminder.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // Clicking a "saved files" alert opens the folder.
        if let path = info["open"] as? String {
            await MainActor.run { _ = NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
            return
        }
        // Clicking a reminder opens the deadline on Moodle.
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           let link = (info[Notifier.linkKey] as? String).flatMap(URL.init(string:)) {
            await MainActor.run { _ = NSWorkspace.shared.open(link) }
            return
        }
        guard response.actionIdentifier == Notifier.doneAction,
              let uid = Notifier.uid(fromRequest: response.notification.request.identifier) else { return }
        await MainActor.run { Self.model.markDone(uid: uid) }
    }

    /// Show reminders even while the panel is open.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Opening TAUdo again (Spotlight, Launchpad, Finder) while it runs: show its window.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Self.model.data.onboarded { Self.model.showWindow() }
        return true
    }

    /// taudo://sync links from the bookmarklet.
    @MainActor func application(_ app: NSApplication, open urls: [URL]) {
        urls.forEach(Self.model.handle)
    }

    @MainActor func applicationDidFinishLaunching(_ n: Notification) {
        UNUserNotificationCenter.current().delegate = self
        Notifier.registerActions()
        Self.model.start()
        _ = Updates.shared
        // Opened by you (not at login, not for a taudo:// link): show the window, like any app.
        let launch = NSAppleEventManager.shared().currentAppleEvent
        let atLogin = launch?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if launch?.eventID == kAEOpenApplication, !atLogin, Self.model.data.onboarded,
           !["--snapshot", "--preview", "--settings"].contains(where: CommandLine.arguments.contains) {
            Self.model.showWindow()
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.indices.contains(i + 1) {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            Task { await Snapshot.run(into: dir, model: Self.model) }
            return
        }
        // `--preview` shows the menu bar panel in a normal window (for screenshots).
        if CommandLine.arguments.contains("--preview") {
            let w = NSWindow(contentRect: .init(x: 200, y: 200, width: 500, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "TAUdo"
            w.contentView = NSHostingView(rootView: PanelView().environment(Self.model))
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            previewWindow = w
        }
    }
}

/// The welcome window's root: when done, closes itself and shows TAUdo's window.
struct WelcomeWindow: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    var body: some View { WelcomeView { dismissWindow(id: "welcome"); openWindow(id: AppWindow.id) } }
}

struct MenuBarLabel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let label = model.menuLabel
        Image(nsImage: Logo.menuBarImage)
        if let title = label.title {
            Text((label.overdue > 0 ? String(localized: "\(label.overdue) overdue") + " · " : "") + title)
        } else if label.overdue > 0 {
            Text(String(localized: "\(label.overdue) overdue"))
        }
        // First launch: open the welcome window (the label is the one view that exists at launch).
        // It also opens TAUdo's window when asked from outside SwiftUI (launch, reopen).
        Color.clear.frame(width: 0, height: 0).onAppear {
            if model.windowRequests > 0 { openWindow(id: AppWindow.id) }
            // `--settings` opens the Settings window at launch (for checking its layout).
            if CommandLine.arguments.contains("--settings") { NSApp.activate(ignoringOtherApps: true); openSettings() }
            guard !model.data.onboarded, !CommandLine.arguments.contains("--snapshot") else { return }
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "welcome")
        }
        .onChange(of: model.windowRequests) { openWindow(id: AppWindow.id) }
    }
}
