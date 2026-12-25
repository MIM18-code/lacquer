import XCTest
@testable import Lacquer

final class SavedQueueTests: XCTestCase {
    private func stream(_ i: Int, ch: Int, layout: String) -> AudioStreamInfo {
        AudioStreamInfo(ffmpegIndex: i, codec: "pcm_s24le", channels: ch, layout: layout)
    }

    private func sixMonoInfo() -> MediaInfo {
        MediaInfo(duration: 600, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                  audioStreams: (1...6).map { stream($0, ch: 1, layout: "mono") }, sourceIsInterlaced: false)
    }

    func testRoundTripKeepsEveryChoice() throws {
        var job = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Night Ferry.mov"), mediaInfo: sixMonoInfo())
        job.standardOverride = .p1080_24
        job.audioSource = .discrete([1, 2], .smpte)
        job.subtitleURL = URL(fileURLWithPath: "/Films/Night Ferry.srt")
        job.subtitleLanguageCode = "fre"
        job.menu = .suggested(forFilm: job.inputURL, duration: 600)
        job.menu?.style = .titleCard

        let saved = try XCTUnwrap(SavedJob(job))
        let decoded = try JSONDecoder().decode(SavedJob.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(decoded, saved)

        var restored = EncodeJob(inputURL: job.inputURL, mediaInfo: sixMonoInfo())
        decoded.apply(to: &restored, fileExists: { _ in true })
        XCTAssertEqual(restored.standardOverride, .p1080_24)
        XCTAssertEqual(restored.audioSource, .discrete([1, 2], .smpte))
        XCTAssertEqual(restored.subtitleURL?.path, "/Films/Night Ferry.srt")
        XCTAssertEqual(restored.subtitleLanguageCode, "fre")
        XCTAssertEqual(restored.menu, job.menu)
        XCTAssertEqual(restored.status, .pending)
    }

    func testAudioChoiceTheNewProbeLacksFallsBackToBest() throws {
        var job = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Reel.mov"), mediaInfo: sixMonoInfo())
        job.audioSource = .discrete([1, 2, 3, 4, 5, 6], .film)
        let saved = try XCTUnwrap(SavedJob(job))

        // The master was re-exported with one 5.1 track.
        let reexport = MediaInfo(duration: 600, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                                 audioStreams: [stream(1, ch: 6, layout: "5.1")], sourceIsInterlaced: false)
        var restored = EncodeJob(inputURL: job.inputURL, mediaInfo: reexport)
        saved.apply(to: &restored, fileExists: { _ in false })
        XCTAssertEqual(restored.audioSource, AudioStreamPicker.bestSource(for: reexport))
        XCTAssertNil(restored.subtitleURL)
    }

    func testAnExtraKeepsItsSoundtrackWhileItsFileHasIt() throws {
        var extra = DiscExtra(url: URL(fileURLWithPath: "/Films/Trailer.mov"), mediaInfo: sixMonoInfo(), name: "Trailer", frame: 4)
        extra.audioSource = .discrete([1, 2], .smpte)
        let saved = try JSONDecoder().decode(SavedExtra.self, from: JSONEncoder().encode(SavedExtra(extra)))
        let back = saved.restored(with: sixMonoInfo())
        XCTAssertEqual(back.url, extra.url)
        XCTAssertEqual(back.name, "Trailer")
        XCTAssertEqual(back.frame, 4)
        XCTAssertEqual(back.audioSource, .discrete([1, 2], .smpte))

        let reexport = MediaInfo(duration: 600, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                                 audioStreams: [stream(1, ch: 6, layout: "5.1")], sourceIsInterlaced: false)
        XCTAssertEqual(saved.restored(with: reexport).audioSource, AudioStreamPicker.bestSource(for: reexport))
        // Saved by a version that didn't keep it.
        let old = try JSONDecoder().decode(SavedExtra.self, from: Data(#"{"path":"/Films/Trailer.mov","name":"Trailer"}"#.utf8))
        XCTAssertEqual(old.restored(with: sixMonoInfo()).audioSource, AudioStreamPicker.bestSource(for: sixMonoInfo()))
    }

    func testDoneIsSkippedAndRunningComesBackPending() {
        var job = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/A.mov"), mediaInfo: sixMonoInfo())
        job.status = .done
        XCTAssertNil(SavedJob(job))
        job.status = .running
        XCTAssertEqual(SavedJob(job)?.status, .pending)
        job.status = .cancelled
        XCTAssertEqual(SavedJob(job)?.status, .cancelled)
        XCTAssertEqual(SavedJob(job, interrupted: true)?.status, .pending)
        job.status = .failed
        job.errorMessage = "Disk full."
        XCTAssertEqual(SavedJob(job)?.errorMessage, "Disk full.")
    }

    // MARK: Save and restore through the coordinator

    private func tool(_ name: String) -> URL? {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var dirs = [repo.appendingPathComponent("packaging/vendor/runtime/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        if let dir = ProcessInfo.processInfo.environment["DISC_TOOLS_DIR"] { dirs.insert(dir, at: 0) }
        return dirs.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    @MainActor
    func testQueueComesBackAfterRelaunchWithItsMenu() async throws {
        guard let ffmpeg = tool("ffmpeg"), let ffprobe = tool("ffprobe") else { throw XCTSkip("no ffmpeg available") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        }
        var films: [URL] = []
        for name in ["First Cut.mov", "Second Cut.mov"] {
            let film = dir.appendingPathComponent(name)
            try await ProcessRunner.run(ffmpeg, arguments: [
                "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=1",
                "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast", film.path
            ])
            films.append(film)
        }
        let tools = ExternalTools(ffmpeg: ffmpeg, ffprobe: ffprobe, tsMuxeR: URL(fileURLWithPath: "/usr/bin/true"))
        let queueFile = dir.appendingPathComponent("queue.json")

        let before = EncodeCoordinator(defaults: defaults, queueFile: queueFile)
        before.tools = tools
        await before.restoreQueue()   // no file yet: saving may start
        await before.loadInputs(films)
        XCTAssertEqual(before.jobs.count, 2)
        var menu = MenuTemplate.suggested(forFilm: films[0], duration: 1)
        menu.title = "First Cut"
        menu.style = .typographic
        before.setMenu(menu, for: before.jobs[0].id)
        let trailer = dir.appendingPathComponent("Trailer.mov")
        try await ProcessRunner.run(ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=24:duration=2",
            "-f", "lavfi", "-i", "sine=duration=2", "-map", "0", "-map", "1", "-map", "1",
            "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "pcm_s16le", trailer.path
        ])
        await before.addExtras([trailer], to: before.jobs[0].id)
        var extras = before.jobs[0].extras
        XCTAssertEqual(extras.first?.audioSource, .discrete([1, 2], .smpte))
        extras[0].audioSource = .stream(2)
        before.setExtras(extras, for: before.jobs[0].id)
        before.saveQueueNow()

        let after = EncodeCoordinator(defaults: defaults, queueFile: queueFile)
        after.tools = tools
        await after.restoreQueue()
        XCTAssertEqual(after.jobs.map(\.inputURL.lastPathComponent), ["First Cut.mov", "Second Cut.mov"])
        XCTAssertEqual(after.jobs.first?.menu, menu)
        XCTAssertNil(after.jobs.last?.menu)
        XCTAssertEqual(after.jobs.first?.extras.map(\.audioSource), [.stream(2)], "the chosen soundtrack")
        XCTAssertNil(after.errorMessage)

        // A master that's gone is reported once, and the rest still restore.
        try FileManager.default.removeItem(at: films[1])
        let missing = EncodeCoordinator(defaults: defaults, queueFile: queueFile)
        missing.tools = tools
        await missing.restoreQueue()
        XCTAssertEqual(missing.jobs.count, 1)
        XCTAssertEqual(missing.errorTitle, "1 disc wasn't restored")
        XCTAssertTrue(missing.errorMessage?.contains("Second Cut.mov") ?? false)
    }

    // MARK: Write gating, offline drives, Stop and Quit

    private func scratch() throws -> (dir: URL, defaults: UserDefaults, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (dir, defaults, {
            try? FileManager.default.removeItem(at: dir)
            defaults.removePersistentDomain(forName: suite)
        })
    }

    private var fakeTools: ExternalTools {
        let t = URL(fileURLWithPath: "/usr/bin/true")
        return ExternalTools(ffmpeg: t, ffprobe: t, tsMuxeR: t)
    }

    @MainActor
    func testNothingIsSavedUntilTheSavedQueueWasRead() async throws {
        let (dir, defaults, cleanup) = try scratch()
        defer { cleanup() }
        let queueFile = dir.appendingPathComponent("queue.json")
        let entry = try XCTUnwrap(SavedJob(EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Kept.mov"),
                                                     mediaInfo: sixMonoInfo())))
        let original = try JSONEncoder().encode([entry])
        try original.write(to: queueFile)

        // The tools were never found, so the restore can't run.
        let c = EncodeCoordinator(defaults: defaults, queueFile: queueFile)
        await c.restoreQueue()
        XCTAssertFalse(c.queueLoaded)
        c.jobs = [EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Other.mov"), mediaInfo: sixMonoInfo())]
        c.saveQueueNow()
        XCTAssertEqual(try Data(contentsOf: queueFile), original)

        // With no file at all, saving starts once the restore has looked.
        let fresh = dir.appendingPathComponent("fresh.json")
        let d = EncodeCoordinator(defaults: defaults, queueFile: fresh)
        d.jobs = c.jobs
        d.saveQueueNow()
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))
        await d.restoreQueue()
        XCTAssertTrue(d.queueLoaded)
        let saved = try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: fresh))
        XCTAssertEqual(saved.map(\.inputPath), ["/Films/Other.mov"])
    }

    @MainActor
    func testMastersOnADisconnectedDriveStayInTheSavedQueue() async throws {
        let (dir, defaults, cleanup) = try scratch()
        defer { cleanup() }
        let queueFile = dir.appendingPathComponent("queue.json")
        let offlinePath = "/Volumes/Lacquer Test \(UUID().uuidString)/Night Ferry.mov"
        var offlineJob = EncodeJob(inputURL: URL(fileURLWithPath: offlinePath), mediaInfo: sixMonoInfo())
        offlineJob.subtitleLanguageCode = "fre"
        let offline = try XCTUnwrap(SavedJob(offlineJob))
        // On a disk that's here, so it was moved or deleted: dropped.
        let gone = try XCTUnwrap(SavedJob(EncodeJob(inputURL: dir.appendingPathComponent("Deleted.mov"),
                                                    mediaInfo: sixMonoInfo())))
        try JSONEncoder().encode([offline, gone]).write(to: queueFile)
        XCTAssertTrue(EncodeCoordinator.isOnDisconnectedVolume(URL(fileURLWithPath: offlinePath)))
        XCTAssertFalse(EncodeCoordinator.isOnDisconnectedVolume(dir.appendingPathComponent("Deleted.mov")))

        let c = EncodeCoordinator(defaults: defaults, queueFile: queueFile)
        c.tools = fakeTools
        await c.restoreQueue()
        XCTAssertTrue(c.jobs.isEmpty)
        XCTAssertEqual(c.errorTitle, "2 discs weren't restored")
        XCTAssertTrue(c.errorMessage?.contains("isn't connected: Night Ferry.mov") ?? false)
        XCTAssertTrue(c.errorMessage?.contains("missing: Deleted.mov") ?? false)

        var saved = try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queueFile))
        XCTAssertEqual(saved, [offline])

        // Later saves keep it too, after the discs in the window.
        c.jobs = [EncodeJob(inputURL: URL(fileURLWithPath: "/Films/New.mov"), mediaInfo: sixMonoInfo())]
        c.saveQueueNow()
        saved = try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queueFile))
        XCTAssertEqual(saved.map(\.inputPath), ["/Films/New.mov", offlinePath])
    }

    @MainActor
    func testStopConfirmedForOneDiscLeavesTheNextOneRunning() {
        let c = EncodeCoordinator(defaults: UserDefaults(suiteName: "lacquer.tests.\(UUID().uuidString)")!)
        var first = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/A.mov"), mediaInfo: sixMonoInfo())
        first.status = .running
        first.progress = 0.6
        let second = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/B.mov"), mediaInfo: sixMonoInfo())
        c.jobs = [first, second]
        c.runningJobID = first.id
        let run = Task<Void, Never> { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        c.runTask = run
        defer { run.cancel() }

        // A finishes and B starts while the alert is up.
        var asked: [UUID] = []
        c.confirmStop = { [unowned c] job in
            asked.append(job.id)
            c.jobs[0].status = .done
            c.jobs[1].status = .running
            c.jobs[1].progress = 0.01
            c.runningJobID = c.jobs[1].id
            return true
        }
        c.requestStop()
        XCTAssertEqual(asked, [first.id])
        XCTAssertFalse(c.stopRequested)
        XCTAssertFalse(run.isCancelled)

        // Confirmed while the same disc is still encoding: it stops.
        c.jobs[1].progress = 0.5
        c.confirmStop = { _ in true }
        c.requestStop()
        XCTAssertTrue(c.stopRequested)
        XCTAssertTrue(run.isCancelled)
    }

    @MainActor
    func testQuitAfterStopKeepsTheDiscStopped() async {
        let c = EncodeCoordinator(defaults: UserDefaults(suiteName: "lacquer.tests.\(UUID().uuidString)")!)
        var job = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/A.mov"), mediaInfo: sixMonoInfo())
        job.status = .running
        c.jobs = [job]
        c.runningJobID = job.id
        c.runTask = Task<Void, Never> { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        c.stop()
        await c.stopForQuit()
        XCTAssertNil(c.interruptedByQuit)

        // Quit with no earlier Stop marks the disc to run again.
        let d = EncodeCoordinator(defaults: UserDefaults(suiteName: "lacquer.tests.\(UUID().uuidString)")!)
        d.jobs = [job]
        d.runningJobID = job.id
        d.runTask = Task<Void, Never> { try? await Task.sleep(nanoseconds: 60_000_000_000) }
        await d.stopForQuit()
        XCTAssertEqual(d.interruptedByQuit, job.id)
    }
}
