import XCTest
@testable import Lacquer

/// tsMuxeR says a mux went well whatever became of its writes. These run the
/// real one into a small disk image that fills up, made here and removed after.
final class CutShortTests: XCTestCase {
    private var dir: URL!
    private var mounts: [URL] = []
    private var tools: ExternalTools!
    private var video: URL { dir.appendingPathComponent("video.h264") }
    private var audio: URL { dir.appendingPathComponent("audio.ac3") }

    override func setUp() async throws {
        guard let found = try? ToolLocator.locate() else { throw XCTSkip("needs the bundled tools") }
        tools = found
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-cut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await encode()
    }

    override func tearDown() async throws {
        for mount in mounts {
            _ = try? await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                             arguments: ["detach", "-force", "-quiet", mount.path])
        }
        mounts = []
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// About 12 MB of picture, made with the encoder settings a disc gets.
    private func encode(_ standard: VideoStandard = .p1080_24, picture: Double = 6, sound: Double = 6,
                        source: String = "testsrc2=size=1920x1080:rate=24,noise=alls=20:allf=t") async throws {
        try await ProcessRunner.run(tools.ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", source, "-t", "\(picture)",
            "-r", standard.frameRate, "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-b:v", "16M", "-maxrate", "35000k", "-bufsize", "30000k",
            "-x264-params", BluRayEncoder.x264Params(standard: standard)]
            + (standard.isInterlaced ? ["-flags", "+ildct+ilme"] : []) + ["-f", "h264", video.path])
        try await ProcessRunner.run(tools.ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=duration=\(sound)",
            "-ac", "2", "-c:a", "ac3", "-b:a", "448k", audio.path])
    }

    /// A volume with this much room.
    private func volume(megabytes: Int) async throws -> URL {
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        let image = dir.appendingPathComponent("small-\(mounts.count).dmg"), mount = dir.appendingPathComponent("mount-\(mounts.count)")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        do {
            try await ProcessRunner.run(hdiutil, arguments: ["create", "-quiet", "-size", "\(megabytes)m", "-fs", "HFS+",
                                                             "-volname", "Lacquer Small", image.path])
            try await ProcessRunner.run(hdiutil, arguments: ["attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path])
        } catch { throw XCTSkip("can't make a disk image here: \(error.localizedDescription)") }
        mounts.append(mount)
        return mount
    }

    private enum Kind: CaseIterable { case folder, stream, image }

    @discardableResult
    private func author(_ kind: Kind, in folder: URL, number: Int = 0, standard: VideoStandard = .p1080_24) async throws -> URL {
        let author = BDMVAuthor(tsMuxeR: tools.tsMuxeR)
        let rate = standard.frameRateValue, w = standard.width, h = standard.height
        switch kind {
        case .folder:
            let out = folder.appendingPathComponent("Film")
            try await author.authorBDMV(videoH264: video, audioAC3: audio, frameRate: rate, videoWidth: w, videoHeight: h,
                                        outputFolder: out, number: number, chapters: [0, 2])
            return out
        case .stream:
            let out = folder.appendingPathComponent("Film.m2ts")
            try await author.muxSingleM2TS(videoH264: video, audioAC3: audio, frameRate: rate, videoWidth: w, videoHeight: h, outputFile: out)
            return out
        case .image:
            let out = folder.appendingPathComponent("Film.iso")
            try await author.authorISO(videoH264: video, audioAC3: audio, frameRate: rate, videoWidth: w, videoHeight: h,
                                       outputISO: out, chapters: [0, 2], discLabel: "FILM")
            return out
        }
    }

    private func assertCutShort(_ error: Error, line: UInt = #line) {
        guard case BDMVAuthor.AuthorError.cutShort = error else { return XCTFail("\(error)", line: line) }
        let words = error.localizedDescription
        XCTAssertTrue(words.contains("incomplete") && words.contains("“Lacquer Small”") && words.contains("filled up"), words, line: line)
    }

    func testAFullDriveFailsAFolderAndAStream() async throws {
        let small = try await volume(megabytes: 8)
        for kind in [Kind.folder, .stream] {
            do {
                try await author(kind, in: small)
                XCTFail("\(kind) passed with its end missing")
            } catch { assertCutShort(error) }
            for item in ["Film", "Film.m2ts"] { try? FileManager.default.removeItem(at: small.appendingPathComponent(item)) }
        }
    }

    /// tsMuxeR waits for an image to reach its full size, so on a drive that
    /// fills it only finishes once there's room again, with what it couldn't
    /// write in between missing.
    func testAnImageWrittenWhileTheDriveWasFullFails() async throws {
        let small = try await volume(megabytes: 32)
        let ballast = small.appendingPathComponent("ballast")
        try Data(count: 24_000_000).write(to: ballast)
        let iso = small.appendingPathComponent("Film.iso")
        let run = Task { try await author(.image, in: small) }
        // Wait until it has stopped growing.
        func bytes() -> Int64 { (try? FileManager.default.attributesOfItem(atPath: iso.path)[.size] as? Int64) ?? 0 }
        var last: Int64 = -1, still = 0
        for _ in 0..<600 where still < 15 {
            try await Task.sleep(nanoseconds: 100_000_000)
            let now = bytes()
            still = now > 0 && now == last ? still + 1 : 0
            last = now
        }
        try FileManager.default.removeItem(at: ballast)
        let guardian = Task { try await Task.sleep(nanoseconds: 60_000_000_000); run.cancel() }
        defer { guardian.cancel() }
        do {
            _ = try await run.value
            XCTFail("passed with part of the film missing")
        } catch { assertCutShort(error) }
        XCTAssertGreaterThan(bytes(), 12_000_000, "it reached its full size all the same")
    }

    /// Nothing comes free here, so tsMuxeR would go on trying for good.
    func testAnImageOnADriveThatStaysFullStops() async throws {
        let small = try await volume(megabytes: 8)
        let run = Task { try await author(.image, in: small) }
        let guardian = Task { try await Task.sleep(nanoseconds: 60_000_000_000); run.cancel() }
        defer { guardian.cancel() }
        do {
            _ = try await run.value
            XCTFail("passed with most of the film missing")
        } catch { assertCutShort(error) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: small.path).filter { !$0.hasPrefix(".") }, ["Film.iso"])
    }

    /// A drive that's slow, or busy with something else, isn't full.
    func testADriveWithRoomIsNotTakenForAFullOne() async throws {
        let iso = dir.appendingPathComponent("Slow.iso")
        try Data(count: 4096).write(to: iso)
        let watch = Task { try await BDMVAuthor.waitUntilStuck(iso, patience: 1) }
        try await Task.sleep(nanoseconds: 4_000_000_000)
        watch.cancel()
        do {
            try await watch.value
            XCTFail("called a drive with room full")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("space") }, [])
    }

    func testWholeDiscsPass() async throws {
        for kind in Kind.allCases { try await author(kind, in: dir) }
        // An extra has a number of its own.
        try await author(.folder, in: dir, number: 3)
        // Interlaced, with sound that ends before the picture; then next to
        // no picture data, with sound that runs on.
        try await encode(.i1080_2997, picture: 4, sound: 1.5, source: "testsrc2=size=1920x1080:rate=30000/1001,noise=alls=20:allf=t")
        for kind in Kind.allCases { try await author(kind, in: dir, standard: .i1080_2997) }
        try await encode(.p720_5994, picture: 5, sound: 7, source: "color=black:size=1280x720:rate=60000/1001")
        for kind in Kind.allCases { try await author(kind, in: dir, standard: .p720_5994) }
    }

    /// Space that comes free again leaves a gap in the middle and the end in place.
    func testAGapInTheMiddleIsFound() async throws {
        let stream = try await author(.stream, in: dir), folder = try await author(.folder, in: dir)
        let clip = folder.appendingPathComponent("BDMV/STREAM/00000.m2ts")
        let whole = try Data(contentsOf: stream), wholeClip = try Data(contentsOf: clip)
        var found = try await MuxCheck.streamIsWhole(stream, video: video, audio: audio)
        XCTAssertTrue(found)
        XCTAssertTrue(MuxCheck.folderIsWhole(folder, number: 0))
        // On a packet boundary and off it; then the last 64 KB.
        for gap in [3_000_000 / 192 * 192..<3_196_608 / 192 * 192, 3_000_001..<3_065_537, whole.count - 65_536..<whole.count] {
            var cut = whole
            cut.removeSubrange(gap)
            try cut.write(to: stream)
            found = try await MuxCheck.streamIsWhole(stream, video: video, audio: audio)
            XCTAssertFalse(found, "\(gap)")
            var cutClip = wholeClip
            cutClip.removeSubrange(gap.clamped(to: 0..<wholeClip.count))
            try cutClip.write(to: clip)
            XCTAssertFalse(MuxCheck.folderIsWhole(folder, number: 0), "\(gap)")
        }
        // The stream fit and the playlist didn't.
        try wholeClip.write(to: clip)
        XCTAssertTrue(MuxCheck.folderIsWhole(folder, number: 0))
        try Data().write(to: folder.appendingPathComponent("BDMV/PLAYLIST/00000.mpls"))
        XCTAssertFalse(MuxCheck.folderIsWhole(folder, number: 0))
    }
}
