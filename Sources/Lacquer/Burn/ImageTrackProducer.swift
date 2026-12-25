import DiscRecording
import Foundation

/// Hands an image's sectors to macOS's burn engine, exactly as they are in
/// the file, and compares what it reads back from the disc. The engine
/// calls it from its own real-time thread.
final class ImageTrackProducer: NSObject, DRTrackDataProduction {
    /// Blu-ray discs are written in 64 KB clusters.
    static let clusterSectors: UInt64 = 32

    private let image: DiscImage
    private let lock = NSLock()
    private var file: Int32 = -1
    private var checkedBytes: Int64 = 0
    private var readProblem: String?
    private var differs = false

    init(image: DiscImage) { self.image = image }

    deinit { closeFile() }

    /// The track's length: the image rounded up to whole clusters. The rest
    /// of the last one is zeros.
    var sectors: UInt64 {
        let used = UInt64(image.bytes) / UInt64(DiscImage.sectorSize)
        return (used + Self.clusterSectors - 1) / Self.clusterSectors * Self.clusterSectors
    }

    /// Why the image couldn't be read, if it couldn't.
    var problem: String? { lock.withLock { readProblem } }
    /// Whether the disc was read back and wasn't the same as the image.
    var foundDifference: Bool { lock.withLock { differs } }
    /// Whether the whole disc was read back and was the same.
    var wasChecked: Bool { lock.withLock { !differs && checkedBytes >= Int64(sectors) * Int64(DiscImage.sectorSize) } }

    func makeTrack(checking: Bool) -> DRTrack? {
        guard let track = DRTrack(producer: self) else { return nil }
        // The values Apple's own data tracks use, except for the check:
        // theirs has the engine compare, which Apple's headers say works
        // with CDs and DVDs only.
        track.setProperties([
            DRTrackLengthKey: NSNumber(value: sectors),
            DRBlockSizeKey: NSNumber(value: DiscImage.sectorSize),
            DRBlockTypeKey: 8,
            DRDataFormKey: 16,
            DRSessionFormatKey: 0,
            DRTrackModeKey: 4,
            DRVerificationTypeKey: checking ? DRVerificationTypeReceiveData : DRVerificationTypeNone
        ] as [String: Any])
        return track
    }

    private func openFile() -> Bool {
        lock.withLock {
            if file >= 0 { return true }
            file = open(image.url.path, O_RDONLY | O_CLOEXEC)
            var info = stat()
            guard file >= 0, fstat(file, &info) == 0 else {
                readProblem = "“\(image.url.lastPathComponent)” can't be read."
                return false
            }
            guard info.st_size == image.bytes else {
                readProblem = "“\(image.url.lastPathComponent)” changed after it was chosen."
                return false
            }
            return true
        }
    }

    private func closeFile() {
        lock.withLock {
            if file >= 0 { close(file) }
            file = -1
        }
    }

    /// Fills `buffer` from `address`, a sector number counted from the start
    /// of the track. False if the image can't be read.
    private func fill(_ buffer: UnsafeMutableRawPointer, _ length: Int, sector address: UInt64) -> Bool {
        let start = Int64(address) * Int64(DiscImage.sectorSize)
        var done = 0
        while done < length {
            let position = start + Int64(done)
            guard position < image.bytes else {
                memset(buffer + done, 0, length - done)
                return true
            }
            let wanted = Int(min(Int64(length - done), image.bytes - position))
            let got = pread(file, buffer + done, wanted, off_t(position))
            if got < 0 && errno == EINTR { continue }
            guard got > 0 else {
                let reason = got < 0 ? String(cString: strerror(errno)) : "the file ended early"
                lock.withLock { readProblem = "Reading “\(image.url.lastPathComponent)” failed: \(reason)." }
                return false
            }
            done += got
        }
        return true
    }

    // MARK: - DRTrackDataProduction

    func estimateLength(of track: DRTrack!) -> UInt64 { sectors }

    func prepare(_ track: DRTrack!, for burn: DRBurn!, toMedia mediaInfo: [AnyHashable: Any]!) -> Bool { openFile() }

    func cleanupTrack(afterBurn track: DRTrack!) { closeFile() }

    /// Only CDs have a pregap.
    func producePreGap(for track: DRTrack!, intoBuffer buffer: UnsafeMutablePointer<CChar>!, length bufferLength: UInt32,
                       atAddress address: UInt64, blockSize: UInt32, ioFlags flags: UnsafeMutablePointer<UInt32>!) -> UInt32 {
        memset(buffer, 0, Int(bufferLength))
        return bufferLength
    }

    func produceData(for track: DRTrack!, intoBuffer buffer: UnsafeMutablePointer<CChar>!, length bufferLength: UInt32,
                     atAddress address: UInt64, blockSize: UInt32, ioFlags flags: UnsafeMutablePointer<UInt32>!) -> UInt32 {
        guard bufferLength > 0, openFile(), fill(buffer, Int(bufferLength), sector: address) else { return 0 }
        return bufferLength
    }

    func prepareTrack(forVerification track: DRTrack!) -> Bool {
        lock.withLock {
            differs = false
            checkedBytes = 0
        }
        return openFile()
    }

    func verifyPreGap(for track: DRTrack!, inBuffer buffer: UnsafePointer<CChar>!, length bufferLength: UInt32,
                      atAddress address: UInt64, blockSize: UInt32, ioFlags flags: UnsafeMutablePointer<UInt32>!) -> Bool { true }

    func verifyData(for track: DRTrack!, inBuffer buffer: UnsafePointer<CChar>!, length bufferLength: UInt32,
                    atAddress address: UInt64, blockSize: UInt32, ioFlags flags: UnsafeMutablePointer<UInt32>!) -> Bool {
        let length = Int(bufferLength)
        let expected = UnsafeMutableRawPointer.allocate(byteCount: max(length, 1), alignment: 16)
        defer { expected.deallocate() }
        guard openFile(), fill(expected, length, sector: address) else { return false }
        guard memcmp(expected, buffer, length) == 0 else {
            lock.withLock { differs = true }
            return false
        }
        lock.withLock { checkedBytes += Int64(length) }
        return true
    }

    func cleanupTrack(afterVerification track: DRTrack!) -> Bool { true }
}
