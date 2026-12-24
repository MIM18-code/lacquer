import AppKit
import SwiftUI

/// `Lacquer --snapshot DIR` renders the main window offscreen, in light and
/// dark appearance, with sample jobs in every state, plus the menu designer.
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

    private struct Scene {
        var name: String
        var size: NSSize
        var appearances: [(String, NSAppearance.Name)]
        var setup: (EncodeCoordinator) -> Void = { _ in }
        var menu = false
    }

    static func run(directory: URL) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Features.discMenusOverride = true
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            printError("Can't create \(directory.path): \(error.localizedDescription)")
            return 1
        }

        let both: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
        let main = NSSize(width: 1180, height: 820)
        let minimum = NSSize(width: 860, height: 680)
        let scenes: [Scene] = [
            Scene(name: "empty", size: main, appearances: both),
            Scene(name: "queue", size: main, appearances: both, setup: populate),
            Scene(name: "queue-min", size: minimum, appearances: both, setup: { populate($0); expandFirstWaiting($0) }),
            Scene(name: "queue-m2ts", size: main, appearances: [("light", .aqua)], setup: {
                populate($0)
                expandFirstWaiting($0)
                $0.settings.outputMode = .m2tsOnly
            }),
            Scene(name: "menu", size: NSSize(width: 1180, height: 760), appearances: both, setup: populate, menu: true)
        ]

        guard let defaults = UserDefaults(suiteName: suiteName) else { return 1 }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var failures = 0
        for scene in scenes {
            for (appearanceName, appearance) in scene.appearances {
                defaults.removePersistentDomain(forName: suiteName)
                let coordinator = EncodeCoordinator(defaults: defaults, discoversTools: false)
                coordinator.settings = fixedSettings
                coordinator.tools = ExternalTools(ffmpeg: URL(fileURLWithPath: "/usr/bin/true"),
                                                  ffprobe: URL(fileURLWithPath: "/usr/bin/true"),
                                                  tsMuxeR: URL(fileURLWithPath: "/usr/bin/true"))
                scene.setup(coordinator)
                let url = directory.appendingPathComponent("\(scene.name)-\(appearanceName).png")
                do {
                    if scene.menu {
                        try render(menuDesigner(coordinator), size: scene.size,
                                   title: "Menu for Night Ferry FINAL v12.mov",
                                   toolbar: false, appearance: appearance, to: url)
                    } else {
                        try render(ContentView()
                                    .environment(\.fixedNow, referenceDate)
                                    .environmentObject(coordinator),
                                   size: scene.size, title: AppInfo.name,
                                   toolbar: true, appearance: appearance, to: url)
                    }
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

    private static func render<V: View>(_ view: V, size: NSSize, title: String, toolbar: Bool,
                                        appearance: NSAppearance.Name, to url: URL) throws {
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
        NSApp.appearance = NSAppearance(named: appearance)
        // Fully offscreen windows don't draw some layer-backed content, so
        // park this one past the screen's edge and show it there. The size
        // is the whole window, titlebar and toolbar included.
        window.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), display: false)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        // Let SwiftUI settle: run-loop turns for layout, onAppear, the
        // toolbar and the menu preview's (instant) render.
        for _ in 0..<12 {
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

    // MARK: - Menu designer

    private static func menuDesigner(_ c: EncodeCoordinator) -> some View {
        let job = c.jobs.first { $0.inputURL.lastPathComponent.hasPrefix("Night Ferry") } ?? c.jobs[0]
        var template = MenuTemplate.suggested(forFilm: job.inputURL, duration: job.mediaInfo.duration)
        template.title = "Night Ferry"
        template.subtitle = "2026  ·  A film by Mara Quinn"
        let still = placeholderStill(width: 1920, height: 1080)
        let thumb = placeholderStill(width: 480, height: 270)
        let offline = MenuDesignerModel.OfflineSource(
            renderPage: { index, template, _, chapters, hasSubtitles in
                let plan = MenuPlanner.plan(template: template, chapters: chapters, hasSubtitles: hasSubtitles)
                let thumbs = Dictionary(uniqueKeysWithValues: chapters.indices.map { ($0, thumb) })
                return MenuRenderer.composePage(plan: plan, index: min(index, plan.pages.count - 1),
                                                still: still, thumbnails: thumbs)
            },
            duration: job.mediaInfo.duration,
            frame: thumb)
        return MenuDesignerView(template: .constant(template), film: job.inputURL,
                                chapters: c.chapters(for: job).map(\.time), ffmpeg: URL(fileURLWithPath: "/usr/bin/true"),
                                hasSubtitles: true, offline: offline)
            .environmentObject(c)
    }

    /// A stand-in film frame: dusk over water, with a ferry's lights on the
    /// horizon. Drawn, not grabbed, so the snapshot needs no ffmpeg.
    private static func placeholderStill(width: Int, height: Int) -> CGImage {
        let w = CGFloat(width), h = CGFloat(height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [r, g, b, a])!
        }
        let horizon = h * 0.42   // CoreGraphics counts y from the bottom
        let sky = CGGradient(colorsSpace: space,
                             colors: [color(0.93, 0.55, 0.32), color(0.47, 0.27, 0.38), color(0.09, 0.10, 0.19)] as CFArray,
                             locations: [0, 0.35, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: h), options: [])
        let sea = CGGradient(colorsSpace: space,
                             colors: [color(0.30, 0.20, 0.26), color(0.04, 0.05, 0.09)] as CFArray,
                             locations: [0, 1])!
        ctx.drawLinearGradient(sea, start: CGPoint(x: 0, y: horizon), end: CGPoint(x: 0, y: 0), options: [])
        // Far shore.
        ctx.setFillColor(color(0.10, 0.08, 0.13))
        ctx.move(to: CGPoint(x: 0, y: horizon))
        for i in 0...24 {
            let x = w * CGFloat(i) / 24
            let y = horizon + h * (0.015 + 0.025 * abs(sin(CGFloat(i) * 1.7)))
            ctx.addLine(to: CGPoint(x: x, y: y))
        }
        ctx.addLine(to: CGPoint(x: w, y: horizon))
        ctx.closePath()
        ctx.fillPath()
        // The ferry: a dark hull with a row of warm windows.
        let hull = CGRect(x: w * 0.58, y: horizon - h * 0.035, width: w * 0.16, height: h * 0.045)
        ctx.setFillColor(color(0.05, 0.05, 0.08))
        ctx.fill(hull)
        ctx.fill(CGRect(x: hull.minX + hull.width * 0.2, y: hull.maxY, width: hull.width * 0.55, height: h * 0.025))
        ctx.setFillColor(color(1.0, 0.82, 0.52))
        for i in 0..<9 {
            let x = hull.minX + hull.width * (0.08 + CGFloat(i) * 0.1)
            ctx.fill(CGRect(x: x, y: hull.midY, width: w * 0.006, height: h * 0.008))
        }
        // Reflections of the sunset on the water.
        ctx.setFillColor(color(0.98, 0.66, 0.42, 0.22))
        for i in 0..<14 {
            let y = horizon - h * (0.06 + CGFloat(i) * 0.024)
            let span = w * (0.10 - CGFloat(i) * 0.005)
            ctx.fill(CGRect(x: w * 0.30 - span / 2 + CGFloat(i % 3) * w * 0.01, y: y, width: span, height: h * 0.004))
        }
        return ctx.makeImage()!
    }

    // MARK: - Sample queue

    /// Opens Behind the Scenes, which has a subtitle and a menu, to show the
    /// row controls.
    private static func expandFirstWaiting(_ c: EncodeCoordinator) {
        guard let i = c.jobs.firstIndex(where: { $0.status == .pending }) else { return }
        c.jobs[i].menu = .suggested(forFilm: c.jobs[i].inputURL, duration: c.jobs[i].mediaInfo.duration)
        c.expandedJobIDs.insert(c.jobs[i].id)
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
        failed.errorMessage = "Can't write to /Volumes/CARD_A. Choose another output folder in the sidebar."
        failed.logURL = URL(fileURLWithPath: "/Films/Short Film HLG_BluRay.log")

        let toolong = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Festival Reel (all shorts).mov"), mediaInfo: epic)

        c.jobs = [finished, running, phone, failed, toolong]
        c.log = "+ Night Ferry FINAL v12.mov  3840×2160  23.976 fps  prores  1:42:10\n    audio: Mono tracks 1–6 as 5.1 (L R C LFE Ls Rs)\n\n▶ Night Ferry FINAL v12.mov\n  1080p23.976 · 28.4 Mbps video · AC-3 640 kbps · two-pass\n"
    }
}
