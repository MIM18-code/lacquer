import AppKit
import XCTest
@testable import Lacquer

/// Discs through the window's own path: tools found at launch, a run, and
/// what a disc shows and takes before, during and after it. Stand-in tools
/// answer for ffmpeg and ffprobe.
@MainActor
final class DiscRunTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func script(_ name: String, _ body: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    /// What ffprobe says about a file this long.
    private func json(_ seconds: Double, picture: Double? = nil, transfer: String = "bt709") -> String {
        """
        echo '{"format":{"duration":"\(seconds)"},"streams":[{"codec_type":"video","width":1920,"height":1080,\
        "codec_name":"prores","avg_frame_rate":"25/1","duration":"\(picture ?? seconds)","color_transfer":"\(transfer)"}]}'
        """
    }

    private func tools(ffprobe: String) throws -> ExternalTools {
        let nothing = URL(fileURLWithPath: "/usr/bin/true")
        return ExternalTools(ffmpeg: nothing, ffprobe: try script("ffprobe", ffprobe), tsMuxeR: nothing)
    }

    private func coordinator(discoversTools: Bool = false) throws -> EncodeCoordinator {
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return EncodeCoordinator(defaults: defaults, discoversTools: discoversTools)
    }

    private func film(_ name: String = "Night Ferry.mov") -> EncodeJob {
        EncodeJob(inputURL: dir.appendingPathComponent(name),
                  mediaInfo: MediaInfo(duration: 60, width: 1920, height: 1080, videoCodec: "prores", frameRate: 25,
                                       audioStreams: [], sourceIsInterlaced: false))
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<1200 where !condition() { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Format and output after a run

    func testAFailedDiscTakesANewFormatAndOutput() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: "exit 1")
        c.settings.outputMode = .m2tsOnly
        c.jobs = [film()]   // no such file, so it fails at once
        let id = c.jobs[0].id
        c.setStandardOverride(.p1080_24, for: id)
        c.start()
        await c.runTask?.value
        XCTAssertEqual(c.jobs[0].status, .failed)

        XCTAssertTrue(c.plan(for: c.jobs[0]).warnings.contains { $0.level == .caution })
        c.apply(.matchMaster(.i1080_25), to: id)
        XCTAssertEqual(c.jobs[0].standard(with: c.settings), .i1080_25)
        XCTAssertFalse(c.plan(for: c.jobs[0]).warnings.contains { $0.level == .caution })
        c.editSettings("Change Output") { $0.outputMode = .bdmvFolder }
        XCTAssertNil(c.jobs[0].startedOutputMode)
    }

    func testAStoppedDiscTakesANewFormatAndARunningOneDoesNot() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: "exec sleep 60")
        c.jobs = [film()]
        try Data().write(to: c.jobs[0].inputURL)
        c.start()
        try await wait("The disc starts") { c.jobs[0].status == .running }
        c.editSettings("Change Format") { $0.videoStandard = .p1080_24; $0.outputMode = .iso }
        XCTAssertEqual(c.jobs[0].standard(with: c.settings), .i1080_25)
        XCTAssertEqual(c.jobs[0].startedOutputMode, .bdmvFolder)

        await c.stopAndWait()
        XCTAssertEqual(c.jobs[0].status, .cancelled)
        XCTAssertEqual(c.jobs[0].standard(with: c.settings), .p1080_24)
        XCTAssertNil(c.jobs[0].startedOutputMode)
    }

    // MARK: Removing

    func testADiscThatStartsWhileRemoveAsksStays() throws {
        let c = try coordinator()
        c.jobs = [film("A.mov"), film("B.mov")]
        c.setMenu(MenuTemplate(), for: c.jobs[1].id)
        // A finishes and B starts while the alert is up.
        c.confirmRemove = { [unowned c] _ in
            c.jobs[0].status = .done
            c.jobs[1].status = .running
            return true
        }
        c.requestRemove(c.jobs[1])
        XCTAssertEqual(c.jobs.map(\.name), ["A", "B"])
        // And one that finished meanwhile can go.
        guard let stale = c.jobs.last, stale.status == .running else { return }
        c.jobs[1].status = .done
        c.removeJob(stale)
        XCTAssertEqual(c.jobs.map(\.name), ["A"])
    }

    // MARK: Launch

    /// The first films must not be read before it's known whether this
    /// ffmpeg converts HDR: their pictures are kept, and a disc could start.
    func testNoFilmComesInBeforeTheToolsAreKnown() async throws {
        _ = try script("ffmpeg", "sleep 1; echo ' ... zscale V->V x'; echo ' ... tonemap V->V x'")
        _ = try script("ffprobe", json(60, transfer: "smpte2084"))
        _ = try script("tsMuxeR", "exit 0")
        let before = ProcessInfo.processInfo.environment["DISC_TOOLS_DIR"]
        setenv("DISC_TOOLS_DIR", dir.path, 1)
        defer { if let before { setenv("DISC_TOOLS_DIR", before, 1) } else { unsetenv("DISC_TOOLS_DIR") } }

        let c = try coordinator(discoversTools: true)
        var canConvert: Bool?
        let watch = c.$jobs.sink { [unowned c] jobs in
            if !jobs.isEmpty, canConvert == nil { canConvert = c.capabilities.canTonemapHDR }
        }
        defer { watch.cancel() }
        c.loadTools()
        XCTAssertEqual(c.tools?.ffmpeg.path, dir.appendingPathComponent("ffmpeg").path)
        await c.loadInputs([dir.appendingPathComponent("HDR.mov")])
        c.start()
        XCTAssertFalse(c.isRunning)
        try await wait("The film is added") { !c.jobs.isEmpty }
        XCTAssertTrue(c.jobs[0].mediaInfo.isHDR)
        XCTAssertEqual(canConvert, true)
    }

    // MARK: Extras

    func testAnExtraUnderASecondIsRefusedWhenAdded() async throws {
        let c = try coordinator()
        // The sound of the second runs on, but there's nothing to see.
        c.tools = try tools(ffprobe: "for f; do :; done\ncase \"$f\" in\n*Blip*) \(json(0.8)) ;;\n*Sting*) \(json(5, picture: 0.5)) ;;\n*) \(json(1.2)) ;;\nesac")
        c.jobs = [film()]
        await c.addExtras(["Blip.mov", "Trailer.mov", "Sting.mov"].map { dir.appendingPathComponent($0) }, to: c.jobs[0].id)
        XCTAssertEqual(c.jobs[0].extras.map(\.name), ["Trailer"])
        XCTAssertEqual(c.errorTitle, "2 extras weren't added")
        XCTAssertEqual(c.errorMessage, "Blip.mov is under a second long, too short for a disc.\n\nSting.mov is under a second long, too short for a disc.")

        await c.addExtras([dir.appendingPathComponent("Blip.mov")], to: c.jobs[0].id)
        XCTAssertEqual(c.errorTitle, "This extra wasn't added")
        XCTAssertEqual(c.jobs[0].extras.count, 1)
        XCTAssertEqual(c.undoStack.count, 1)
    }

    /// Start pressed right after a drop: the disc waits for what was dropped.
    func testADiscWaitsForExtrasStillBeingRead() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: "sleep 2\n\(json(5))")
        c.jobs = [film()]   // no such file, so the run fails once it starts
        let id = c.jobs[0].id
        let reading = Task { await c.addExtras([dir.appendingPathComponent("Trailer.mov")], to: id) }
        try await wait("The extra is being read") { c.readingExtras[id] == 1 }
        c.start()
        await c.runTask?.value
        await reading.value
        XCTAssertEqual(c.jobs[0].extras.map(\.name), ["Trailer"])
        XCTAssertEqual(c.jobs[0].status, .failed)
        XCTAssertTrue(c.readingExtras.isEmpty)
    }

    /// Two discs with extras on a drive that isn't there: they go on being
    /// saved, in their places, and the disc says what it's missing.
    func testExtrasOnAnUnpluggedDriveAreKept() async throws {
        let queue = dir.appendingPathComponent("queue.json")
        let away = "/Volumes/lacquer-test-\(UUID().uuidString)"
        func open() throws -> EncodeCoordinator {
            let suite = "lacquer.tests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
            let c = EncodeCoordinator(defaults: defaults, queueFile: queue, discoversTools: false)
            c.tools = try tools(ffprobe: json(60))
            return c
        }
        func extra(_ path: String, _ name: String) -> DiscExtra {
            DiscExtra(url: URL(fileURLWithPath: path), mediaInfo: film().mediaInfo, name: name)
        }
        var job = film()
        try Data().write(to: job.inputURL)
        let here = dir.appendingPathComponent("Interview.mov")
        try Data().write(to: here)
        job.menu = MenuTemplate()
        job.extras = [extra("\(away)/Teaser.mov", "Festival teaser"), extra(here.path, "Interview"), extra("\(away)/Reel.mov", "Reel")]
        let first = try open()
        await first.restoreQueue()
        first.jobs = [job]
        first.saveQueueNow()

        let second = try open()
        await second.restoreQueue()
        XCTAssertEqual(second.jobs[0].extras.map(\.name), ["Interview"])
        XCTAssertEqual(second.errorTitle, "Some files weren't restored")
        XCTAssertEqual(second.errorMessage?.contains("Connect the drive"), true, second.errorMessage ?? "")
        let warning = try XCTUnwrap(second.plan(for: second.jobs[0]).warnings.first { $0.short == "Extras not connected" })
        XCTAssertEqual(warning.level, .caution)
        let saved = try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queue))
        XCTAssertEqual(saved[0].extras?.map(\.name), ["Festival teaser", "Interview", "Reel"])

        // Left off on purpose, and back with an undo.
        second.apply(.dropOfflineExtras, to: second.jobs[0].id)
        XCTAssertFalse(second.plan(for: second.jobs[0]).warnings.contains { $0.short == "Extras not connected" })
        XCTAssertEqual(SavedJob(second.jobs[0])?.extras?.map(\.name), ["Interview"])
        second.undo()
        XCTAssertEqual(SavedJob(second.jobs[0])?.extras?.map(\.name), ["Festival teaser", "Interview", "Reel"])

        // One that goes around them doesn't change their order.
        let id = second.jobs[0].id
        await second.addExtras([dir.appendingPathComponent("New.mov")], to: id)
        second.setExtras(second.jobs[0].extras.filter { $0.name != "Interview" }, for: id)
        XCTAssertEqual(SavedJob(second.jobs[0])?.extras?.map(\.name), ["Festival teaser", "Reel", "New"])
        second.undo()

        // Added by hand once the drive is back, one is on the disc once, as it was.
        await second.addExtras([URL(fileURLWithPath: "\(away)/Reel.mov"), URL(fileURLWithPath: "\(away)/Teaser.mov")], to: id)
        XCTAssertEqual(second.jobs[0].extras.map(\.name), ["Festival teaser", "Interview", "Reel", "New"])
        XCTAssertEqual(second.jobs[0].offlineExtras, [])
        XCTAssertEqual(SavedJob(second.jobs[0])?.extras?.count, 4)
        XCTAssertFalse(second.plan(for: second.jobs[0]).warnings.contains { $0.short.contains("not connected") })
    }

    /// Neighbours have nothing between them to be placed by but each other.
    func testExtrasFromOneDriveComeBackInTheirOrder() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: json(60))
        var job = film()
        let first = DiscExtra(url: dir.appendingPathComponent("First.mov"), mediaInfo: job.mediaInfo)
        let last = DiscExtra(url: dir.appendingPathComponent("Last.mov"), mediaInfo: job.mediaInfo)
        let names = ["A", "B", "C"]
        let urls = names.map { dir.appendingPathComponent("\($0).mov") }
        let whole = ["First", "A", "B", "C", "Last"]
        for order in [[0, 1, 2], [2, 1, 0], [1, 2, 0]] {
            job.extras = [first, last]
            job.offlineExtras = urls.map { OfflineExtra(saved: SavedExtra(DiscExtra(url: $0, mediaInfo: job.mediaInfo)), after: [first.id]) }
            c.jobs = [job]
            for i in order {
                await c.addExtras([urls[i]], to: job.id)
                XCTAssertEqual(SavedJob(c.jobs[0])?.extras?.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }, whole, "\(order)")
            }
            XCTAssertEqual(c.jobs[0].extras.map { $0.url.deletingPathExtension().lastPathComponent }, whole, "\(order)")
        }
    }

    /// Dropped without a word, they'd be missed on the finished disc.
    func testSubtitlesOnAnUnpluggedDriveStayWithTheDisc() async throws {
        let queue = dir.appendingPathComponent("queue.json")
        var here = film("Here.mov"), gone = film("Gone.mov")
        for job in [here, gone] { try Data().write(to: job.inputURL) }
        let away = URL(fileURLWithPath: "/Volumes/lacquer-test-\(UUID().uuidString)/Here.srt")
        here.subtitleURL = away
        gone.subtitleURL = dir.appendingPathComponent("Gone.srt")
        try JSONEncoder().encode([SavedJob(here), SavedJob(gone)]).write(to: queue)

        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let c = EncodeCoordinator(defaults: defaults, queueFile: queue, discoversTools: false)
        c.tools = try tools(ffprobe: json(60))
        await c.restoreQueue()
        XCTAssertEqual(c.jobs.map(\.subtitleURL), [away, nil])
        XCTAssertEqual(c.errorMessage, "This subtitle file couldn't be found and was taken off its disc: Gone.srt (on Gone.mov).\n\n"
                       + "This subtitle file is on a drive that isn't connected: Here.srt (on Here.mov). Connect the drive before you press Start.")
        let saved = try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queue))
        XCTAssertEqual(saved.map(\.subtitlePath), [away.path, nil])
    }

    /// A master whose drive is back, with an extra that takes a while to read.
    func testQuittingWhileAReturningMasterIsReadKeepsItsSetup() async throws {
        let queue = dir.appendingPathComponent("queue.json")
        var job = film()
        job.menu = MenuTemplate()
        job.extras = [DiscExtra(url: dir.appendingPathComponent("Trailer.mov"), mediaInfo: job.mediaInfo)]
        let away = "/Volumes/lacquer-test-\(UUID().uuidString)/Night Ferry.mov"
        var entry = try XCTUnwrap(SavedJob(job))
        entry.inputPath = away
        try JSONEncoder().encode([entry]).write(to: queue)
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let c = EncodeCoordinator(defaults: defaults, queueFile: queue, discoversTools: false)
        let reading = dir.appendingPathComponent("reading")
        c.tools = try tools(ffprobe: "for f; do :; done\ncase \"$f\" in *Trailer*) touch '\(reading.path)'; sleep 2 ;; esac\n\(json(60))")
        await c.restoreQueue()
        XCTAssertTrue(c.jobs.isEmpty)

        let adding = Task { await c.loadInputs([URL(fileURLWithPath: away)]) }
        try await wait("The extra is being read") { FileManager.default.fileExists(atPath: reading.path) }
        XCTAssertTrue(c.jobs.isEmpty)
        c.saveQueueNow()
        XCTAssertEqual(try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queue)), [entry])
        await adding.value
        XCTAssertEqual(c.jobs.map(\.extras.count), [1])
        c.saveQueueNow()
        XCTAssertEqual(try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queue)).count, 1)
    }

    /// The queue runs on behind an open panel.
    func testFilesChosenForADiscThatHasStartedAreRefusedByName() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: json(60))
        var job = film()
        job.status = .running
        c.jobs = [job]
        await c.addExtras([dir.appendingPathComponent("Trailer.mov")], to: job.id)
        XCTAssertEqual(c.errorTitle, "This extra wasn't added")
        XCTAssertEqual(c.errorMessage, "Trailer.mov came too late: Night Ferry has started.")
        let srt = dir.appendingPathComponent("Night Ferry.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nOne\n".utf8).write(to: srt)
        c.addSubtitles(srt, to: job.id)
        XCTAssertEqual(c.errorTitle, "Those subtitles weren't added")
        XCTAssertNil(c.jobs[0].subtitleURL)

        c.jobs[0].menu = MenuTemplate()
        let edits = MenuEdits(coordinator: c, jobID: job.id)
        edits.use(URL(fileURLWithPath: "/Films/Harbor theme.wav"), "Change Music") { $0.music = .file(path: "/Films/Harbor theme.wav", start: 0) }
        XCTAssertEqual(c.errorTitle, "The menu wasn't changed")
        XCTAssertEqual(c.errorMessage, "Harbor theme.wav came too late: Night Ferry has started.")
        XCTAssertEqual(edits.template, MenuTemplate())
        c.jobs[0].status = .pending
        edits.use(URL(fileURLWithPath: "/Films/Harbor theme.wav"), "Change Music") { $0.music = .file(path: "/Films/Harbor theme.wav", start: 0) }
        XCTAssertEqual(edits.template.music, .file(path: "/Films/Harbor theme.wav", start: 0))
    }

    /// Trying the switch on a disc that also misses an extra.
    func testTheWayOutOfM2TSIsOfferedWithAnExtraUnplugged() throws {
        let c = try coordinator()
        var job = film()
        job.menu = MenuTemplate()
        job.extras = [DiscExtra(url: dir.appendingPathComponent("Trailer.mov"), mediaInfo: job.mediaInfo)]
        job.offlineExtras = [OfflineExtra(saved: SavedExtra(job.extras[0]), after: [])]
        var settings = c.settings
        settings.outputMode = .m2tsOnly
        let plan = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none)
        let warning = try XCTUnwrap(plan.warnings.first { $0.short == "Extras left off" })
        XCTAssertTrue(PlanFix.fixes(for: warning, job: job, settings: settings, capabilities: .none).contains(.useBDMVFolder))
        // It doesn't bring the extra back, so it isn't offered for that.
        for mode in [OutputMode.bdmvFolder, .iso] {
            settings.outputMode = mode
            let missing = try XCTUnwrap(EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none)
                .warnings.first { $0.short.contains("not connected") })
            XCTAssertEqual(PlanFix.fixes(for: missing, job: job, settings: settings, capabilities: .none), [.dropOfflineExtras], "\(mode)")
        }
    }

    // MARK: Chapters after a start

    func testAStartedDiscKeepsTheChaptersItWasMadeWith() async throws {
        let c = try coordinator()
        c.tools = try tools(ffprobe: "exec sleep 60")
        var job = film()
        job.mediaInfo.duration = 1200
        c.jobs = [job]
        try Data().write(to: job.inputURL)
        c.start()
        try await wait("The disc starts") { c.jobs[0].status == .running }
        c.editSettings("Change Chapters") { $0.chapters.mode = .none }
        XCTAssertEqual(c.chapters(for: c.jobs[0]).map(\.time), [0, 300, 600, 900])
        await c.stopAndWait()
        XCTAssertEqual(c.chapters(for: c.jobs[0]), [], "Stopped, it takes the setting again")
    }

    func testRemovingAsksWhenAnythingWasSetUp() throws {
        let c = try coordinator()
        var asked = 0
        c.confirmRemove = { _ in asked += 1; return false }
        let changes: [(EncodeCoordinator, UUID) -> Void] = [
            { $0.setSubtitle(URL(fileURLWithPath: "/Films/Night Ferry.srt"), for: $1) },
            { $0.setStandardOverride(.p1080_24, for: $1) },
            { $0.setAudioSource(.silence, for: $1) },
            { $0.setMenu(MenuTemplate(), for: $1) },
            { $0.setChapters([], for: $1) }
        ]
        for (i, change) in changes.enumerated() {
            var job = film()
            job.audioSource = .stream(1)
            job.mediaInfo.audioStreams = [AudioStreamInfo(ffmpegIndex: 1, codec: "aac", channels: 2, layout: "stereo")]
            c.jobs = [job]
            change(c, job.id)
            c.requestRemove(c.jobs[0])
            XCTAssertEqual(asked, i + 1)
            XCTAssertEqual(c.jobs.count, 1)
        }
        c.jobs = [film()]
        c.requestRemove(c.jobs[0])
        XCTAssertEqual(asked, changes.count, "Nothing to lose, so nothing asked")
        XCTAssertTrue(c.jobs.isEmpty)

        // One that's encoding has to be stopped first.
        var running = film()
        running.menu = MenuTemplate()
        running.status = .running
        c.jobs = [running]
        c.requestRemove(running)
        XCTAssertEqual(asked, changes.count)
        XCTAssertEqual(c.jobs.count, 1)
    }
}
