import AppKit
import SwiftUI

/// `Lacquer --snapshot DIR` renders the main window offscreen, in light and
/// dark appearance, with sample jobs in every state, and each editor.
/// For checking layout without driving the screen, and for README and
/// website screenshots.
///
/// Settings come from a scratch defaults suite with fixed values, so the
/// renders are the same on every Mac and the user's own preferences are
/// never read or written. Tools aren't looked up, menus are always on, and
/// the running disc's elapsed time is measured from a fixed date.
///
/// Prints each PNG it wrote; exits 1 if any scene couldn't be written.
@MainActor
enum Snapshot {
    static let suiteName = "com.mindinmotion.lacquer.snapshot"
    /// "Now" for every render (2026-10-24 12:00 UTC).
    static let referenceDate = Date(timeIntervalSince1970: 1_792_843_200)

    private struct Failure: LocalizedError {
        var errorDescription: String?
    }

    nonisolated static var both: [(String, NSAppearance.Name)] { [("light", .aqua), ("dark", .darkAqua)] }

    /// One picture to take. Each part of the interface lists its own, next
    /// to its views: `MenuStudioSnapshots`, `ChaptersSnapshots`.
    struct Scene {
        var name: String
        var size: NSSize
        var appearances: [(String, NSAppearance.Name)] = Snapshot.both
        var title = AppInfo.name
        var toolbar = false
        /// Seconds of run loop before the picture is taken. More for views
        /// that draw menus or thumbnails in the background.
        var settle: Double = 1.2
        /// Changes the sample queue before the view is made.
        var setup: (EncodeCoordinator) -> Void = { _ in }
        var content: (EncodeCoordinator) -> AnyView
    }

    static func run(directory: URL) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Features.discMenusOverride = true
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            printError("Can't create \(directory.path): \(error.localizedDescription)")
            return 1
        }

        // `--only NAME` renders the scenes whose names start with NAME.
        let arguments = CommandLine.arguments
        let only = arguments.firstIndex(of: "--only").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        func window(_ c: EncodeCoordinator) -> AnyView {
            AnyView(ContentView().environment(\.fixedNow, referenceDate).environmentObject(c))
        }
        let main = NSSize(width: 1280, height: 820)
        /// The whole window with Behind the Scenes selected, or the disc
        /// `setup` selects.
        func scene(_ name: String, size: NSSize = main, light: Bool = false,
                   setup: @escaping (EncodeCoordinator) -> Void = { _ in }) -> Scene {
            Scene(name: "window-" + name, size: size, appearances: light ? [("light", .aqua)] : both,
                  toolbar: true, setup: setup, content: window)
        }
        let scenes: [Scene] = [
            scene("empty") { $0.jobs = [] },
            scene("disc") { furnish($0) },
            scene("chapters", light: true) { furnish($0); $0.tab = .chapters },
            scene("menu", light: true) { furnish($0); $0.tab = .menu },
            scene("extras") { furnish($0); $0.tab = .extras },
            scene("extras-empty", light: true) { $0.tab = .extras },
            scene("extras-no-menu", light: true) { furnish($0); edit($0) { $0.menu = nil }; $0.tab = .extras },
            scene("extras-m2ts", light: true) { furnish($0); $0.settings.outputMode = .m2tsOnly; $0.tab = .extras },
            Scene(name: "window-extras-picture", size: NSSize(width: 468, height: 372), title: "Picture", setup: furnish) { c in
                AnyView(ExtraFramePicker(extra: c.selectedJob!.extras[1]) { _ in }.environmentObject(c))
            },
            scene("running") { select("Night Ferry", $0) },
            scene("done") { select("Teaser", $0) },
            scene("failed") { select("Short Film", $0) },
            scene("caution") { select("Festival", $0) },
            scene("too-big") { select("Festival", $0); edit($0) { $0.mediaInfo.duration = 126_000 } },
            scene("m2ts", light: true) { furnish($0); $0.settings.outputMode = .m2tsOnly },
            scene("min", size: NSSize(width: 1000, height: 680)) { furnish($0) },
            scene("min-extras", size: NSSize(width: 1000, height: 680), light: true) { furnish($0); $0.tab = .extras },
            scene("large", size: NSSize(width: 1600, height: 1000)) { furnish($0); $0.showsActivity = true }
        ] + MenuStudioSnapshots.scenes + ChaptersSnapshots.scenes

        guard let defaults = UserDefaults(suiteName: suiteName) else { return 1 }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var failures = 0
        for scene in scenes where only.map(scene.name.hasPrefix) ?? true {
            for (appearanceName, appearance) in scene.appearances {
                defaults.removePersistentDomain(forName: suiteName)
                let coordinator = EncodeCoordinator(defaults: defaults, discoversTools: false)
                coordinator.settings = fixedSettings
                coordinator.tools = ExternalTools(ffmpeg: URL(fileURLWithPath: "/usr/bin/true"),
                                                  ffprobe: URL(fileURLWithPath: "/usr/bin/true"),
                                                  tsMuxeR: URL(fileURLWithPath: "/usr/bin/true"))
                populate(coordinator)
                coordinator.selectedJobID = coordinator.jobs.first { $0.inputURL.lastPathComponent.hasPrefix("Behind") }?.id
                scene.setup(coordinator)
                // Stands in for the queue run, so the toolbar offers Stop.
                if coordinator.jobs.contains(where: { $0.status == .running }) {
                    coordinator.runTask = Task { try? await Task.sleep(nanoseconds: .max) }
                }
                defer { coordinator.runTask?.cancel() }
                let url = directory.appendingPathComponent("\(scene.name)-\(appearanceName).png")
                do {
                    try render(scene.content(coordinator), size: scene.size, title: scene.title,
                               toolbar: scene.toolbar, settle: scene.settle, appearance: appearance, to: url)
                    print(url.path)
                } catch {
                    failures += 1
                    printError("Couldn't write \(url.path): \(error.localizedDescription)")
                }
            }
        }
        return failures == 0 ? 0 : 1
    }

    private static func printError(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    /// The same settings on every run: BD-25, BDMV, match each master,
    /// two-pass, 640 kbps, a chapter every 5 minutes, discs next to masters.
    static var fixedSettings: EncodeSettings {
        var s = EncodeSettings()
        s.discSize = .bd25
        s.outputMode = .bdmvFolder
        s.videoStandard = nil
        s.twoPass = true
        s.audioBitrateKbps = 640
        s.chapters = ChaptersConfig()
        s.chapters.mode = .auto5
        s.outputFolderPath = nil
        return s
    }

    private static func render<V: View>(_ view: V, size: NSSize, title: String, toolbar: Bool, settle: Double,
                                        appearance: NSAppearance.Name, to url: URL) throws {
        // Before any view exists: controls keep the look they first draw in.
        NSApp.appearance = NSAppearance(named: appearance)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let controller = NSHostingController(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity))
        // The window, not the view's ideal size, decides the frame.
        controller.sizingOptions = []
        // Scene bridging is macOS 14 and later. On macOS 13 the SwiftUI
        // toolbar isn't carried into this window, so renders there have the
        // title but no toolbar; make the docs screenshots on 14 or later.
        if #available(macOS 14.0, *) {
            controller.sceneBridgingOptions = toolbar ? [.toolbars, .title] : [.title]
        }
        let window = SnapshotWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        window.forceActiveLook()
        window.title = title
        window.toolbarStyle = .unified
        window.appearance = NSAppearance(named: appearance)
        // Fully offscreen windows don't draw some layer-backed content, so
        // park this one past the screen's edge and show it there. The size
        // is the whole window, titlebar and toolbar included.
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), display: false)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        // Let SwiftUI settle: run-loop turns for layout, onAppear, the
        // toolbar and the menu preview's (instant) render.
        for _ in 0..<max(1, Int(settle * 10)) {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        // The theme frame holds the titlebar and toolbar as well as the content.
        guard let frameView = window.contentView?.superview ?? window.contentView,
              let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else {
            throw Failure(errorDescription: "the window couldn't be captured")
        }
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            throw Failure(errorDescription: "the capture couldn't be encoded as PNG")
        }
        try png.write(to: url)
    }

    /// Controls only draw in their active colours (the red Start button,
    /// switches, the traffic lights) in the frontmost app's key window, and
    /// macOS won't let a command-line run take focus. This window asks
    /// AppKit for the active look anyway. Private AppKit hooks, used only
    /// here and only when present: without them the renders come out in
    /// the inactive greys, nothing worse.
    private final class SnapshotWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        @objc func _hasActiveAppearance() -> Bool { true }
        @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        @objc func _hasActiveControls() -> Bool { true }
        @objc func _hasActiveAppearanceForStandardWindowButton(_ button: Int) -> Bool { true }

        func forceActiveLook() {
            let selector = NSSelectorFromString("_setForceActiveControls:")
            guard responds(to: selector) else { return }
            typealias SetFlag = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(method(for: selector), to: SetFlag.self)(self, selector, true)
        }
    }

    // MARK: - Sample queue

    private static func select(_ prefix: String, _ c: EncodeCoordinator) {
        c.selectedJobID = c.jobs.first { $0.name.hasPrefix(prefix) }?.id
    }

    private static func edit(_ c: EncodeCoordinator, _ change: (inout EncodeJob) -> Void) {
        guard let i = c.jobs.firstIndex(where: { $0.id == c.selectedJobID }) else { return }
        change(&c.jobs[i])
    }

    /// Gives Behind the Scenes a menu and extras.
    private static func furnish(_ c: EncodeCoordinator) {
        func extra(_ file: String, _ duration: Double, tracks: Int) -> DiscExtra {
            let info = MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24000.0 / 1001,
                                 audioStreams: (1...tracks).map {
                                     AudioStreamInfo(ffmpegIndex: $0, codec: "pcm_s24le", channels: 2, layout: "stereo")
                                 }, sourceIsInterlaced: false)
            return DiscExtra(url: URL(fileURLWithPath: "/Films/Extras/\(file).mov"), mediaInfo: info)
        }
        edit(c) {
            $0.menu = .suggested(forFilm: $0.inputURL, duration: $0.mediaInfo.duration)
            $0.extras = [extra("Festival Trailer", 142, tracks: 1), extra("Deleted Scenes", 1510, tracks: 2),
                         extra("Director Interview", 1905, tracks: 1)]
        }
    }

    private static func populate(_ c: EncodeCoordinator) {
        func stream(_ i: Int, ch: Int, layout: String) -> AudioStreamInfo {
            AudioStreamInfo(ffmpegIndex: i, codec: "pcm_s24le", channels: ch, layout: layout)
        }
        let feature = MediaInfo(duration: 6130, width: 3840, height: 2160, videoCodec: "prores", frameRate: 24000.0 / 1001,
                                audioStreams: (1...6).map { stream($0, ch: 1, layout: "mono") }, sourceIsInterlaced: false)
        let doc = MediaInfo(duration: 4980, width: 1920, height: 1080, videoCodec: "h264", frameRate: 30000.0 / 1001,
                            audioStreams: [stream(1, ch: 2, layout: "stereo")], sourceIsInterlaced: false)
        let short = MediaInfo(duration: 1270, width: 1920, height: 1080, videoCodec: "prores", frameRate: 25,
                              audioStreams: [stream(1, ch: 6, layout: "5.1")], sourceIsInterlaced: false,
                              colorTransfer: "arib-std-b67")
        let epic = MediaInfo(duration: 22_200, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                             audioStreams: [stream(1, ch: 6, layout: "5.1")], sourceIsInterlaced: false)
        let done = MediaInfo(duration: 840, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                             audioStreams: [stream(1, ch: 2, layout: "stereo")], sourceIsInterlaced: false)

        var running = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Night Ferry FINAL v12.mov"), mediaInfo: feature)
        running.status = .running
        running.stage = .encodingVideo
        running.progress = 0.42
        running.startedAt = referenceDate.addingTimeInterval(-3100)
        running.startedOutputMode = .bdmvFolder
        running.startedStandard = .p1080_2398

        var finished = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Teaser.mov"), mediaInfo: done)
        finished.status = .done
        finished.outputURL = URL(fileURLWithPath: "/Films/Teaser_BluRay")
        finished.logURL = URL(fileURLWithPath: "/Films/Teaser_BluRay.log")
        finished.startedOutputMode = .bdmvFolder
        finished.startedStandard = .p1080_24

        var phone = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Behind the Scenes.mp4"), mediaInfo: doc)
        phone.subtitleURL = URL(fileURLWithPath: "/Films/Behind the Scenes.es.srt")
        phone.subtitleLanguageCode = "spa"

        var failed = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Short Film HLG.mov"), mediaInfo: short)
        failed.status = .failed
        failed.errorMessage = "Can't write to /Volumes/CARD_A. Choose another folder under Save to."
        failed.logURL = URL(fileURLWithPath: "/Films/Short Film HLG_BluRay.log")

        let toolong = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Festival Reel (all shorts).mov"), mediaInfo: epic)

        c.jobs = [finished, running, phone, failed, toolong]
        c.log = "+ Night Ferry FINAL v12.mov  3840×2160  23.976 fps  prores  1:42:10\n    audio: Mono tracks 1–6 as 5.1 (L R C LFE Ls Rs)\n\n▶ Night Ferry FINAL v12.mov\n  1080p23.976 · 28.4 Mbps video · AC-3 640 kbps · two-pass\n"
    }
}
