import XCTest
@testable import Lacquer

/// Subtitle files as people have them, rewritten as the plain SubRip that
/// tsMuxeR reads to the end.
final class SubtitlePrepTests: XCTestCase {
    private typealias Cue = SubtitlePrep.Cue

    func testPlainSubRipComesThroughAsItIs() {
        let srt = """
        1
        00:00:01,000 --> 00:00:02,500
        We sail at nine.

        2
        01:02:03,040 --> 01:02:05,000
        - Who's there?
        - <i>Nobody.</i>


        """
        let cues = SubtitlePrep.cues(in: srt)
        XCTAssertEqual(cues, [Cue(start: 1000, end: 2500, text: ["We sail at nine."]),
                              Cue(start: 3_723_040, end: 3_725_000, text: ["- Who's there?", "- <i>Nobody.</i>"])])
        XCTAssertEqual(SubtitlePrep.srt(cues), srt)
    }

    func testWebVTTLosesItsNotesStylesAndCueNames() {
        let vtt = """
        WEBVTT - Night Ferry
        Kind: captions

        STYLE
        ::cue { color: yellow }

        NOTE Checked by Marta,
        second pass

        opening
        00:01.000 --> 00:02.500 align:start position:10%
        We sail at nine.

        NOTE
        12

        01:00:03.250 --> 01:00:04.000
        1984
        """
        XCTAssertEqual(SubtitlePrep.cues(in: vtt), [Cue(start: 1000, end: 2500, text: ["We sail at nine."]),
                                                    Cue(start: 3_603_250, end: 3_604_000, text: ["1984"])])
    }

    /// tsMuxeR draws <i>, <b> and <u>, and puts any other mark on screen as text.
    func testMarksThatWouldShowOnScreenAreTakenOut() {
        let vtt = """
        WEBVTT

        00:01.000 --> 00:02.000
        <v Marta>Hello &amp; goodbye</v>
        <c.yellow>Two</c> <i.loud>loud</i> <00:00:01.500>words &lt;3

        00:03.000 --> 00:04.000
        <c></c>
        """
        XCTAssertEqual(SubtitlePrep.cues(in: vtt).map(\.text), [["Hello & goodbye", "Two <i>loud</i> words <3"]])
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n{\\an8}<i>Up top</i>\n<font color=\"#ffff00\">a < b</font> &amp; {c}\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["<i>Up top</i>", "<font color=\"#ffff00\">a < b</font> &amp; {c}"]])
    }

    func testOldMacAndWindowsLineEnds() {
        let lines = ["1", "00:00:01,000 --> 00:00:02,000", "One", "", "2", "00:00:03,000 --> 00:00:04,000", "Two", ""]
        let expected = [Cue(start: 1000, end: 2000, text: ["One"]), Cue(start: 3000, end: 4000, text: ["Two"])]
        for end in ["\r", "\r\n", "\n"] { XCTAssertEqual(SubtitlePrep.cues(in: lines.joined(separator: end)), expected) }
    }

    func testABlankLineInsideACueDoesNotCutItShort() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nOne\n \nstill one\n\n2\n00:00:03,000 --> 00:00:04,000\nTwo\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["One", "still one"], ["Two"]])
        XCTAssertFalse(SubtitlePrep.srt(SubtitlePrep.cues(in: srt)).contains("One\n\n"))
    }

    func testNumbersCanBeMissingAndAreWrittenAgain() {
        let srt = "00:00:01,000 --> 00:00:02,000\nOne\n\n00:00:03,5 --> 00:00:04\n1984\n\n00:00:05,000 --> 00:00:06,000\nThree\n"
        let cues = SubtitlePrep.cues(in: srt)
        XCTAssertEqual(cues.map(\.text), [["One"], ["1984"], ["Three"]])
        XCTAssertEqual(cues[1].start, 3500)
        XCTAssertTrue(SubtitlePrep.srt(cues).hasPrefix("1\n00:00:01,000 --> 00:00:02,000\nOne\n\n2\n00:00:03,500 --> 00:00:04,000\n1984\n\n3\n"))
    }

    func testABlankLineAfterEveryLine() {
        let lines = ["1", "00:00:01,000 --> 00:00:02,000", "One", "1984", "", "2", "00:00:03,000 --> 00:00:04,000", "Two", ""]
        let expected = [["One", "1984"], ["Two"]]
        // The second is a Windows file whose line ends were converted twice.
        for end in ["\n\n", "\r\r\n", "\r\n\r\n"] {
            XCTAssertEqual(SubtitlePrep.cues(in: lines.joined(separator: end)).map(\.text), expected, end.debugDescription)
        }
    }

    /// The second cue was put in by hand, without a number.
    func testALineThatIsOnlyANumberStays() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nHow many?\n7\n\n00:00:03,000 --> 00:00:04,000\nSeven.\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["How many?", "7"], ["Seven."]])
    }

    func testABlankLineAfterOneNumber() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\nOne\n\n2\n\n00:00:03,000 --> 00:00:04,000\nTwo\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["One"], ["Two"]])
    }

    func testCuesComeOutInTheOrderTheyShow() {
        let srt = "1\n00:00:05,000 --> 00:00:06,000\nSecond\n\n2\n00:00:01,000 --> 00:00:02,000\nFirst\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["First"], ["Second"]])
    }

    func testMistypedTimes() throws {
        func file(_ timing: String) -> String { "1\n00:00:01,000 --> 00:00:02,000\nOne --> two\n\n2\n\(timing)\nTwo\n" }
        for timing in ["00:00:03:500 --> 00:00:04,000", "00:00:03, 500 --> 00:00:04 ,000", "00:03.500 --> 00:04", "00:03:500 --> 00:04:000",
                       "00:00:03,500 -> 00:00:04,000", "00:00:03,500 —> 00:00:04,000", "00:00:03,500 -- > 00:00:04,000",
                       "00:00:03,500 --&gt; 00:00:04,000", "00:00:03.500000 --> 00:00:04.000000", "00:00:03,500 --> 00:00:04,000  X1:10 X2:20"] {
            XCTAssertNil(SubtitlePrep.badTiming(in: file(timing)), timing)
            XCTAssertEqual(SubtitlePrep.cues(in: file(timing)).last, Cue(start: 3500, end: 4000, text: ["Two"]), timing)
        }
        for timing in ["00:00:03:12 --> 00:00:04:00", "00:00:O3,500 --> 00:00:04,000", "--> 00:00:04,000",
                       "00:00:03,500 --> 00:00:O4,000", "00:01:03,500 --> 00:01.04,000", "00:01:03,500 --> 00:01;04,000",
                       "00:01:03,500 --> 00:0104,000", "00:01:03,500 --> 00:01: 04,500", "00:00:03,500 --> 00:00:04:12",
                       "00:00:03,500 - 00:00:04,000", "00:00:03,500  00:00:04,000", "00.00.03,500 --> 00.00.04,000",
                       "00;00;03,500 --> 00;00;04,000", "00: 00: 03,500 --> 00: 00: 04,000",
                       // The end reads as 12 seconds, or was typed before the start.
                       "00:12:03,500 --> 00:12 04,000", "00:00:59,500 --> 00:00:02,000", "9999999999999999999:00:03,500 --> 00:00:04,000"] {
            XCTAssertEqual(SubtitlePrep.badTiming(in: file(timing))?.line, 6, timing)
        }
        // Not times of a cue.
        for words in ["5:30 -> 6:30", "10:30:00 - 11:45:00", "At 5:30.", "3 --> 4", "1, 2, 3 --> 4", "00:00:03.5 is the record",
                      "1:43.26 -> 1:42.91", "1:43.260 to 1:42.910", "1:02.41, 1:03.12, 1:01.98"] {
            let srt = "1\n00:00:01,000 --> 00:00:02,000\n\(words)\n"
            XCTAssertNil(SubtitlePrep.badTiming(in: srt), words)
            XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [[words]], words)
        }
        let srt = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-\(UUID().uuidString).srt")
        defer { try? FileManager.default.removeItem(at: srt) }
        try Data(file("00:00:03:12 --> 00:00:04:00").utf8).write(to: srt)
        XCTAssertThrowsError(try SubtitlePrep.read(srt)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Line 6 of “\(srt.lastPathComponent)” has a time Lacquer can't read: 00:00:03:12"),
                          $0.localizedDescription)
        }
        XCTAssertEqual(SubtitlePrep.badTiming(in: file("00:00:59,500 --> 00:00:02,000"))?.problem, "ends before it starts")
    }

    func testACueWithNothingToShowIsLeftOut() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n\n2\n00:00:03,000 --> 00:00:03,000\nNo time\n\n3\n00:00:05,000 --> 00:00:06,000\nThree\n"
        XCTAssertEqual(SubtitlePrep.cues(in: srt).map(\.text), [["Three"]])
    }

    func testAFileWithNoSubtitlesIsRefusedByName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-subtitles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Night Ferry.srt")
        for text in ["", "\n\n", "Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,Hello", "1\n00:00:01,000 --> 00:00:02,000\n\n"] {
            try Data(text.utf8).write(to: file)
            XCTAssertThrowsError(try SubtitlePrep.read(file), text) {
                XCTAssertTrue($0.localizedDescription.hasPrefix("“Night Ferry.srt” has no subtitles in it"), $0.localizedDescription)
            }
            let out = dir.appendingPathComponent("out.srt")
            XCTAssertThrowsError(try SubtitlePrep.writeSRT(from: file, to: out))
            XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        }
        // A Windows file from an older tool.
        try Data([0x31, 0x0D, 0x0A] + Array("00:00:01,000 --> 00:00:02,000\r\nCaf".utf8) + [0xE9, 0x0D, 0x0A]).write(to: file)
        XCTAssertEqual(try SubtitlePrep.read(file), [Cue(start: 1000, end: 2000, text: ["Café"])])
    }
}
