import Foundation

/// `Lacquer --headless --input FILE [options]` runs one encode
/// without a window. Exit code 0 on success, 1 on failure, 2 on bad usage.
enum HeadlessCLI {
    static let usage = """
    usage: --headless --input FILE [--output-dir DIR] [--mode bdmv|iso|m2ts]
           [--disc bd25|bd50] [--standard auto|1080p23.976|1080p24|1080i29.97|1080i25|720p59.94|720p50|720p23.976|720p24]
           [--audio auto|N|mono5.1|mono5.1-film|monostereo|silence] [--audio-kbps 448|640]
           [--one-pass] [--chapters none|5|10|"00:00,05:30" | --chapters-file FILE]
           [--srt FILE] [--srt-lang eng] [--extra PATH[=NAME]]...
           [--menu STYLE] [--menu-template FILE.json] [--menu-title TEXT] [--menu-subtitle TEXT]
           [--menu-demo [--menu-loop SECONDS] [--menu-motion SECONDS]] [--plan-only]
           --headless --iso-from BDMV_FOLDER --output FILE.iso [--label NAME]

    --menu designs a menu with a still from the film as the background, as the
    app would. STYLE is \(MenuStylePreset.allCases.map(\.rawValue).joined(separator: ", ")).
    --menu-template takes the whole design from a MenuTemplate as JSON: any
    look, a moving background, music. What the file leaves out is as the app
    suggests for the film; --menu, --menu-title and --menu-subtitle go on top.
    --menu-demo adds a plain generated menu (Play, Scenes, Subtitles, Extras);
    --menu-loop 0 makes it a still menu instead of a 30 s loop (600 s at most).
    --menu-motion plays the film, with its sound, behind the generated menu,
    from that many seconds in.
    --extra puts a trailer or making-of on the disc, reached from the menu.
    Repeat it for more. NAME is what the menu calls it.
    --chapters-file reads a JSON array of {"time": SECONDS, "name": TEXT,
    "frame": SECONDS}, the last two optional, or any chapter list the app can
    import.
    --iso-from writes an existing BDMV folder as a UDF 2.50 disc image.
    """

    static func run(_ args: [String]) async -> Int32 {
        var opts: [String: String] = [:]
        var flags: Set<String> = []
        var extraArguments: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if ["--headless", "--one-pass", "--plan-only", "--menu-demo", "--constant-iso-hdr"].contains(a) {
                flags.insert(a)
            } else if a.hasPrefix("--"), i + 1 < args.count {
                if a == "--extra" { extraArguments.append(args[i + 1]) } else { opts[a] = args[i + 1] }
                i += 1
            } else {
                return fail("unexpected argument \(a)\n\(usage)", code: 2)
            }
            i += 1
        }
        if let folder = opts["--iso-from"] {
            guard let out = opts["--output"] else { return fail(usage, code: 2) }
            let source = URL(fileURLWithPath: folder)
            do {
                try UDFImageWriter.writeImage(
                    of: source, to: URL(fileURLWithPath: out),
                    label: opts["--label"] ?? BDMVAuthor.discLabel(for: source.lastPathComponent),
                    header: flags.contains("--constant-iso-hdr") ? .reproducible : .normal())
                print("output: \(out)")
                return 0
            } catch {
                return fail(error.localizedDescription)
            }
        }
        guard let inputPath = opts["--input"] else { return fail(usage, code: 2) }
        let input = URL(fileURLWithPath: inputPath)

        let tools: ExternalTools
        do { tools = try ToolLocator.locate() } catch { return fail(error.localizedDescription) }
        let caps = await ToolLocator.capabilities(ffmpeg: tools.ffmpeg)

        let info: MediaInfo
        do { info = try await MediaProbe(ffprobe: tools.ffprobe).probe(input) } catch {
            return fail("can't read \(input.path): \(error.localizedDescription)")
        }

        var settings = EncodeSettings()
        settings.outputFolderPath = opts["--output-dir"]
        settings.twoPass = !flags.contains("--one-pass")
        switch opts["--mode"] ?? "bdmv" {
        case "bdmv": settings.outputMode = .bdmvFolder
        case "iso": settings.outputMode = .iso
        case "m2ts": settings.outputMode = .m2tsOnly
        case let m: return fail("unknown --mode \(m)", code: 2)
        }
        switch opts["--disc"] ?? "bd25" {
        case "bd25": settings.discSize = .bd25
        case "bd50": settings.discSize = .bd50
        case let d: return fail("unknown --disc \(d)", code: 2)
        }
        if let kbps = opts["--audio-kbps"] {
            guard let v = Int(kbps), v == 448 || v == 640 else { return fail("--audio-kbps must be 448 or 640", code: 2) }
            settings.audioBitrateKbps = v
        }
        switch opts["--chapters"] ?? "5" {
        case "none": settings.chapters.mode = .none
        case "5": settings.chapters.mode = .auto5
        case "10": settings.chapters.mode = .auto10
        case let list:
            settings.chapters.mode = .custom
            settings.chapters.customText = list
        }

        var standard = VideoStandard.suggested(forFrameRate: info.frameRate, interlaced: info.sourceIsInterlaced)
        if let s = opts["--standard"], s != "auto" {
            guard let parsed = VideoStandard.fromCLIName(s) else { return fail("unknown --standard \(s)", code: 2) }
            standard = parsed
        }

        let mono = info.monoStreams.map(\.ffmpegIndex)
        var audio = AudioStreamPicker.bestSource(for: info)
        switch opts["--audio"] ?? "auto" {
        case "auto": break
        case "silence": audio = .silence
        case "mono5.1", "mono5.1-film":
            guard mono.count >= 6 else { return fail("source has \(mono.count) mono tracks; 5.1 needs 6") }
            audio = .discrete(Array(mono.prefix(6)), opts["--audio"] == "mono5.1" ? .smpte : .film)
        case "monostereo":
            guard mono.count >= 2 else { return fail("source has \(mono.count) mono tracks; stereo needs 2") }
            audio = .discrete(Array(mono.prefix(2)), .smpte)
        case let n:
            guard let idx = Int(n), info.audioStream(index: idx) != nil else { return fail("no audio stream \(n)", code: 2) }
            audio = .stream(idx)
        }

        var request = EncodeRequest(
            input: input, info: info, settings: settings, standard: standard, audio: audio,
            subtitle: opts["--srt"].map { URL(fileURLWithPath: $0) },
            subtitleLanguage: opts["--srt-lang"] ?? "eng"
        )
        if let path = opts["--chapters-file"] {
            guard opts["--chapters"] == nil else { return fail("use --chapters or --chapters-file, not both", code: 2) }
            do {
                request.chapters = try chapters(fromFile: URL(fileURLWithPath: path), info: info)
            } catch {
                return fail("can't read chapters from \(path): \(error.localizedDescription)")
            }
        }
        for argument in extraArguments {
            guard let (url, name) = extraFile(argument) else { return fail("no such extra: \(argument)") }
            do {
                request.extras.append(DiscExtra(url: url, mediaInfo: try await MediaProbe(ffprobe: tools.ffprobe).probe(url), name: name))
            } catch {
                return fail("can't read the extra \(url.path): \(error.localizedDescription)")
            }
        }
        if opts["--menu"] != nil || opts["--menu-template"] != nil {
            var template = MenuTemplate.suggested(forFilm: input, duration: info.pictureDuration)
            if let path = opts["--menu-template"] {
                do {
                    template = try Self.template(fromFile: URL(fileURLWithPath: path), over: template)
                } catch {
                    return fail("can't read the menu template \(path): \(error)")
                }
            }
            if let style = opts["--menu"] {
                guard let preset = MenuStylePreset(rawValue: style) else {
                    return fail("unknown --menu \(style); use \(MenuStylePreset.allCases.map(\.rawValue).joined(separator: ", "))", code: 2)
                }
                template.style = preset
            }
            if let title = opts["--menu-title"] { template.title = title }
            if let subtitle = opts["--menu-subtitle"] { template.subtitle = subtitle }
            request.menuTemplate = template
        }
        if flags.contains("--menu-demo") {
            request.menu = MenuDemo.make(
                title: input.deletingPathExtension().lastPathComponent,
                chapterTimes: EncodePlan.make(request, capabilities: caps).chapterTimes,
                subtitles: request.subtitle != nil, extras: request.extras.map(\.name))
            if let loop = opts["--menu-loop"] {
                guard let seconds = Double(loop), seconds.isFinite, seconds >= 0,
                      seconds <= HDMVMenuAuthor.maxLoopSeconds else {
                    return fail("--menu-loop takes 0 (a still menu) to \(Int(HDMVMenuAuthor.maxLoopSeconds)) seconds", code: 2)
                }
                request.menu?.loopSeconds = seconds
            }
            if let start = opts["--menu-motion"].flatMap(Double.init) {
                MenuDemo.addMotion(to: &request.menu!, film: input, start: start)
            }
        }
        request.writesMenuMap = request.wantsMenu
        let plan = EncodePlan.make(request, capabilities: caps)
        print("source: \(info.width)x\(info.height) \(VideoStandard.formatRate(info.frameRate)) fps\(info.sourceIsInterlaced ? " interlaced" : "") \(info.videoCodec) \(formatDuration(info.duration))")
        print("plan: \(standard.shortName) · \(plan.videoBitrate / 1000) kbps video · \(info.label(for: audio)) → AC-3 \(plan.audioBitrateKbps) kbps · ~\(ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file))")
        for extra in request.authoredExtras {
            print("extra: \(extra.name) · \(extra.discStandard.shortName) · \(extra.mediaInfo.label(for: extra.audioSource)) · \(formatDuration(extra.mediaInfo.duration))")
        }
        if let template = request.menuTemplate {
            print("menu: \(template.style.displayName) design, rendered after the checks")
        }
        if let menu = request.menu {
            print("menu: \(menu.pages.count) pages, \(menu.pages.map { "\($0.buttons.count)" }.joined(separator: "/")) buttons")
        }
        for w in plan.warnings { print("warning[\(w.level)]: \(w.text)") }
        if flags.contains("--plan-only") { return plan.isBlocked ? 1 : 0 }

        let pipeline = EncodePipeline(tools: tools, capabilities: caps)
        let lastPrinted = Locked(-1)
        do {
            let out = try await pipeline.run(request, onStage: { stage, overall in
                let pct = Int(overall * 100)
                if lastPrinted.swap(pct) != pct && pct % 5 == 0 {
                    print("progress: \(pct)% \(stage.rawValue)")
                }
            }, onLog: { print($0) })
            print("output: \(out.output.path)")
            print("log: \(out.log.path)")
            return 0
        } catch is CancellationError {
            return fail("stopped", code: 130)
        } catch {
            return fail(error.localizedDescription)
        }
    }

    /// Splits `PATH[=NAME]`. A path can have an "=" of its own, so the split
    /// is where what's before it is a file.
    static func extraFile(_ argument: String, isFile: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> (URL, String?)? {
        if isFile(argument) { return (URL(fileURLWithPath: argument), nil) }
        for at in argument.indices where argument[at] == "=" {
            let path = String(argument[..<at])
            guard isFile(path) else { continue }
            let name = argument[argument.index(after: at)...].trimmingCharacters(in: .whitespaces)
            return (URL(fileURLWithPath: path), name.isEmpty ? nil : name)
        }
        return nil
    }

    /// The template in a JSON file, with `base` filling in the fields it
    /// leaves out.
    static func template(fromFile file: URL, over base: MenuTemplate) throws -> MenuTemplate {
        try template(from: Data(contentsOf: file), over: base)
    }

    static func template(from data: Data, over base: MenuTemplate) throws -> MenuTemplate {
        guard let own = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        let merged = try JSONSerialization.data(withJSONObject: fields.merging(own) { $1 })
        return try JSONDecoder().decode(MenuTemplate.self, from: merged)
    }

    private struct ChapterEntry: Decodable {
        var time: Double
        var name: String?
        var frame: Double?
    }

    /// Chapters from a JSON array, or from any text the app can import.
    static func chapters(fromFile file: URL, info: MediaInfo) throws -> [DiscChapter] {
        let data = try Data(contentsOf: file)
        if (try? JSONSerialization.jsonObject(with: data)) is [Any] {
            return try JSONDecoder().decode([ChapterEntry].self, from: data)
                .map { DiscChapter(time: $0.time, name: $0.name ?? "", frame: $0.frame) }
        }
        let text = SubtitlePrep.utf8Text(from: data) ?? ""
        let chapters = try ChapterImport.parse(text, frameRate: info.frameRate, duration: info.pictureDuration)
        for note in try ChapterImport.read(text, frameRate: info.frameRate, duration: info.pictureDuration).notes {
            print("chapters: \(note)")
        }
        return chapters
    }

    private static func fail(_ message: String, code: Int32 = 1) -> Int32 {
        FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
        return code
    }
}

/// Tiny lock-protected box for values shared with @Sendable callbacks.
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ value: T) { self.value = value }

    var current: T {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    /// Stores `newValue` and returns the previous value.
    func swap(_ newValue: T) -> T {
        lock.lock(); defer { lock.unlock() }
        let old = value
        value = newValue
        return old
    }
}
