import CoreGraphics
import XCTest
@testable import Lacquer

// MARK: - A player's view of a menu clip

/// Reads a menu clip the way a player's demultiplexer does and models its
/// buffers (the T-STD of ISO/IEC 13818-1, with Blu-ray's limits), sharing no
/// code with the muxer. `problems` is empty for a clip that plays without
/// starving or overfilling the decoder.
private struct ClipModel {
    struct Unit {
        var pid: Int
        var firstPacket: Int
        var lastPacket: Int
        /// 27 MHz arrival of its first and last packets.
        var starts: Int64
        var arrives: Int64
        var pts: Int64
        var dts: Int64
        var payload: [UInt8]
    }

    var problems: [String] = []
    var units: [Int: [Unit]] = [:]
    var packets = 0
    /// Most bits the video buffer held.
    var videoPeakBits = 0
    /// Most bits that arrived in any second.
    var busiestSecond = 0

    /// Largest coded picture buffer Blu-ray allows at 1080p.
    static let videoBufferBits = 30_000_000
    static let videoPID = 0x1011, audioPID = 0x1100, menuPID = 0x1400
    /// How fast each decoder empties its 512-byte transport buffer. Video's
    /// is above the disc's 48 Mbit/s, so it can't fill.
    static let drain = [audioPID: 2_000_000.0, menuPID: 16_000_000.0]

    init(_ b: [UInt8]) {
        packets = b.count / 192
        if b.count % 6144 != 0 { problems.append("not whole aligned units") }
        var clock: Int64 = -1
        var wraps: Int64 = 0
        var lastATS: Int64 = -1
        var lastPCR: Int64 = -1
        var counters: [Int: Int] = [:]
        var open: [Int: Unit] = [:]
        var transport: [Int: (bytes: Double, at: Int64)] = [:]
        var arrivals: [Int64] = []

        for n in 0..<packets {
            let p = n * 192
            let ats = (Int64(b[p]) << 24 | Int64(b[p + 1]) << 16 | Int64(b[p + 2]) << 8 | Int64(b[p + 3])) & 0x3FFF_FFFF
            if ats < lastATS { wraps += 1 << 30 }
            lastATS = ats
            let now = ats + wraps
            if clock >= 0, now - clock < 846 { problems.append("packet \(n) is faster than 48 Mbit/s") }
            clock = now
            arrivals.append(now)
            guard b[p + 4] == 0x47 else { problems.append("packet \(n) has no sync byte"); return }
            let pid = (Int(b[p + 5]) & 0x1F) << 8 | Int(b[p + 6])
            let control = b[p + 7] >> 4 & 3
            var at = p + 8
            if control & 2 != 0 {
                if b[at] > 0, b[at + 1] & 0x10 != 0 {
                    let f = b[(at + 2)..<(at + 8)].map(Int64.init)
                    let base = f[0] << 25 | f[1] << 17 | f[2] << 9 | f[3] << 1 | f[4] >> 7
                    let pcr = base * 300 + ((f[4] & 1) << 8 | f[5])
                    // The arrival clock only keeps 30 bits; the PCR gives the rest.
                    if (pcr - now) % (1 << 30) != 0 { problems.append("PCR and arrival time differ at packet \(n)") }
                    if lastPCR < 0 { wraps += pcr - now; clock = pcr; arrivals = arrivals.map { $0 + pcr - now } }
                    if lastPCR >= 0, pcr - lastPCR > 2_700_000 { problems.append("no PCR for 100 ms before packet \(n)") }
                    lastPCR = pcr
                }
                at += 1 + Int(b[at])
            }
            guard control & 1 != 0, pid != 0x1FFF else { continue }
            let expected = counters[pid].map { ($0 + 1) & 15 }
            let counter = Int(b[p + 7] & 15)
            if let expected, expected != counter { problems.append("continuity break on PID \(pid) at packet \(n)") }
            counters[pid] = counter
            guard [Self.videoPID, Self.audioPID, Self.menuPID].contains(pid) else { continue }
            let time = arrivals[n]

            if let rate = Self.drain[pid] {
                let last = transport[pid] ?? (0, time)
                let held = max(0, last.bytes - Double(time - last.at) / 27e6 * rate / 8) + 188
                if held > 512 { problems.append("transport buffer of PID \(pid) overflows at packet \(n)") }
                transport[pid] = (held, time)
            }

            if b[p + 5] & 0x40 != 0 {
                if let done = open[pid] { units[pid, default: []].append(done) }
                guard Array(b[at..<(at + 3)]) == [0, 0, 1] else { problems.append("packet \(n) starts no PES"); return }
                func stamp(_ i: Int) -> Int64 {
                    Int64(b[i] >> 1 & 7) << 30 | Int64(b[i + 1]) << 22 | Int64(b[i + 2] >> 1) << 15
                        | Int64(b[i + 3]) << 7 | Int64(b[i + 4] >> 1)
                }
                let pts = stamp(at + 9)
                let dts = b[at + 7] & 0x40 != 0 ? stamp(at + 14) : pts
                open[pid] = Unit(pid: pid, firstPacket: n, lastPacket: n, starts: time, arrives: time, pts: pts, dts: dts, payload: [])
                at += 9 + Int(b[at + 8])
            }
            open[pid]?.arrives = time
            open[pid]?.lastPacket = n
            open[pid]?.payload += b[at..<(p + 192)]
        }
        for (pid, unit) in open { units[pid, default: []].append(unit) }

        for (pid, list) in units {
            for (k, u) in list.enumerated() {
                if u.arrives > u.dts * 300 {
                    problems.append("unit \(k) of PID \(pid) arrives \((u.arrives - u.dts * 300) / 27_000) ms after its decode time")
                }
                if u.pts < u.dts { problems.append("unit \(k) of PID \(pid) is shown before it's decoded") }
                if k > 0, pid != Self.menuPID, u.dts <= list[k - 1].dts { problems.append("decode times of PID \(pid) go back at unit \(k)") }
            }
        }
        checkVideoBuffer()
        var from = 0
        for n in arrivals.indices {
            while arrivals[n] - arrivals[from] > 27_000_000 { from += 1 }
            busiestSecond = max(busiestSecond, (n - from) * 192 * 8)
        }
    }

    /// Bytes join the buffer as they arrive and leave a frame at a time at
    /// its decode time. Checked just before each frame leaves, when it's fullest.
    private mutating func checkVideoBuffer() {
        let video = units[Self.videoPID] ?? []
        var arriving = 0
        for u in video {
            // Whole frames that have started arriving: an upper bound.
            while arriving < video.count, video[arriving].starts <= u.dts * 300 { arriving += 1 }
            let held = video[..<arriving].reduce(0) { $0 + ($1.dts >= u.dts ? $1.payload.count * 8 : 0) }
            videoPeakBits = max(videoPeakBits, held)
        }
        if videoPeakBits > Self.videoBufferBits { problems.append("video buffer holds \(videoPeakBits) bits") }
    }
}

/// Reads a clip info file's EP map back, as libbluray does.
private func entryPoints(clpi b: [UInt8]) -> (packets: Int, entries: [(pts: Int64, packet: Int)]) {
    func u16(_ at: Int) -> Int { Int(b[at]) << 8 | Int(b[at + 1]) }
    func u32(_ at: Int) -> Int { u16(at) << 16 | u16(at + 2) }
    let map = u32(16) + 6
    let packed = (0..<6).reduce(0) { $0 << 8 | Int(b[map + 4 + $1]) }
    let coarseCount = packed >> 18 & 0xFFFF, fineCount = packed & 0x3FFFF
    let stream = map + u32(map + 10)
    let fine = stream + u32(stream)
    var entries: [(Int64, Int)] = []
    for c in 0..<coarseCount {
        let word = u32(stream + 4 + c * 8), packet = u32(stream + 8 + c * 8)
        let end = c + 1 < coarseCount ? u32(stream + 12 + c * 8) >> 14 : fineCount
        for f in (word >> 14)..<end {
            let e = u32(fine + f * 4)
            entries.append((Int64(word & 0x3FFE) << 19 + Int64(e >> 17 & 0x7FF) << 9, packet & ~0x1FFFF + e & 0x1FFFF))
        }
    }
    return (u32(56), entries)
}

private func clear(_ size: CGSize = MenuGeometry.size) -> CGImage {
    MenuCanvas(width: Int(size.width), height: Int(size.height), opaque: false).makeImage()
}

private func box(_ width: Int, _ height: Int, _ color: MenuColor) -> CGImage {
    let c = MenuCanvas(width: width, height: height, opaque: false)
    c.fill(c.bounds, color)
    return c.makeImage()
}

// MARK: - Muxer

final class MenuMuxTimingTests: XCTestCase {
    /// Moving video at the encoder's limits: a P-frame every third frame with
    /// B-frames between, `intra` bits in every I-frame and the rest of each
    /// second's 15 Mbit spread over the others.
    private func video(frames: Int, intra: Int) -> [M2TSMuxer.AccessUnit] {
        var stream: [UInt8] = []
        for k in 0..<frames {
            let inGOP = k % 24
            // Decode order: I, then (P, B, B) groups; the last P has one B.
            let header: UInt8 = inGOP == 0 ? 0x65 : (inGOP % 3 == 1 ? 0x41 : 0x01)
            let bits = inGOP == 0 ? intra : (15_000_000 - intra) / 23
            stream += [0, 0, 0, 1, 0x09, 0x10, 0, 0, 1, header]
            stream += [UInt8](repeating: 0xAB, count: bits / 8 - 10)
        }
        return M2TSMuxer.accessUnits(h264: Data(stream))
    }

    private func graphics() throws -> IGDisplaySet {
        try IGSEncoder.displaySet(buttons: [IGSEncoder.Button(
            rect: CGRect(x: 200, y: 200, width: 300, height: 80), normal: box(300, 80, MenuColor(0.2, 0.2, 0.2)),
            selected: box(300, 80, MenuColor(0.9, 0.2, 0.1)), activated: box(300, 80, MenuColor(1, 1, 1)),
            up: 0, down: 0, left: 0, right: 0, commands: [.jumpTitle(1)])], defaultButton: nil)
    }

    private func mux(_ units: [M2TSMuxer.AccessUnit]) throws -> (M2TSMuxer.Result, [UInt8]) {
        var ac3 = [UInt8](repeating: 0, count: 768)
        ac3[0] = 0x0B; ac3[1] = 0x77; ac3[4] = 0x14
        let sound = Int((Double(units.count) * 1001 / 24000 * 48000 / 1536).rounded(.up))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mux-\(UUID()).m2ts")
        defer { try? FileManager.default.removeItem(at: url) }
        let result = try M2TSMuxer.mux(.init(video: units, frameRate: HDMVMenuAuthor.menuFrameRate,
                                             audio: Array(repeating: ac3, count: sound), menu: try graphics()), to: url)
        return (result, [UInt8](try Data(contentsOf: url)))
    }

    func testAMinuteAtFullRateNeverStarvesTheDecoder() throws {
        // 1439 frames: 60 s, long enough to wrap the 30-bit arrival clock.
        let units = video(frames: 1439, intra: 6_000_000)
        let (result, bytes) = try mux(units)
        let model = ClipModel(bytes)
        XCTAssertEqual(model.problems, [])
        XCTAssertLessThanOrEqual(model.videoPeakBits, 15_500_000, "no more than the encoder's own buffer")
        XCTAssertLessThan(model.busiestSecond, 24_000_000)
        XCTAssertEqual(result.sourcePackets, model.packets)

        // Every frame is shown once, at 23.976, from the menu's own start.
        let shown = model.units[ClipModel.videoPID]!.map(\.pts).sorted()
        XCTAssertEqual(shown.count, 1439)
        XCTAssertEqual(shown.first, result.firstPTS)
        for (a, b) in zip(shown, shown.dropFirst()) { XCTAssertTrue((3753...3754).contains(b - a)) }
        XCTAssertTrue((3753...3754).contains(result.endPTS - shown.last!))
        XCTAssertEqual(model.units[ClipModel.videoPID]!.map(\.payload.count), units.map(\.data.count))
        // The menu appears with the first frame.
        XCTAssertEqual(model.units[ClipModel.menuPID]!.first?.pts, result.firstPTS)

        // The clip info finds every I-frame, past the EP map's 17-bit packet numbers.
        XCTAssertGreaterThan(model.packets, 1 << 17)
        let clpi = [UInt8](ClipInfoWriter.data(ClipInfo(
            sourcePacketCount: result.sourcePackets, pcrPID: TransportStreamPIDs.pcr,
            presentationStart: result.firstPTS / 2, presentationEnd: result.endPTS / 2, streams: HDMVMenuAuthor.menuStreams(),
            entryPointPID: TransportStreamPIDs.video, entryPoints: result.entryPoints)))
        let map = entryPoints(clpi: clpi)
        XCTAssertEqual(map.packets, bytes.count / 192)
        let keys = model.units[ClipModel.videoPID]!.enumerated().filter { $0.offset % 24 == 0 }.map(\.element)
        XCTAssertEqual(map.entries.map(\.packet), keys.map(\.firstPacket))
        XCTAssertEqual(map.entries.map(\.pts), keys.map { $0.pts & ~0x1FF })
        // How far into the clip a player has to read to have the whole I-frame:
        // the sound and tables sent in between count too.
        XCTAssertEqual(result.entryPoints.map(\.byteLength), keys.map { ($0.lastPacket - $0.firstPacket + 1) * 192 })
        XCTAssertTrue(keys.allSatisfy { $0.lastPacket - $0.firstPacket + 1 > ($0.payload.count + 183) / 184 + 1 }, "nothing was sent in between")
    }

    func testAnIFrameThatFillsTheEncodersBufferStillArrives() throws {
        // x264 starts its 15 Mbit buffer 90% full, so 13 Mbit is as big as a first frame gets.
        let (_, bytes) = try mux(video(frames: 96, intra: 13_000_000))
        XCTAssertEqual(ClipModel(bytes).problems, [])
    }

    func testFramesTheDiscCantDeliverAreRefusedOrCaught() throws {
        // 24 frames of 3 Mbit is 72 Mbit/s for a second: the muxer starts
        // early enough to deliver them, so the buffer overfills instead.
        let huge = (0..<24).map { M2TSMuxer.AccessUnit(data: [0, 0, 0, 1, 9, 0x10] + [UInt8](repeating: 1, count: 375_000), isKeyframe: $0 == 0) }
        let model = ClipModel(try mux(huge).1)
        XCTAssertTrue(model.problems.contains { $0.hasPrefix("video buffer holds") }, "\(model.problems)")
    }

    func testModelCatchesALateFrame() throws {
        var (_, bytes) = try mux(video(frames: 48, intra: 4_000_000))
        // Ask for the second I-frame 100 ms sooner than it was sent for.
        let packet = ClipModel(bytes).units[ClipModel.videoPID]![24].firstPacket
        let dts = packet * 192 + 8 + 14
        XCTAssertEqual(bytes[packet * 192 + 5] & 0x40, 0x40)
        let old = ClipModel(bytes).units[ClipModel.videoPID]![24].dts
        bytes.replaceSubrange(dts..<(dts + 5), with: M2TSMuxer.timestamp(old - 9000, prefix: 1))
        XCTAssertTrue(ClipModel(bytes).problems.contains { $0.contains("after its decode time") })
    }

    func testDisplayOrder() {
        func unit(_ reference: Bool) -> M2TSMuxer.AccessUnit { .init(data: [], isKeyframe: false, isReference: reference) }
        // I P B B P B P: shown I B B P B P P.
        XCTAssertEqual(M2TSMuxer.displayOrder([true, true, false, false, true, false, true].map(unit)), [0, 3, 1, 2, 5, 4, 6])
        XCTAssertEqual(M2TSMuxer.displayOrder([true, true, true].map(unit)), [0, 1, 2])
    }
}

// MARK: - Loop planning

final class MenuLoopTests: XCTestCase {
    private let step = 1001.0 / 24000

    func testLongSourceDissolvesIntoTheFramesBeforeTheStart() {
        let loop = MenuLoop(length: 480, start: 60, pictureEnd: 600, speed: 1)
        XCTAssertNil(loop.span)
        XCTAssertEqual(loop.dissolve, 24)
        XCTAssertEqual(loop.lead, 24)
        XCTAssertEqual(loop.openAt, 60 - 24 * step, accuracy: 1e-5)
    }

    func testStartNearTheEndGoesBackALoopsLength() {
        // Ten seconds left of a film, for a twenty second loop.
        let loop = MenuLoop(length: 480, start: 590, pictureEnd: 600, speed: 1)
        XCTAssertEqual(loop.span, 480, "a whole loop's worth to repeat")
        XCTAssertEqual(loop.openAt + Double(loop.lead) * step, 590, accuracy: 1e-4)
        // Past the end: the last frame, not nothing.
        let past = MenuLoop(length: 480, start: 9999, pictureEnd: 600, speed: 1)
        XCTAssertLessThan(past.openAt, 600)
        XCTAssertEqual(past.span, 480)
    }

    func testTinySources() {
        let one = MenuLoop(length: 120, start: 0, pictureEnd: step, speed: 1)
        XCTAssertEqual(one, MenuLoop(length: 120, start: .nan, pictureEnd: step, speed: 1))
        XCTAssertEqual(one.span, 1)
        XCTAssertEqual(one.dissolve, 0)
        XCTAssertEqual(MenuLoop(length: 120, start: 0, pictureEnd: 1, speed: 1).dissolve, 8)
    }
}

// MARK: - With ffmpeg

/// Everything here runs the bundled ffmpeg on small synthesised sources.
final class MenuClipTests: XCTestCase {
    private var dir: URL!
    private var tools: ExternalTools!

    override func setUpWithError() throws {
        guard let found = try? ToolLocator.locate() else { throw XCTSkip("no ffmpeg available") }
        tools = found
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("menu-motion-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func ffmpeg(_ args: [String]) async throws {
        try await ProcessRunner.run(tools.ffmpeg, arguments: ["-hide_banner", "-loglevel", "error", "-y"] + args)
    }

    private func make(_ name: String, _ args: [String]) async throws -> URL {
        let url = dir.appendingPathComponent(name)
        do { try await ffmpeg(args + [url.path]) } catch { throw XCTSkip("can't build \(name) with this ffmpeg: \(error.localizedDescription)") }
        return url
    }

    /// A film whose frame n is a flat grey of 20 + n, so a frame's brightness says which it is.
    private func counter(frames: Int, rate: String = "24000/1001") async throws -> URL {
        try await make("counter.mov", [
            "-f", "lavfi", "-i", "color=c=black:s=320x180:r=\(rate):d=30,format=yuv420p,geq=lum='20+N':cb=128:cr=128",
            "-frames:v", "\(frames)", "-c:v", "libx264", "-qp", "0", "-color_range", "tv", "-colorspace", "bt709"
        ])
    }

    private func page(_ source: URL, start: Double, placement: CGRect = MenuGeometry.frame,
                      treatment: MenuMotion.Treatment = .colour, ground: MenuColor = .black, overlay: CGImage? = nil) -> MenuPage {
        MenuPage(background: clear(), motion: MenuMotion(source: source, start: start, placement: placement, treatment: treatment,
                                                         ground: ground, overlay: overlay ?? clear()), buttons: [])
    }

    /// The clip as raw 4:2:0 at `size`, read back as each frame's middle luma.
    private func brightness(_ page: MenuPage, frames: Int) async throws -> [Int] {
        let raw = dir.appendingPathComponent("raw-\(UUID()).yuv")
        try await MenuClip(ffmpeg: tools.ffmpeg, workDir: dir).render(
            page, frames: frames, shrink: 2, name: "test", sources: MenuSourceCache(ffmpeg: tools.ffmpeg),
            output: ["-s", "32x18", "-f", "rawvideo", raw.path])
        let bytes = [UInt8](try Data(contentsOf: raw))
        let size = 32 * 18 * 3 / 2
        XCTAssertEqual(bytes.count, frames * size, "exact length")
        return stride(from: 0, to: bytes.count, by: size).map { Int(bytes[$0 + 32 * 9 + 16]) }
    }

    func testLoopOpensOnTheChosenFrameAndEndsOnTheOneBefore() async throws {
        let film = try await counter(frames: 200)
        let y = try await brightness(page(film, start: 48 * 1001 / 24000), frames: 120)
        // Frame 48 is grey 68. The loop plays on from there, then dissolves back.
        for n in 0..<96 { XCTAssertEqual(y[n], 68 + n, accuracy: 1, "frame \(n)") }
        XCTAssertEqual(y[119], 67, accuracy: 1, "the frame before the first")
        for (a, b) in zip(y[95...], y[96...]) { XCTAssertLessThanOrEqual(abs(a - b), 6, "no cut in the dissolve") }
    }

    func testLoopFromTheVeryStartHoldsTheFirstFrame() async throws {
        let y = try await brightness(page(try await counter(frames: 200), start: 0), frames: 120)
        XCTAssertEqual(y[0], 20, accuracy: 1)
        XCTAssertEqual(y[60], 80, accuracy: 1)
        XCTAssertEqual(y[119], 20, accuracy: 1)
    }

    func testShortSourceRepeatsWithoutCuts() async throws {
        // Fifty frames under a two hundred frame loop: a dissolve of 16, so a pass every 34.
        let y = try await brightness(page(try await counter(frames: 50), start: 0), frames: 200)
        for n in 0..<34 { XCTAssertEqual(y[n], 20 + n, accuracy: 1) }
        for n in [50, 60, 67] { XCTAssertEqual(y[n], 20 + n - 34, accuracy: 1, "the second pass") }
        for n in [84, 100] { XCTAssertEqual(y[n], 20 + n - 68, accuracy: 1, "the third") }
        for n in y.indices { XCTAssertLessThanOrEqual(abs(y[n] - y[(n + 1) % y.count]), 4, "cut after frame \(n)") }
    }

    func testStartNearTheEndPlaysOutThenGoesBack() async throws {
        // Thirty frames left of 200, then none, for a hundred frame loop.
        let film = try await counter(frames: 200)
        for (start, first) in [(170, 190), (400, 195)] {
            let y = try await brightness(page(film, start: Double(start) * 1001 / 24000), frames: 100)
            XCTAssertEqual(y[0], first, accuracy: 1)
            for n in y.indices { XCTAssertLessThanOrEqual(abs(y[n] - y[(n + 1) % y.count]), 8, "cut after frame \(n)") }
            XCTAssertLessThan(y.min()!, 150, "went back into the film")
        }
    }

    func testOneFrameSourceHolds() async throws {
        let y = try await brightness(page(try await counter(frames: 1), start: 3), frames: 30)
        XCTAssertEqual(Set(y).count, 1)
    }

    func testOtherFrameRates() async throws {
        // 25p keeps every frame; 29.97 drops one in five.
        let pal = try await brightness(page(try await counter(frames: 150, rate: "25"), start: 1), frames: 60)
        for n in 0..<36 { XCTAssertEqual(pal[n], 45 + n, accuracy: 1) }
        let video = try await brightness(page(try await counter(frames: 150, rate: "30000/1001"), start: 0), frames: 60)
        XCTAssertEqual(video[40], 20 + 50, accuracy: 1)
        XCTAssertTrue(zip(video[..<44], video[1..<45]).allSatisfy { (0...3).contains($1 - $0) })
    }

    func testMissingAndUnreadableFilesSaySo() async throws {
        let notes = dir.appendingPathComponent("notes.mov")
        try Data("not a film".utf8).write(to: notes)
        for (url, words) in [(dir.appendingPathComponent("gone.mov"), "isn't there any more"), (notes, "isn't a video")] {
            do {
                _ = try await brightness(page(url, start: 0), frames: 24)
                XCTFail("rendered \(url.lastPathComponent)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(words), error.localizedDescription)
                XCTAssertTrue(error.localizedDescription.contains(url.lastPathComponent))
            }
        }
    }

    // MARK: Pixels

    /// The clip's first frame in RGB against the same page drawn by the
    /// renderer's own canvas from the same picture.
    private func difference(_ page: MenuPage, _ expected: CGImage) async throws -> (mean: Double, worst: Int) {
        let raw = dir.appendingPathComponent("frame.rgb")
        let clip = MenuClip(ffmpeg: tools.ffmpeg, workDir: dir)
        let source = try await MenuSourceCache(ffmpeg: tools.ffmpeg).source(page.motion!.source)
        let picture = MenuPicture(motion: page.motion!, source: source)
        let overlay = dir.appendingPathComponent("overlay.png")
        try MenuImageIO.writePNG(page.motion!.overlay, to: overlay)
        try await clip.run(["-i", source.url.path, "-i", overlay.path, "-filter_complex",
                            "[0:v]\(picture.sourceFilters)[loop];\(picture.pageGraph(overlay: "[1:v]"))",
                            "-map", "[page]", "-frames:v", "1", "-pix_fmt", "rgba", "-f", "rawvideo", raw.path], reading: nil, name: "frame")
        let a = [UInt8](try Data(contentsOf: raw)), b = MenuImageIO.straightRGBA(expected)
        XCTAssertEqual(a.count, b.count)
        var sum = 0, worst = 0, n = 0
        for i in a.indices where i % 4 != 3 {
            let d = abs(Int(a[i]) - Int(b[i]))
            sum += d; worst = max(worst, d); n += 1
        }
        return (Double(sum) / Double(n), worst)
    }

    /// Saturated colours from black to white, as a lossless film and an image.
    private func swatches() async throws -> (film: URL, image: CGImage) {
        let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
        for y in 0..<18 { for x in 0..<32 {
            let k = Double(x) / 31, h = Double(y) / 17
            c.fill(CGRect(x: x * 60, y: y * 60, width: 60, height: 60),
                   MenuColor(k * (h < 0.7 ? 1 : 0.2), min(1, k * h * 1.4), k * abs(1 - 2 * h)))
        } }
        let image = c.makeImage()
        let png = dir.appendingPathComponent("swatches.png")
        try MenuImageIO.writePNG(image, to: png)
        let film = try await make("swatches.mov", ["-loop", "1", "-i", png.path, "-frames:v", "3", "-c:v", "libx264rgb", "-qp", "0"])
        return (film, image)
    }

    func testTintMatchesTheTypographicStyle() async throws {
        let (film, still) = try await swatches()
        let panel = CGRect(x: 700, y: 0, width: 1220, height: 1080)
        let ground = MenuColor(hex: 0x0C0C0E)
        let o = MenuCanvas(width: 1920, height: 1080, opaque: false)
        o.fill(panel, MenuColor.black.with(alpha: 0.35))
        o.linearGradient(in: panel, from: CGPoint(x: 700, y: 0), to: CGPoint(x: 1320, y: 0),
                         stops: [(0, ground), (1, ground.with(alpha: 0))])
        // A muted tint, and one that has to lose saturation to get this light and dark.
        for tint in [MenuColor(hex: 0x5A4A3F), MenuColor(hex: 0x1040E0)] {
            // The steps MenuArt.background takes for the style's main page.
            let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
            c.fill(MenuGeometry.frame, ground)
            c.fill(panel, tint)
            c.draw(still, in: panel, fit: .fill, blend: .luminosity)
            c.fill(panel, MenuColor.black.with(alpha: 0.35))
            c.linearGradient(in: panel, from: CGPoint(x: 700, y: 0), to: CGPoint(x: 1320, y: 0),
                             stops: [(0, ground), (1, ground.with(alpha: 0))])
            let d = try await difference(page(film, start: 0, placement: panel, treatment: .tinted(tint), ground: ground,
                                              overlay: o.makeImage()), c.makeImage())
            XCTAssertLessThan(d.mean, 0.8)
            XCTAssertLessThanOrEqual(d.worst, 4)
        }
    }

    func testPlacementCropsAndSitsOnTheGround() async throws {
        let (film, still) = try await swatches()
        let ground = MenuColor(hex: 0x203040)
        // A band, a tall panel, and one that hangs off the frame.
        for rect in [CGRect(x: 0, y: 84, width: 1920, height: 803), CGRect(x: 1201, y: 101, width: 501, height: 851),
                     CGRect(x: -300, y: -200, width: 1200, height: 900)] {
            let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
            c.fill(MenuGeometry.frame, ground)
            c.draw(still, in: rect, fit: .fill)
            let d = try await difference(page(film, start: 0, placement: rect, ground: ground), c.makeImage())
            XCTAssertLessThan(d.mean, 1.5, "\(rect)")
        }
    }

    // MARK: Sound

    /// RMS in dB of each quarter second of the menu's AC-3, both channels.
    private func levels(_ sound: MenuSound?, seconds: Double) async throws -> (rms: [[Double]], peak: Double) {
        let clip = MenuClip(ffmpeg: tools.ffmpeg, workDir: dir)
        let sources = MenuSourceCache(ffmpeg: tools.ffmpeg)
        var decoded: MenuClip.Sound?
        if let sound { decoded = try await clip.decode(sound, menu: [], seconds: seconds, sources: sources) }
        let frames = try await clip.ac3(decoded, seconds: seconds)
        XCTAssertEqual(frames.count, Int((seconds * 48000 / 1536).rounded(.up)))
        XCTAssertTrue(frames.allSatisfy { $0.count == 768 }, "192 kbit/s")
        let ac3 = dir.appendingPathComponent("out.ac3"), raw = dir.appendingPathComponent("out.f32")
        try Data(frames.joined()).write(to: ac3)
        try await ffmpeg(["-i", ac3.path, "-f", "f32le", raw.path])
        let data = try Data(contentsOf: raw)
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let window = 24_000
        let rms = stride(from: 0, to: samples.count - window, by: window).map { at in
            (0..<2).map { ch -> Double in
                let sum = stride(from: at + ch, to: at + window, by: 2).reduce(0.0) { $0 + Double(samples[$1]) * Double(samples[$1]) }
                return 10 * log10(max(sum / Double(window / 2), 1e-12))
            }
        }
        return (rms, Double(samples.map(abs).max() ?? 0))
    }

    private let tone = "aevalsrc=0.5*sin(2*PI*440*t):s=48000:d="   // -9 dB RMS

    func testSoundKeepsItsLevelAndFades() async throws {
        let music = try await make("music.wav", ["-f", "lavfi", "-i", tone + "20,pan=stereo|c0=c0|c1=c0"])
        let (rms, peak) = try await levels(MenuSound(source: music, start: 2, volume: 0.5), seconds: 10)
        XCTAssertEqual(rms[8][0], -15, accuracy: 0.5, "half volume is 6 dB down")
        XCTAssertEqual(rms[8][0], rms[8][1], accuracy: 0.1)
        XCTAssertLessThan(rms[0][0], rms[8][0] - 3, "fades in")
        XCTAssertEqual(rms[2][0], rms[8][0], accuracy: 0.3, "quickly")
        XCTAssertGreaterThan(rms[31][0], rms[8][0] - 1, "fades out over the last two seconds")
        XCTAssertLessThan(rms[38][0], rms[8][0] - 12)
        XCTAssertLessThan(peak, 0.3)
    }

    func testMusicThatRunsOutFadesThenIsSilent() async throws {
        let music = try await make("short.wav", ["-f", "lavfi", "-i", tone + "4", "-ac", "1"])
        let (rms, _) = try await levels(MenuSound(source: music), seconds: 10)
        XCTAssertGreaterThan(rms[6][0], -16)
        XCTAssertLessThan(rms[15][0], rms[6][0] - 8, "fades before the music's own end")
        XCTAssertTrue(rms[17...].allSatisfy { $0[0] < -80 && $0[1] < -80 })
    }

    /// A flash and a click at one moment of the film stay together in the
    /// menu, wherever the loop starts and whichever stream starts first.
    func testTheBackgroundsSoundStaysWithItsPicture() async throws {
        // Times in seconds into the file; the picture lasts 8 s.
        for (name, picture, sound, start, moment, expected) in [
            ("late picture.mkv", 2.0, 0.0, 0.0, 3.0, 1.0),
            ("late picture.ts", 2, 0, 0, 3, 1),
            ("start just after the picture's.mkv", 2.5, 0, 3, 4, 1),
            // Moves back to leave room for the dissolve, which starts right away.
            ("start in the last moments.mkv", 0, 0, 7.98, 7.1, 7.1 - (8 - 25 * 1001.0 / 24000)),
            ("late sound.mkv", 0, 2, 1, 3.5, 2.5),
            ("in step.mkv", 0, 0, 1, 3, 2)
        ] {
            let film = try await make(name, [
                "-itsoffset", "\(picture)", "-f", "lavfi", "-i",
                "color=black:s=320x180:r=24000/1001:d=8,drawbox=c=white:t=fill:enable='between(t,\(moment - picture),\(moment - picture + 0.3))'",
                "-itsoffset", "\(sound)", "-f", "lavfi", "-i",
                "aevalsrc='if(between(t,\(moment - sound),\(moment - sound + 0.3)),0.8*sin(2*PI*2000*t),0)':s=48000:d=\(10 - sound)",
                "-c:v", "libx264", "-g", "24", "-c:a", "ac3"])
            let page = page(film, start: start)
            let y = try await brightness(page, frames: 120)
            let flash = Double(try XCTUnwrap(y.firstIndex { $0 > 120 }, "\(name): no flash")) * 1001 / 24000
            let decoded = try await MenuClip(ffmpeg: tools.ffmpeg, workDir: dir).decode(
                MenuSound(source: film, start: start), menu: [page], seconds: 120 * 1001 / 24000, sources: MenuSourceCache(ffmpeg: tools.ffmpeg))
            let raw = try Data(contentsOf: try XCTUnwrap(decoded, "\(name): no sound").file)
            let samples = raw.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            let click = Double(try XCTUnwrap(samples.firstIndex { abs($0) > 0.2 }, "\(name): no click") / 2) / 48000
            print("MENU SYNC \(name): flash \(flash), click \(click)")
            XCTAssertEqual(flash, expected, accuracy: 0.045, "\(name): the picture")
            XCTAssertEqual(click, expected, accuracy: 0.045, "\(name): the sound")
        }
    }

    func testNoSoundIsSilence() async throws {
        let film = try await counter(frames: 48)
        for sound in [nil, MenuSound(source: film)] {
            let (_, peak) = try await levels(sound, seconds: 5)
            XCTAssertEqual(peak, 0, accuracy: 1e-4)
        }
    }

    func testSplitMonoAndSurroundFoldDown() async throws {
        // Left only on track 1, right only on track 2, four dead tracks after.
        let stems = try await make("stems.mov", [
            "-f", "lavfi", "-i", tone + "8", "-f", "lavfi", "-i", "aevalsrc=0.125*sin(2*PI*440*t):s=48000:d=8",
            "-map", "0:a", "-map", "1:a", "-c:a", "pcm_s24le"])
        let split = try await levels(MenuSound(source: stems, tracks: .discrete([0, 1], .smpte)), seconds: 5)
        XCTAssertEqual(split.rms[8][0], -9, accuracy: 0.5)
        XCTAssertEqual(split.rms[8][1], -21, accuracy: 0.5)
        // One that ends early, 2 s in, doesn't end the other. This is 2.5 s in.
        let uneven = try await make("uneven.mov", ["-f", "lavfi", "-i", tone + "2", "-f", "lavfi", "-i", tone + "8",
                                                   "-map", "0:a", "-map", "1:a", "-c:a", "pcm_s24le"])
        let long = try await levels(MenuSound(source: uneven, tracks: .discrete([0, 1], .smpte)), seconds: 5)
        XCTAssertLessThan(long.rms[10][0], -60)
        XCTAssertEqual(long.rms[10][1], -9, accuracy: 0.5)

        // Dialogue in the centre comes out of both sides; nothing clips with all six loud.
        let centre = try await make("centre.wav", ["-f", "lavfi", "-i", tone + "8,pan=5.1|FC=c0", "-c:a", "pcm_s24le"])
        let folded = try await levels(MenuSound(source: centre), seconds: 5)
        XCTAssertEqual(folded.rms[8][0], -12, accuracy: 1)
        XCTAssertEqual(folded.rms[8][1], folded.rms[8][0], accuracy: 0.1)
        let loud = try await make("loud.wav", ["-f", "lavfi", "-i", "aevalsrc=0.98*sin(2*PI*440*t):s=48000:d=8,pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0", "-c:a", "pcm_s24le"])
        let full = try await levels(MenuSound(source: loud), seconds: 5)
        XCTAssertLessThan(full.peak, 0.95)
        XCTAssertGreaterThan(full.rms[8][0], -6)
    }

    // MARK: Whole clips

    /// Moving, detailed, hard to compress.
    private func busyFilm(seconds: Int) async throws -> URL {
        try await make("busy.mov", [
            "-f", "lavfi", "-i", "testsrc2=s=960x540:r=24000/1001:d=\(seconds),noise=alls=60:allf=t",
            "-f", "lavfi", "-i", tone + "\(seconds)", "-ac", "2", "-c:v", "libx264", "-preset", "ultrafast", "-crf", "12", "-c:a", "pcm_s16le"])
    }

    func testAuthoredMovingMenuPlaysCleanly() async throws {
        let film = try await busyFilm(seconds: 7)
        let bdmv = dir.appendingPathComponent("disc/BDMV")
        try FileManager.default.createDirectory(at: bdmv.appendingPathComponent("PLAYLIST"), withIntermediateDirectories: true)
        try Data(PlaylistTests.tsMuxerFilm).write(to: bdmv.appendingPathComponent("PLAYLIST/00000.mpls"))
        var menu = MenuDemo.make(title: "Moving", chapterTimes: [0, 20, 40], subtitles: true)
        menu.loopSeconds = 5
        MenuDemo.addMotion(to: &menu, film: film, start: 1)
        try await HDMVMenuAuthor(ffmpeg: tools.ffmpeg).author(menu, disc: dir.appendingPathComponent("disc"), workDir: dir)

        for (name, moves) in [("01000", true), ("01001", false)] {
            let m2ts = bdmv.appendingPathComponent("STREAM/\(name).m2ts")
            let bytes = [UInt8](try Data(contentsOf: m2ts))
            let model = ClipModel(bytes)
            XCTAssertEqual(model.problems, [], name)
            XCTAssertEqual(model.units[ClipModel.videoPID]?.count, 120)
            let loudest = Double(bytes.count) * 8 / 5
            XCTAssertLessThan(loudest, 18_500_000, "peak rate plus a second of buffer")
            if moves { XCTAssertGreaterThan(loudest, 12_000_000, "the source is noisy enough to reach the peak") }
            let map = entryPoints(clpi: [UInt8](try Data(contentsOf: bdmv.appendingPathComponent("CLIPINF/\(name).clpi"))))
            XCTAssertEqual(map.packets, model.packets)
            XCTAssertGreaterThanOrEqual(map.entries.count, 5)
            for e in map.entries {
                XCTAssertTrue(model.units[ClipModel.videoPID]!.contains { $0.firstPacket == e.packet && $0.pts & ~0x1FF == e.pts })
            }
            // Demuxed frames decode without a complaint.
            let video = dir.appendingPathComponent("\(name).h264")
            try Data(model.units[ClipModel.videoPID]!.flatMap(\.payload)).write(to: video)
            let result = try await ProcessRunner.run(tools.ffmpeg, arguments: ["-v", "warning", "-i", video.path, "-f", "null", "-"])
            XCTAssertEqual(result.stderr, "")
        }
    }

    /// A frame from the middle of the disc's own clip, against the page as
    /// CoreGraphics draws it, away from the part of the picture that moves.
    func testAuthoredFrameMatchesThePlannedPage() async throws {
        let (_, still) = try await swatches()
        let film = try await make("sweep.mov", [
            "-loop", "1", "-framerate", "24000/1001", "-i", dir.appendingPathComponent("swatches.png").path,
            "-f", "lavfi", "-i", "color=c=white:s=200x100:r=24000/1001", "-filter_complex", "[0][1]overlay=x=t*300:y=920:format=gbrp",
            "-frames:v", "96", "-c:v", "libx264rgb", "-preset", "ultrafast", "-qp", "0"])
        let bdmv = dir.appendingPathComponent("disc/BDMV")
        try FileManager.default.createDirectory(at: bdmv.appendingPathComponent("PLAYLIST"), withIntermediateDirectories: true)
        try Data(PlaylistTests.tsMuxerFilm).write(to: bdmv.appendingPathComponent("PLAYLIST/00000.mpls"))
        var menu = MenuDemo.make(title: "", chapterTimes: [0], subtitles: false)
        MenuDemo.addMotion(to: &menu, film: film, start: 0)
        menu.loopSeconds = 3
        try await HDMVMenuAuthor(ffmpeg: tools.ffmpeg).author(menu, disc: dir.appendingPathComponent("disc"), workDir: dir)

        let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
        c.draw(still, in: MenuGeometry.frame, fit: .fill)
        c.draw(menu.pages[0].motion!.overlay, in: MenuGeometry.frame, fit: .fill)
        let planned = MenuImageIO.straightRGBA(c.makeImage())
        let raw = dir.appendingPathComponent("mid.rgba")
        try await ffmpeg(["-i", bdmv.appendingPathComponent("STREAM/01000.m2ts").path, "-map", "0:v", "-vf", "select='eq(n,36)'",
                          "-frames:v", "1", "-pix_fmt", "rgba", "-f", "rawvideo", raw.path])
        let shown = [UInt8](try Data(contentsOf: raw))
        XCTAssertEqual(shown.count, planned.count)
        var sum = 0, n = 0
        for i in 0..<(900 * 1920 * 4) where i % 4 != 3 { sum += abs(Int(shown[i]) - Int(planned[i])); n += 1 }
        XCTAssertLessThan(Double(sum) / Double(n), 2)
    }

    func testPreviewIsTheSameLoopAndCancels() async throws {
        let film = try await busyFilm(seconds: 7)
        var menu = MenuDemo.make(title: "", chapterTimes: [0], subtitles: false)
        MenuDemo.addMotion(to: &menu, film: film, start: 1)
        let page = menu.pages[0], sound = menu.sound, ffmpeg = tools.ffmpeg
        let out = dir.appendingPathComponent("preview.mp4")
        try await MenuMotionVideo.preview(of: page, loopSeconds: 5, sound: sound, ffmpeg: ffmpeg, to: out)
        let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(out)
        XCTAssertEqual(info.width, 960)
        XCTAssertEqual(info.height, 540)
        XCTAssertEqual(info.duration, 5.005, accuracy: 0.03)
        XCTAssertEqual(info.audioStreams.first?.codec, "aac")

        let cancelled = dir.appendingPathComponent("cancelled.mp4")
        let task = Task { try await MenuMotionVideo.preview(of: page, loopSeconds: 60, sound: sound, ffmpeg: ffmpeg, to: cancelled) }
        try await Task.sleep(nanoseconds: 700_000_000)
        let asked = Date()
        task.cancel()
        do { try await task.value; XCTFail("finished anyway") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertLessThan(Date().timeIntervalSince(asked), 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
    }

    func testHDRInterlacedAnamorphicSourceRenders() async throws {
        let film = try await make("hlg.mov", [
            "-f", "lavfi", "-i", "color=c=gray:s=720x576:r=25:d=3,format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc,setsar=64/45,setfield=tff",
            "-c:v", "prores_ks", "-color_primaries", "bt2020", "-color_trc", "arib-std-b67", "-colorspace", "bt2020nc"])
        guard await ToolLocator.capabilities(ffmpeg: tools.ffmpeg).canTonemapHDR else { throw XCTSkip("this ffmpeg can't tonemap") }
        var p = page(film, start: 0)
        p.motion?.hdrTransfer = "arib-std-b67"
        p.motion?.deinterlace = true
        let y = try await brightness(p, frames: 48)
        XCTAssertLessThanOrEqual(y.max()! - y.min()!, 2)
        XCTAssertTrue((40...200).contains(y[0]))
    }
}
