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
}
