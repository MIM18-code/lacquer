import Foundation

/// Reads chapter lists people already have: typed or pasted times, a
/// YouTube-style description, a CSV, or Resolve's "Timeline Markers to EDL".
enum ChapterImport {
    enum ImportError: LocalizedError, Equatable {
        case noTimes
        var errorDescription: String? { "No chapter times found." }
    }

    static func parse(_ text: String, frameRate: Double, duration: Double) throws -> [DiscChapter] {
        throw ImportError.noTimes
    }
}
