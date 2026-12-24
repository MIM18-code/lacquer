import XCTest
@testable import Lacquer

/// The menu studio's logic: dragging, the remote, what gets redrawn, the
/// moving preview's cache, and designs across discs.
@MainActor
final class MenuStudioTests: XCTestCase {
    private let safe = MenuGeometry.titleSafe

    private func info(duration: Double = 6000) -> MediaInfo {
        MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                  audioStreams: [AudioStreamInfo(ffmpegIndex: 1, codec: "pcm_s24le", channels: 2, layout: "stereo")],
                  sourceIsInterlaced: false)
    }

    private func content(chapters: Int = 8, subtitles: Bool = true) -> MenuContent {
        MenuContent(chapters: (0..<chapters).map { DiscChapter(time: Double($0) * 250) }, hasSubtitles: subtitles)
    }

    private func inputs(_ change: (inout MenuTemplate) -> Void = { _ in }) -> MenuInputs {
        var template = MenuTemplate()
        template.title = "Night Ferry"
        change(&template)
        return MenuInputs(film: URL(fileURLWithPath: "/Films/a.mov"), duration: 6000, template: template, content: content())
    }

    private func solid(_ v: Double, width: Int = 1920, height: Int = 1080) -> CGImage {
        let c = MenuCanvas(width: width, height: height, opaque: true)
        c.fill(c.bounds, MenuColor(v, v, v))
        return c.makeImage()
    }

    private func drawn(_ key: MenuPageKey) -> DrawnPage {
        DrawnPage(key: key, page: MenuPage(background: solid(0.2, width: 16, height: 9), buttons: []),
                  plan: MenuPlanner.plan(template: key.inputs.template, content: key.inputs.content))
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    // MARK: Dragging

    func testADragStaysInsideTheTitleSafeAreaAndLeavesNoTravelToUndo() {
        let rect = CGRect(x: 300, y: 700, width: 500, height: 120)
        let far = MenuDrag.move(rect, offset: CGSize(width: 20, height: -30), by: CGSize(width: 9000, height: -9000))
        XCTAssertEqual(far.rect, CGRect(x: safe.maxX - 500, y: safe.minY, width: 500, height: 120))
        // The offset is measured from home (280, 730), not from where the drag began.
        XCTAssertEqual(far.offset, CGSize(width: safe.maxX - 500 - 280, height: safe.minY - 730))
        let back = MenuDrag.move(far.rect, offset: far.offset, by: CGSize(width: -1, height: 1))
        XCTAssertEqual(back.offset, CGSize(width: far.offset.width - 1, height: far.offset.height + 1))
    }

    func testAGroupWiderThanTheSafeAreaKeepsItsLeftEdgeInside() {
        let wide = CGRect(x: 192, y: 200, width: 1700, height: 100)
        XCTAssertEqual(MenuDrag.move(wide, offset: .zero, by: CGSize(width: -400, height: 0), snap: 10).rect.minX, safe.minX)
    }

    func testDragsSnapToTheCentreTheOtherGroupAndHome() {
        let rect = CGRect(x: 192, y: 600, width: 400, height: 100)   // centred at x 760
        let centred = MenuDrag.move(rect, offset: .zero, by: CGSize(width: 575, height: 50), snap: 12)
        XCTAssertEqual(centred.rect.midX, 960)
        XCTAssertEqual(centred.guides, [MenuDrag.Guide(axis: .vertical, position: 960)])
        XCTAssertEqual(centred.rect.minY, 650, "far from any line, so it goes where it's put")

        XCTAssertEqual(MenuDrag.move(rect, offset: .zero, by: CGSize(width: 575, height: 50), snap: 0).rect.minX, 767)

        let other = CGRect(x: 500, y: 300, width: 300, height: 60)
        let aligned = MenuDrag.move(rect, offset: .zero, by: CGSize(width: 303, height: 0), other: other, snap: 12)
        XCTAssertEqual(aligned.rect.minX, 500)
        XCTAssertTrue(aligned.guides.contains(MenuDrag.Guide(axis: .vertical, position: 500)))

        // Back near where the style had it: exactly home again, no line.
        let moved = CGRect(x: 700, y: 640, width: 400, height: 100)
        let home = MenuDrag.move(moved, offset: CGSize(width: 340, height: 77), by: CGSize(width: -334, height: -70), snap: 12)
        XCTAssertEqual(home.offset, .zero)
        XCTAssertEqual(home.guides, [])
    }

    func testSnappingNeverPushesAGroupOutOfTheSafeArea() {
        // The other group's right edge would pull this one past the safe area's left.
        let rect = CGRect(x: 196, y: 500, width: 500, height: 80)
        let other = CGRect(x: 100, y: 200, width: 590, height: 80)
        let move = MenuDrag.move(rect, offset: .zero, by: .zero, other: other, snap: 12)
        XCTAssertGreaterThanOrEqual(move.rect.minX, safe.minX)
    }

    // MARK: Remote

    private func plan(_ content: MenuContent) -> MenuPlan { MenuPlanner.plan(template: MenuTemplate(), content: content) }

    private func select(_ remote: inout MenuRemote, _ plan: MenuPlan, where matches: (MenuAction) -> Bool) throws {
        let i = try XCTUnwrap(plan.pages[remote.page].buttons.firstIndex { matches($0.action) })
        remote.select(i, plan: plan)
    }

    func testRemoteOpensPagesPlaysAndComesBackAsADiscDoes() throws {
        let content = content(), plan = plan(content)
        var remote = MenuRemote(plan: plan)
        XCTAssertEqual(remote.selected, plan.pages[0].defaultButton)

        try select(&remote, plan) { $0 == .goToPage(1) }
        remote.press(.ok, plan: plan, content: content)
        XCTAssertEqual(remote.page, 1)
        try select(&remote, plan) { $0 == .goToPage(2) }
        remote.press(.ok, plan: plan, content: content)
        XCTAssertEqual(remote.page, 2)

        try select(&remote, plan) { $0 == .playChapter(6) }
        remote.press(.ok, plan: plan, content: content)
        XCTAssertEqual(remote.playing, .film(from: 1500))
        XCTAssertEqual(MenuWords.describe(remote.playing!, content: content), "Plays the film from 0:25:00")

        // The arrows and OK belong to the film now.
        let during = remote
        remote.press(.left, plan: plan, content: content)
        remote.press(.ok, plan: plan, content: content)
        XCTAssertEqual(remote, during)

        remote.press(.topMenu, plan: plan, content: content)
        XCTAssertNil(remote.playing)
        XCTAssertEqual(remote.page, 0)
        XCTAssertEqual(remote.selected, plan.pages[0].defaultButton)
    }

    func testAnExtraComesBackToItsPageAndTheFilmToTheMainMenu() throws {
        // A plan with an Extras page, put together by hand.
        var plan = plan(content())
        var extras = plan.pages[1]
        extras.kind = .extras(index: 0, of: 1, firstExtra: 0, count: 1)
        extras.buttons[0].action = .playExtra(0)
        extras.buttons[1].action = .playFilm
        plan.pages.append(extras)
        let page = plan.pages.count - 1
        var remote = MenuRemote(plan: plan, page: page)
        remote.select(0, plan: plan)
        remote.press(.ok, plan: plan, content: content())
        XCTAssertEqual(remote.playing, .extra(0))
        remote.finishPlaying(plan: plan)
        XCTAssertEqual(remote.page, page)

        remote.select(1, plan: plan)
        remote.press(.ok, plan: plan, content: content())
        remote.finishPlaying(plan: plan)
        XCTAssertEqual(remote.page, 0)
    }

    func testRemoteFollowsThePlannedNavigationAndRemembersSubtitles() throws {
        let content = content(), plan = plan(content)
        var remote = MenuRemote(plan: plan)
        for key in [MenuRemote.Key.right, .right, .down, .left, .up] {
            let at = plan.pages[0].neighbours[remote.selected]
            let next = [.right: at.right, .down: at.down, .left: at.left, .up: at.up][key] ?? nil
            let expected = next ?? remote.selected
            remote.press(key, plan: plan, content: content)
            XCTAssertEqual(remote.selected, expected)
        }
        XCTAssertFalse(remote.subtitlesOn)
        try select(&remote, plan) { $0 == .setSubtitles(on: true) }
        let selected = remote.selected
        remote.press(.ok, plan: plan, content: content)
        XCTAssertTrue(remote.subtitlesOn)
        XCTAssertEqual(remote.page, 0)
        XCTAssertEqual(remote.selected, selected)
        remote.press(.topMenu, plan: plan, content: content)
        XCTAssertTrue(remote.subtitlesOn, "a player keeps the choice")
    }

    func testRemoteLeavesAPageTheMenuNoLongerHas() {
        let full = plan(content())
        var remote = MenuRemote(plan: full, page: 2)
        let small = plan(content(chapters: 0, subtitles: false))
        remote.follow(small)
        XCTAssertEqual(remote.page, 0)
        XCTAssertTrue(small.pages[0].buttons.indices.contains(remote.selected))
    }

    func testTimesReadBackAsTheyAreWritten() {
        XCTAssertEqual(MenuWords.clock(750.9), "0:12:30")
        XCTAssertEqual(MenuWords.seconds(from: "0:12:30"), 750)
        XCTAssertEqual(MenuWords.seconds(from: " 2:05"), 125)
        XCTAssertEqual(MenuWords.seconds(from: "90"), 90)
        for bad in ["", "1:", "a:10", "1:2:3:4", "-5", "nan"] { XCTAssertNil(MenuWords.seconds(from: bad), bad) }
    }

    // MARK: What gets redrawn

    func testOnlyThePagesAChangeShowsOnAreRedrawn() {
        let before = inputs()
        func changes(_ change: (inout MenuTemplate) -> Void) -> [Bool] {
            let after = inputs(change)
            return [before.page(0) != after.page(0), before.page(1) != after.page(1)]
        }
        XCTAssertEqual(changes { $0.title = "Dawn Ferry" }, [true, false])
        XCTAssertEqual(changes { $0.placement.titleX = 40 }, [true, false])
        XCTAssertEqual(changes { $0.look.titleArt = "/a.png" }, [true, false])
        XCTAssertEqual(changes { $0.scenePages.columns = 2 }, [false, true])
        XCTAssertEqual(changes { $0.music = .file(path: "/a.wav", start: 0); $0.musicVolume = 0.2; $0.loopSeconds = 9 }, [false, false])
        XCTAssertEqual(changes { $0.look.accent = 0xFF0000 }, [true, true])
        XCTAssertEqual(changes { $0.background = .filmFrame(seconds: 9) }, [true, true])

        var renamed = before
        renamed.content.chapters[2].name = "Storm"
        XCTAssertEqual(before.page(0), renamed.page(0))
        XCTAssertNotEqual(before.page(1), renamed.page(1))
        renamed.content.chapters = []
        XCTAssertNotEqual(before.page(0), renamed.page(0), "the Scenes button goes")
    }

    func testAFastRunOfChangesEndsOnTheNewestAndDrawsOneAtATime() async throws {
        let running = Counter(), titles = Counter()
        let model = StudioModel { key, _ in
            await running.enter()
            await titles.note(key.inputs.template.title)
            // Slow, and deaf to being cancelled.
            await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) { c.resume() } }
            await running.leave()
            return await self.drawn(key)
        }
        let ffmpeg = URL(fileURLWithPath: "/nonexistent")
        for i in 0..<30 {
            model.update(inputs { $0.title = "Title \(i)" }, ffmpeg: ffmpeg)
            try await Task.sleep(nanoseconds: 2_000_000)
            // Once there's a picture there is always a picture.
            if i > 20 { XCTAssertNotNil(model.shown) }
        }
        try await wait("the newest title shows") { model.shown?.key.inputs.template.title == "Title 29" && !model.isDrawing }
        let most = await running.most, drew = await titles.notes
        XCTAssertEqual(most, 1)
        XCTAssertLessThan(drew.count, 30, "steps nobody would see are skipped")
        XCTAssertEqual(drew.last, "Title 29")
    }

    func testAFailedPageKeepsTheLastPictureAndIsNotRetriedForever() async throws {
        let tries = Counter()
        let model = StudioModel { key, _ in
            if key.inputs.template.title == "Bad" {
                await tries.note("bad")
                throw MenuRenderError.frameGrab("Gone.")
            }
            return await self.drawn(key)
        }
        let ffmpeg = URL(fileURLWithPath: "/nonexistent")
        model.update(inputs(), ffmpeg: ffmpeg)
        try await wait("first page") { model.shown != nil }
        let bad = inputs { $0.title = "Bad" }
        model.update(bad, ffmpeg: ffmpeg)
        try await wait("problem") { model.problem != nil }
        XCTAssertEqual(model.shown?.key.inputs.template.title, "Night Ferry")
        for _ in 0..<5 { model.update(bad, ffmpeg: ffmpeg) }
        try await Task.sleep(nanoseconds: 50_000_000)
        let count = await tries.notes.count
        XCTAssertEqual(count, 1)
        model.update(inputs { $0.title = "Good" }, ffmpeg: ffmpeg)
        try await wait("recovers") { model.shown?.key.inputs.template.title == "Good" }
        XCTAssertNil(model.problem)
    }

    func testMissingBackgroundIsStoodInForAndReported() async throws {
        var template = MenuTemplate()
        template.background = .imageFile(path: "/nowhere/poster.jpg")
        template.look.titleArt = "/nowhere/title.png"
        template.music = .file(path: "/nowhere/theme.wav", start: 0)
        XCTAssertEqual(MenuFile.used(in: template, film: URL(fileURLWithPath: "/a.mov")).map(\.use),
                       [.film, .background, .titleArt, .music])
        let model = StudioModel { key, _ in await self.drawn(key) }
        model.update(MenuInputs(film: URL(fileURLWithPath: "/nowhere/a.mov"), duration: 60, template: template, content: content()),
                     ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        try await wait("missing files listed") { model.missing.count == 4 }
        XCTAssertEqual(model.missing.last?.name, "theme.wav")
    }

    func testADragDrawsBeforeItIsStored() async throws {
        let model = StudioModel { key, _ in await self.drawn(key) }
        let ffmpeg = URL(fileURLWithPath: "/nonexistent")
        model.update(inputs(), ffmpeg: ffmpeg)
        let start = try XCTUnwrap(model.bounds(of: .title))
        model.drag(.title, by: CGSize(width: 200, height: -100), snap: 0)
        XCTAssertEqual(model.bounds(of: .title)?.minX ?? 0, start.minX + 200, accuracy: 0.5)
        try await wait("the dragged place is drawn") {
            model.shown?.key.inputs.template.placement == model.drag.map { MenuPlacement(titleX: $0.move.offset.width, titleY: $0.move.offset.height) }
        }
        model.drag(.title, by: CGSize(width: 5000, height: -100), snap: 0)
        XCTAssertLessThanOrEqual(model.bounds(of: .title)!.maxX, safe.maxX + 0.5)
        XCTAssertNotNil(model.endDrag())
        XCTAssertNil(model.drag)
        // Esc puts it back, though the mouse is still down and moving.
        let settled = model.bounds(of: .title)
        model.drag(.title, by: CGSize(width: 50, height: 0), snap: 0)
        model.cancelDrag()
        model.drag(.title, by: CGSize(width: 60, height: 0), snap: 0)
        XCTAssertNil(model.endDrag())
        XCTAssertEqual(model.bounds(of: .title), settled)
        model.drag(.title, by: CGSize(width: -40, height: 0), snap: 0)
        XCTAssertNotNil(model.endDrag())
        // Only the main page has anything to drag.
        model.open(page: 1)
        model.drag(.title, by: CGSize(width: 10, height: 0), snap: 0)
        XCTAssertNil(model.drag)
    }

    func testADragTakesTheKeyboardSoTheArrowsMoveWhatWasDragged() {
        let model = StudioModel { key, _ in await self.drawn(key) }
        model.update(inputs(), ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        let before = model.focusRequests
        for x in 1...3 { model.drag(.title, by: CGSize(width: CGFloat(x) * 10, height: 0), snap: 0) }
        XCTAssertEqual(model.selection, .title)
        XCTAssertEqual(model.focusRequests, before + 1)
        _ = model.endDrag()
        model.drag(.buttons, by: CGSize(width: -10, height: 0), snap: 0)
        XCTAssertEqual(model.focusRequests, before + 2)
    }

    /// A disc that starts loses its handles, so the mouse-up is never heard.
    func testADragCutShortByTheDiscStartingIsForgotten() throws {
        let model = StudioModel { key, _ in await self.drawn(key) }
        let ffmpeg = URL(fileURLWithPath: "/nonexistent")
        model.update(inputs(), ffmpeg: ffmpeg)
        let home = try XCTUnwrap(model.bounds(of: .title))
        func drag() { model.drag(.title, by: CGSize(width: 80, height: 0), snap: 0) }
        drag()
        model.typing = .title
        model.editabilityChanged(inputs(), ffmpeg: ffmpeg)
        XCTAssertNil(model.drag)
        XCTAssertNil(model.typing)
        XCTAssertEqual(model.bounds(of: .title), home)
        // Let go a moment too late: the disc didn't take the new place.
        drag()
        XCTAssertNotNil(model.endDrag())
        XCTAssertNotEqual(model.bounds(of: .title), home)
        model.editabilityChanged(inputs(), ffmpeg: ffmpeg)
        XCTAssertEqual(model.bounds(of: .title), home)
        // Esc waits for the mouse-up too.
        drag()
        model.cancelDrag()
        model.editabilityChanged(inputs(), ffmpeg: ffmpeg)
        drag()
        XCTAssertNotNil(model.drag, "the next drag works")
    }

    // MARK: Moving preview

    private func page(button: CGFloat = 0, start: Double = 10, overlay: Double = 0.5) -> MenuPage {
        let small = solid(0.9, width: 40, height: 20)
        return MenuPage(background: solid(0.1),
                        motion: MenuMotion(source: URL(fileURLWithPath: "/a.mov"), start: start, placement: MenuGeometry.frame,
                                           overlay: solid(overlay)),
                        buttons: [MenuButton(id: 0, rect: CGRect(x: 200 + button, y: 200, width: 40, height: 20),
                                             normal: small, selected: small, activated: small, action: .playFilm)])
    }

    func testMovieIsKeptWhenOnlyTheButtonsChange() {
        let sound = MenuSound(source: URL(fileURLWithPath: "/a.wav"))
        let key = MotionKey.make(page: page(), loopSeconds: 20, sound: sound)
        XCTAssertEqual(key, MotionKey.make(page: page(button: 90), loopSeconds: 20, sound: sound))
        XCTAssertNotEqual(key, MotionKey.make(page: page(start: 11), loopSeconds: 20, sound: sound))
        XCTAssertNotEqual(key, MotionKey.make(page: page(overlay: 0.6), loopSeconds: 20, sound: sound))
        XCTAssertNotEqual(key, MotionKey.make(page: page(), loopSeconds: 21, sound: sound))
        XCTAssertNotEqual(key, MotionKey.make(page: page(), loopSeconds: 20, sound: nil))
        var quiet = sound
        quiet.volume = 0.3
        XCTAssertNotEqual(key, MotionKey.make(page: page(), loopSeconds: 20, sound: quiet))
    }

    func testMoviesAreBuiltOnceAndDroppedWhenTheyNoLongerMatch() async throws {
        let builds = Counter()
        let motion = MotionPreview { request, output in
            await builds.note("\(request.loopSeconds)")
            try Data("movie".utf8).write(to: output)
        }
        func request(_ page: MenuPage, loop: Double = 20) -> MotionPreview.Request {
            MotionPreview.Request(page: page, loopSeconds: loop, sound: nil, ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        }
        func isPlaying() -> Bool { if case .playing = motion.state { return true } else { return false } }
        motion.play(request(page()))
        XCTAssertEqual(motion.state, .building)
        try await wait("plays") { isPlaying() }
        motion.pageChanged(to: request(page(button: 50)))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(isPlaying(), "moving a button keeps the movie")
        motion.pageChanged(to: request(page(overlay: 0.7)))
        try await wait("stops") { motion.state == .idle }
        motion.play(request(page()))
        try await wait("plays again") { isPlaying() }
        var count = await builds.notes.count
        XCTAssertEqual(count, 1)
        motion.play(request(page(), loop: 30))
        try await wait("plays the longer loop") { isPlaying() }
        count = await builds.notes.count
        XCTAssertEqual(count, 2)
    }

    func testChangingTheSoundStopsAPreviewThatPlaysTheOldOne() async throws {
        let motion = MotionPreview { _, output in try Data("movie".utf8).write(to: output) }
        let model = StudioModel(motion: motion) { key, _ in await self.drawn(key) }
        let ffmpeg = URL(fileURLWithPath: "/nonexistent")
        let theme = MenuMusic.file(path: "/theme.wav", start: 0)
        let changes: [(String, (inout MenuTemplate) -> Void)] = [
            ("no music", { $0.music = .none }), ("volume", { $0.music = theme; $0.musicVolume = 0.2 }),
            ("loop", { $0.music = theme; $0.loopSeconds = 9 })
        ]
        for (what, change) in changes {
            model.update(inputs { $0.music = theme }, ffmpeg: ffmpeg)
            try await wait("drawn") { model.motionRequest != nil }
            model.togglePlayback()
            try await wait("plays") { if case .playing = motion.state { return true } else { return false } }
            // The same music again leaves it alone.
            model.update(inputs { $0.music = theme }, ffmpeg: ffmpeg)
            try await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertTrue(motion.isActive)
            model.update(inputs(change), ffmpeg: ffmpeg)
            try await wait(what) { motion.state == .idle }
        }
        // So does another soundtrack, when the menu plays the film's own.
        model.filmTracks = .stream(1)
        model.update(inputs { $0.background = .filmClip(start: 10); $0.music = .background }, ffmpeg: ffmpeg)
        try await wait("drawn") { model.shown?.key.inputs.template.background == .filmClip(start: 10) }
        model.togglePlayback()
        try await wait("plays") { if case .playing = motion.state { return true } else { return false } }
        model.filmTracks = .stream(2)
        try await wait("soundtrack") { motion.state == .idle }
    }

    /// Comparing pages takes a moment, and a lot can happen in it.
    func testAPreviewIsCheckedAgainstTheNewestPage() async throws {
        let motion = MotionPreview { _, output in try Data("movie".utf8).write(to: output) }
        func request(_ v: Double, size: Int) -> MotionPreview.Request {
            let page = MenuPage(background: solid(v, width: 16 * size, height: 9 * size), buttons: [])
            return MotionPreview.Request(page: page, loopSeconds: 20, sound: nil, ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        }
        func isPlaying() -> Bool { if case .playing = motion.state { return true } else { return false } }
        // Edited while the first page is still being looked at.
        motion.play(request(0.1, size: 400))
        motion.pageChanged(to: request(0.2, size: 1))
        try await wait("the old page's movie goes") { motion.state == .idle }
        // Edited, stopped, and played again as it is now.
        motion.play(request(0.3, size: 1))
        try await wait("plays") { isPlaying() }
        motion.pageChanged(to: request(0.4, size: 400))
        motion.stop()
        motion.play(request(0.5, size: 1))
        try await wait("plays again") { isPlaying() }
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertTrue(isPlaying())
    }

    func testABuildThatFailsSaysSoAndACancelledOneStaysQuiet() async throws {
        let failing = MotionPreview { _, _ in throw CocoaError(.featureUnsupported) }
        let request = MotionPreview.Request(page: page(), loopSeconds: 20, sound: nil, ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        failing.play(request)
        try await wait("fails") { if case .failed = failing.state { return true } else { return false } }
        failing.pageChanged(to: request)
        XCTAssertEqual(failing.state, .idle)

        let slow = MotionPreview { _, _ in try await Task.sleep(nanoseconds: 5_000_000_000) }
        slow.play(request)
        try await Task.sleep(nanoseconds: 60_000_000)
        slow.stop()
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(slow.state, .idle)
    }

    func testTheBackgroundsOwnSoundComesFromWhereThePictureStarts() {
        let film = URL(fileURLWithPath: "/a.mov")
        var t = MenuTemplate()
        t.musicVolume = 0.5
        XCTAssertNil(t.sound(film: film, tracks: .stream(1)))
        t.background = .filmClip(start: 40)
        t.music = .background
        XCTAssertEqual(t.sound(film: film, tracks: .stream(1)), MenuSound(source: film, start: 40, volume: 0.5, tracks: .stream(1)))
        t.setBackground(.videoFile(path: "/b.mov", start: 3))
        XCTAssertEqual(t.sound(film: film, tracks: .stream(1)),
                       MenuSound(source: URL(fileURLWithPath: "/b.mov"), start: 3, volume: 0.5, tracks: nil))
        // A still has no sound of its own, so the choice goes with the clip.
        t.setBackground(.filmFrame(seconds: 8))
        XCTAssertEqual(t.music, .none)
        t.music = .file(path: "/c.wav", start: 2)
        t.setBackground(.filmFrame(seconds: 9))
        XCTAssertEqual(t.music, .file(path: "/c.wav", start: 2))
    }

    // MARK: Picks from the film

    func testAccentsComeFromThePictureAndReadOnBlack() {
        let c = MenuCanvas(width: 64, height: 36, opaque: true)
        c.fill(CGRect(x: 0, y: 0, width: 40, height: 36), MenuColor(0.05, 0.1, 0.5))
        c.fill(CGRect(x: 40, y: 0, width: 24, height: 36), MenuColor(0.8, 0.3, 0.1))
        let accents = FilmPalette.accents(in: c.makeImage())
        XCTAssertGreaterThanOrEqual(accents.count, 4)
        XCTAssertTrue(accents.allSatisfy { FilmPalette.luminance($0) >= FilmPalette.leastLuminance - 0.01 })
        let first = accents.prefix(2).map { MenuColor(hex: $0) }
        XCTAssertTrue(first.contains { $0.b > $0.r }, "the blue")
        XCTAssertTrue(first.contains { $0.r > $0.b }, "the orange")
        XCTAssertEqual(FilmPalette.accents(in: solid(0.5, width: 64, height: 36)), [])
    }

    func testSuggestedFramesSkipBlackAndRepeats() {
        func look(_ t: Double, _ score: Double, _ luma: Double) -> FrameSuggestions.Look {
            FrameSuggestions.Look(seconds: t, score: score, luma: [luma, luma])
        }
        XCTAssertEqual(FrameSuggestions.candidates(duration: 6000).count, 18)
        XCTAssertTrue(FrameSuggestions.candidates(duration: 1).isEmpty)
        // Three to a stretch: black, a good frame, the same shot again.
        var looks: [FrameSuggestions.Look] = []
        for i in 0..<6 {
            let t = Double(i) * 30
            looks += [look(t, 0, 0), look(t + 10, 0.2, Double(i) * 0.15), look(t + 20, 0.25, 0)]
        }
        let picks = FrameSuggestions.pick(looks)
        XCTAssertEqual(picks.count, 6)
        XCTAssertEqual(picks, picks.sorted())
        XCTAssertEqual(picks.filter { $0.truncatingRemainder(dividingBy: 30) == 20 }.count, 1, "the repeated shot is offered once")
        XCTAssertFalse(picks.contains { $0.truncatingRemainder(dividingBy: 30) == 0 }, "never a black frame")
        XCTAssertEqual(FrameSuggestions.pick((0..<18).map { look(Double($0), 0, 0) }), [])
    }

    // MARK: Designs across discs

    private func coordinator(_ names: [String]) -> EncodeCoordinator {
        let suite = "studio-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let c = EncodeCoordinator(defaults: defaults, discoversTools: false)
        c.jobs = names.map { EncodeJob(inputURL: URL(fileURLWithPath: "/Films/\($0).mov"), mediaInfo: info()) }
        return c
    }

    func testUseOnEveryDiscKeepsWhatBelongsToEachFilmAndUndoesAtOnce() {
        let c = coordinator(["One", "Two", "Three", "Four", "Five"])
        var look = MenuTemplate()
        look.title = "One"
        look.style = .typographic
        look.look.accent = 0x33AA55
        look.look.titleArt = "/Art/one.png"
        look.placement.titleX = 60
        look.labels.language = .french
        c.setMenu(look, for: c.jobs[0].id)
        var own = MenuTemplate()
        own.title = "Two"
        own.background = .imageFile(path: "/Art/two.jpg")
        own.music = .file(path: "/Art/two.wav", start: 4)
        own.look.titleArt = "/Art/two.png"
        c.setMenu(own, for: c.jobs[1].id)
        c.jobs[3].status = .running
        c.jobs[4].status = .done
        c.selectedJobID = c.jobs[0].id
        let before = c.jobs

        let spread = MenuEdits(coordinator: c, jobID: c.jobs[0].id).useOnEveryDisc()
        XCTAssertEqual(spread, DesignSpread(changed: 2, same: 0, locked: 2))
        XCTAssertEqual(c.jobs[0].menu, look)
        let two = c.jobs[1].menu!
        XCTAssertEqual(two.title, "Two")
        XCTAssertEqual(two.background, own.background)
        XCTAssertEqual(two.music, own.music)
        XCTAssertEqual(two.look.titleArt, "/Art/two.png")
        XCTAssertEqual(two.look.accent, 0x33AA55)
        XCTAssertEqual(two.style, .typographic)
        XCTAssertEqual(two.placement.titleX, 60)
        XCTAssertEqual(two.labels.language, .french)
        XCTAssertEqual(c.jobs[2].menu?.title, "Three", "a disc without a menu gets one of its own")
        XCTAssertEqual(c.jobs[2].menu?.style, .typographic)
        XCTAssertNil(c.jobs[2].menu?.look.titleArt)
        XCTAssertNil(c.jobs[3].menu)
        XCTAssertNil(c.jobs[4].menu)

        let after = c.jobs
        c.undo()
        XCTAssertEqual(c.jobs, before, "one undo for all of them")
        c.redo()
        XCTAssertEqual(c.jobs, after)
        XCTAssertEqual(MenuEdits(coordinator: c, jobID: c.jobs[0].id).useOnEveryDisc(), DesignSpread(changed: 0, same: 2, locked: 2))
        c.undo()
        XCTAssertEqual(c.jobs, before, "changing nothing leaves nothing to undo")
    }

    func testUndoingADesignLeavesADiscThatHasSinceStarted() {
        let c = coordinator(["One", "Two", "Three"])
        c.setMenu(MenuTemplate(), for: c.jobs[0].id)
        _ = MenuEdits(coordinator: c, jobID: c.jobs[0].id).useOnEveryDisc()
        XCTAssertNotNil(c.jobs[2].menu)
        c.jobs[2].status = .running
        XCTAssertTrue(c.canUndo)
        c.undo()
        XCTAssertNil(c.jobs[1].menu)
        XCTAssertNotNil(c.jobs[2].menu)
    }

    /// Undo takes back the newest change, whatever that is.
    func testTheNoticeOffersUndoOnlyWhileThatTakesBackTheDesign() throws {
        let c = coordinator(["One", "Two"])
        c.setMenu(MenuTemplate(), for: c.jobs[0].id)
        let edits = MenuEdits(coordinator: c, jobID: c.jobs[0].id)
        edits.change("Change Style") { $0.style = .poster }
        let spread = edits.useOnEveryDisc()
        let model = StudioModel()
        model.say(spread.message, undoing: c.undoStack.last?.group)
        let notice = try XCTUnwrap(model.notice)
        XCTAssertTrue(notice.canUndo(c.undoStack))
        edits.change("Change Accent Color") { $0.look.accent = 1 }
        XCTAssertFalse(notice.canUndo(c.undoStack))
        c.undo()
        XCTAssertTrue(notice.canUndo(c.undoStack))
        c.undo()
        XCTAssertFalse(notice.canUndo(c.undoStack))
        XCTAssertFalse(StudioModel.Notice(text: "Saved as Blue.").canUndo(c.undoStack))
    }

    func testSpreadMessagesCountDiscs() {
        XCTAssertEqual(DesignSpread(changed: 1, same: 0, locked: 0).message, "1 other disc now has this design.")
        XCTAssertEqual(DesignSpread(changed: 3, same: 1, locked: 1).message,
                       "3 other discs now have this design. 1 is encoding or finished, so it was left alone.")
        XCTAssertEqual(DesignSpread(changed: 0, same: 0, locked: 2).message,
                       "No other disc could be changed. 2 are encoding or finished, so they were left alone.")
    }

    func testChangesAfterTheMenuIsRemovedDontBringItBack() {
        let c = coordinator(["One"])
        let edits = MenuEdits(coordinator: c, jobID: c.jobs[0].id)
        c.setMenu(MenuTemplate(), for: c.jobs[0].id)
        edits.change("Change Style") { $0.style = .poster }
        XCTAssertEqual(c.jobs[0].menu?.style, .poster)
        c.setMenu(nil, for: c.jobs[0].id)
        edits.change("Change Accent Color", merging: "accent") { $0.look.accent = 1 }
        XCTAssertNil(c.jobs[0].menu)
    }
}

private actor Counter {
    private(set) var notes: [String] = []
    private var now = 0
    private(set) var most = 0
    func note(_ s: String) { notes.append(s) }
    func enter() { now += 1; most = max(most, now) }
    func leave() { now -= 1 }
}
