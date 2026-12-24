import Foundation

/// Reads whatever subtitle text a person has and writes the plain SubRip
/// file tsMuxeR wants. tsMuxeR stops at the first thing it doesn't expect,
/// and it only sees the file at the mux, after hours of encoding.
enum SubtitlePrep {
    struct Cue: Equatable {
        /// Milliseconds.
        var start: Int
        var end: Int
        var text: [String]
    }

    /// Subtitle files from Windows tools are often UTF-16 or Windows-1252.
    /// tsMuxeR reads UTF-8.
    static func utf8Text(from data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        if let s = String(data: data, encoding: .utf8) { return s }
        return String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    private static let timing: NSRegularExpression = {
        let time = #"(?:(\d+):)?(\d{1,2}):(\d{1,2})(?:[.,](\d{1,3}))?"#
        return try! NSRegularExpression(pattern: #"^\s*"# + time + #"\s*-->\s*"# + time)
    }()

    private static func times(in line: String) -> (start: Int, end: Int)? {
        guard line.contains("-->"),
              let m = timing.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { return nil }
        func field(_ i: Int) -> String? { Range(m.range(at: i), in: line).map { String(line[$0]) } }
        func time(_ i: Int) -> Int {
            func n(_ s: String?) -> Int { s.flatMap { Int($0) } ?? 0 }
            // ",5" is half a second, as in any decimal.
            let ms = (field(i + 3) ?? "").padding(toLength: 3, withPad: "0", startingAt: 0)
            return ((n(field(i)) * 60 + n(field(i + 1))) * 60 + n(field(i + 2))) * 1000 + n(ms)
        }
        return (time(1), time(5))
    }

    /// The cues in SubRip or WebVTT text. Forgives missing numbers, blank
    /// lines inside a cue, old Mac line ends and WebVTT's extras. A cue with
    /// no words, or no time on screen, is left out.
    static func cues(in text: String) -> [Cue] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        // In WebVTT a blank line always ends the cue: notes and styles follow.
        let isWebVTT = lines.first?.hasPrefix("WEBVTT") ?? false
        let starts = lines.indices.filter { times(in: lines[$0]) != nil }
        return starts.enumerated().compactMap { n, at in
            guard let (start, end) = times(in: lines[at]) else { return nil }
            var body = Array(lines[(at + 1)..<(n + 1 < starts.count ? starts[n + 1] : lines.count)])
            if isWebVTT {
                body = Array(body.prefix { !isBlank($0) })
            } else if n + 1 < starts.count, let last = body.last, Int(last.trimmingCharacters(in: .whitespaces)) != nil {
                body.removeLast()  // the next cue's number
            }
            body = body.map { plain($0, isWebVTT: isWebVTT) }
            body.removeAll(where: isBlank)
            return body.isEmpty || end <= start ? nil : Cue(start: start, end: end, text: body)
        }
    }

    /// A line without the marks tsMuxeR would put on screen as they're
    /// written: SubRip's {\an8}, and WebVTT's voices, classes and entities.
    /// It draws <i>, <b> and <u> itself.
    private static func plain(_ line: String, isWebVTT: Bool) -> String {
        func cut(_ s: String, _ pattern: String, to with: String = "") -> String {
            s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        let line = cut(line, #"\{\\[^}]*\}"#)
        guard isWebVTT else { return line }
        let tagged = cut(cut(line, #"<([biu])[.\s][^>]*>"#, to: "<$1>"), #"<(?!/?[biu]>)[^>]*>"#)
        return [("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&lrm;", ""), ("&rlm;", ""), ("&amp;", "&")]
            .reduce(tagged) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    static func srt(_ cues: [Cue]) -> String {
        func stamp(_ ms: Int) -> String {
            String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
        }
        return cues.enumerated().map { i, cue in
            "\(i + 1)\n\(stamp(cue.start)) --> \(stamp(cue.end))\n\(cue.text.joined(separator: "\n"))\n\n"
        }.joined()
    }

    /// Throws, in words for the person who picked the file, when there's
    /// nothing in it to show.
    static func read(_ file: URL) throws -> [Cue] {
        guard let text = utf8Text(from: try Data(contentsOf: file)) else {
            throw EncodePipeline.PipelineError.preflight("“\(file.lastPathComponent)” can't be read as text.")
        }
        let cues = cues(in: text)
        guard !cues.isEmpty else {
            throw EncodePipeline.PipelineError.preflight(
                "“\(file.lastPathComponent)” has no subtitles in it that Lacquer can read. It takes .srt and .vtt files, where each line has a start and end time.")
        }
        return cues
    }

    static func writeSRT(from file: URL, to dest: URL) throws {
        try srt(read(file)).write(to: dest, atomically: true, encoding: .utf8)
    }
}
