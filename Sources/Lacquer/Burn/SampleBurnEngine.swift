import SwiftUI

/// A burner that isn't there. It stands in for macOS in the window's
/// pictures and in tests.
@MainActor
final class SampleBurnEngine: BurnEngine {
    final class Job: BurnJob {
        var state: BurnJobState = .running(BurnProgress(stage: .preparing, fraction: nil))
        var aborts = 0
        func abort() { aborts += 1 }
    }
    struct Burn { var image: DiscImage; var drive: BurnDrive.ID; var overwriting: Bool; var checking: Bool; var job: Job }

    var drives: [BurnDrive]
    var inside: DriveContents
    var claimed: BurnDrive.ID?
    var ejects = 0
    var unmounts = 0
    var refusal: Error?
    var whenUnmounting: () -> Void = {}
    var burns: [Burn] = []

    init(drives: [BurnDrive] = [BurnDrive(id: "sample", name: "PIONEER BD-RW BDR-X13U")], inside: DriveContents = .empty) {
        self.drives = drives
        self.inside = inside
    }

    nonisolated static func blank(_ kind: BurnMedia.Kind = .bdR, bytes: Int64 = 25_025_314_816) -> DriveContents {
        .disc(BurnMedia(kind: kind, isBlank: true, canBeOverwritten: true, bytes: bytes))
    }

    func contents(of drive: BurnDrive.ID) -> DriveContents { inside }
    func claimBlankDiscs(in drive: BurnDrive.ID?) { claimed = drive }
    func eject(_ drive: BurnDrive.ID) { ejects += 1 }
    func unmountDisc(in drive: BurnDrive.ID) async throws {
        unmounts += 1
        whenUnmounting()
        if let refusal { throw refusal }
    }
    func burn(_ image: DiscImage, in drive: BurnDrive.ID, overwriting: Bool, checking: Bool) throws -> BurnJob {
        if let refusal { throw refusal }
        let job = Job()
        burns.append(Burn(image: image, drive: drive, overwriting: overwriting, checking: checking, job: job))
        return job
    }
}

extension BurnModel {
    /// Puts the window in any state for a picture.
    static func sample(_ engine: SampleBurnEngine, source: SourceState = .none, phase: Phase = .idle,
                       copies: Int = 1, copiesDone: Int = 0, elapsed: TimeInterval = 0) -> BurnModel {
        let model = BurnModel(engine: { engine }, now: { Snapshot.referenceDate })
        model.showSample(source, phase, copies: copies, copiesDone: copiesDone,
                         started: Snapshot.referenceDate.addingTimeInterval(-elapsed))
        return model
    }
}

@MainActor
enum BurnSnapshots {
    static var scenes: [Snapshot.Scene] {
        let disc = BurnModel.SourceState.ready(.init(url: URL(fileURLWithPath: "/Films/Night Ferry_BluRay.iso"), kind: .image, bytes: 23_140_000_000))
        func scene(_ name: String, height: CGFloat = 470, inside: DriveContents = SampleBurnEngine.blank(), hasDrive: Bool = true,
                   source: BurnModel.SourceState? = nil, phase: BurnModel.Phase = .idle, copies: Int = 1, copiesDone: Int = 0,
                   elapsed: TimeInterval = 0) -> Snapshot.Scene {
            Snapshot.Scene(name: "burn-" + name, size: NSSize(width: 540, height: height), title: BurnWindow.title) { _ in
                let engine = SampleBurnEngine(inside: inside)
                if !hasDrive { engine.drives = [] }
                return AnyView(BurnWindow(model: .sample(engine, source: source ?? disc, phase: phase, copies: copies,
                                                         copiesDone: copiesDone, elapsed: elapsed)))
            }
        }
        let used = DriveContents.disc(BurnMedia(kind: .bdRE, isBlank: false, canBeOverwritten: true, bytes: 25_025_314_816))
        return [
            scene("empty", inside: .empty, hasDrive: false, source: BurnModel.SourceState.none),
            scene("ready"),
            scene("too-small", inside: SampleBurnEngine.blank(bytes: 22_000_000_000)),
            scene("rewritable", inside: used),
            scene("bad", source: .bad("“Teaser.dmg” isn't a disc image Lacquer can burn. Choose an .iso file or a folder that holds BDMV.")),
            scene("waiting", inside: .empty, phase: .waitingForDisc, copies: 3, copiesDone: 1),
            scene("burning", phase: .burning(BurnProgress(stage: .writing, fraction: 0.42)), copies: 3, copiesDone: 1, elapsed: 840),
            scene("stopping", phase: .stopping),
            scene("failed", inside: .empty, phase: .failed("The disc drive didn't respond properly and can't recover or retry. (0x80020022)"), copies: 3, copiesDone: 1),
            scene("done", inside: .empty, phase: .done(.init(burned: 1, matched: 1)), copiesDone: 1)
        ]
    }
}
