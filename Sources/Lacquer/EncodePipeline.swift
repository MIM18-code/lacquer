import Foundation

/// Everything one encode needs, resolved from a job and the sidebar settings.
struct EncodeRequest: Sendable {
    var input: URL
    var info: MediaInfo
    var settings: EncodeSettings
    var standard: VideoStandard
    var audio: AudioSource
    var subtitle: URL?
    var subtitleLanguage: String = "eng"
    /// On-screen menu for BDMV output. nil: the disc auto-plays the film.
    var menu: DiscMenu?
    /// The job's menu design. The pipeline renders it into `menu` once the
    /// chapter times are known.
    var menuTemplate: MenuTemplate?
    /// The disc's own chapters; nil makes them from `settings.chapters`.
    var chapters: [DiscChapter]?
    /// Bonus films. They need a menu to be reachable.
    var extras: [DiscExtra] = []
    /// Names of the extras whose drive isn't connected.
    var offlineExtras: [String] = []
    /// And of those that can't be read yet.
    var unreadableExtras: [String] = []

    /// Extras that go on the disc: only a menu can reach them, and M2TS
    /// output has room for the film alone.
    var authoredExtras: [DiscExtra] {
        wantsMenu && settings.outputMode != .m2tsOnly ? extras : []
    }

    var wantsMenu: Bool { menu != nil || menuTemplate != nil }
    /// Write `<name>.menu.json` (see `HDMVMenuAuthor.MenuMap`) next to the
    /// disc. Headless and debugging only; the app doesn't set it.
    var writesMenuMap = false

    init(job: EncodeJob, settings: EncodeSettings) {
        self.input = job.inputURL
        self.info = job.mediaInfo
        self.settings = settings
        self.standard = job.standard(with: settings)
        self.audio = job.audioSource
        self.subtitle = job.subtitleURL
        self.subtitleLanguage = job.subtitleLanguageCode.isEmpty ? "eng" : job.subtitleLanguageCode
        self.menuTemplate = Features.discMenus ? job.menu : nil
        self.chapters = job.chapters
        self.extras = job.extras
        self.offlineExtras = job.offlineExtras.filter { !$0.isUnreadable }.map(\.saved.name)
        self.unreadableExtras = job.offlineExtras.filter(\.isUnreadable).map(\.saved.name)
    }

    init(input: URL, info: MediaInfo, settings: EncodeSettings,
         standard: VideoStandard, audio: AudioSource,
         subtitle: URL? = nil, subtitleLanguage: String = "eng") {
        self.input = input
        self.info = info
        self.settings = settings
        self.standard = standard
        self.audio = audio
        self.subtitle = subtitle
        self.subtitleLanguage = subtitleLanguage
    }
}

struct PlanWarning: Equatable, Sendable {
    enum Level: Int, Comparable, Sendable {
        case info, caution, blocking
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }
    var level: Level
    var text: String
    /// The same in a few words, for the disc list.
    var short = ""
}

/// The numbers and warnings for an encode, computed without running
/// anything. The queue shows these before a job starts, so problems like a
/// title that won't fit or a frame-rate mismatch surface before hours of
/// encoding instead of after.
struct EncodePlan: Equatable, Sendable {
    var videoBitrate: Int
    var audioBitrateKbps: Int
    var fitsOnDisc: Bool
    /// Approximate size of the finished output, which is also roughly the
    /// size of the intermediate streams in the work folder.
    var estimatedBytes: Int64
    /// The film's chapters, on frame starts.
    var chapters: [DiscChapter]
    var warnings: [PlanWarning]
    /// How `estimatedBytes` splits up, for the disc gauge.
    var filmBytes: Int64
    var extrasBytes: Int64
    var menuBytes: Int64

    var chapterTimes: [Double] { chapters.map(\.time) }

    var isBlocked: Bool { warnings.contains { $0.level == .blocking } }
    var worstLevel: PlanWarning.Level? { warnings.map(\.level).max() }

    static func make(_ req: EncodeRequest,
                     capabilities: BluRayEncoder.Capabilities,
                     fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> EncodePlan {
        let info = req.info
        let settings = req.settings
        let audioKbps = effectiveAudioKbps(req)
        let disc = settings.discSize
        // Chapter marks on frame starts, where the video encode puts IDR
        // frames, so a chapter (from Next or a menu) starts exactly on it
        // instead of at the GOP before.
        let chapters = (req.chapters.map { DiscChapter.normalized($0, duration: info.pictureDuration) }
                        ?? settings.chapters.chapters(duration: info.pictureDuration, menu: req.menuTemplate))
            .map { chapter -> DiscChapter in
                var c = chapter
                c.time = req.standard.frameStart(nearest: c.time)
                return c
            }

        // The film and its extras share the disc at one bitrate, after the
        // menu clips have taken theirs.
        let extras = req.authoredExtras
        let extrasDuration = extras.map(\.mediaInfo.duration).reduce(0, +)
        let totalDuration = info.duration + extrasDuration
        let menuBytes = settings.outputMode == .m2tsOnly ? 0
            : (req.menuTemplate?.estimatedBytes(chapters: chapters.count, extras: extras.count) ?? 0)
        func discBytes(_ d: DiscSize) -> Int64 { max(d.usableBytes - menuBytes, 1) }
        /// Sound in the extras, in bits: each has its own channels, so its own rate.
        func extrasAudioBits(_ requestedKbps: Int) -> Double {
            extras.map {
                Double(Self.audioKbps(for: $0.audioSource, info: $0.mediaInfo, requested: requestedKbps)) * 1000 * $0.mediaInfo.duration
            }.reduce(0, +)
        }
        /// Averaged over everything on the disc, rounded up.
        func audioBps(_ requestedKbps: Int) -> Int {
            let film = Self.audioKbps(for: req.audio, info: info, requested: requestedKbps) * 1000
            guard extrasDuration > 0 else { return film }
            return Int(((Double(film) * info.duration + extrasAudioBits(requestedKbps)) / totalDuration).rounded(.up))
        }
        let plannedAudio = audioBps(settings.audioBitrateKbps)
        let vBitrate = BluRayEncoder.videoBitrate(
            durationSeconds: totalDuration,
            discBytes: discBytes(disc),
            audioBitsPerSecond: plannedAudio
        )
        let fits = BluRayEncoder.fitsOnDisc(
            videoBitrate: vBitrate,
            durationSeconds: totalDuration,
            discBytes: discBytes(disc),
            audioBitsPerSecond: plannedAudio
        )
        // ~3% transport-stream overhead on top of the elementary streams.
        func streamBytes(_ seconds: Double, audioBits: Double) -> Int64 {
            Int64((Double(vBitrate) * seconds + audioBits) / 8 * 1.03)
        }
        let filmBytes = streamBytes(info.duration, audioBits: Double(audioKbps * 1000) * info.duration)
        let extrasBytes = streamBytes(extrasDuration, audioBits: extrasAudioBits(settings.audioBitrateKbps))
        let bytes = filmBytes + extrasBytes + menuBytes

        var warnings: [PlanWarning] = []
        let checksDisc = settings.outputMode != .m2tsOnly
        if checksDisc && !fits {
            // Only suggest changes that would actually make it fit.
            var fixes: [String] = []
            func fitsWith(disc d: DiscSize, audioKbps a: Int) -> Bool {
                let v = BluRayEncoder.videoBitrate(durationSeconds: totalDuration, discBytes: discBytes(d),
                                                   audioBitsPerSecond: audioBps(a))
                return BluRayEncoder.fitsOnDisc(videoBitrate: v, durationSeconds: totalDuration,
                                                discBytes: discBytes(d), audioBitsPerSecond: audioBps(a))
            }
            if disc == .bd25 && fitsWith(disc: .bd50, audioKbps: settings.audioBitrateKbps) { fixes.append("switch to BD-50") }
            if audioBps(448) < plannedAudio && fitsWith(disc: disc, audioKbps: 448) { fixes.append("use 448 kbps audio") }
            if !extras.isEmpty { fixes.append("take some extras off") }
            fixes.append(fixes.isEmpty ? "split it across discs" : "trim it")
            let advice = fixes.count == 1 ? fixes[0] : fixes.dropLast().joined(separator: ", ") + " or " + fixes.last!
            warnings.append(PlanWarning(level: .blocking, text:
                (extras.isEmpty ? "\(formatDuration(info.duration)) is"
                                : "The film and its extras run \(formatDuration(totalDuration)), which is")
                + " too long for \(disc.shortName). To fit, \(advice).", short: "Won't fit on \(disc.shortName)"))
        } else if checksDisc && vBitrate < BluRayEncoder.videoBitrateQualityFloor {
            warnings.append(PlanWarning(level: .caution, text:
                "Video gets \(formatMbps(vBitrate)) to fit \(disc.shortName). Below 8 Mbps, compression starts to show."
                + (disc == .bd25 ? " BD-50 would double it." : ""), short: "Compression may show"))
        }
        warnings += sourceWarnings(info: info, standard: req.standard, audio: req.audio, capabilities: capabilities)
        for extra in extras {
            // Only what someone would act on; the rest is what Lacquer does anyway.
            warnings += sourceWarnings(info: extra.mediaInfo, standard: extra.discStandard, audio: extra.audioSource,
                                       capabilities: capabilities)
                .filter { $0.level >= .caution }
                .map { PlanWarning(level: $0.level, text: "Extra “\(extra.name)”: \($0.text)", short: "Check the extras") }
        }
        if req.wantsMenu {
            switch settings.outputMode {
            case .bdmvFolder: break
            case .iso: break
            case .m2tsOnly:
                warnings.append(PlanWarning(level: .info, text: "An M2TS file has no menu. Make one in Toast, or choose a BDMV folder or ISO."))
            }
        }
        if !req.extras.isEmpty && extras.isEmpty {
            warnings.append(PlanWarning(level: .caution, text: settings.outputMode == .m2tsOnly
                ? "An M2TS file holds the film alone, so the extras are left off. Choose a BDMV folder or ISO to include them."
                : "Extras are reached from a menu. Add one, or they're left off the disc.", short: "Extras left off"))
        } else if !extras.isEmpty, let template = req.menuTemplate, !template.includeExtras {
            warnings.append(PlanWarning(level: .caution, text:
                "The menu's Extras button is off, so viewers can't get to the extras. They still take up space on the disc.", short: "Extras can't be reached"))
        }
        if checksDisc, let name = req.offlineExtras.first {
            let one = req.offlineExtras.count == 1
            warnings.append(PlanWarning(level: .caution, text:
                "\(one ? "The extra “\(name)” is" : "\(req.offlineExtras.count) extras are") on a drive that isn't connected, so the disc would be made without \(one ? "it" : "them"). To include \(one ? "it" : "them"), connect the drive and open Lacquer again.",
                short: one ? "Extra not connected" : "Extras not connected"))
        }
        if checksDisc, let name = req.unreadableExtras.first {
            let one = req.unreadableExtras.count == 1
            warnings.append(PlanWarning(level: .caution, text:
                "\(one ? "The extra “\(name)”" : "\(req.unreadableExtras.count) extras") can't be read yet, so the disc would be made without \(one ? "it" : "them"). Once exporting is finished, add \(one ? "it" : "them") again or open Lacquer again.",
                short: one ? "Extra can't be read" : "Extras can't be read"))
        }
        // A disc's own chapters can outlast its film when the master is replaced by a shorter one.
        let leftOff = (req.chapters ?? []).filter { !DiscChapter.fits($0.time, duration: info.pictureDuration) }.count
        if !chapters.isEmpty && settings.outputMode == .m2tsOnly {
            warnings.append(PlanWarning(level: .info, text: "An M2TS file has no chapters. Add them in Toast, or choose a BDMV folder or ISO."))
        } else if leftOff > 0 {
            warnings.append(PlanWarning(level: .caution, text: leftOff == 1
                ? "1 chapter falls in the last half second of the film or after it, so it's left off."
                : "\(leftOff) chapters fall in the last half second of the film or after it, so they're left off.", short: "Chapters left off"))
        }
        if req.subtitle != nil {
            let arial = ["/Library/Fonts/Arial.ttf", "/System/Library/Fonts/Supplemental/Arial.ttf"]
            if !arial.contains(where: fileExists) {
                warnings.append(PlanWarning(level: .caution, text: "Arial isn't installed, so subtitles may come out blank.", short: "Subtitles may be blank"))
            }
        }
        if info.height > 0 && info.height < req.standard.height * 2 / 3 {
            warnings.append(PlanWarning(level: .info, text: "\(info.width)×\(info.height) source is upscaled to \(req.standard.width)×\(req.standard.height)."))
        }
        return EncodePlan(videoBitrate: vBitrate, audioBitrateKbps: audioKbps,
                          fitsOnDisc: fits, estimatedBytes: bytes,
                          chapters: chapters, warnings: warnings,
                          filmBytes: filmBytes, extrasBytes: extrasBytes, menuBytes: menuBytes)
    }

    /// What to know about one source file: how its rate, colour and sound
    /// come out on the disc.
    private static func sourceWarnings(info: MediaInfo, standard: VideoStandard, audio: AudioSource,
                                       capabilities: BluRayEncoder.Capabilities) -> [PlanWarning] {
        var warnings: [PlanWarning] = []
        if let note = standard.rateNote(sourceFrameRate: info.frameRate,
                                        sourceInterlaced: info.sourceIsInterlaced) {
            switch note {
            case .major(let m): warnings.append(PlanWarning(level: .caution, text: m, short: "Motion may stutter"))
            case .minor(let m): warnings.append(PlanWarning(level: .info, text: m))
            }
        }
        if info.isHDR {
            warnings.append(capabilities.canTonemapHDR
                ? PlanWarning(level: .info, text: "This master is HDR. Lacquer converts it to SDR for Blu-ray. For full control, export an SDR master.")
                : PlanWarning(level: .caution, text: "This master is HDR and Lacquer can't convert it on this Mac, so colors will look washed out. Export an SDR Rec.709 master.", short: "HDR can't be converted"))
        }
        switch audio {
        case .silence:
            warnings.append(PlanWarning(level: .info, text: "No audio in the source. The disc gets a silent stereo track."))
        case .stream(let index):
            if let s = info.audioStream(index: index) {
                if s.isAmbiguous {
                    warnings.append(PlanWarning(level: .caution, text: "Audio track \(index) has 8 channels and no layout tag. It could be 7.1 or 5.1 plus a stereo fold-down. Check before encoding.", short: "Check the audio track"))
                }
                if s.isMono && info.monoStreams.count >= 2 {
                    warnings.append(PlanWarning(level: .caution, text: "Only mono track \(index) is used. Pick the stereo or 5.1 option in the audio menu to combine the mono tracks.", short: "Only one mono track used"))
                }
            }
        case .discrete:
            break
        }
        return warnings
    }

    static func effectiveAudioKbps(_ req: EncodeRequest) -> Int {
        audioKbps(for: req.audio, info: req.info, requested: req.settings.audioBitrateKbps)
    }

    static func audioKbps(for audio: AudioSource, info: MediaInfo, requested: Int) -> Int {
        switch audio {
        case .silence: return 192
        case .discrete(let idx, _):
            return min(requested, BluRayEncoder.maxAC3Bitrate(channels: idx.count >= 6 ? 6 : 2))
        case .stream(let i):
            let ch = min(max(info.audioStream(index: i)?.channels ?? 2, 1), 6)
            return min(requested, BluRayEncoder.maxAC3Bitrate(channels: ch))
        }
    }
}

extension DiscExtra {
    /// Each title on a disc has its own format, so an extra gets the one
    /// that suits its own frame rate, whatever the film is.
    var discStandard: VideoStandard {
        .suggested(forFrameRate: mediaInfo.frameRate, interlaced: mediaInfo.sourceIsInterlaced)
    }
}

/// One film to encode for the disc: the feature, or an extra.
private struct TitleSource {
    /// Of its clip and playlist: 0 is the film, 1 the first extra.
    var number: Int
    /// "" for the film, " of the extra “Trailer”" for an extra: what a
    /// failure and the log say after the step.
    var of = ""
    var input: URL
    var info: MediaInfo
    var standard: VideoStandard
    var audio: AudioSource
    var audioKbps: Int
    var chapters: [Double] = []
}

/// Where one title's encoded picture and sound are, until they're muxed.
private struct TitleStreams {
    var folder: URL
    var video: URL { folder.appendingPathComponent("video.h264") }
    var audio: URL { folder.appendingPathComponent("audio.ac3") }
}

enum OutputNaming {
    /// Characters tsMuxeR's meta format can't carry in a path. Replacing
    /// them up front beats failing at the mux step after hours of encoding.
    static func sanitizedBase(_ name: String) -> String {
        var s = name
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if s.isEmpty || s.hasPrefix(".") { s = "Disc" + s }
        return s
    }

    /// File names are limited to 255 bytes. Leave room for "_BluRay", a
    /// "_999" counter and the longest extension a job writes (".menu.json").
    static let baseByteBudget = 255 - "_BluRay_999".utf8.count - ".menu.json".utf8.count

    /// Cuts a name to `maxBytes` of UTF-8 without splitting a character.
    static func truncated(_ name: String, maxBytes: Int) -> String {
        guard name.utf8.count > maxBytes else { return name }
        var out = ""
        for ch in name {
            if out.utf8.count + String(ch).utf8.count > maxBytes { break }
            out.append(ch)
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// Picks `<folder>/<input name>_BluRay` (numbered if taken) and claims it
    /// by creating its log file exclusively, so two encodes running at the
    /// same time can never pick the same output.
    static func reserveBase(in folder: URL, for input: URL) throws -> URL {
        let fm = FileManager.default
        var excluded = Set<String>()
        while true {
            let base = uniqueBase(in: folder, for: input,
                                  fileExists: { excluded.contains($0) || fm.fileExists(atPath: $0) })
            let log = base.appendingPathExtension("log")
            let fd = open(log.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd >= 0 {
                close(fd)
                return base
            }
            if errno != EEXIST {
                throw EncodePipeline.PipelineError.preflight(
                    "Can't create \(log.lastPathComponent) in \(folder.path): \(String(cString: strerror(errno))).")
            }
            excluded.insert(log.path)
        }
    }

    /// `<folder>/<input name>_BluRay`, numbered if anything with that stem
    /// (folder, .iso, .m2ts or .log) already exists.
    static func uniqueBase(in folder: URL, for input: URL,
                           fileExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> URL {
        let stem = truncated(sanitizedBase(input.deletingPathExtension().lastPathComponent),
                             maxBytes: baseByteBudget) + "_BluRay"
        var candidate = folder.appendingPathComponent(stem)
        var counter = 2
        func taken(_ url: URL) -> Bool {
            fileExists(url.path)
                || fileExists(url.appendingPathExtension("iso").path)
                || fileExists(url.appendingPathExtension("m2ts").path)
                || fileExists(url.appendingPathExtension("log").path)
        }
        while taken(candidate) {
            candidate = folder.appendingPathComponent("\(stem)_\(counter)")
            counter += 1
        }
        return candidate
    }

    static func output(base: URL, mode: OutputMode) -> URL {
        switch mode {
        case .bdmvFolder: return base
        case .iso:        return base.appendingPathExtension("iso")
        case .m2tsOnly:   return base.appendingPathExtension("m2ts")
        }
    }
}

/// Runs one encode end to end: checks, video, audio, mux. No UI; the app's
/// queue and the headless command line both drive it.
struct EncodePipeline {
    let tools: ExternalTools
    let capabilities: BluRayEncoder.Capabilities

    struct Output: Sendable {
        var output: URL
        var log: URL
    }

    enum PipelineError: LocalizedError {
        case blocked(String)
        case preflight(String)
        case stage(String, detail: String, log: URL)

        var errorDescription: String? {
            switch self {
            case .blocked(let m), .preflight(let m): return m
            case .stage(let stage, let detail, let log):
                return "\(stage) failed: \(detail)\n\nLog: \(log.path)"
            }
        }

        var logURL: URL? {
            if case .stage(_, _, let log) = self { return log }
            return nil
        }
    }

    func run(
        _ req: EncodeRequest,
        onStage: @escaping @Sendable (EncodeStage, Double) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> Output {
        var req = req
        let fm = FileManager.default
        let info = req.info
        let settings = req.settings
        let plan = EncodePlan.make(req, capabilities: capabilities)
        if let block = plan.warnings.first(where: { $0.level == .blocking }) {
            throw PipelineError.blocked(block.text)
        }
        onStage(.checking, 0)
        try await checkInputs(req)

        // ---- Output location ----
        let folder = settings.outputFolder ?? req.input.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw PipelineError.preflight("Can't create the output folder \(folder.path): \(error.localizedDescription)")
        }
        guard Self.isWritable(folder) else {
            throw PipelineError.preflight("Can't write to \(folder.path). Choose another folder under Save to.")
        }
        // ---- Work folder on the output volume, so a long encode doesn't
        // fill the startup disk when the output goes to an external drive.
        let workDir: URL
        if let onVolume = try? fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                      appropriateFor: folder, create: true) {
            workDir = onVolume
        } else {
            workDir = fm.temporaryDirectory.appendingPathComponent("disc-\(UUID().uuidString)")
            try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: workDir) }
        // tsMuxeR can't read or write some paths. Say so now, not at the mux.
        do {
            try BDMVAuthor.validatePath(folder, label: "output folder")
            try BDMVAuthor.validatePath(workDir, label: "work folder")
        } catch {
            throw PipelineError.preflight(error.localizedDescription)
        }

        // ---- Free space: the encoded streams and the finished disc, extras
        // and menu included in both.
        let margin: Int64 = 1_000_000_000
        if Self.sameVolume(workDir, folder) {
            try Self.requireSpace(plan.estimatedBytes * 2 + margin, at: folder, purpose: "the encode and the finished output")
        } else {
            // An ISO with a menu is authored as a folder here first, and each
            // extra waits here, muxed, for the film.
            let buildsFolder = settings.outputMode == .iso && req.wantsMenu
            let work = buildsFolder ? plan.estimatedBytes * 2 : max(plan.estimatedBytes, plan.extrasBytes * 2)
            try Self.requireSpace(work + margin, at: workDir, purpose: "temporary streams")
            try Self.requireSpace(plan.estimatedBytes + margin, at: folder, purpose: "the finished output")
        }

        // Claim the output name last among the checks, so a failed check
        // leaves no empty log behind.
        let base = try OutputNaming.reserveBase(in: folder, for: req.input)
        let target = OutputNaming.output(base: base, mode: settings.outputMode)

        // ---- Log ----
        let logURL = base.appendingPathExtension("log")
        let log = RunLogger(url: logURL)
        guard log.isOpen else {
            try? fm.removeItem(at: logURL)
            throw PipelineError.preflight("Can't write the log \(logURL.lastPathComponent) in \(folder.path).")
        }
        log.write("\(AppInfo.name) \(AppInfo.version) — \(req.input.lastPathComponent)")
        log.table("Inputs", [
            ("input", req.input.path),
            ("output", target.path),
            ("output mode", settings.outputMode.rawValue),
            ("work folder", workDir.path),
            ("subtitle", req.subtitle?.path ?? "—")
        ])
        log.table("Source media", [
            ("duration (s)", String(format: "%.3f", info.duration)),
            ("video", "\(info.width)×\(info.height) \(info.videoCodec) @ \(String(format: "%.3f", info.frameRate)) fps"),
            ("interlaced", info.sourceIsInterlaced ? "yes" : "no"),
            ("color", "\(info.colorPrimaries)/\(info.colorTransfer)/\(info.colorSpace) \(info.pixelFormat)"),
            ("audio streams", "\(info.audioStreams.count)")
        ])
        for s in info.audioStreams {
            log.write("  audio[\(s.ffmpegIndex)]: \(s.displayLabel)" + (s.isAmbiguous ? " (LAYOUT AMBIGUOUS)" : ""))
        }
        log.table("Encode plan", [
            ("disc size", settings.discSize.rawValue),
            ("video standard", req.standard.rawValue),
            ("video bitrate (bps)", "\(plan.videoBitrate)"),
            ("audio", "\(info.label(for: req.audio)) → AC-3 \(plan.audioBitrateKbps) kbps"),
            ("two-pass", settings.twoPass ? "yes" : "no"),
            ("chapters", "\(plan.chapters.count)"),
            ("extras", "\(req.authoredExtras.count)"),
            ("estimated size", ByteCountFormatter.string(fromByteCount: plan.estimatedBytes, countStyle: .file))
        ])
        let extras = req.authoredExtras.enumerated().map { i, extra in
            TitleSource(number: 1 + i, of: " of the extra “\(extra.name)”", input: extra.url, info: extra.mediaInfo,
                        standard: extra.discStandard, audio: extra.audioSource,
                        audioKbps: EncodePlan.audioKbps(for: extra.audioSource, info: extra.mediaInfo,
                                                        requested: settings.audioBitrateKbps))
        }
        for (title, extra) in zip(extras, req.authoredExtras) {
            log.table("Extra \(title.number): \(extra.name)", [
                ("input", title.input.path),
                ("duration (s)", String(format: "%.3f", title.info.duration)),
                ("video", "\(title.info.width)×\(title.info.height) \(title.info.videoCodec) @ \(String(format: "%.3f", title.info.frameRate)) fps → \(title.standard.shortName)"),
                ("audio", "\(title.info.label(for: title.audio)) → AC-3 \(title.audioKbps) kbps"),
                ("playlist", HDMVMenuAuthor.clipName(title.number))
            ])
        }
        for w in plan.warnings {
            log.write("\(w.level == .info ? "NOTE" : "WARNING"): \(w.text)")
            onLog("  \(w.level == .info ? "·" : "⚠") \(w.text)")
        }
        onLog("  \(req.standard.shortName) · \(plan.videoBitrate / 1000) kbps video · AC-3 \(plan.audioBitrateKbps) kbps · \(settings.twoPass ? "two-pass" : "one-pass")")
        for (title, extra) in zip(extras, req.authoredExtras) {
            onLog("  extra: \(extra.name) · \(title.standard.shortName) · \(formatDuration(title.info.duration))")
        }

        var succeeded = false
        defer {
            // Never leave a half-written disc where someone might burn it.
            if !succeeded { try? fm.removeItem(at: target) }
        }

        func fail(_ stage: String, _ error: Error) -> Error {
            if error is CancellationError {
                log.closeWithStatus("STOPPED by user")
                return error
            }
            log.error("\(stage) failed: \(error.localizedDescription)")
            log.closeWithStatus("FAILED — \(stage.lowercased())")
            return PipelineError.stage(stage, detail: error.localizedDescription, log: logURL)
        }

        // ---- Menu ----
        // Rendered before the long encode so a problem with the design (a
        // missing background image) fails in seconds, not hours.
        if req.menu == nil, let template = req.menuTemplate, settings.outputMode != .m2tsOnly {
            onLog("  rendering the disc menu")
            log.section("MENU RENDER")
            let hdr = info.isHDR && capabilities.canTonemapHDR ? info.colorTransfer : nil
            do {
                req.menu = try await MenuRenderer(ffmpeg: tools.ffmpeg, hdrTransfer: hdr,
                                                  deinterlace: info.sourceIsInterlaced)
                    .render(template: template, film: req.input, content: MenuContent(
                        chapters: plan.chapters,
                        extras: MenuContent.extras(req.authoredExtras, canTonemap: capabilities.canTonemapHDR),
                        hasSubtitles: req.subtitle != nil), filmAudio: req.audio)
                log.write("Rendered \(req.menu?.pages.count ?? 0) menu pages (\(template.style.displayName))")
            } catch {
                throw fail("Menu render", error)
            }
        }
        if let menu = req.menu, settings.outputMode != .m2tsOnly {
            // Refuse a menu that can't be authored, or a layout the disc
            // image can't hold, now and not after the encode.
            do {
                try await HDMVMenuAuthor(ffmpeg: tools.ffmpeg).check(
                    menu, film: PlaylistSummary(markCount: max(plan.chapters.count, 1),
                                                subtitleStreams: req.subtitle == nil ? 0 : 1, audioStreams: 1),
                    extras: extras.count, workDir: workDir, logger: log)
                try UDFImageWriter.checkLayout(menuPages: menu.pages.count, extras: extras.count)
            } catch {
                throw fail("Menu check", error)
            }
        }

        // ---- Subtitles ----
        var subtitleTrack: BDMVAuthor.SubtitleTrack?
        if let srt = req.subtitle {
            let copy = workDir.appendingPathComponent("subtitles.srt")
            do {
                try SubtitlePrep.writeSRT(from: srt, to: copy)
            } catch {
                throw fail("Subtitle prep", error)
            }
            subtitleTrack = BDMVAuthor.SubtitleTrack(srt: copy, languageCode: req.subtitleLanguage)
        }

        let film = TitleSource(number: 0, input: req.input, info: info, standard: req.standard,
                               audio: req.audio, audioKbps: plan.audioBitrateKbps, chapters: plan.chapterTimes)
        let author = BDMVAuthor(tsMuxeR: tools.tsMuxeR)

        // ---- Encoding (0–88%), shared out by running time ----
        let runtime = (extras + [film]).map(\.info.duration).reduce(0, +)
        /// Encodes one title's picture and sound, reporting how far along
        /// it is as part of `span`.
        func encode(_ title: TitleSource, start: Double, video: EncodeStage, audio: EncodeStage) async throws -> TitleStreams {
            let span = 0.88 * title.info.duration / runtime
            let videoSpan = span * 0.80 / 0.88
            let encoder = BluRayEncoder(ffmpeg: tools.ffmpeg)
            let streams = TitleStreams(folder: workDir.appendingPathComponent("title-\(title.number)"))
            onStage(video, start)
            log.section("VIDEO ENCODE\(title.of)")
            do {
                try fm.createDirectory(at: streams.folder, withIntermediateDirectories: true)
                try await encoder.encodeVideo(
                    input: title.input, videoOut: streams.video, workDir: streams.folder,
                    bitrate: plan.videoBitrate, standard: title.standard,
                    source: title.info, capabilities: capabilities,
                    twoPass: settings.twoPass, keyframes: title.chapters, logger: log,
                    progress: { frac in onStage(video, start + frac * videoSpan) }
                )
            } catch {
                throw fail("Video encode\(title.of)", error)
            }
            onStage(audio, start + videoSpan)
            log.section("AUDIO ENCODE\(title.of)")
            do {
                try await encoder.encodeAudio(
                    input: title.input, audioOut: streams.audio, source: title.audio,
                    info: title.info, bitrateKbps: title.audioKbps, logger: log,
                    progress: { frac in onStage(audio, start + videoSpan + frac * (span - videoSpan)) }
                )
            } catch {
                throw fail("Audio encode\(title.of)", error)
            }
            return streams
        }

        // Extras go first, each one muxed before the next starts: they're
        // short, so whatever is wrong with one shows up before the hours
        // the film takes.
        var elapsed = 0.0
        for (title, extra) in zip(extras, req.authoredExtras) {
            let stage = EncodeStage.encodingExtra(title.number, of: extras.count)
            let streams = try await encode(title, start: 0.88 * elapsed / runtime, video: stage, audio: stage)
            elapsed += title.info.duration
            log.section("MUX\(title.of)")
            do {
                try await author.authorBDMV(
                    videoH264: streams.video, audioAC3: streams.audio,
                    frameRate: title.standard.frameRateValue,
                    videoWidth: title.standard.width, videoHeight: title.standard.height,
                    outputFolder: Self.muxedExtra(title.number, in: workDir), number: title.number,
                    languageCode: Self.audioLanguage(title.audio, info: title.info), logger: log)
            } catch {
                throw fail("Muxing\(title.of)", error)
            }
            try? fm.removeItem(at: streams.folder)
            onLog("  ✓ extra \(title.number) of \(extras.count): \(extra.name)")
        }

        let streams = try await encode(film, start: 0.88 * elapsed / runtime, video: .encodingVideo, audio: .encodingAudio)
        onLog("  ✓ video and audio")

        // ---- Mux (88–100%) ----
        onStage(.muxing, 0.88)
        log.section("MUX / AUTHOR")
        let lang = Self.audioLanguage(film.audio, info: film.info)
        let label = BDMVAuthor.discLabel(for: req.input.deletingPathExtension().lastPathComponent)
        var menuMap: HDMVMenuAuthor.MenuMap?

        /// The film, then the extras and the menu around it.
        func authorDisc(in disc: URL) async throws {
            try await author.authorBDMV(
                videoH264: streams.video, audioAC3: streams.audio,
                frameRate: film.standard.frameRateValue,
                videoWidth: film.standard.width, videoHeight: film.standard.height,
                outputFolder: disc, chapters: film.chapters,
                subtitle: subtitleTrack, languageCode: lang, logger: log)
            // The streams are on the disc now; free their space for the image.
            try? fm.removeItem(at: streams.folder)
            guard let menu = req.menu else { return }
            for extra in extras {
                try BDMVAuthor.moveTitle(extra.number, from: Self.muxedExtra(extra.number, in: workDir), to: disc)
            }
            onStage(.muxing, 0.94)
            log.section("DISC MENU")
            menuMap = try await HDMVMenuAuthor(ffmpeg: tools.ffmpeg)
                .author(menu, disc: disc, workDir: workDir, extras: extras.count, logger: log, onLog: onLog)
        }

        do {
            try Task.checkCancellation()
            switch settings.outputMode {
            case .m2tsOnly:
                try await author.muxSingleM2TS(
                    videoH264: streams.video, audioAC3: streams.audio,
                    frameRate: film.standard.frameRateValue,
                    videoWidth: film.standard.width, videoHeight: film.standard.height,
                    outputFile: target, chapters: film.chapters,
                    subtitle: subtitleTrack, languageCode: lang, logger: log)
            case .bdmvFolder:
                try await authorDisc(in: target)
            case .iso where req.menu != nil:
                // tsMuxeR only images what it muxed itself, so author the
                // folder here, add the menus, then write the UDF 2.50 image.
                let folder = workDir.appendingPathComponent("disc")
                try await authorDisc(in: folder)
                onStage(.muxing, 0.96)
                log.section("UDF 2.50 IMAGE")
                try await Self.writeImage(of: folder, to: target, label: label)
                log.write("Wrote \(target.lastPathComponent), label \(label)")
            case .iso:
                try await author.authorISO(
                    videoH264: streams.video, audioAC3: streams.audio,
                    frameRate: film.standard.frameRateValue,
                    videoWidth: film.standard.width, videoHeight: film.standard.height,
                    outputISO: target, chapters: film.chapters,
                    subtitle: subtitleTrack, languageCode: lang, discLabel: label,
                    logger: log)
            }
        } catch {
            throw fail("Disc authoring", error)
        }
        succeeded = true
        Self.makeReadable(target)
        if req.writesMenuMap, var map = menuMap {
            map.chapters = plan.chapterTimes
            map.extras = zip(extras, req.authoredExtras).map { title, extra in
                HDMVMenuAuthor.MenuMap.Extra(playlist: title.number, name: extra.name, duration: title.info.duration)
            }
            let mapURL = URL(fileURLWithPath: base.path + ".menu.json")
            try? map.json().write(to: mapURL)
            onLog("  menu map: \(mapURL.path)")
        }
        let size = Self.size(of: target)
        log.write("Size: \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))")
        if settings.outputMode != .m2tsOnly, size > settings.discSize.capacityBytes {
            // Rate control aims below this; only odd material gets here.
            let note = "Came out larger than \(settings.discSize.shortName) holds. Encode it again with two passes, or on a larger disc."
            log.write("WARNING: \(note)")
            onLog("  ⚠ \(note)")
        }
        log.closeWithStatus("OK")
        onLog("  ✓ wrote \(target.lastPathComponent)")
        onStage(.done, 1)
        return Output(output: target, log: logURL)
    }

    // MARK: - Checking the inputs

    /// Everything the disc is made from is where it was and still what it
    /// was, before anything is encoded.
    func checkInputs(_ req: EncodeRequest) async throws {
        try await checkSource(req.input, was: req.info, name: "“\(req.input.lastPathComponent)”",
                              fix: "Remove the disc and add the file again")
        for extra in req.authoredExtras {
            try await checkSource(extra.url, was: extra.mediaInfo, name: "The extra “\(extra.name)”",
                                  fix: "Take it off the disc and add it again")
            guard !extra.isTooShort else {
                throw PipelineError.preflight("The extra “\(extra.name)” is under a second long, too short for a disc. Take it off.")
            }
        }
        if let subtitle = req.subtitle {
            try Self.requireFile(subtitle, name: "The subtitle file")
            _ = try SubtitlePrep.read(subtitle)
        }

        guard let template = req.menuTemplate, req.menu == nil, req.settings.outputMode != .m2tsOnly else { return }
        switch template.background {
        case .filmFrame, .filmClip: break
        case .imageFile(let path): try Self.requireFile(URL(fileURLWithPath: path), name: "The menu's background picture")
        case .videoFile(let path, _): try Self.requireFile(URL(fileURLWithPath: path), name: "The menu's background video")
        }
        if let art = template.look.titleArt { try Self.requireFile(URL(fileURLWithPath: art), name: "The menu's title art") }
        if case .file(let path, _) = template.music {
            try Self.requireFile(URL(fileURLWithPath: path), name: "The menu's music")
            let tracks = try? await ProcessRunner.run(tools.ffprobe, arguments: [
                "-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", path])
            try Task.checkCancellation()
            if tracks?.stdout.isEmpty ?? true {
                throw PipelineError.preflight("There's no sound to play in the menu's music file, \(path). Choose another.")
            }
        }
    }

    private func checkSource(_ url: URL, was: MediaInfo, name: String, fix: String) async throws {
        try Self.requireFile(url, name: name)
        let now: MediaInfo
        do {
            now = try await MediaProbe(ffprobe: tools.ffprobe).probe(url)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PipelineError.preflight("\(name) can't be read any more: \(error.localizedDescription)")
        }
        guard Self.encodesTheSame(was, now) else {
            throw PipelineError.preflight("\(name) has changed since it was added. \(fix).")
        }
    }

    static func requireFile(_ url: URL, name: String) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw PipelineError.preflight("\(name) isn't at \(url.path). Put it back, or connect the drive it's on.")
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw PipelineError.preflight("\(name) can't be opened: no permission to read \(url.path).")
        }
    }

    /// A new export with the same length, format and tracks can take the old
    /// one's place. Anything else would be encoded with the wrong settings.
    static func encodesTheSame(_ was: MediaInfo, _ now: MediaInfo) -> Bool {
        guard abs(was.duration - now.duration) < 0.1 else { return false }
        var was = was
        was.duration = now.duration
        was.videoDuration = now.videoDuration
        was.chapters = now.chapters
        return was == now
    }

    // MARK: - Helpers

    static func muxedExtra(_ number: Int, in workDir: URL) -> URL {
        workDir.appendingPathComponent("extra-\(number)")
    }

    /// Bytes in a file, or in everything under a folder.
    static func size(of target: URL) -> Int64 {
        func bytes(_ url: URL) -> Int64 {
            Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        let inside = FileManager.default.enumerator(at: target, includingPropertiesForKeys: [.fileSizeKey])
        return bytes(target) + (inside?.reduce(Int64(0)) { $0 + (($1 as? URL).map(bytes) ?? 0) } ?? 0)
    }

    /// Runs the (blocking) image writer off the cooperative pool, stopping
    /// it if the job is cancelled.
    static func writeImage(of folder: URL, to iso: URL, label: String) async throws {
        let stop = CancelFlag()
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) {
                try UDFImageWriter.writeImage(of: folder, to: iso, label: label, isCancelled: { stop.isSet })
            }.value
        } onCancel: {
            stop.set()
        }
        try Task.checkCancellation()
    }

    /// Language tag for the disc's video and audio streams: the source audio
    /// track's tag when it's a real ISO 639-2 code, English otherwise.
    static func audioLanguage(_ audio: AudioSource, info: MediaInfo) -> String {
        let index: Int?
        switch audio {
        case .stream(let i): index = i
        case .discrete(let idx, _): index = idx.first
        case .silence: index = nil
        }
        guard let index, let lang = info.audioStream(index: index)?.language?.lowercased(),
              lang.count == 3, lang != "und", lang.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return "eng" }
        return lang
    }

    /// tsMuxeR creates its files owner-only (0640). Open them up to 0644 so
    /// the disc can be read from a shared drive or by another user account.
    static func makeReadable(_ target: URL) {
        let fm = FileManager.default
        var paths = [target.path]
        if let walker = fm.enumerator(atPath: target.path) {
            paths += walker.compactMap { ($0 as? String).map { (target.path as NSString).appendingPathComponent($0) } }
        }
        for path in paths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            try? fm.setAttributes([.posixPermissions: isDir.boolValue ? 0o755 : 0o644], ofItemAtPath: path)
        }
    }

    static func isWritable(_ folder: URL) -> Bool {
        let probe = folder.appendingPathComponent(".write-test-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    static func sameVolume(_ a: URL, _ b: URL) -> Bool {
        let ka = try? a.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        let kb = try? b.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier as? NSObject
        guard let ka, let kb else { return true }
        return ka.isEqual(kb)
    }

    static func freeBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    static func requireSpace(_ bytes: Int64, at url: URL, purpose: String) throws {
        guard let free = freeBytes(at: url) else { return }
        if free < bytes {
            let need = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            let have = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
            throw PipelineError.preflight("Not enough space for \(purpose): needs about \(need), \(have) free on the volume holding \(url.path).")
        }
    }
}

func formatDuration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
}

enum AppInfo {
    static var name: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "Lacquer"
    }

    static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "dev"
    }
}

/// A flag set from a cancellation handler and polled by blocking work.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
