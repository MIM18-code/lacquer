import Foundation

/// The rules for changing a film's chapter marks. Marks sit on frame
/// starts, stay in order at least half a second apart, and the first is
/// always at 0 because players start the film there.
struct ChapterMarks {
    let duration: Double
    let timecode: FilmTimecode

    /// Closest two marks can be: a disc can only jump to about this precisely.
    static let gap = 0.5

    init(duration: Double, frameRate: Double) {
        self.duration = duration
        timecode = FilmTimecode(frameRate: frameRate)
    }

    init(_ info: MediaInfo) { self.init(duration: info.pictureDuration, frameRate: info.frameRate) }

    enum Problem: LocalizedError, Equatable {
        case tooClose(String), pastEnd(String), firstStays, notATime(String)

        var errorDescription: String? {
            switch self {
            case .tooClose(let at): return "There's already a chapter at \(at). Chapters need at least half a second between them."
            case .pastEnd(let end): return "That's too close to the end of the film, or past it. The film ends at \(end)."
            case .firstStays: return "The first chapter always starts with the film."
            case .notATime(let text): return "“\(text)” isn't a time. Type one like 12:30 or 1:02:10:00."
            }
        }
    }

    /// The chapter playing at a moment.
    static func index(at seconds: Double, in list: [DiscChapter]) -> Int? {
        // A frame's start can come back from the player a rounding error early.
        list.lastIndex { $0.time <= seconds + 0.001 } ?? (list.isEmpty ? nil : 0)
    }

    /// Frames the mark at `index` can sit on without meeting its neighbours.
    func room(for index: Int, in list: [DiscChapter]) -> ClosedRange<Int> {
        guard index > 0 else { return 0...0 }
        let from = Int(((list[index - 1].time + Self.gap) * timecode.exact - 0.001).rounded(.up))
        let end = index + 1 < list.count ? list[index + 1].time : duration
        let to = Int(((end - Self.gap) * timecode.exact + 0.001).rounded(.down))
        return from...max(from, to)
    }

    /// Dragging: the mark follows as far as it can go.
    func dragged(_ index: Int, to seconds: Double, in list: [DiscChapter]) -> [DiscChapter] {
        guard index > 0, list.indices.contains(index) else { return list }
        let room = room(for: index, in: list)
        var result = list
        result[index].time = timecode.seconds(ofFrame: min(max(timecode.nearestFrame(to: seconds), room.lowerBound), room.upperBound))
        return result
    }

    /// A new chapter on the frame at `seconds`, and where it went.
    func adding(at seconds: Double, to list: [DiscChapter]) throws -> (list: [DiscChapter], index: Int) {
        // With no chapters yet, the film's start needs one too.
        let base = list.isEmpty ? [DiscChapter(time: 0)] : list
        let time = timecode.seconds(ofFrame: timecode.frame(at: seconds))
        if list.isEmpty, time < Self.gap { return (base, 0) }
        try check(time, against: base)
        let index = base.firstIndex { $0.time > time } ?? base.count
        var result = base
        result.insert(DiscChapter(time: time), at: index)
        return (result, index)
    }

    /// A typed time can move a chapter anywhere, past its neighbours too.
    func setting(_ index: Int, toFrame frame: Int, in list: [DiscChapter]) throws -> (list: [DiscChapter], index: Int) {
        guard list.indices.contains(index) else { return (list, index) }
        guard frame != timecode.frame(at: list[index].time) else { return (list, index) }
        guard index > 0 else { throw Problem.firstStays }
        var result = list
        var chapter = result.remove(at: index)
        chapter.time = timecode.seconds(ofFrame: frame)
        try check(chapter.time, against: result)
        let place = result.firstIndex { $0.time > chapter.time } ?? result.count
        result.insert(chapter, at: place)
        return (result, place)
    }

    /// The first chapter can only go when it's the last one left.
    func canDelete(_ index: Int, in list: [DiscChapter]) -> Bool {
        list.indices.contains(index) && (index > 0 || list.count == 1)
    }

    private func check(_ time: Double, against list: [DiscChapter]) throws {
        // Half a frame of slack, so a gap of exactly half a second passes.
        let gap = Self.gap - 0.5 / timecode.exact
        guard time <= duration - gap else { throw Problem.pastEnd(timecode.string(frame: timecode.lastFrame(duration: duration))) }
        if let near = list.first(where: { abs($0.time - time) < gap }) {
            throw Problem.tooClose(timecode.string(at: near.time))
        }
    }

    // MARK: Filling the list

    /// Every so many minutes of timecode, so the marks read 00:05:00:00.
    /// Leaves out one in the film's last five seconds.
    func every(minutes: Int) -> [DiscChapter] {
        guard minutes > 0, duration > 0 else { return [] }
        var result = [DiscChapter(time: 0)]
        while true {
            let m = result.count * minutes
            let time = timecode.seconds(ofFrame: timecode.frame(.init(hours: m / 60, minutes: m % 60)))
            guard time < duration - 5 else { return result }
            result.append(DiscChapter(time: time))
        }
    }

    /// `count` chapters of the same length, or as many as fit.
    func evenly(_ count: Int) -> [DiscChapter] {
        let fits = min(count, Int(duration))
        guard fits > 0 else { return duration > 0 && count > 0 ? [DiscChapter(time: 0)] : [] }
        return (0..<fits).map { DiscChapter(time: timecode.snapped(duration * Double($0) / Double(fits))) }
    }

    /// The film time a chapter's picture comes from: the chosen frame, or a
    /// second in, where the menu takes it.
    func picture(of chapter: DiscChapter) -> Double {
        chapter.frame ?? min(chapter.time + MenuRenderer.thumbnailOffset, max(chapter.time, duration - 0.5))
    }

    // MARK: Copying the list

    /// One chapter a line. With frames it imports back exactly; without, it's
    /// the form a YouTube description uses.
    func text(_ list: [DiscChapter], frames: Bool) -> String {
        list.enumerated().map { i, c in
            if frames { return c.name.isEmpty ? timecode.string(at: c.time) : "\(timecode.string(at: c.time)) \(c.name)" }
            let s = Int(c.time + 0.05)
            let clock = duration >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                         : String(format: "%d:%02d", s / 60, s % 60)
            return "\(clock) \(c.name.isEmpty ? "Scene \(i + 1)" : c.name)"
        }.joined(separator: "\n")
    }
}
