import Foundation
import SwiftUI

/// What the Burn a Disc window shows and does: one disc image or Blu-ray
/// folder, one burner, any number of copies.
@MainActor
final class BurnModel: ObservableObject {
    struct Source: Equatable {
        enum Kind: Equatable { case image, folder }
        let url: URL
        let kind: Kind
        /// Exact for an image. A folder's files, which come out a little
        /// larger as an image.
        let bytes: Int64
        var isUDF = true
    }

    enum SourceState: Equatable {
        case none
        case checking(URL)
        case ready(Source)
        case bad(String)
    }

    enum Phase: Equatable {
        case idle
        /// Reading the source, and turning a folder into an image.
        case preparing
        /// Burning starts by itself when a disc that will do goes in.
        case waitingForDisc
        case burning(BurnProgress)
        case stopping
        case stopped(StopPoint)
        case failed(String)
        case done(Tally)
    }

    /// What came of the discs in a finished burn.
    struct Tally: Equatable {
        var burned = 0
        /// Read back to the end, and the same as the image.
        var matched = 0
        /// Meant to be read back, but macOS didn't.
        var unconfirmed = 0
    }

    /// What a stopped burn leaves in the burner.
    enum StopPoint: Equatable {
        case beforeWriting
        /// A BD-R can't be used again.
        case whileWriting
        /// The disc is complete, only not read back to the end.
        case whileChecking
    }

    @Published private(set) var source: SourceState = .none
    @Published private(set) var drives: [BurnDrive] = []
    @Published private(set) var contents: DriveContents = .empty {
        didSet { if case .disc = oldValue, contents != oldValue { discNumber += 1 } }
    }
    @Published var driveID: BurnDrive.ID? { didSet { if driveID != oldValue { driveChanged() } } }
    @Published var copies = 1
    @Published var checksDiscs = true
    @Published private(set) var tally = Tally()
    var copiesDone: Int { tally.burned }
    /// Goes up when the disc in the burner leaves or changes, so a yes to
    /// erasing one disc never counts for another.
    @Published private(set) var discNumber = 0
    @Published private(set) var phase: Phase = .idle { didSet { phaseChanged(from: oldValue) } }
    /// How much of a folder's image is written.
    @Published private(set) var imageFraction: Double?

    private let makeEngine: () -> BurnEngine
    /// Made when the window first opens; finding burners wakes the system's
    /// disc services.
    private lazy var engine = makeEngine()
    private let now: () -> Date
    private var timer: Timer?
    private var isWindowOpen = false
    private var sourceCheck = UUID()
    private var preparation: Task<Void, Never>?
    private var image: DiscImage?
    private var job: BurnJob?
    private var isStarting = false
    private var stopRequested = false
    private var stopPoint = StopPoint.beforeWriting
    /// The `discNumber` the person said can be erased.
    private var erasableDisc: Int?
    private var mayErase: Bool { erasableDisc == discNumber }
    private var ticksSinceAbort = 0
    /// The disc in the burner is one that was just burned or just failed.
    @Published private(set) var isUsedDisc = false
    private var stageStarted = Date()
    private var stageStartFraction = 0.0
    /// A picture holds still.
    private var isSample = false
    private var activity: NSObjectProtocol?
    /// Holds a folder's image while it's burned.
    private(set) var temporaryFolder: URL?

    init(engine: (() -> BurnEngine)? = nil, now: @escaping () -> Date = Date.init) {
        makeEngine = engine ?? { AppleBurnEngine() }
        self.now = now
    }

    // MARK: - What the window asks

    var drive: BurnDrive? { drives.first { $0.id == driveID } }

    var readySource: Source? {
        if case .ready(let source) = source { return source }
        return nil
    }

    /// The disc in the burner against what there is to burn. Nil with no disc
    /// or nothing chosen.
    var verdict: DiscVerdict? {
        guard let drive, let source = readySource, case .disc(let media) = contents else { return nil }
        return .of(media, in: drive, for: image?.bytes ?? source.bytes)
    }

    var isBusy: Bool {
        switch phase {
        case .preparing, .waitingForDisc, .burning, .stopping: return true
        case .idle, .stopped, .failed, .done: return false
        }
    }

    /// Whether stopping now would cost a disc.
    var isWritingDisc: Bool {
        if isStarting { return true }
        switch phase {
        case .burning, .stopping: return true
        default: return false
        }
    }

    var canBurn: Bool {
        guard !isBusy, readySource != nil, let drive, drive.writesBluRay else { return false }
        if case .unusable = verdict { return false }
        return true
    }

    /// The disc's data is on it and only the check is left.
    var isChecking: Bool {
        if case .burning(let progress) = phase { return progress.stage == .checking }
        return false
    }

    /// Nil until the speed can be judged.
    var remaining: TimeInterval? {
        guard case .burning(let progress) = phase, let fraction = progress.fraction, fraction < 1 else { return nil }
        // macOS may count each stage from zero or carry on from the last.
        let covered = fraction - stageStartFraction
        let elapsed = now().timeIntervalSince(stageStarted)
        guard elapsed >= 15, covered >= 0.03 else { return nil }
        return elapsed * (1 - fraction) / covered
    }

    // MARK: - Choosing

    /// An .iso file, a folder that holds BDMV, or the BDMV folder itself.
    func choose(_ url: URL) {
        guard !isBusy else { return }
        dropImage()
        tally = Tally()
        phase = .idle
        source = .checking(url)
        let check = UUID()
        sourceCheck = check
        Task {
            let result = await Task.detached { Result { try Self.read(url) } }.value
            guard sourceCheck == check else { return }
            switch result {
            case .success(let found): source = .ready(found)
            case .failure(let error): source = .bad(error.localizedDescription)
            }
        }
    }

    nonisolated static func read(_ url: URL) throws -> Source {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
            throw BurnError("“\(url.lastPathComponent)” isn't there any more.")
        }
        guard isFolder.boolValue else {
            let image = try DiscImage.check(url)
            return Source(url: url, kind: .image, bytes: image.bytes, isUDF: image.isUDF)
        }
        let disc = url.lastPathComponent.uppercased() == "BDMV" ? url.deletingLastPathComponent() : url
        guard FileManager.default.fileExists(atPath: disc.appendingPathComponent("BDMV/index.bdmv").path) else {
            throw BurnError("“\(url.lastPathComponent)” isn't a Blu-ray folder. Choose the folder that holds BDMV, or an .iso file.")
        }
        return Source(url: disc, kind: .folder, bytes: size(of: disc))
    }

    nonisolated static func size(of folder: URL) -> Int64 {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    // MARK: - Burning

    /// `erasing` is the `discNumber` the person agreed to erase.
    func start(erasing: Int? = nil) {
        guard canBurn, let source = readySource else { return }
        // Trying again after a failure picks up at the copy that failed.
        switch phase {
        case .failed, .stopped: if copiesDone >= copies { tally = Tally() }
        default: tally = Tally()
        }
        erasableDisc = erasing
        // Pressing the button is a yes to the disc that's in there.
        isUsedDisc = false
        stopRequested = false
        stopPoint = .beforeWriting
        imageFraction = nil
        phase = .preparing
        Notifier.requestAuthorizationIfNeeded()
        preparation = Task {
            do {
                image = try await prepareImage(source)
                try Task.checkCancellation()
                phase = .waitingForDisc
                tick()
            } catch {
                dropImage()
                phase = stopRequested ? .stopped(.beforeWriting) : .failed(error.localizedDescription)
            }
        }
    }

    private func prepareImage(_ source: Source) async throws -> DiscImage {
        if source.kind == .folder, let image, temporaryFolder != nil,
           let still = try? DiscImage.check(image.url), still == image { return image }
        guard source.kind == .folder else {
            return try await Task.detached { try DiscImage.check(source.url) }.value
        }
        dropImage()
        let folder = try Self.makeTemporaryFolder(for: source)
        temporaryFolder = folder
        let cancelled = Locked(false)
        let file = folder.appendingPathComponent(source.url.lastPathComponent + ".iso")
        return try await withTaskCancellationHandler {
            try await Task.detached {
                try UDFImageWriter.writeImage(of: source.url, to: file,
                                              label: BDMVAuthor.discLabel(for: source.url.lastPathComponent),
                                              isCancelled: { cancelled.current })
                return try DiscImage.check(file)
            }.value
        } onCancel: { _ = cancelled.swap(true) }
    }

    /// Beside the folder, where discs are made and there's usually room, or
    /// with the system's temporary files. The name says what it is, in case
    /// a crash leaves it behind.
    nonisolated static func makeTemporaryFolder(for source: Source) throws -> URL {
        let needed = source.bytes + source.bytes / 100 + 64_000_000
        let name = "\(source.url.lastPathComponent) (temporary, for burning) \(UUID().uuidString.prefix(4))"
        let beside = source.url.deletingLastPathComponent()
        for place in [beside, FileManager.default.temporaryDirectory] {
            guard (try? EncodePipeline.requireSpace(needed, at: place, purpose: "")) != nil else { continue }
            let folder = place.appendingPathComponent(name, isDirectory: true)
            if (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)) != nil { return folder }
        }
        try EncodePipeline.requireSpace(needed, at: beside, purpose: "the disc image that gets burned")
        throw BurnError("Lacquer makes a temporary disc image before it burns a folder, and couldn't make one next to “\(source.url.lastPathComponent)”.")
    }

    /// Stops whatever is going on. The drive can take a while to let go.
    func stop() {
        guard isBusy, !stopRequested else { return }
        stopRequested = true
        switch phase {
        case .preparing:
            preparation?.cancel()
            phase = .stopping
        case .waitingForDisc where !isStarting:
            phase = .stopped(.beforeWriting)
            dropImage()
        default:
            job?.abort()
            ticksSinceAbort = 0
            phase = .stopping
        }
    }

    func eject() {
        guard let driveID, !isWritingDisc else { return }
        contents = .busy
        engine.eject(driveID)
    }

    // MARK: - Watching

    func windowOpened() {
        isWindowOpen = true
        tick()
        updateTimer()
    }

    /// A burn carries on without its window.
    func windowClosed() {
        isWindowOpen = false
        tick()
        letGoIfUnused()
        updateTimer()
    }

    private func letGoIfUnused() {
        guard !isWindowOpen, !isBusy else { return }
        dropImage()
        engine.claimBlankDiscs(in: nil)
    }

    private func updateTimer() {
        guard isWindowOpen || isBusy else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // `.common`, so a burn is followed while a menu or question is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Twice a second while the window is open or a burn is under way.
    func tick() {
        if let job { follow(job); return }
        guard !isStarting else { return }

        let found = engine.drives
        if found != drives { drives = found }
        // Never on to another burner partway: the person chose this one.
        if drive == nil, !isBusy {
            driveID = (found.first(where: \.writesBluRay) ?? found.first)?.id
        }
        let inside = driveID.map(engine.contents(of:)) ?? .empty
        if inside != contents { contents = inside }
        if inside == .empty { isUsedDisc = false }
        if phase == .waitingForDisc, drive == nil, driveID != nil {
            phase = .failed("The burner was disconnected.")
            return
        }
        engine.claimBlankDiscs(in: isWindowOpen || isBusy ? driveID : nil)
        if phase == .preparing, let temporaryFolder, let bytes = readySource?.bytes, bytes > 0 {
            imageFraction = min(1, Double(Self.size(of: temporaryFolder)) / Double(bytes))
        }
        if phase == .waitingForDisc, !isUsedDisc, !isSample {
            switch verdict {
            case .ready: burnDisc(overwriting: false)
            case .needsErasing where mayErase: burnDisc(overwriting: true)
            default: break
            }
        }
        // With the window closed, nobody expects a disc put in later to be
        // written, unless they asked for more copies.
        if phase == .waitingForDisc, !isWindowOpen, copiesDone == 0, contents != .busy { stop() }
    }

    /// The disc in the burner has something on it, and waiting for another
    /// isn't the only way on.
    var canEraseWhileWaiting: Bool { phase == .waitingForDisc && verdict == .needsErasing && !isUsedDisc && !isStarting }

    func eraseDiscAndBurn(_ disc: Int) {
        guard canEraseWhileWaiting, disc == discNumber else { return }
        erasableDisc = disc
        tick()
    }

    private func driveChanged() {
        discNumber += 1
        isUsedDisc = false
        contents = driveID.map(engine.contents(of:)) ?? .empty
    }

    private func burnDisc(overwriting: Bool) {
        guard let image, let driveID else { return }
        isStarting = true
        erasableDisc = nil
        stopPoint = .beforeWriting
        stageStarted = now()
        stageStartFraction = 0
        let agreed = contents
        phase = .burning(BurnProgress(stage: .preparing, fraction: nil))
        Task {
            defer { isStarting = false }
            do {
                if overwriting { try await engine.unmountDisc(in: driveID) }
                guard !stopRequested else {
                    dropImage()
                    phase = .stopped(.beforeWriting)
                    return
                }
                guard engine.contents(of: driveID) == agreed else {
                    throw BurnError("The disc in the burner changed. Try again.")
                }
                job = try engine.burn(image, in: driveID, overwriting: overwriting, checking: checksDiscs)
            } catch {
                finish(failure: error.localizedDescription)
            }
        }
    }

    private func follow(_ job: BurnJob) {
        switch job.state {
        case .running(let progress):
            switch progress.stage {
            case .preparing: break
            case .erasing, .writing, .finishing: stopPoint = .whileWriting
            case .checking: stopPoint = .whileChecking
            }
            guard phase != .stopping else {
                // An abort before the burn has properly begun does nothing,
                // so ask again until the drive lets go.
                ticksSinceAbort += 1
                if ticksSinceAbort % 6 == 0 { job.abort() }
                return
            }
            if case .burning(let before) = phase, before.stage != progress.stage {
                stageStarted = now()
                stageStartFraction = progress.fraction ?? 0
            }
            if phase != .burning(progress) { phase = .burning(progress) }
        case .done(let checked):
            self.job = nil
            isUsedDisc = true
            tally.burned += 1
            if checked { tally.matched += 1 } else if checksDiscs { tally.unconfirmed += 1 }
            if copiesDone >= copies {
                phase = .done(tally)
                dropImage()
                Notifier.burnFinished(copies: copies, name: name)
            } else if stopRequested {
                phase = .stopped(.beforeWriting)
                dropImage()
            } else {
                phase = .waitingForDisc
                Notifier.burnNeedsDisc(done: copiesDone, of: copies, name: name)
            }
        case .failed(let reason):
            finish(failure: reason)
        }
    }

    private func finish(failure reason: String) {
        job = nil
        isUsedDisc = true
        // Stopping the check doesn't make a disc that already read back wrong any better.
        if stopRequested, reason != AppleBurnEngine.mismatch {
            phase = .stopped(stopPoint)
            dropImage()
        } else {
            // A folder's image is kept for Try Again.
            phase = .failed(reason)
            Notifier.burnFailed(name: name)
        }
    }

    private var name: String { readySource?.url.deletingPathExtension().lastPathComponent ?? "" }

    private func phaseChanged(from old: Phase) {
        updateTimer()
        let working: Bool
        switch phase {
        case .preparing, .burning, .stopping: working = true
        default: working = false
        }
        if working, activity == nil {
            // Sleep partway through ruins a disc.
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Burning a Blu-ray")
        } else if !working, let held = activity {
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
        if phase != old { letGoIfUnused() }
    }

    /// For `BurnSnapshots`.
    func showSample(_ source: SourceState, _ phase: Phase, copies: Int, copiesDone: Int, started: Date) {
        tick()
        self.copies = copies
        tally = Tally(burned: copiesDone, matched: copiesDone)
        self.source = source
        stageStarted = started
        isSample = true
        self.phase = phase
    }

    // MARK: - Tidying up

    /// Deletes the temporary image, if there is one.
    func dropImage() {
        image = nil
        imageFraction = nil
        guard let folder = temporaryFolder else { return }
        temporaryFolder = nil
        try? FileManager.default.removeItem(at: folder)
    }

    /// Quit: stops, and waits for the drive and the image writer to let go.
    func stopForQuit() async {
        stop()
        while isBusy || isStarting { try? await Task.sleep(nanoseconds: 100_000_000) }
        dropImage()
    }
}
