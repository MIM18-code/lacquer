import XCTest
@testable import Lacquer

/// Nothing a person chose may leave the saved queue because Lacquer
/// couldn't read it at that moment.
@MainActor
final class QueueKeepingTests: XCTestCase {
    private var dir: URL!
    private var queue: URL { dir.appendingPathComponent("queue.json") }

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-keep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// A stand-in ffprobe that answers for a file with something in it, and
    /// says of an empty one what the real one says of a movie still exporting.
    private func open() throws -> EncodeCoordinator {
        let ffprobe = dir.appendingPathComponent("ffprobe")
        try Data("""
        #!/bin/sh
        for f; do :; done
        [ -s "$f" ] || { echo "$f: moov atom not found" >&2; exit 1; }
        echo '{"format":{"duration":"60"},"streams":[{"codec_type":"video","width":1920,"height":1080,"codec_name":"prores","avg_frame_rate":"25/1","duration":"60"}]}'
        """.utf8).write(to: ffprobe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ffprobe.path)
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let c = EncodeCoordinator(defaults: defaults, queueFile: queue, discoversTools: false)
        let nothing = URL(fileURLWithPath: "/usr/bin/true")
        c.tools = ExternalTools(ffmpeg: nothing, ffprobe: ffprobe, tsMuxeR: nothing)
        return c
    }

    /// A disc with a menu and named chapters, and its master.
    private func disc(_ name: String, master: String = "movie") throws -> SavedJob {
        let url = dir.appendingPathComponent(name)
        try Data(master.utf8).write(to: url)
        var job = EncodeJob(inputURL: url, mediaInfo: MediaInfo(
            duration: 60, width: 1920, height: 1080, videoCodec: "prores", frameRate: 25,
            audioStreams: [], sourceIsInterlaced: false))
        job.menu = MenuTemplate()
        job.menu?.title = "The Night Ferry"
        job.chapters = [DiscChapter(time: 0, name: "Harbor"), DiscChapter(time: 30, name: "Open water")]
        return try XCTUnwrap(SavedJob(job))
    }

    private func saved() throws -> [SavedJob] {
        try JSONDecoder().decode([SavedJob].self, from: Data(contentsOf: queue))
    }

    private func write(_ entries: [Any]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: entries)
        try data.write(to: queue)
        return data
    }

    private func object(_ entry: SavedJob) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
    }

    private var copies: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains("unreadable") }.sorted()
    }

    // MARK: An extra still exporting

    func testAnExtraThatIsStillExportingStaysWithItsDisc() async throws {
        var entry = try disc("Film.mov")
        _ = try disc("Teaser.mov"); _ = try disc("Interview.mov", master: "")
        func extra(_ file: String, _ name: String) -> SavedExtra {
            SavedExtra(DiscExtra(url: dir.appendingPathComponent(file), mediaInfo: MediaInfo(
                duration: 60, width: 1920, height: 1080, videoCodec: "prores", frameRate: 25,
                audioStreams: [], sourceIsInterlaced: false), name: name, frame: 12))
        }
        entry.extras = [extra("Interview.mov", "Meet the director"), extra("Teaser.mov", "Festival teaser"), extra("Gone.mov", "Lost")]
        try JSONEncoder().encode([entry]).write(to: queue)

        let early = try open()
        await early.restoreQueue()
        XCTAssertEqual(early.jobs.first?.extras.map(\.name), ["Festival teaser"])
        let message = try XCTUnwrap(early.errorMessage)
        XCTAssertTrue(message.contains("This extra can't be read yet: Interview.mov (on Film.mov)."), message)
        XCTAssertTrue(message.contains("taken off its disc: Gone.mov (on Film.mov)"), message)
        early.saveQueueNow()
        XCTAssertEqual(try saved().first?.extras?.map(\.name), ["Meet the director", "Festival teaser"])

        // Starting now would leave it off, so the disc says so, and why.
        let job = try XCTUnwrap(early.jobs.first)
        let warning = try XCTUnwrap(early.plan(for: job).warnings.first { $0.text.contains("Meet the director") })
        XCTAssertEqual(warning.level, .caution)
        XCTAssertTrue(warning.text.contains("can't be read yet") && !warning.text.contains("drive"), warning.text)
        XCTAssertTrue(PlanFix.fixes(for: warning, job: job, settings: early.settings, capabilities: .none).contains(.dropOfflineExtras))

        // Finished: it's back where it was, set up as it was.
        try Data("movie".utf8).write(to: dir.appendingPathComponent("Interview.mov"))
        let later = try open()
        await later.restoreQueue()
        XCTAssertEqual(later.jobs.first?.extras.map(\.name), ["Meet the director", "Festival teaser"])
        XCTAssertEqual(later.jobs.first?.extras.first?.frame, 12)
        XCTAssertNil(later.errorMessage)
    }

    // MARK: A master still exporting

    func testADiscWhoseMasterIsStillExportingStaysInTheSavedQueue() async throws {
        let ready = try disc("Ready.mov"), exporting = try disc("Exporting.mov", master: "")
        try JSONEncoder().encode([exporting, ready]).write(to: queue)

        let early = try open()
        await early.restoreQueue()
        XCTAssertEqual(early.jobs.map(\.inputURL.lastPathComponent), ["Ready.mov"])
        XCTAssertEqual(early.errorTitle, "1 disc wasn't restored")
        let message = try XCTUnwrap(early.errorMessage)
        XCTAssertTrue(message.contains("Exporting.mov isn't a complete movie file"), message)
        XCTAssertTrue(message.contains("kept"), message)
        XCTAssertEqual(try Set(saved().map(\.inputPath)), [ready.inputPath, exporting.inputPath])
        XCTAssertTrue(try saved().contains(exporting), "with its menu and chapter names")

        // Opened again before the export is done, it still isn't lost.
        let again = try open()
        await again.restoreQueue()
        XCTAssertTrue(try saved().contains(exporting))

        // Done, and opened once more: the disc is back as it was.
        try Data("movie".utf8).write(to: URL(fileURLWithPath: exporting.inputPath))
        let later = try open()
        await later.restoreQueue()
        let back = try XCTUnwrap(later.jobs.first { $0.inputURL.path == exporting.inputPath })
        XCTAssertEqual(back.menu, exporting.menu)
        XCTAssertEqual(back.chapters, exporting.chapters)
        XCTAssertNil(later.errorMessage)
        XCTAssertEqual(try saved().count, 2)
    }

    func testAddingTheFinishedMasterBringsItsMenuBack() async throws {
        let exporting = try disc("Exporting.mov", master: "")
        try JSONEncoder().encode([exporting]).write(to: queue)
        let c = try open()
        await c.restoreQueue()
        XCTAssertTrue(c.jobs.isEmpty)

        let master = URL(fileURLWithPath: exporting.inputPath)
        try Data("movie".utf8).write(to: master)
        await c.loadInputs([master])
        XCTAssertEqual(c.jobs.first?.menu, exporting.menu)
        XCTAssertEqual(c.jobs.first?.chapters, exporting.chapters)
        c.saveQueueNow()
        XCTAssertEqual(try saved(), [exporting])
    }

    // MARK: Entries that can't be read

    func testOneUnreadableEntryLeavesTheOthersAndIsCopied() async throws {
        let first = try disc("First.mov"), last = try disc("Last.mov")
        var broken = try object(disc("Broken.mov"))
        broken["status"] = "from a newer version"
        let original = try write([object(first), broken, NSNull(), object(last)])

        let c = try open()
        await c.restoreQueue()
        XCTAssertEqual(c.jobs.map(\.inputURL.lastPathComponent), ["First.mov", "Last.mov"])
        XCTAssertEqual(c.jobs.map(\.menu), [first.menu, last.menu])
        XCTAssertEqual(try saved(), [first, last])
        XCTAssertEqual(copies, ["queue.unreadable.json"])
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("queue.unreadable.json")), original)
        XCTAssertEqual(c.errorTitle, "2 discs weren't restored")
        let message = try XCTUnwrap(c.errorMessage)
        XCTAssertTrue(message.contains("Broken.mov"), message)
        XCTAssertTrue(message.contains("queue.unreadable.json"), message)

        // Told once; the next launch is clean.
        let next = try open()
        await next.restoreQueue()
        XCTAssertEqual(next.jobs.count, 2)
        XCTAssertNil(next.errorMessage)
    }

    func testAQueueThatIsNotJSONIsCopiedAndEarlierCopiesStay() async throws {
        for (text, expected) in [("[{\"inputPath\":\"/Films/Half", ["queue.unreadable.json"]),
                                 ("not json", ["queue.unreadable-2.json", "queue.unreadable.json"]),
                                 // The same again needs no third copy.
                                 ("not json", ["queue.unreadable-2.json", "queue.unreadable.json"])] {
            try Data(text.utf8).write(to: queue)
            let c = try open()
            await c.restoreQueue()
            XCTAssertTrue(c.jobs.isEmpty)
            XCTAssertEqual(copies, expected)
            XCTAssertEqual(c.errorTitle, "The saved queue couldn't be read")
            XCTAssertTrue(c.queueLoaded)
            XCTAssertEqual(try saved(), [])
        }
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("queue.unreadable.json"), encoding: .utf8),
                       "[{\"inputPath\":\"/Films/Half")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("queue.unreadable-2.json"), encoding: .utf8), "not json")
    }

    /// With nowhere to put the copy, the file itself is the only one left.
    func testTheQueueIsNotReplacedWhenItCannotBeCopied() async throws {
        let good = try disc("Good.mov")
        let original = try write([object(good), ["inputPath": "/Films/Broken.mov"]])
        let c = try open()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        await c.restoreQueue()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        XCTAssertEqual(c.jobs.map(\.inputURL.lastPathComponent), ["Good.mov"])
        c.saveQueueNow()
        XCTAssertEqual(try Data(contentsOf: queue), original)
        XCTAssertFalse(c.queueLoaded)
        XCTAssertTrue(c.errorMessage?.contains("won't be saved") ?? false, c.errorMessage ?? "")
    }
}
