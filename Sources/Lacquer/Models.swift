import Foundation

// MARK: - Disc size

enum DiscSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case bd25 = "BD-25 (25 GB, single layer)"
    case bd50 = "BD-50 (50 GB, dual layer)"

    var id: String { rawValue }

    var shortName: String {
        switch self {
        case .bd25: return "BD-25"
        case .bd50: return "BD-50"
        }
    }

    /// What the disc holds, as printed on it (BD-25 is 25.0 GB).
    var capacityBytes: Int64 {
        switch self {
        case .bd25: return 25_025_314_816
        case .bd50: return 50_050_629_632
        }
    }

    /// Bytes the encode aims for: capacity less filesystem, BDMV and
    /// muxing overhead, with margin.
    var usableBytes: Int64 {
        switch self {
        case .bd25: return 23_400_000_000
        case .bd50: return 46_800_000_000
        }
    }
}

// MARK: - Video standard

enum VideoStandard: String, CaseIterable, Identifiable, Codable, Sendable {
    case p1080_2398 = "1080p / 23.976 fps"
    case p1080_24   = "1080p / 24 fps"
    case i1080_2997 = "1080i / 29.97 fps (NTSC)"
    case i1080_25   = "1080i / 25 fps (PAL)"
    case p720_5994  = "720p / 59.94 fps"
    case p720_50    = "720p / 50 fps"
    case p720_2398  = "720p / 23.976 fps"
    case p720_24    = "720p / 24 fps"

    var id: String { rawValue }

    /// Compact label for job rows ("1080i29.97").
    var shortName: String {
        switch self {
        case .p1080_2398: return "1080p23.976"
        case .p1080_24:   return "1080p24"
        case .i1080_2997: return "1080i29.97"
        case .i1080_25:   return "1080i25"
        case .p720_5994:  return "720p59.94"
        case .p720_50:    return "720p50"
        case .p720_2398:  return "720p23.976"
        case .p720_24:    return "720p24"
        }
    }

    /// Value accepted by the headless CLI's `--standard` flag.
    var cliName: String { shortName.lowercased() }

    var width: Int {
        switch self {
        case .p1080_2398, .p1080_24, .i1080_2997, .i1080_25: return 1920
        case .p720_5994, .p720_50, .p720_2398, .p720_24:     return 1280
        }
    }

    var height: Int {
        switch self {
        case .p1080_2398, .p1080_24, .i1080_2997, .i1080_25: return 1080
        case .p720_5994, .p720_50, .p720_2398, .p720_24:     return 720
        }
    }

    /// Rational form for ffmpeg's `-r`.
    var frameRate: String {
        switch self {
        case .p1080_2398, .p720_2398: return "24000/1001"
        case .p1080_24, .p720_24:     return "24/1"
        case .i1080_2997:             return "30000/1001"
        case .i1080_25:               return "25/1"
        case .p720_5994:              return "60000/1001"
        case .p720_50:                return "50/1"
        }
    }

    /// Decimal frame rate for display and tsMuxeR meta files. For the 1080i
    /// standards this is the *frame* rate (two fields per frame).
    var frameRateValue: Double {
        switch self {
        case .p1080_2398, .p720_2398: return 24000.0 / 1001.0
        case .p1080_24, .p720_24:     return 24.0
        case .i1080_2997:             return 30000.0 / 1001.0
        case .i1080_25:               return 25.0
        case .p720_5994:              return 60000.0 / 1001.0
        case .p720_50:                return 50.0
        }
    }

    /// Start time of the frame nearest to `seconds`. Chapter marks sit on
    /// frame starts so the encoder can put an IDR frame exactly there.
    func frameStart(nearest seconds: Double) -> Double {
        (seconds * frameRateValue).rounded() / frameRateValue
    }

    /// Keyint: Blu-ray limits GOP to ~1 second.
    var keyint: Int {
        switch self {
        case .p1080_2398, .p1080_24, .p720_2398, .p720_24: return 24
        case .i1080_2997: return 30
        case .i1080_25:   return 25
        case .p720_5994:  return 60
        case .p720_50:    return 50
        }
    }

    var h264Level: String {
        switch self {
        case .p1080_2398, .p1080_24, .i1080_2997, .i1080_25: return "4.1"
        case .p720_5994, .p720_50:                           return "4.1"
        case .p720_2398, .p720_24:                           return "4.0"
        }
    }

    var isInterlaced: Bool {
        self == .i1080_2997 || self == .i1080_25
    }

    /// The Blu-ray standard that carries a source's motion without dropping
    /// or repeating frames. Blu-ray has no 1080p25 or 1080p29.97, so 25p and
    /// 29.97p sources go out as 1080i flagged as progressive segmented
    /// frames, and 50p/59.94p sources are paired into fields. A phone or a
    /// screen recording averages a little off its real rate (29.7 for 30),
    /// so the nearest rate within 3% is the one meant. Rates that match
    /// nothing fall back to 1080p23.976.
    static func suggested(forFrameRate fps: Double, interlaced: Bool) -> VideoStandard {
        let rates: [(Double, VideoStandard)] = [
            (24000.0 / 1001, .p1080_2398), (24, .p1080_24), (25, .i1080_25), (50, .i1080_25),
            (30000.0 / 1001, .i1080_2997), (30, .i1080_2997), (60000.0 / 1001, .i1080_2997), (60, .i1080_2997),
        ]
        guard let nearest = rates.min(by: { abs($0.0 - fps) < abs($1.0 - fps) }),
              abs(nearest.0 - fps) / nearest.0 < nearMiss else { return .p1080_2398 }
        return nearest.1
    }

    /// How far off a rate can average and still be that rate.
    private static let nearMiss = 0.03

    /// How cleanly a source's frame rate maps onto this standard. Nil means
    /// every source frame (or field) lands on the disc once.
    func rateNote(sourceFrameRate fps: Double, sourceInterlaced: Bool) -> RateNote? {
        guard fps > 0 else { return nil }
        let target = frameRateValue
        // Candidate source cadences this standard can carry 1:1.
        var clean: [Double] = [target]
        if isInterlaced {
            // Progressive at the field rate pairs into fields.
            if !sourceInterlaced { clean.append(target * 2) }
        } else if sourceInterlaced {
            // bwdif send_field turns each field into a frame, so an
            // interlaced source at half the target rate maps 1:1.
            clean.append(target / 2)
        }
        func ratio(_ c: Double) -> Double { fps / c }
        if clean.contains(where: { abs(ratio($0) - 1) < 0.0002 }) { return nil }

        let sourceLabel = Self.formatRate(fps) + (sourceInterlaced ? "i" : " fps")
        let targetLabel = shortName
        // 1000/1001 pairs (24 vs 23.976, 30 vs 29.97, 60 vs 59.94).
        if clean.contains(where: { abs(ratio($0) - 1) < 0.0015 }) {
            let base = clean.first(where: { abs(ratio($0) - 1) < 0.0015 }) ?? target
            let secondsPerFrame = 1 / abs(fps - base)
            let verb = fps > base ? "dropped" : "repeated"
            return .minor("\(sourceLabel) source on \(targetLabel): one frame \(verb) every \(Int(secondsPerFrame.rounded())) s.")
        }
        // The frames a variable-rate recording left out are the ones repeated.
        if let base = clean.first(where: { abs(ratio($0) - 1) < Self.nearMiss }) {
            let percent = max(1, Int((abs(ratio(base) - 1) * 100).rounded()))
            return .minor("\(sourceLabel) on average, so about \(percent)% of frames are \(fps > base ? "dropped" : "repeated") to make \(targetLabel).")
        }
        let suggestion = Self.suggested(forFrameRate: fps, interlaced: sourceInterlaced)
        let hint = suggestion == self ? "" : " Use \(suggestion.shortName) instead."
        // Below 10 or above 120 fps the source is a slideshow, a variable
        // frame rate capture or a broken file; a percentage means nothing.
        if fps < 10 || fps > 120 {
            return .major("\(sourceLabel) is an unusual frame rate for a film master, so frames will be repeated or dropped to make \(targetLabel). Check the export settings.")
        }
        if fps > target {
            let dropped = (1 - target / fps) * 100
            return .major("\(sourceLabel) source on \(targetLabel) drops about \(Int(dropped.rounded()))% of frames, so motion will stutter.\(hint)")
        }
        let repeated = (target / fps - 1) * 100
        return .major("\(sourceLabel) source on \(targetLabel) repeats about \(Int(repeated.rounded()))% of frames, so motion will judder.\(hint)")
    }

    static func formatRate(_ fps: Double) -> String {
        let rounded = (fps * 1000).rounded() / 1000
        if rounded == rounded.rounded() { return String(Int(rounded)) }
        return String(format: "%.3f", rounded)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    static func fromCLIName(_ name: String) -> VideoStandard? {
        allCases.first { $0.cliName == name.lowercased() }
    }
}

enum RateNote: Equatable, Sendable {
    /// 1000/1001 mismatch: a frame dropped or repeated every ~40 seconds.
    case minor(String)
    /// Visible stutter or judder.
    case major(String)

    var message: String {
        switch self {
        case .minor(let m), .major(let m): return m
        }
    }
}

// MARK: - Output mode

enum OutputMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case bdmvFolder = "BDMV Folder (ready to burn)"
    case iso        = "ISO Disc Image (.iso)"
    case m2tsOnly   = "M2TS File Only (for Toast)"

    var id: String { rawValue }

    /// How a job row names its output: "BDMV folder", "ISO image", "M2TS file".
    var rowName: String {
        switch self {
        case .bdmvFolder: return "BDMV folder"
        case .iso:        return "ISO image"
        case .m2tsOnly:   return "M2TS file"
        }
    }

    var shortName: String {
        switch self {
        case .bdmvFolder: return "BDMV"
        case .iso:        return "ISO"
        case .m2tsOnly:   return "M2TS"
        }
    }
}

// MARK: - Chapters

enum ChaptersMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case none   = "None (auto-play only)"
    case auto5  = "Auto — every 5 min"
    case auto10 = "Auto — every 10 min"
    case custom = "Custom list"

    var id: String { rawValue }
}

struct ChaptersConfig: Equatable, Codable, Sendable {
    var mode: ChaptersMode = .auto5
    /// Used only when `mode == .custom`. Accepts comma, newline, or
    /// semicolon-separated entries in `HH:MM:SS`, `MM:SS`, or `SS` form.
    var customText: String = ""

    /// Computes chapter timestamps (seconds from start) for the given duration.
    /// Always yields 0.0 as the first entry when chapters are enabled.
    func chapterTimes(duration: Double) -> [Double] {
        switch mode {
        case .none:
            return []
        case .auto5:
            return autoChapters(interval: 300, duration: duration)
        case .auto10:
            return autoChapters(interval: 600, duration: duration)
        case .custom:
            let parsed = customText
                .split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == ";" })
                .compactMap { Self.parseTime(String($0).trimmingCharacters(in: .whitespaces)) }
                .filter { $0 >= 0 && $0 < duration }
            return ([0] + parsed).sorted().uniqued()
        }
    }

    /// The chapters those times make on a disc. A menu saved by an older
    /// version names its own scenes, so they take their names from it.
    func chapters(duration: Double, menu: MenuTemplate?) -> [DiscChapter] {
        DiscChapter.normalized(chapterTimes(duration: duration).enumerated().map { i, time in
            DiscChapter(time: time, name: menu?.legacySceneName(i) ?? "")
        }, duration: duration)
    }

    private func autoChapters(interval: Double, duration: Double) -> [Double] {
        guard duration > 0 else { return [] }
        var times: [Double] = [0]
        var t = interval
        // Don't drop a chapter right at the end (< 5s before end).
        while t < duration - 5 {
            times.append(t)
            t += interval
        }
        return times
    }

    static func parseTime(_ s: String) -> Double? {
        guard !s.isEmpty else { return nil }
        let parts = s.split(separator: ":").map(String.init)
        let value: Double?
        switch parts.count {
        case 3:
            guard let h = Double(parts[0]),
                  let m = Double(parts[1]),
                  let sec = Double(parts[2]) else { return nil }
            value = h * 3600 + m * 60 + sec
        case 2:
            guard let m = Double(parts[0]),
                  let sec = Double(parts[1]) else { return nil }
            value = m * 60 + sec
        case 1:
            value = Double(parts[0])
        default:
            value = nil
        }
        guard let value, value.isFinite else { return nil }
        return value
    }
}

private extension Array where Element: Equatable {
    func uniqued() -> [Element] {
        var result: [Element] = []
        for item in self where !result.contains(item) {
            result.append(item)
        }
        return result
    }
}

// MARK: - Settings

/// Sidebar settings. Pending jobs read these when they start, so changing a
/// setting affects every job that hasn't run yet. Per-job choices (video
/// standard override, audio source, subtitles) live on `EncodeJob`.
struct EncodeSettings: Equatable, Codable, Sendable {
    var discSize: DiscSize = .bd25
    /// Nil means pick the standard that matches each source's frame rate.
    var videoStandard: VideoStandard? = nil
    var outputMode: OutputMode = .bdmvFolder
    var audioBitrateKbps: Int = 640     // 448 or 640
    var twoPass: Bool = true
    var chapters = ChaptersConfig()
    /// Nil means write output next to each source file.
    var outputFolderPath: String? = nil

    var outputFolder: URL? {
        outputFolderPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static let defaultsKey = "encodeSettings.v1"

    static func load(from defaults: UserDefaults = .standard) -> EncodeSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(EncodeSettings.self, from: data)
        else { return EncodeSettings() }
        return decoded
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Media info

/// One audio stream as reported by ffprobe. Layout is the *semantic* tag
/// ("5.1", "7.1(side)", "stereo", "downmix") not just channel count, because
/// 8 channels can mean true 7.1 *or* 5.1 + Lt/Rt matrix stereo and they need
/// different downstream handling.
struct AudioStreamInfo: Equatable, Sendable, Identifiable {
    /// ffmpeg stream index — passed verbatim to `-map 0:N`.
    var ffmpegIndex: Int
    var codec: String
    var channels: Int
    /// Layout tag as reported by ffprobe; empty when the source didn't tag it.
    var layout: String
    var sampleRate: Int?
    var language: String?
    /// Track title metadata, if any. Helps disambiguate "5.1 program" from
    /// "Lt/Rt fold-down" when a file carries multiple tracks.
    var title: String?
    /// Seconds; compared with the video's start to keep a delayed track in sync.
    var startTime: Double = 0

    var id: Int { ffmpegIndex }

    var isMono: Bool { channels == 1 }

    /// Display string for the stream picker: "5.1 PCM, English, “Main mix”".
    var displayLabel: String {
        var parts = ["\(layout.isEmpty ? "\(channels)-channel" : layout) \(Self.codecName(codec))"]
        if let language, !language.isEmpty, language != "und" {
            parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language)
        }
        if let title, !title.isEmpty {
            parts.append("“\(title)”")
        }
        return parts.joined(separator: ", ")
    }

    static func codecName(_ codec: String) -> String {
        if codec.hasPrefix("pcm_") { return "PCM" }
        switch codec {
        case "aac": return "AAC"
        case "ac3": return "AC-3"
        case "eac3": return "E-AC-3"
        case "alac": return "ALAC"
        case "flac": return "FLAC"
        case "mp3": return "MP3"
        case "opus": return "Opus"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        default: return codec.uppercased()
        }
    }

    /// True when channel count and layout disagree in a way that suggests the
    /// real layout is ambiguous — most commonly 8 channels with no layout tag,
    /// which could be 7.1 or 5.1+Lt/Rt and a human needs to confirm.
    var isAmbiguous: Bool {
        channels >= 8 && (layout.isEmpty || layout.lowercased() == "unknown")
    }
}

/// Channel order of a set of discrete mono tracks.
enum DiscreteOrder: String, Codable, Sendable, CaseIterable {
    /// L R C LFE Ls Rs: SMPTE/ITU order, the default in Resolve, Premiere
    /// and Final Cut exports.
    case smpte
    /// L C R Ls Rs LFE: film (Pro Tools) order.
    case film

    var label: String {
        switch self {
        case .smpte: return "L R C LFE Ls Rs"
        case .film:  return "L C R Ls Rs LFE"
        }
    }
}

/// Where the disc's audio comes from.
enum AudioSource: Hashable, Codable, Sendable {
    /// One source stream, downmixed to 5.1 if it has more channels.
    case stream(Int)
    /// Several mono streams joined into one program: 2 streams make stereo,
    /// 6 make 5.1 in the given channel order.
    case discrete([Int], DiscreteOrder)
    /// No audio in the source: the disc gets a silent stereo track, since
    /// some players refuse a title without audio.
    case silence

    var channelCount: Int {
        switch self {
        case .stream: return 0  // depends on the stream
        case .discrete(let idx, _): return idx.count
        case .silence: return 2
        }
    }
}

struct AudioOption: Hashable, Identifiable, Sendable {
    var source: AudioSource
    var label: String
    var id: AudioSource { source }
}

struct MediaInfo: Equatable, Sendable {
    var duration: Double
    var width: Int
    var height: Int
    var videoCodec: String
    var frameRate: Double
    var audioStreams: [AudioStreamInfo]
    var sourceIsInterlaced: Bool
    /// ffprobe `color_transfer`, `color_primaries`, `color_space`; empty when untagged.
    var colorTransfer: String = ""
    var colorPrimaries: String = ""
    var colorSpace: String = ""
    var pixelFormat: String = ""
    /// ffmpeg index of the film's video stream (cover art is skipped).
    var videoStreamIndex: Int = 0
    /// Pixel aspect ratio; 1 for square pixels. Anamorphic DV is 32:27 or 8:9.
    var sampleAspect: Double = 1
    var videoStartTime: Double = 0
    /// Length of the picture alone, when the file says.
    var videoDuration: Double?
    /// Chapters embedded in the file (Final Cut and Compressor write them),
    /// normalized; empty when it has none.
    var chapters: [DiscChapter] = []

    /// PQ (HDR10, Dolby Vision base layer) or HLG.
    var isHDR: Bool {
        colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67"
    }

    /// The sound can run on after the last frame. Chapters and stills can't.
    var pictureDuration: Double { min(duration, videoDuration ?? duration) }

    /// HD video with no colour tag is BT.709, but ffmpeg takes it for BT.601
    /// and shifts reds and greens.
    var isUntaggedHD: Bool {
        guard colorSpace.isEmpty || colorSpace == "unknown", !isHDR else { return false }
        let isRGB = ["rgb", "bgr", "gbr", "argb", "abgr", "0rgb", "0bgr", "pal8"].contains { pixelFormat.hasPrefix($0) }
        return !isRGB && Self.isHD(width: width, height: height)
    }

    static func isHD(width: Int, height: Int) -> Bool { height >= 720 || width >= 1280 }

    /// Standard-definition matrices that need converting to BT.709.
    var usesBT601Matrix: Bool {
        ["smpte170m", "bt470bg", "bt601"].contains(colorSpace)
    }

    var firstAudioStream: AudioStreamInfo? { audioStreams.first }

    var monoStreams: [AudioStreamInfo] { audioStreams.filter(\.isMono) }

    func audioStream(index: Int) -> AudioStreamInfo? {
        audioStreams.first { $0.ffmpegIndex == index }
    }

    /// Every audio choice the job picker offers, single streams first.
    var audioOptions: [AudioOption] {
        if audioStreams.isEmpty {
            return [AudioOption(source: .silence, label: "No audio in source (silent track)")]
        }
        var options = audioStreams.map {
            AudioOption(source: .stream($0.ffmpegIndex), label: "Track \($0.ffmpegIndex), \($0.displayLabel)")
        }
        let mono = monoStreams.map(\.ffmpegIndex)
        if mono.count >= 6 {
            let six = Array(mono.prefix(6))
            for order in DiscreteOrder.allCases {
                options.append(AudioOption(
                    source: .discrete(six, order),
                    label: "Mono tracks \(Self.rangeLabel(six)) as 5.1 (\(order.label))"
                ))
            }
        }
        if mono.count >= 2 {
            let two = Array(mono.prefix(2))
            options.append(AudioOption(
                source: .discrete(two, .smpte),
                label: "Mono tracks \(Self.rangeLabel(two)) as stereo (L R)"
            ))
        }
        return options
    }

    func label(for source: AudioSource) -> String {
        audioOptions.first { $0.source == source }?.label ?? "Unknown audio"
    }

    private static func rangeLabel(_ idx: [Int]) -> String {
        guard let first = idx.first, let last = idx.last else { return "" }
        let contiguous = zip(idx, idx.dropFirst()).allSatisfy { $1 == $0 + 1 }
        return contiguous ? "\(first)–\(last)" : idx.map(String.init).joined(separator: ",")
    }
}

// MARK: - Feature flags

enum Features {
    /// Disc menus. Kept as a switch so a problem found on hardware players
    /// can turn the feature off in one place; `defaults write
    /// com.mindinmotion.lacquer disableDiscMenus -bool YES` hides it locally.
    static var discMenus: Bool {
        discMenusOverride ?? !UserDefaults.standard.bool(forKey: "disableDiscMenus")
    }
    /// Set by `--snapshot` so its renders don't depend on the local preference.
    static var discMenusOverride: Bool?
}

// MARK: - Job

enum JobStatus: String, Equatable, Sendable {
    case pending   = "Pending"
    case running   = "Running"
    case done      = "Done"
    case failed    = "Failed"
    case cancelled = "Stopped"

    var canRetry: Bool { self == .failed || self == .cancelled }
    var isEditable: Bool { self == .pending || canRetry }
}

enum EncodeStage: Equatable, Sendable {
    case idle, checking, encodingVideo, encodingAudio
    /// Counted from 1, picture and sound together.
    case encodingExtra(Int, of: Int)
    case muxing, done, failed

    /// What the disc's row says.
    var rawValue: String {
        switch self {
        case .idle: return "Idle"
        case .checking: return "Checking"
        case .encodingVideo: return "Encoding video"
        case .encodingAudio: return "Encoding audio"
        case .encodingExtra(let n, let count):
            return count == 1 ? "Encoding the extra" : "Encoding extra \(n) of \(count)"
        case .muxing: return "Authoring disc"
        case .done: return "Done"
        case .failed: return "Failed"
        }
    }
}

struct EncodeJob: Identifiable, Equatable, Sendable {
    let id: UUID
    var inputURL: URL
    var mediaInfo: MediaInfo
    /// Per-job video standard. Nil follows the sidebar setting.
    var standardOverride: VideoStandard?
    var audioSource: AudioSource
    /// Optional .srt file. When present, tsMuxeR converts it to PGS at mux
    /// time so the disc gets viewer-selectable soft subtitles.
    var subtitleURL: URL?
    /// ISO 639-2/B language code (3-letter) tagged on the PGS track. Players
    /// that filter subtitle tracks by preferred language need this to match.
    var subtitleLanguageCode: String = "eng"
    /// On-screen disc menu, or nil for a disc that plays straight away.
    var menu: MenuTemplate?
    /// This disc's own chapters. Nil follows the setting for every disc.
    var chapters: [DiscChapter]?
    /// Bonus films, reached from the menu.
    var extras: [DiscExtra] = []
    /// Extras left out because their drive isn't connected or they can't be read yet.
    var offlineExtras: [OfflineExtra] = []
    var status: JobStatus = .pending
    var stage: EncodeStage = .idle
    var progress: Double = 0
    var startedAt: Date?
    var errorMessage: String?
    /// The output kind the job was started with: what a running or finished
    /// disc really is. nil on one that can still change (waiting, failed or
    /// stopped), which follows the settings.
    var startedOutputMode: OutputMode?
    /// The video standard the job was started with, for the same reason.
    var startedStandard: VideoStandard?
    /// And the chapters.
    var startedChapters: [DiscChapter]?
    /// Set when the job finishes or fails after writing a log.
    var outputURL: URL?
    var logURL: URL?

    init(inputURL: URL, mediaInfo: MediaInfo) {
        self.id = UUID()
        self.inputURL = inputURL
        self.mediaInfo = mediaInfo
        self.audioSource = AudioStreamPicker.bestSource(for: mediaInfo)
    }

    /// Whether a disc that has started has its extras on it: only a menu
    /// can reach them, and M2TS output has room for the film alone.
    var startedWithExtras: Bool { !extras.isEmpty && menu != nil && startedOutputMode != .m2tsOnly }

    /// The chapters the disc gets: its own, or the ones the setting for
    /// every disc makes. Names from menus saved by older versions are filled in.
    func resolvedChapters(with settings: EncodeSettings) -> [DiscChapter] {
        if let startedChapters { return startedChapters }
        if let chapters { return DiscChapter.normalized(chapters, duration: mediaInfo.pictureDuration) }
        return settings.chapters.chapters(duration: mediaInfo.pictureDuration, menu: menu)
    }

    func standard(with settings: EncodeSettings) -> VideoStandard {
        startedStandard
            ?? standardOverride
            ?? settings.videoStandard
            ?? VideoStandard.suggested(forFrameRate: mediaInfo.frameRate,
                                       interlaced: mediaInfo.sourceIsInterlaced)
    }
}

// MARK: - Saved queue

/// One queue entry as written to queue.json, so the queue survives a quit
/// or a crash. Only what the person chose is saved; the media info comes
/// from probing the master again on restore.
struct SavedJob: Codable, Equatable {
    enum Status: String, Codable {
        case pending, failed, cancelled
    }

    var inputPath: String
    var standardOverride: VideoStandard?
    var audioSource: AudioSource
    var subtitlePath: String?
    var subtitleLanguageCode: String
    var menu: MenuTemplate?
    /// Both optional, so a queue saved by an older version still reads.
    var chapters: [DiscChapter]?
    var extras: [SavedExtra]?
    var status: Status
    var errorMessage: String?

    /// Nil for a finished job, which isn't saved. A running job is saved as
    /// pending, so a crash or quit mid-encode puts it back in line.
    init?(_ job: EncodeJob, interrupted: Bool = false) {
        switch job.status {
        case .done: return nil
        case .running, .pending: status = .pending
        case .failed: status = .failed
        case .cancelled: status = interrupted ? .pending : .cancelled
        }
        inputPath = job.inputURL.path
        standardOverride = job.standardOverride
        audioSource = job.audioSource
        subtitlePath = job.subtitleURL?.path
        subtitleLanguageCode = job.subtitleLanguageCode
        menu = job.menu
        chapters = job.chapters
        let all = (0...job.extras.count).flatMap { place in
            job.offlineExtras.filter { $0.place(in: job.extras) == place }.map(\.saved)
                + job.extras.dropFirst(place).prefix(1).map(SavedExtra.init)
        }
        extras = all.isEmpty ? nil : all
        errorMessage = status == .failed ? job.errorMessage : nil
    }

    /// Puts the saved choices back on a freshly probed job. A saved audio
    /// choice the new probe doesn't offer (the master was re-exported with
    /// other tracks) falls back to the best guess. A missing subtitle file is
    /// dropped, but one on a drive that isn't connected stays: the disc
    /// won't start without it. Extras need probing first, so the coordinator
    /// adds them.
    func apply(to job: inout EncodeJob, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        job.standardOverride = standardOverride
        if job.mediaInfo.audioOptions.contains(where: { $0.source == audioSource }) {
            job.audioSource = audioSource
        } else {
            job.audioSource = AudioStreamPicker.bestSource(for: job.mediaInfo)
        }
        if let url = subtitlePath.map({ URL(fileURLWithPath: $0) }),
           fileExists(url.path) || EncodeCoordinator.isOnDisconnectedVolume(url) {
            job.subtitleURL = url
        }
        job.subtitleLanguageCode = subtitleLanguageCode
        job.menu = menu
        // Kept even if the new cut is shorter: chapters past its end are left out when the disc is planned.
        job.chapters = chapters
        switch status {
        case .pending: job.status = .pending
        case .failed:
            job.status = .failed
            job.stage = .failed
            job.errorMessage = errorMessage ?? "This disc failed last time. Retry to run it again."
        case .cancelled: job.status = .cancelled
        }
    }
}
