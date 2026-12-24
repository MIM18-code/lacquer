import AppKit
import Foundation

/// Reads chapter lists people already have: typed or pasted times, a
/// YouTube description, a spreadsheet, Resolve's "Timeline Markers to EDL",
/// Premiere's marker export, and ffmpeg, OGM and Matroska chapter files.
enum ChapterImport {
    struct Problem: Equatable, Sendable {
        var line: Int
        var reason: String
    }

    enum ImportError: LocalizedError, Equatable {
        case noTimes
        case badLine(Problem)
        case badStart(String)
        case cutsOnly
        case outsideFilm
        case notText
        case damagedXML(Int)

        var errorDescription: String? {
            switch self {
            case .noTimes: return "No chapter times found. Each line needs a time, like 12:30 The Harbor."
            case .badLine(let p): return "Line \(p.line): \(p.reason)"
            case .badStart(let text): return "“\(text)” isn't a timecode. Most timelines start at 01:00:00:00."
            case .cutsOnly:
                return "This EDL lists cuts, not markers. In Resolve, right-click the timeline and choose Timelines > Export > Timeline Markers to EDL."
            case .outsideFilm: return "None of these times fall inside the film. Check the timecode the timeline starts at."
            case .notText: return "That file isn't a chapter list. Use a text, CSV, EDL or XML file."
            case .damagedXML(let line): return "The chapter file is damaged at line \(line)."
            }
        }
    }

    /// What was found in a list, with what was left out and why.
    struct Reading: Equatable, Sendable {
        /// In time order, inside the film. Blank where the list gives no name.
        var chapters: [DiscChapter] = []
        /// Lines whose time can't be used.
        var problems: [Problem] = []
        var notes: [String] = []
        /// Timecode the timeline starts at, taken off every time.
        var start = "00:00:00:00"
    }

    /// The chapters in a list. Throws at the first line that can't be used.
    static func parse(_ text: String, frameRate: Double, duration: Double) throws -> [DiscChapter] {
        let reading = try read(text, frameRate: frameRate, duration: duration)
        if let problem = reading.problems.first { throw ImportError.badLine(problem) }
        guard !reading.chapters.isEmpty else { throw ImportError.outsideFilm }
        return reading.chapters
    }

    /// Reads what it can. `start` is the timecode the timeline starts at;
    /// nil works it out, since most timelines start at 01:00:00:00.
    static func read(_ text: String, frameRate: Double, duration: Double, start: String? = nil) throws -> Reading {
        let timecode = FilmTimecode(frameRate: frameRate)
        let text = tidy(text)
        var found = Found()
        if text.contains("<ChapterAtom") {
            found = try matroska(text)
        } else if text.contains("[CHAPTER]") {
            found = ffmetadata(text)
        } else if text.range(of: #"(?m)^\s*CHAPTER\d+\s*="#, options: .regularExpression) != nil {
            found = ogm(text)
        } else if text.contains("|M:") || text.range(of: #"(?m)^\s*(FCM:|\d{3,}\s+\S+\s+[AV]\S*\s)"#, options: .regularExpression) != nil {
            found = try edl(text)
        } else {
            found = table(text) ?? lines(text)
        }
        return try resolve(found, timecode: timecode, duration: duration, start: start)
    }

    // MARK: - Files

    static let fileExtensions: Set<String> = ["txt", "csv", "tsv", "edl", "xml", "md", "text", "rtf", "ffmeta", "ffmetadata", "chapters", "ogm"]

    /// A file's text whatever it was saved as: UTF-8, UTF-16 (Premiere),
    /// older Mac and Windows encodings, or a TextEdit document.
    static func text(from data: Data) throws -> String {
        guard data.count < 2_000_000 else { throw ImportError.notText }
        if data.starts(with: Data("{\\rtf".utf8)) {
            guard let rich = NSAttributedString(rtf: data, documentAttributes: nil) else { throw ImportError.notText }
            return rich.string
        }
        let head = [UInt8](data.prefix(400))
        if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) {
            guard let text = String(data: data, encoding: .utf16) else { throw ImportError.notText }
            return text
        }
        if head.contains(0) {
            // UTF-16 without a mark: plain text has its zeros all on one side.
            let zeros = (0..<2).map { side in head.indices.filter { $0 % 2 == side && head[$0] == 0 }.count }
            guard min(zeros[0], zeros[1]) == 0, max(zeros[0], zeros[1]) * 3 > head.count,
                  let text = String(data: data, encoding: zeros[0] > 0 ? .utf16BigEndian : .utf16LittleEndian)
            else { throw ImportError.notText }
            return text
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
                ?? String(data: data, encoding: .macOSRoman) else { throw ImportError.notText }
        return text
    }

    private static func tidy(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    // MARK: - Times

    /// A time as it was written. Timecode with frames depends on the film's
    /// rate; everything else is plain clock time.
    private enum Stamp: Equatable {
        case timecode(FilmTimecode.Fields, drop: Bool)
        case clock(FilmTimecode.Fields, fraction: Double)

        var fields: FilmTimecode.Fields {
            switch self {
            case .timecode(let f, _), .clock(let f, _): return f
            }
        }

        var fraction: Double {
            if case .clock(_, let fraction) = self { return fraction } else { return 0 }
        }

        init(seconds: Double) {
            let whole = Int(seconds)
            self = .clock(.init(hours: whole / 3600, minutes: whole / 60 % 60, seconds: whole % 60),
                          fraction: seconds - Double(whole))
        }
    }

    private struct Entry {
        var line: Int
        var stamp: Stamp
        var name: String
    }

    private struct Found {
        var entries: [Entry] = []
        var problems: [Problem] = []
        var notes: [String] = []
        /// Resolve timelines start at 01:00:00:00 unless someone changed it.
        var fromTimeline = false

        /// Adds a time as written, or says what's wrong with it.
        mutating func add(_ time: Substring, name: String, line: Int, drop: Bool? = nil) {
            switch ChapterImport.stamp(String(time), drop: drop) {
            case .success(let stamp): entries.append(Entry(line: line, stamp: stamp, name: ChapterImport.clean(name)))
            case .failure(let bad): problems.append(Problem(line: line, reason: bad.reason))
            }
        }

        mutating func skipped(_ count: Int) {
            if count > 0 { notes.append(count == 1 ? "Skipped 1 line without a time." : "Skipped \(count) lines without a time.") }
        }
    }

    private struct BadTime: Error { var reason: String }

    /// A written time inside a line: 12:30, 1:02:10, 01:02:10:12,
    /// 01:02:10;12, 01;02;10;12, 0:12.345, 00:00:12,345.
    private static let time = #"(?<![\d:;.])(?:\d{1,2};\d{2,3};\d{2,3};\d{2,3}|\d{1,3}(?::\d{2,3}){1,3}(?:;\d{2,3})?(?:\.\d{1,9}|,\d{3})?)(?!\d|:\d)"#
    private static let timeRegex = try! NSRegularExpression(pattern: time)
    private static let wholeTime = try! NSRegularExpression(pattern: "^\(time)$")

    private static func isTime(_ s: String) -> Bool {
        wholeTime.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// `drop` is what the file says about its timecode; nil goes by the semicolon.
    private static func stamp(_ s: String, drop: Bool?) -> Result<Stamp, BadTime> {
        func bad(_ why: String) -> Result<Stamp, BadTime> { .failure(BadTime(reason: "“\(s)” isn't a time. \(why)")) }
        var body = s, fraction = 0.0
        if let mark = s.lastIndex(where: { $0 == "." || $0 == "," }) {
            body = String(s[..<mark])
            fraction = Double("0." + s[s.index(after: mark)...]) ?? 0
        }
        let n = body.split(whereSeparator: { $0 == ":" || $0 == ";" }).compactMap { Int($0) }
        guard (2...4).contains(n.count) else { return bad("Write it as 12:30 or 1:02:10.") }
        guard n[n.count == 4 ? 2 : n.count - 1] < 60 else { return bad("Seconds only go up to 59.") }
        guard n.count == 2 || n[1] < 60 else { return bad("Minutes only go up to 59 after an hour.") }
        if n.count == 4 {
            return .success(.timecode(.init(hours: n[0], minutes: n[1], seconds: n[2], frames: n[3]),
                                      drop: drop ?? s.contains(";")))
        }
        let f = n.count == 3 ? FilmTimecode.Fields(hours: n[0], minutes: n[1], seconds: n[2])
                             : FilmTimecode.Fields(hours: n[0] / 60, minutes: n[0] % 60, seconds: n[1])
        return .success(.clock(f, fraction: fraction))
    }

    private static func clean(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(words.prefix(DiscChapter.maxNameLength))
    }

    // MARK: - From written times to film times

    private static func resolve(_ found: Found, timecode: FilmTimecode, duration: Double, start: String?) throws -> Reading {
        guard !found.entries.isEmpty || !found.problems.isEmpty else { throw ImportError.noTimes }
        var reading = Reading(problems: found.problems, notes: found.notes)

        // One time with frames makes the whole list timecode: a bare
        // 01:00:00 next to 01:02:10:12 was read off the same display.
        let usesTimecode = found.entries.contains { if case .timecode = $0.stamp { return true } else { return false } }
        let dropsFrames = found.entries.contains { if case .timecode(_, true) = $0.stamp { return true } else { return false } }
        /// Where `fields` is on the clock `stamp` was read off.
        func seconds(_ fields: FilmTimecode.Fields, as stamp: Stamp) -> Double {
            switch stamp {
            case .timecode(_, let drop):
                return timecode.seconds(ofFrame: timecode.frame(fields, drop: drop))
            case .clock:
                if usesTimecode { return timecode.seconds(ofFrame: timecode.frame(fields, drop: dropsFrames)) }
                return Double(fields.hours * 3600 + fields.minutes * 60 + fields.seconds) + Double(fields.frames) / Double(timecode.nominal)
            }
        }

        var entries: [(entry: Entry, time: Double)] = []
        for entry in found.entries {
            if case .timecode(let f, _) = entry.stamp, f.frames >= timecode.nominal {
                reading.problems.append(Problem(line: entry.line, reason:
                    "There's no frame \(f.frames) at \(VideoStandard.formatRate(timecode.exact)) fps, this film's rate. Was the timeline another rate?"))
                continue
            }
            entries.append((entry, seconds(entry.stamp.fields, as: entry.stamp) + entry.stamp.fraction))
        }
        entries.sort { $0.time < $1.time }
        reading.problems.sort { $0.line < $1.line }

        // The timeline's start.
        var offset = FilmTimecode.Fields()
        if let start {
            guard let typed = timecode.typedFields(start) else {
                throw ImportError.badStart(start)
            }
            offset = typed
        } else if let first = entries.first, let last = entries.last, first.entry.stamp.fields.hours > 0 {
            let f = first.entry.stamp.fields
            let onTheHour = usesTimecode && f.minutes == 0 && f.seconds == 0 && f.frames == 0
            if onTheHour {
                offset.hours = f.hours
            } else if found.fromTimeline || last.time >= duration {
                // A first marker at 02:10 is most likely over an hour into a
                // timeline that starts at 01:00, if as many fit that. The last
                // can sit just past the end of the film.
                func fitting(_ hours: Int) -> Int {
                    entries.filter { $0.time - seconds(.init(hours: hours), as: $0.entry.stamp) < duration + 1 }.count
                }
                offset.hours = fitting(1) == fitting(f.hours) ? 1 : f.hours
            }
        }
        if offset != FilmTimecode.Fields() {
            reading.start = timecode.string(frame: timecode.frame(offset, drop: dropsFrames), drop: dropsFrames)
            for i in entries.indices { entries[i].time -= seconds(offset, as: entries[i].entry.stamp) }
            if start == nil {
                reading.notes.insert("These times start at \(reading.start), so that was taken off each one.", at: 0)
            }
        }

        let before = entries.filter { $0.time <= -0.001 }.count, past = entries.filter { $0.time >= duration - 0.001 }.count
        let inside = entries.filter { $0.time > -0.001 && DiscChapter.fits(max(0, $0.time), duration: duration) }
        let atEnd = entries.count - inside.count - before - past
        if before > 0 { reading.notes.append("Left out \(before) before the start of the film.") }
        if atEnd > 0 { reading.notes.append("Left out \(atEnd) in the last half second of the film.") }
        if past > 0 { reading.notes.append("Left out \(past) past the end of the film, \(formatDuration(duration)).") }
        var close = 0
        for (entry, time) in inside {
            if let last = reading.chapters.last, !DiscChapter.isGap(time - last.time) {
                close += 1
                if last.name.isEmpty { reading.chapters[reading.chapters.count - 1].name = entry.name }
            } else {
                reading.chapters.append(DiscChapter(time: max(0, time), name: entry.name))
            }
        }
        if close > 0 { reading.notes.append("Left out \(close) less than half a second after another.") }
        return reading
    }

    // MARK: - Typed and pasted lines

    /// "0:00 Opening", "[12:30] - The Harbor", "3. Storm 41:10", or a whole
    /// video description with other lines around the list.
    private static func lines(_ text: String) -> Found {
        var found = Found(), skipped = 0
        for (i, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let matches = timeRegex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap { Range($0.range, in: line) }
            guard let first = matches.first, let last = matches.last else {
                // 12:3O or 1:2: meant as a time, so say so instead of dropping it.
                if let odd = line.range(of: #"^\d{1,3}[:;]\d\S*"#, options: .regularExpression) {
                    found.problems.append(Problem(line: i + 1, reason: "“\(line[odd])” isn't a time. Write it as 12:30 or 1:02:10."))
                } else {
                    skipped += 1
                }
                continue
            }
            let around = timeRegex.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            if matches.count > 1, around.allSatisfy({ ",; ".contains($0) }) {
                // Bare times on one line, the way the Every Disc setting takes them.
                for m in matches { found.add(line[m], name: "", line: i + 1) }
                continue
            }
            let before = String(line[..<first.lowerBound])
            if isNumbering(before) {
                var name = String(line[first.upperBound...])
                // "0:00 - 2:30 Opening" gives a start and an end.
                name = name.replacingOccurrences(of: #"^\s*(?:[-–—>]+|to)\s*"# + time, with: "", options: .regularExpression)
                name = name.replacingOccurrences(of: #"^\s*[\])]?\s*[-–—:;|•>,]*\s*"#, with: "", options: .regularExpression)
                found.add(line[first], name: name.isEmpty && before.contains(where: \.isLetter) ? trimEnd(before) : name, line: i + 1)
            } else if line[last.upperBound...].allSatisfy({ " ])-–—.,|".contains($0) }) {
                // "Opening 0:00 - 2:30": the start is the one before the dash.
                var mark = last
                if let previous = matches.dropLast().last,
                   line[previous.upperBound..<last.lowerBound].allSatisfy({ " -–—".contains($0) }) { mark = previous }
                let name = String(line[..<mark.lowerBound])
                    .replacingOccurrences(of: #"^\s*(?:[-•*·▶►]\s*)?(?:(?:chapter|scene|part)\s*)?(?:\d{1,3}\s*[.):\-–—]\s+)?"#, with: "",
                                          options: [.regularExpression, .caseInsensitive])
                found.add(line[mark], name: trimEnd(name), line: i + 1)
            } else {
                // A time in the middle of a sentence isn't a chapter.
                skipped += 1
            }
        }
        dropNumbering(&found)
        found.skipped(skipped)
        return found
    }

    /// Whether what comes before a time is only a bullet, bracket or number.
    private static func isNumbering(_ s: String) -> Bool {
        s.range(of: #"^[\s\[(\-–—•*·▶►>#]*(?:(?:chapter|scene|part)\s*)?(?:\d{1,3})?[\s.):\-–—\[(|]*$"#,
                options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func trimEnd(_ s: String) -> String {
        s.replacingOccurrences(of: #"[\s.…\-–—:|\[(]+$"#, with: "", options: .regularExpression)
    }

    /// "0:00 1. Opening" on every line, counting up: the numbers aren't part of the names.
    private static func dropNumbering(_ found: inout Found) {
        let pattern = #"^\d{1,3}[.)]\s+"#
        guard found.entries.count > 1 else { return }
        let numbers = found.entries.compactMap { e in
            e.name.range(of: pattern, options: .regularExpression).flatMap { Int(e.name[$0].filter(\.isASCIINumber)) }
        }
        guard numbers.count == found.entries.count, zip(numbers, numbers.dropFirst()).allSatisfy({ $1 == $0 + 1 }) else { return }
        for i in found.entries.indices {
            found.entries[i].name = found.entries[i].name.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
    }

    // MARK: - Spreadsheets and Premiere markers

    private static let timeColumns = ["record in", "in", "start", "start time", "start timecode", "timecode", "time",
                                      "timestamp", "position", "start (s)", "seconds", "tc", "source in", "begin"]
    private static let nameColumns = ["marker name", "chapter name", "chapter title", "name", "title", "chapter", "label",
                                      "marker", "scene", "description", "comments", "comment", "notes", "note"]

    /// nil when the text isn't laid out in columns.
    private static func table(_ text: String) -> Found? {
        // Drop-frame timecode has semicolons of its own. "1:05:00;12 Days
        // Later" isn't that when another time has a semicolon and no frames.
        let hasDropFrame = text.range(of: #"(?<![\d:;])\d{1,2}[:;]\d\d[:;]\d\d;\d\d(?!\d)"#, options: .regularExpression) != nil
            && text.range(of: #"(?<![\d:;])\d{1,3}(?::\d\d){1,2};(?!\d\d(?!\d))"#, options: .regularExpression) == nil
        for delimiter in (hasDropFrame ? ["\t", ","] : ["\t", ",", ";"]) as [Character] {
            let rows = rows(text, delimiter: delimiter)
            guard rows.contains(where: { $0.cells.count > 1 }) else { continue }
            if let found = headed(rows) ?? unheaded(rows) { return found }
        }
        return nil
    }

    private static func headed(_ rows: [(line: Int, cells: [String])]) -> Found? {
        for (r, row) in rows.prefix(5).enumerated() where row.cells.count > 1 {
            let header = row.cells.map { $0.lowercased() }
            guard let timeColumn = timeColumns.lazy.compactMap({ header.firstIndex(of: $0) }).first else { continue }
            let names = nameColumns.compactMap { header.firstIndex(of: $0) }.filter { $0 != timeColumn }
            let type = header.firstIndex(of: "marker type") ?? header.firstIndex(of: "type")
            func cell(_ row: [String], _ i: Int?) -> String { i.flatMap { row.indices.contains($0) ? row[$0] : nil } ?? "" }

            var body = rows[(r + 1)...].filter { $0.cells.contains { !$0.isEmpty } }
            var found = Found()
            // Premiere exports every marker. When some are chapter markers, the rest are notes.
            let chapters = body.filter { cell($0.cells, type).lowercased() == "chapter" }
            if !chapters.isEmpty, chapters.count < body.count {
                found.notes.append("Used the \(chapters.count) chapter markers and left out \(body.count - chapters.count) others.")
                body = chapters
            }
            for row in body {
                let written = cell(row.cells, timeColumn)
                let name = names.map { cell(row.cells, $0) }.first { !$0.isEmpty && !$0.allSatisfy(\.isASCIINumber) } ?? ""
                if isTime(written) {
                    found.add(written[...], name: name, line: row.line)
                } else if let seconds = Double(written), seconds.isFinite, seconds >= 0, seconds < 1e6 {
                    found.entries.append(Entry(line: row.line, stamp: Stamp(seconds: seconds), name: clean(name)))
                } else {
                    let column = rows[r].cells[timeColumn]
                    found.problems.append(Problem(line: row.line, reason: written.isEmpty
                        ? "The \(column) column is empty." : "“\(written)” in the \(column) column isn't a time."))
                }
            }
            return found
        }
        return nil
    }

    private static func unheaded(_ rows: [(line: Int, cells: [String])]) -> Found? {
        let rows = rows.filter { $0.cells.contains { !$0.isEmpty } }
        // Audacity's labels are plain seconds, always with a decimal point.
        func isSeconds(_ s: String) -> Bool { s.range(of: #"^\d{1,6}\.\d+$"#, options: .regularExpression) != nil }
        func column(_ cells: [String]) -> Int? { cells.firstIndex(where: isTime) ?? (cells.first.map(isSeconds) == true ? 0 : nil) }

        // Every line with a time in it has to hold it in a cell of its own,
        // next to something else. Otherwise the commas are just punctuation.
        let timed = rows.filter { row in
            row.cells.contains { timeRegex.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
                || column(row.cells) != nil
        }
        guard !timed.isEmpty, timed.allSatisfy({ row in
            let filled = row.cells.filter { !$0.isEmpty }
            return row.cells.count > 1 && column(row.cells) != nil && (filled.count == 1 || !filled.allSatisfy(isTime))
        }) else { return nil }

        let widths = Set(timed.map(\.cells.count))
        var found = Found()
        for row in timed {
            guard let c = column(row.cells) else { continue }
            func words(_ cells: ArraySlice<String>) -> [String] {
                cells.filter { !$0.isEmpty && !isTime($0) && !isSeconds($0) && !$0.allSatisfy(\.isASCIINumber) }
            }
            let after = words(row.cells[(c + 1)...])
            // Rows of different lengths mean a comma inside a name.
            let name = widths.count > 1 ? after.joined(separator: ", ") : after.first
            let time = row.cells[c], label = name ?? words(row.cells[..<c]).last ?? ""
            if isSeconds(time), let seconds = Double(time) {
                found.entries.append(Entry(line: row.line, stamp: Stamp(seconds: seconds), name: clean(label)))
            } else {
                found.add(time[...], name: label, line: row.line)
            }
        }
        dropNumbering(&found)
        found.skipped(rows.count - timed.count)
        return found
    }

    /// Splits delimited text. A cell in quotes can hold delimiters, doubled
    /// quotes and line breaks; other quotes are part of the words.
    private static func rows(_ text: String, delimiter: Character) -> [(line: Int, cells: [String])] {
        var rows: [(line: Int, cells: [String])] = []
        var cells: [String] = [], cell = ""
        var line = 1, start = 1
        func endCell() {
            cells.append(cell.trimmingCharacters(in: .whitespaces))
            cell = ""
        }
        /// The cell inside the quotes that open at `open`, and where it ends.
        func quotedCell(at open: String.Index) -> (cell: String, end: String.Index)? {
            var inside = "", i = text.index(after: open)
            while let quote = text[i...].firstIndex(of: "\"") {
                inside += text[i..<quote]
                i = text.index(after: quote)
                if i < text.endIndex, text[i] == "\"" {
                    inside += "\""
                    i = text.index(after: i)
                    continue
                }
                let after = text[i...].first { $0 != " " }
                guard after == nil || after == delimiter || after == "\n" else { return nil }
                // Premiere writes "Heroes" with a marker's own quotes. A
                // spreadsheet's tabbed text only quotes cells that need it,
                // unless it quotes them all.
                guard delimiter != "\t" || text.hasPrefix("\"")
                        || (inside.contains { "\",\n".contains($0) } && !inside.contains("\t")) else { return nil }
                return (inside, i)
            }
            return nil
        }
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "\"", cell.allSatisfy(\.isWhitespace), let quoted = quotedCell(at: i) {
                cell = quoted.cell
                line += quoted.cell.filter { $0 == "\n" }.count
                i = quoted.end
                continue
            } else if c == delimiter {
                endCell()
            } else if c == "\n" {
                endCell()
                rows.append((start, cells))
                cells = []
                start = line + 1
            } else {
                cell.append(c)
            }
            if c == "\n" { line += 1 }
            i = text.index(after: i)
        }
        endCell()
        rows.append((start, cells))
        return rows
    }

    // MARK: - Resolve markers

    /// CMX 3600 with a comment under each event:
    /// ` |C:ResolveColorBlue |M:The Harbor |D:1`, notes before the |C.
    private static func edl(_ text: String) throws -> Found {
        var found = Found(fromTimeline: true)
        var drop = false, events = 0
        var event: (line: Int, times: [Substring])?
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            if line.hasPrefix("FCM:") {
                drop = !line.uppercased().contains("NON")
            } else if let m = line.range(of: "|M:") {
                guard let current = event else {
                    found.problems.append(Problem(line: i + 1, reason: "This marker has no event line above it with its timecode."))
                    continue
                }
                event = nil
                let rest = line[m.upperBound...]
                var name = String(rest.range(of: #"\s*\|D:\d*\s*$"#, options: .regularExpression).map { rest[..<$0.lowerBound] } ?? rest)
                // Resolve calls an unnamed marker "Marker 7". Its note says more, and blank says "Scene 7".
                if name.range(of: #"^\s*Marker \d+\s*$"#, options: .regularExpression) != nil {
                    name = line.range(of: "|C:").map { String(line[..<$0.lowerBound]) } ?? ""
                }
                guard current.times.count >= 3 else {
                    found.problems.append(Problem(line: current.line, reason: "This event has no timecode for where it sits in the timeline."))
                    continue
                }
                // Source in, source out, record in, record out.
                found.add(current.times[2], name: name, line: current.line, drop: drop || current.times[2].contains(";"))
            } else if line.range(of: #"^\s*\d{3,}\s"#, options: .regularExpression) != nil {
                events += 1
                event = (i + 1, timeRegex.matches(in: line, range: NSRange(line.startIndex..., in: line))
                    .compactMap { Range($0.range, in: line).map { line[$0] } })
            }
        }
        if found.entries.isEmpty, found.problems.isEmpty, events > 0 { throw ImportError.cutsOnly }
        return found
    }

    // MARK: - Chapter files

    /// ffmpeg's metadata file: [CHAPTER] blocks with TIMEBASE, START and title.
    private static func ffmetadata(_ text: String) -> Found {
        var found = Found()
        var block: (line: Int, base: Double, start: Double?, title: String)?
        func close() {
            guard let b = block else { return }
            block = nil
            guard let start = b.start, start >= 0 else {
                found.problems.append(Problem(line: b.line, reason: "This chapter has no START."))
                return
            }
            found.entries.append(Entry(line: b.line, stamp: Stamp(seconds: min(start * b.base, 1e6)), name: clean(b.title)))
        }
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                close()
                // Times are in nanoseconds unless the block says otherwise.
                if line == "[CHAPTER]" { block = (i + 1, 1e-9, nil, "") }
            } else if let equals = line.firstIndex(of: "="), block != nil {
                let value = String(line[line.index(after: equals)...])
                switch line[..<equals].uppercased() {
                case "TIMEBASE":
                    let n = value.split(separator: "/").compactMap { Double($0) }
                    if n.count == 2, n[0] > 0, n[1] > 0 { block?.base = n[0] / n[1] }
                case "START": block?.start = Double(value)
                case "TITLE": block?.title = value.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
                default: break
                }
            }
        }
        close()
        return found
    }

    /// CHAPTER01=00:00:00.000 with CHAPTER01NAME=Opening.
    private static func ogm(_ text: String) -> Found {
        var found = Found()
        var names: [Int: String] = [:]
        var times: [(number: Int, line: Int, time: String)] = []
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces).uppercased()
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard key.hasPrefix("CHAPTER"), let number = Int(key.dropFirst(7).prefix(while: \.isASCIINumber)) else { continue }
            if key.hasSuffix("NAME") { names[number] = value } else { times.append((number, i + 1, value)) }
        }
        for t in times {
            if isTime(t.time) {
                found.add(t.time[...], name: names[t.number] ?? "", line: t.line)
            } else {
                found.problems.append(Problem(line: t.line, reason: "“\(t.time)” isn't a time."))
            }
        }
        return found
    }

    /// Matroska chapters, as mkvextract and MKVToolNix write them.
    private static func matroska(_ text: String) throws -> Found {
        final class Reader: NSObject, XMLParserDelegate {
            var found = Found()
            /// Chapters can sit inside chapters.
            var open: [(line: Int, time: String, name: String)] = []
            var value = ""

            func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String]) {
                value = ""
                if element == "ChapterAtom" { open.append((parser.lineNumber, "", "")) }
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) { value += string }
            func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
                guard let last = open.indices.last else { return }
                switch element {
                case "ChapterTimeStart": open[last].time = value.trimmingCharacters(in: .whitespacesAndNewlines)
                // The first language given is the default one.
                case "ChapterString": if open[last].name.isEmpty { open[last].name = value }
                case "ChapterAtom":
                    let atom = open.removeLast()
                    if ChapterImport.isTime(atom.time) {
                        found.add(atom.time[...], name: atom.name, line: atom.line)
                    } else {
                        found.problems.append(Problem(line: atom.line, reason: "This chapter has no start time."))
                    }
                default: break
                }
            }
        }
        // The declaration names the file's encoding; this text is decoded already.
        let body = text.replacingOccurrences(of: #"<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
        let reader = Reader()
        let parser = XMLParser(data: Data(body.trimmingCharacters(in: .whitespaces).utf8))
        parser.delegate = reader
        guard parser.parse() else { throw ImportError.damagedXML(max(1, parser.lineNumber)) }
        return reader.found
    }
}
