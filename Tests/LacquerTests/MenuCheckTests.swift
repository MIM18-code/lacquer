import CoreGraphics
import XCTest
@testable import Lacquer

/// What's wrong with a menu has to come out before the first picture is
/// encoded: the menu is written last, hours later.
final class MenuCheckTests: XCTestCase {
    private var dir: URL!
    private var tools: ExternalTools!

    override func setUpWithError() throws {
        guard let found = try? ToolLocator.locate() else { throw XCTSkip("needs the bundled tools") }
        tools = found
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("menu-check-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func make(_ name: String, _ args: [String]) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "error", "-y"] + args + [url.path])
        return url
    }

    private func film() async throws -> URL {
        try await make("film.mp4", ["-f", "lavfi", "-i", "color=s=320x180:r=24:d=1", "-c:v", "libx264"])
    }

    private func request(_ film: URL) async throws -> EncodeRequest {
        var settings = EncodeSettings()
        settings.outputFolderPath = dir.appendingPathComponent("out").path
        settings.twoPass = false
        return EncodeRequest(input: film, info: try await MediaProbe(ffprobe: tools.ffprobe).probe(film), settings: settings,
                             standard: .p1080_24, audio: .silence)
    }

    /// Lettering that's noise all over: no palette makes it small.
    private func noise(_ size: CGSize) -> CGImage {
        let w = Int(size.width), h = Int(size.height)
        var random = SystemRandomNumberGenerator()
        let px = (0..<(w * h)).flatMap { _ -> [UInt8] in
            let v: UInt8 = random.next() % 2 == 0 ? 0 : 255
            return [v, v, v, 255]
        }
        return MenuImageIO.image(width: w, height: h, straightRGBA: px)!
    }

    func testAMenuThatCannotBeWrittenStopsBeforeAnythingIsEncoded() async throws {
        let film = try await film()
        // Opens as a picture, but says nothing about its length.
        let endless = try await make("raw.h264", ["-f", "lavfi", "-i", "color=s=320x180:r=24:d=1", "-c:v", "libx264"])
        let wide = noise(CGSize(width: 1500, height: 800))
        let cases: [(String, String, (inout DiscMenu) -> Void)] = [
            ("a button off the frame", "runs off", { $0.pages[1].buttons[0].rect.origin.x = 1700 }),
            ("graphics too big for a player", "Use fewer or simpler buttons", {
                $0.pages[0].buttons[0].rect = CGRect(x: 200, y: 100, width: 1500, height: 800)
                $0.pages[0].buttons[0].normal = wide
                $0.pages[0].buttons[0].selected = wide
                $0.pages[0].buttons[0].activated = wide
            }),
            ("a background with no length", "raw.h264", { MenuDemo.addMotion(to: &$0, film: endless, start: 0); $0.sound = nil }),
            ("sound that can't be read", "film.log", { [dir] in $0.sound = MenuSound(source: dir!.appendingPathComponent("film.log")) })
        ]
        try Data("not music".utf8).write(to: dir.appendingPathComponent("film.log"))
        for (what, words, change) in cases {
            var r = try await request(film)
            var menu = MenuDemo.make(title: "T", chapterTimes: [0], subtitles: false)
            change(&menu)
            r.menu = menu
            let encoded = CancelFlag()
            do {
                _ = try await EncodePipeline(tools: tools, capabilities: .none).run(
                    r, onStage: { stage, _ in if stage == .encodingVideo { encoded.set() } }, onLog: { _ in })
                XCTFail("\(what): made a disc")
            } catch {
                XCTAssertTrue(error.localizedDescription.hasPrefix("Menu check failed"), "\(what): \(error.localizedDescription)")
                XCTAssertTrue(error.localizedDescription.contains(words), "\(what): \(error.localizedDescription)")
            }
            XCTAssertFalse(encoded.isSet, "\(what): only found after the encode")
        }
    }

    func testStoppingWhileTheMusicIsCheckedIsNotAFailure() async throws {
        let film = try await film()
        let music = try await make("song.wav", ["-f", "lavfi", "-i", "sine=d=1"])
        // An ffprobe that hangs on the one question about the music.
        let asked = dir.appendingPathComponent("asked"), slow = dir.appendingPathComponent("ffprobe")
        try """
            #!/bin/sh
            case "$*" in *select_streams*) touch '\(asked.path)'; exec sleep 60;; esac
            exec '\(tools.ffprobe.path)' "$@"
            """.write(to: slow, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        var r = try await request(film)
        var template = MenuTemplate()
        template.music = .file(path: music.path, start: 0)
        r.menuTemplate = template
        let request = r, slowTools = ExternalTools(ffmpeg: tools.ffmpeg, ffprobe: slow, tsMuxeR: tools.tsMuxeR)
        let run = Task {
            try await EncodePipeline(tools: slowTools, capabilities: .none).run(request, onStage: { _, _ in }, onLog: { _ in })
        }
        for _ in 0..<600 where !FileManager.default.fileExists(atPath: asked.path) { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: asked.path))
        run.cancel()
        do {
            _ = try await run.value
            XCTFail("finished after being stopped")
        } catch { XCTAssertTrue(error is CancellationError, error.localizedDescription) }
    }
}
