import AppKit
import SwiftUI
import XCTest
@testable import Lacquer

/// What the window says and does: state lines, the gauge, fixes, the tab and
/// selection rules, and what ⌘Z means.
@MainActor
final class WorkspaceTests: XCTestCase {
    private func info(duration: Double = 6130, fps: Double = 24, audio: [AudioStreamInfo]? = nil) -> MediaInfo {
        MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: fps,
                  audioStreams: audio ?? [AudioStreamInfo(ffmpegIndex: 1, codec: "pcm_s24le", channels: 2, layout: "stereo")],
                  sourceIsInterlaced: false)
    }

    private func film(_ name: String = "Night Ferry.mov", duration: Double = 6130, fps: Double = 24) -> EncodeJob {
        EncodeJob(inputURL: URL(fileURLWithPath: "/Films/\(name)"), mediaInfo: info(duration: duration, fps: fps))
    }

    private func extra(_ name: String, duration: Double) -> DiscExtra {
        DiscExtra(url: URL(fileURLWithPath: "/Films/\(name).mov"), mediaInfo: info(duration: duration))
    }

    private func suite() throws -> UserDefaults {
        let name = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func coordinator(_ jobs: [EncodeJob], defaults: UserDefaults? = nil) throws -> EncodeCoordinator {
        let c = EncodeCoordinator(defaults: try defaults ?? suite(), discoversTools: false)
        c.jobs = jobs
        c.selectedJobID = jobs.first?.id
        return c
    }

    private func plan(_ job: EncodeJob, _ settings: EncodeSettings = EncodeSettings()) -> EncodePlan {
        EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none)
    }

    // MARK: State line

    private func line(_ job: EncodeJob, _ settings: EncodeSettings = EncodeSettings(), now: Date = Date()) -> DiscStateLine {
        DiscStateLine.make(job: job, plan: plan(job, settings), settings: settings, now: now)
    }

    func testWaitingDiscsSayHowFullTheyWillBe() {
        XCTAssertEqual(line(film(duration: 7200)).text, "Fills 96% of BD-25")
        XCTAssertNil(line(film(duration: 7200)).mark)
        var settings = EncodeSettings()
        settings.discSize = .bd50
        XCTAssertEqual(line(film(duration: 1200), settings).text, "Fills 11% of BD-50")
        settings.outputMode = .m2tsOnly
        XCTAssertEqual(line(film(duration: 1200), settings).text, "About 5.4 GB")
    }

    func testAWarningMarksTheLineAndExplainsItself() {
        let long = line(film(duration: 22_200))
        XCTAssertEqual(long.text, "Compression may show")
        XCTAssertEqual(long.mark, .caution)
        XCTAssertTrue(long.detail?.contains("Mbps to fit BD-25") ?? false, long.detail ?? "none")
        let tooLong = line(film(duration: 140_000))
        XCTAssertEqual(tooLong.text, "Won't fit on BD-25")
        XCTAssertEqual(tooLong.mark, .blocked)
    }

    func testARateJustUnderALimitDoesNotReadAsTheLimit() {
        XCTAssertEqual(formatMbps(7_990_000), "7.9 Mbps")
        XCTAssertEqual(formatMbps(8_000_000), "8.0 Mbps")
        XCTAssertEqual(formatMbps(34_560_000), "34.5 Mbps")
    }

    func testRunningDiscsSayPercentStageAndTimeLeft() {
        let now = Date(timeIntervalSince1970: 10_000)
        var job = film()
        job.status = .running
        job.stage = .encodingVideo
        job.progress = 0.42
        job.startedAt = now.addingTimeInterval(-3100)
        XCTAssertEqual(line(job, now: now).text, "42% · Video · 1h 11m left")
        // Too early to judge the speed.
        job.progress = 0.01
        XCTAssertEqual(line(job, now: now).text, "1% · Video")
        job.stage = .muxing
        job.progress = 0.995
        XCTAssertEqual(line(job, now: now).text, "99% · Authoring · under a minute left")
    }

    func testFinishedFailedAndStoppedDiscs() {
        var job = film()
        job.status = .done
        job.startedOutputMode = .iso
        XCTAssertEqual(line(job), DiscStateLine(text: "Done · ISO image", mark: .done))
        job.status = .failed
        job.errorMessage = "Can't write to /Volumes/CARD_A v1.2.mov. Choose another folder."
        XCTAssertEqual(line(job).text, "Can't write to /Volumes/CARD_A v1.2.mov")
        XCTAssertEqual(line(job).detail, job.errorMessage)
        XCTAssertEqual(line(job).mark, .blocked)
        job.status = .cancelled
        XCTAssertEqual(line(job).text, "Stopped")
    }

    func testSummaryCountsEachKindAndLeavesOutTheRest() {
        var failed = film("B.mov"), done = film("C.mov")
        failed.status = .failed
        done.status = .done
        let jobs = [film("A.mov"), film("D.mov", duration: 140_000), failed, done]
        let summary = QueueSummary(jobs: jobs) { plan($0) }
        XCTAssertEqual(summary.text, "1 waiting · 1 won't fit · 1 failed · 1 done")
        XCTAssertEqual(summary.parts.filter(\.isProblem).count, 2)
        // Only the disc that can be made is counted.
        XCTAssertEqual(summary.bytesToWrite, plan(jobs[0]).estimatedBytes)
        XCTAssertEqual(QueueSummary(jobs: []) { plan($0) }.text, "")
    }

    // MARK: Gauge

    func testGaugePartsAddUpToTheDisc() {
        var job = film(duration: 7200)
        job.menu = MenuTemplate()
        job.extras = [extra("Trailer", duration: 150), extra("Making Of", duration: 1800)]
        for disc in DiscSize.allCases {
            var settings = EncodeSettings()
            settings.discSize = disc
            let plan = plan(job, settings)
            let gauge = DiscGauge(plan: plan, disc: disc)
            XCTAssertEqual(gauge.parts.map(\.kind), [.film, .extras, .menu, .free])
            XCTAssertEqual(gauge.parts.map(\.bytes).reduce(0, +), disc.capacityBytes)
            XCTAssertEqual(gauge.totalBytes, disc.capacityBytes)
            XCTAssertEqual(gauge.mark, .done)
        }
    }

    func testGaugeOfAnOverfullDiscRunsPastItsEnd() {
        let gauge = DiscGauge(plan: plan(film(duration: 140_000)), disc: .bd25)
        XCTAssertEqual(gauge.mark, .blocked)
        XCTAssertGreaterThan(gauge.totalBytes, gauge.capacityBytes)
        XCTAssertEqual(gauge.parts.map(\.kind), [.film])
        XCTAssertEqual(gauge.parts.map(\.bytes).reduce(0, +), gauge.totalBytes)
    }

    func testExtrasCostIsWhatTheFilmGivesUp() {
        var job = film(duration: 7200)
        job.menu = MenuTemplate()
        job.extras = [extra("Making Of", duration: 3600)]
        let cost = ExtrasCost(job: job, settings: EncodeSettings(), capabilities: .none)
        XCTAssertEqual(cost.duration, 3600)
        XCTAssertLessThan(cost.bitrateWith, cost.bitrateWithout)
        // A short film is at Blu-ray's limit either way.
        job.mediaInfo.duration = 600
        job.extras = [extra("Trailer", duration: 60)]
        let small = ExtrasCost(job: job, settings: EncodeSettings(), capabilities: .none)
        XCTAssertTrue(small.text.contains("keeps its full"))
        job.menu = nil
        XCTAssertEqual(ExtrasCost(job: job, settings: EncodeSettings(), capabilities: .none).bytes, 0)
    }

    // MARK: Fixes

    private func fixes(_ job: EncodeJob, _ settings: EncodeSettings = EncodeSettings()) -> [[PlanFix]] {
        plan(job, settings).warnings.filter { $0.level > .info }
            .map { PlanFix.fixes(for: $0, job: job, settings: settings, capabilities: .none) }
    }

    func testEachWarningOffersOnlyWhatClearsIt() {
        XCTAssertEqual(fixes(film(duration: 22_200)), [[.useBD50]])
        // BD-50 alone, once 448 kbps no longer saves enough.
        XCTAssertEqual(fixes(film(duration: 200_000)), [[.useBD50]])
        // Nothing on offer fits this one.
        XCTAssertEqual(fixes(film(duration: 400_000)), [[]])

        var wrongRate = film(fps: 25)
        wrongRate.standardOverride = .p1080_24
        XCTAssertEqual(fixes(wrongRate), [[.matchMaster(.i1080_25)]])

        var mono = film()
        mono.mediaInfo.audioStreams = (1...6).map { AudioStreamInfo(ffmpegIndex: $0, codec: "pcm_s24le", channels: 1, layout: "mono") }
        mono.audioSource = .stream(1)
        XCTAssertEqual(fixes(mono), [[.joinMonoTracks(.discrete([1, 2, 3, 4, 5, 6], .smpte))]])

        var unreachable = film()
        unreachable.extras = [extra("Trailer", duration: 60)]
        XCTAssertEqual(fixes(unreachable), [[.addMenu]])
        unreachable.menu = MenuTemplate()
        unreachable.menu?.includeExtras = false
        XCTAssertEqual(fixes(unreachable), [[.showExtrasButton]])
        var m2ts = EncodeSettings()
        m2ts.outputMode = .m2tsOnly
        unreachable.menu?.includeExtras = true
        XCTAssertEqual(fixes(unreachable, m2ts), [[.useBDMVFolder]])
    }

    func testApplyingAFixClearsTheWarningAndCanBeUndone() throws {
        var job = film(duration: 22_200)
        job.extras = [extra("Trailer", duration: 60)]
        let c = try coordinator([job])
        c.apply(.addMenu, to: job.id)
        XCTAssertNotNil(c.jobs[0].menu)
        XCTAssertEqual(c.undoStack.last?.name, "Add Menu")
        c.apply(.useBD50, to: job.id)
        XCTAssertEqual(c.settings.discSize, .bd50)
        XCTAssertEqual(c.undoStack.map(\.name), ["Add Menu", "Change Size"])
        XCTAssertFalse(c.plan(for: c.jobs[0]).warnings.contains { $0.level > .info })
        c.undo()
        XCTAssertEqual(c.settings.discSize, .bd25)
        XCTAssertNotNil(c.jobs[0].menu)
        c.redo()
        c.apply(.reviewExtras, to: job.id)
        XCTAssertEqual(c.tab, .extras)
        XCTAssertEqual(c.jobs[0].extras.count, 1)
    }

    func testExtrasTabSaysWhatIsMissing() {
        var job = film(), settings = EncodeSettings()
        XCTAssertEqual(ExtrasNeed(job: job, settings: settings), .menu)
        job.menu = MenuTemplate()
        XCTAssertNil(ExtrasNeed(job: job, settings: settings))
        job.menu?.includeExtras = false
        XCTAssertEqual(ExtrasNeed(job: job, settings: settings), .button)
        settings.outputMode = .m2tsOnly
        XCTAssertEqual(ExtrasNeed(job: job, settings: settings), .disc)
    }

    // MARK: Tabs and selection

    func testTheTabStaysPutUntilTheListIsEmpty() throws {
        let c = try coordinator([film("A.mov"), film("B.mov")])
        c.tab = .menu
        c.removeJob(c.jobs[0])
        XCTAssertEqual(c.tab, .menu)
        XCTAssertEqual(c.selectedJob?.name, "B")
        c.removeJob(c.jobs[0])
        XCTAssertEqual(c.tab, .disc)
        XCTAssertNil(c.selectedJob)
    }

    func testTabIsRememberedBetweenLaunches() throws {
        let defaults = try suite()
        let first = try coordinator([film()], defaults: defaults)
        first.tab = .chapters
        XCTAssertEqual(EncodeCoordinator(defaults: defaults, discoversTools: false).tab, .chapters)
        defaults.set("nonsense", forKey: EncodeCoordinator.tabKey)
        XCTAssertEqual(EncodeCoordinator(defaults: defaults, discoversTools: false).tab, .disc)
    }

    /// Two launches with a real queue file and a stand-in ffprobe.
    func testTheSelectedDiscComesBackAfterRelaunch() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-relaunch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = dir.appendingPathComponent("ffprobe")
        try Data("""
        #!/bin/sh
        echo '{"format":{"duration":"60"},"streams":[{"codec_type":"video","width":1920,"height":1080,"codec_name":"prores","avg_frame_rate":"24/1"}]}'
        """.utf8).write(to: probe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: probe.path)
        let films = ["A.mov", "B.mov", "C.mov"].map { dir.appendingPathComponent($0) }
        for url in films { try Data().write(to: url) }
        let defaults = try suite()

        func launch() async -> EncodeCoordinator {
            let c = EncodeCoordinator(defaults: defaults, queueFile: dir.appendingPathComponent("queue.json"), discoversTools: false)
            c.tools = ExternalTools(ffmpeg: probe, ffprobe: probe, tsMuxeR: probe)
            await c.restoreQueue()
            return c
        }
        let first = await launch()
        await first.loadInputs(films)
        XCTAssertEqual(first.selectedJob?.name, "A")
        first.selectedJobID = first.jobs[1].id
        first.tab = .extras
        first.saveQueueNow()

        let second = await launch()
        XCTAssertEqual(second.jobs.count, 3)
        XCTAssertEqual(second.selectedJob?.name, "B")
        XCTAssertEqual(second.tab, .extras)

        // The remembered disc is gone: the first one, not an empty window.
        second.removeJob(second.jobs[1])
        defaults.set(films[1].path, forKey: EncodeCoordinator.selectedDiscKey)
        second.saveQueueNow()
        let third = await launch()
        XCTAssertEqual(third.selectedJob?.name, "A")
        third.jobs.forEach(third.removeJob)
        defaults.set("menu", forKey: EncodeCoordinator.tabKey)
        third.saveQueueNow()
        let fourth = await launch()
        XCTAssertEqual(fourth.tab, .disc)
    }

    func testMovingTheSelectionAndTheDiscStopAtTheEnds() throws {
        let c = try coordinator([film("A.mov"), film("B.mov"), film("C.mov")])
        c.selectDisc(offset: -1)
        XCTAssertEqual(c.selectedJob?.name, "A")
        c.selectDisc(offset: 1)
        c.moveSelectedDisc(by: 1)
        XCTAssertEqual(c.jobs.map(\.name), ["A", "C", "B"])
        XCTAssertFalse(c.canMoveSelectedDisc(by: 1))
        c.moveSelectedDisc(by: 1)
        c.moveSelectedDisc(by: -1)
        c.moveSelectedDisc(by: -1)
        XCTAssertEqual(c.jobs.map(\.name), ["B", "A", "C"])
    }

    func testRemovingADiscWithWorkInItAsksFirst() throws {
        let c = try coordinator([film("A.mov"), film("B.mov")])
        var asked = 0
        c.confirmRemove = { _ in asked += 1; return false }
        c.requestRemove(c.jobs[1])
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(c.jobs.count, 1)
        c.setMenu(MenuTemplate(), for: c.jobs[0].id)
        c.requestRemove(c.jobs[0])
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(c.jobs.count, 1)
        c.confirmRemove = { _ in true }
        c.requestRemove(c.jobs[0])
        XCTAssertTrue(c.jobs.isEmpty)
    }

    // MARK: Undo

    func testUndoIsNamedAfterWhatItWouldUndo() {
        XCTAssertEqual(TypingUndo.title("Undo", target: .disc, change: "Change Style"), "Undo Change Style")
        XCTAssertEqual(TypingUndo.title("Redo", target: .field, change: "Change Style"), "Redo Typing")
        XCTAssertEqual(TypingUndo.title("Undo", target: .nothing, change: "Change Style"), "Undo")
    }

    func testWhoseUndoItIs() {
        let start = Date(timeIntervalSince1970: 100)
        func target(_ field: Bool, _ began: Date?, _ last: Date?, _ disc: Bool) -> TypingUndo.Target {
            TypingUndo.target(fieldCan: field, typingBegan: began, lastDiscChange: last, discCan: disc)
        }
        // Not typing.
        XCTAssertEqual(target(false, nil, start, true), .disc)
        XCTAssertEqual(target(false, nil, nil, false), .nothing)
        // The field keeps its text to itself: older disc changes wait.
        XCTAssertEqual(target(true, start, start - 5, true), .field)
        XCTAssertEqual(target(true, start, nil, false), .field)
        // Each letter reached the disc as a named step.
        XCTAssertEqual(target(true, start, start + 1, true), .disc)
    }

    func testTypingAndDeletingAgainLeavesNothingToUndo() throws {
        let c = try coordinator([film()])
        c.setMenu(MenuTemplate(), for: c.jobs[0].id, action: "Add Menu")
        for title in ["N", "Ni", "N", ""] {
            var menu = MenuTemplate()
            menu.title = title
            c.setMenu(menu, for: c.jobs[0].id, action: "Edit Title", merging: "title")
        }
        XCTAssertEqual(c.undoStack.map(\.name), ["Add Menu"])
    }

    /// Types into the Extras tab's real name field, in a window that never
    /// shows, then undoes it the way ⌘Z does.
    func testUndoWhileTypingAnExtrasNamePutsTheFieldBack() throws {
        var job = film()
        job.menu = MenuTemplate()
        job.extras = [extra("Trailer", duration: 60)]
        let c = try coordinator([job])
        c.setSubtitleLanguage("fre", for: job.id)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.contentViewController = NSHostingController(rootView: ExtrasEditor(jobID: job.id).environmentObject(c)
            .frame(width: 800, height: 500))
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.3)) }
        settle()
        func fields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + view.subviews.flatMap(fields)
        }
        let field = try XCTUnwrap(fields(try XCTUnwrap(window.contentView)).first)
        XCTAssertEqual(field.stringValue, "Trailer")

        let typing = TypingUndo()
        typing.frontWindow = { window }
        XCTAssertEqual(typing.undoTarget(c), .disc)
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Teaser", replacementRange: editor.selectedRange())
        settle()
        XCTAssertEqual(c.jobs[0].extras[0].name, "Teaser")
        XCTAssertEqual(c.undoStack.last?.name, "Rename Extra")

        typing.undo(c)
        settle()
        XCTAssertEqual(c.jobs[0].extras[0].name, "Trailer")
        XCTAssertEqual(field.stringValue, "Trailer")
        typing.redo(c)
        settle()
        XCTAssertEqual(field.stringValue, "Teaser")
        typing.undo(c)
        // The next step back is the change from before the typing.
        typing.undo(c)
        XCTAssertEqual(c.jobs[0].subtitleLanguageCode, "eng")
        window.contentViewController = nil
    }
}
