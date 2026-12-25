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

    @MainActor
    func testEveryChapterTheListTakesReachesTheDisc() throws {
        for rate in [24_000 / 1001.0, 24, 25, 30_000 / 1001.0, 50, 60_000 / 1001.0] {
            for duration in [60.0, 60.02, 59.96, 61.37] {
                var job = film()
                job.mediaInfo.duration = duration
                job.mediaInfo.frameRate = rate
                let c = try coordinator([job])
                let marks = ChapterMarks(job.mediaInfo)
                // As late as a mark can be dragged, and as late as one can be typed.
                let list = marks.dragged(1, to: 1000, in: [DiscChapter(time: 0), DiscChapter(time: 30)])
                c.setChapters(list, for: job.id)
                XCTAssertEqual(c.chapters(for: c.jobs[0]), list, "\(rate) \(duration)")
                XCTAssertEqual(c.plan(for: c.jobs[0]).chapters.count, 2, "\(rate) \(duration)")
                for frame in Int(duration * rate) - 40...Int(duration * rate) {
                    guard let typed = try? marks.setting(1, toFrame: frame, in: list) else { continue }
                    c.setChapters(typed.list, for: job.id)
                    XCTAssertEqual(c.chapters(for: c.jobs[0]), typed.list, "\(rate) \(duration) \(frame)")
                    XCTAssertEqual(c.plan(for: c.jobs[0]).chapters.count, 2, "\(rate) \(duration) \(frame)")
                }
                // And as close to another as one can be typed.
                for frame in Int(30 * rate) - 40...Int(30 * rate) + 40 {
                    guard let added = try? marks.adding(at: marks.timecode.seconds(ofFrame: frame), to: [DiscChapter(time: 0), DiscChapter(time: marks.timecode.snapped(30))])
                    else { continue }
                    c.setChapters(added.list, for: job.id)
                    XCTAssertEqual(c.chapters(for: c.jobs[0]).count, added.list.count, "\(rate) \(frame)")
                }
            }
        }
    }

    func testAnEveryDiscTimeTooNearTheEndShowsNowhere() {
        let job = film(duration: 60)
        var settings = EncodeSettings()
        settings.chapters.mode = .custom
        settings.chapters.customText = "0:00.2, 0:30, 0:59.8"
        XCTAssertEqual(job.resolvedChapters(with: settings).map(\.time), [0, 30])
        XCTAssertEqual(EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none).chapterTimes, [0, 30])
    }

    func testAChapterLeftOffTheDiscIsMentioned() throws {
        // The master was exported again, shorter.
        var job = film(duration: 200)
        job.chapters = [DiscChapter(time: 0), DiscChapter(time: 150), DiscChapter(time: 199.8), DiscChapter(time: 400)]
        var settings = EncodeSettings()
        func warning() -> PlanWarning? {
            EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: .none).warnings.first { $0.short == "Chapters left off" }
        }
        XCTAssertEqual(warning()?.level, .caution)
        XCTAssertEqual(warning()?.text, "2 chapters fall in the last half second of the film or after it, so they're left off.")
        job.chapters?.removeLast()
        XCTAssertEqual(warning()?.text, "1 chapter falls in the last half second of the film or after it, so it's left off.")
        settings.outputMode = .m2tsOnly   // holds none at all, and says that
        XCTAssertNil(warning())
        settings.outputMode = .iso
        job.chapters?.removeLast()
        XCTAssertNil(warning())
    }

    // MARK: Older queues

    /// The queue 0.3.0 writes for a film whose scenes were named.
    private let queueFrom030 = """
        [{"inputPath":"/Films/Night Ferry.mov","audioSource":{"stream":{"_0":1}},"subtitleLanguageCode":"eng","status":"pending",
          "menu":{"title":"Night Ferry","subtitle":"","background":{"filmFrame":{"seconds":250}},"style":"titleCard",
                  "includeScenes":true,"includeSubtitles":true,"scenePages":{"columns":3,"rows":2,"showTimes":true},
                  "sceneNames":["Harbor","","Storm"]}}]
        """

    @MainActor
    func testSceneNamesFrom030BelongToTheChaptersOnceEdited() throws {
        var job = film(duration: 1300)   // 0:00, 5:00, 10:00, 15:00, 20:00
        try JSONDecoder().decode([SavedJob].self, from: Data(queueFrom030.utf8))[0].apply(to: &job)
        let c = try coordinator([job])
        /// What the menu's scene buttons say.
        func tiles() -> [String] {
            let content = c.menuContent(for: c.jobs[0])
            return content.chapters.indices.map { c.jobs[0].menu!.sceneName($0, in: content.chapters) }
        }
        func names() -> [String] { c.chapters(for: c.jobs[0]).map(\.name) }
        XCTAssertEqual(names(), ["Harbor", "", "Storm", "", ""])
        XCTAssertEqual(tiles(), ["Harbor", "Scene 2", "Storm", "Scene 4", "Scene 5"])
        XCTAssertEqual(c.plan(for: c.jobs[0]).chapters.map(\.name), names())

        // A name taken off, and a chapter put in before the last named one.
        var list = c.chapters(for: c.jobs[0])
        list[0].name = ""
        list.insert(DiscChapter(time: 450), at: 2)
        c.setChapters(list, for: job.id)
        XCTAssertEqual(names(), ["", "", "", "Storm", "", ""])
        XCTAssertEqual(tiles(), ["Scene 1", "Scene 2", "Scene 3", "Storm", "Scene 5", "Scene 6"])

        // A list with no names in it, as Fill makes.
        c.setChapters([DiscChapter(time: 0), DiscChapter(time: 600)], for: job.id)
        XCTAssertEqual(tiles(), ["Scene 1", "Scene 2"])
    }

    func testSceneNamesInAMenuFileNameTheChaptersTheSettingMakes() throws {
        // --menu-template on the command line, where no disc has filled the names in.
        var request = EncodeRequest(input: URL(fileURLWithPath: "/a.mov"), info: info(duration: 1000), settings: EncodeSettings(),
                                    standard: .p1080_24, audio: .stream(1))
        request.menuTemplate = MenuTemplate()
        request.menuTemplate?.sceneNames = ["Harbor", "", "Storm"]
        XCTAssertEqual(EncodePlan.make(request, capabilities: .none).chapters.map(\.name), ["Harbor", "", "Storm", ""])
    }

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

    @MainActor
    func testSettingsEveryDiscSharesUndoToo() throws {
        let c = try coordinator([film()])
        let id = c.jobs[0].id
        c.setSubtitleLanguage("fre", for: id)
        c.tab = .menu
        c.editSettings("Change Size") { $0.discSize = .bd50 }
        c.editSettings("Change Size") { $0.discSize = .bd50 }   // no change, no step
        c.editSettings("Change Output") { $0.outputMode = .iso }
        XCTAssertEqual(c.undoStack.map(\.name), ["Change Subtitle Language", "Change Size", "Change Output"])

        c.undo()
        XCTAssertEqual(c.settings.outputMode, .bdmvFolder)
        XCTAssertEqual(c.settings.discSize, .bd50)
        XCTAssertEqual(c.tab, .disc)   // where that setting is
        c.undo()
        XCTAssertEqual(c.settings.discSize, .bd25)
        XCTAssertEqual(EncodeSettings.load(from: c.defaults), c.settings)
        c.undo()
        XCTAssertEqual(c.jobs[0].subtitleLanguageCode, "eng")
        c.redo(); c.redo(); c.redo()
        XCTAssertEqual(c.settings.discSize, .bd50)
        XCTAssertEqual(c.settings.outputMode, .iso)
        XCTAssertEqual(EncodeSettings.load(from: c.defaults), c.settings)
        XCTAssertFalse(c.canRedo)
    }

    @MainActor
    func testTypingAnEveryDiscSettingUndoesAsOneStep() throws {
        let c = try coordinator([film(), film("B.mov")])
        var clock = Date(timeIntervalSince1970: 1000)
        c.now = { clock }
        func type(_ text: String) {
            clock += 0.3
            c.editSettings("Change Chapter Times", merging: "chapter-times") { $0.chapters.customText = text }
        }
        ["5", "5:", "5:0", "5:00"].forEach(type)
        XCTAssertEqual(c.undoStack.count, 1)
        c.undo()
        XCTAssertEqual(c.settings.chapters.customText, "")
        c.redo()
        XCTAssertEqual(c.settings.chapters.customText, "5:00")
        type("5:00,")   // typing after a redo starts a new step
        XCTAssertEqual(c.undoStack.count, 2)
        clock += 5
        type("5:00, 9")
        XCTAssertEqual(c.undoStack.count, 3)
        // A change to a disc in between keeps the steps apart.
        c.setSubtitleLanguage("fre", for: c.jobs[0].id)
        type("5:00, 9:")
        XCTAssertEqual(c.undoStack.count, 5)
        // Typed and deleted again: nothing to undo.
        type("5:00, 9:0"); type("5:00, 9")
        XCTAssertEqual(c.undoStack.count, 4)
    }

    @MainActor
    func testSharedSettingsUndoWhileADiscEncodes() throws {
        let c = try coordinator([film("A.mov"), film("B.mov")])
        c.editSettings("Change Output") { $0.outputMode = .iso }
        c.editSettings("Change Format") { $0.videoStandard = .p720_24 }
        c.jobs[0].status = .running
        c.jobs[0].startedOutputMode = .iso
        c.jobs[0].startedStandard = .p720_24
        XCTAssertTrue(c.canUndo)
        c.undo(); c.undo()
        XCTAssertEqual(c.settings.outputMode, .bdmvFolder)
        // The disc encoding now shows what it's being made with; the next one follows.
        XCTAssertEqual(c.jobs[0].standard(with: c.settings), .p720_24)
        XCTAssertEqual(c.jobs[1].standard(with: c.settings), .p1080_24)
        c.redo()
        XCTAssertEqual(c.settings.outputMode, .iso)
        // Removing a disc leaves these steps alone.
        c.removeJob(c.jobs[1])
        XCTAssertTrue(c.canUndo)
        XCTAssertTrue(c.canRedo)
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
