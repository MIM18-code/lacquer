import XCTest
@testable import Lacquer

/// Chapters, extras, saved designs, reading older queues, and undo.
final class DiscContentTests: XCTestCase {
    private func info(duration: Double = 600) -> MediaInfo {
        MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                  audioStreams: [AudioStreamInfo(ffmpegIndex: 1, codec: "pcm_s24le", channels: 2, layout: "stereo")],
                  sourceIsInterlaced: false)
    }
    private func film(_ name: String = "Night Ferry.mov", duration: Double = 600) -> EncodeJob {
        EncodeJob(inputURL: URL(fileURLWithPath: "/Films/\(name)"), mediaInfo: info(duration: duration))
    }
    private func extra(_ name: String, duration: Double) -> DiscExtra {
        DiscExtra(url: URL(fileURLWithPath: "/Films/\(name).mov"), mediaInfo: info(duration: duration))
    }

    // MARK: Chapters

    func testNormalizedChaptersStartAtZeroInOrderInsideTheFilm() {
        let list = [DiscChapter(time: 300, name: "Later"), DiscChapter(time: 90, name: "First"),
                    DiscChapter(time: 700, name: "Past the end"), DiscChapter(time: -4), DiscChapter(time: .nan),
                    DiscChapter(time: 300.2, name: "Too close", frame: 305)]
        let result = DiscChapter.normalized(list, duration: 600)
        XCTAssertEqual(result.map(\.time), [0, 90, 300])
        XCTAssertEqual(result.map(\.name), ["", "First", "Later"])
        XCTAssertEqual(result[2].frame, 305)
        XCTAssertEqual(DiscChapter.normalized([DiscChapter(time: 0.2, name: "Open")], duration: 60), [DiscChapter(time: 0, name: "Open")])
        XCTAssertEqual(DiscChapter.normalized([], duration: 60), [])
    }

    func testOwnChaptersWinOverTheSettingAndKeepTheirNamesOnFrameStarts() {
        var job = film()
        var settings = EncodeSettings()
        settings.chapters.mode = .auto5
        XCTAssertEqual(job.resolvedChapters(with: settings).map(\.time), [0, 300])
        job.chapters = [DiscChapter(time: 0, name: "Arrival"), DiscChapter(time: 100.01, name: "Crossing", frame: 120)]
        let plan = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none)
        XCTAssertEqual(plan.chapters.map(\.name), ["Arrival", "Crossing"])
        XCTAssertEqual(plan.chapters[1].time * 24, (plan.chapters[1].time * 24).rounded(), accuracy: 1e-6)
        XCTAssertEqual(plan.chapters[1].frame, 120)
    }

    func testAShorterRecutLeavesOutChaptersPastItsEnd() {
        var job = film(duration: 200)
        job.chapters = [DiscChapter(time: 0), DiscChapter(time: 150), DiscChapter(time: 400)]
        XCTAssertEqual(job.resolvedChapters(with: EncodeSettings()).map(\.time), [0, 150])
    }

    // MARK: Older queues

    func testMenuSavedByAnOlderVersionStillReads() throws {
        let old = """
        {"title":"Night Ferry","subtitle":"2026","background":{"filmFrame":{"seconds":1533}},"style":"titleCard",
         "includeScenes":true,"includeSubtitles":false,"scenePages":{"columns":2,"rows":2,"showTimes":false},
         "sceneNames":["Harbor","","Storm"]}
        """
        let t = try JSONDecoder().decode(MenuTemplate.self, from: Data(old.utf8))
        XCTAssertEqual(t.style, .titleCard)
        XCTAssertFalse(t.includeSubtitles)
        XCTAssertEqual(t.scenePages.columns, 2)
        XCTAssertEqual(t.look, MenuLook())
        XCTAssertEqual(t.music, .none)
        XCTAssertTrue(t.includeExtras)

        var job = film(duration: 1000)
        job.menu = t
        XCTAssertEqual(job.resolvedChapters(with: EncodeSettings()).map(\.name), ["Harbor", "", "Storm", ""])
    }

    func testSavedJobWithoutChaptersOrExtrasStillReads() throws {
        let old = """
        [{"inputPath":"/Films/A.mov","audioSource":{"stream":{"_0":1}},"subtitleLanguageCode":"eng","status":"pending"}]
        """
        let saved = try JSONDecoder().decode([SavedJob].self, from: Data(old.utf8))
        XCTAssertNil(saved[0].chapters)
        XCTAssertNil(saved[0].extras)
    }

    func testChaptersAndExtrasAreSaved() throws {
        var job = film()
        job.chapters = [DiscChapter(time: 0, name: "Arrival"), DiscChapter(time: 60, frame: 66)]
        job.extras = [extra("Trailer", duration: 90)]
        let saved = try XCTUnwrap(SavedJob(job))
        let back = try JSONDecoder().decode(SavedJob.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back, saved)
        XCTAssertEqual(back.extras?.first?.name, "Trailer")
        var restored = film()
        back.apply(to: &restored)
        XCTAssertEqual(restored.chapters, job.chapters)
    }

    // MARK: Plan

    func testExtrasShareTheDiscAndNeedAMenu() {
        var job = film(duration: 7200)
        let alone = EncodePlan.make(EncodeRequest(job: job, settings: EncodeSettings()), capabilities: .none)
        job.extras = [extra("Making Of", duration: 3600)]
        let unreachable = EncodePlan.make(EncodeRequest(job: job, settings: EncodeSettings()), capabilities: .none)
        XCTAssertEqual(unreachable.videoBitrate, alone.videoBitrate)
        XCTAssertEqual(unreachable.extrasBytes, 0)
        XCTAssertTrue(unreachable.warnings.contains { $0.level == .caution && $0.text.contains("menu") })

        job.menu = MenuTemplate()
        let plan = EncodePlan.make(EncodeRequest(job: job, settings: EncodeSettings()), capabilities: .none)
        XCTAssertLessThan(plan.videoBitrate, alone.videoBitrate)
        XCTAssertEqual(Double(plan.extrasBytes) / Double(plan.filmBytes), 0.5, accuracy: 0.001)
        XCTAssertEqual(plan.estimatedBytes, plan.filmBytes + plan.extrasBytes + plan.menuBytes)
        XCTAssertLessThan(plan.estimatedBytes, DiscSize.bd25.capacityBytes)

        var m2ts = EncodeSettings()
        m2ts.outputMode = .m2tsOnly
        let file = EncodePlan.make(EncodeRequest(job: job, settings: m2ts), capabilities: .none)
        XCTAssertEqual(file.extrasBytes, 0)
        XCTAssertEqual(file.menuBytes, 0)
    }

    func testAMovingMenuTakesRoomFromTheFilm() {
        var job = film(duration: 7200)
        job.menu = MenuTemplate()
        let still = EncodePlan.make(EncodeRequest(job: job, settings: EncodeSettings()), capabilities: .none)
        job.menu?.background = .filmClip(start: 60)
        job.menu?.loopSeconds = 60
        let moving = EncodePlan.make(EncodeRequest(job: job, settings: EncodeSettings()), capabilities: .none)
        XCTAssertGreaterThan(moving.menuBytes, still.menuBytes)
        XCTAssertLessThanOrEqual(moving.videoBitrate, still.videoBitrate)
    }

    // MARK: Titles, labels, designs

    func testTitleGuessDropsExportWordsButKeepsRealTitles() {
        func guess(_ name: String) -> String { MenuTemplate.titleGuess(for: URL(fileURLWithPath: "/a/\(name)")) }
        XCTAssertEqual(guess("Night_Ferry FINAL v12_ProRes.mov"), "Night Ferry")
        XCTAssertEqual(guess("Night Ferry 1080p 23.976fps.mov"), "Night Ferry")
        XCTAssertEqual(guess("Grand Master.mov"), "Grand Master")
        XCTAssertEqual(guess("Grand Master v3.mov"), "Grand")   // the word before a version is an export word
        XCTAssertEqual(guess("The Final.mov"), "The Final")
        XCTAssertEqual(guess("NIGHT FERRY FINAL.mov"), "NIGHT FERRY FINAL")
        XCTAssertEqual(guess("1917.mov"), "1917")
        XCTAssertEqual(guess("Behind the Scenes.mp4"), "Behind the Scenes")
    }

    func testLabelsFollowTheLanguageUntilReworded() {
        var labels = MenuLabels()
        XCTAssertEqual(labels.text(.play), "Play")
        labels.language = .french
        XCTAssertEqual(labels.text(.play), "Lecture")
        labels.set("Watch", for: .play)
        XCTAssertEqual(labels.text(.play), "Watch")
        labels.set("  ", for: .play)
        XCTAssertEqual(labels.text(.play), "Lecture")
        for language in MenuLabels.Language.allCases {
            for key in MenuLabels.Key.allCases { XCTAssertFalse(language.word(key).isEmpty) }
        }
    }

    @MainActor
    func testDesignCarriesTheLookNotTheFilm() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-designs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("menu-designs.json")
        let library = MenuDesignLibrary(file: file)
        var source = MenuTemplate()
        source.title = "Night Ferry"
        source.style = .marquee
        source.look.accent = 0x33AAFF
        source.look.titleArt = "/art/night-ferry.png"
        source.placement.buttonsY = -40
        let design = try library.save(source, as: "House Style")
        XCTAssertNil(design.look.titleArt)

        var other = MenuTemplate()
        other.title = "Teaser"
        other.background = .imageFile(path: "/art/teaser.jpg")
        let result = design.applied(to: other)
        XCTAssertEqual(result.title, "Teaser")
        XCTAssertEqual(result.background, other.background)
        XCTAssertEqual(result.style, .marquee)
        XCTAssertEqual(result.look.accent, 0x33AAFF)
        XCTAssertEqual(result.placement.buttonsY, -40)

        // The same name replaces; a new launch reads it back.
        source.style = .poster
        try library.save(source, as: "house style")
        XCTAssertEqual(library.designs.count, 1)
        XCTAssertEqual(MenuDesignLibrary(file: file).designs, library.designs)
        try library.delete(library.designs[0].id)
        XCTAssertTrue(MenuDesignLibrary(file: file).designs.isEmpty)
    }

    @MainActor
    func testAnUnreadableDesignsFileIsKeptWhenSaving() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-designs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("menu-designs.json")
        try Data("not json".utf8).write(to: file)
        let library = MenuDesignLibrary(file: file)
        try library.save(MenuTemplate(), as: "New")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("menu-designs.unreadable.json"), encoding: .utf8), "not json")
        XCTAssertEqual(MenuDesignLibrary(file: file).designs.map(\.name), ["New"])
    }

    // MARK: Undo

    @MainActor
    private func coordinator(_ jobs: [EncodeJob]) throws -> EncodeCoordinator {
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let c = EncodeCoordinator(defaults: defaults, discoversTools: false)
        c.jobs = jobs
        c.selectedJobID = jobs.first?.id
        return c
    }

    @MainActor
    func testUndoAndRedoWalkBackThroughEdits() throws {
        let c = try coordinator([film()])
        let id = c.jobs[0].id
        var menu = MenuTemplate()
        c.setMenu(menu, for: id, action: "Add Menu")
        menu.style = .poster
        c.setMenu(menu, for: id, action: "Change Style")
        c.setChapters([DiscChapter(time: 60, name: "Harbor")], for: id)
        XCTAssertEqual(c.undoStack.map(\.name), ["Add Menu", "Change Style", "Change Chapters"])
        c.undo()
        XCTAssertNil(c.jobs[0].chapters)
        c.undo()
        XCTAssertEqual(c.jobs[0].menu?.style, .fullFrame)
        c.redo()
        XCTAssertEqual(c.jobs[0].menu?.style, .poster)
        c.undo(); c.undo()
        XCTAssertNil(c.jobs[0].menu)
        XCTAssertFalse(c.canUndo)
        c.setSubtitleLanguage("fre", for: id)
        XCTAssertFalse(c.canRedo)   // a new edit drops what could be redone
    }

    @MainActor
    func testTypingUndoesAsOneStepAndPausesSplitIt() throws {
        let c = try coordinator([film()])
        let id = c.jobs[0].id
        var clock = Date(timeIntervalSince1970: 1000)
        c.now = { clock }
        var menu = MenuTemplate()
        c.setMenu(menu, for: id)
        for text in ["N", "Ni", "Nig"] {
            menu.title = text
            clock += 0.3
            c.setMenu(menu, for: id, action: "Edit Title", merging: "title")
        }
        clock += 5
        menu.title = "Night"
        c.setMenu(menu, for: id, action: "Edit Title", merging: "title")
        XCTAssertEqual(c.undoStack.count, 3)
        c.undo()
        XCTAssertEqual(c.jobs[0].menu?.title, "Nig")
        c.undo()
        XCTAssertEqual(c.jobs[0].menu?.title, "")
    }

    @MainActor
    func testRunningAndRemovedDiscsCantBeUndone() throws {
        let c = try coordinator([film("A.mov"), film("B.mov")])
        let (a, b) = (c.jobs[0].id, c.jobs[1].id)
        c.setMenu(MenuTemplate(), for: a)
        c.jobs[0].status = .running
        XCTAssertFalse(c.canUndo)
        c.undo()
        XCTAssertNotNil(c.jobs[0].menu)
        c.setMenu(nil, for: a)
        XCTAssertNotNil(c.jobs[0].menu)
        c.setMenu(MenuTemplate(), for: b)
        c.removeJob(c.jobs[1])
        XCTAssertTrue(c.undoStack.allSatisfy { $0.jobID == a })
    }

    // MARK: List

    @MainActor
    func testRemovingTheSelectedDiscSelectsItsNeighbour() throws {
        let c = try coordinator([film("A.mov"), film("B.mov"), film("C.mov")])
        c.selectedJobID = c.jobs[1].id
        c.removeJob(c.jobs[1])
        XCTAssertEqual(c.selectedJobID, c.jobs[1].id)
        c.removeJob(c.jobs[1])
        XCTAssertEqual(c.selectedJobID, c.jobs[0].id)
        c.removeJob(c.jobs[0])
        XCTAssertNil(c.selectedJobID)
    }

    @MainActor
    func testMovingDiscsReordersTheQueue() throws {
        let c = try coordinator(["A", "B", "C", "D"].map { film("\($0).mov") })
        func names() -> String { c.jobs.map { $0.inputURL.deletingPathExtension().lastPathComponent }.joined() }
        c.moveJobs(fromOffsets: [0], toOffset: 3)
        XCTAssertEqual(names(), "BCAD")
        c.moveJobs(fromOffsets: [3], toOffset: 0)
        XCTAssertEqual(names(), "DBCA")
        c.moveJobs(fromOffsets: [0, 2], toOffset: 4)
        XCTAssertEqual(names(), "BADC")
    }
}
