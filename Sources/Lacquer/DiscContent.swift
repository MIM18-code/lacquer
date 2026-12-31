import Foundation

// What goes on a disc besides the film itself: chapters with names, and
// extras (bonus films reached from the menu).

/// One chapter of the film. The time is the Blu-ray chapter mark; the name
/// and picture only appear on the menu's scene pages, since Blu-ray
/// chapters themselves have no names.
struct DiscChapter: Codable, Equatable, Sendable {
    /// Seconds from the start of the film.
    var time: Double
    /// Blank shows "Scene N".
    var name: String = ""
    /// Film time of the scene's thumbnail. nil: a second into the chapter.
    var frame: Double?

    /// Longest name kept; the menu tile shortens what doesn't fit.
    static let maxNameLength = 60

    /// Closest a chapter can be to the next one or to the end of the film.
    /// Closer marks would land on the same second-long GOP, and nothing
    /// plays after one at the very end.
    static let gap = 0.5

    /// Whether `seconds` between two marks is enough. Marks sit on frames,
    /// so half a second can come out a rounding error short.
    static func isGap(_ seconds: Double) -> Bool { seconds > gap - 0.001 }

    /// Whether a disc can have a chapter at `time`.
    static func fits(_ time: Double, duration: Double) -> Bool { time == 0 || isGap(duration - time) }

    /// In time order, inside the film, one per time, starting at 0: what a
    /// disc playlist needs. An empty list stays empty (no chapters).
    static func normalized(_ chapters: [DiscChapter], duration: Double) -> [DiscChapter] {
        var kept = chapters
            .filter { $0.time.isFinite && $0.time >= 0 && fits($0.time, duration: duration) }
            .sorted { $0.time < $1.time }
        guard !kept.isEmpty else { return [] }
        if kept[0].time > 0 {
            // Players start the film at the first mark, so there has to be one at 0.
            if !isGap(kept[0].time) { kept[0].time = 0 } else { kept.insert(DiscChapter(time: 0), at: 0) }
        }
        var result: [DiscChapter] = []
        for c in kept {
            if let last = result.last, !isGap(c.time - last.time) {
                if last.name.isEmpty { result[result.count - 1].name = c.name }
                if last.frame == nil { result[result.count - 1].frame = c.frame }
                continue
            }
            result.append(c)
        }
        return result
    }

    /// Every `interval` seconds, leaving out one that would fall in the
    /// film's last five seconds.
    static func every(_ interval: Double, duration: Double) -> [DiscChapter] {
        guard duration > 0, interval >= 1 else { return [] }
        var result = [DiscChapter(time: 0)]
        var t = interval
        while t < duration - 5 {
            result.append(DiscChapter(time: t))
            t += interval
        }
        return result
    }
}

/// A bonus film on the disc: a trailer, deleted scenes, a making-of. Each
/// becomes its own title, reached from the menu's Extras page.
struct DiscExtra: Identifiable, Equatable, Sendable {
    let id: UUID
    var url: URL
    var name: String
    var mediaInfo: MediaInfo
    var audioSource: AudioSource
    /// Time of its thumbnail; nil picks one a quarter of the way in.
    var frame: Double?

    init(id: UUID = UUID(), url: URL, mediaInfo: MediaInfo, name: String? = nil, frame: Double? = nil) {
        self.id = id
        self.url = url
        self.mediaInfo = mediaInfo
        self.name = name ?? MenuTemplate.titleGuess(for: url)
        self.audioSource = AudioStreamPicker.bestSource(for: mediaInfo)
        self.frame = frame
    }

    /// tsMuxeR writes nothing for a clip this short.
    var isTooShort: Bool { mediaInfo.pictureDuration < 1 }

    var frameSeconds: Double { min(frame ?? mediaInfo.pictureDuration * 0.25, max(0, mediaInfo.pictureDuration - 0.5)) }
}

/// An extra as written to queue.json; its media info is probed again.
struct SavedExtra: Codable, Equatable, Sendable {
    var path: String
    var name: String
    var frame: Double?
    /// Optional, so a queue saved by an older version still reads.
    var audioSource: AudioSource?

    init(_ extra: DiscExtra) {
        path = extra.url.path
        name = extra.name
        frame = extra.frame
        audioSource = extra.audioSource
    }

    /// The extra again, on freshly probed media info. A soundtrack the file
    /// no longer has falls back to the best guess.
    func restored(with info: MediaInfo) -> DiscExtra {
        var extra = DiscExtra(url: URL(fileURLWithPath: path), mediaInfo: info, name: name, frame: frame)
        if let audioSource, info.audioOptions.contains(where: { $0.source == audioSource }) { extra.audioSource = audioSource }
        return extra
    }
}

/// An extra on a drive that wasn't connected when the disc came back, or
/// one that couldn't be read then. It isn't on the disc, but it's saved with
/// it until it can be.
struct OfflineExtra: Equatable, Sendable {
    var saved: SavedExtra
    /// The disc's extras that come before it.
    var after: [DiscExtra.ID]
    /// The file is there, and isn't a movie yet: it may still be exporting.
    var isUnreadable = false

    var url: URL { URL(fileURLWithPath: saved.path) }

    /// Where it goes in `extras`, which may have been reordered or lost some.
    func place(in extras: [DiscExtra]) -> Int {
        (extras.lastIndex { after.contains($0.id) } ?? -1) + 1
    }
}

/// Everything a menu is laid out from besides its design.
struct MenuContent: Equatable, Sendable {
    var chapters: [DiscChapter] = []
    var extras: [MenuExtra] = []
    var hasSubtitles = false

    struct MenuExtra: Equatable, Sendable {
        var name: String
        var film: URL
        var duration: Double
        var frame: Double
        var hdrTransfer: String?
        var deinterlace = false
    }

    static func extras(_ list: [DiscExtra], canTonemap: Bool) -> [MenuExtra] {
        list.map {
            MenuExtra(name: $0.name, film: $0.url, duration: $0.mediaInfo.duration, frame: $0.frameSeconds,
                      hdrTransfer: $0.mediaInfo.isHDR && canTonemap ? $0.mediaInfo.colorTransfer : nil,
                      deinterlace: $0.mediaInfo.sourceIsInterlaced)
        }
    }
}
