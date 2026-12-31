import Foundation

/// One change that would clear one of the plan's warnings, offered as a
/// button beside it.
enum PlanFix: Equatable, Identifiable {
    case useBD50
    case useSmallerAudio
    case matchMaster(VideoStandard)
    case joinMonoTracks(AudioSource)
    case addMenu
    case showExtrasButton
    case useBDMVFolder
    case reviewExtras
    case dropOfflineExtras

    var id: String { title }

    var title: String {
        switch self {
        case .useBD50: return "Use BD-50 for Every Disc"
        case .useSmallerAudio: return "Use 448 kbps for Every Disc"
        case .matchMaster(let standard): return "Use \(standard.shortName)"
        case .joinMonoTracks(let source): return source.channelCount >= 6 ? "Join the Tracks as 5.1" : "Join the Tracks as Stereo"
        case .addMenu: return "Add a Menu"
        case .showExtrasButton: return "Show the Extras Button"
        case .useBDMVFolder: return "Switch Every Disc to a BDMV Folder"
        case .reviewExtras: return "Go to Extras"
        case .dropOfflineExtras: return "Leave Off Missing Extras"
        }
    }

    var help: String {
        switch self {
        case .useBD50: return "Plans every disc in the list for a 50 GB dual-layer disc"
        case .useSmallerAudio: return "Changes the audio bitrate for every disc in the list"
        case .matchMaster: return "Changes this disc's format to the one that keeps every frame"
        case .joinMonoTracks: return "Combines the master's mono tracks into one soundtrack"
        case .addMenu: return "Starts a menu with the film's title and picture"
        case .showExtrasButton: return "Puts the Extras button back on this disc's menu"
        case .useBDMVFolder: return "Changes the output for every disc in the list"
        case .reviewExtras: return "Take some off to make room"
        case .dropOfflineExtras: return "Takes what isn't connected or can't be read off this disc for good"
        }
    }

    fileprivate var undoName: String {
        switch self {
        case .matchMaster: return "Change Format"
        case .joinMonoTracks: return "Change Audio Track"
        case .addMenu: return "Add Menu"
        case .showExtrasButton: return "Show Extras Button"
        case .useBD50: return "Change Size"
        case .useSmallerAudio: return "Change Audio Bitrate"
        case .useBDMVFolder: return "Change Output"
        case .reviewExtras: return title
        case .dropOfflineExtras: return "Remove Extras"
        }
    }

    /// The buttons to offer for one warning. Each candidate is tried on a
    /// copy, and only one that clears the warning without causing another
    /// as serious is offered, so a button never fails to help.
    static func fixes(for warning: PlanWarning, job: EncodeJob, settings: EncodeSettings,
                      capabilities: BluRayEncoder.Capabilities) -> [PlanFix] {
        guard warning.level > .info else { return [] }
        let info = job.mediaInfo
        var candidates: [PlanFix] = [
            .useBD50, .useSmallerAudio,
            .matchMaster(.suggested(forFrameRate: info.frameRate, interlaced: info.sourceIsInterlaced)),
            .joinMonoTracks(AudioStreamPicker.bestSource(for: info)),
            .useBDMVFolder, .dropOfflineExtras
        ]
        if Features.discMenus { candidates += [.addMenu, .showExtrasButton] }
        if warning.level == .blocking { candidates.append(.reviewExtras) }

        let before = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: capabilities).warnings
        return candidates.filter { fix in
            var job = job, settings = settings
            // A whole disc also misses its unplugged extras, which an M2TS
            // never had. The switch isn't to blame.
            if fix == .useBDMVFolder, settings.outputMode == .m2tsOnly { job.offlineExtras = [] }
            fix.apply(to: &job, &settings)
            let after = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: capabilities).warnings
            return !after.contains(warning)
                && !after.contains { $0.level >= warning.level && !before.contains($0) }
        }
    }

    fileprivate func apply(to job: inout EncodeJob, _ settings: inout EncodeSettings) {
        switch self {
        case .useBD50: settings.discSize = .bd50
        case .useSmallerAudio: settings.audioBitrateKbps = 448
        case .matchMaster(let standard): job.standardOverride = standard
        case .joinMonoTracks(let source): job.audioSource = source
        case .addMenu:
            if job.menu == nil { job.menu = .suggested(forFilm: job.inputURL, duration: job.mediaInfo.pictureDuration) }
        case .showExtrasButton: job.menu?.includeExtras = true
        case .useBDMVFolder: settings.outputMode = .bdmvFolder
        case .reviewExtras: job.extras = []
        case .dropOfflineExtras: job.offlineExtras = []
        }
    }
}

extension EncodeCoordinator {
    func apply(_ fix: PlanFix, to jobID: UUID) {
        if fix == .reviewExtras {
            tab = .extras
            return
        }
        var newSettings = settings
        edit(jobID, fix.undoName) { fix.apply(to: &$0, &newSettings) }
        editSettings(fix.undoName) { $0 = newSettings }
    }
}
