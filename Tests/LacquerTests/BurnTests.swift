import DiscRecording
import XCTest
@testable import Lacquer

@MainActor
final class BurnTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("burn-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    // MARK: - Helpers

    private func makeDisc(_ name: String = "Film_BluRay", streamBytes: Int = 300_000) throws -> URL {
        let disc = folder.appendingPathComponent(name)
        let streams = disc.appendingPathComponent("BDMV/STREAM")
        try FileManager.default.createDirectory(at: streams, withIntermediateDirectories: true)
        try Data("INDX0200".utf8).write(to: disc.appendingPathComponent("BDMV/index.bdmv"))
        try Data((0..<streamBytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }).write(to: streams.appendingPathComponent("00000.m2ts"))
        return disc
    }

    private func makeImage(_ name: String = "Film.iso") throws -> URL {
        let iso = folder.appendingPathComponent(name)
        try UDFImageWriter.writeImage(of: makeDisc(), to: iso, label: "FILM")
        return iso
    }

    private func wait(_ what: String = "", _ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), "timed out: \(what)")
    }

    private func model(_ engine: SampleBurnEngine, burning url: URL) async throws -> BurnModel {
        let model = BurnModel(engine: { engine })
        model.windowOpened()
        addTeardownBlock { @MainActor in
            engine.burns.forEach { $0.job.state = .failed("over") }
            await model.stopForQuit()
            model.windowClosed()
        }
        model.choose(url)
        try await wait("source") { model.readySource != nil }
        return model
    }

    private let used = DriveContents.disc(BurnMedia(kind: .bdRE, isBlank: false, canBeOverwritten: true, bytes: 25_025_314_816))
    private var leftovers: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.contains("temporary") }
    }

    // MARK: - The image

    func testReadsAnImageLacquerMade() throws {
        let iso = try makeImage()
        let image = try DiscImage.check(iso)
        XCTAssertTrue(image.isUDF)
        XCTAssertEqual(image.bytes, try FileManager.default.attributesOfItem(atPath: iso.path)[.size] as? Int64)
    }

    func testRefusesHalfAnImage() throws {
        let iso = try makeImage()
        let handle = try FileHandle(forWritingTo: iso)
        try handle.truncate(atOffset: UInt64(DiscImage.check(iso).bytes) * 2 / 3 / 2048 * 2048)
        try handle.close()
        XCTAssertThrowsError(try DiscImage.check(iso)) {
            guard case DiscImage.CheckError.cutShort(_, let missing)? = $0 as? DiscImage.CheckError else { return XCTFail("\($0)") }
            XCTAssertGreaterThan(missing, 0)
        }
    }

    func testRefusesADamagedImage() throws {
        let iso = try makeImage()
        let handle = try FileHandle(forWritingTo: iso)
        try handle.seek(toOffset: 256 * 2048)
        try handle.write(contentsOf: Data(count: 2048))
        try handle.close()
        XCTAssertThrowsError(try DiscImage.check(iso)) { XCTAssertEqual($0 as? DiscImage.CheckError, .damaged("“Film.iso”")) }
    }

    func testRefusesWhatIsNotAnImage() throws {
        let junk = folder.appendingPathComponent("junk.iso")
        for bytes in [0, 100, 2048 * 300, 2048 * 300 + 5] {
            try Data(repeating: 7, count: bytes).write(to: junk)
            XCTAssertThrowsError(try DiscImage.check(junk), "\(bytes) bytes")
        }
        XCTAssertThrowsError(try BurnModel.read(folder))
        XCTAssertThrowsError(try BurnModel.read(folder.appendingPathComponent("gone.iso")))
    }

    func testTakesTheDiscFolderOrTheBDMVInIt() throws {
        let disc = try makeDisc()
        let source = try BurnModel.read(disc)
        XCTAssertEqual(source.kind, .folder)
        XCTAssertEqual(source.bytes, 300_008)
        XCTAssertEqual(try BurnModel.read(disc.appendingPathComponent("BDMV")).url.path, disc.path)
    }

    // MARK: - Apple's framework

    /// The framework's own rehearsal of a burn, reading from our producer.
    func testDiscRecordingTakesTheTrack() throws {
        let image = try DiscImage.check(makeImage())
        let producer = ImageTrackProducer(image: image)
        let track = try XCTUnwrap(producer.makeTrack(checking: true))
        XCTAssertEqual(track.estimateLength(), producer.sectors)
        XCTAssertEqual((track.properties()?[DRTrackLengthKey] as? NSNumber)?.uint64Value, producer.sectors)
        XCTAssertGreaterThan(track.testProductionSpeed(forLength: UInt32(image.bytes)), 0)
        XCTAssertNil(producer.problem)
    }

    /// Read the way a burn does, in pieces, then again to check.
    func testHandsOverEverySectorExactly() throws {
        let iso = try makeImage()
        // One sector over a cluster, so the end has to be filled out.
        let handle = try FileHandle(forWritingTo: iso)
        let full = UInt64(try DiscImage.check(iso).bytes)
        try handle.truncate(atOffset: full + (2048 * 33))
        try handle.close()
        let original = try Data(contentsOf: iso)
        let producer = ImageTrackProducer(image: try DiscImage.check(iso))
        XCTAssertEqual(producer.sectors % 32, 0)

        func readAll() -> Data {
            var data = Data(), sector: UInt64 = 0
            var flags: UInt32 = 0
            let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: 27 * 2048)
            defer { buffer.deallocate() }
            while sector < producer.sectors {
                let count = min(27, producer.sectors - sector)
                memset(buffer, 0x55, 27 * 2048)
                let got = producer.produceData(for: nil, intoBuffer: buffer, length: UInt32(count * 2048), atAddress: sector, blockSize: 2048, ioFlags: &flags)
                XCTAssertEqual(got, UInt32(count * 2048))
                data.append(Data(bytes: buffer, count: Int(got)))
                sector += count
            }
            return data
        }
        XCTAssertTrue(producer.prepare(nil, for: nil, toMedia: nil))
        let written = readAll()
        XCTAssertEqual(written.prefix(original.count), original)
        XCTAssertTrue(written.dropFirst(original.count).allSatisfy { $0 == 0 })
        XCTAssertFalse(producer.wasChecked)
        XCTAssertTrue(producer.prepareTrack(forVerification: nil))
        XCTAssertEqual(readAll(), written)
        XCTAssertFalse(producer.wasChecked, "nothing has come back from the disc yet")
        var flags: UInt32 = 0
        var at = 0
        while at < written.count {
            let piece = Data(written[at..<min(at + 65_536, written.count)])
            let same = piece.withUnsafeBytes {
                producer.verifyData(for: nil, inBuffer: $0.bindMemory(to: CChar.self).baseAddress, length: UInt32(piece.count),
                                    atAddress: UInt64(at / 2048), blockSize: 2048, ioFlags: &flags)
            }
            XCTAssertTrue(same)
            at += piece.count
        }
        XCTAssertTrue(producer.wasChecked)
        XCTAssertFalse(producer.foundDifference)

        var sector = [CChar](original[(256 * 2048)..<(257 * 2048)].map { CChar(bitPattern: $0) })
        XCTAssertTrue(producer.verifyData(for: nil, inBuffer: sector, length: 2048, atAddress: 256, blockSize: 2048, ioFlags: &flags))
        sector[2000] ^= 1
        XCTAssertFalse(producer.verifyData(for: nil, inBuffer: sector, length: 2048, atAddress: 256, blockSize: 2048, ioFlags: &flags))
        XCTAssertTrue(producer.foundDifference)
        XCTAssertFalse(producer.wasChecked)
    }

    func testRefusesAnImageThatChanged() throws {
        let iso = try makeImage()
        let producer = ImageTrackProducer(image: try DiscImage.check(iso))
        let handle = try FileHandle(forWritingTo: iso)
        try handle.truncate(atOffset: 2048 * 100)
        try handle.close()
        XCTAssertFalse(producer.prepare(nil, for: nil, toMedia: nil))
        XCTAssertTrue(try XCTUnwrap(producer.problem).contains("changed"))
    }

    func testReadsWhatMacOSSaysIsInTheDrive() {
        func status(_ info: [String: Any]) -> [AnyHashable: Any] {
            [DRDeviceMediaStateKey: DRDeviceMediaStateMediaPresent as Any, DRDeviceMediaInfoKey: info]
        }
        XCTAssertEqual(AppleBurnEngine.contents([DRDeviceMediaStateKey: DRDeviceMediaStateNone as Any]), .empty)
        XCTAssertEqual(AppleBurnEngine.contents([DRDeviceMediaStateKey: DRDeviceMediaStateInTransition as Any]), .busy)
        XCTAssertEqual(AppleBurnEngine.contents(status([DRDeviceMediaTypeKey: DRDeviceMediaTypeBDR as Any, DRDeviceMediaIsBlankKey: true,
                                                        DRDeviceMediaBlocksFreeKey: 12_219_392])),
                       .disc(BurnMedia(kind: .bdR, isBlank: true, bytes: 25_025_314_816)))
        // Free space on a used rewritable disc isn't what it holds.
        XCTAssertEqual(AppleBurnEngine.contents(status([DRDeviceMediaTypeKey: DRDeviceMediaTypeBDRE as Any, DRDeviceMediaIsBlankKey: false,
                                                        DRDeviceMediaIsOverwritableKey: true, DRDeviceMediaBlocksFreeKey: 5,
                                                        DRDeviceMediaBlocksOverwritableKey: 100])),
                       .disc(BurnMedia(kind: .bdRE, isBlank: false, canBeOverwritten: true, bytes: 204_800)))
    }

    func testReadsHowTheBurnIsGoing() {
        func state(_ name: String, _ more: [String: Any] = [:], problem: String? = nil, checked: Bool = false) -> BurnJobState {
            AppleBurnEngine.state(more.merging([DRStatusStateKey: name]) { a, _ in a }, problem: problem, checked: checked)
        }
        XCTAssertEqual(state(DRStatusStateTrackWrite, [DRStatusPercentCompleteKey: 0.5]), .running(BurnProgress(stage: .writing, fraction: 0.5)))
        XCTAssertEqual(state(DRStatusStateVerifying, [DRStatusPercentCompleteKey: -1]), .running(BurnProgress(stage: .checking, fraction: nil)))
        XCTAssertEqual(AppleBurnEngine.state([:], problem: nil, checked: false), .running(BurnProgress(stage: .preparing, fraction: nil)))
        XCTAssertEqual(state(DRStatusStateDone, checked: true), .done(checked: true))
        // Whatever macOS calls it, a disc that read back wrong has failed.
        XCTAssertEqual(state(DRStatusStateDone, problem: AppleBurnEngine.mismatch), .failed(AppleBurnEngine.mismatch))
        XCTAssertEqual(state(DRStatusStateDone, problem: "“Film.iso” can't be read."), .done(checked: false))
        let error: [String: Any] = [DRErrorStatusErrorKey: Int32(bitPattern: 0x8002_0022), DRErrorStatusErrorStringKey: "The drive is stuck"]
        XCTAssertEqual(state(DRStatusStateFailed, [DRErrorStatusKey: error]), .failed("The drive is stuck. (0x80020022)"))
        XCTAssertEqual(state(DRStatusStateFailed, [DRErrorStatusKey: error], problem: "Unplugged."), .failed("Unplugged."))
        XCTAssertEqual(AppleBurnEngine.tidy("PIONEER  BD-RW   BDR-X13U  "), "PIONEER BD-RW BDR-X13U")
    }

    // MARK: - Which discs will do

    func testWhichDiscsWillDo() {
        let drive = BurnDrive(id: "d", name: "D")
        func verdict(_ contents: DriveContents, _ bytes: Int64 = 20_000_000_000, drive: BurnDrive = drive) -> DiscVerdict? {
            if case .disc(let media) = contents { return .of(media, in: drive, for: bytes) }
            return nil
        }
        func isUnusable(_ v: DiscVerdict?) -> Bool { if case .unusable? = v { return true } else { return false } }
        XCTAssertEqual(verdict(SampleBurnEngine.blank()), .ready)
        XCTAssertEqual(verdict(SampleBurnEngine.blank(), 25_025_314_816), .ready)
        XCTAssertTrue(isUnusable(verdict(SampleBurnEngine.blank(), 25_025_314_817)))
        XCTAssertEqual(verdict(used), .needsErasing)
        // A BD-R is never written over, whatever the drive claims.
        XCTAssertTrue(isUnusable(verdict(.disc(BurnMedia(kind: .bdR, isBlank: false, canBeOverwritten: true, bytes: 25_025_314_816)))))
        XCTAssertTrue(isUnusable(verdict(.disc(BurnMedia(kind: .other, isBlank: true, bytes: 25_025_314_816)))))
        XCTAssertTrue(isUnusable(verdict(used, drive: BurnDrive(id: "d", name: "D", writesBDRE: false))))
    }

    // MARK: - Burning

    func testBurnsAnImage() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeImage())
        XCTAssertEqual(engine.claimed, "sample")
        XCTAssertTrue(model.canBurn)
        model.start()
        try await wait("burn") { engine.burns.count == 1 }
        XCTAssertFalse(engine.burns[0].overwriting)
        XCTAssertTrue(engine.burns[0].checking)
        XCTAssertTrue(model.isWritingDisc)
        engine.burns[0].job.state = .running(BurnProgress(stage: .writing, fraction: 0.5))
        model.tick()
        XCTAssertEqual(model.phase, .burning(BurnProgress(stage: .writing, fraction: 0.5)))
        engine.burns[0].job.state = .done(checked: true)
        model.tick()
        XCTAssertEqual(model.phase, .done(.init(burned: 1, matched: 1)))
        // What's set for the next burn doesn't change what this one was.
        model.copies = 5
        XCTAssertEqual(model.phase, .done(.init(burned: 1, matched: 1)))
        XCTAssertFalse(model.isWritingDisc)
    }

    func testSaysWhenTheDiscWasNotReadBack() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeImage())
        model.start()
        try await wait { engine.burns.count == 1 }
        engine.burns[0].job.state = .done(checked: false)
        model.tick()
        XCTAssertEqual(model.phase, .done(.init(burned: 1, unconfirmed: 1)))
    }

    func testMakesAnImageOfAFolderAndCleansItUp() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeDisc())
        model.start()
        try await wait("burn") { engine.burns.count == 1 }
        XCTAssertEqual(leftovers.count, 1)
        XCTAssertTrue(engine.burns[0].image.isUDF)
        XCTAssertEqual(try DiscImage.check(engine.burns[0].image.url), engine.burns[0].image)
        // Kept for another try after a failure, and not made again.
        engine.burns[0].job.state = .failed("Broken.")
        model.tick()
        XCTAssertEqual(model.phase, .failed("Broken."))
        XCTAssertEqual(leftovers.count, 1)
        model.start()
        try await wait("second burn") { engine.burns.count == 2 }
        XCTAssertEqual(engine.burns[1].image, engine.burns[0].image)
        engine.burns[1].job.state = .done(checked: true)
        model.tick()
        XCTAssertEqual(leftovers, [])
    }

    func testCopiesWaitForANewDiscEachTime() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank(.bdRE))
        let model = try await model(engine, burning: makeImage())
        model.copies = 2
        model.start()
        try await wait { engine.burns.count == 1 }
        engine.burns[0].job.state = .done(checked: true)
        model.tick()
        XCTAssertEqual(model.phase, .waitingForDisc)
        XCTAssertEqual(model.copiesDone, 1)
        // The finished disc is still in, and could be erased.
        engine.inside = used
        model.tick()
        XCTAssertFalse(model.canEraseWhileWaiting)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(engine.burns.count, 1)
        engine.inside = .empty
        model.tick()
        engine.inside = .busy
        model.tick()
        // A disc with something on it is only burned after a yes.
        engine.inside = used
        model.tick()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(engine.burns.count, 1)
        XCTAssertTrue(model.canEraseWhileWaiting)
        model.eraseDiscAndBurn(model.discNumber)
        try await wait { engine.burns.count == 2 }
        XCTAssertTrue(engine.burns[1].overwriting)
        XCTAssertEqual(engine.unmounts, 1)
        engine.burns[1].job.state = .done(checked: true)
        model.tick()
        XCTAssertEqual(model.phase, .done(.init(burned: 2, matched: 2)))
    }

    /// The yes was for the disc that was in when the question was asked.
    func testAYesToErasingIsForOneDisc() async throws {
        let engine = SampleBurnEngine(inside: used)
        let model = try await model(engine, burning: makeImage())
        XCTAssertEqual(model.verdict, .needsErasing)
        let asked = model.discNumber
        // Swapped behind the question.
        engine.inside = .busy
        model.tick()
        engine.inside = used
        model.tick()
        model.start(erasing: asked)
        try await wait { model.phase == .waitingForDisc }
        model.eraseDiscAndBurn(asked)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(engine.burns.count, 0)
        XCTAssertEqual(engine.unmounts, 0)
        model.eraseDiscAndBurn(model.discNumber)
        try await wait { engine.burns.count == 1 }
    }

    /// The last look, after the disc came off the desktop.
    func testADiscSwappedAtTheLastMomentIsLeftAlone() async throws {
        let engine = SampleBurnEngine(inside: used)
        let model = try await model(engine, burning: makeImage())
        engine.whenUnmounting = { engine.inside = SampleBurnEngine.blank() }
        model.start(erasing: model.discNumber)
        try await wait { if case .failed = model.phase { return true } else { return false } }
        XCTAssertEqual(engine.burns.count, 0)
    }

    func testStopIsRepeatedUntilTheDriveLetsGo() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeImage())
        model.start()
        try await wait { engine.burns.count == 1 }
        model.stop()
        for _ in 0..<6 { model.tick() }
        XCTAssertGreaterThanOrEqual(engine.burns[0].job.aborts, 2)
    }

    /// Another burner with a blank disc in it isn't an answer.
    func testUnpluggingTheBurnerDoesNotMoveToAnother() async throws {
        let engine = SampleBurnEngine()
        let model = try await model(engine, burning: makeImage())
        model.start()
        try await wait { model.phase == .waitingForDisc }
        engine.drives = [BurnDrive(id: "other", name: "Other")]
        engine.inside = SampleBurnEngine.blank()
        model.tick()
        XCTAssertEqual(model.phase, .failed("The burner was disconnected."))
        model.tick()
        XCTAssertEqual(model.driveID, "other")
        XCTAssertEqual(engine.burns.count, 0)
    }

    func testADiscInUseIsNotErased() async throws {
        let engine = SampleBurnEngine(inside: used)
        engine.refusal = BurnError("In use.")
        let model = try await model(engine, burning: makeImage())
        model.start(erasing: model.discNumber)
        try await wait { model.phase == .failed("In use.") }
        XCTAssertEqual(engine.burns.count, 0)
    }

    func testStoppingSaysWhatBecameOfTheDisc() async throws {
        for (stage, point) in [(BurnProgress.Stage.preparing, BurnModel.StopPoint.beforeWriting), (.writing, .whileWriting), (.checking, .whileChecking)] {
            let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
            let model = try await model(engine, burning: makeImage())
            model.start()
            try await wait { engine.burns.count == 1 }
            engine.burns[0].job.state = .running(BurnProgress(stage: stage, fraction: 0.2))
            model.tick()
            model.stop()
            model.stop()
            XCTAssertEqual(engine.burns[0].job.aborts, 1)
            XCTAssertEqual(model.phase, .stopping)
            model.tick()
            XCTAssertEqual(model.phase, .stopping)
            engine.burns[0].job.state = .failed("User canceled.")
            model.tick()
            XCTAssertEqual(model.phase, .stopped(point))
        }
    }

    /// The disc was already known to be bad when Stop was pressed.
    func testStoppingTheCheckDoesNotHideABadDisc() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeImage())
        model.start()
        try await wait { engine.burns.count == 1 }
        engine.burns[0].job.state = .running(BurnProgress(stage: .checking, fraction: 0.2))
        model.tick()
        model.stop()
        engine.burns[0].job.state = .failed(AppleBurnEngine.mismatch)
        model.tick()
        XCTAssertEqual(model.phase, .failed(AppleBurnEngine.mismatch))
        XCTAssertEqual(model.tally, .init())
    }

    func testClosingTheWindow() async throws {
        let engine = SampleBurnEngine()
        let model = try await model(engine, burning: makeDisc())
        model.start()
        try await wait { model.phase == .waitingForDisc }
        model.windowClosed()
        // A disc put in later isn't written.
        XCTAssertEqual(model.phase, .stopped(.beforeWriting))
        XCTAssertNil(engine.claimed)
        XCTAssertEqual(leftovers, [])

        // A burn goes on.
        model.windowOpened()
        engine.inside = SampleBurnEngine.blank()
        model.tick()
        model.start()
        try await wait { engine.burns.count == 1 }
        model.windowClosed()
        XCTAssertTrue(model.isWritingDisc)
        XCTAssertEqual(leftovers.count, 1)
        engine.burns[0].job.state = .done(checked: true)
        model.tick()
        XCTAssertEqual(model.phase, .done(.init(burned: 1, matched: 1)))
        XCTAssertNil(engine.claimed)
        XCTAssertEqual(leftovers, [])
    }

    func testQuittingWaitsForTheDrive() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeDisc())
        model.start()
        try await wait { engine.burns.count == 1 }
        let quit = Locked(false)
        Task { await model.stopForQuit(); _ = quit.swap(true) }
        try await wait { engine.burns[0].job.aborts == 1 }
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(quit.current)
        engine.burns[0].job.state = .failed("User canceled.")
        try await wait { quit.current }
        XCTAssertEqual(leftovers, [])
    }

    func testNoBurner() async throws {
        let engine = SampleBurnEngine(drives: [])
        let model = try await model(engine, burning: makeImage())
        XCTAssertFalse(model.canBurn)
        engine.drives = [BurnDrive(id: "dvd", name: "SuperDrive", writesBDR: false, writesBDRE: false), BurnDrive(id: "bd", name: "BD")]
        model.tick()
        XCTAssertEqual(model.driveID, "bd")
        XCTAssertTrue(model.canBurn)
        model.driveID = "dvd"
        XCTAssertFalse(model.canBurn)
    }

    func testTheWindowBurns() async throws {
        let engine = SampleBurnEngine(inside: SampleBurnEngine.blank())
        let model = try await model(engine, burning: makeImage())
        let window = OffscreenWindow(BurnWindow(model: model), size: NSSize(width: 540, height: 440))
        defer { window.close() }
        // The Burn button, in the bottom right corner.
        let size = try XCTUnwrap(window.contentView).fittingSize
        window.setContentSize(size)
        window.spin()
        window.click(size.width - 50, size.height - 33, held: 0.3)
        try await wait("the button burns") { engine.burns.count == 1 }
    }
}
