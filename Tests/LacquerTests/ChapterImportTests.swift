import XCTest
@testable import Lacquer

final class ChapterImportTests: XCTestCase {
    private let film = 24_000.0 / 1001
    private let ntsc = 30_000.0 / 1001

    private func parse(_ text: String, rate: Double = 24, duration: Double = 7200,
                       file: StaticString = #filePath, line: UInt = #line) throws -> [DiscChapter] {
        try ChapterImport.parse(text, frameRate: rate, duration: duration)
    }

    private func check(_ text: String, rate: Double = 24, duration: Double = 7200, _ expected: [(Double, String)],
                       file: StaticString = #filePath, line: UInt = #line) {
        do {
            let result = try ChapterImport.parse(text, frameRate: rate, duration: duration)
            XCTAssertEqual(result.map(\.name), expected.map(\.1), file: file, line: line)
            guard result.count == expected.count else { return }
            for (r, e) in zip(result, expected) { XCTAssertEqual(r.time, e.0, accuracy: 0.0005, file: file, line: line) }
        } catch {
            XCTFail(error.localizedDescription, file: file, line: line)
        }
    }

    private func message(_ text: String, rate: Double = 24, duration: Double = 7200) -> String {
        do {
            _ = try ChapterImport.parse(text, frameRate: rate, duration: duration)
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Lines

    func testTypedLinesInEveryUsualShape() {
        check("""
            0:00 Opening
            00:12:30 - The Harbor
            [15:00] Casting Off
            (16:10) – Open Water
            • 17:00: Below Deck
            18:00.500 | Storm
            1:02:10 12 Days Later

            """, [(0, "Opening"), (750, "The Harbor"), (900, "Casting Off"), (970, "Open Water"), (1020, "Below Deck"),
                  (1080.5, "Storm"), (3730, "12 Days Later")])
    }

    func testNumberedLinesWithTheTimeOnEitherSide() {
        check("1. Opening 0:00\n2. The Harbor ..... 12:30\n3) Dawn (1:02:10)", [(0, "Opening"), (750, "The Harbor"), (3730, "Dawn")])
        check("1. 0:00 Opening\n2. 12:30 The Harbor", [(0, "Opening"), (750, "The Harbor")])
        check("0:00 1. Opening\n12:30 2. The Harbor", [(0, "Opening"), (750, "The Harbor")])
        check("Chapter 1: Opening 0:00\nChapter 2 - Dawn 5:00", [(0, "Opening"), (300, "Dawn")])
        check("Chapter 1 0:00\nChapter 2 5:00", [(0, "Chapter 1"), (300, "Chapter 2")])
    }

    func testAStartAndAnEndUsesTheStart() {
        check("0:00 - 2:30 Opening\n2:30 – 10:00 The Harbor", [(0, "Opening"), (150, "The Harbor")])
        check("Opening 0:00 - 2:30\nThe Harbor 2:30 - 10:00", [(0, "Opening"), (150, "The Harbor")])
    }

    func testAVideoDescriptionKeepsOnlyItsChapters() throws {
        let text = """
            NIGHT FERRY (2026), a film by Marta Lind

            We shot from 9:30 every night for three weeks.
            More: https://example.com/watch?t=90

            CHAPTERS
            0:00 Opening
            5:12 Meet at 12:30, sharp
            1:14:20 Credits

            #film #ferry
            """
        check(text, [(0, "Opening"), (312, "Meet at 12:30, sharp"), (4460, "Credits")])
        let reading = try ChapterImport.read(text, frameRate: 24, duration: 7200)
        XCTAssertEqual(reading.notes, ["Skipped 5 lines without a time."])
    }

    func testBareTimesOnOneLineLikeTheQueueSetting() {
        check("0:00, 5:00, 12:30", [(0, ""), (300, ""), (750, "")])
        check("0:00\n5:00\n12:30", [(0, ""), (300, ""), (750, "")])
    }

    func testOutOfOrderLinesAreSortedAndNamesTidied() {
        let long = String(repeating: "long ", count: 30)
        check("12:30   The \u{00A0} Harbor\r\n0:00\tOpening\r\n20:00 \(long)",
              [(0, "Opening"), (750, "The Harbor"), (1200, String(long.prefix(60)).trimmingCharacters(in: []))])
    }

    // MARK: Timecode

    func testFramesUseTheFilmsRate() {
        // 23.976 timecode counts 24 frames a second, so its hour is 3603.6 s.
        check("00:00:00:00 A\n00:30:00:12 B\n01:00:00:00 C", rate: film,
              [(0, "A"), (43_212 * 1001.0 / 24_000, "B"), (3603.6, "C")])
        check("00:00:00:00 A\n00:00:10:12 B", rate: 25, [(0, "A"), (10.48, "B")])
        // Without frames it's clock time.
        check("0:00 A\n1:00:00 C", rate: film, [(0, "A"), (3600, "C")])
        // Next to timecode it was read off the same display.
        check("00:00:00:00 A\n01:00:00 C", rate: film, [(0, "A"), (3603.6, "C")])
    }

    func testDropFrameTimecodeKeepsToTheClock() {
        check("00:00:00;00 A\n00:01:00;02 B\n00:10:00;00 C\n01:00:00;00 D", rate: ntsc,
              [(0, "A"), (1800 / ntsc, "B"), (17_982 / ntsc, "C"), (107_892 / ntsc, "D")])
        check("00;00;00;00 A\n00;10;00;00 C", rate: ntsc, [(0, "A"), (17_982 / ntsc, "C")])
        // Non-drop at the same rate drifts 3.6 seconds an hour.
        check("00:00:00:00 A\n01:00:00:00 D", rate: ntsc, [(0, "A"), (3603.6, "D")])
    }

    func testATypedStartCountsFramesTheWayTheListDoes() throws {
        // 01:01:00:00 is a frame on a non-drop timeline and a skipped label on a drop-frame one.
        let nonDrop = try ChapterImport.read("01:01:00:00 Opening\n01:05:00:00 Harbor", frameRate: ntsc, duration: 7200, start: "01:01:00:00")
        XCTAssertEqual(nonDrop.chapters.map(\.name), ["Opening", "Harbor"])
        XCTAssertEqual(nonDrop.chapters.first?.time, 0)
        XCTAssertEqual(try XCTUnwrap(nonDrop.chapters.last).time, 7200 / ntsc, accuracy: 1e-6)
        XCTAssertEqual(nonDrop.start, "01:01:00:00")

        let fast = try ChapterImport.read("01:01:00:00 Opening\n01:05:00:00 Harbor", frameRate: 60_000 / 1001.0, duration: 7200, start: "01:01:00:00")
        XCTAssertEqual(fast.chapters.first?.time, 0)
        XCTAssertEqual(try XCTUnwrap(fast.chapters.last).time, 240.24, accuracy: 1e-6)

        for start in ["01:01:00;02", "01:01:00:02", "01:01:00:00"] {
            let drop = try ChapterImport.read("01:01:00;02 Opening\n01:05:00;02 Harbor", frameRate: ntsc, duration: 7200, start: start)
            XCTAssertEqual(drop.chapters.first?.time, 0, start)
            XCTAssertEqual(try XCTUnwrap(drop.chapters.last).time, 7192 / ntsc, accuracy: 1e-6, start)
        }
        // Clock times keep to the clock, whatever the film's rate.
        XCTAssertEqual(try ChapterImport.read("1:01:00 Opening\n1:05:00 Harbor", frameRate: ntsc, duration: 7200, start: "01:01:00:00").chapters.map(\.time), [0, 240])
        XCTAssertEqual(try ChapterImport.read("1:00:20 Opening", frameRate: 24, duration: 7200, start: "01:00:10:12").chapters.map(\.time), [9.5])
        XCTAssertThrowsError(try ChapterImport.read("0:00 A", frameRate: ntsc, duration: 7200, start: "soon"))
    }

    // MARK: Resolve

    private func edl(_ events: [(String, String)], fcm: String = "NON-DROP FRAME") -> String {
        "TITLE: Night Ferry\nFCM: \(fcm)\n\n" + events.enumerated().map { i, e in
            String(format: "%03d  001      V     C        ", i + 1) + "\(e.0) \(e.0) \(e.0) \(e.0)  \n \(e.1)\n"
        }.joined(separator: "\n")
    }

    func testResolveMarkersFromTheHour() throws {
        let text = edl([("01:00:00:00", "|C:ResolveColorBlue |M:Opening |D:1"),
                        ("01:12:30:12", "|C:ResolveColorRed |M:Harbor | Dusk |D:24"),
                        ("02:00:00:00", "|C:ResolveColorBlue |M:Dawn |D:1")])
        check(text, rate: film, [(0, "Opening"), ((12 * 60 + 30) * 24 * 1001 / 24_000.0 + 12 / film, "Harbor | Dusk"), (3603.6, "Dawn")])
        let reading = try ChapterImport.read(text, frameRate: film, duration: 7200)
        XCTAssertEqual(reading.start, "01:00:00:00")
        XCTAssertEqual(reading.notes, ["These times start at 01:00:00:00, so that was taken off each one."])
        // Told the timeline starts at zero, it believes that.
        XCTAssertEqual(try ChapterImport.read(text, frameRate: film, duration: 9000, start: "00:00:00:00").chapters[0].time, 3603.6, accuracy: 0.001)
    }

    func testResolveUnnamedMarkersGiveTheirNoteOrNothing() {
        check(edl([("01:00:00:00", "|C:ResolveColorBlue |M:Marker 1 |D:1"),
                   ("01:05:00:00", "The storm hits |C:ResolveColorBlue |M:Marker 2 |D:1")]), [(0, ""), (300, "The storm hits")])
    }

    func testResolveDropFrameAndOtherStarts() {
        // The FCM line says drop even when the timecode uses colons.
        check(edl([("01:00:00:00", "|C:x |M:A |D:1"), ("01:10:00:00", "|C:x |M:B |D:1")], fcm: "DROP FRAME"), rate: ntsc,
              [(0, "A"), (17_982 / ntsc, "B")])
        check(edl([("01:00:00:00", "|C:x |M:A |D:1"), ("01:10:00:00", "|C:x |M:B |D:1")]), rate: ntsc,
              [(0, "A"), (18_000 / ntsc, "B")])
        check(edl([("10:00:10:00", "|C:x |M:A |D:1"), ("10:20:00:00", "|C:x |M:B |D:1")]), duration: 3000, [(10, "A"), (1200, "B")])
        // The first marker is over an hour into a timeline that starts at one.
        check(edl([("02:10:00:00", "|C:x |M:A |D:1"), ("02:50:00:00", "|C:x |M:B |D:1")]), [(4200, "A"), (6600, "B")])
        // Marked from zero.
        check(edl([("00:00:00:00", "|C:x |M:A |D:1"), ("01:10:00:00", "|C:x |M:B |D:1")]), [(0, "A"), (4200, "B")])
    }

    func testAnEDLOfCutsSaysHowToExportMarkers() {
        let cuts = "TITLE: Cut\nFCM: NON-DROP FRAME\n\n001  AX  V  C  00:00:00:00 00:00:04:00 01:00:00:00 01:00:04:00\n* FROM CLIP NAME: A.mov"
        XCTAssertTrue(message(cuts).contains("Timeline Markers to EDL"))
    }

    // MARK: The hour a timeline starts at

    func testTheHourComesOffOnlyWhenItHasTo() {
        check("01:00:10:00 A\n01:20:00:00 B", duration: 3000, [(10, "A"), (1200, "B")])
        check("1:00:10 A\n1:20:00 B", duration: 3000, [(10, "A"), (1200, "B")])
        check("01:00:00:00 A\n01:20:00:00 B", [(0, "A"), (1200, "B")])
        // A second half of a long film, not an offset.
        check("1:05:00 A\n1:20:00 B", [(3900, "A"), (4800, "B")])
        check("0:00 A\n1:05:00 B", [(0, "A"), (3900, "B")])
    }

    func testTheHourIsAnHourOfTheListsOwnTimecode() throws {
        // An hour of 23.976 timecode runs 3603.6 s. Taking off 3600 put the
        // last marker past the end, which read as a timeline from 02:00.
        check("02:05:00:00 A\n02:29:59:00 B", rate: film, duration: 5405.5, [(3903.9, "A"), (5404.399, "B")])
        // A marker on the last frame of the timeline, or just after it.
        check(edl([("02:05:00:00", "|C:x |M:A |D:1"), ("02:30:00:00", "|C:x |M:End |D:1")]), rate: film, duration: 5405.4, [(3903.9, "A")])
        // Non-drop, but written with the colons its timecode has.
        let resolve = edl([("01:00:00:00", "|C:x |M:A |D:1"), ("01:10:00:00", "|C:x |M:B |D:1")])
        XCTAssertEqual(try ChapterImport.read(resolve, frameRate: ntsc, duration: 3000).start, "01:00:00:00")
        XCTAssertEqual(try ChapterImport.read("01:00:00;00 A\n01:10:00;00 B", frameRate: ntsc, duration: 3000).start, "01:00:00;00")
    }

    func testAMarkerPastTheEndDoesNotMoveTheTimelinesStart() throws {
        // The last one is past the end whichever hour the timeline starts
        // at, so it says nothing about which.
        let reading = try ChapterImport.read("02:10:00:00 A\n02:50:00:00 B\n04:30:00:00 Leftover", frameRate: 24, duration: 7200)
        XCTAssertEqual(reading.chapters.map(\.time), [4200, 6600])
        XCTAssertEqual(reading.notes.last, "Left out 1 past the end of the film, 2:00:00.")
        // Everything fits from 02:00, and doesn't from 01:00.
        check("02:00:10:00 A\n02:18:00:00 B", duration: 1200, [(10, "A"), (1080, "B")])
    }

    // MARK: Spreadsheets

    func testCSVWithAndWithoutAHeader() {
        check("Time,Name\n0:00,Opening\n12:30,\"Harbor, at \"\"dusk\"\"\"\n", [(0, "Opening"), (750, "Harbor, at \"dusk\"")])
        check("#,Title,Start\r\n1,Opening,0:00\r\n2,\"Two\r\nlines\",12:30", [(0, "Opening"), (750, "Two lines")])
        check("0:00,Opening\n12:30,Harbor", [(0, "Opening"), (750, "Harbor")])
        check("0:00,Opening\n12:30,Harbor, at dusk", [(0, "Opening"), (750, "Harbor, at dusk")])
        check("1;Opening;0:00\n2;Harbor;12:30", [(0, "Opening"), (750, "Harbor")])
        check("0:00\tOpening\n12:30\tHarbor", [(0, "Opening"), (750, "Harbor")])
        check("start,title\n0,Opening\n750.5,Harbor", [(0, "Opening"), (750.5, "Harbor")])
        // Audacity's label track.
        check("0.000000\t0.000000\tOpening\n750.500000\t750.500000\tHarbor", [(0, "Opening"), (750.5, "Harbor")])
        // Commas that are only punctuation.
        check("0:00 Opening, quietly\n12:30 Harbor", [(0, "Opening, quietly"), (750, "Harbor")])
    }

    func testPremiereMarkersUseTheChapterOnes() throws {
        let text = """
            Marker Name\tDescription\tIn\tOut\tDuration\tMarker Type
            Opening\t\t00:00:00:00\t00:00:00:00\t00:00:00:00\tChapter
            fix this cut\t\t00:03:00:00\t00:03:00:00\t00:00:00:00\tComment
            \tThe Harbor\t00:12:30:12\t00:12:30:12\t00:00:00:00\tChapter
            """
        // Premiere saves UTF-16 with a byte order mark and Windows line ends.
        let data = try XCTUnwrap(text.replacingOccurrences(of: "\n", with: "\r\n").data(using: .utf16))
        let decoded = try ChapterImport.text(from: data)
        check(decoded, [(0, "Opening"), (750.5, "The Harbor")])
        XCTAssertEqual(try ChapterImport.read(decoded, frameRate: 24, duration: 7200).notes,
                       ["Used the 2 chapter markers and left out 1 others."])
        check(text.replacingOccurrences(of: "\tChapter", with: "\tComment"), [(0, "Opening"), (180, "fix this cut"), (750.5, "The Harbor")])
    }

    func testOneDigitHoursInDropFrameAreNotColumns() {
        check("1:00:00;00 Opening\n1:05:00;12 Harbor", rate: ntsc, [(0, "Opening"), (9002 / ntsc, "Harbor")])
        check("0:00:00;00 Opening\n1:05:00;12 Harbor", rate: ntsc, [(0, "Opening"), (116_894 / ntsc, "Harbor")])
        check("1;00;00;00 Opening\n1;05;00;12 Harbor", rate: ntsc, [(0, "Opening"), (9002 / ntsc, "Harbor")])
        check("0:00:00 Opening\n1:05:00 Harbor", rate: ntsc, [(0, "Opening"), (3900, "Harbor")])
        // Semicolons between columns, with and without frames of their own.
        check("0:00:00;Opening\n1:05:00;12 Days Later", [(0, "Opening"), (3900, "12 Days Later")])
        check("0:00;Opening\n1:05:00;12 Days Later", [(0, "Opening"), (3900, "12 Days Later")])
        check("Time;Name\n00:00:00;Opening\n01:05:00;12 Days Later", [(0, "Opening"), (3900, "12 Days Later")])
        check("1:00:00;00;Opening\n1:05:00;12;Harbor", rate: ntsc, [(0, "Opening"), (9002 / ntsc, "Harbor")])
    }

    func testQuotesInAPremiereExportAreWords() {
        // Premiere writes every cell as it is, so its quotes don't wrap anything.
        check("""
            Marker Name\tDescription\tIn\tOut\tDuration\tMarker Type
            "The Harbor" - Act 1\t\t00:00:00:00\t00:00:00:00\t00:00:00:00\tChapter
            "Heroes"\t\t00:01:00:00\t00:01:00:00\t00:00:00:00\tChapter
            "12" Single\t\t00:02:00:00\t00:02:00:00\t00:00:00:00\tChapter
            Storm\t"Hold on, he said\t00:03:00:00\t00:03:00:00\t00:00:00:00\tChapter
            Below Deck\t\t00:04:00:00\t00:04:00:00\t00:00:00:00\tChapter
            Single\tthe 12"\t00:05:00:00\t00:05:00:00\t00:00:00:00\tChapter
            "Unfinished\t\t00:06:00:00\t00:06:00:00\t00:00:00:00\tChapter
            """, [(0, "\"The Harbor\" - Act 1"), (60, "\"Heroes\""), (120, "\"12\" Single"), (180, "Storm"), (240, "Below Deck"),
                  (300, "Single"), (360, "\"Unfinished")])
    }

    func testQuotedCellsStillUnwrap() {
        // Excel's tabbed text quotes a cell with quotes or a line break in it.
        check("Time\tName\n0:00\t\"The \"\"Harbor\"\"\"\n12:30\t\"Two\nlines\"\n20:00\t12\" Single",
              [(0, "The \"Harbor\""), (750, "Two lines"), (1200, "12\" Single")])
        check("Time\tName\n0:00\t\"Harbor, at dusk\"\n12:30\tStorm", [(0, "Harbor, at dusk"), (750, "Storm")])
        // Every cell quoted.
        check("\"Time\"\t\"Name\"\n\"0:00\"\t\"Opening\"\n\"12:30\"\t\"Harbor\"", [(0, "Opening"), (750, "Harbor")])
        check("\"Time\",\"Name\"\n\"0:00\",\"Opening\"\n\"12:30\" , \"Harbor, at dusk\" ", [(0, "Opening"), (750, "Harbor, at dusk")])
        // Commas have the same loose quotes.
        check("0:00,\"The Harbor\" - Act 1\n12:30,Storm", [(0, "\"The Harbor\" - Act 1"), (750, "Storm")])
        check("Time,Name\n0:00,\"Hold on\n12:30,Storm", [(0, "\"Hold on"), (750, "Storm")])
    }

    // MARK: Chapter files

    func testFFmpegOGMAndMatroskaChapters() {
        check("""
            ;FFMETADATA1
            title=Night Ferry
            [CHAPTER]
            TIMEBASE=1/1000
            START=0
            END=750000
            title=Opening
            [CHAPTER]
            START=750500000000
            END=900000000000
            title=Harbor \\= dusk\\; rain
            """, [(0, "Opening"), (750.5, "Harbor = dusk; rain")])
        check("CHAPTER01=00:00:00.000\nCHAPTER01NAME=Opening\nCHAPTER02=00:12:30.500\nCHAPTER02NAME=12:30 Harbor\n",
              [(0, "Opening"), (750.5, "12:30 Harbor")])
        check("""
            <?xml version="1.0" encoding="UTF-16"?>
            <!-- <!DOCTYPE Chapters SYSTEM "matroskachapters.dtd"> -->
            <Chapters><EditionEntry>
              <ChapterAtom><ChapterUID>1</ChapterUID><ChapterTimeStart>00:00:00.000000000</ChapterTimeStart>
                <ChapterDisplay><ChapterString>Opening &amp; titles</ChapterString><ChapterLanguage>eng</ChapterLanguage></ChapterDisplay>
                <ChapterAtom><ChapterTimeStart>00:01:00.500000000</ChapterTimeStart>
                  <ChapterDisplay><ChapterString>Inside</ChapterString></ChapterDisplay></ChapterAtom>
              </ChapterAtom>
              <ChapterAtom><ChapterTimeStart>00:12:30.000000000</ChapterTimeStart>
                <ChapterDisplay><ChapterString>Harbor</ChapterString></ChapterDisplay>
                <ChapterDisplay><ChapterString>Hafen</ChapterString></ChapterDisplay></ChapterAtom>
            </EditionEntry></Chapters>
            """, [(0, "Opening & titles"), (60.5, "Inside"), (750, "Harbor")])
        XCTAssertTrue(message("<Chapters>\n<ChapterAtom>\n<ChapterTimeStart>0:00</Chapters>").contains("line 3"))
    }

    // MARK: What can't be read

    func testErrorsSayWhichLineAndWhy() {
        XCTAssertEqual(message("0:00 A\n\n12:75 B"), "Line 3: “12:75” isn't a time. Seconds only go up to 59.")
        XCTAssertEqual(message("0:00 A\n1:75:00 B"), "Line 2: “1:75:00” isn't a time. Minutes only go up to 59 after an hour.")
        XCTAssertEqual(message("0:00 A\n12:3O B"), "Line 2: “12:3O” isn't a time. Write it as 12:30 or 1:02:10.")
        XCTAssertTrue(message("00:00:00:00 A\n00:00:10:24 B", rate: film).hasPrefix("Line 2: There's no frame 24 at 23.976 fps"))
        XCTAssertEqual(message("Time,Name\n0:00,A\n,B"), "Line 3: The Time column is empty.")
        XCTAssertEqual(message("Time,Name\n0:00,A\nlater,B"), "Line 3: “later” in the Time column isn't a time.")
        XCTAssertTrue(message("CHAPTER01=0:00\nCHAPTER02=soon").hasPrefix("Line 2"))
        XCTAssertTrue(message("[CHAPTER]\ntitle=A").hasPrefix("Line 1: This chapter has no START"))
        XCTAssertTrue(message(" |C:x |M:A |D:1").hasPrefix("Line 1: This marker has no event"))
        for nothing in ["", "   \n", "A list with no times", "Time,Name\n"] {
            XCTAssertThrowsError(try parse(nothing)) { XCTAssertEqual($0 as? ChapterImport.ImportError, .noTimes) }
        }
        XCTAssertThrowsError(try parse("40:00 A\n50:00 B", duration: 600)) { XCTAssertEqual($0 as? ChapterImport.ImportError, .outsideFilm) }
    }

    func testReadingKeepsTheGoodLinesNextToTheBad() throws {
        let r = try ChapterImport.read("0:00 A\n12:75 B\n15:00 C\n15:00.2 D\n3:00:00 End", frameRate: 24, duration: 7200)
        XCTAssertEqual(r.chapters.map(\.name), ["A", "C"])
        XCTAssertEqual(r.problems.map(\.line), [2])
        XCTAssertEqual(r.notes, ["Left out 1 past the end of the film, 2:00:00.", "Left out 1 less than half a second after another."])
    }

    func testAChapterTooCloseToTheEndIsLeftOutAndSaysSo() throws {
        let r = try ChapterImport.read("0:00 A\n0:30 B\n0:59.5 C\n0:59.7 D\n1:10 E", frameRate: 24, duration: 60)
        XCTAssertEqual(r.chapters.map(\.name), ["A", "B", "C"])
        XCTAssertEqual(r.notes, ["Left out 1 in the last half second of the film.", "Left out 1 past the end of the film, 0:01:00."])
    }

    // MARK: Encodings

    func testFilesInOtherEncodings() throws {
        let text = "0:00 Café\n12:30 Señal"
        for encoding in [String.Encoding.utf8, .utf16, .utf16LittleEndian, .utf16BigEndian, .windowsCP1252] {
            let data = try XCTUnwrap(text.data(using: encoding))
            XCTAssertEqual(try ChapterImport.text(from: data), text, "\(encoding)")
        }
        let marked = try ChapterImport.text(from: Data([0xEF, 0xBB, 0xBF]) + Data(text.utf8))
        check(marked, [(0, "Café"), (750, "Señal")])
        let rtf = Data(#"{\rtf1\ansi 0:00 Opening\par 12:30 Harbor}"#.utf8)
        check(try ChapterImport.text(from: rtf), [(0, "Opening"), (750, "Harbor")])
        XCTAssertThrowsError(try ChapterImport.text(from: Data((0..<600).map { UInt8($0 % 7) })))
    }

    func testCopiedListComesBackTheSame() throws {
        for rate in [film, 25, ntsc, 60_000 / 1001.0] {
            let marks = ChapterMarks(duration: 7000, frameRate: rate)
            let list = [DiscChapter(time: 0, name: "Opening"), DiscChapter(time: marks.timecode.snapped(1801.3)),
                        DiscChapter(time: marks.timecode.snapped(4000.77), name: "12 Days, Later")]
            let back = try parse(marks.text(list, frames: true), rate: rate, duration: 7000)
            XCTAssertEqual(back.map(\.name), list.map(\.name))
            for (a, b) in zip(back, list) { XCTAssertEqual(a.time, b.time, accuracy: 1e-6, "\(rate)") }
        }
    }
}
