import XCTest
@testable import Lacquer

/// `lacquer COMMAND`, with a stand-in burner and files in a temporary folder.
final class CommandLineTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    // MARK: - Helpers

    private struct Ran {
        var code: Int32
        var out: String
        var err: String
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any] ?? [:] }
        var message: String? { (json["error"] as? [String: Any])?["message"] as? String }
    }

    /// Every file it could touch is in the temporary folder.
    private func run(_ arguments: String..., burner: SampleBurnEngine? = nil) async -> Ran { await run(arguments, burner: burner) }

    private func run(_ arguments: [String], burner: SampleBurnEngine? = nil) async -> Ran {
        let out = Locked(""), err = Locked("")
        var tool = CommandLineTool(out: { _ = out.swap(out.current + $0 + "\n") }, err: { _ = err.swap(err.current + $0 + "\n") },
                                   designsFile: dir.appendingPathComponent("designs.json"), queueFile: dir.appendingPathComponent("queue.json"))
        tool.makeBurnEngine = { burner ?? SampleBurnEngine(drives: []) }
        let code = await tool.run(arguments)
        return Ran(code: code, out: out.current, err: err.current)
    }

    private func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    private func makeDisc(_ name: String = "Film_BluRay") throws -> URL {
        let disc = dir.appendingPathComponent(name)
        for folder in ["STREAM", "CLIPINF", "PLAYLIST"] {
            try FileManager.default.createDirectory(at: disc.appendingPathComponent("BDMV/\(folder)"), withIntermediateDirectories: true)
        }
        for file in ["index.bdmv", "MovieObject.bdmv"] { try Data("INDX0200".utf8).write(to: disc.appendingPathComponent("BDMV/\(file)")) }
        try Data(count: 192 * 1000).write(to: disc.appendingPathComponent("BDMV/STREAM/00000.m2ts"))
        var clip = Data("HDMV0200".utf8) + Data(count: 92)
        clip.replaceSubrange(56..<60, with: [0, 0, 0x03, 0xE8])
        try clip.write(to: disc.appendingPathComponent("BDMV/CLIPINF/00000.clpi"))
        // One item that plays clip 00000, and no chapter marks.
        var list = Data("MPLS0200".utf8) + Data([0, 0, 0, 40, 0, 0, 0, 61]) + Data(count: 24)
        list += Data([0, 0, 0, 17, 0, 0, 0, 1, 0, 0, 0, 9]) + Data("00000M2TS".utf8) + Data([0, 0, 0, 2, 0, 0])
        try list.write(to: disc.appendingPathComponent("BDMV/PLAYLIST/00000.mpls"))
        return disc
    }

    private func makeImage() throws -> String {
        try UDFImageWriter.writeImage(of: makeDisc(), to: dir.appendingPathComponent("Film.iso"), label: "FILM")
        return path("Film.iso")
    }

    private func wait(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("timed out: \(what)")
    }

    // MARK: - The table

    func testTheListForScriptsHasEverything() async throws {
        let list = await run("commands", "--json")
        XCTAssertEqual(list.code, 0)
        let commands = try XCTUnwrap(list.json["commands"] as? [[String: Any]])
        XCTAssertEqual(commands.compactMap { $0["name"] as? String }, CLICommand.all.map(\.name))
        XCTAssertEqual((list.json["exitCodes"] as? [[String: Any]])?.compactMap { $0["code"] as? Int }, [0, 1, 2, 3, 4, 130])
        let help = await run("--help", "--json")
        XCTAssertEqual(help.out, list.out)
        for command in CLICommand.all {
            let words = command.name.split(separator: " ").map(String.init)
            let help = await run(words + ["--help"])
            XCTAssertEqual(help.code, 0, command.name)
            for option in command.options { XCTAssertTrue(help.out.contains(option.name), "\(command.name) \(option.name)") }
            XCTAssertEqual(Set(command.options.map(\.name)).count, command.options.count, command.name)
        }
    }

    /// Every example in the help is a command line that parses.
    func testTheExamplesAreRight() throws {
        for example in CLICommand.all.flatMap(\.examples) {
            let line = example.components(separatedBy: " > ")[0]
            var words: [String] = []
            for (i, part) in line.components(separatedBy: "\"").enumerated() {
                words += i % 2 == 1 ? [part] : part.split(separator: " ").map(String.init)
            }
            XCTAssertEqual(words.removeFirst(), "lacquer")
            let (command, rest) = try XCTUnwrap(CLIInvocation.command(in: words), example)
            XCTAssertNoThrow(try CLIInvocation(command, rest), example)
        }
    }

    func testWrongCommandLines() async {
        for line in [["nope"], ["menu"], ["menu", "nope"], ["probe"], ["probe", "a", "b"], ["plan", "a.mov", "--nope"], ["plan", "a.mov", "--disc"],
                     ["plan", "a.mov", "--disc", "--json"], ["plan", "a.mov", "--one-pass=yes"], ["plan", "a.mov", "--disc", "bd25", "--disc", "bd50"],
                     ["plan"], ["make", "a.mov", "b.mov", "--srt", "a.srt"], []] {
            let ran = await run(line)
            XCTAssertEqual(ran.code, 2, "\(line)")
            XCTAssertTrue(ran.err.hasPrefix("error: "), "\(line)")
            XCTAssertEqual(ran.out.isEmpty, !line.contains("--json"), "\(line)")
        }
    }

    func testAnErrorIsJSONToo() async {
        let ran = await run("probe", path("gone.mov"), "--json")
        XCTAssertEqual(ran.code, 1)
        XCTAssertEqual(ran.json["ok"] as? Bool, false)
        XCTAssertEqual((ran.json["error"] as? [String: Any])?["name"] as? String, "failed")
        XCTAssertTrue(ran.message?.contains("gone.mov") == true, ran.out)
        let first = await run("--json", "version")
        XCTAssertEqual(first.json["ok"] as? Bool, true)
    }

    // MARK: - Discs

    func testEachDiscInAListTakesTheSharedOptionsItDoesNotSet() throws {
        let make = try XCTUnwrap(CLICommand.all.first { $0.name == "make" })
        let shared = try CLIInvocation(make, ["--mode", "iso", "--chapters", "10", "--menu", "poster", "--one-pass", "--extra", "A.mov", "--discs", "[]"])
        let own = try CommandLineTool.call(["input": "B.mov", "chapters-file": [["time": 5]], "menu-template": ["style": "sidebar"], "audio": 2,
                                            "one-pass": false, "extra": ["C.mov=C", ["path": "D.mov", "frame": 3]]], over: shared)
        XCTAssertEqual(own.files, ["B.mov"])
        XCTAssertEqual(own.value("--mode"), "iso")
        XCTAssertNil(own.value("--chapters"))
        XCTAssertEqual(own.value("--chapters-file"), #"[{"time":5}]"#)
        XCTAssertNil(own.value("--menu"))
        XCTAssertEqual(own.value("--menu-template"), #"{"style":"sidebar"}"#)
        XCTAssertEqual(own.value("--audio"), "2")
        XCTAssertFalse(own.has("--one-pass"))
        XCTAssertEqual(own.values["--extra"]?.first, "C.mov=C")
        XCTAssertEqual(own.values["--extra"]?.count, 2)
        for wrong in [["mode": "iso"], ["input": "B.mov", "nope": "x"], ["input": "B.mov", "one-pass": "yes"], ["input": "B.mov", "discs": "[]"], ["input": "B.mov", "mode": true]] as [[String: Any]] {
            XCTAssertThrowsError(try CommandLineTool.call(wrong, over: shared), "\(wrong)")
        }
    }

    func testAMistypedMenuKeyIsCaught() throws {
        let read = try CommandLineTool.json(MenuTemplate.suggested(forFilm: URL(fileURLWithPath: "/Film.mov"), duration: 100))
        XCTAssertNil(CommandLineTool.unknownKey(read, in: read))
        XCTAssertEqual(CommandLineTool.unknownKey(["titel": "x"], in: read), "titel")
        XCTAssertEqual(CommandLineTool.unknownKey(["look": ["shaed": 1]], in: read), "look.shaed")
    }

    /// What's planned here is what the app plans for the same disc.
    func testPlansAsTheAppDoes() async throws {
        guard let tools = try? ToolLocator.locate() else { throw XCTSkip("needs the bundled tools") }
        let film = dir.appendingPathComponent("Film.mov")
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=25:d=20",
                                                              "-f", "lavfi", "-i", "sine=d=20", "-c:v", "libx264", "-preset", "ultrafast", "-c:a", "ac3", film.path])
        let ran = await run("plan", film.path, "--mode", "iso", "--menu", "sidebar", "--extra", film.path + "=Again", "--chapters", "0:05", "--standard", "1080p24", "--json")
        XCTAssertEqual(ran.code, 0, ran.err)
        let disc = try XCTUnwrap((ran.json["discs"] as? [[String: Any]])?.first)

        let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(film)
        var job = EncodeJob(inputURL: film, mediaInfo: info), settings = EncodeSettings()
        settings.outputMode = .iso
        job.standardOverride = .p1080_24
        job.chapters = DiscChapter.normalized([DiscChapter(time: 5)], duration: info.pictureDuration)
        job.menu = .suggested(forFilm: film, duration: info.pictureDuration)
        job.menu?.style = .sidebar
        job.extras = [DiscExtra(url: film, mediaInfo: info, name: "Again")]
        let plan = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: await ToolLocator.capabilities(ffmpeg: tools.ffmpeg))
        XCTAssertEqual((disc["bytes"] as? [String: Any])?["total"] as? Int64, plan.estimatedBytes)
        XCTAssertEqual(disc["videoKbps"] as? Int, plan.videoBitrate / 1000)
        XCTAssertEqual((disc["warnings"] as? [[String: Any]])?.compactMap { $0["text"] as? String }, plan.warnings.map(\.text))
        XCTAssertEqual((disc["warnings"] as? [[String: Any]])?.compactMap { $0["options"] as? [String] }.joined().contains("--standard 1080i25"), true)
        XCTAssertEqual((disc["chapters"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Film.mov"])
    }

    // MARK: - The app's own files

    func testReadsTheQueueAndLeavesItAlone() async throws {
        let info = MediaInfo(duration: 100, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24, audioStreams: [], sourceIsInterlaced: false)
        var job = EncodeJob(inputURL: dir.appendingPathComponent("Film.mov"), mediaInfo: info)
        job.menu = .suggested(forFilm: job.inputURL, duration: 100)
        job.menu?.title = "Night Ferry"
        job.chapters = [DiscChapter(time: 0, name: "Start"), DiscChapter(time: 50, name: "Middle", frame: 51)]
        job.extras = [DiscExtra(url: dir.appendingPathComponent("T.mov"), mediaInfo: info, name: "Trailer", frame: 4)]
        job.standardOverride = .p1080_24
        let queue = dir.appendingPathComponent("queue.json")
        var entries = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([SavedJob(job)])) as? [Any])
        entries.append(["what": "is this"])
        try JSONSerialization.data(withJSONObject: entries).write(to: queue)
        let before = try Data(contentsOf: queue)

        let ran = await run("queue", "--json")
        XCTAssertEqual(ran.code, 0, ran.err)
        XCTAssertEqual(ran.json["unreadable"] as? Int, 1)
        let disc = try XCTUnwrap((ran.json["discs"] as? [[String: Any]])?.first)
        // It goes straight back in through --discs.
        let make = try XCTUnwrap(CLICommand.all.first { $0.name == "make" })
        let call = try CommandLineTool.call(disc, over: try CLIInvocation(make, []))
        XCTAssertEqual(call.files, [job.inputURL.path])
        XCTAssertEqual(call.value("--standard"), "1080p24")
        XCTAssertEqual(try CommandLineTool.chapters(call, info).chapters.map(\.name), ["Start", "Middle"])
        XCTAssertEqual(try HeadlessCLI.template(from: Data(XCTUnwrap(call.value("--menu-template")).utf8), over: .suggested(forFilm: job.inputURL, duration: 9)), job.menu)
        XCTAssertTrue(call.values["--extra"]?.first?.contains("Trailer") == true)
        XCTAssertEqual(try Data(contentsOf: queue), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["queue.json"])
    }

    // MARK: - Images

    func testImagesAndChecks() async throws {
        let disc = try makeDisc()
        var ran = await run("image", disc.path, "--output", path("Out.iso"), "--json")
        XCTAssertEqual(ran.code, 0, ran.err)
        let made = try Data(contentsOf: dir.appendingPathComponent("Out.iso"))
        ran = await run("image", disc.path, "--output", path("Out.iso"), "--json")
        XCTAssertEqual(ran.code, 4)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("Out.iso")), made)
        ran = await run("image", disc.path, "--output", path("Out.iso"), "--force")
        XCTAssertEqual(ran.code, 0, ran.err)
        ran = await run("image", disc.path, "--output", path("Film_BluRay/Inside.iso"))
        XCTAssertEqual(ran.code, 2)
        ran = await run("image", disc.path)
        XCTAssertEqual(ran.code, 2)

        for good in [disc.path, path("Out.iso")] {
            ran = await run("check", good, "--json")
            XCTAssertEqual(ran.code, 0, ran.out)
            XCTAssertEqual(ran.json["whole"] as? Bool, true)
        }
        let playlist = disc.appendingPathComponent("BDMV/PLAYLIST/00000.mpls"), list = try Data(contentsOf: playlist)
        for (bad, why) in [(Data(), "empty"), (list.prefix(30), "cut short"), (list.dropLast(), "cut short at the end"), (Data(list.map { $0 == 0x30 ? 0x31 : $0 }), "another clip")] {
            try bad.write(to: playlist)
            ran = await run("check", disc.path)
            XCTAssertEqual(ran.code, 3, why)
        }
        try FileManager.default.removeItem(at: playlist)
        ran = await run("check", disc.path)
        XCTAssertEqual(ran.code, 3, "no playlist")
        try list.write(to: playlist)
        ran = await run("check", disc.path)
        XCTAssertEqual(ran.code, 0, ran.out)
        try Data(count: 192 * 999).write(to: disc.appendingPathComponent("BDMV/STREAM/00000.m2ts"))
        ran = await run("check", disc.path, "--json")
        XCTAssertEqual(ran.code, 3)
        XCTAssertEqual(ran.json["whole"] as? Bool, false)
        try FileManager.default.removeItem(at: disc.appendingPathComponent("BDMV/CLIPINF/00000.clpi"))
        ran = await run("check", disc.path)
        XCTAssertEqual(ran.code, 3)
        try made.prefix(made.count / 2 / 2048 * 2048).write(to: dir.appendingPathComponent("Half.iso"))
        ran = await run("check", path("Half.iso"), "--json")
        XCTAssertEqual(ran.code, 3)
    }

    func testSubtitlesAreNotWrittenOverThemselves() async throws {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nHello\n"
        try srt.write(toFile: path("a.srt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path("link.srt"), withDestinationPath: path("a.srt"))
        for output in ["a.srt", "link.srt"] {
            let ran = await run("subtitles", path("a.srt"), "--output", path(output), "--force")
            XCTAssertEqual(ran.code, 2, output)
        }
        XCTAssertEqual(try String(contentsOfFile: path("a.srt"), encoding: .utf8), srt)
        let ran = await run("subtitles", path("a.srt"), "--output", path("b.srt"), "--json")
        XCTAssertEqual(ran.json["cues"] as? Int, 1)
    }

    // MARK: - Burning, with a stand-in

    @MainActor private func used() -> DriveContents {
        .disc(BurnMedia(kind: .bdRE, isBlank: false, canBeOverwritten: true, bytes: 25_025_314_816))
    }

    @MainActor
    func testNothingIsBurnedWithoutYesAndABurner() async throws {
        let iso = try makeImage()
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        var ran = await run("burn", iso, "--burner", "sample", "--json", burner: engine)
        XCTAssertEqual(ran.code, 3)
        XCTAssertEqual(ran.json["written"] as? Bool, false)
        XCTAssertNotNil(ran.json["next"])
        // Even with only one connected, it asks which.
        ran = await run("burn", iso, "--yes", burner: engine)
        XCTAssertEqual(ran.code, 2)
        XCTAssertTrue(ran.err.contains("PIONEER"), ran.err)
        ran = await run("burn", iso, "--yes", "--burner", "Other", burner: engine)
        XCTAssertEqual(ran.code, 1)
        engine.drives.append(BurnDrive(id: "second", name: engine.drives[0].name))
        ran = await run("burn", iso, "--yes", "--burner", engine.drives[0].name, burner: engine)
        XCTAssertEqual(ran.code, 2)
        engine.inside = .empty
        ran = await run("burn", iso, "--yes", "--burner", "sample", burner: engine)
        XCTAssertEqual(ran.code, 3)
        // A yes to burning isn't a yes to erasing.
        engine.inside = used()
        ran = await run("burn", iso, "--yes", "--burner", "sample", burner: engine)
        XCTAssertEqual(ran.code, 3)
        XCTAssertTrue(ran.err.contains("--erase"), ran.err)
        ran = await run("burn", iso, "--erase", "--burner", "sample", burner: engine)
        XCTAssertEqual(ran.code, 3)
        XCTAssertTrue(ran.out.contains("erased"), ran.out)
        engine.inside = SampleBurnEngine.blank(bytes: 1000)
        ran = await run("burn", iso, "--yes", "--burner", "sample", burner: engine)
        XCTAssertEqual(ran.code, 3)
        XCTAssertTrue(engine.burns.isEmpty)
        XCTAssertEqual(engine.unmounts, 0)
    }

    @MainActor
    func testBurnsAndReadsBack() async throws {
        let iso = try makeImage()
        let engine = SampleBurnEngine(drives: [BurnDrive(id: "first", name: "First"), BurnDrive(id: "sample", name: "Second")], inside: used())
        let burn = Task { await run("burn", iso, "--burner", "second", "--yes", "--erase", "--json", burner: engine) }
        try await wait("burn") { engine.burns.count == 1 }
        XCTAssertEqual(engine.burns[0].drive, "sample")
        XCTAssertTrue(engine.burns[0].overwriting)
        XCTAssertTrue(engine.burns[0].checking)
        engine.burns[0].job.state = .done(checked: true)
        let ran = await burn.value
        XCTAssertEqual(ran.code, 0, ran.err)
        XCTAssertEqual(ran.json["burned"] as? Int, 1)
        XCTAssertEqual(ran.json["matched"] as? Int, 1)
        XCTAssertTrue(ran.err.contains("WARNING: everything on this disc is erased"), ran.err)
    }

    /// The yes to erasing was for the first disc, not for the next one in.
    @MainActor
    func testTheNextCopyWaitsForABlankDisc() async throws {
        let disc = try makeDisc()
        let engine = SampleBurnEngine(inside: used())
        let burn = Task { await run("burn", disc.path, "--burner", "sample", "--yes", "--erase", "--copies", "2", "--no-check", burner: engine) }
        try await wait("first") { engine.burns.count == 1 }
        XCTAssertFalse(engine.burns[0].checking)
        engine.burns[0].job.state = .done(checked: false)
        try await Task.sleep(nanoseconds: 600_000_000)
        engine.inside = .empty
        try await Task.sleep(nanoseconds: 600_000_000)
        engine.inside = used()
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(engine.burns.count, 1)
        engine.inside = SampleBurnEngine.blank()
        try await wait("second") { engine.burns.count == 2 }
        XCTAssertFalse(engine.burns[1].overwriting)
        engine.burns[1].job.state = .done(checked: false)
        let ran = await burn.value
        XCTAssertEqual(ran.code, 0, ran.err)
        XCTAssertTrue(ran.out.contains("2 discs burned."), ran.out)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Film_BluRay"], "the temporary image is gone")
    }

    @MainActor
    func testStoppingAndFailing() async throws {
        let iso = try makeImage()
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let burn = Task { await run("burn", iso, "--burner", "sample", "--yes", "--json", burner: engine) }
        try await wait("burn") { engine.burns.count == 1 }
        engine.burns[0].job.state = .running(BurnProgress(stage: .writing, fraction: 0.3))
        try await Task.sleep(nanoseconds: 600_000_000)
        burn.cancel()
        try await wait("abort") { engine.burns[0].job.aborts > 0 }
        engine.burns[0].job.state = .failed("aborted")
        var ran = await burn.value
        XCTAssertEqual(ran.code, 130)
        XCTAssertEqual(ran.json["partlyWritten"] as? Bool, true)

        // Stopped during the check, on a disc that had already read back wrong.
        let bad = Task { await run("burn", iso, "--burner", "sample", "--yes", "--json", burner: engine) }
        try await wait("second burn") { engine.burns.count == 2 }
        engine.burns[1].job.state = .running(BurnProgress(stage: .checking, fraction: 0.3))
        try await Task.sleep(nanoseconds: 600_000_000)
        bad.cancel()
        try await wait("second abort") { engine.burns[1].job.aborts > 0 }
        engine.burns[1].job.state = .failed(AppleBurnEngine.mismatch)
        ran = await bad.value
        XCTAssertEqual(ran.code, 1)
        XCTAssertEqual(ran.message, AppleBurnEngine.mismatch)

        engine.refusal = BurnError("The burner said no.")
        ran = await run("burn", iso, "--burner", "sample", "--yes", "--json", burner: engine)
        XCTAssertEqual(ran.code, 1)
        XCTAssertEqual(ran.message, "The burner said no.")
        XCTAssertEqual(ran.json["written"] as? Bool, false)
    }

    @MainActor
    func testListsBurners() async throws {
        var ran = await run("burners", "--json")
        XCTAssertEqual(ran.code, 0)
        XCTAssertEqual((ran.json["burners"] as? [Any])?.count, 0)
        ran = await run("burners", "--json", burner: SampleBurnEngine(inside: used()))
        let contents = try XCTUnwrap(((ran.json["burners"] as? [[String: Any]])?.first)?["contents"] as? [String: Any])
        XCTAssertEqual(contents["kind"] as? String, "BD-RE")
        XCTAssertEqual(contents["blank"] as? Bool, false)
        let engine = SampleBurnEngine()
        ran = await run("eject", "--burner", "sample", burner: engine)
        XCTAssertEqual(ran.code, 0)
        XCTAssertEqual(engine.ejects, 1)
        ran = await run("eject", burner: engine)
        XCTAssertEqual(ran.code, 2)
        XCTAssertEqual(engine.ejects, 1)
    }
}
