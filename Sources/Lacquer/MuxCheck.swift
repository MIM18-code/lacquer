import Foundation

/// Whether everything tsMuxeR was given reached the disk. It ignores failed
/// writes: on a full drive it carries on to the end, says the mux was
/// successful and exits 0, so the file has to be checked against something
/// the drive had no part in. If space comes free again partway, what's
/// missing is in the middle, so the size or the last picture alone won't do.
enum MuxCheck {
    /// 4 bytes of arrival time and a 188-byte transport packet.
    static let packetSize = 192

    /// A disc folder: tsMuxeR counts the packets it makes and puts the count
    /// in the clip's own description, so the size is known to the byte.
    static func folderIsWhole(_ disc: URL, number: Int) -> Bool {
        let name = String(format: "%05d", number)
        let bdmv = disc.appendingPathComponent("BDMV")
        // The stream just fit, and the small files written after it didn't.
        return clipIsWhole(disc, name: name) && ["index.bdmv", "MovieObject.bdmv", "PLAYLIST/\(name).mpls"].allSatisfy {
            size(bdmv.appendingPathComponent($0)) > 0
        }
    }

    /// The Blu-ray format has the count in every clip's description, whoever made it.
    static func clipIsWhole(_ disc: URL, name: String) -> Bool {
        let bdmv = disc.appendingPathComponent("BDMV")
        guard let clip = try? Data(contentsOf: bdmv.appendingPathComponent("CLIPINF/\(name).clpi")), clip.count >= 60,
              clip.starts(with: Data("HDMV".utf8)) else { return false }
        let packets = clip[56..<60].reduce(Int64(0)) { $0 << 8 | Int64($1) }
        return packets > 0 && size(bdmv.appendingPathComponent("STREAM/\(name).m2ts")) == packets * Int64(packetSize)
    }

    /// An image: its file system says where the stream ends. Anything lost on
    /// the way moves the rest of the stream up, so its last packets aren't
    /// there. The image's own size says nothing: tsMuxeR pads it until it fits.
    static func imageIsWhole(_ iso: URL) -> Bool {
        let sector = 2048
        // Where tsMuxeR puts the file entries, and what they count from.
        let entries = 320, partition = 288
        guard let file = try? FileHandle(forReadingFrom: iso) else { return false }
        defer { try? file.close() }
        func read(_ offset: Int, _ count: Int) -> [UInt8]? {
            guard (try? file.seek(toOffset: UInt64(offset))) != nil,
                  let data = try? file.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }
        for index in entries..<(entries + 1024) {
            guard let entry = read(index * sector, sector) else { return false }
            func u32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(entry[at + $1]) << (8 * $1) } }
            // An extended file entry (tag 266) for a real-time file (249): the film.
            guard entry[0] == 0x0A, entry[1] == 0x01, entry[27] == 249 else { continue }
            let extents = u32(212)
            guard extents >= 16, 216 + u32(208) + extents <= sector else { return false }
            let last = 216 + u32(208) + extents - 16
            let end = (partition + u32(last + 4)) * sector + u32(last) & 0x3FFF_FFFF
            // Streams end on a whole unit of 32 packets.
            let unit = 32 * packetSize
            guard end > unit, let tail = read(end - unit, unit) else { return false }
            return stride(from: 4, to: unit, by: packetSize).allSatisfy { tail[$0] == 0x47 }
        }
        return false
    }

    /// A lone stream has no description, so this counts the picture and sound
    /// in it against the files they came from. tsMuxeR carries the sound over
    /// as it is and only ever adds to the picture.
    static func streamIsWhole(_ stream: URL, video: URL, audio: URL) async throws -> Bool {
        let stop = CancelFlag()
        let carried = try await withTaskCancellationHandler {
            try await Task.detached(priority: .utility) { try carriedBytes(in: stream, isCancelled: { stop.isSet }) }.value
        } onCancel: {
            stop.set()
        }
        try Task.checkCancellation()
        // Room for a last sound frame that tsMuxeR might not take.
        let slack: Int64 = 4096
        return carried.video + slack >= size(video) && carried.audio + slack >= size(audio)
    }

    /// Picture and sound bytes in a stream, without what the packets add.
    /// Stops where the packets fall out of step.
    static func carriedBytes(in stream: URL, isCancelled: () -> Bool = { false }) throws -> (video: Int64, audio: Int64) {
        let file = try FileHandle(forReadingFrom: stream)
        defer { try? file.close() }
        var video: Int64 = 0, audio: Int64 = 0
        var inStep = true
        while inStep, !isCancelled() {
            let more = try autoreleasepool { () -> Bool in
                guard let data = try file.read(upToCount: packetSize * 32_768), data.count >= packetSize else { return false }
                data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    for start in stride(from: 4, through: b.count - packetSize + 4, by: packetSize) {
                        guard b[start] == 0x47 else { inStep = false; return }
                        let pid = Int(b[start + 1] & 0x1F) << 8 | Int(b[start + 2])
                        // The PIDs tsMuxeR gives the first picture and sound.
                        guard pid == 0x1011 || pid == 0x1100, b[start + 3] & 0x10 != 0 else { continue }
                        let end = start + 188
                        var at = start + 4
                        if b[start + 3] & 0x20 != 0 { at += 1 + Int(b[at]) }
                        // A new picture or sound block starts with a header.
                        if b[start + 1] & 0x40 != 0, at + 8 < end { at += 9 + Int(b[at + 8]) }
                        let bytes = Int64(max(0, end - at))
                        if pid == 0x1011 { video += bytes } else { audio += bytes }
                    }
                }
                return true
            }
            if !more { break }
        }
        return (video, audio)
    }

    private static func size(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }
}
