import SwiftUI
import AppKit

/// Entry point. `--headless` runs one encode from the command line (used by
/// the smoke tests, and handy for scripting), and `--cli` is what the
/// `lacquer` launcher passes; anything else opens the app.
@main
enum Entry {
    static func main() {
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            exit(MainActor.assumeIsolated { Snapshot.run(directory: dir) })
        }
        #if DEBUG
        if MenuDebug.isMenuCommand(CommandLine.arguments) {
            MenuDebug.run(CommandLine.arguments)
            return
        }
        #endif
        if CommandLine.arguments.dropFirst().first == "--cli" {
            // The menu's switch in the app's settings isn't this tool's.
            Features.discMenusOverride = true
            let task = Task<Void, Never> { @MainActor in
                exit(await CommandLineTool.installed().run(Array(CommandLine.arguments.dropFirst(2))))
            }
            // A disc is finished even if whatever read the progress has gone.
            signal(SIGPIPE, SIG_IGN)
            // Closing the terminal stops it too, except under nohup.
            var hangup = sigaction()
            sigaction(SIGHUP, nil, &hangup)
            let signals = [SIGINT, SIGTERM] + (hangup.__sigaction_u.__sa_handler == nil ? [SIGHUP] : [])
            // Burning is watched from the run loop, which `dispatchMain` doesn't run.
            withExtendedLifetime(stopOnSignal(task, signals)) { while true { RunLoop.main.run() } }
        } else if CommandLine.arguments.contains("--headless") {
            let task = Task<Void, Never> {
                let code = await HeadlessCLI.run(Array(CommandLine.arguments.dropFirst()))
                exit(code)
            }
            withExtendedLifetime(stopOnSignal(task)) { dispatchMain() }
        } else {
            LacquerApp.main()
        }
    }

    /// Ctrl-C or kill: cancel the work so ffmpeg stops and the partial
    /// output is cleaned up, then exit.
    private static func stopOnSignal(_ task: Task<Void, Never>, _ signals: [Int32] = [SIGINT, SIGTERM]) -> [DispatchSourceSignal] {
        signals.map { sig in
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { task.cancel() }
            source.resume()
            return source
        }
    }
}

struct LacquerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var coordinator = EncodeCoordinator(queueFile: EncodeCoordinator.defaultQueueFile,
                                                              designsFile: MenuDesignLibrary.defaultFile)

    @StateObject private var typing = TypingUndo()

    var body: some Scene {
        Window(AppInfo.name, id: "main") {
            ContentView()
                .environmentObject(coordinator)
                // 680 with the title bar and toolbar.
                .frame(minWidth: 1000, minHeight: 628)
                .onAppear { appDelegate.coordinator = coordinator }
        }
        .defaultSize(width: 1280, height: 820)
        // The window can't be dragged smaller than its layout.
        .windowResizability(.contentMinSize)
        .commands { WorkspaceCommands(coordinator: coordinator, typing: typing) }

        Window(BurnWindow.title, id: BurnWindow.id) {
            BurnWindow(model: coordinator.burner)
        }
        .windowResizability(.contentSize)
        // The File menu has it, next to the films.
        .commandsRemoved()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: EncodeCoordinator? {
        didSet { flushPendingOpens() }
    }
    /// Files opened from Finder before the window (and its coordinator) exists.
    private var pendingOpens: [URL] = []

    /// "Open With", drops on the Dock icon, and `open -a`.
    func application(_ application: NSApplication, open urls: [URL]) {
        pendingOpens += urls
        flushPendingOpens()
    }

    private func flushPendingOpens() {
        guard let coordinator, !pendingOpens.isEmpty else { return }
        let urls = pendingOpens
        pendingOpens = []
        Task {
            // Tools load in the window's onAppear; make sure they're ready.
            if coordinator.tools == nil { coordinator.loadTools() }
            await coordinator.loadInputs(urls)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // The badge counts discs left while encoding; afterwards it flags
        // failures until the person comes back to look.
        if coordinator?.isRunning != true { Notifier.setBadge(nil) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator else { return .terminateNow }
        let burner = coordinator.burner
        if coordinator.isRunning {
            guard Self.confirmQuit("Stop encoding and quit?",
                "The current disc stops and its partial output is deleted. The other discs are kept for next time.",
                keep: "Keep Encoding") else { return .terminateCancel }
        }
        // Asked last: a waiting burn can start while the other question is up.
        if burner.isWritingDisc {
            guard Self.confirmQuit("Stop burning and quit?", burner.isChecking
                ? "The disc is written, but Lacquer hasn't finished checking it."
                : "The disc being burned can't be finished later. A BD-R stopped partway can't be used again.",
                keep: "Keep Burning") else { return .terminateCancel }
        }
        guard coordinator.isRunning || burner.isBusy else { return .terminateNow }
        // A drive takes longer to let go of a disc than an encode to stop.
        let patience: TimeInterval = burner.isWritingDisc ? 45 : 10
        // Let the work stop and clean up before the app goes away, but give
        // up waiting in the end so Quit always works. A plain deadline rather than a task group: a group waits for
        // every child, so a stuck cleanup would hold Quit forever.
        let replied = Locked(false)
        func replyOnce() {
            guard !replied.swap(true) else { return }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        Task { @MainActor in
            async let burnStopped: Void = burner.stopForQuit()
            if coordinator.isRunning { await coordinator.stopForQuit() }
            await burnStopped
            replyOnce()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) {
            ProcessRunner.terminateAll()
            replyOnce()
        }
        return .terminateLater
    }

    /// Return keeps going; quitting takes a deliberate click.
    private static func confirmQuit(_ question: String, _ detail: String, keep: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = detail
        alert.addButton(withTitle: keep)
        let quit = alert.addButton(withTitle: "Quit")
        quit.hasDestructiveAction = true
        alert.alertStyle = .warning
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        // macOS doesn't kill child processes with their parent; without this
        // ffmpeg would keep encoding after the app is gone.
        ProcessRunner.terminateAll()
        coordinator?.saveQueueNow()
        coordinator?.burner.dropImage()
    }

    static func showAbout() {
        var options: [NSApplication.AboutPanelOptionKey: Any] = [:]
        let credits = """
        Turns a finished film master into a Blu-ray disc: a BDMV folder, a UDF 2.50 ISO, or an M2TS for Toast. Burns it to BD-R or BD-RE.

        Uses FFmpeg (GPL), x264 (GPL) and tsMuxeR (Apache-2.0). Their licenses and source locations are in THIRD_PARTY_NOTICES.md inside the app.
        """
        let attributed = NSMutableAttributedString(string: credits, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.labelColor
        ])
        if let notices = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") {
            attributed.append(NSAttributedString(string: "\n\nOpen third-party notices", attributes: [
                .link: notices,
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            ]))
        }
        options[.credits] = attributed
        NSApp.orderFrontStandardAboutPanel(options: options)
        NSApp.activate(ignoringOtherApps: true)
    }
}
