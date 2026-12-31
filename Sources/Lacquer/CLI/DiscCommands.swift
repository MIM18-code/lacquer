import Foundation

/// The commands about one film and its disc: probe, plan, make, chapters,
/// menu and queue.
extension CommandLineTool {
    /// A disc set up from options, held the way the app's list holds one, so
    /// it's planned and made the same.
    struct Disc {
        var job: EncodeJob
        var settings: EncodeSettings
        var request: EncodeRequest { EncodeRequest(job: job, settings: settings) }
    }

    // MARK: - From options to discs

    private func probe(_ url: URL, _ tools: ExternalTools) async throws -> MediaInfo {
        try EncodePipeline.requireFile(url, name: "“\(url.lastPathComponent)”")
        do { return try await MediaProbe(ffprobe: tools.ffprobe).probe(url) } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CLIError(exit: .failed, message: "Can't read \(url.path): \(error.localizedDescription)", info: ["input": url.path])
        }
    }

    private func discs(_ call: CLIInvocation, _ tools: ExternalTools) async throws -> [Disc] {
        var calls: [CLIInvocation] = []
        if let list = call.value("--discs") {
            guard call.files.isEmpty else { throw CLIError.usage("Give the films or --discs, not both.") }
            guard let entries = (try? JSONSerialization.jsonObject(with: Self.data(list, "--discs"))) as? [[String: Any]], !entries.isEmpty else {
                throw CLIError.usage("--discs needs a JSON array of objects, each with \"input\".")
            }
            calls = try entries.enumerated().map { i, entry in
                do { return try Self.call(entry, over: call) } catch { throw CLIError.usage("Disc \(i + 1) in --discs: \(error.localizedDescription)") }
            }
        } else {
            guard !call.files.isEmpty else { throw CLIError.usage("`lacquer \(call.command.name)` needs a film, or --discs.") }
            if call.files.count > 1, let own = ["--srt", "--chapters-file", "--menu-title", "--menu-subtitle"].first(where: { call.value($0) != nil }) {
                throw CLIError.usage("\(own) belongs to one film. For several, set it for each with --discs.")
            }
            calls = call.files.map { var one = call; one.files = [$0]; return one }
        }
        var result: [Disc] = []
        for call in calls { result.append(try await disc(call, tools)) }
        return result
    }

    /// One entry of --discs, over the options that count for all of them.
    static func call(_ entry: [String: Any], over shared: CLIInvocation) throws -> CLIInvocation {
        var call = shared
        guard let input = entry["input"] as? String, !input.isEmpty else { throw CLIError.usage("it has no \"input\".") }
        call.files = [input]
        call.values["--discs"] = nil
        // Its own way of saying what the chapters or the menu are takes the place of the shared one.
        for group in [["chapters", "chapters-file"], ["menu", "menu-design", "menu-template"]] where group.contains(where: { entry[$0] != nil }) {
            for name in group { call.values["--" + name] = nil }
        }
        func text(_ value: Any) throws -> String {
            if let string = value as? String { return string }
            if value is [Any] || value is [String: Any] {
                return String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
            }
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { throw CLIError.usage("a value of the wrong kind.") }
            return number.stringValue
        }
        for (key, value) in entry where key != "input" {
            guard key != "discs", let option = shared.command.options.first(where: { $0.name == "--" + key }) else {
                throw CLIError.usage("there's no option “\(key)”.")
            }
            do {
                if option.value == nil {
                    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw CLIError.usage("it takes true or false.") }
                    if number.boolValue { call.switches.insert(option.name) } else { call.switches.remove(option.name) }
                } else if option.repeats, let many = value as? [Any] {
                    call.values[option.name] = try many.map(text)
                } else {
                    call.values[option.name] = [try text(value)]
                }
            } catch { throw CLIError.usage("“\(key)”: \(error.localizedDescription)") }
        }
        return call
    }

    private func disc(_ call: CLIInvocation, _ tools: ExternalTools) async throws -> Disc {
        // What can be wrong without the film, before reading it.
        let settings = try Self.settings(call)
        let standard = try call.value("--standard").flatMap { name -> VideoStandard? in
            if name == "auto" { return nil }
            guard let standard = VideoStandard.fromCLIName(name) else {
                throw CLIError.usage("There's no --standard \(name). Use auto, \(VideoStandard.allCases.map(\.cliName).joined(separator: ", ")).")
            }
            return standard
        }
        let language = call.value("--srt-lang") ?? "eng"
        guard language.count == 3, language.allSatisfy({ $0.isASCII && $0.isLowercase }) else {
            throw CLIError.usage("--srt-lang needs a three-letter code, such as eng.")
        }
        let wantsMenu = ["--menu", "--menu-design", "--menu-template"].contains { call.value($0) != nil }
        if !wantsMenu, call.command.name.hasPrefix("menu") == false, call.value("--menu-title") ?? call.value("--menu-subtitle") != nil {
            throw CLIError.usage("--menu-title and --menu-subtitle need a menu. Add --menu STYLE.")
        }

        let input = Self.url(call.files[0])
        let info = try await probe(input, tools)
        var job = EncodeJob(inputURL: input, mediaInfo: info)
        job.standardOverride = standard
        if let audio = call.value("--audio") { job.audioSource = try Self.audio(audio, info, of: input) }
        if let srt = call.value("--srt") {
            let file = Self.url(srt)
            try EncodePipeline.requireFile(file, name: "The subtitle file")
            _ = try SubtitlePrep.read(file)
            job.subtitleURL = file
        }
        job.subtitleLanguageCode = language
        job.chapters = try Self.chapters(call, info).chapters
        for value in call.values["--extra"] ?? [] { job.extras.append(try await extra(value, tools)) }
        if wantsMenu { job.menu = try menu(call, film: input, info: info) }
        return Disc(job: job, settings: settings)
    }

    private static func settings(_ call: CLIInvocation) throws -> EncodeSettings {
        var settings = EncodeSettings()
        func pick<T>(_ option: String, _ choices: [(String, T)], _ set: (T) -> Void) throws {
            guard let value = call.value(option) else { return }
            guard let choice = choices.first(where: { $0.0 == value }) else {
                throw CLIError.usage("There's no \(option) \(value). Use \(choices.map(\.0).joined(separator: ", ")).")
            }
            set(choice.1)
        }
        try pick("--mode", [("bdmv", .bdmvFolder), ("iso", .iso), ("m2ts", .m2tsOnly)]) { settings.outputMode = $0 }
        try pick("--disc", [("bd25", .bd25), ("bd50", .bd50)]) { settings.discSize = $0 }
        try pick("--audio-kbps", [("448", 448), ("640", 640)]) { settings.audioBitrateKbps = $0 }
        settings.twoPass = !call.has("--one-pass")
        settings.outputFolderPath = call.value("--output-dir").map { url($0).path }
        return settings
    }

    private static func audio(_ name: String, _ info: MediaInfo, of file: URL) throws -> AudioSource {
        func mono(_ count: Int, _ order: DiscreteOrder) throws -> AudioSource {
            let tracks = info.monoStreams.map(\.ffmpegIndex)
            guard tracks.count >= count else {
                throw CLIError.usage("\(file.lastPathComponent) has \(tracks.count) mono tracks, and --audio \(name) needs \(count).")
            }
            return .discrete(Array(tracks.prefix(count)), order)
        }
        switch name {
        case "auto": return AudioStreamPicker.bestSource(for: info)
        case "silence": return .silence
        case "mono5.1": return try mono(6, .smpte)
        case "mono5.1-film": return try mono(6, .film)
        case "monostereo": return try mono(2, .smpte)
        default:
            guard let index = Int(name), info.audioStream(index: index) != nil else {
                let there = info.audioStreams.map { "\($0.ffmpegIndex)" }.joined(separator: ", ")
                throw CLIError.usage("\(file.lastPathComponent) has no sound track \(name). " + (there.isEmpty ? "It has none." : "It has \(there)."))
            }
            return .stream(index)
        }
    }

    private static func audioName(_ source: AudioSource) -> String {
        switch source {
        case .stream(let index): return "\(index)"
        case .discrete(let tracks, let order): return tracks.count >= 6 ? (order == .film ? "mono5.1-film" : "mono5.1") : "monostereo"
        case .silence: return "silence"
        }
    }

    // MARK: Chapters

    private struct ChapterEntry: Decodable { var time: Double; var name: String?; var frame: Double? }

    /// The chapters the options ask for, and what was made of a list. Never
    /// nil: without options, one every five minutes, as in the app.
    static func chapters(_ call: CLIInvocation, _ info: MediaInfo) throws -> ChapterImport.Reading {
        let duration = info.pictureDuration
        if let list = call.value("--chapters-file") {
            guard call.value("--chapters") == nil else { throw CLIError.usage("Use --chapters or --chapters-file, not both.") }
            let data = try data(list, "--chapters-file")
            if (try? JSONSerialization.jsonObject(with: data)) is [Any] {
                guard let entries = try? JSONDecoder().decode([ChapterEntry].self, from: data) else {
                    throw CLIError.usage("Every chapter in \(list) needs a \"time\" in seconds; \"name\" is text and \"frame\" is seconds.")
                }
                return ChapterImport.Reading(chapters: DiscChapter.normalized(
                    entries.map { DiscChapter(time: $0.time, name: $0.name ?? "", frame: $0.frame) }, duration: duration))
            }
            let reading = try ChapterImport.read(ChapterImport.text(from: data), frameRate: info.frameRate, duration: duration,
                                                 start: call.value("--chapters-start"))
            if let bad = reading.problems.first { throw ChapterImport.ImportError.badLine(bad) }
            guard !reading.chapters.isEmpty else { throw ChapterImport.ImportError.outsideFilm }
            return reading
        }
        guard call.value("--chapters-start") == nil else { throw CLIError.usage("--chapters-start goes with --chapters-file.") }
        switch call.value("--chapters") ?? "5" {
        case "none": return .init()
        case "film":
            guard !info.chapters.isEmpty else { throw CLIError(exit: .failed, message: "The film has no chapters of its own.") }
            return .init(chapters: info.chapters)
        case let value:
            if let minutes = Int(value) {
                guard minutes > 0 else { throw CLIError.usage("--chapters needs at least one minute between them.") }
                return .init(chapters: DiscChapter.every(Double(minutes) * 60, duration: duration))
            }
            let times = try value.split(whereSeparator: { ",;\n".contains($0) }).map { part -> Double in
                let part = part.trimmingCharacters(in: .whitespaces)
                guard part.contains(":"), let time = ChaptersConfig.parseTime(part), time >= 0 else {
                    throw CLIError.usage("“\(part)” in --chapters isn't a time. Write it as 05:30 or 1:05:30.")
                }
                return time
            }
            guard times.contains(where: { DiscChapter.fits($0, duration: duration) }) else { throw ChapterImport.ImportError.outsideFilm }
            return .init(chapters: DiscChapter.normalized(times.map { DiscChapter(time: $0) }, duration: duration))
        }
    }

    // MARK: Extras

    private struct ExtraEntry: Decodable { var path: String; var name: String?; var audio: String?; var frame: Double? }

    private func extra(_ value: String, _ tools: ExternalTools) async throws -> DiscExtra {
        let entry: ExtraEntry
        if value.hasPrefix("{") {
            guard var object = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any] else { throw CLIError.usage("This --extra isn't JSON: \(value)") }
            if let wrong = Set(object.keys).subtracting(["path", "name", "audio", "frame"]).sorted().first {
                throw CLIError.usage("An --extra has no “\(wrong)”. It takes path, name, audio and frame.")
            }
            if let track = object["audio"] as? Int { object["audio"] = "\(track)" }
            guard let read = try? JSONDecoder().decode(ExtraEntry.self, from: JSONSerialization.data(withJSONObject: object)) else {
                throw CLIError.usage("This --extra needs a \"path\", and maybe \"name\", \"audio\" and \"frame\": \(value)")
            }
            entry = read
        } else {
            guard let (file, name) = HeadlessCLI.extraFile((value as NSString).expandingTildeInPath) else {
                throw CLIError(exit: .failed, message: "There's no extra at \(value).")
            }
            entry = ExtraEntry(path: file.path, name: name)
        }
        let url = Self.url(entry.path)
        let info = try await probe(url, tools)
        var extra = DiscExtra(url: url, mediaInfo: info, name: entry.name, frame: entry.frame)
        guard !extra.isTooShort else { throw CLIError(exit: .failed, message: "\(url.lastPathComponent) is under a second long, too short for a disc.") }
        if let audio = entry.audio { extra.audioSource = try Self.audio(audio, info, of: url) }
        if let frame = entry.frame, !(0...info.pictureDuration).contains(frame) { throw CLIError.usage("\(url.lastPathComponent) has no frame at \(frame) seconds.") }
        return extra
    }

    // MARK: Menus

    /// The film's suggested design, with a saved one, a template and the
    /// single options on top, in that order.
    private func menu(_ call: CLIInvocation, film: URL, info: MediaInfo) throws -> MenuTemplate {
        var template = MenuTemplate.suggested(forFilm: film, duration: info.pictureDuration)
        if let name = call.value("--menu-design") {
            let designs = try savedDesigns()
            guard let design = designs.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw CLIError.usage("There's no saved design “\(name)”. " + (designs.isEmpty ? "None are saved." : "There's \(designs.map(\.name).joined(separator: ", "))."))
            }
            template = design.applied(to: template)
        }
        if let value = call.value("--menu-template") {
            let data = try Self.data(value, "--menu-template")
            do {
                template = try HeadlessCLI.template(from: data, over: template)
            } catch { throw CLIError.usage("Can't use this menu template: \(Self.explain(error))") }
            let own = try JSONSerialization.jsonObject(with: data), read = try Self.json(template)
            if let wrong = Self.unknownKey(own, in: read) { throw CLIError.usage("A menu template has no “\(wrong)”. `lacquer menu template --help` lists what it takes.") }
        }
        if let style = call.value("--menu") {
            guard let preset = MenuStylePreset(rawValue: style) else {
                throw CLIError.usage("There's no --menu \(style). Use \(MenuStylePreset.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            template.style = preset
        }
        if let title = call.value("--menu-title") { template.title = title }
        if let subtitle = call.value("--menu-subtitle") { template.subtitle = subtitle }
        return template
    }

    /// The first key in `own` that reading it left out.
    static func unknownKey(_ own: Any, in read: Any?) -> String? {
        guard let own = own as? [String: Any] else { return nil }
        let read = read as? [String: Any] ?? [:]
        for (key, value) in own.sorted(by: { $0.key < $1.key }) where !(value is NSNull) {
            guard let known = read[key] else { return key }
            if let inner = unknownKey(value, in: known) { return "\(key).\(inner)" }
        }
        return nil
    }

    private static func explain(_ error: Error) -> String {
        switch error {
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.keyNotFound(_, let context), DecodingError.dataCorrupted(let context):
            let place = context.codingPath.map(\.stringValue).joined(separator: ".")
            return place.isEmpty ? context.debugDescription : "\(place): \(context.debugDescription)"
        default: return "it isn't a JSON object."
        }
    }

    // MARK: - probe

    func probe(_ call: CLIInvocation) async throws -> Answer {
        let file = Self.url(call.files[0])
        let info = try await probe(file, try ToolLocator.locate())
        let standard = VideoStandard.suggested(forFrameRate: info.frameRate, interlaced: info.sourceIsInterlaced)
        let best = AudioStreamPicker.bestSource(for: info)
        let json: [String: Any] = [
            "input": file.path, "seconds": Self.number(info.duration), "pictureSeconds": Self.number(info.pictureDuration),
            "video": ["width": info.width, "height": info.height, "codec": info.videoCodec, "frameRate": Self.number(info.frameRate),
                      "interlaced": info.sourceIsInterlaced, "hdr": info.isHDR, "pixelAspect": Self.number(info.sampleAspect)] as [String: Any],
            "audioTracks": info.audioStreams.map { ["track": $0.ffmpegIndex, "codec": $0.codec, "channels": $0.channels, "layout": $0.layout,
                                                    "language": $0.language ?? NSNull(), "title": $0.title ?? NSNull(), "label": $0.displayLabel] as [String: Any] },
            "audioChoices": info.audioOptions.map { ["audio": Self.audioName($0.source), "label": $0.label, "suggested": $0.source == best] as [String: Any] },
            "chapters": Self.json(info.chapters, info), "suggestedStandard": standard.cliName
        ]
        var lines = ["\(info.width)x\(info.height) \(VideoStandard.formatRate(info.frameRate)) fps\(info.sourceIsInterlaced ? " interlaced" : "") \(info.videoCodec)\(info.isHDR ? " HDR" : ""), \(formatDuration(info.duration))",
                     "format: \(standard.cliName)"]
        lines += info.audioOptions.map { "audio \(Self.audioName($0.source)): \($0.label)\($0.source == best ? " (suggested)" : "")" }
        if !info.chapters.isEmpty { lines.append("\(info.chapters.count) chapters in the file (--chapters film)") }
        return Answer(json: json, text: lines.joined(separator: "\n"))
    }

    private static func json(_ chapters: [DiscChapter], _ info: MediaInfo) -> [[String: Any]] {
        let timecode = FilmTimecode(frameRate: info.frameRate)
        return chapters.map {
            var entry: [String: Any] = ["time": number($0.time), "timecode": timecode.string(at: $0.time), "name": $0.name]
            entry["frame"] = $0.frame.map(number)
            return entry
        }
    }

    // MARK: - chapters

    func chapters(_ call: CLIInvocation) async throws -> Answer {
        let output = try Self.output(call)
        let info = try await probe(Self.url(call.files[0]), try ToolLocator.locate())
        let reading = try Self.chapters(call, info)
        let list = Self.json(reading.chapters, info)
        try output.map { try Data(Self.text(list).utf8).write(to: $0, options: .atomic) }
        var json: [String: Any] = ["chapters": list, "notes": reading.notes]
        json["output"] = output?.path
        var lines = list.enumerated().map { "\($0.offset + 1)\t\($0.element["timecode"]!)\t\($0.element["name"]!)" } + reading.notes.map { "note: \($0)" }
        if list.isEmpty { lines.append("No chapters.") }
        if let output { lines.append("wrote \(output.path)") }
        return Answer(json: json, text: lines.joined(separator: "\n"))
    }

    // MARK: - plan and make

    private struct Checked {
        var plan: EncodePlan
        /// Why it can't be made; nil when it can.
        var problem: String?
        var json: [String: Any]
        var lines: [String]
    }

    private func check(_ disc: Disc, _ pipeline: EncodePipeline) async throws -> Checked {
        let request = disc.request, job = disc.job, settings = disc.settings
        let plan = EncodePlan.make(request, capabilities: pipeline.capabilities)
        var problem = plan.warnings.first { $0.level == .blocking }?.text
        if problem == nil {
            do { try await pipeline.checkInputs(request) } catch is CancellationError { throw CancellationError() } catch {
                problem = error.localizedDescription
            }
        }
        let folder = settings.outputFolder ?? job.inputURL.deletingLastPathComponent()
        let output = OutputNaming.output(base: OutputNaming.uniqueBase(in: folder, for: job.inputURL), mode: settings.outputMode)
        let warnings = plan.warnings.map { warning -> (PlanWarning, [String]) in
            (warning, PlanFix.fixes(for: warning, job: job, settings: settings, capabilities: pipeline.capabilities).compactMap(Self.option))
        }
        let names: [PlanWarning.Level: String] = [.info: "note", .caution: "warning", .blocking: "blocking"]
        var json: [String: Any] = [
            "input": job.inputURL.path, "output": output.path, "canMake": problem == nil,
            "mode": settings.outputMode.shortName.lowercased(), "disc": settings.discSize.shortName, "standard": request.standard.cliName,
            "seconds": Self.number(job.mediaInfo.duration), "videoKbps": plan.videoBitrate / 1000, "passes": settings.twoPass ? 2 : 1,
            "audio": ["source": Self.audioName(job.audioSource), "label": job.mediaInfo.label(for: job.audioSource), "kbps": plan.audioBitrateKbps] as [String: Any],
            "bytes": ["total": plan.estimatedBytes, "film": plan.filmBytes, "extras": plan.extrasBytes, "menu": plan.menuBytes, "disc": settings.discSize.usableBytes],
            "chapters": Self.json(plan.chapters, job.mediaInfo),
            "extras": request.authoredExtras.map { ["path": $0.url.path, "name": $0.name, "seconds": Self.number($0.mediaInfo.duration), "standard": $0.discStandard.cliName,
                                                    "audio": Self.audioName($0.audioSource)] as [String: Any] },
            "warnings": warnings.map { ["level": names[$0.0.level]!, "text": $0.0.text, "options": $0.1] as [String: Any] }
        ]
        json["menu"] = job.menu?.style.rawValue
        json["subtitles"] = job.subtitleURL.map { ["path": $0.path, "language": job.subtitleLanguageCode] }
        json["problem"] = problem
        var lines = ["\(job.inputURL.lastPathComponent): \(request.standard.shortName), \(plan.videoBitrate / 1000) kbps video, \(job.mediaInfo.label(for: job.audioSource)) as AC-3 \(plan.audioBitrateKbps) kbps",
                     "  about \(formatGB(plan.estimatedBytes)) of \(settings.discSize.shortName), \(plan.chapters.count == 1 ? "1 chapter" : "\(plan.chapters.count) chapters"), \(request.authoredExtras.count == 1 ? "1 extra" : "\(request.authoredExtras.count) extras"), \(job.menu.map { "\($0.style.displayName) menu" } ?? "no menu")",
                     "  would write \(output.path)"]
        lines += warnings.map { "  \(names[$0.0.level]!): \($0.0.text)" + ($0.1.isEmpty ? "" : " [\($0.1.joined(separator: " or "))]") }
        if let problem, !plan.isBlocked { lines.append("  blocking: \(problem)") }
        return Checked(plan: plan, problem: problem, json: json, lines: lines)
    }

    /// The app's one-click fix, as an option.
    private static func option(_ fix: PlanFix) -> String? {
        switch fix {
        case .useBD50: return "--disc bd50"
        case .useSmallerAudio: return "--audio-kbps 448"
        case .matchMaster(let standard): return "--standard \(standard.cliName)"
        case .joinMonoTracks(let source): return "--audio \(audioName(source))"
        case .addMenu: return "--menu \(MenuStylePreset.fullFrame.rawValue)"
        case .useBDMVFolder: return "--mode bdmv"
        case .showExtrasButton, .reviewExtras, .dropOfflineExtras: return nil
        }
    }

    private func pipeline() async throws -> EncodePipeline {
        let tools = try ToolLocator.locate()
        return EncodePipeline(tools: tools, capabilities: await ToolLocator.capabilities(ffmpeg: tools.ffmpeg))
    }

    func plan(_ call: CLIInvocation) async throws -> Answer {
        let pipeline = try await pipeline()
        var checked: [Checked] = []
        for disc in try await discs(call, pipeline.tools) { checked.append(try await check(disc, pipeline)) }
        return Answer(json: ["discs": checked.map(\.json)], text: checked.flatMap(\.lines).joined(separator: "\n"),
                      exit: checked.allSatisfy { $0.problem == nil } ? .ok : .refused)
    }

    func make(_ call: CLIInvocation) async throws -> Answer {
        let pipeline = try await pipeline()
        let discs = try await discs(call, pipeline.tools)
        // All of them first: a mistake in the last one shows up now, not tomorrow.
        var checked: [Checked] = []
        for disc in discs { checked.append(try await check(disc, pipeline)) }
        let say = call.wantsJSON ? err : out
        checked.flatMap(\.lines).forEach(say)
        guard checked.allSatisfy({ $0.problem == nil }) else {
            throw CLIError(exit: .refused, message: checked.compactMap(\.problem).joined(separator: "\n"), info: ["discs": checked.map(\.json)])
        }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Making a Blu-ray")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        var results: [[String: Any]] = [], failures = 0, only: Error?
        for (n, disc) in discs.enumerated() {
            let input = disc.job.inputURL
            let place = discs.count == 1 ? "" : "disc \(n + 1) of \(discs.count): "
            let last = Locked(-1)
            do {
                let made = try await pipeline.run(disc.request, onStage: { stage, overall in
                    let percent = Int(overall * 20) * 5
                    if last.swap(percent) != percent { say("progress: \(place)\(percent)% \(stage.rawValue)") }
                }, onLog: { say($0) })
                results.append(["input": input.path, "ok": true, "output": made.output.path, "log": made.log.path,
                                "bytes": EncodePipeline.size(of: made.output), "warnings": checked[n].json["warnings"]!])
                if !call.wantsJSON { out("output: \(made.output.path)"); out("log: \(made.log.path)") }
            } catch is CancellationError {
                throw CLIError(exit: .stopped, message: "Stopped. \(place.isEmpty ? "The" : "This") disc's unfinished output is deleted.", info: ["discs": results])
            } catch {
                failures += 1
                only = error
                var result: [String: Any] = ["input": input.path, "ok": false, "problem": error.localizedDescription]
                result["log"] = (error as? EncodePipeline.PipelineError)?.logURL?.path
                results.append(result)
                if discs.count > 1 { err("error: \(input.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        guard failures > 0, let only else { return Answer(json: ["discs": results], text: "") }
        throw CLIError(exit: .failed, message: discs.count == 1 ? only.localizedDescription : "\(failures) of \(discs.count) discs failed.",
                       info: ["discs": results])
    }

    // MARK: - menu

    func menuTemplate(_ call: CLIInvocation) async throws -> Answer {
        let film = Self.url(call.files[0])
        let json = try Self.json(try menu(call, film: film, info: try await probe(film, try ToolLocator.locate())))
        return Answer(json: ["template": json], text: Self.text(json))
    }

    func menuPreview(_ call: CLIInvocation) async throws -> Answer {
        guard let folder = call.value("--output-dir").map(Self.url) else { throw CLIError.usage("`lacquer menu preview` needs --output-dir FOLDER.") }
        let pipeline = try await pipeline()
        var disc = try await disc(call, pipeline.tools)
        if disc.job.menu == nil { disc.job.menu = try menu(call, film: disc.job.inputURL, info: disc.job.mediaInfo) }
        // An image, so that extras are on it.
        disc.settings.outputMode = .bdmvFolder
        let request = disc.request, info = disc.job.mediaInfo
        try await pipeline.checkInputs(request)
        let plan = EncodePlan.make(request, capabilities: pipeline.capabilities)
        let canTonemap = pipeline.capabilities.canTonemapHDR
        let menu = try await MenuRenderer(ffmpeg: pipeline.tools.ffmpeg, hdrTransfer: info.isHDR && canTonemap ? info.colorTransfer : nil,
                                          deinterlace: info.sourceIsInterlaced)
            .render(template: disc.job.menu!, film: disc.job.inputURL, content: MenuContent(
                chapters: plan.chapters, extras: MenuContent.extras(request.authoredExtras, canTonemap: canTonemap),
                hasSubtitles: request.subtitle != nil), filmAudio: request.audio)
        let files = menu.pages.indices.map { folder.appendingPathComponent("menu-\($0 + 1).png") }
        for file in files { try Self.refuseToReplace(file, call) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var pages: [[String: Any]] = [], lines: [String] = []
        for (page, file) in zip(menu.pages, files) {
            try MenuImageIO.writePNG(MenuPreview.composite(page, highlight: .selected(page.defaultButton), showSafeAreas: call.has("--safe-areas")), to: file)
            lines.append(file.path)
            pages.append(["picture": file.path, "firstButton": page.defaultButton, "moves": page.motion != nil, "buttons": page.buttons.map { button in
                var entry: [String: Any] = ["x": Int(button.rect.minX), "y": Int(button.rect.minY), "width": Int(button.rect.width), "height": Int(button.rect.height)]
                for (key, to) in [("up", button.up), ("down", button.down), ("left", button.left), ("right", button.right)] { entry[key] = to }
                switch button.action {
                case .playFilm: entry["does"] = "play"
                case .playChapter(let n): entry["does"] = "chapter"; entry["chapter"] = n; entry["name"] = plan.chapters[n].name
                case .goToPage(let n): entry["does"] = "page"; entry["page"] = n
                case .setSubtitles(let on): entry["does"] = on ? "subtitlesOn" : "subtitlesOff"
                case .playExtra(let n): entry["does"] = "extra"; entry["extra"] = n; entry["name"] = request.authoredExtras[n].name
                }
                return entry
            }])
        }
        return Answer(json: ["pages": pages, "style": disc.job.menu!.style.rawValue], text: lines.joined(separator: "\n"))
    }

    // MARK: - queue

    /// The app's saved list as entries for --discs.
    func savedQueue() throws -> Answer {
        guard let queueFile, FileManager.default.fileExists(atPath: queueFile.path) else {
            return Answer(json: ["discs": [Any](), "unreadable": 0], text: "No discs are waiting in the app.")
        }
        guard let entries = (try? JSONSerialization.jsonObject(with: Data(contentsOf: queueFile))) as? [Any] else {
            throw CLIError(exit: .failed, message: "The app's saved list can't be read.")
        }
        let jobs = entries.compactMap { entry in
            (try? JSONSerialization.data(withJSONObject: entry)).flatMap { try? JSONDecoder().decode(SavedJob.self, from: $0) }
        }
        let discs = try jobs.map { job -> [String: Any] in
            var disc: [String: Any] = ["input": job.inputPath, "audio": Self.audioName(job.audioSource)]
            disc["standard"] = job.standardOverride?.cliName
            if let srt = job.subtitlePath {
                disc["srt"] = srt
                disc["srt-lang"] = job.subtitleLanguageCode.isEmpty ? "eng" : job.subtitleLanguageCode
            }
            disc["menu-template"] = try job.menu.map(Self.json)
            if let chapters = job.chapters {
                if chapters.isEmpty { disc["chapters"] = "none" } else { disc["chapters-file"] = try Self.json(chapters) }
            }
            if let extras = job.extras, !extras.isEmpty {
                disc["extra"] = extras.map { extra in
                    var entry: [String: Any] = ["path": extra.path, "name": extra.name]
                    entry["frame"] = extra.frame
                    entry["audio"] = extra.audioSource.map(Self.audioName)
                    return entry
                }
            }
            return disc
        }
        let unreadable = entries.count - jobs.count
        var lines = jobs.map { "\($0.inputPath)\t\($0.status.rawValue)" }
        if jobs.isEmpty { lines.append("No discs are waiting in the app.") }
        if unreadable > 0 { lines.append("\(unreadable) more can't be read.") }
        return Answer(json: ["discs": discs, "status": jobs.map(\.status.rawValue), "unreadable": unreadable], text: lines.joined(separator: "\n"))
    }
}
