@preconcurrency import DiscRecording
import DiskArbitration
import Foundation

/// Burns with macOS's own disc recording, the system the Finder uses. It
/// drives any burner macOS supports.
@MainActor
final class AppleBurnEngine: BurnEngine {
    private var claimed: DRDevice?

    private var devices: [DRDevice] { (DRDevice.devices() as? [DRDevice]) ?? [] }

    private func device(_ id: BurnDrive.ID) -> DRDevice? {
        devices.first { $0.ioRegistryEntryPath() == id && $0.isValid() }
    }

    var drives: [BurnDrive] {
        devices.compactMap { device in
            guard device.isValid(), let id = device.ioRegistryEntryPath() else { return nil }
            let can = device.info()?[DRDeviceWriteCapabilitiesKey] as? [AnyHashable: Any] ?? [:]
            return BurnDrive(id: id, name: Self.tidy(device.displayName()),
                             writesBDR: can.flag(DRDeviceCanWriteBDRKey), writesBDRE: can.flag(DRDeviceCanWriteBDREKey))
        }
    }

    /// Drives pad their names with spaces.
    nonisolated static func tidy(_ name: String?) -> String {
        let words = (name ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? "Disc burner" : words
    }

    func contents(of drive: BurnDrive.ID) -> DriveContents {
        guard let status = device(drive)?.status() else { return .empty }
        return Self.contents(status)
    }

    nonisolated static func contents(_ status: [AnyHashable: Any]) -> DriveContents {
        switch status[DRDeviceMediaStateKey] as? String {
        case DRDeviceMediaStateInTransition: return .busy
        case DRDeviceMediaStateMediaPresent: break
        default: return .empty
        }
        guard let info = status[DRDeviceMediaInfoKey] as? [AnyHashable: Any] else { return .busy }
        let kind: BurnMedia.Kind
        switch info[DRDeviceMediaTypeKey] as? String {
        case DRDeviceMediaTypeBDR: kind = .bdR
        case DRDeviceMediaTypeBDRE: kind = .bdRE
        default: kind = .other
        }
        let isBlank = info.flag(DRDeviceMediaIsBlankKey)
        // Free space is what's left after the last session; the whole disc
        // is there for one that's blank or gets written over.
        let blocks = max((info[DRDeviceMediaBlocksOverwritableKey] as? NSNumber)?.int64Value ?? 0,
                         isBlank ? (info[DRDeviceMediaBlocksFreeKey] as? NSNumber)?.int64Value ?? 0 : 0)
        return .disc(BurnMedia(kind: kind, isBlank: isBlank, canBeOverwritten: info.flag(DRDeviceMediaIsOverwritableKey),
                               bytes: blocks * Int64(DiscImage.sectorSize)))
    }

    func claimBlankDiscs(in drive: BurnDrive.ID?) {
        let next = drive.flatMap(device)
        guard next?.ioRegistryEntryPath() != claimed?.ioRegistryEntryPath() else { return }
        claimed?.releaseMediaReservation()
        next?.acquireMediaReservation()
        claimed = next
    }

    func eject(_ drive: BurnDrive.ID) {
        guard let device = device(drive) else { return }
        // Unmounting and spinning down can take several seconds.
        DispatchQueue.global(qos: .userInitiated).async {
            if !device.ejectMedia() { _ = device.openTray() }
        }
    }

    func unmountDisc(in drive: BurnDrive.ID) async throws {
        guard let info = device(drive)?.status()?[DRDeviceMediaInfoKey] as? [AnyHashable: Any],
              let name = info[DRDeviceMediaBSDNameKey] as? String,
              let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name) else { return }
        DASessionSetDispatchQueue(session, .main)
        defer { DASessionSetDispatchQueue(session, nil) }
        final class Answer { let resume: (DAReturn?) -> Void; init(_ r: @escaping (DAReturn?) -> Void) { resume = r } }
        let refusal: DAReturn? = await withCheckedContinuation { continuation in
            let answer = Unmanaged.passRetained(Answer { continuation.resume(returning: $0) })
            DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { _, dissenter, context in
                let answer = Unmanaged<Answer>.fromOpaque(context!).takeRetainedValue()
                answer.resume(dissenter.map(DADissenterGetStatus))
            }, answer.toOpaque())
        }
        guard let refusal, refusal != DAReturn(kDAReturnNotMounted) else { return }
        throw BurnError("The disc is in use by another app. Close any files open from it, then try again.")
    }

    func burn(_ image: DiscImage, in drive: BurnDrive.ID, overwriting: Bool, checking: Bool) throws -> BurnJob {
        guard let device = device(drive) else { throw BurnError("The burner isn't connected any more.") }
        let producer = ImageTrackProducer(image: image)
        guard let track = producer.makeTrack(checking: checking), let burn = DRBurn(for: device) else {
            throw BurnError("macOS couldn't set up the burn.")
        }
        burn.setProperties([
            // Closes the disc, which players want.
            DRBurnAppendableKey: false,
            DRBurnOverwriteDiscKey: overwriting,
            DRBurnVerifyDiscKey: checking,
            DRBurnCompletionActionKey: DRBurnCompletionActionEject,
            // Left in, so a disc that never started can be tried again.
            DRBurnFailureActionKey: DRBurnFailureActionNone
        ] as [String: Any])
        burn.writeLayout(track)
        return AppleBurnJob(burn: burn, device: device, track: track, producer: producer, checking: checking)
    }
}

@MainActor
private final class AppleBurnJob: BurnJob {
    private let burn: DRBurn
    private let device: DRDevice
    /// Nothing promises to keep these alive for the length of a burn.
    private let track: DRTrack
    private let producer: ImageTrackProducer
    private let checking: Bool
    private static var unfinished: [AppleBurnJob] = []

    init(burn: DRBurn, device: DRDevice, track: DRTrack, producer: ImageTrackProducer, checking: Bool) {
        self.burn = burn
        self.device = device
        self.track = track
        self.producer = producer
        self.checking = checking
    }

    var state: BurnJobState {
        let state = AppleBurnEngine.state(burn.status() ?? [:], problem: producer.foundDifference ? AppleBurnEngine.mismatch : producer.problem,
                                          checked: checking && producer.wasChecked)
        if case .running = state, !device.isValid() {
            // macOS hasn't said it's finished, so it may still call.
            Self.unfinished.append(self)
            return .failed("The burner was disconnected.")
        }
        return state
    }

    func abort() { burn.abort() }
}

extension AppleBurnEngine {
    nonisolated static func state(_ status: [AnyHashable: Any], problem: String?, checked: Bool) -> BurnJobState {
        let fraction = (status[DRStatusPercentCompleteKey] as? NSNumber)?.doubleValue
        func running(_ stage: BurnProgress.Stage) -> BurnJobState {
            .running(BurnProgress(stage: stage, fraction: fraction.flatMap { (0...1).contains($0) ? $0 : nil }))
        }
        switch status[DRStatusStateKey] as? String {
        // Done or not, a disc that read back wrong is a bad one.
        case DRStatusStateDone: return problem == mismatch ? .failed(mismatch) : .done(checked: checked)
        case DRStatusStateFailed: return .failed(problem ?? reason(status[DRErrorStatusKey] as? [AnyHashable: Any] ?? [:]))
        case DRStatusStateErasing: return running(.erasing)
        // Opening the disc for writing already changes it.
        case DRStatusStateSessionOpen, DRStatusStateTrackOpen, DRStatusStateTrackWrite: return running(.writing)
        case DRStatusStateTrackClose, DRStatusStateSessionClose, DRStatusStateFinishing: return running(.finishing)
        case DRStatusStateVerifying: return running(.checking)
        default: return running(.preparing)
        }
    }

    nonisolated static let mismatch = "The disc doesn't match the image when it's read back. Don't use it. Try another disc, or a different brand."

    /// macOS's own words for what went wrong, with its number so a report
    /// can be looked up.
    nonisolated static func reason(_ error: [AnyHashable: Any]) -> String {
        let code = (error[DRErrorStatusErrorKey] as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) }
        if code == 0x8002_0063 {
            return mismatch
        }
        var words = [error[DRErrorStatusErrorStringKey], error[DRErrorStatusErrorInfoStringKey]]
            .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if words.count == 2, words[0] == words[1] { words.removeLast() }
        let text = words.isEmpty ? "macOS stopped the burn without saying why." : words.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
        return text + (code.map { String(format: " (0x%08X)", $0) } ?? "")
    }
}

private extension Dictionary where Key == AnyHashable, Value == Any {
    func flag(_ key: String) -> Bool { (self[key] as? NSNumber)?.boolValue ?? false }
}
