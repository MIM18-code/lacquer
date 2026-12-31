import CoreText
import Foundation

/// `lacquer COMMAND`: everything the app does, without a window. The
/// launcher in Contents/Resources/bin runs the app's own binary with `--cli`.
struct CommandLineTool {
    /// Standard output and standard error, a line at a time.
    var out: @Sendable (String) -> Void = { try? FileHandle.standardOutput.write(contentsOf: Data(($0 + "\n").utf8)) }
    var err: @Sendable (String) -> Void = { try? FileHandle.standardError.write(contentsOf: Data(($0 + "\n").utf8)) }
    /// The app's files. Only ever read.
    var designsFile: URL?
    var queueFile: URL?
    var makeBurnEngine: @MainActor () -> BurnEngine = { AppleBurnEngine() }

    /// The tool as the launcher runs it.
    @MainActor
    static func installed() -> CommandLineTool {
        CommandLineTool(designsFile: MenuDesignLibrary.defaultFile, queueFile: EncodeCoordinator.defaultQueueFile)
    }

    /// What a command came to: JSON for --json, words without it.
    struct Answer {
        var json: [String: Any]
        var text: String
        var exit: CLIExit = .ok
    }

    func run(_ arguments: [String]) async -> Int32 {
        let wantsJSON = arguments.prefix { $0 != "--" }.contains("--json")
        do {
            let answer = try await answer(to: arguments)
            if wantsJSON {
                var json = answer.json
                json["ok"] = answer.exit == .ok
                out(Self.text(json))
            } else if !answer.text.isEmpty {
                out(answer.text)
            }
            return answer.exit.rawValue
        } catch {
            let problem: CLIError
            switch error {
            case let error as CLIError: problem = error
            case is CancellationError: problem = CLIError(exit: .stopped, message: "Stopped.")
            case EncodePipeline.PipelineError.blocked(let why): problem = CLIError(exit: .refused, message: why)
            default: problem = CLIError(exit: .failed, message: error.localizedDescription)
            }
            if wantsJSON {
                var json = problem.info
                json["ok"] = false
                json["error"] = ["code": Int(problem.exit.rawValue), "name": problem.exit.name, "message": problem.message] as [String: Any]
                out(Self.text(json))
            }
            err("error: \(problem.message)")
            if problem.exit == .usage { err("`lacquer --help` lists the commands, and `lacquer COMMAND --help` their options.") }
            return problem.exit.rawValue
        }
    }

    private func answer(to arguments: [String]) async throws -> Answer {
        let words = arguments.filter { $0 != "--json" }
        guard let first = words.first, !["--help", "-h", "help"].contains(first) else {
            if words.first == "help", words.count > 1 {
                guard let (command, _) = CLIInvocation.command(in: Array(words.dropFirst())) else {
                    throw CLIError.usage("There's no command “\(words.dropFirst().joined(separator: " "))”.")
                }
                return Answer(json: ["help": command.help], text: command.help)
            }
            guard !words.isEmpty else { throw CLIError.usage("Which command?\n\n\(CLICommand.overview)") }
            return Answer(json: CLICommand.list, text: CLICommand.overview)
        }
        if first == "--version" { return version }
        guard let (command, rest) = CLIInvocation.command(in: arguments.first == "--json" ? words + ["--json"] : arguments) else {
            let group = CLICommand.all.filter { $0.name.hasPrefix(first + " ") }.map(\.name)
            if !group.isEmpty, words.dropFirst().allSatisfy({ ["--help", "-h"].contains($0) }), words.count > 1 {
                let help = CLICommand.all.filter { group.contains($0.name) }.map(\.help).joined(separator: "\n\n\n")
                return Answer(json: ["help": help], text: help)
            }
            throw CLIError.usage(group.isEmpty ? "There's no command “\(first)”." : "`lacquer \(first)` needs one of: \(group.joined(separator: ", ")).")
        }
        let call = try CLIInvocation(command, rest)
        if call.wantsHelp { return Answer(json: ["help": command.help], text: command.help) }
        switch command.name {
        case "probe": return try await probe(call)
        case "plan": return try await plan(call)
        case "make": return try await make(call)
        case "chapters": return try await chapters(call)
        case "subtitles": return try subtitles(call)
        case "menu styles": return menuStyles()
        case "menu fonts": return await menuFonts()
        case "menu designs": return try await menuDesigns()
        case "menu template": return try await menuTemplate(call)
        case "menu preview": return try await menuPreview(call)
        case "queue": return try savedQueue()
        case "image": return try await image(call)
        case "check": return try check(call)
        case "burners": return await burners()
        case "eject": return try await eject(call)
        case "burn": return try await burn(call)
        case "commands": return Answer(json: CLICommand.list, text: CLICommand.all.map { "\($0.name)\t\($0.summary)" }.joined(separator: "\n"))
        case "version": return version
        default: throw CLIError.usage("There's no command “\(command.name)”.")
        }
    }

    private var version: Answer {
        Answer(json: ["version": AppInfo.version], text: "\(AppInfo.name) \(AppInfo.version)")
    }

    // MARK: - Helpers

    static func text(_ json: Any) -> String {
        /// 0.8 and not 0.80000000000000004.
        func tidy(_ value: Any) -> Any {
            switch value {
            case let list as [Any]: return list.map(tidy)
            case let object as [String: Any]: return object.mapValues(tidy)
            case let value as NSNumber where !(value is NSDecimalNumber) && CFNumberIsFloatType(value): return number(value.doubleValue)
            default: return value
            }
        }
        let data = try? JSONSerialization.data(withJSONObject: tidy(json), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "{\"ok\": false}"
    }

    /// Any of the app's own saved kinds, as JSON.
    static func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    /// To the microsecond, written as people would. JSON has no infinity.
    static func number(_ value: Double) -> Any {
        value.isFinite && abs(value) < 1e12 ? NSDecimalNumber(string: String(format: "%.6f", value)) : NSNull()
    }

    static func url(_ path: String) -> URL { URL(fileURLWithPath: (path as NSString).expandingTildeInPath) }

    /// The file an --output names, once it's all right to write there.
    static func output(_ call: CLIInvocation, _ name: String = "--output") throws -> URL? {
        guard let path = call.value(name) else { return nil }
        let file = url(path)
        try refuseToReplace(file, call)
        return file
    }

    static func refuseToReplace(_ file: URL, _ call: CLIInvocation) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder) else { return }
        if isFolder.boolValue { throw CLIError.usage("\(file.path) is a folder.") }
        if let input = call.files.first.map(url), sameFile(input, file) { throw CLIError.usage("The output can't be the file it's made from.") }
        guard call.has("--force") else {
            throw CLIError(exit: .exists, message: "\(file.path) is already there. Add --force to replace it.", info: ["path": file.path])
        }
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool { realPath(a) == realPath(b) }

    /// Through symlinks, for a file that may not be there yet.
    private static func realPath(_ file: URL) -> String {
        FileManager.default.fileExists(atPath: file.path) ? file.resolvingSymlinksInPath().path
            : file.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(file.lastPathComponent).path
    }

    /// The text of an option that takes a file or the JSON itself.
    static func data(_ value: String, _ option: String) throws -> Data {
        if value.hasPrefix("{") || value.hasPrefix("["), !FileManager.default.fileExists(atPath: value) { return Data(value.utf8) }
        do { return try Data(contentsOf: url(value)) } catch {
            throw CLIError.usage("Can't read \(option) \(value): \(error.localizedDescription)")
        }
    }

    // MARK: - Lists

    private func menuStyles() -> Answer {
        let all = MenuStylePreset.allCases
        return Answer(json: ["styles": all.map { ["id": $0.rawValue, "name": $0.displayName, "about": $0.blurb] }],
                      text: all.map { "\($0.rawValue)\t\($0.blurb)" }.joined(separator: "\n"))
    }

    private func menuFonts() async -> Answer {
        let all = await FontFamilies.all()
        return Answer(json: ["fonts": all], text: all.joined(separator: "\n"))
    }

    func savedDesigns() throws -> [MenuDesign] {
        guard let designsFile, FileManager.default.fileExists(atPath: designsFile.path) else { return [] }
        do { return try JSONDecoder().decode([MenuDesign].self, from: Data(contentsOf: designsFile)) } catch {
            throw CLIError(exit: .failed, message: "The designs saved in the app can't be read.")
        }
    }

    private func menuDesigns() async throws -> Answer {
        let designs = try savedDesigns()
        return Answer(json: ["designs": try Self.json(designs)],
                      text: designs.isEmpty ? "No saved designs." : designs.map { "\($0.name)\t\($0.style.displayName)" }.joined(separator: "\n"))
    }

    // MARK: - Subtitles

    private func subtitles(_ call: CLIInvocation) throws -> Answer {
        let file = Self.url(call.files[0])
        let output = try Self.output(call)
        let cues = try SubtitlePrep.read(file)
        if let output { try SubtitlePrep.srt(cues).write(to: output, atomically: true, encoding: .utf8) }
        let first = Double(cues[0].start) / 1000, last = Double(cues.map(\.end).max()!) / 1000
        var json: [String: Any] = ["input": file.path, "cues": cues.count, "firstSecond": first, "lastSecond": last]
        json["output"] = output?.path
        return Answer(json: json, text: "\(cues.count) subtitles, \(formatDuration(first)) to \(formatDuration(last))"
                      + (output.map { "\nwrote \($0.path)" } ?? ""))
    }

    // MARK: - Images

    private func image(_ call: CLIInvocation) async throws -> Answer {
        guard let output = try Self.output(call) else { throw CLIError.usage("`lacquer image` needs --output FILE.iso.") }
        let source = try BurnModel.read(Self.url(call.files[0]))
        guard source.kind == .folder else { throw CLIError.usage("\(source.url.path) is an image already.") }
        guard !Self.realPath(output).hasPrefix(Self.realPath(source.url) + "/") else {
            throw CLIError.usage("The image can't go inside the folder it's made from.")
        }
        let label = call.value("--label") ?? BDMVAuthor.discLabel(for: source.url.lastPathComponent)
        // Written beside the output and renamed once it's whole.
        try await EncodePipeline.writeImage(of: source.url, to: output, label: label)
        let bytes = try DiscImage.check(output).bytes
        return Answer(json: ["input": source.url.path, "output": output.path, "label": label, "bytes": bytes],
                      text: "wrote \(output.path), \(formatGB(bytes))")
    }

    private func check(_ call: CLIInvocation) throws -> Answer {
        let source: BurnModel.Source
        var problem: String?
        let path = Self.url(call.files[0])
        guard FileManager.default.fileExists(atPath: path.path) else { throw CLIError(exit: .failed, message: "\(path.path) isn't there.") }
        do {
            source = try BurnModel.read(path)
            problem = source.kind == .folder ? Self.problem(inFolder: source.url) : Self.problem(inImage: source.url)
        } catch {
            throw CLIError(exit: .refused, message: error.localizedDescription, info: ["input": path.path, "whole": false])
        }
        var json: [String: Any] = ["input": source.url.path, "kind": source.kind == .folder ? "folder" : "image", "bytes": source.bytes,
                                   "udf": source.isUDF, "whole": problem == nil,
                                   "fits": DiscSize.allCases.filter { $0.capacityBytes >= source.bytes }.map(\.shortName)]
        json["problem"] = problem
        var words = problem ?? "Whole: \(formatGB(source.bytes))"
        if problem == nil, !source.isUDF { words += ". It isn't UDF, so Blu-ray players won't read it" }
        return Answer(json: json, text: words, exit: problem == nil ? .ok : .refused)
    }

    /// Each clip's own description says how long its stream is.
    private static func problem(inFolder disc: URL) -> String? {
        let clips = disc.appendingPathComponent("BDMV/CLIPINF"), streams = disc.appendingPathComponent("BDMV/STREAM")
        func names(_ folder: URL, _ type: String) -> Set<String> {
            Set(((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension.lowercased() == type && !$0.lastPathComponent.hasPrefix(".") }.map { $0.deletingPathExtension().lastPathComponent })
        }
        let described = names(clips, "clpi"), there = names(streams, "m2ts")
        guard !there.isEmpty else { return "There's no film in it: BDMV/STREAM has no .m2ts files." }
        if let gone = described.union(there).sorted().first(where: { !described.contains($0) || !there.contains($0) }) {
            return "Clip \(gone) is missing its \(there.contains(gone) ? "description (CLIPINF)" : "stream")."
        }
        if let short = there.sorted().first(where: { !MuxCheck.clipIsWhole(disc, name: $0) }) {
            return "Clip \(short) is incomplete: its stream isn't as long as its description says."
        }
        // Players go by the playlists, and the format keeps a second copy of each.
        let playlists = disc.appendingPathComponent("BDMV/PLAYLIST")
        let lists = names(playlists, "mpls")
        guard !lists.isEmpty else { return "Nothing says what to play: BDMV/PLAYLIST has no .mpls files." }
        if let gone = names(disc.appendingPathComponent("BDMV/BACKUP/PLAYLIST"), "mpls").subtracting(lists).sorted().first {
            return "Playlist \(gone) is missing."
        }
        for list in lists.sorted() {
            guard let played = Self.clips(inPlaylist: playlists.appendingPathComponent("\(list).mpls")) else { return "Playlist \(list) is incomplete." }
            if let gone = played.first(where: { !there.contains($0) }) { return "Clip \(gone), which playlist \(list) plays, is missing." }
        }
        return ["BDMV/index.bdmv", "BDMV/MovieObject.bdmv"].first { EncodePipeline.size(of: disc.appendingPathComponent($0)) == 0 }
            .map { "\($0) is missing or empty." }
    }

    /// The clips a playlist's items play; nil when the file isn't all there.
    private static func clips(inPlaylist file: URL) -> [String]? {
        guard let bytes = (try? Data(contentsOf: file)).map([UInt8].init), bytes.starts(with: Array("MPLS".utf8)) else { return nil }
        func number(_ at: Int, _ count: Int) -> Int? {
            at >= 0 && at + count <= bytes.count ? bytes[at..<(at + count)].reduce(0) { $0 << 8 | Int($1) } : nil
        }
        // The chapter marks come after the items.
        guard let list = number(8, 4), let marks = number(12, 4), let marksLength = number(marks, 4), marks + 4 + marksLength <= bytes.count,
              let count = number(list + 6, 2) else { return nil }
        var at = list + 10
        var clips: [String] = []
        for _ in 0..<count {
            guard let length = number(at, 2), length >= 9, at + 2 + length <= bytes.count else { return nil }
            clips.append(String(decoding: bytes[(at + 2)..<(at + 7)], as: UTF8.self))
            at += 2 + length
        }
        return clips
    }

    /// The file system's own account was checked on reading it. tsMuxeR, which
    /// makes the images without a menu, can write that and still lose film.
    private static func problem(inImage iso: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: iso), let head = try? file.read(upToCount: 1 << 20) else { return nil }
        try? file.close()
        guard head.range(of: Data("*tsMuxeR".utf8)) != nil else { return nil }
        return MuxCheck.imageIsWhole(iso) ? nil : "Part of the film is missing from it. Make the image again."
    }
}
