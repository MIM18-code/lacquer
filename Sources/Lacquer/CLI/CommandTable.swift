import Foundation

/// Every command and option there is. Parsing, `--help` and the list for
/// scripts (`lacquer commands --json`) all come from here, so they agree.
struct CLICommand {
    struct Option {
        var name: String
        /// What goes after it; nil for a switch.
        var value: String?
        var help: String
        var repeats = false
    }

    var name: String
    /// What goes after the name, as the help shows it.
    var arguments = ""
    var count: ClosedRange<Int> = 0...0
    var summary: String
    var details = ""
    var options: [Option] = []
    var examples: [String] = []
}

/// What a run of the command line tool ends with.
enum CLIExit: Int32, CaseIterable {
    case ok = 0, failed = 1, usage = 2, refused = 3, exists = 4, stopped = 130

    /// The name in JSON errors.
    var name: String {
        switch self {
        case .ok: return "ok"
        case .failed: return "failed"
        case .usage: return "usage"
        case .refused: return "refused"
        case .exists: return "exists"
        case .stopped: return "stopped"
        }
    }

    var meaning: String {
        switch self {
        case .ok: return "It worked, or the check passed."
        case .failed: return "It was tried and failed."
        case .usage: return "The command or its options are wrong. Nothing was done."
        case .refused: return "Checked, and the answer is no: a film that won't fit, a disc that isn't whole, a burn without --yes."
        case .exists: return "The output is already there. Add --force to replace it."
        case .stopped: return "Stopped with Control-C or kill. Unfinished output is deleted."
        }
    }
}

struct CLIError: LocalizedError {
    var exit: CLIExit
    var message: String
    /// More for --json, next to the error.
    var info: [String: Any] = [:]
    var errorDescription: String? { message }

    static func usage(_ message: String) -> CLIError { CLIError(exit: .usage, message: message) }
}

extension CLICommand {
    private static let force = Option(name: "--force", help: "Replace the output if it's already there.")
    private static let burner = Option(name: "--burner", value: "NAME|ID", help: "The burner to use, as `lacquer burners` lists it. There's no default.")

    static let common = [
        Option(name: "--json", help: "Print JSON to standard output. Progress still goes to standard error."),
        Option(name: "--help", help: "Show the help for a command.")
    ]

    private static let chapterOptions = [
        Option(name: "--chapters", value: "none|MINUTES|film|TIMES",
               help: "No chapters, one every so many minutes (5 if you leave this out), the ones in the film's own file, or times such as \"00:00,05:30,12:10\"."),
        Option(name: "--chapters-file", value: "FILE|JSON",
               help: "A JSON array of {\"time\": SECONDS, \"name\": TEXT, \"frame\": SECONDS}, the last two optional, or a list the app can import: plain timecodes, CSV, Resolve's marker EDL, Premiere's marker export."),
        Option(name: "--chapters-start", value: "TIMECODE",
               help: "The timecode the list's timeline starts at. Worked out if you leave it out.")
    ]

    private static let contentOptions = chapterOptions + [
        Option(name: "--srt", value: "FILE", help: "Subtitles, from an .srt or .vtt file."),
        Option(name: "--srt-lang", value: "CODE", help: "Their language, three letters (eng, spa, fre, ger). English if you leave this out."),
        Option(name: "--extra", value: "FILE[=NAME]|JSON",
               help: "A trailer or making-of, reached from the menu. As JSON: {\"path\": FILE, \"name\": TEXT, \"audio\": as --audio, \"frame\": SECONDS}, all but the path optional.",
               repeats: true),
        Option(name: "--menu", value: "STYLE", help: "Add a menu: " + MenuStylePreset.allCases.map(\.rawValue).joined(separator: ", ") + "."),
        Option(name: "--menu-design", value: "NAME", help: "A design saved in the app. See `lacquer menu designs`."),
        Option(name: "--menu-template", value: "FILE|JSON", help: "A whole design. `lacquer menu template` prints one to change. What it leaves out is as the app suggests."),
        Option(name: "--menu-title", value: "TEXT", help: "The title on the menu."),
        Option(name: "--menu-subtitle", value: "TEXT", help: "The line under it.")
    ]

    private static let discOptions = [
        Option(name: "--mode", value: "bdmv|iso|m2ts", help: "A BDMV folder (if you leave this out), a UDF 2.50 disc image, or one M2TS file."),
        Option(name: "--disc", value: "bd25|bd50", help: "The disc it has to fit on. bd25 if you leave this out."),
        Option(name: "--standard", value: "auto|FORMAT", help: "The disc's format: " + VideoStandard.allCases.map(\.cliName).joined(separator: ", ") + ". auto keeps every frame."),
        Option(name: "--audio", value: "auto|TRACK|mono5.1|mono5.1-film|monostereo|silence",
               help: "A track by its number in `lacquer probe`, or mono tracks joined: 5.1 in SMPTE or film order, or stereo."),
        Option(name: "--audio-kbps", value: "448|640", help: "AC-3 bitrate. 640 if you leave this out; stereo gets 448 at most."),
        Option(name: "--one-pass", help: "Encode in one pass instead of two: faster, a little worse."),
        Option(name: "--output-dir", value: "FOLDER", help: "Where the disc goes. Next to the film if you leave this out."),
        Option(name: "--discs", value: "FILE|JSON",
               help: "Several discs, each with its own setup: a JSON array of objects with \"input\" and any of these options without the dashes, such as {\"input\": \"A.mov\", \"menu\": \"poster\", \"extra\": [\"T.mov=Trailer\"]}. Options outside it count for every disc that doesn't set its own.")
    ] + contentOptions

    static let all: [CLICommand] = [
        CLICommand(name: "probe", arguments: "FILE", count: 1...1,
                   summary: "Show what's in a film: picture, sound tracks, chapters, and the format that suits it.",
                   examples: ["lacquer probe Film.mov --json"]),
        CLICommand(name: "plan", arguments: "FILE...", count: 0...1000,
                   summary: "Work out the bitrate, the size and any problems without encoding.",
                   details: "Takes the same options as `lacquer make`. Exits 3 if a disc can't be made as it's set up. Each warning lists the options that would clear it.",
                   options: discOptions,
                   examples: ["lacquer plan Film.mov --disc bd25 --json"]),
        CLICommand(name: "make", arguments: "FILE...", count: 0...1000,
                   summary: "Encode films and make their discs, one after another.",
                   details: "Every disc is checked before the first one starts. Nothing is ever overwritten: a name that's taken gets a number, and the result says where each disc is. With more than one, a disc that fails doesn't stop the rest.",
                   options: discOptions,
                   examples: ["lacquer make Film.mov --mode iso --disc bd50 --output-dir ~/Discs",
                              "lacquer make Film.mov --menu poster --extra Trailer.mov=Trailer --srt Film.srt",
                              "lacquer make --discs discs.json --mode iso --json"]),
        CLICommand(name: "chapters", arguments: "FILE", count: 1...1,
                   summary: "Show the chapters a disc would get, or turn a marker list into a chapters file.",
                   options: chapterOptions + [Option(name: "--output", value: "FILE", help: "Write them as JSON, ready for --chapters-file."), force],
                   examples: ["lacquer chapters Film.mov --chapters-file markers.edl --output chapters.json"]),
        CLICommand(name: "subtitles", arguments: "FILE", count: 1...1,
                   summary: "Check an .srt or .vtt file, and clean it up if you ask.",
                   options: [Option(name: "--output", value: "FILE.srt", help: "Write a plain .srt in UTF-8."), force],
                   examples: ["lacquer subtitles Film.vtt --output Film.srt"]),
        CLICommand(name: "menu styles", summary: "List the menu styles.", examples: ["lacquer menu styles --json"]),
        CLICommand(name: "menu fonts", summary: "List the font families a menu can use.", examples: ["lacquer menu fonts --json"]),
        CLICommand(name: "menu designs", summary: "List the designs saved in the app. Saving and renaming them is done in the app.",
                   examples: ["lacquer menu designs --json"]),
        CLICommand(name: "menu template", arguments: "FILE", count: 1...1,
                   summary: "Print a film's menu design as JSON, to change and give to --menu-template.",
                   details: """
                   The background is one of {"filmFrame": {"seconds": 90}}, {"filmClip": {"start": 90}}, {"imageFile": {"path": "/full/path.jpg"}} or {"videoFile": {"path": "/full/path.mov", "start": 0}}.
                   The music is {"none": {}}, {"background": {}} for the moving background's own sound, or {"file": {"path": "/full/path.wav", "start": 0}}.
                   In "look": accent and text (colors as a number, 16711680 is red), titleFont, bodyFont, titleScale (0.6 to 1.6), shade (0 to 1.5) and titleArt (a PNG's path).
                   "loopSeconds" is how long moving pictures and music run before they repeat (5 to 60), and "musicVolume" goes from 0 to 1.
                   In "labels": language (\(MenuLabels.Language.allCases.map(\.rawValue).joined(separator: ", "))) and custom, your own words for \(MenuLabels.Key.allCases.map(\.rawValue).joined(separator: ", ")).
                   """,
                   options: contentOptions.filter { $0.name.hasPrefix("--menu") },
                   examples: ["lacquer menu template Film.mov --menu poster > menu.json"]),
        CLICommand(name: "menu preview", arguments: "FILE", count: 1...1,
                   summary: "Draw a film's menu as PNG pictures, and show where each button leads.",
                   options: contentOptions + [
                       Option(name: "--audio", value: "auto|TRACK|…", help: "As for `lacquer make`."),
                       Option(name: "--output-dir", value: "FOLDER", help: "Where the pictures go. Needed."),
                       Option(name: "--safe-areas", help: "Draw the lines every TV shows inside."), force],
                   examples: ["lacquer menu preview Film.mov --menu-template menu.json --output-dir preview"]),
        CLICommand(name: "queue", summary: "Show the discs waiting in the app's list, as it last saved them.",
                   details: "Only reads. The app keeps its list in memory while it's open and saves over the file, so the command line can't change it. With --json, \"discs\" can be given to --discs to make them here.",
                   examples: ["lacquer queue --json"]),
        CLICommand(name: "image", arguments: "FOLDER", count: 1...1,
                   summary: "Write a folder that holds BDMV as a UDF 2.50 disc image.",
                   options: [Option(name: "--output", value: "FILE.iso", help: "The image to write. Needed."),
                             Option(name: "--label", value: "NAME", help: "The disc's name. The folder's if you leave this out."), force],
                   examples: ["lacquer image Film_BluRay --output Film.iso"]),
        CLICommand(name: "check", arguments: "DISC", count: 1...1,
                   summary: "Check that a disc image or a BDMV folder is whole. Exits 3 if it isn't.",
                   details: "Finds discs cut short by a full drive or a copy that stopped. It doesn't watch the film.",
                   examples: ["lacquer check Film.iso --json"]),
        CLICommand(name: "burners", summary: "List the disc burners and what's in each.", examples: ["lacquer burners --json"]),
        CLICommand(name: "eject", summary: "Eject a burner's disc, or open its tray.", options: [burner],
                   examples: ["lacquer eject --burner \"PIONEER BD-RW\""]),
        CLICommand(name: "burn", arguments: "DISC", count: 1...1,
                   summary: "Burn an .iso file or a BDMV folder to BD-R or BD-RE.",
                   details: """
                   Without --yes it only says what it would do, writes nothing and exits 3. A BD-R can be written once; a burn that's stopped partway ruins it. A BD-RE with something on it also needs --erase.
                   Each disc is read back and compared unless you turn that off. The disc has to be in the burner already; with --copies, put in the next blank one when it asks.
                   No one has yet tried burning with a real burner. Start with a BD-RE.
                   """,
                   options: [burner,
                             Option(name: "--yes", help: "Really write the disc."),
                             Option(name: "--erase", help: "Allow it to erase what's on a rewritable disc."),
                             Option(name: "--copies", value: "N", help: "How many discs to burn. 1 if you leave this out."),
                             Option(name: "--no-check", help: "Don't read each disc back.")],
                   examples: ["lacquer burn Film.iso --burner \"PIONEER BD-RW\"",
                              "lacquer burn Film.iso --burner \"PIONEER BD-RW\" --yes --json"]),
        CLICommand(name: "commands", summary: "List every command, option and exit code. Add --json for scripts and agents.",
                   examples: ["lacquer commands --json"]),
        CLICommand(name: "version", summary: "Show Lacquer's version.")
    ]
}

// MARK: - Reading a command line

/// A command with its options, checked against the table.
struct CLIInvocation {
    var command: CLICommand
    var files: [String] = []
    var values: [String: [String]] = [:]
    var switches: Set<String> = []

    var wantsJSON: Bool { switches.contains("--json") }
    var wantsHelp: Bool { switches.contains("--help") }

    func value(_ name: String) -> String? { values[name]?.last }
    func has(_ name: String) -> Bool { switches.contains(name) }

    /// The command that starts `arguments`, and what comes after its name.
    static func command(in arguments: [String]) -> (CLICommand, [String])? {
        for words in [2, 1] where arguments.count >= words {
            let name = arguments.prefix(words).joined(separator: " ")
            if let command = CLICommand.all.first(where: { $0.name == name }) { return (command, Array(arguments.dropFirst(words))) }
        }
        return nil
    }

    init(_ command: CLICommand, _ arguments: [String]) throws {
        self.command = command
        var rest = arguments[...]
        while let word = rest.popFirst() {
            if word == "--" { files += rest; break }
            if word == "-h" { switches.insert("--help"); continue }
            guard word.hasPrefix("-"), word != "-" else { files.append(word); continue }
            let equals = word.firstIndex(of: "=")
            let name = String(word[..<(equals ?? word.endIndex)])
            guard let option = (command.options + CLICommand.common).first(where: { $0.name == name }) else {
                throw CLIError.usage("`lacquer \(command.name)` has no option \(name).")
            }
            guard let wanted = option.value else {
                guard equals == nil else { throw CLIError.usage("\(name) doesn't take a value.") }
                switches.insert(name)
                continue
            }
            let value: String
            if let equals {
                value = String(word[word.index(after: equals)...])
            } else if let next = rest.first, !next.hasPrefix("--") {
                value = rest.removeFirst()
            } else {
                throw CLIError.usage("\(name) needs a value: \(wanted). One that starts with dashes goes after an equals sign, \(name)=VALUE.")
            }
            guard option.repeats || values[name] == nil else { throw CLIError.usage("\(name) is there twice.") }
            values[name, default: []].append(value)
        }
        guard !wantsHelp else { return }
        guard command.count.contains(files.count) else {
            throw CLIError.usage(files.count > command.count.upperBound
                ? "Unexpected argument: \(files[command.count.upperBound])"
                : "`lacquer \(command.name)` needs \(command.arguments).")
        }
    }
}

// MARK: - Help

extension CLICommand {
    static var overview: String {
        let width = all.map(\.name.count).max()! + 2
        return """
        lacquer: makes Blu-ray discs from film masters, and burns them.

        usage: lacquer COMMAND [options]

        \(all.map { "  " + $0.name.padding(toLength: width, withPad: " ", startingAt: 0) + $0.summary }.joined(separator: "\n"))

        `lacquer COMMAND --help` has the options and examples. Every command takes --json.
        Settings are for the one run: the app's own settings and list aren't used or changed.

        examples:
          lacquer plan Film.mov
          lacquer make Film.mov --mode iso --menu poster --output-dir ~/Discs
          lacquer check ~/Discs/Film_BluRay.iso

        exit codes:
        \(exitCodes)
        """
    }

    private static var exitCodes: String {
        CLIExit.allCases.map { "  " + "\($0.rawValue)".padding(toLength: 5, withPad: " ", startingAt: 0) + $0.meaning }.joined(separator: "\n")
    }

    var help: String {
        func list(_ options: [Option]) -> String {
            options.map { "  \($0.name)\($0.value.map { " " + $0 } ?? "")\($0.repeats ? "   (can be repeated)" : "")\n      \($0.help)" }.joined(separator: "\n")
        }
        var parts = [summary, "usage: lacquer \(name)\(arguments.isEmpty ? "" : " " + arguments)\(options.isEmpty ? "" : " [options]")"]
        if !details.isEmpty { parts.append(details) }
        parts.append("options:\n" + list(options + Self.common))
        if !examples.isEmpty { parts.append("examples:\n" + examples.map { "  " + $0 }.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    static var list: [String: Any] {
        func option(_ o: Option) -> [String: Any] {
            var entry: [String: Any] = ["name": o.name, "help": o.help, "repeats": o.repeats]
            entry["value"] = o.value
            return entry
        }
        return [
            "tool": "lacquer", "version": AppInfo.version,
            "options": common.map(option),
            "commands": all.map { ["name": $0.name, "arguments": $0.arguments, "summary": $0.summary, "details": $0.details,
                                   "options": $0.options.map(option), "examples": $0.examples] as [String: Any] },
            "exitCodes": CLIExit.allCases.map { ["code": Int($0.rawValue), "name": $0.name, "meaning": $0.meaning] as [String: Any] }
        ]
    }
}
