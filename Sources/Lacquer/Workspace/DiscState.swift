import Foundation

// What the window says about a disc, worked out away from the views.

/// A disc's name in the interface: its master's file name without the extension.
extension EncodeJob {
    var name: String { inputURL.deletingPathExtension().lastPathComponent }
}

/// The one line under a disc's name in the list: whatever is most useful to
/// know about it right now.
struct DiscStateLine: Equatable {
    var text: String
    var mark: StatusMark?
    /// The whole story, for the tooltip, when `text` is a short form of it.
    var detail: String?

    static func make(job: EncodeJob, plan: EncodePlan, settings: EncodeSettings, now: Date) -> DiscStateLine {
        switch job.status {
        case .pending:
            return waiting(plan: plan, settings: settings)
        case .running:
            var parts = ["\(Int(job.progress * 100))%", job.stage.listName]
            if let left = EncodeTiming.remaining(job, now: now) { parts.append("\(EncodeTiming.short(left)) left") }
            return DiscStateLine(text: parts.joined(separator: " · "))
        case .done:
            return DiscStateLine(text: "Done · \((job.startedOutputMode ?? settings.outputMode).rowName)", mark: .done)
        case .failed:
            let reason = job.errorMessage ?? "The encode failed."
            return DiscStateLine(text: firstSentence(reason), mark: .blocked, detail: reason)
        case .cancelled:
            return DiscStateLine(text: "Stopped", mark: .stopped, detail: "The partial disc was deleted. Retry to run it again.")
        }
    }

    private static func waiting(plan: EncodePlan, settings: EncodeSettings) -> DiscStateLine {
        let disc = settings.discSize
        let percent = Int((Double(plan.estimatedBytes) / Double(disc.capacityBytes) * 100).rounded())
        let size = settings.outputMode == .m2tsOnly ? "About \(formatGB(plan.estimatedBytes))"
                                                    : "Fills \(percent)% of \(disc.shortName)"
        // The first of the most serious ones.
        guard let level = plan.worstLevel, level > .info,
              let worst = plan.warnings.first(where: { $0.level == level }) else { return DiscStateLine(text: size) }
        return DiscStateLine(text: worst.short, mark: StatusMark(level),
                             detail: level == .blocking ? worst.text : "\(size). \(worst.text)")
    }

    /// Up to the first full stop that ends a sentence, so one inside a file
    /// name doesn't cut it short.
    static func firstSentence(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        guard let end = line.range(of: ". ") else {
            return line.hasSuffix(".") ? String(line.dropLast()) : line
        }
        return String(line[..<end.lowerBound])
    }
}

extension EncodeStage {
    /// The stage in one word, for the disc list.
    var listName: String {
        switch self {
        case .checking, .idle: return "Checking"
        case .encodingVideo: return "Video"
        case .encodingAudio: return "Audio"
        case .encodingExtra(let n, let count): return count == 1 ? "Extra" : "Extra \(n) of \(count)"
        case .muxing: return "Authoring"
        case .done: return "Done"
        case .failed: return "Failed"
        }
    }
}

enum EncodeTiming {
    static func elapsed(_ job: EncodeJob, now: Date) -> TimeInterval? {
        job.startedAt.map { max(0, now.timeIntervalSince($0)) }
    }

    /// nil until enough has been encoded to judge the speed by.
    static func remaining(_ job: EncodeJob, now: Date) -> TimeInterval? {
        guard let elapsed = elapsed(job, now: now), job.progress >= 0.02, job.progress < 1 else { return nil }
        return elapsed * (1 - job.progress) / job.progress
    }

    /// "1h 11m", "9m", "under a minute".
    static func short(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under a minute" }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// How a disc's space is shared out. The parts always add up to
/// `totalBytes`: the disc's size, or what the contents need when that's more.
struct DiscGauge: Equatable {
    enum Kind: String, CaseIterable {
        case film = "Film", extras = "Extras", menu = "Menu", free = "Free"
    }

    struct Part: Equatable, Identifiable {
        var kind: Kind
        var bytes: Int64
        var id: Kind { kind }
    }

    var parts: [Part]
    var totalBytes: Int64
    var capacityBytes: Int64
    var verdict: String
    var mark: StatusMark

    init(plan: EncodePlan, disc: DiscSize) {
        let used = plan.filmBytes + plan.extrasBytes + plan.menuBytes
        capacityBytes = disc.capacityBytes
        totalBytes = max(used, capacityBytes)
        parts = [Part(kind: .film, bytes: plan.filmBytes),
                 Part(kind: .extras, bytes: plan.extrasBytes),
                 Part(kind: .menu, bytes: plan.menuBytes),
                 Part(kind: .free, bytes: totalBytes - used)]
            .filter { $0.bytes > 0 }
        if !plan.fitsOnDisc {
            verdict = "Won't fit on \(disc.shortName)"
            mark = .blocked
        } else if plan.videoBitrate < BluRayEncoder.videoBitrateQualityFloor {
            verdict = "Fits on \(disc.shortName), but compression may show"
            mark = .caution
        } else if plan.videoBitrate < Self.excellentBitrate {
            verdict = "Fits on \(disc.shortName) with good picture quality"
            mark = .done
        } else {
            verdict = "Fits on \(disc.shortName) with excellent picture quality"
            mark = .done
        }
    }

    /// From here up, two-pass H.264 has bits to spare at 1080p.
    static let excellentBitrate = 18_000_000
}

/// The line under the disc list: "1 encoding · 2 waiting · 1 failed",
/// leaving out what there's none of.
struct QueueSummary: Equatable {
    struct Part: Equatable {
        var text: String
        var isProblem = false
    }

    var parts: [Part] = []
    /// What the waiting discs will take up when they're done.
    var bytesToWrite: Int64 = 0

    init(jobs: [EncodeJob], plan: (EncodeJob) -> EncodePlan) {
        var blocked = 0
        for job in jobs where job.status == .pending {
            let plan = plan(job)
            if plan.isBlocked { blocked += 1 } else { bytesToWrite += plan.estimatedBytes }
        }
        func count(_ status: JobStatus) -> Int { jobs.filter { $0.status == status }.count }
        func add(_ n: Int, _ word: String, problem: Bool = false) {
            if n > 0 { parts.append(Part(text: "\(n) \(word)", isProblem: problem)) }
        }
        add(count(.running), "encoding")
        add(count(.pending) - blocked, "waiting")
        add(blocked, "won't fit", problem: true)
        add(count(.failed), "failed", problem: true)
        add(count(.cancelled), "stopped")
        add(count(.done), "done")
    }

    var text: String { parts.map(\.text).joined(separator: " · ") }
}

extension WorkspaceTab {
    /// Menus and extras only exist while the menu feature is on.
    static var available: [WorkspaceTab] {
        Features.discMenus ? allCases : [.disc, .chapters]
    }

    /// The count beside the tab's name; nil when there's nothing to count.
    func count(chapters: Int, extras: Int) -> Int? {
        switch self {
        case .chapters: return chapters > 0 ? chapters : nil
        case .extras: return extras > 0 ? extras : nil
        case .disc, .menu: return nil
        }
    }
}
