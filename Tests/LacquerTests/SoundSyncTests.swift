import XCTest
@testable import Lacquer

/// Where a click in the source comes out on the disc. The bundled ffmpeg
/// makes small files whose streams start at different times, and the
/// encoder's own arguments turn their sound into AC-3.
final class SoundSyncTests: XCTestCase {
    private var dir: URL!
    private var tools: ExternalTools!

    override func setUpWithError() throws {
        guard let found = try? ToolLocator.locate() else { throw XCTSkip("no ffmpeg available") }
        tools = found
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    /// The picture starts 2 s in. Mono tracks 1, 2 and 3 start at 0, 1 and
    /// 2.5 s, and every one clicks 3.2 s in.
    private func staggered(_ name: String, codec: String) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        let tracks = [0, 1, 2.5].flatMap { start in
            ["-itsoffset", "\(start)", "-f", "lavfi", "-i",
             "aevalsrc='if(between(t,\(3.2 - start),\(3.23 - start)),0.8*sin(2*PI*2000*t),0)':s=48000:d=\(5 - start)"]
        }
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y"] + tracks + [
            "-itsoffset", "2", "-f", "lavfi", "-i", "color=black:s=64x36:r=24:d=3",
            "-map", "3:v", "-map", "0:a", "-map", "1:a", "-map", "2:a",
            "-c:v", "libx264", "-bf", "0", "-c:a", codec, url.path])
        return url
    }

    /// Seconds from the start of the disc's sound to the click in each channel.
    private func clicks(_ source: AudioSource, in file: URL, _ info: MediaInfo) async throws -> [Double?] {
        let ac3 = dir.appendingPathComponent("out.ac3"), raw = dir.appendingPathComponent("out.f32")
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y"]
            + BluRayEncoder.audioArguments(source: source, input: file, info: info, bitrateKbps: 448) + ["-f", "ac3", ac3.path])
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y", "-i", ac3.path, "-ac", "2", "-f", "f32le", raw.path])
        let samples = try Data(contentsOf: raw).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        return (0..<2).map { ch in
            stride(from: ch, to: samples.count, by: 2).first { abs(samples[$0]) > 0.2 }.map { Double($0 / 2) / 48000 }
        }
    }

    func testEveryTrackLinesUpWithThePicture() async throws {
        for (name, codec) in [("film.mkv", "pcm_s16le"), ("film.mov", "pcm_s16le"), ("film.mp4", "aac"), ("film.ts", "ac3")] {
            let file = try await staggered(name, codec: codec)
            let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(file)
            XCTAssertEqual(info.audioStreams.map { $0.startTime - info.videoStartTime }.map { ($0 * 10).rounded() / 10 }, [-2, -1, 0.5], name)
            let tracks = info.audioStreams.map(\.ffmpegIndex)
            for source in tracks.map(AudioSource.stream)
                + [.discrete([tracks[0], tracks[1]], .smpte), .discrete([tracks[1], tracks[2]], .smpte)] {
                for click in try await clicks(source, in: file, info) {
                    // 3.2 s into the file is 1.2 s after its first picture.
                    XCTAssertEqual(try XCTUnwrap(click, "\(name) \(source): no click"), 1.2, accuracy: 0.03, "\(name) \(source)")
                }
            }
        }
    }

    // MARK: Mono tracks of different lengths

    /// 60 Hz, which every channel of a 5.1 disc carries, louder for a moment
    /// 1 s and 3 s in. `offsets` are when the tracks start; `lengths` are when
    /// they end. The picture lasts 4 s.
    private func uneven(_ name: String, lengths: [Double], offsets: [Double]? = nil) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        let tracks = lengths.enumerated().flatMap { k, end -> [String] in
            let start = offsets?[k] ?? 0
            return ["-itsoffset", "\(start)", "-f", "lavfi", "-i",
                    "aevalsrc='(0.1+0.7*(between(t,\(1 - start),\(1.2 - start))+between(t,\(3 - start),\(3.2 - start))))*sin(2*PI*60*(t+\(start)))':s=48000:d=\(end - start)"]
        }
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y"] + tracks
            + ["-f", "lavfi", "-i", "color=black:s=64x36:r=24:d=4", "-map", "\(lengths.count):v"]
            + lengths.indices.flatMap { ["-map", "\($0):a"] } + ["-c:v", "libx264", "-c:a", "pcm_s24le", url.path])
        return url
    }

    /// The disc's sound, one array of samples for each channel.
    private func channels(_ source: AudioSource, in file: URL, _ info: MediaInfo) async throws -> [[Float]] {
        let ac3 = dir.appendingPathComponent("out.ac3"), raw = dir.appendingPathComponent("out.f32")
        try await BluRayEncoder(ffmpeg: tools.ffmpeg).encodeAudio(input: file, audioOut: ac3, source: source, info: info,
                                                                  bitrateKbps: 640, progress: { _ in })
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y", "-i", ac3.path, "-f", "f32le", raw.path])
        let samples = try Data(contentsOf: raw).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let count = source.channelCount
        return (0..<count).map { ch in stride(from: ch, to: samples.count, by: count).map { samples[$0] } }
    }

    private func level(_ channel: [Float], _ from: Double, _ to: Double) -> Float {
        let part = channel[min(channel.count, Int(from * 48000))..<min(channel.count, Int(to * 48000))]
        return part.isEmpty ? 0 : (part.reduce(0) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
    }

    func testAShortMonoTrackDoesNotEndTheOthers() async throws {
        // Which track each channel of the disc comes from.
        let smpte = [0, 1, 2, 3, 4, 5], film = [0, 2, 1, 5, 3, 4]
        for (name, lengths, offsets, order, from) in [
            ("first short.mov", [1.5, 4], nil, DiscreteOrder.smpte, [0, 1]),
            ("second short.mkv", [4, 1.5], nil, .smpte, [0, 1]),
            // The long one runs past the picture.
            ("long.mov", [1.5, 6], nil, .smpte, [0, 1]),
            ("late and short.mkv", [4, 2.5], [0, 0.5], .smpte, [0, 1]),
            ("surround.mov", [4, 6, 1.5, 4, 2.5, 4], nil, .smpte, smpte),
            ("film order.mov", [1.5, 4, 6, 2.5, 4, 4], nil, .film, film)
        ] as [(String, [Double], [Double]?, DiscreteOrder, [Int])] {
            let file = try await uneven(name, lengths: lengths, offsets: offsets)
            let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(file)
            let sound = try await channels(.discrete(info.audioStreams.map(\.ffmpegIndex), order), in: file, info)
            XCTAssertEqual(sound.count, lengths.count, name)
            // As long as the picture, to the end of an AC-3 frame.
            let seconds = Double(sound[0].count) / 48000
            XCTAssertGreaterThanOrEqual(seconds, 3.99, name)
            XCTAssertLessThanOrEqual(seconds, 4 + 1536.0 / 48000, name)
            for (ch, track) in from.enumerated() {
                let what = "\(name), channel \(ch), track \(track + 1)"
                let before = level(sound[ch], 0.6, 0.9), after = level(sound[ch], 3.4, 3.9)
                print("MONO LENGTHS \(what), \(lengths[track]) s: \(before) before, \(after) after")
                XCTAssertEqual(before, 0.0707, accuracy: 0.01, what)
                XCTAssertEqual(after, lengths[track] >= 4 ? 0.0707 : 0, accuracy: lengths[track] >= 4 ? 0.01 : 0.001, what)
                // Still in step, before the short ones end and after.
                for mark in [1.0, 3] where lengths[track] > mark {
                    let start = Int((mark - 0.3) * 48000)
                    let loud = sound[ch].dropFirst(start).firstIndex { abs($0) > 0.4 }
                    XCTAssertEqual(Double(try XCTUnwrap(loud, what)) / 48000, mark, accuracy: 0.01, what)
                }
            }
        }
    }

    /// Nothing is left to play after the longest one.
    func testEveryMonoTrackShorterThanThePicture() async throws {
        let file = try await uneven("short.mov", lengths: [1.5, 2.5])
        let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(file)
        let sound = try await channels(.discrete(info.audioStreams.map(\.ffmpegIndex), .smpte), in: file, info)
        XCTAssertEqual(Double(sound[0].count) / 48000, 2.5, accuracy: 0.04)
        XCTAssertEqual(level(sound[1], 1.8, 2.4), 0.0707, accuracy: 0.01)
    }
}
