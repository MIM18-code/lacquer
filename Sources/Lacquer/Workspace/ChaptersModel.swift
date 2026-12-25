import AppKit
import Combine
import SwiftUI

/// One disc's chapters being edited: the player, the marks and every
/// change to them. Changes go through the coordinator, so they undo and are
/// saved with the queue.
@MainActor
final class ChaptersModel: ObservableObject {
    /// A line shown for a few seconds after something happened or couldn't.
    struct Notice: Equatable {
        var text: String
        var isProblem: Bool
    }

    let jobID: UUID
    let film: URL
    let info: MediaInfo
    let marks: ChapterMarks
    let player: FilmPlayer
    private let coordinator: EncodeCoordinator

    /// The chapter the playhead is in. It's the one keys and buttons act on.
    @Published private(set) var current: Int?
    @Published private(set) var notice: Notice?
    /// The list as it would be if the mark being dragged were let go here.
    @Published private(set) var dragged: (index: Int, list: [DiscChapter], from: [DiscChapter])?
    @Published var timeline: ChaptersTimeline.Scale
    /// What the Fill panel offers, kept while the disc is open.
    @Published var fillMinutes = 5
    @Published var fillCount = 12

    private var clockWatch: AnyCancellable?
    private var noticeTimer: Task<Void, Never>?
    private var numbered: (times: [Double], ids: [Int], last: Int) = ([], [], 0)
    private var isPressed = false
    /// What's under the mouse keeps still until its click is done.
    private var isHeld = false
    private var typedTime: (id: Int, text: String, was: String)?
    private var isTimeWaiting = false
    /// What's typed in the playhead's time so far.
    var typedPlayhead: String?
    var pasteboard = NSPasteboard.general

    init(job: EncodeJob, coordinator: EncodeCoordinator) {
        jobID = job.id
        film = job.inputURL
        info = job.mediaInfo
        marks = ChapterMarks(job.mediaInfo)
        player = FilmPlayer(film: job.inputURL, info: job.mediaInfo)
        timeline = .init(duration: job.mediaInfo.pictureDuration)
        self.coordinator = coordinator
        clockWatch = player.clock.$time.sink { [weak self] time in
            guard let self, !self.isHeld else { return }
            self.follow(time)
        }
    }

    private func follow(_ time: Double) {
        updateCurrent(at: time)
        // Someone looking at another part of the film stays there while it plays.
        guard !player.clock.isRunning || timeline.shows(player.clock.time) else { return }
        var scale = timeline
        scale.reveal(time)
        // Publishing redraws the tab, so not on every tick of the clock.
        if scale != timeline { timeline = scale }
    }

    var timecode: FilmTimecode { marks.timecode }
    private var job: EncodeJob? { coordinator.jobs.first { $0.id == jobID } }
    var isEditable: Bool { job?.status.isEditable ?? false }
    /// Whether the disc uses the queue's setting rather than chapters of its own.
    var isFollowing: Bool { job?.chapters == nil }
    var list: [DiscChapter] {
        let saved = saved
        // Undo works during a drag too, and takes the chapters it started from.
        guard let dragged, dragged.from == saved else { return saved }
        return dragged.list
    }
    private var saved: [DiscChapter] { job.map(coordinator.chapters(for:)) ?? [] }

    /// A number for each chapter in the list. It stays with a chapter that
    /// moves, and so do its row, the cursor in it and what's typed there.
    var ids: [Int] {
        let times = list.map(\.time)
        guard times != numbered.times else { return numbered.ids }
        var before = Dictionary(zip(numbered.times, numbered.ids), uniquingKeysWith: { first, _ in first })
        var ids = times.map { before.removeValue(forKey: $0) }
        // One gone and one new is a chapter that has another time now.
        if before.count == 1, ids.filter({ $0 == nil }).count == 1, let i = ids.firstIndex(of: nil) { ids[i] = before.first?.value }
        for i in ids.indices where ids[i] == nil {
            numbered.last += 1
            ids[i] = numbered.last
        }
        numbered = (times, ids.compactMap { $0 }, numbered.last)
        return numbered.ids
    }

    /// Where a chapter is in the list now, if it still is.
    func index(of id: Int) -> Int? { ids.firstIndex(of: id) }

    func updateCurrent(at time: Double? = nil) {
        let index = ChapterMarks.index(at: time ?? player.clock.time, in: list)
        if index != current { current = index }
    }

    // MARK: - Messages

    static let hasStarted = "This disc has started, so its chapters can't change."

    func say(_ text: String, isProblem: Bool = false) {
        notice = Notice(text: text, isProblem: isProblem)
        if let window = NSApp?.mainWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        noticeTimer?.cancel()
        noticeTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: isProblem ? 8_000_000_000 : 5_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    func dismissNotice() { notice = nil }

    private func commit(_ list: [DiscChapter], _ action: String, merging key: String? = nil) {
        guard isEditable else { return }
        let wasFollowing = isFollowing
        guard list != saved else { return }
        _ = ids
        coordinator.setChapters(list, for: jobID, action: action, merging: key)
        _ = ids  // Each change by itself, or it isn't clear which chapter is which.
        updateCurrent()
        if wasFollowing { say("This disc now has its own chapters. The Every Disc setting no longer changes them.") }
    }

    private func attempt(_ change: () throws -> Void) {
        guard isEditable else { return }
        do {
            try change()
        } catch {
            say(error.localizedDescription, isProblem: true)
            NSSound.beep()
        }
    }

    // MARK: - One chapter

    func add() {
        attempt {
            let result = try marks.adding(at: player.now, to: saved)
            commit(result.list, "Add Chapter")
        }
    }

    func delete(_ index: Int) {
        guard marks.canDelete(index, in: saved) else {
            if isEditable, saved.indices.contains(index) { say(ChapterMarks.Problem.firstStays.localizedDescription, isProblem: true) }
            return
        }
        var list = saved
        list.remove(at: index)
        commit(list, "Delete Chapter")
    }

    func rename(_ index: Int, to name: String) {
        guard saved.indices.contains(index) else { return }
        var list = saved
        list[index].name = String(name.prefix(DiscChapter.maxNameLength))
        commit(list, "Rename Chapter", merging: "chapter-name-\(index)")
    }

    /// - Parameter showing: Whether the player goes there too.
    func setTime(_ index: Int, to text: String, showing: Bool = true) {
        attempt {
            guard let frame = timecode.typedFrame(text) else { throw ChapterMarks.Problem.notATime(text) }
            let result = try marks.setting(index, toFrame: frame, in: saved)
            guard result.list != saved else { return }
            commit(result.list, "Change Chapter Time")
            if showing { player.seek(to: result.list[result.index].time) }
        }
    }

    // MARK: - Typing a time, and the click that ends it

    /// What's in a row's time so far; nil when it's as it was.
    func typing(_ text: String?, for id: Int, was: String) {
        if let text {
            typedTime = (id, text, was)
        } else if typedTime?.id == id, !isPressed {
            typedTime = nil
        }
    }

    /// The typing ended. If a click did that, the click goes first, on the
    /// list and the frame that were on screen.
    func typingEnded(byReturn: Bool) {
        if isPressed { isTimeWaiting = true } else { setTypedTime(showing: byReturn) }
    }

    /// Before a click does anything. One outside the tab can start the disc
    /// or leave it, so a typed time counts right away.
    func pressBegan(inTab: Bool) {
        isHeld = inTab && typedPlayhead != nil
        goToTyped()  // The click may be on Add Chapter.
        if inTab { isPressed = true } else { setTypedTime() }
    }

    func pressEnded() {
        isPressed = false
        if isTimeWaiting { setTypedTime() }
        if isHeld {
            isHeld = false
            follow(player.clock.time)
        }
    }

    private func setTypedTime(showing: Bool = false) {
        isTimeWaiting = false
        guard let (id, text, was) = typedTime else { return }
        typedTime = nil
        // Undo or an import can have changed the chapter meanwhile.
        guard let i = index(of: id), saved.indices.contains(i), timecode.string(at: saved[i].time) == was else { return }
        setTime(i, to: text, showing: showing)
    }

    /// The chapter's picture on the menu; nil goes back to a second into
    /// the chapter.
    func setPicture(_ index: Int, to frame: Double?) {
        guard saved.indices.contains(index) else { return }
        var list = saved
        list[index].frame = frame
        commit(list, "Choose Chapter Picture")
    }

    // MARK: - Moving a mark

    func drag(_ index: Int, to seconds: Double) {
        let saved = saved
        guard isEditable, index > 0, saved.indices.contains(index) else { return }
        let list = marks.dragged(index, to: seconds, in: saved)
        dragged = (index, list, saved)
        // The picture follows, so a mark can be placed on a cut by eye.
        player.scrub(to: list[index].time)
        current = index
    }

    func endDrag() {
        guard let moved = dragged else { return }
        dragged = nil
        guard moved.from == saved else { return updateCurrent() }
        commit(moved.list, "Move Chapter")
        player.seek(to: moved.list[moved.index].time)
    }

    /// Moves the current mark by frames, for the keyboard and VoiceOver.
    func nudge(_ frames: Int, _ index: Int? = nil) {
        guard isEditable, let index = index ?? current, saved.indices.contains(index) else { return }
        guard index > 0 else { return say(ChapterMarks.Problem.firstStays.localizedDescription, isProblem: true) }
        let time = timecode.seconds(ofFrame: timecode.frame(at: saved[index].time) + frames)
        let list = marks.dragged(index, to: time, in: saved)
        commit(list, "Move Chapter", merging: "chapter-nudge-\(index)")
        player.seek(to: list[index].time)
    }

    // MARK: - Getting around

    func go(to index: Int) {
        guard list.indices.contains(index) else { return }
        let id = ids[index]
        // Someone who types a chapter's time and goes to it means the new one.
        if typedTime?.id == id { setTypedTime() }
        if let i = self.index(of: id) { player.seek(to: list[i].time) }
    }

    func goToNext() {
        let now = player.now
        if let next = list.firstIndex(where: { $0.time > now + 0.01 }) { go(to: next) }
    }

    func goToPrevious() {
        // While playing, a second of grace so pressing twice gets past a mark.
        let now = player.now - (player.isPlaying ? 1 : 0.01)
        go(to: list.lastIndex { $0.time < now } ?? 0)
    }

    func goToTyped() {
        guard let text = typedPlayhead else { return }
        typedPlayhead = nil
        guard let frame = timecode.typedFrame(text) else {
            return say(ChapterMarks.Problem.notATime(text).localizedDescription, isProblem: true)
        }
        player.seek(to: timecode.seconds(ofFrame: frame))
    }

    // MARK: - The whole list

    /// The new list takes the place of a time that's still to count, too.
    private func replace(with list: [DiscChapter], _ action: String) {
        typedTime = nil
        commit(list, action)
    }

    func fillEvery() { replace(with: marks.every(minutes: fillMinutes), "Fill Chapters") }
    func fillEvenly() { replace(with: marks.evenly(fillCount), "Fill Chapters") }

    func fillFromFile() {
        replace(with: info.chapters.map { DiscChapter(time: timecode.snapped($0.time), name: $0.name) }, "Use Chapters in File")
    }

    func bringIn(_ chapters: [DiscChapter], replacing: Bool) {
        // The queue runs on behind the sheet.
        guard isEditable else { return say(Self.hasStarted, isProblem: true) }
        commit(DiscChapter.normalized((replacing ? [] : saved) + chapters, duration: info.pictureDuration), "Import Chapters")
        player.seek(to: 0)
    }

    func removeAll() { replace(with: [], "Remove Chapters") }

    func followQueue() {
        typedTime = nil
        guard isEditable else { return }
        coordinator.setChapters(nil, for: jobID, action: "Use Every Disc Setting")
        updateCurrent()
    }

    /// The setting for every disc, to finish "The Every Disc setting is …".
    var queueSetting: String {
        switch coordinator.settings.chapters.mode {
        case .none: return "no chapters"
        case .auto5: return "a chapter every 5 minutes"
        case .auto10: return "a chapter every 10 minutes"
        case .custom: return "a typed list of times"
        }
    }

    func copy(frames: Bool) {
        setTypedTime()
        pasteboard.clearContents()
        pasteboard.setString(marks.text(list, frames: frames), forType: .string)
        say(list.count == 1 ? "Copied 1 chapter." : "Copied \(list.count) chapters.")
    }
}
