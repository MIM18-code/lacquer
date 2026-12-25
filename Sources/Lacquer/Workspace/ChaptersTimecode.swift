import Foundation

/// Counts a film's frames and writes them as timecode.
///
/// 23.976 film is labelled as if it ran at 24, so an hour of timecode takes
/// 3.6 seconds longer than an hour. 29.97 and 59.94 use drop-frame labels
/// (a semicolon before the frames), which skip numbers to keep to the clock.
struct FilmTimecode: Equatable, Sendable {
    /// Frames counted in each second of timecode.
    let nominal: Int
    /// Frames that really pass each second.
    let exact: Double
    let dropsFrames: Bool

    /// Hours, minutes, seconds and frames as written.
    struct Fields: Equatable, Sendable {
        var hours = 0, minutes = 0, seconds = 0, frames = 0
    }

    init(frameRate: Double) {
        let known = [24_000.0 / 1001, 24, 25, 30_000.0 / 1001, 30, 48_000.0 / 1001, 48, 50,
                     60_000.0 / 1001, 60, 120_000.0 / 1001, 120]
        // A phone clip averages a hair off its real rate.
        let nearest = known.min { abs($0 - frameRate) < abs($1 - frameRate) }!
        exact = abs(nearest - frameRate) < 0.01 ? nearest : (frameRate.isFinite && frameRate >= 1 ? frameRate : 24)
        nominal = max(1, Int(exact.rounded()))
        dropsFrames = nominal % 30 == 0 && abs(exact - Double(nominal)) > 0.001 && abs(nearest - frameRate) < 0.01
    }

    /// Labels skipped at the start of each minute, except every tenth.
    private var dropped: Int { dropsFrames ? nominal / 15 : 0 }

    /// The frame on screen at a moment. Times read from files are rounded to
    /// the millisecond, so one a hair before a frame's start counts as that frame.
    func frame(at seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return max(0, Int((seconds * exact + 0.05).rounded(.down)))
    }

    func nearestFrame(to seconds: Double) -> Int {
        guard seconds.isFinite else { return 0 }
        return max(0, Int((seconds * exact).rounded()))
    }

    func seconds(ofFrame frame: Int) -> Double { Double(frame) / exact }

    /// The start of the nearest frame.
    func snapped(_ seconds: Double) -> Double { self.seconds(ofFrame: nearestFrame(to: seconds)) }

    func lastFrame(duration: Double) -> Int { max(0, Int((duration * exact - 0.05).rounded(.up)) - 1) }

    // MARK: Labels

    func string(at seconds: Double) -> String { string(frame: frame(at: seconds)) }

    func string(frame: Int, drop: Bool = true) -> String {
        let f = fields(ofFrame: frame, drop: drop)
        return String(format: "%02d:%02d:%02d%@%02d", f.hours, f.minutes, f.seconds, drop && dropsFrames ? ";" : ":", f.frames)
    }

    func fields(ofFrame frame: Int, drop: Bool = true) -> Fields {
        var label = max(0, frame)
        if drop, dropsFrames {
            let perMinute = nominal * 60 - dropped
            let perTen = perMinute * 10 + dropped
            let tens = label / perTen, rest = label % perTen
            label += 9 * dropped * tens
            if rest >= nominal * 60 { label += dropped * (1 + (rest - nominal * 60) / perMinute) }
        }
        return Fields(hours: label / (nominal * 3600), minutes: label / (nominal * 60) % 60,
                      seconds: label / nominal % 60, frames: label % nominal)
    }

    /// The frame a label names. `drop` false reads it as non-drop, which a
    /// 29.97 timeline can also use.
    func frame(_ f: Fields, drop: Bool = true) -> Int {
        let minutes = f.hours * 60 + f.minutes
        let label = (minutes * 60 + f.seconds) * nominal + f.frames
        guard drop, dropsFrames else { return label }
        // 00:01:00;00 and ;01 don't exist; the frame after 00:00:59;29 is ;02.
        let missing = f.seconds == 0 && f.minutes % 10 != 0 && f.frames < dropped
        return label + (missing ? dropped - f.frames : 0) - dropped * (minutes - minutes / 10)
    }

    /// Reads what someone types into a timecode field: 12:30, 1:02:10:12,
    /// 12:30.5, or digits alone filled in from the right as Resolve and
    /// Premiere do (1000 is ten seconds). nil when it isn't a time.
    func typedFrame(_ text: String) -> Int? { typedFields(text).map { frame($0) } }

    /// The same before it's counted in frames, for a list that isn't drop-frame.
    func typedFields(_ text: String) -> Fields? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 16 else { return nil }
        if text.allSatisfy(\.isASCIINumber) {
            guard let value = Int(text), text.count <= 8 else { return nil }
            return Fields(hours: value / 1_000_000, minutes: value / 10_000 % 100,
                          seconds: value / 100 % 100, frames: value % 100)
        }
        var whole = text, fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            whole = String(text[..<dot])
            guard let value = Double("0" + text[dot...]) else { return nil }
            fraction = value
        }
        let parts = whole.split(separator: ":", omittingEmptySubsequences: false)
            .flatMap { $0.split(separator: ";", omittingEmptySubsequences: false) }
        guard (2...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIINumber) }) else { return nil }
        let n = parts.compactMap { Int($0) }
        guard n.count == parts.count, n[0] < 1000 else { return nil }
        var f = Fields()
        switch n.count {
        case 4: f = Fields(hours: n[0], minutes: n[1], seconds: n[2], frames: n[3])
        case 3: f = Fields(hours: n[0], minutes: n[1], seconds: n[2], frames: Int(fraction * Double(nominal)))
        default: f = Fields(hours: n[0] / 60, minutes: n[0] % 60, seconds: n[1], frames: Int(fraction * Double(nominal)))
        }
        guard f.minutes < 60, f.seconds < 60, f.frames < nominal, n.count < 4 || fraction == 0 else { return nil }
        return f
    }
}

extension Character {
    var isASCIINumber: Bool { isASCII && isNumber }
}
