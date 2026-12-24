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
}
