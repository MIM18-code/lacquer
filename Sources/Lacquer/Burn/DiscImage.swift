import Foundation

/// A disc image that can go onto a disc exactly as it is: 2048-byte
/// sectors holding a file system.
struct DiscImage: Equatable {
    static let sectorSize = 2048

    let url: URL
    let bytes: Int64
    /// Blu-ray players only read UDF.
    let isUDF: Bool

    enum CheckError: LocalizedError, Equatable {
        case unreadable(String)
        case notSectors(String)
        case noFileSystem(String)
        case damaged(String)
        case cutShort(String, missing: Int64)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): return "\(name) can't be read."
            case .notSectors(let name): return "\(name) isn't a plain disc image, or the file is incomplete. Lacquer burns .iso files."
            case .noFileSystem(let name): return "\(name) isn't a disc image Lacquer can burn. Choose an .iso file or a folder that holds BDMV."
            case .damaged(let name): return "\(name) is damaged: it doesn't say where its files are. Copy or make the image again."
            case .cutShort(let name, let missing):
                return "\(name) is incomplete: the last \(formatGB(missing)) of the disc is missing. Copy or make the image again."
            }
        }
    }

    /// Reads the file system's own description of itself, so a compressed
    /// .dmg or half a download is refused before it ruins a disc.
    static func check(_ url: URL) throws -> DiscImage {
        let name = "“\(url.lastPathComponent)”"
        guard let handle = try? FileHandle(forReadingFrom: url), let end = try? handle.seekToEnd() else {
            throw CheckError.unreadable(name)
        }
        defer { try? handle.close() }
        let bytes = Int64(end)
        func sector(_ index: Int) throws -> Data? {
            guard Int64(index + 1) * Int64(sectorSize) <= bytes else { return nil }
            do {
                try handle.seek(toOffset: UInt64(index * sectorSize))
                return try handle.read(upToCount: sectorSize).map { Data($0) }
            } catch { throw CheckError.unreadable(name) }
        }

        // Volume structures start at sector 16, one to a sector, each with
        // its name one byte in.
        var names: Set<String> = []
        for index in 16..<48 {
            guard let data = try sector(index), data.count == sectorSize else { break }
            names.insert(String(decoding: data[1..<6], as: UTF8.self))
        }
        let isUDF = names.contains("NSR02") || names.contains("NSR03")
        guard isUDF || names.contains("CD001") else { throw CheckError.noFileSystem(name) }
        guard bytes % Int64(sectorSize) == 0 else { throw CheckError.notSectors(name) }

        if isUDF {
            guard let anchor = try sector(256), anchor.count == sectorSize, anchor.u16(0) == 2 else { throw CheckError.damaged(name) }
            // The anchor points at the volume descriptors, and the partition
            // descriptor (tag 5) among them says where the files end.
            let start = Int(anchor.u32(20)), count = min(Int(anchor.u32(16)) / sectorSize, 64)
            var hasPartition = false
            for index in start..<(start + count) {
                guard let data = try sector(index), data.count == sectorSize, data.u16(0) == 5 else { continue }
                hasPartition = true
                let needed = (Int64(data.u32(188)) + Int64(data.u32(192))) * Int64(sectorSize)
                if needed > bytes { throw CheckError.cutShort(name, missing: needed - bytes) }
            }
            guard hasPartition else { throw CheckError.damaged(name) }
        } else if let volume = try sector(16), volume.count == sectorSize, volume[0] == 1 {
            // ISO 9660 keeps its size in its first volume descriptor.
            let needed = Int64(volume.u32(80)) * Int64(sectorSize)
            if needed > bytes { throw CheckError.cutShort(name, missing: needed - bytes) }
        }
        return DiscImage(url: url, bytes: bytes, isUDF: isUDF)
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[at]) | UInt16(self[at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
}
