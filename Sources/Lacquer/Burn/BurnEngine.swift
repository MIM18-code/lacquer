import Foundation

/// A disc drive connected to the Mac.
struct BurnDrive: Identifiable, Equatable {
    let id: String
    let name: String
    var writesBDR = true
    var writesBDRE = true
    var writesBluRay: Bool { writesBDR || writesBDRE }
}

/// The disc in a drive.
struct BurnMedia: Equatable {
    enum Kind: Equatable {
        case bdR, bdRE
        /// A CD, a DVD, or a pressed Blu-ray.
        case other
    }
    var kind: Kind
    var isBlank: Bool
    var canBeOverwritten = false
    /// What it holds once anything on it is gone.
    var bytes: Int64
}

enum DriveContents: Equatable {
    case empty
    /// Spinning up, or being let go.
    case busy
    case disc(BurnMedia)
}

struct BurnProgress: Equatable {
    enum Stage: Equatable { case preparing, erasing, writing, finishing, checking }
    var stage: Stage
    var fraction: Double?
}

enum BurnJobState: Equatable {
    case running(BurnProgress)
    /// `checked`: the whole disc was read back and matched.
    case done(checked: Bool)
    case failed(String)
}

/// One disc being written.
@MainActor
protocol BurnJob: AnyObject {
    var state: BurnJobState { get }
    /// Returns at once; `state` says when the drive has let go.
    func abort()
}

/// What burns the discs: macOS (`AppleBurnEngine`), or a stand-in for tests
/// and screenshots.
@MainActor
protocol BurnEngine: AnyObject {
    var drives: [BurnDrive] { get }
    func contents(of drive: BurnDrive.ID) -> DriveContents
    /// Asks for blank discs in this drive to come to Lacquer, so the Finder
    /// doesn't put up its own question. Nil gives that up.
    func claimBlankDiscs(in drive: BurnDrive.ID?)
    /// Ejects the disc, or opens an empty tray.
    func eject(_ drive: BurnDrive.ID)
    /// Takes the disc's volumes off the desktop so it can be written over.
    func unmountDisc(in drive: BurnDrive.ID) async throws
    func burn(_ image: DiscImage, in drive: BurnDrive.ID, overwriting: Bool, checking: Bool) throws -> BurnJob
}

struct BurnError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Whether a disc will do for an image of a given size.
enum DiscVerdict: Equatable {
    case ready
    /// A rewritable disc with something on it.
    case needsErasing
    case unusable(String)

    static func of(_ media: BurnMedia, in drive: BurnDrive, for bytes: Int64) -> DiscVerdict {
        switch media.kind {
        case .other:
            return .unusable("This isn't a recordable Blu-ray disc. Put in a blank BD-R or a BD-RE.")
        case .bdR where !drive.writesBDR:
            return .unusable("This burner can't write BD-R discs.")
        case .bdRE where !drive.writesBDRE:
            return .unusable("This burner can't write BD-RE discs.")
        case .bdR, .bdRE:
            break
        }
        if !media.isBlank && !(media.kind == .bdRE && media.canBeOverwritten) {
            return .unusable("This disc already has something on it and can't be erased. Put in a blank BD-R or a BD-RE.")
        }
        if media.bytes < bytes {
            return .unusable("This disc holds \(formatGB(media.bytes)) and \(formatGB(bytes)) is needed."
                             + (media.bytes < 30_000_000_000 ? " Use a 50 GB disc, or make the disc image smaller." : ""))
        }
        return media.isBlank ? .ready : .needsErasing
    }
}
