import CoreGraphics
import Foundation

// A menu page's clip before it's muxed: the moving (or still) picture as
// H.264 and the menu's sound as AC-3. The filter graphs are plain strings
// built from plain values, so the disc and the studio's preview share them
// and the tests can check them.

enum MenuClipError: LocalizedError {
    case missing(URL)
    case unreadable(URL, String)
    case shortClip(frames: Int, wanted: Int)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .missing(let url):
            return "The menu uses “\(url.lastPathComponent)”, which isn't there any more. Reconnect its drive, or choose another background or music."
        case .unreadable(let url, let why):
            return "The menu can't use “\(url.lastPathComponent)”. \(why)"
        case .shortClip(let frames, let wanted):
            return "The menu's moving background came out \(frames) frames long instead of \(wanted)."
        case .failed(let why):
            return "The menu's clip couldn't be made. \(why)"
        }
    }
}

/// What a menu needs to know about a film or a piece of music it uses.
struct MenuSource: Sendable {
    var url: URL
    var info: MediaInfo
    /// The file's first timestamp. ffmpeg's `-ss` counts from there.
    var fileStart: Double = 0
    /// Where the picture starts and ends, counted the same way.
    var pictureStart: Double = 0
    var pictureEnd: Double

    static func probe(_ url: URL, ffmpeg: URL) async throws -> MenuSource {
        guard FileManager.default.fileExists(atPath: url.path) else { throw MenuClipError.missing(url) }
        // ffprobe is shipped, and installed, next to ffmpeg.
        let sibling = ffmpeg.deletingLastPathComponent().appendingPathComponent("ffprobe")
        let ffprobe = FileManager.default.isExecutableFile(atPath: sibling.path) ? sibling : try ToolLocator.locate().ffprobe
        let output: String
        do {
            output = try await ProcessRunner.run(ffprobe, arguments: [
                "-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path
            ]).stdout
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MenuClipError.unreadable(url, "It isn't a video or sound file that can be read.")
        }
        guard var json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else {
            throw MenuClipError.unreadable(url, "It isn't a video or sound file that can be read.")
        }
        let format = json["format"] as? [String: Any] ?? [:]
        func seconds(_ any: Any?) -> Double? { (any as? String).flatMap(Double.init) }
        let fileStart = seconds(format["start_time"]) ?? 0

        var streams = json["streams"] as? [[String: Any]] ?? []
        let pictures = streams.filter {
            $0["codec_type"] as? String == "video" && ($0["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1
        }
        if pictures.isEmpty {
            // MediaProbe reads films, so it insists on a picture. Music has none.
            streams.append(["codec_type": "video", "index": -1])
            json["streams"] = streams
        }
        let info: MediaInfo
        do { info = try MediaProbe(ffprobe: ffprobe).parse(json) } catch {
            throw MenuClipError.unreadable(url, error.localizedDescription)
        }
        // The sound can start before the picture and run past it, so the
        // file's own start and length aren't enough. To the millisecond
        // below, as a loop's start is, so its first frame isn't skipped.
        let pictureStart = pictures.isEmpty ? 0 : max(0, ((info.videoStartTime - fileStart) * 1000).rounded(.down) / 1000)
        let pictureEnd = pictures.isEmpty ? nil : info.videoDuration.map { info.videoStartTime - fileStart + $0 }
        return MenuSource(url: url, info: info, fileStart: fileStart, pictureStart: pictureStart, pictureEnd: pictureEnd ?? info.pictureDuration)
    }

    var hasPicture: Bool { info.videoStreamIndex >= 0 }

    /// Playing speed on a 23.976 disc. 24p and 25p run a little slow, which
    /// keeps every frame and so keeps motion smooth, as film transfers have
    /// always done it. Other rates play at their own speed and lose or
    /// repeat frames.
    var speed: Double {
        for rate in [24.0, 25.0] where abs(info.frameRate - rate) < 0.01 { return MenuClip.frameRate / rate }
        return 1
    }

    func loop(from start: Double, frames: Int) -> MenuLoop {
        MenuLoop(length: frames, start: start, pictureStart: pictureStart, pictureEnd: pictureEnd, speed: speed)
    }
}

/// Which source frames make up a loop whose last frame leads into its first.
///
/// The clip opens on the source's frame at `start`, so it matches the page's
/// still, and its last frames dissolve into the ones just before `start`.
/// A source that ends before the loop does dissolves back to an earlier
/// point and carries on. Counts are frames of the finished clip.
struct MenuLoop: Equatable, Sendable {
    /// Frames in the clip.
    var length: Int
    /// Frames each dissolve lasts; 0 for a source too short to dissolve.
    var dissolve: Int
    /// Where in the source the clip's first frame is, in seconds. Not quite
    /// the start asked for when that's before the picture or at its very end.
    var begin: Double
    /// Where the source is opened, in seconds.
    var openAt: Double
    /// Frames from there to the clip's first.
    var lead: Int
    /// Set when the source runs out: this many frames from `openAt` repeat.
    var span: Int?

    init(length: Int, start: Double, pictureStart: Double = 0, pictureEnd: Double, speed: Double) {
        let step = speed / MenuClip.frameRate
        // A container's length can be a hair under its last frame's end.
        let slack = 0.05
        let total = max(1, Int((pictureEnd - pictureStart) / step + slack))
        self.length = length
        dissolve = min(24, length / 4, total / 3)
        // To the millisecond, as the page's still was read. A start in the
        // file's last moments moves back to leave room for a dissolve.
        begin = start.isFinite ? (start * 1000).rounded() / 1000 : 0
        begin = max(pictureStart, min(begin, pictureEnd - Double(dissolve + 1) * step))
        let left = max(1, Int((pictureEnd - begin) / step + slack))
        let before = Int((begin - pictureStart) / step + 1e-6)

        if left >= length {
            lead = min(before, dissolve)
        } else {
            // Go back far enough that a pass lasts the whole loop, if the source allows.
            lead = min(before, max(length - left, dissolve))
            span = lead + left
        }
        // Rounded down, so the frame that starts exactly here isn't skipped.
        openAt = max(0, ((begin - Double(lead) * step) * 1e6).rounded(.down) / 1e6)
    }

    // The graphs below number frames from 0. That's N in setpts and n in
    // select and enable, but blend's own N runs one ahead, so its weights
    // work the number out from the time.

    private static let retime = "settb=1001/24000,setpts=N"
    private static let blendFrame = "round(T*24000/1001)"

    /// The last `dissolve` frames give way to the ones before the first.
    private var closing: String {
        let from = length - dissolve
        return "[body][early]blend=all_expr='A+(B-A)*(\(Self.blendFrame)-\(from)+1)/\(dissolve)+0.5':enable='gte(n,\(from))'"
    }

    /// The frames before the clip's first, moved to the clip's end. When the
    /// source has too few of them its first frame holds.
    private func early(of input: String) -> String {
        let have = min(lead, dissolve)
        return "\(input)trim=start_frame=\(lead - have):end_frame=\(max(lead, 1)),"
            + "tpad=start=\(dissolve - max(have, 1)):start_mode=clone,\(Self.retime)+\(length - dissolve)[early]"
    }

    private var body: String { "trim=start_frame=\(lead):end_frame=\(lead + length),\(Self.retime)" }

    /// One pass through the source: `[picture]` in, `[loop]` out.
    var straightGraph: String {
        // A source that ends early after all holds its last frame.
        let whole = "[picture]tpad=stop=-1:stop_mode=clone,trim=end_frame=\(lead + length)"
        guard dissolve > 0 else { return "\(whole),\(body)[loop]" }
        return ["\(whole),split[a][b]", "[a]\(body)[body]", early(of: "[b]"), "\(closing)[loop]"].joined(separator: ";")
    }

    /// Repeats of a prepared file of exactly `span` frames, which has to be
    /// inputs 0 and 1 (both looping) and 2. `[loop]` out.
    ///
    /// Input 0 plays the file through, then skips the head of every later
    /// pass; input 1 skips every tail. Both then repeat each `period` frames
    /// but cut at either end of the dissolve, so mixing from one to the
    /// other there hides both cuts.
    func repeatingGraph(span: Int) -> String {
        guard dissolve > 0 else { return "[0:v]\(Self.retime),\(body)[loop]" }
        let period = span - dissolve
        func phase(_ n: String) -> String { "mod(\(n)+\(lead),\(period))" }
        return [
            "[0:v]select='lt(n,\(span))+gte(mod(n,\(span)),\(dissolve))',\(Self.retime),\(body)[leaving]",
            "[1:v]select='lt(mod(n,\(span)),\(period))',\(Self.retime),\(body)[coming]",
            "[leaving][coming]blend=all_expr='A+(B-A)*(\(phase(Self.blendFrame))+1)/\(dissolve)+0.5':"
                + "enable='gte(n+\(lead),\(period))*lt(\(phase("n")),\(dissolve))'[body]",
            early(of: "[2:v]"),
            "\(closing)[loop]"
        ].joined(separator: ";")
    }
}

/// The filters that turn a source into a page's picture.
struct MenuPicture: Sendable {
    var motion: MenuMotion
    var source: MenuSource
    /// 1 for the disc, 2 for the preview's half size.
    var shrink = 1

    private var frame: CGRect {
        CGRect(x: 0, y: 0, width: 1920 / shrink, height: 1080 / shrink)
    }

    private var placement: CGRect {
        let p = motion.placement, k = CGFloat(shrink)
        let x = (p.minX / k).rounded(), y = (p.minY / k).rounded()
        return CGRect(x: x, y: y, width: max(1, (p.maxX / k).rounded() - x), height: max(1, (p.maxY / k).rounded() - y))
    }

    /// The part of the placement that's on the frame.
    private var visible: CGRect {
        let v = placement.intersection(frame)
        return v.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : v
    }

    /// The source as SDR frames at the menu's rate, covering the visible
    /// part of the placement exactly. No labels.
    var sourceFilters: String {
        var f: [String] = []
        let speed = source.speed
        if motion.deinterlace {
            // Ahead of everything, while the fields are intact. When the
            // rate is about to be thinned out, thinning from fields is smoother.
            f.append("bwdif=mode=\(speed == 1 ? "send_field" : "send_frame"):parity=auto:deint=all")
        }
        f.append("setpts=(PTS-STARTPTS)/\(String(format: "%.8f", speed))")
        f.append("fps=24000/1001")
        if abs(source.info.sampleAspect - 1) > 0.001 { f.append("scale=w=trunc(iw*sar/2)*2:h=ih:flags=lanczos,setsar=1") }
        let p = placement, v = visible
        let matrix = source.info.isUntaggedHD && motion.hdrTransfer == nil ? ":in_color_matrix=bt709" : ""
        f.append("scale=\(Int(p.width)):\(Int(p.height)):force_original_aspect_ratio=increase:force_divisible_by=2:flags=lanczos\(matrix)")
        // Tonemapping after the resize is several times faster on a 4K master.
        if let transfer = motion.hdrTransfer { f += BluRayEncoder.tonemapFilters(transfer: transfer) }
        f.append("format=gbrp")
        f.append("crop=\(Int(v.width)):\(Int(v.height)):(iw-\(Int(p.width)))/2+\(Int(v.minX - p.minX)):(ih-\(Int(p.height)))/2+\(Int(v.minY - p.minY))")
        f.append("setsar=1")
        return f.joined(separator: ",")
    }

    /// `[loop]` and the overlay image (`overlay`, such as "[1:v]") in, the
    /// finished page out as `[page]`, in RGB as MenuRenderer draws it.
    func pageGraph(overlay: String) -> String {
        var f: [String] = []
        if case .tinted(let tint) = motion.treatment { f.append(Self.tintFilter(tint)) }
        let v = visible
        if v != frame {
            f.append("pad=\(Int(frame.width)):\(Int(frame.height)):\(Int(v.minX)):\(Int(v.minY)):color=\(Self.hex(motion.ground))")
        }
        f.append("null")
        return "[loop]\(f.joined(separator: ","))[base];"
            + "\(overlay)scale=\(Int(frame.width)):\(Int(frame.height)):flags=area,format=gbrap[top];"
            + "[base][top]overlay=format=gbrp[page]"
    }

    /// CoreGraphics' luminosity blend of a picture over a flat tint, which
    /// is how the Typographic style draws its still. The result only depends
    /// on the picture's lightness, so it's a grey mix and a curve per channel:
    /// the tint moved to that lightness, with its saturation pulled in where
    /// a channel would leave 0...1.
    static func tintFilter(_ tint: MenuColor) -> String {
        let light = 0.3 * tint.r + 0.59 * tint.g + 0.11 * tint.b
        let below = light - min(tint.r, tint.g, tint.b)
        let above = max(tint.r, tint.g, tint.b) - light
        func curve(_ channel: Double) -> String {
            guard below > 1e-6, above > 1e-6 else { return "val" }
            return String(format: "'val+maxval*%.6f*min(1,min(val/maxval/%.6f,(1-val/maxval)/%.6f))+0.5'",
                          channel - light, below, above)
        }
        let grey = ["r", "g", "b"].map { "\($0)r=.3:\($0)g=.59:\($0)b=.11" }.joined(separator: ":")
        return "colorchannelmixer=\(grey),lutrgb=r=\(curve(tint.r)):g=\(curve(tint.g)):b=\(curve(tint.b))"
    }

    private static func hex(_ c: MenuColor) -> String {
        func byte(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "0x%02X%02X%02X", byte(c.r), byte(c.g), byte(c.b))
    }
}

/// Makes the elementary streams of a menu's clips with ffmpeg.
struct MenuClip {
    let ffmpeg: URL
    /// Takes the intermediate files.
    let workDir: URL
    var logger: RunLogger?

    /// 1080p23.976: every BD player supports it, whatever the film's format.
    static let frameRate = 24000.0 / 1001

    static func frames(loopSeconds: Double) -> Int {
        // A still menu plays a second and holds.
        loopSeconds > 0 ? max(24, Int((loopSeconds * frameRate).rounded())) : 24
    }

    static func seconds(frames: Int) -> Double { Double(frames) / frameRate }

    // MARK: Picture

    /// One ffmpeg run: a page's picture `frames` long as `[v]`, and the
    /// sound as `[a]` when there is one. `output` maps and encodes them.
    func render(_ page: MenuPage, frames: Int, shrink: Int = 1, name: String, sound: Sound? = nil,
                sources: MenuSourceCache, output: [String]) async throws {
        let picture = workDir.appendingPathComponent("\(name).png")
        var inputs: [String]
        var graph: String
        var used = 1
        if let motion = page.motion {
            let source = try await sources.source(motion.source)
            guard source.hasPicture else { throw MenuClipError.unreadable(source.url, "It has no picture.") }
            let filters = MenuPicture(motion: motion, source: source, shrink: shrink)
            let loop = source.loop(from: motion.start, frames: frames)
            inputs = ["-ss", String(format: "%.6f", loop.openAt), "-i", source.url.path]
            graph = "[0:\(source.info.videoStreamIndex)]\(filters.sourceFilters)"
            if let span = loop.span {
                // Repeating the source itself would mean decoding it once per
                // pass. A copy at the menu's size and rate loops cheaply.
                let copy = workDir.appendingPathComponent("\(name)-pass.mov")
                try await run(inputs + [
                    "-filter_complex", "\(graph),tpad=stop=-1:stop_mode=clone,trim=end_frame=\(span)[v]",
                    "-map", "[v]", "-c:v", "libx264rgb", "-preset", "ultrafast", "-qp", "6", "-bf", "0", copy.path
                ], reading: source.url, name: "ffmpeg \(name) background")
                let looped = ["-stream_loop", "-1", "-i", copy.path]
                inputs = looped + looped + ["-i", copy.path]
                graph = loop.repeatingGraph(span: span)
                used = 3
            } else {
                graph += "[picture];" + loop.straightGraph
            }
            try MenuImageIO.writePNG(motion.overlay, to: picture)
            inputs += ["-i", picture.path]
            graph += ";" + filters.pageGraph(overlay: "[\(used):v]")
        } else {
            try MenuImageIO.writePNG(page.background, to: picture)
            inputs = ["-loop", "1", "-framerate", "24000/1001", "-i", picture.path]
            graph = "[0:v]scale=\(1920 / shrink):\(1080 / shrink)[page]"
            used = 0
        }
        graph += ";[page]scale=out_color_matrix=bt709:out_range=tv,format=yuv420p[v]"
        if let sound {
            inputs += Self.rawSound + ["-i", sound.file.path]
            graph += ";[\(used + 1):a]\(sound.filter)[a]"
        }
        try await run(inputs + ["-filter_complex", graph, "-map", "[v]", "-frames:v", "\(frames)", "-r", "24000/1001"] + output,
                      reading: page.motion?.source, name: "ffmpeg \(name)")
    }

    /// H.264 that meets the Blu-ray constraints: level 4.1, four slices,
    /// HRD, AUDs, SPS/PPS on every IDR, closed one-second GOPs. The peak
    /// leaves room under 16 Mbit/s for the sound and the transport stream.
    /// Moving pages add B-frames and references; a still has no use for them.
    static func discVideo(moving: Bool, to output: URL) -> [String] {
        let x264 = [
            "bluray-compat=1", "level=4.1", "keyint=24", "min-keyint=24",
            moving ? "bframes=3:b-pyramid=none:weightp=0:ref=3" : "bframes=0:ref=1:scenecut=0",
            "open-gop=0", "aud=1", "nal-hrd=vbr", "repeat-headers=1",
            "colorprim=bt709", "transfer=bt709", "colormatrix=bt709", "slices=4"
        ].joined(separator: ":")
        return ["-c:v", "libx264", "-preset", "medium"] + (moving ? [] : ["-tune", "stillimage"]) + [
            "-profile:v", "high", "-level:v", "4.1",
            "-crf", moving ? "17" : "16", "-maxrate", "15000k", "-bufsize", "15000k", "-x264-params", x264
        ] + bt709 + ["-f", "h264", output.path]
    }

    static let bt709 = ["-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709", "-color_range", "tv"]

    // MARK: Sound

    /// The menu's sound, decoded once for every page.
    struct Sound {
        /// Raw 48 kHz stereo floats.
        var file: URL
        /// Everything between the decoded sound and an encoder.
        var filter: String
    }

    private static let rawSound = ["-f", "f32le", "-ar", "48000", "-ch_layout", "stereo"]

    /// nil when there's nothing to hear: no audio in the source, or none
    /// after `start`.
    func decode(_ sound: MenuSound, menu pages: [MenuPage], seconds: Double, sources: MenuSourceCache) async throws -> Sound? {
        let source = try await sources.source(sound.source)
        guard sound.tracks != .silence, let first = source.info.firstAudioStream else { return nil }
        var start = sound.start.isFinite ? max(0, sound.start) : 0
        // Under its own picture the sound has to run at the picture's speed.
        // The tenth of a percent for 24p is too little to notice.
        let picture = pages.compactMap(\.motion).first { $0.source == sound.source }
        let speed = picture != nil && source.speed < 0.99 ? source.speed : 1
        // And start where the picture really starts.
        if let picture, picture.start == sound.start {
            start = source.loop(from: picture.start, frames: Self.frames(loopSeconds: seconds)).begin
        }

        // The pipeline's own track mapping, as if the file began at `start`:
        // a track that began earlier is already playing there.
        var info = source.info
        info.videoStartTime = 0
        for i in info.audioStreams.indices {
            info.audioStreams[i].startTime = max(0, info.audioStreams[i].startTime - source.fileStart - start)
        }
        let mapped = BluRayEncoder.audioArguments(source: sound.tracks ?? .stream(first.ffmpegIndex),
                                                  input: sound.source, info: info, bitrateKbps: 192)
            .prefix { $0 != "-c:a" }
        let file = workDir.appendingPathComponent("menu-sound.f32")
        try await run(["-ss", String(format: "%.3f", start)] + mapped + [
            "-t", String(format: "%.3f", seconds * speed), "-ac", "2", "-ar", "48000", "-c:a", "pcm_f32le", "-f", "f32le", file.path
        ], reading: sound.source, name: "ffmpeg menu sound")
        let bytes = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        let heard = Double(bytes / 8) / 48000 / speed
        guard heard > 0.05 else { return nil }
        return Sound(file: file, filter: Self.soundFilter(heard: min(heard, seconds), volume: sound.volume, speed: speed))
    }

    /// `heard` is how much of the loop has sound. The start fades in just
    /// enough not to click. The end fades slowly, so the moment of silence
    /// while a player goes back to the start of the clip sounds meant.
    static func soundFilter(heard: Double, volume: Double, speed: Double = 1) -> String {
        let fadeIn = min(0.4, heard / 8), fadeOut = min(2, heard / 4)
        let level = volume.isFinite ? min(max(volume, 0), 1) : 1
        // The limiter catches a 5.1 fold-down that adds up past full scale,
        // with room for what AC-3 adds to a peak.
        return (speed == 1 ? "" : String(format: "atempo=%.6f,", speed))
            + "alimiter=limit=0.84:level=0:latency=1,"
            + String(format: "volume=%.4f,afade=t=in:d=%.3f,afade=t=out:st=%.3f:d=%.3f,apad",
                     level, fadeIn, heard - fadeOut, fadeOut)
    }

    /// AC-3 frames that last at least `seconds`; silence when `sound` is nil.
    func ac3(_ sound: Sound?, seconds: Double) async throws -> [[UInt8]] {
        let file = workDir.appendingPathComponent("menu-sound.ac3")
        let input = sound.map { Self.rawSound + ["-i", $0.file.path, "-af", $0.filter] }
            ?? ["-f", "lavfi", "-i", "anullsrc=r=48000:cl=stereo"]
        try await run(input + ["-t", String(format: "%.3f", seconds + 0.1), "-c:a", "ac3", "-b:a", "192k", "-f", "ac3", file.path],
                      reading: nil, name: "ffmpeg menu audio")
        let frames = M2TSMuxer.ac3Frames(try Data(contentsOf: file))
        return Array(frames.prefix(Int((seconds * 48000 / 1536).rounded(.up))))
    }

    // MARK: ffmpeg

    func run(_ args: [String], reading: URL?, name: String) async throws {
        let args = ["-hide_banner", "-y"] + args
        let recorder = logger?.beginSubprocess(name: name, executable: ffmpeg, arguments: args)
        do {
            let result = try await ProcessRunner.run(ffmpeg, arguments: args, onStderrLine: { recorder?.recordStderr($0) })
            recorder?.finish(exitCode: result.exitCode)
        } catch {
            recorder?.finish(exitCode: -1)
            guard case ProcessRunner.RunnerError.nonZeroExit(_, let stderr) = error else { throw error }
            if stderr.contains("No space left on device") { throw MenuClipError.failed("The disk is full.") }
            let why = stderr.split(separator: "\n").last { !$0.hasPrefix("Conversion failed") }.map(String.init) ?? ""
            throw reading.map { MenuClipError.unreadable($0, why) } ?? MenuClipError.failed(why)
        }
    }
}

/// Probes each file a menu uses once, however many pages use it.
actor MenuSourceCache {
    private let ffmpeg: URL
    private var known: [URL: MenuSource] = [:]

    init(ffmpeg: URL) { self.ffmpeg = ffmpeg }

    func source(_ url: URL) async throws -> MenuSource {
        if let hit = known[url] { return hit }
        let source = try await MenuSource.probe(url, ffmpeg: ffmpeg)
        known[url] = source
        return source
    }
}
