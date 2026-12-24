import SwiftUI
import UniformTypeIdentifiers

/// Chapter lists as files: which ones to take, and reading them.
enum ChapterFile {
    static var types: [UTType] {
        [.plainText, .commaSeparatedText, .tabSeparatedText, .xml, .rtf]
            + ChapterImport.fileExtensions.sorted().compactMap { UTType(filenameExtension: $0) }
    }

    /// Reads off the main thread; the file may be on a slow drive.
    static func text(of url: URL) async -> Result<String, Error> {
        await Task.detached {
            Result {
                // A film dropped by mistake shouldn't be read into memory.
                if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 2_000_000 {
                    throw ChapterImport.ImportError.notText
                }
                return try ChapterImport.text(from: Data(contentsOf: url))
            }
        }.value
    }

    static func isList(_ url: URL) -> Bool { ChapterImport.fileExtensions.contains(url.pathExtension.lowercased()) }
}

/// Takes a chapter list dropped on the tab. This view covers the window's
/// own drop area, so anything else is handed on to join the disc list.
struct ChapterFileDrop: DropDelegate {
    @Binding var isTargeted: Bool
    let openList: (URL) -> Void
    let addFilms: ([URL]) -> Void

    func dropEntered(info: DropInfo) { isTargeted = true }
    func dropExited(info: DropInfo) { isTargeted = false }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let urls = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return false }
        if let list = urls.first(where: ChapterFile.isList) { openList(list) } else { addFilms(urls) }
        return true
    }
}
