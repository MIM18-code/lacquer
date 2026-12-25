import AppKit
import SwiftUI
import XCTest
@testable import Lacquer

/// Timecode, the rules for moving marks, the keys, and the player.
@MainActor
final class ChaptersEditorTests: XCTestCase {
    private let film = 24_000.0 / 1001

    private func chapters(_ times: Double...) -> [DiscChapter] { times.map { DiscChapter(time: $0, name: "at \(Int($0))") } }

    private func coordinator(duration: Double = 600, rate: Double = 24) throws -> (EncodeCoordinator, ChaptersModel) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "lacquer.chapters.\(UUID().uuidString)"))
        let c = EncodeCoordinator(defaults: defaults, discoversTools: false)
        let info = MediaInfo(duration: duration, width: 1920, height: 1080, videoCodec: "prores", frameRate: rate,
                             audioStreams: [], sourceIsInterlaced: false)
        c.jobs = [EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Night Ferry.mov"), mediaInfo: info)]
        return (c, ChaptersModel(job: c.jobs[0], coordinator: c))
    }

    // MARK: Timecode

    func testDropFrameLabelsSkipTwoAMinuteExceptEveryTenth() {
        let tc = FilmTimecode(frameRate: 29.97)
        XCTAssertEqual(tc.string(frame: 1799), "00:00:59;29")
        XCTAssertEqual(tc.string(frame: 1800), "00:01:00;02")
        XCTAssertEqual(tc.string(frame: 17_981), "00:09:59;29")
        XCTAssertEqual(tc.string(frame: 17_982), "00:10:00;00")
        XCTAssertEqual(tc.string(frame: 107_892), "01:00:00;00")
        XCTAssertEqual(FilmTimecode(frameRate: 59.94).string(frame: 3600), "00:01:00;04")
        XCTAssertEqual(FilmTimecode(frameRate: 30).string(frame: 1800), "00:01:00:00")
    }

    func testEveryLabelNamesItsOwnFrame() {
        for rate in [23.976, 24, 25, 29.97, 30, 50, 59.94, 60] {
            let tc = FilmTimecode(frameRate: rate)
            for frame in stride(from: 0, to: 700_000, by: 997) {
                XCTAssertEqual(tc.frame(tc.fields(ofFrame: frame)), frame)
                XCTAssertEqual(tc.typedFrame(tc.string(frame: frame)), frame)
                XCTAssertEqual(tc.frame(at: tc.seconds(ofFrame: frame)), frame)
            }
        }
    }

    func testFilmTimecodeRunsSlowerThanTheClock() {
        let tc = FilmTimecode(frameRate: film)
        XCTAssertEqual(tc.seconds(ofFrame: tc.frame(.init(hours: 1))), 3603.6, accuracy: 1e-6)
        XCTAssertEqual(tc.string(at: 3600), "00:59:56:09")
        // ffprobe rounds a chapter's time down to the millisecond.
        XCTAssertEqual(tc.frame(at: 12.345), 296)
    }

    func testTypedTimes() {
        let tc = FilmTimecode(frameRate: 24)
        for (text, seconds) in [("12:30", 750.0), ("1:02:10", 3730), ("01:02:10:12", 3730.5), ("90:00", 5400), ("0:10.5", 10.5),
                                ("1000", 10), ("123000", 750), ("36", 1.5)] {
            XCTAssertEqual(tc.typedFrame(text).map(tc.seconds(ofFrame:)), seconds, text)
        }
        for text in ["", "abc", "12:75", "1:60:00", "0:0:0:24", "1:2:3:4:5", ":30", "12:", "-1:00", "٣:٠٠"] {
            XCTAssertNil(tc.typedFrame(text), text)
        }
        // A label drop-frame skips means the frame after it.
        let drop = FilmTimecode(frameRate: 29.97)
        XCTAssertEqual(drop.typedFrame("0:01:00:00"), 1800)
    }

    // MARK: Marks

    func testAMarkStopsShortOfItsNeighboursOnAFrame() {
        let marks = ChapterMarks(duration: 600, frameRate: film)
        let list = chapters(0, 100, 200)
        XCTAssertEqual(marks.dragged(0, to: 50, in: list), list)
        let left = marks.dragged(1, to: -20, in: list)[1].time
        XCTAssertGreaterThanOrEqual(left, 0.5)
        XCTAssertLessThan(left, 0.5 + 1 / film)
        let right = marks.dragged(1, to: 400, in: list)[1].time
        XCTAssertLessThanOrEqual(right, 199.5)
        XCTAssertGreaterThan(right, 199.5 - 1 / film)
        let last = marks.dragged(2, to: 5000, in: list)[2].time
        XCTAssertLessThanOrEqual(last, 599.5)
        let middle = marks.dragged(1, to: 123.456, in: list)[1].time * film
        XCTAssertEqual(middle, middle.rounded(), accuracy: 1e-6)
        // Every dragged place survives being saved.
        for t in stride(from: -5.0, to: 610, by: 7.3) {
            let moved = marks.dragged(1, to: t, in: list)
            XCTAssertEqual(DiscChapter.normalized(moved, duration: 600), moved)
        }
    }

    func testNeighboursTooCloseToMoveBetween() {
        let marks = ChapterMarks(duration: 600, frameRate: 24)
        let moved = marks.dragged(1, to: 300, in: chapters(0, 0.5, 1))
        XCTAssertEqual(moved[1].time, 0.5)
    }

    func testAddingAChapter() throws {
        let marks = ChapterMarks(duration: 600, frameRate: 24)
        let first = try marks.adding(at: 100.02, to: [])
        XCTAssertEqual(first.list.map(\.time), [0, 100])
        XCTAssertEqual(first.index, 1)
        XCTAssertEqual(try marks.adding(at: 0.1, to: []).list.map(\.time), [0])
        XCTAssertEqual(try marks.adding(at: 50, to: first.list).index, 1)
        XCTAssertEqual(try marks.adding(at: 100.5, to: first.list).list.map(\.time), [0, 100, 100.5])
        XCTAssertThrowsError(try marks.adding(at: 100.3, to: first.list)) {
            XCTAssertEqual($0 as? ChapterMarks.Problem, .tooClose("00:01:40:00"))
        }
        XCTAssertThrowsError(try marks.adding(at: 599.8, to: first.list)) {
            XCTAssertEqual($0 as? ChapterMarks.Problem, .pastEnd("00:09:59:23"))
        }
    }

    func testATypedTimeCanPassOtherChapters() throws {
        let marks = ChapterMarks(duration: 600, frameRate: 24)
        let result = try marks.setting(1, toFrame: 300 * 24, in: chapters(0, 100, 200))
        XCTAssertEqual(result.list.map(\.name), ["at 0", "at 200", "at 100"])
        XCTAssertEqual(result.index, 2)
        XCTAssertThrowsError(try marks.setting(0, toFrame: 24, in: chapters(0, 100)))
        XCTAssertThrowsError(try marks.setting(1, toFrame: 700 * 24, in: chapters(0, 100)))
    }

    func testFillingTheList() {
        let marks = ChapterMarks(duration: 1802, frameRate: film)
        XCTAssertEqual(marks.every(minutes: 10).map { marks.timecode.string(at: $0.time) }, ["00:00:00:00", "00:10:00:00", "00:20:00:00"])
        // The mark at 30:00 of timecode would be past the end.
        XCTAssertEqual(marks.every(minutes: 5).count, 6)
        let even = marks.evenly(12)
        XCTAssertEqual(even.count, 12)
        XCTAssertEqual(even[6].time, 901, accuracy: 1 / film)
        XCTAssertEqual(ChapterMarks(duration: 3, frameRate: 24).evenly(12).count, 3)
        XCTAssertEqual(DiscChapter.normalized(even, duration: 1802), even)
    }

    // MARK: Editing a disc

    func testEditingAFollowedListMakesItTheDiscsOwn() throws {
        let (c, model) = try coordinator()
        XCTAssertTrue(model.isFollowing)
        XCTAssertEqual(model.list.map(\.time), [0, 300])
        model.rename(1, to: "Storm")
        XCTAssertFalse(model.isFollowing)
        XCTAssertEqual(c.jobs[0].chapters?.map(\.name), ["", "Storm"])
        XCTAssertEqual(model.notice?.isProblem, false)
        model.followQueue()
        XCTAssertNil(c.jobs[0].chapters)
        c.undo()
        XCTAssertEqual(c.jobs[0].chapters?.count, 2)
        c.undo()
        XCTAssertNil(c.jobs[0].chapters)
    }

    /// A row, its cursor and a dragged mark go by the chapter's id.
    func testAChapterKeepsItsIdWhenItMoves() throws {
        let (c, model) = try coordinator(duration: 1200)
        let ids = model.ids
        XCTAssertEqual(Set(ids).count, 4)
        model.setTime(1, to: "12:00")
        XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        XCTAssertEqual(model.ids, [ids[0], ids[2], ids[1], ids[3]])
        model.rename(2, to: "Storm")
        model.drag(2, to: 800)
        XCTAssertEqual(model.ids[2], ids[1])
        model.endDrag()
        model.delete(1)
        XCTAssertEqual(model.ids, [ids[0], ids[1], ids[3]])
        c.undo()
        XCTAssertFalse(ids.contains(model.ids[1]), "A row that comes back is a new one")
        XCTAssertEqual(model.index(of: ids[3]), 3)
    }

    /// The click that ends typing a time is for the list as it was.
    func testATypedTimeWaitsForTheClickThatEndsIt() throws {
        let (c, model) = try coordinator(duration: 1200)
        let second = model.ids[1]
        func typeATime() { model.typing("12:00", for: second, was: "00:05:00:00") }
        model.player.seek(to: 500)
        typeATime()
        model.pressBegan(inTab: true)
        model.typingEnded(byReturn: false)
        model.typing(nil, for: second, was: "00:05:00:00")
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 900])
        model.delete(2)
        model.pressEnded()
        XCTAssertEqual(model.list.map(\.time), [0, 720, 900])
        XCTAssertEqual(model.player.clock.time, 500, "Only Return goes to the typed time")

        // A click that only moves the cursor in the field doesn't end the typing.
        while c.canUndo {
            c.undo()
            XCTAssertEqual(model.ids[1], second)
        }
        typeATime()
        model.pressBegan(inTab: true)
        model.pressEnded()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 900])
        // One on Start does, before the disc starts.
        model.pressBegan(inTab: false)
        XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        c.undo()
        // A whole new list replaces the typed time too. A button leaves the
        // cursor in the field until the click is done.
        model.rename(2, to: "Storm")
        typeATime()
        model.pressBegan(inTab: true)
        model.followQueue()
        model.pressEnded()
        model.typingEnded(byReturn: false)
        XCTAssertNil(c.jobs[0].chapters)

        // Going to the chapter goes to where it is with the typed time, and a copy has it.
        typeATime()
        model.pressBegan(inTab: true)
        model.go(to: 1)
        model.pressEnded()
        XCTAssertEqual(model.player.clock.time, 720)
        c.undo()
        model.pasteboard = .withUniqueName()
        defer { model.pasteboard.releaseGlobally() }
        typeATime()
        model.pressBegan(inTab: true)
        model.copy(frames: true)
        XCTAssertEqual(model.pasteboard.string(forType: .string)?.contains("00:12:00:00"), true)
        XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        model.pressEnded()
        c.undo()

        // A time typed for the playhead counts before the click, which can be on Add Chapter.
        // Nothing moves away from the mouse until the click is done.
        model.player.seek(to: 10)
        model.timeline.zoom(to: 16, around: 0)
        let shown = model.timeline
        model.typedPlayhead = "11:40"
        model.pressBegan(inTab: true)
        XCTAssertEqual(model.player.clock.time, 700)
        XCTAssertEqual(model.timeline, shown)
        XCTAssertEqual(model.current, 0)
        model.add()
        model.pressEnded()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 700, 900])
        XCTAssertEqual(model.current, 3)
        XCTAssertTrue(model.timeline.shows(700))
    }

    /// ⌘↩ and the menu bar's Start don't touch the field, and another tab takes it away.
    func testATypedTimeCountsWhenTheDiscStartsOrTheTabGoes() throws {
        struct Tabs: View {
            @ObservedObject var coordinator: EncodeCoordinator
            let model: ChaptersModel
            var body: some View {
                if coordinator.tab == .chapters { ChaptersWorkspace(model: model).environmentObject(coordinator) } else { Text("Disc") }
            }
        }
        showsStills()
        ChapterKeyListener.Listener.isMouseDown = { OffscreenWindow.isPressed }
        for leave in [{ $0.start() }, { $0.tab = .disc }] as [(EncodeCoordinator) -> Void] {
            let (c, model) = try coordinator(duration: 1200)
            c.tab = .chapters
            let window = OffscreenWindow(Tabs(coordinator: c, model: model))
            defer { window.close() }
            try type("12:00", over: "00:05:00:00", window)
            leave(c)
            window.waitUntil { model.list[1].time == 600 }
            XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        }

        // The Menu tab's times count then too.
        var seconds = 5.0
        let window = OffscreenWindow(TimeRow(title: "Starts at", seconds: Binding { seconds } set: { seconds = $0 }, duration: 600).padding(40))
        defer { window.close() }
        window.click(try XCTUnwrap(window.all(NSTextField.self).first { $0.view.isEditable }?.frame))
        window.waitUntil { window.firstResponder is NSText }
        (window.firstResponder as? NSText)?.selectAll(nil)
        try window.type("1:30")
        XCTAssertEqual(seconds, 5)
        try coordinator().0.start()
        window.waitUntil { seconds == 90 }
        XCTAssertEqual(seconds, 90)
    }

    func testUndoDuringADrag() throws {
        let (c, model) = try coordinator(duration: 1200)
        model.player.seek(to: 1000)
        model.add()
        let last = model.ids[4]
        model.drag(4, to: 1050)
        c.undo()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 900])
        XCTAssertNil(model.index(of: last))
        model.drag(4, to: 1060)
        model.endDrag()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 900])
        XCTAssertNil(c.jobs[0].chapters)
    }

    /// The same in a window: a time is typed in the second row, then
    /// something else is clicked.
    func testWhatIsClickedToEndTypingATime() throws {
        showsStills()
        let (c, model) = try coordinator(duration: 1200)
        let window = window(c, model)
        defer { window.close() }
        let third = try field("00:10:00:00", window)
        func typeATime() throws {
            while c.canUndo { c.undo() }
            model.player.seek(to: 650)
            window.spin()
            XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 900])
            try type("12:00", over: "00:05:00:00", window)
        }

        try typeATime()
        window.click(third.minX - 60, third.midY, held: 0.8)
        window.waitUntil { model.list[1].time == 600 }
        XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        XCTAssertEqual(model.player.clock.time, 600, "The picture of the chapter at 10:00")

        // The camera of the chapter the playhead is in.
        try typeATime()
        window.click(try XCTUnwrap(window.contentView).bounds.width - 52, third.midY - 10, held: 0.8)
        window.waitUntil { model.list[1].time == 600 }
        XCTAssertEqual(model.list.map(\.time), [0, 600, 720, 900])
        XCTAssertEqual(model.list.map(\.frame), [nil, 650, nil, nil])

        // A name, and Tab, which goes to the same one.
        for ending in ["click", "tab"] {
            try typeATime()
            if ending == "tab" { try window.pressTabInField() } else { window.click(third.minX + 10, third.minY - 12, held: 0.3) }
            window.waitUntil { model.list[1].time == 600 }
            window.spin(0.5)
            try window.type("Storm")
            XCTAssertEqual(model.list.map(\.name), ["", "Storm", "", ""], ending)
            XCTAssertEqual(model.player.clock.time, 650, "Naming the chapter on screen doesn't move the film: \(ending)")
        }

        // Another time.
        try typeATime()
        window.click(third, held: 0.3)
        window.waitUntil { model.list[1].time == 600 }
        window.spin(0.5)
        (window.firstResponder as? NSText)?.selectAll(nil)
        try window.type("11:00")
        try window.pressReturnInField()
        XCTAssertEqual(model.list.map(\.time), [0, 660, 720, 900])
        XCTAssertEqual(model.player.clock.time, 660)

        // Add Chapter, at the frame that was showing.
        try typeATime()
        let clock = try XCTUnwrap(window.all(NSTextField.self).last?.frame)
        window.click(third.minX - 190, clock.midY, held: 0.3)
        window.waitUntil { model.list.count == 5 && model.list[1].time == 600 }
        XCTAssertEqual(model.list.map(\.time), [0, 600, 650, 720, 900])
        XCTAssertEqual(model.player.clock.time, 650)
    }

    /// The typed time sends the chapter to where the list hasn't a row yet.
    func testATypedTimeFarDownTheList() throws {
        showsStills()
        let (c, model) = try coordinator(duration: 7200)
        let window = window(c, model)
        defer { window.close() }
        XCTAssertEqual(model.list.count, 24)
        let third = try field("00:10:00:00", window), own = try field("00:05:00:00", window)

        try type("1:42:30", over: "00:05:00:00", window)
        window.click(third.minX - 60, third.midY, held: 0.5)
        window.waitUntil { model.list.last { $0.time < 6151 }?.time == 6150 }
        XCTAssertTrue(model.list.map(\.time).contains(6150))
        XCTAssertEqual(model.player.clock.time, 600)

        c.undo()
        window.spin()
        try type("1:42:30", over: "00:05:00:00", window)
        window.click(own.minX + 10, own.minY - 12, held: 0.3)
        window.waitUntil { model.list.map(\.time).contains(6150) }
        window.spin(1)
        try window.type("Storm")
        XCTAssertEqual(model.list.filter { !$0.name.isEmpty }.map(\.time), [6150])
        XCTAssertEqual(model.player.clock.time, 6150)
    }

    /// The film shows the mark being dragged, not the chapter with the cursor in its name.
    func testDraggingAMarkWhileNamingAnotherChapter() throws {
        showsStills()
        let (c, model) = try coordinator(duration: 1200)
        let window = window(c, model)
        defer { window.close() }
        let own = try field("00:05:00:00", window)
        window.click(own.minX + 10, own.minY - 12)
        window.waitUntil { window.firstResponder is NSText && model.player.clock.time == 300 }
        for time in [950.0, 1000] {
            model.drag(3, to: time)
            window.spin()
            XCTAssertEqual(model.player.clock.time, time)
        }
        model.endDrag()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 600, 1000])
        XCTAssertEqual(model.player.clock.time, 1000)
    }

    /// Moving the cursor within what's typed isn't the end of it.
    func testAClickInThePlayheadTimeBeingTyped() throws {
        showsStills()
        let (c, model) = try coordinator(duration: 1200)
        let window = window(c, model)
        defer { window.close() }
        model.player.seek(to: 100)
        window.spin()
        try type("1:", over: "00:01:40:00", window)
        let clock = try XCTUnwrap(window.all(NSTextField.self).last?.frame)
        window.click(clock.minX + 8, clock.midY)
        XCTAssertEqual(model.player.clock.time, 100)
        XCTAssertNil(model.notice)
        (window.firstResponder as? NSText)?.selectAll(nil)
        try window.type("2:00")
        try window.pressReturnInField()
        XCTAssertEqual(model.player.clock.time, 120)

        // One on a chapter's picture goes there, and the typed time doesn't come back after it.
        let third = try field("00:10:00:00", window)
        try type("3:00", over: "00:02:00:00", window)
        window.click(third.minX - 60, third.midY, held: 0.5)
        window.waitUntil { !(window.firstResponder is NSText) }
        window.spin(0.5)
        XCTAssertEqual(model.player.clock.time, 600)
    }

    /// A button leaves the cursor in the name until the click is done.
    func testANameStillBeingTypedDoesntOutliveItsList() throws {
        showsStills()
        let (c, model) = try coordinator(duration: 1200)
        let window = window(c, model)
        defer { window.close() }
        let own = try field("00:05:00:00", window)
        for replace in [model.followQueue, model.fillEvery] {
            window.click(own.minX + 10, own.minY - 12)
            window.waitUntil { window.firstResponder is NSText }
            try window.type("Storm")
            XCTAssertEqual(model.list.map(\.name), ["", "Storm", "", ""])
            replace()
            window.spin()
            window.makeFirstResponder(nil)
            window.spin(0.5)
            XCTAssertEqual(model.list.map(\.name), ["", "", "", ""])
        }
    }

    /// Start, the disc list and the other tabs don't leave a typed time behind.
    func testAClickOutsideTheTabEndsTypingToo() throws {
        showsStills()
        let (c, model) = try coordinator()
        let window = OffscreenWindow(VStack(spacing: 0) {
            Color.clear.frame(height: 60)
            ChaptersWorkspace(model: model).environmentObject(c)
        })
        defer { window.close() }
        try type("6:00", over: "00:05:00:00", window)
        window.click(500, 30)
        window.waitUntil { model.list[1].time == 360 }
        XCTAssertEqual(model.list.map(\.time), [0, 360])
    }

    private func field(_ time: String, _ window: OffscreenWindow) throws -> CGRect {
        try XCTUnwrap(window.all(NSTextField.self).first { $0.view.stringValue == time }?.frame)
    }

    private func type(_ time: String, over old: String, _ window: OffscreenWindow) throws {
        window.click(try field(old, window))
        window.waitUntil { (window.firstResponder as? NSText)?.string == old }
        let editor = try XCTUnwrap(window.firstResponder as? NSText)
        XCTAssertEqual(editor.string, old, "The cursor is in another field")
        editor.selectAll(nil)
        try window.type(time)
    }

    func testTypingANameUndoesAsOneStep() throws {
        let (c, model) = try coordinator()
        for name in ["S", "St", "Storm"] { model.rename(1, to: name) }
        XCTAssertEqual(c.undoStack.count, 1)
        model.rename(0, to: "Opening")
        XCTAssertEqual(c.undoStack.count, 2)
    }

    func testDraggingSavesOnceWhenLetGo() throws {
        let (c, model) = try coordinator()
        for t in [310.0, 340, 420.02] { model.drag(1, to: t) }
        XCTAssertEqual(model.list[1].time, 420)
        XCTAssertNil(c.jobs[0].chapters)
        model.endDrag()
        XCTAssertEqual(c.jobs[0].chapters?.map(\.time), [0, 420])
        XCTAssertEqual(c.undoStack.count, 1)
        XCTAssertEqual(model.player.clock.time, 420)
    }

    func testPlayheadActionsWorkOnTheChapterItsIn() throws {
        let (c, model) = try coordinator()
        model.player.seek(to: 350)
        XCTAssertEqual(model.current, 1)
        model.setPicture(1, to: model.player.now)
        XCTAssertEqual(c.jobs[0].chapters?[1].frame, 350)
        model.add()
        XCTAssertEqual(model.list.map(\.time), [0, 300, 350])
        XCTAssertEqual(model.current, 2)
        model.add()
        XCTAssertEqual(model.notice?.isProblem, true)
        model.goToPrevious()
        XCTAssertEqual(model.player.clock.time, 300)
        model.goToNext()
        XCTAssertEqual(model.player.clock.time, 350)
        model.delete(0)
        XCTAssertEqual(model.list.count, 3, "The film's start stays a chapter")
        model.delete(2)
        model.nudge(-24)
        XCTAssertEqual(model.list.map(\.time), [0, 299])
    }

    func testARunningDiscCantBeChanged() throws {
        let (c, model) = try coordinator()
        c.jobs[0].status = .running
        model.player.seek(to: 100)
        model.add(); model.rename(0, to: "x"); model.delete(1); model.drag(1, to: 200); model.endDrag()
        model.nudge(1); model.fillEvenly(); model.removeAll(); model.followQueue(); model.setTime(1, to: "1:00")
        XCTAssertNil(c.jobs[0].chapters)
        XCTAssertTrue(c.undoStack.isEmpty)
        // It started behind the import sheet.
        model.bringIn(chapters(200), replacing: true)
        XCTAssertNil(c.jobs[0].chapters)
        XCTAssertEqual(model.notice, .init(text: ChaptersModel.hasStarted, isProblem: true))
    }

    func testImportingReplacesOrAdds() throws {
        let (c, model) = try coordinator()
        model.bringIn(chapters(0, 100), replacing: true)
        model.bringIn(chapters(50, 100), replacing: false)
        XCTAssertEqual(c.jobs[0].chapters?.map(\.time), [0, 50, 100])
        model.bringIn(chapters(200), replacing: true)
        XCTAssertEqual(c.jobs[0].chapters?.map(\.time), [0, 200])
    }

    // MARK: Timeline

    private func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testZoomKeepsItsPlaceAndStaysInTheFilm() {
        var scale = ChaptersTimeline.Scale(duration: 6000)
        scale.width = 918
        XCTAssertEqual(scale.x(0), 9)
        XCTAssertEqual(scale.x(6000), 909, accuracy: 1e-6)
        let x = scale.x(1500)
        scale.zoom(to: 8, around: 1500)
        XCTAssertEqual(scale.x(1500), x, accuracy: 1e-6)
        XCTAssertEqual(scale.time(x), 1500, accuracy: 1e-6)
        scale.reveal(5900)
        XCTAssertTrue((scale.start...(scale.start + scale.span)).contains(5900))
        scale.scroll(to: 1e9)
        XCTAssertEqual(scale.start + scale.span, 6000, accuracy: 1e-6)
        scale.zoom(to: 0.1, around: 3000)
        XCTAssertEqual(scale.zoom, 1)
        XCTAssertEqual(scale.start, 0)
    }

    /// The right edge has room for a flag, past the last moment shown.
    func testPressingAtTheEdgeOfAZoomedTimelineStaysOnThePage() throws {
        let (_, model) = try coordinator(duration: 7200, rate: film)
        model.timeline.width = 1000
        model.timeline.zoom(to: 16, around: 0)
        model.timeline.scroll(to: 450)
        for x in [996.0, 996, 1000, 1400, 1400, 1400] {
            model.player.scrub(to: model.timeline.time(x))
            XCTAssertEqual(model.timeline.start, 450, "x \(x)")
            XCTAssertEqual(model.player.clock.time, 900, accuracy: 1 / film)
        }
        for x in [4.0, 0, -300, -300] { model.player.scrub(to: model.timeline.time(x)) }
        XCTAssertEqual(model.timeline.start, 450)
        XCTAssertEqual(model.player.clock.time, 450, accuracy: 1 / film)
    }

    func testTheTimelineFollowsTheFilmUntilItIsScrolledAway() throws {
        let (_, model) = try coordinator()
        model.timeline.width = 1000
        model.timeline.zoom(to: 10, around: 0)
        model.player.seek(to: 59.5)
        model.player.play(1)
        spin(1.5)
        XCTAssertGreaterThan(model.timeline.start, 50, "The page turns as the film plays past it")
        model.timeline.scroll(to: 400)
        spin(0.4)
        XCTAssertTrue(model.player.isPlaying)
        XCTAssertEqual(model.timeline.start, 400, "Looking at a later scene while it plays")
        // Going somewhere shows it again, playing or not.
        model.go(to: 1)
        XCTAssertTrue((model.timeline.start...(model.timeline.start + 60)).contains(300))
        model.player.pause()
        model.timeline.scroll(to: 0)
        model.player.step(1)
        XCTAssertTrue((model.timeline.start...(model.timeline.start + 60)).contains(300))
    }

    func testGrabbingAMark() {
        var scale = ChaptersTimeline.Scale(duration: 6000)
        scale.width = 918
        let list = chapters(0, 1500, 1560)
        let x = scale.x(1500), flag = 25.0, lane = 50.0
        XCTAssertEqual(scale.mark(at: CGPoint(x: x - 6, y: flag), in: list), 1)
        XCTAssertNil(scale.mark(at: CGPoint(x: x - 6, y: lane), in: list), "The strip is for the playhead, except right on the line")
        XCTAssertEqual(scale.mark(at: CGPoint(x: x + 1, y: lane), in: list), 1)
        XCTAssertEqual(scale.mark(at: CGPoint(x: scale.x(1560) - 3, y: flag), in: list), 2, "The nearest of two")
        XCTAssertNil(scale.mark(at: CGPoint(x: x, y: 8), in: list), "Nor does the ruler")
    }

    // MARK: Keys and clicks, in a real window

    private func window(_ c: EncodeCoordinator, _ model: ChaptersModel) -> OffscreenWindow {
        ChapterKeyListener.Listener.isMouseDown = { OffscreenWindow.isPressed }
        return OffscreenWindow(ChaptersWorkspace(model: model).environmentObject(c))
    }

    func testKeysWorkAndStayOutOfNames() throws {
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        defer { FrameStore.offline = nil }
        let (c, model) = try coordinator()
        c.tools = ExternalTools(ffmpeg: URL(fileURLWithPath: "/usr/bin/true"), ffprobe: URL(fileURLWithPath: "/usr/bin/true"),
                                tsMuxeR: URL(fileURLWithPath: "/usr/bin/true"))
        let window = window(c, model)
        defer { window.close() }
        window.press("\u{F703}", code: 124, .shift)
        XCTAssertEqual(model.player.clock.time, 1)
        window.press("\u{F703}", code: 124)
        XCTAssertEqual(model.timecode.frame(at: model.player.clock.time), 25)
        window.press("m", code: 46)
        XCTAssertEqual(model.list.count, 3)
        window.press(" ", code: 49)
        XCTAssertTrue(model.player.isPlaying)
        window.press("k", code: 40)
        XCTAssertFalse(model.player.isPlaying)

        // Return names the current chapter, and Return again goes to the next one.
        window.press("\u{F700}", code: 126)
        window.press("\u{F700}", code: 126)
        window.press("\r", code: 36)
        window.spin()
        XCTAssertTrue(window.firstResponder is NSText, "\(String(describing: window.firstResponder))")
        let count = model.list.count, playing = model.player.isPlaying
        for letter in ["m", "j", " ", "k"] { window.press(letter) }
        XCTAssertEqual(model.list.count, count)
        XCTAssertEqual(model.player.isPlaying, playing)
        try window.type("Opening")
        XCTAssertEqual(model.list[0].name, "Opening")
        try window.pressReturnInField()
        window.waitUntil { window.firstResponder is NSTextView && model.current == 1 }
        try window.type("Harbor")
        XCTAssertEqual(model.list[1].name, "Harbor")
        XCTAssertEqual(model.current, 1, "Naming a chapter shows it")
        try window.pressReturnInField()
        window.waitUntil { window.firstResponder is NSTextView && model.current == 2 }
        try window.pressReturnInField()
        // After the last name the keys are the player's again.
        window.waitUntil { !(window.firstResponder is NSText) }
        XCTAssertFalse(window.firstResponder is NSText)
        window.press(" ", code: 49)
        XCTAssertTrue(model.player.isPlaying)
        window.close()
        window.spin()
        XCTAssertFalse(model.player.isPlaying, "Closing the window stops the film")
    }

    func testClickingAButtonAndAName() throws {
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        defer { FrameStore.offline = nil }
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        window.click(85, 586)
        window.waitUntil { model.player.isPlaying }
        XCTAssertTrue(model.player.isPlaying)
        // The second row's picture, then its name.
        window.click(710, 142)
        window.waitUntil { model.current == 1 }
        XCTAssertEqual(model.current, 1)
        window.click(790, 142)
        try window.type("Storm")
        XCTAssertEqual(model.list[1].name, "Storm")
    }

    private func showsStills() {
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        addTeardownBlock { FrameStore.offline = nil }
    }

    func testAClickAnywhereInTheTabEndsTypingATime() throws {
        showsStills()
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        let clock = try XCTUnwrap(window.all(NSTextField.self).last?.frame)
        let row = try XCTUnwrap(window.all(NSTextField.self).first { $0.view.stringValue == "00:05:00:00" }?.frame)
        for (what, x, y) in [("picture", 300.0, 300.0), ("back one frame", clock.minX - 105, clock.midY), ("row", row.maxX + 60, row.midY)] {
            model.player.pause()
            window.click(clock)
            window.waitUntil { window.firstResponder is NSText }
            XCTAssertTrue(window.firstResponder is NSText, what)
            window.click(x, y)
            model.player.pause()
            model.player.seek(to: 100)
            window.press("m", code: 46)
            XCTAssertEqual(model.list.map(\.time), [0, 100, 300], what)
            window.pressDelete()
            XCTAssertEqual(model.list.map(\.time), [0, 300], what)
        }
    }

    func testLeavingTheTimeAloneLeavesTheFilmPlaying() throws {
        showsStills()
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        model.player.play(1)
        let clock = try XCTUnwrap(window.all(NSTextField.self).last?.frame)
        window.click(clock)
        window.waitUntil { window.firstResponder is NSText }
        window.spin(1.5)
        let before = model.player.clock.time
        XCTAssertGreaterThan(before, 1)
        try window.pressReturnInField()
        XCTAssertGreaterThanOrEqual(model.player.clock.time, before)
        // A time that is typed still counts.
        window.click(clock)
        window.waitUntil { window.firstResponder is NSText }
        (window.firstResponder as? NSText)?.selectAll(nil)
        try window.type("5:00")
        try window.pressReturnInField()
        XCTAssertEqual(model.player.clock.time, 300, accuracy: 2)
    }

    func testATypedTimeStaysOffAChapterThatTookTheRow() throws {
        showsStills()
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        let row = try XCTUnwrap(window.all(NSTextField.self).first { $0.view.stringValue == "00:05:00:00" }?.frame)
        func typeATime() throws {
            window.click(row)
            window.waitUntil { window.firstResponder is NSText }
            (window.firstResponder as? NSText)?.selectAll(nil)
            try window.type("6:00")
        }
        // The chapter's row moves down, and the typing with it.
        try typeATime()
        model.player.seek(to: 100)
        model.add()
        window.spin()
        try window.pressReturnInField()
        XCTAssertEqual(model.list.map(\.time), [0, 100, 360])
    }

    func testAMessageLeavesTheListAsWideAsItWas() throws {
        showsStills()
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        let name = try XCTUnwrap(window.all(NSTextField.self).first?.frame)
        model.add()
        XCTAssertNotNil(model.notice, "The film's start has a chapter already")
        window.spin(1)
        XCTAssertEqual(window.all(NSTextField.self).first?.frame, name)
    }

    func testTheTabSaysWhenTheFilmIsGone() throws {
        let (c, model) = try coordinator()
        let window = window(c, model)
        defer { window.close() }
        window.waitUntil { model.player.source == .missing }
        XCTAssertEqual(model.player.source, .missing)
        window.spin()
        let content = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / content.bounds.width
        // White letters near the bottom of the black picture.
        let white = stride(from: 150.0, to: 470, by: 0.5).flatMap { x in stride(from: 500.0, to: 565, by: 0.5).map { (x, $0) } }
            .filter { rep.colorAt(x: Int($0.0 * scale), y: Int($0.1 * scale))?.brightnessComponent ?? 0 > 0.8 }.count
        XCTAssertGreaterThan(white, 100)
    }

    // MARK: Player, on real film

    /// Makes a six-second film and opens it.
    private func open(_ name: String, _ codec: [String], rate: String) async throws -> FilmPlayer {
        guard let tools = ProcessInfo.processInfo.environment["DISC_TOOLS_DIR"] else { throw XCTSkip("Needs DISC_TOOLS_DIR") }
        let bin = URL(fileURLWithPath: tools), ffmpeg = bin.appendingPathComponent("ffmpeg")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chapters-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try await ProcessRunner.run(ffmpeg, arguments: ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=s=640x360:r=\(rate)", "-t", "6"]
                                    + codec + [url.path])
        let info = try await MediaProbe(ffprobe: bin.appendingPathComponent("ffprobe")).probe(url)
        let player = FilmPlayer(film: url, info: info)
        player.open(ffmpeg: ffmpeg, canTonemap: false)
        for _ in 0..<150 where player.source == .opening { try await Task.sleep(nanoseconds: 100_000_000) }
        return player
    }

    private func settle(_ player: FilmPlayer) async throws { try await Task.sleep(nanoseconds: 700_000_000) }

    func testVideoSeeksToTheFrameItShows() async throws {
        for (name, codec) in [("a.mp4", ["-c:v", "libx264", "-preset", "ultrafast", "-g", "100", "-pix_fmt", "yuv420p"]),
                              ("a.mov", ["-c:v", "prores_ks", "-profile:v", "0"])] {
            let player = try await open(name, codec, rate: "24000/1001")
            XCTAssertEqual(player.source, .video, name)
            player.seek(to: player.timecode.seconds(ofFrame: 77))
            try await settle(player)
            let shown = try XCTUnwrap(player.player?.currentTime().seconds)
            XCTAssertEqual(player.timecode.frame(at: shown), 77, name)
            player.step(-1)
            player.step(-1)
            player.step(1)
            try await settle(player)
            XCTAssertEqual(player.timecode.frame(at: try XCTUnwrap(player.player?.currentTime().seconds)), 76, name)
            XCTAssertEqual(player.timecode.frame(at: player.clock.time), 76)

            player.play(1)
            try await settle(player)
            XCTAssertGreaterThan(player.clock.time, player.timecode.seconds(ofFrame: 80))
            player.shuttle(-1)
            let from = player.now
            try await settle(player)
            XCTAssertLessThan(player.now, from)
            player.pause()

            player.seek(to: 5.5)
            player.play(1)
            for _ in 0..<40 where player.isPlaying { try await Task.sleep(nanoseconds: 100_000_000) }
            XCTAssertFalse(player.isPlaying, "Stops at the end")
            let av = try XCTUnwrap(player.player)
            player.play(1)
            player.close()
            XCTAssertNil(player.player)
            XCTAssertNil(av.currentItem)
            XCTAssertEqual(av.rate, 0)
        }
    }

    func testPlayingBackwardsStopsAtTheStart() async throws {
        let player = try await open("a.mp4", ["-c:v", "libx264", "-preset", "ultrafast", "-g", "24", "-pix_fmt", "yuv420p"], rate: "24")
        XCTAssertEqual(player.source, .video)
        // From inside the film, faster than it plays, and from the start itself.
        for (from, rate) in [(1.5, -1), (3, -4), (0, -1)] as [(Double, Float)] {
            player.seek(to: from)
            try await settle(player)
            player.play(rate)
            for _ in 0..<60 where player.isPlaying { try await Task.sleep(nanoseconds: 100_000_000) }
            try await settle(player)
            XCTAssertFalse(player.isPlaying)
            XCTAssertEqual(player.clock.time, 0, "from \(from) at \(rate)")
        }
        player.close()
    }

    func testAFilmMacOSCantPlayShowsStills() async throws {
        let player = try await open("a.mkv", ["-c:v", "ffv1"], rate: "25")
        XCTAssertEqual(player.source, .stills)
        for _ in 0..<50 where player.still == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        let first = try XCTUnwrap(player.still)
        player.seek(to: 3)
        for _ in 0..<50 where player.still === first { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertFalse(player.still === first)
        player.play(1)
        try await settle(player)
        XCTAssertGreaterThan(player.clock.time, 3.3)
        player.close()
        let stopped = player.clock.time
        try await settle(player)
        XCTAssertEqual(player.clock.time, stopped)
    }

    func testAMissingFilmSaysSo() async throws {
        let (_, model) = try coordinator()
        model.player.open(ffmpeg: nil, canTonemap: false)
        for _ in 0..<50 where model.player.source == .opening { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(model.player.source, .missing)
    }
}
