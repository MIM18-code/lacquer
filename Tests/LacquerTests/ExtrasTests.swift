import XCTest
@testable import Lacquer

/// Extras on the disc: planning, navigation, the checks before an encode,
/// and the command line options that go with them.
final class ExtrasTests: XCTestCase {
    private func info(duration: Double = 600, rate: Double = 24, channels: Int = 2) -> MediaInfo {
        MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: rate,
                  audioStreams: [AudioStreamInfo(ffmpegIndex: 1, codec: "pcm_s24le", channels: channels, layout: "")],
                  sourceIsInterlaced: false)
    }

    private func extra(_ name: String, _ info: MediaInfo) -> DiscExtra {
        DiscExtra(url: URL(fileURLWithPath: "/Films/\(name).mov"), mediaInfo: info, name: name)
    }

    private func request(_ film: MediaInfo, extras: [DiscExtra], mode: OutputMode = .bdmvFolder) -> EncodeRequest {
        var settings = EncodeSettings()
        settings.outputMode = mode
        var r = EncodeRequest(input: URL(fileURLWithPath: "/Films/Film.mov"), info: film, settings: settings,
                              standard: .p1080_24, audio: .stream(1))
        r.menuTemplate = MenuTemplate()
        r.extras = extras
        return r
    }

    // MARK: Plan

    func testEveryTitleBringsItsOwnFormatAndAudioRate() {
        let making = extra("Making Of", info(duration: 3600, rate: 25, channels: 6))
        XCTAssertEqual(making.discStandard, .i1080_25)
        let quiet = EncodePlan.make(request(info(duration: 7200), extras: [extra("Making Of", info(duration: 3600, rate: 25))]),
                                    capabilities: .none)
        let loud = EncodePlan.make(request(info(duration: 7200), extras: [making]), capabilities: .none)
        // 5.1 gets 640 kbps where stereo gets 448, so an hour of it is this much more sound.
        let spare = Double(192_000 * 3600) / 10800
        XCTAssertEqual(Double(quiet.videoBitrate - loud.videoBitrate), spare, accuracy: 2)
        XCTAssertEqual(loud.audioBitrateKbps, 448, "the film's own rate doesn't change")
        XCTAssertGreaterThan(loud.extrasBytes, loud.filmBytes / 2)
        XCTAssertLessThanOrEqual(loud.estimatedBytes, DiscSize.bd25.capacityBytes)
    }

    func testAProblemWithAnExtraNamesIt() {
        let plan = EncodePlan.make(request(info(), extras: [extra("Reel", info(duration: 60, rate: 18))]), capabilities: .none)
        XCTAssertTrue(plan.warnings.contains { $0.level == .caution && $0.text.hasPrefix("Extra “Reel”: 18 fps") }, "\(plan.warnings)")
        // A silent extra is nothing to act on.
        var silent = extra("Loop", info(duration: 60))
        silent.audioSource = .silence
        XCTAssertFalse(EncodePlan.make(request(info(), extras: [silent]), capabilities: .none).warnings.contains { $0.text.contains("Loop") })
    }

    func testChapterMarksReachTsMuxeRUnrounded() {
        // tsMuxeR's own arithmetic on a time it is given: 45 kHz, rounded down.
        func mark(_ text: Substring) -> Int64 {
            let p = text.split(separator: ":").compactMap { Double($0) }
            return Int64((p[0] * 3600 + p[1] * 60 + p[2]) * 45000)
        }
        for standard in VideoStandard.allCases {
            let frames = stride(from: 0, to: 200_000, by: 997).map { Double($0) / standard.frameRateValue }
            let meta = BDMVAuthor(tsMuxeR: URL(fileURLWithPath: "/t")).metaFile(
                video: URL(fileURLWithPath: "/v"), audio: URL(fileURLWithPath: "/a"), frameRate: standard.frameRateValue,
                videoWidth: 1920, videoHeight: 1080, chapters: frames, subtitle: nil, language: "eng", bluRayMode: true)
            let list = meta.split(separator: "\n")[0].components(separatedBy: "--custom-chapters=")[1]
            for (time, text) in zip(frames, list.split(separator: ";")) {
                let late = Double(mark(text)) / 45000 - time
                XCTAssertGreaterThan(late, -1e-9, "\(text) is before the frame at \(time)")
                XCTAssertLessThan(late, 0.0011)
            }
        }
    }

    func testAChapterAtTheVeryEndIsLeftOut() {
        var r = request(info(duration: 60), extras: [])
        r.chapters = [DiscChapter(time: 0), DiscChapter(time: 30), DiscChapter(time: 59.9)]
        XCTAssertEqual(EncodePlan.make(r, capabilities: .none).chapterTimes, [0, 30])
    }

    // MARK: Navigation

    private let film = PlaylistSummary(markCount: 2, subtitleStreams: 0, audioStreams: 1)

    /// Runs a movie object the way a player does, up to `limit` playlists.
    /// `mark` is the chapter mark the last one started from.
    private func playlists(_ object: MovieObject, registers: inout [Int: Int], limit: Int) -> (played: [Int], mark: Int, button: Int?, jump: Int?) {
        var played: [Int] = [], mark = 0, button: Int?, line = 0
        while line < object.commands.count {
            let c = object.commands[line]
            line += 1
            switch c.opcode {
            case NavCommand.playPlaylist(0).opcode, NavCommand.playPlaylist(0, markInRegister: 0).opcode:
                played.append(Int(c.destination))
                mark = c.opcode == NavCommand.playPlaylist(0).opcode ? 0 : registers[Int(c.source), default: 0]
                if played.count == limit { return (played, mark, button, nil) }
            case NavCommand.setButtonPage(button: 0, page: 0).opcode: button = Int(c.destination & 0xFFFF)
            case NavCommand.goto(0).opcode: line = Int(c.destination)
            case NavCommand.jumpObject(0).opcode: return (played, mark, button, Int(c.destination))
            case NavCommand.ifEqual(register: 0, value: 0).opcode:
                if registers[Int(c.destination), default: 0] != Int(c.source) { line += 1 }
            case NavCommand.move(register: 0, value: 0).opcode: registers[Int(c.destination)] = Int(c.source)
            case NavCommand.move(register: 0, from: 0).opcode: registers[Int(c.destination)] = registers[Int(c.source), default: 0]
            default: XCTFail("unexpected command \(c)")
            }
        }
        return (played, mark, button, nil)
    }

    func testAnExtraReturnsToTheButtonThatStartedIt() throws {
        var menu = MenuDemo.make(title: "T", chapterTimes: [0, 20], subtitles: false, extras: ["Trailer", "Making Of"])
        // Main (Play, Scenes, Extras, Trailer), scenes, extras (Trailer, Making Of, Back).
        XCTAssertEqual(menu.pages.count, 3)
        for loop in [30.0, 0] {
            menu.loopSeconds = loop
            let nav = try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 2)
            XCTAssertEqual(nav.index.titles.map(\.movieObject), [0, 4, 5], "the film, then the extras after the pages")
            XCTAssertEqual(nav.index.topMenu.movieObject, 1)
            var checked = 0
            for (p, page) in menu.pages.enumerated() {
                for (b, button) in page.buttons.enumerated() {
                    guard case .playExtra(let n) = button.action else { continue }
                    let commands = nav.buttonCommands[p][b]
                    XCTAssertEqual(commands.last, .jumpTitle(2 + n))
                    var registers = [HDMVMenuAuthor.callerRegister: Int(commands[0].source)]
                    let run = playlists(nav.objects[nav.index.titles[1 + n].movieObject], registers: &registers, limit: 4)
                    XCTAssertEqual(run.played, [1 + n] + Array(repeating: 1000 + p, count: 3))
                    XCTAssertEqual(run.button, b)
                    checked += 1
                }
            }
            XCTAssertEqual(checked, 3)
            // Reached from the player's own title list: nothing to go back to.
            var registers: [Int: Int] = [:]
            let direct = playlists(nav.objects[5], registers: &registers, limit: 4)
            XCTAssertEqual(direct.played, [2])
            XCTAssertEqual(direct.jump, 1)
        }
    }

    /// The remote's own title search runs a title without a button setting
    /// anything first. Players keep their registers from title to title, so
    /// what the last button asked for mustn't still be there.
    func testATitleSearchDoesNotRepeatTheLastButton() throws {
        let menu = MenuDemo.make(title: "T", chapterTimes: [0, 20], subtitles: false, extras: ["Trailer", "Making Of"])
        let nav = try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 2)
        var registers: [Int: Int] = [:]
        func press(_ action: MenuAction) throws {
            for (p, page) in menu.pages.enumerated() {
                guard let b = page.buttons.firstIndex(where: { $0.action == action }) else { continue }
                for c in nav.buttonCommands[p][b] where c.opcode == NavCommand.move(register: 0, value: 0).opcode {
                    registers[Int(c.destination)] = Int(c.source)
                }
                return
            }
            XCTFail("no button for \(action)")
        }
        let filmObject = nav.objects[0], trailer = nav.objects[nav.index.titles[1].movieObject], makingOf = nav.objects[nav.index.titles[2].movieObject]

        try press(.playChapter(1))
        // Stopped in the middle, as Top Menu does.
        XCTAssertEqual(playlists(filmObject, registers: &registers, limit: 1).mark, 1)
        XCTAssertEqual(playlists(filmObject, registers: &registers, limit: 1).mark, 0, "a title search starts at the beginning")

        try press(.playExtra(0))
        XCTAssertEqual(playlists(trailer, registers: &registers, limit: 1).played, [1])
        for extra in [makingOf, trailer] {
            XCTAssertEqual(playlists(extra, registers: &registers, limit: 2).jump, 1, "goes to the first page, not back to a button")
        }
    }

    func testAMenuCannotPlayAnExtraThatIsNotOnTheDisc() {
        let menu = MenuDemo.make(title: "T", chapterTimes: [0], subtitles: false, extras: ["Trailer"])
        XCTAssertThrowsError(try HDMVMenuAuthor.navigation(for: menu, film: film)) {
            XCTAssertTrue($0.localizedDescription.contains("extra 1"), $0.localizedDescription)
        }
        XCTAssertNoThrow(try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 1))
        // Playlist 01000 is the first menu page.
        XCTAssertThrowsError(try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 1000))
        // The film and 998 extras are the 999 titles a disc can have.
        XCTAssertEqual(try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 998).index.titles.count, 999)
        XCTAssertThrowsError(try HDMVMenuAuthor.navigation(for: menu, film: film, extras: 999))
    }

    // MARK: Folder merge

    func testMovingATitleBringsItsBackupsAndNothingElse() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("merge-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        func make(_ disc: String, _ number: Int) throws -> URL {
            let folder = root.appendingPathComponent(disc)
            for path in UDFImageWriter.menuDiscPaths(menuPages: 0).map({ $0.replacingOccurrences(of: "00000", with: String(format: "%05d", number)) }) {
                let url = folder.appendingPathComponent(path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("\(disc) \(path)".utf8).write(to: url)
            }
            return folder
        }
        let disc = try make("film", 0)
        try BDMVAuthor.moveTitle(1, from: try make("extra", 1), to: disc)
        for path in UDFImageWriter.menuDiscPaths(menuPages: 0, extras: 1) {
            let text = try String(contentsOf: disc.appendingPathComponent(path), encoding: .utf8)
            XCTAssertEqual(text, (path.contains("00001") ? "extra " : "film ") + path)
        }
    }

    // MARK: Checks before encoding

    func testOnlyARealChangeCountsAsAnotherFile() {
        let was = info()
        var now = was
        now.duration += 0.04
        now.chapters = [DiscChapter(time: 0), DiscChapter(time: 9)]
        XCTAssertTrue(EncodePipeline.encodesTheSame(was, now))
        now.duration += 5
        XCTAssertFalse(EncodePipeline.encodesTheSame(was, now))
        XCTAssertFalse(EncodePipeline.encodesTheSame(was, info(rate: 25)))
        XCTAssertFalse(EncodePipeline.encodesTheSame(was, info(channels: 6)))
    }

    func testAMissingOrChangedExtraStopsTheDiscBeforeAnythingIsWritten() async throws {
        var (tools, dir, r) = try await workshop()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (clip, probed) = (r.input, r.info)
        var longer = probed
        longer.duration = 90
        let gone = dir.appendingPathComponent("gone.mov")
        for (extra, words) in [(DiscExtra(url: gone, mediaInfo: probed, name: "Trailer"), ["Trailer", gone.path]),
                               (DiscExtra(url: clip, mediaInfo: longer, name: "Making Of"), ["Making Of", "changed"])] {
            r.extras = [extra]
            do {
                _ = try await EncodePipeline(tools: tools, capabilities: .none).run(r, onStage: { _, _ in }, onLog: { _ in })
                XCTFail("ran without \(words[0])")
            } catch {
                for word in words { XCTAssertTrue(error.localizedDescription.contains(word), error.localizedDescription) }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("out").path))
        }
    }

    /// A one-second film with two extras and a menu that plays them.
    private func workshop() async throws -> (tools: ExternalTools, dir: URL, request: EncodeRequest) {
        guard let tools = try? ToolLocator.locate() else { throw XCTSkip("needs the bundled tools") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("extras-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let clip = dir.appendingPathComponent("clip.mp4")
        try await ProcessRunner.run(tools.ffmpeg, arguments: [
            "-y", "-f", "lavfi", "-i", "color=s=320x180:r=24:d=1", "-c:v", "libx264", clip.path])
        let probed = try await MediaProbe(ffprobe: tools.ffprobe).probe(clip)
        var settings = EncodeSettings()
        settings.outputFolderPath = dir.appendingPathComponent("out").path
        settings.twoPass = false
        var r = EncodeRequest(input: clip, info: probed, settings: settings, standard: .p1080_24, audio: .silence)
        r.menu = MenuDemo.make(title: "T", chapterTimes: [0], subtitles: false, extras: ["Trailer", "Reel"])
        r.extras = ["Trailer", "Reel"].map { DiscExtra(url: clip, mediaInfo: probed, name: $0) }
        return (tools, dir, r)
    }

    /// Only the log is left, and the work folder it names is gone.
    private func assertCleanedUp(_ dir: URL, line: UInt = #line) throws {
        let out = dir.appendingPathComponent("out")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path), ["clip_BluRay.log"], line: line)
        let log = try String(contentsOf: out.appendingPathComponent("clip_BluRay.log"), encoding: .utf8)
        let work = try XCTUnwrap(log.split(separator: "\n").first { $0.contains("work folder") }).drop { $0 != "/" }
        XCTAssertFalse(work.isEmpty, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: String(work)), line: line)
    }

    func testAFailingExtraIsNamedAndStopsTheDiscBeforeTheFilm() async throws {
        var (tools, dir, r) = try await workshop()
        defer { try? FileManager.default.removeItem(at: dir) }
        r.extras[1].audioSource = .stream(9)
        let filmStarted = CancelFlag()
        do {
            _ = try await EncodePipeline(tools: tools, capabilities: .none).run(
                r, onStage: { stage, _ in if stage == .encodingVideo { filmStarted.set() } }, onLog: { _ in })
            XCTFail("encoded a track that isn't there")
        } catch {
            XCTAssertTrue(error.localizedDescription.hasPrefix("Audio encode of the extra “Reel” failed"), error.localizedDescription)
        }
        XCTAssertFalse(filmStarted.isSet)
        try assertCleanedUp(dir)
    }

    func testStoppingDuringAnExtraLeavesNothingBehind() async throws {
        let (tools, dir, r) = try await workshop()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reached = expectation(description: "second extra")
        reached.assertForOverFulfill = false
        let run = Task {
            try await EncodePipeline(tools: tools, capabilities: .none).run(
                r, onStage: { stage, _ in if stage == .encodingExtra(2, of: 2) { reached.fulfill() } }, onLog: { _ in })
        }
        await fulfillment(of: [reached], timeout: 300)
        run.cancel()
        do {
            _ = try await run.value
            XCTFail("finished after being stopped")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        try assertCleanedUp(dir)
    }

    // MARK: Command line

    func testExtraArgumentSplitsAtTheFile() {
        let files: Set = ["/a/trailer.mov", "/a/x=y.mov"]
        func split(_ s: String) -> [String?]? {
            HeadlessCLI.extraFile(s, isFile: files.contains).map { [$0.0.path, $0.1] }
        }
        XCTAssertEqual(split("/a/trailer.mov"), ["/a/trailer.mov", nil])
        XCTAssertEqual(split("/a/trailer.mov=Cast = Crew"), ["/a/trailer.mov", "Cast = Crew"])
        XCTAssertEqual(split("/a/x=y.mov"), ["/a/x=y.mov", nil])
        XCTAssertEqual(split("/a/x=y.mov=Both"), ["/a/x=y.mov", "Both"])
        XCTAssertNil(split("/a/missing.mov=Name"))
    }

    func testTemplateFileOnlyChangesWhatItMentions() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("template-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"style":"poster","background":{"filmClip":{"start":12}},"look":{"accent":255}}"#.utf8).write(to: file)
        let base = MenuTemplate.suggested(forFilm: URL(fileURLWithPath: "/a/Night Ferry.mov"), duration: 600)
        let t = try HeadlessCLI.template(fromFile: file, over: base)
        XCTAssertEqual(t.title, "Night Ferry")
        XCTAssertEqual(t.style, .poster)
        XCTAssertEqual(t.background, .filmClip(start: 12))
        XCTAssertEqual(t.look.accent, 255)
        XCTAssertEqual(t.look.shade, 1)
    }

    func testChaptersFileNeedsOnlyTimes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("chapters-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"[{"time":0},{"time":61.5,"name":"Crossing","frame":70}]"#.utf8).write(to: file)
        XCTAssertEqual(try HeadlessCLI.chapters(fromFile: file, info: info()),
                       [DiscChapter(time: 0), DiscChapter(time: 61.5, name: "Crossing", frame: 70)])
    }
}
