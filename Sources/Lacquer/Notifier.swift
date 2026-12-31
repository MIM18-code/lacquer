import AppKit
import UserNotifications

/// The notifications for a finished queue or burn, and the Dock badge.
///
/// `UNUserNotificationCenter.current()` raises an exception in a process
/// without an app bundle (`swift run`, `--snapshot`, `--headless`), so every
/// notification call checks `isAvailable` first.
@MainActor
enum Notifier {
    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    private static var askedForPermission = false

    /// Asks once per launch, the first time a queue starts.
    static func requestAuthorizationIfNeeded() {
        // Not from the command line, which has no app to answer for.
        guard isAvailable, NSApp != nil, !askedForPermission else { return }
        askedForPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Posts the queue summary, unless Lacquer is the app in front: then
    /// the person is already looking, and a bounce of the Dock icon is
    /// enough.
    static func queueFinished(done: Int, failed: Int, names: [String]) {
        guard done + failed > 0 else { return }
        post(summary(done: done, failed: failed, names: names), id: "queue-finished")
    }

    static func burnFinished(copies: Int, name: String) {
        post((copies == 1 ? "Disc burned: \(name)" : "\(copies) discs burned: \(name)",
              "Play the first one all the way through before you make more."), id: "burn")
    }

    static func burnNeedsDisc(done: Int, of copies: Int, name: String) {
        post(("Put in the next blank disc", "\(done) of \(copies) burned: \(name)"), id: "burn")
    }

    static func burnFailed(name: String) {
        post(("Burning failed: \(name)", "Open Lacquer to see what went wrong."), id: "burn")
    }

    private static func post(_ message: (title: String, body: String), id: String) {
        // No app at all in unit tests.
        guard let app = NSApp else { return }
        if app.isActive || !isAvailable {
            app.requestUserAttention(.informationalRequest)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = message.title
        content.body = message.body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "\(id)-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// The notification's text. `names` are the discs that ran, in order,
    /// without extensions.
    nonisolated static func summary(done: Int, failed: Int, names: [String]) -> (title: String, body: String) {
        let total = done + failed
        if total == 1, let name = names.first {
            return done == 1
                ? ("Disc ready: \(name)", "Every disc in the list is finished.")
                : ("Disc failed: \(name)", "Open Lacquer to see what went wrong.")
        }
        func discs(_ n: Int) -> String { n == 1 ? "1 disc" : "\(n) discs" }
        let title: String
        switch (done, failed) {
        case (_, 0): title = "\(discs(done)) done"
        case (0, _): title = "\(discs(failed)) failed"
        default: title = "\(discs(done)) done, \(failed) failed"
        }
        return (title, list(names))
    }

    /// "A, B and C", or "A, B, C and 2 more".
    nonisolated static func list(_ names: [String]) -> String {
        guard !names.isEmpty else { return "" }
        let shown = Array(names.prefix(3))
        let extra = names.count - shown.count
        if extra > 0 { return shown.joined(separator: ", ") + " and \(extra) more" }
        if shown.count == 1 { return shown[0] }
        return shown.dropLast().joined(separator: ", ") + " and " + shown.last!
    }

    /// The number on the Dock icon; nil or zero clears it.
    static func setBadge(_ count: Int?) {
        // NSApp is nil in a process that never started an app (unit tests).
        guard let app = NSApp else { return }
        let label = count.flatMap { $0 > 0 ? String($0) : nil }
        if app.dockTile.badgeLabel != label { app.dockTile.badgeLabel = label }
    }
}
