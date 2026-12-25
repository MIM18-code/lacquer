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
    @Published private(set) var dragged: (index: Int, list: [DiscChapter])?
    @Published var timeline: ChaptersTimeline.Scale
    /// What the Fill panel offers, kept while the disc is open.
    @Published var fillMinutes = 5
    @Published var fillCount = 12

    private var clockWatch: AnyCancellable?
    private var noticeTimer: Task<Void, Never>?
    /// How things were when the mouse button went down. That press can end
    /// typing a time, and then the rows have a new order and the player has
    /// moved before the button under it acts.
    private struct Press {
        var frame: Double
        /// The old place of each chapter, once the typed time has counted.
        var order: [Int]?
    }
    private var press: Press?

    init(job: EncodeJob, coordinator: EncodeCoordinator) {
        jobID = job.id
        film = job.inputURL
        info = job.mediaInfo
        marks = ChapterMarks(job.mediaInfo)
        player = FilmPlayer(film: job.inputURL, info: job.mediaInfo)
        timeline = .init(duration: job.mediaInfo.pictureDuration)
        self.coordinator = coordinator
        clockWatch = player.clock.$time.sink { [weak self] time in
            guard let self else { return }
            self.updateCurrent(at: time)
            // Someone looking at another part of the film stays there while it plays.
            let clock = self.player.clock
            guard !clock.isRunning || self.timeline.shows(clock.time) else { return }
            var scale = self.timeline
            scale.reveal(time)
            // Publishing redraws the tab, so not on every tick of the clock.
            if scale != self.timeline { self.timeline = scale }
        }
    }

    var timecode: FilmTimecode { marks.timecode }
    private var job: EncodeJob? { coordinator.jobs.first { $0.id == jobID } }
    var isEditable: Bool { job?.status.isEditable ?? false }
    /// Whether the disc uses the queue's setting rather than chapters of its own.
    var isFollowing: Bool { job?.chapters == nil }
    var list: [DiscChapter] { dragged?.list ?? saved }
    private var saved: [DiscChapter] { job.map(coordinator.chapters(for:)) ?? [] }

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
        press = nil
        coordinator.setChapters(list, for: jobID, action: action, merging: key)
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

    func mouseWentDown() { press = Press(frame: player.now) }
    func keyWentDown() { press = nil }

    /// The chapter a click on a row is meant for.
    func clicked(_ row: Int) -> Int { press?.order?.firstIndex(of: row) ?? row }

    /// The frame a click on a camera is meant for.
    var clickedFrame: Double {
        guard let press, press.order != nil else { return player.now }
        return press.frame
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

    func setTime(_ index: Int, to text: String) {
        attempt {
            guard let frame = timecode.typedFrame(text) else { throw ChapterMarks.Problem.notATime(text) }
            let result = try marks.setting(index, toFrame: frame, in: saved)
            guard result.list != saved else { return }
            var order = Array(saved.indices)
            order.insert(order.remove(at: index), at: result.index)
            let shown = press?.frame
            commit(result.list, "Change Chapter Time")
            press = shown.map { Press(frame: $0, order: order) }
            player.seek(to: result.list[result.index].time)
        }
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
        guard isEditable, index > 0 else { return }
        let list = marks.dragged(index, to: seconds, in: saved)
        dragged = (index, list)
        // The picture follows, so a mark can be placed on a cut by eye.
        player.scrub(to: list[index].time)
        current = index
    }

    func endDrag() {
        guard let moved = dragged else { return }
        dragged = nil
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
        player.seek(to: list[index].time)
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

    func goToTyped(_ text: String) {
        guard let frame = timecode.typedFrame(text) else {
            return say(ChapterMarks.Problem.notATime(text).localizedDescription, isProblem: true)
        }
        player.seek(to: timecode.seconds(ofFrame: frame))
    }

    // MARK: - The whole list

    func fillEvery() { commit(marks.every(minutes: fillMinutes), "Fill Chapters") }
    func fillEvenly() { commit(marks.evenly(fillCount), "Fill Chapters") }

    func fillFromFile() {
        commit(info.chapters.map { DiscChapter(time: timecode.snapped($0.time), name: $0.name) }, "Use Chapters in File")
    }

    func bringIn(_ chapters: [DiscChapter], replacing: Bool) {
        // The queue runs on behind the sheet.
        guard isEditable else { return say(Self.hasStarted, isProblem: true) }
        commit(DiscChapter.normalized((replacing ? [] : saved) + chapters, duration: info.pictureDuration), "Import Chapters")
        player.seek(to: 0)
    }

    func removeAll() { commit([], "Remove Chapters") }

    func followQueue() {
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
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(marks.text(list, frames: frames), forType: .string)
        say(list.count == 1 ? "Copied 1 chapter." : "Copied \(list.count) chapters.")
    }
}
