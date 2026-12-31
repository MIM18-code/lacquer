import Foundation

/// burners, eject and burn. `BurnModel` does the burning, as it does for the
/// window, so the same checks stand between a command and a disc.
extension CommandLineTool {
    private static func json(_ contents: DriveContents) -> [String: Any] {
        switch contents {
        case .empty: return ["state": "empty"]
        case .busy: return ["state": "busy"]
        case .disc(let media):
            return ["state": "disc", "kind": name(media.kind), "blank": media.isBlank, "canBeErased": media.kind == .bdRE && media.canBeOverwritten, "bytes": media.bytes]
        }
    }

    private static func name(_ kind: BurnMedia.Kind) -> String {
        switch kind {
        case .bdR: return "BD-R"
        case .bdRE: return "BD-RE"
        case .other: return "other"
        }
    }

    private static func words(_ contents: DriveContents) -> String {
        switch contents {
        case .empty: return "no disc"
        case .busy: return "busy"
        case .disc(let media) where media.kind == .other: return "a disc that isn't a recordable Blu-ray"
        case .disc(let media): return "\(media.isBlank ? "blank" : "used") \(name(media.kind)), \(formatGB(media.bytes))"
        }
    }

    @MainActor
    func burners() -> Answer {
        let engine = makeBurnEngine()
        let found = engine.drives.map { ($0, engine.contents(of: $0.id)) }
        return Answer(json: ["burners": found.map { drive, contents in
            ["name": drive.name, "id": drive.id, "writesBDR": drive.writesBDR, "writesBDRE": drive.writesBDRE, "contents": Self.json(contents)] as [String: Any]
        }], text: found.isEmpty ? "No disc burner is connected."
            : found.map { "\($0.name)\t\($0.writesBluRay ? Self.words($1) : "can't write Blu-ray")\t\($0.id)" }.joined(separator: "\n"))
    }

    /// The one burner the command names. It never picks for itself.
    @MainActor
    private func burner(_ call: CLIInvocation, _ engine: BurnEngine) throws -> BurnDrive {
        let drives = engine.drives
        let list = drives.isEmpty ? "No disc burner is connected." : "Connected: \(drives.map(\.name).joined(separator: ", "))."
        guard let wanted = call.value("--burner") else { throw CLIError.usage("Say which burner with --burner. \(list)") }
        if let exact = drives.first(where: { $0.id == wanted }) { return exact }
        let named = drives.filter { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        guard named.count < 2 else { throw CLIError.usage("Two burners are called \(wanted). Use the ID from `lacquer burners`.") }
        guard let drive = named.first else { throw CLIError(exit: .failed, message: "There's no burner “\(wanted)”. \(list)") }
        return drive
    }

    /// Main actor work that has to go on after the task is cancelled, which
    /// `Task.sleep` doesn't.
    private static func pause(_ seconds: Double) async {
        await withCheckedContinuation { done in DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { done.resume() } }
    }

    /// A disc that was just put in takes a while to be known.
    @MainActor
    private func contents(_ drive: BurnDrive, _ engine: BurnEngine) async throws -> DriveContents {
        for _ in 0..<60 {
            let contents = engine.contents(of: drive.id)
            if contents != .busy { return contents }
            await Self.pause(0.5)
            try Task.checkCancellation()
        }
        throw CLIError(exit: .failed, message: "\(drive.name) is still busy. Try again when it has settled.")
    }

    @MainActor
    func eject(_ call: CLIInvocation) async throws -> Answer {
        let engine = makeBurnEngine()
        let drive = try burner(call, engine)
        engine.eject(drive.id)
        // It ejects in the background, which would end with this process.
        await Self.pause(3)
        for _ in 0..<40 {
            await Self.pause(0.5)
            if engine.contents(of: drive.id) == .empty { return Answer(json: ["burner": drive.name], text: "\(drive.name) is empty.") }
        }
        throw CLIError(exit: .failed, message: "\(drive.name) didn't let go of the disc.")
    }

    @MainActor
    func burn(_ call: CLIInvocation) async throws -> Answer {
        let copies = try call.value("--copies").map { text -> Int in
            guard let n = Int(text), (1...99).contains(n) else { throw CLIError.usage("--copies takes 1 to 99.") }
            return n
        } ?? 1
        let checks = !call.has("--no-check")
        let engine = makeBurnEngine()
        let drive = try burner(call, engine)
        let source: BurnModel.Source
        do { source = try BurnModel.read(Self.url(call.files[0])) } catch { throw CLIError(exit: .refused, message: error.localizedDescription) }
        let inside = try await contents(drive, engine)

        // ---- What it would do ----
        var json: [String: Any] = ["input": source.url.path, "bytes": source.bytes, "burner": ["name": drive.name, "id": drive.id],
                                   "disc": Self.json(inside), "copies": copies, "checks": checks, "written": false]
        func no(_ why: String) -> CLIError { CLIError(exit: .refused, message: why, info: json) }
        guard source.isUDF else { throw no("“\(source.url.lastPathComponent)” isn't UDF, so Blu-ray players won't read it.") }
        guard case .disc(let media) = inside else { throw no("There's no disc in \(drive.name). Put one in first.") }
        let verdict = DiscVerdict.of(media, in: drive, for: source.bytes)
        if case .unusable(let why) = verdict { throw no(why) }
        let erases = verdict == .needsErasing
        json["erases"] = erases
        var lines = ["burner: \(drive.name)", "disc: \(Self.words(inside))",
                     "would write: \(source.url.path), \(formatGB(source.bytes))" + (source.kind == .folder ? ", from a temporary image made first" : ""),
                     erases ? "WARNING: everything on this disc is erased" : media.kind == .bdR ? "a BD-R can only be written once" : "the disc is blank"]
        if copies > 1 { lines.append("copies: \(copies), each on the next blank disc you put in this burner") }
        lines.append(checks ? "then read back and compared" : "not read back")
        if erases, !call.has("--erase") { throw no("This disc already has something on it. Add --erase to erase it, or put in a blank one.") }
        guard call.has("--yes") else {
            lines.append("Nothing was written. Add --yes to burn it.")
            json["next"] = "Add --yes to burn it."
            return Answer(json: json, text: lines.joined(separator: "\n"), exit: .refused)
        }
        let say = call.wantsJSON ? err : out
        lines.forEach(say)

        // ---- Burning ----
        let model = BurnModel(engine: { engine })
        defer { model.dropImage() }
        model.driveID = drive.id
        model.copies = copies
        model.checksDiscs = checks
        model.choose(source.url)
        while case .checking = model.source { await Self.pause(0.05) }
        try Task.checkCancellation()
        model.tick()
        // The yes was for this burner and this disc.
        guard model.driveID == drive.id, model.contents == inside else { throw no("The burner or the disc in it changed. Nothing was written.") }
        model.start(erasing: erases ? model.discNumber : nil)
        guard model.isBusy else { throw no("The disc can't be burned as things are. Nothing was written.") }
        var said = ""
        while model.isBusy {
            if Task.isCancelled { model.stop() }
            model.tick()
            let now = Self.progress(model, copies: copies)
            if let now, now != said { said = now; say(now) }
            await Self.pause(0.2)
        }

        // ---- What came of it ----
        json["burned"] = model.tally.burned
        json["matched"] = model.tally.matched
        json["written"] = model.tally.burned > 0
        func ended(_ exit: CLIExit, _ why: String) -> CLIError { CLIError(exit: exit, message: why, info: json) }
        switch model.phase {
        case .done(let tally):
            let one = tally.burned == 1
            var words = one ? "Burned." : "\(tally.burned) discs burned."
            if tally.unconfirmed > 0 { words += " macOS didn't read \(one ? "it" : "\(tally.unconfirmed) of them") back, so play \(one ? "it" : "them") all the way through." }
            else if checks { words += one ? " Read back, and the same as the image." : " All read back, and the same as the image." }
            return Answer(json: json, text: words)
        case .stopped(let point):
            guard Task.isCancelled else {
                if case .unusable(let why) = model.verdict { throw ended(.refused, why) }
                throw ended(.refused, "The disc in the burner changed. Nothing more was written.")
            }
            switch point {
            case .beforeWriting: throw ended(.stopped, "Stopped before the disc was written to.")
            case .whileWriting: json["partlyWritten"] = true; throw ended(.stopped, "Stopped partway. A BD-R can't be used again.")
            case .whileChecking: throw ended(.stopped, "Stopped while checking. The disc is written, but wasn't read back to the end.")
            }
        case .failed(let why): throw ended(.failed, why)
        default: throw ended(.failed, "The burn ended without saying how.")
        }
    }

    @MainActor
    private static func progress(_ model: BurnModel, copies: Int) -> String? {
        let place = copies == 1 ? "" : "disc \(min(model.copiesDone + 1, copies)) of \(copies): "
        func percent(_ fraction: Double?) -> String { fraction.map { " \(Int($0 * 20) * 5)%" } ?? "" }
        switch model.phase {
        case .preparing: return "progress: \(place)preparing the image\(percent(model.imageFraction))"
        case .waitingForDisc:
            switch model.verdict {
            case .unusable(let why): return "waiting: \(place)\(why)"
            case .needsErasing: return "waiting: \(place)this disc has something on it. Put in a blank one"
            default: return "waiting: \(place)put in the next blank disc"
            }
        case .burning(let progress):
            let names: [BurnProgress.Stage: String] = [.preparing: "getting ready", .erasing: "erasing", .writing: "writing", .finishing: "finishing", .checking: "checking"]
            return "progress: \(place)\(names[progress.stage]!)\(percent(progress.fraction))"
        case .stopping: return "stopping"
        default: return nil
        }
    }
}
