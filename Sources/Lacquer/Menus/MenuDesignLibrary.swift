import Foundation

/// Menu designs saved for other discs, kept in
/// ~/Library/Application Support/Lacquer/menu-designs.json.
@MainActor
final class MenuDesignLibrary: ObservableObject {
    @Published private(set) var designs: [MenuDesign] = []
    /// nil keeps them in memory only (Snapshot, tests).
    private let file: URL?
    /// False when the file exists but couldn't be read: writing would
    /// replace designs that might still be recoverable.
    private var mayWrite = true

    static var defaultFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lacquer", isDirectory: true)
            .appendingPathComponent("menu-designs.json")
    }

    init(file: URL?) {
        self.file = file
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return }
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([MenuDesign].self, from: data) else {
            mayWrite = false
            return
        }
        designs = saved
    }

    /// Saves `template`'s design, replacing one with the same name.
    @discardableResult
    func save(_ template: MenuTemplate, as name: String) throws -> MenuDesign {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var design = MenuDesign(name: trimmed.isEmpty ? template.style.displayName : trimmed, from: template)
        var updated = designs
        if let i = updated.firstIndex(where: { $0.name.caseInsensitiveCompare(design.name) == .orderedSame }) {
            design.id = updated[i].id
            updated[i] = design
        } else {
            updated.append(design)
        }
        try write(updated)
        return design
    }

    func rename(_ id: UUID, to name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = designs.firstIndex(where: { $0.id == id }) else { return }
        var updated = designs
        updated[i].name = trimmed
        try write(updated)
    }

    func delete(_ id: UUID) throws {
        try write(designs.filter { $0.id != id })
    }

    private func write(_ updated: [MenuDesign]) throws {
        if let file {
            if !mayWrite {
                // Keep the unreadable file beside the new one.
                let kept = file.deletingPathExtension().appendingPathExtension("unreadable.json")
                try? FileManager.default.removeItem(at: kept)
                try FileManager.default.moveItem(at: file, to: kept)
                mayWrite = true
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        }
        designs = updated
    }
}
