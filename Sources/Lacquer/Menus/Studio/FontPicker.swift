import AppKit
import SwiftUI

/// A font setting: the family's name in its own face, and the list to pick
/// another from.
struct FontRow: View {
    let title: String
    let what: String
    /// The family the style uses.
    let standard: String
    @Binding var family: String?
    @State private var isPicking = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer(minLength: 4)
            ResetButton(isChanged: family != nil, what: what) { family = nil }
            Button { isPicking = true } label: {
                HStack(spacing: 6) {
                    Text(family ?? standard)
                        .font(FontFamilies.preview(family ?? standard, size: 13))
                        .lineLimit(1)
                        .frame(maxWidth: 130, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).foregroundStyle(.secondary)
                }
            }
            .help(family == nil ? "The style's own font. Click to pick another." : "Click to pick another")
            .accessibilityLabel("\(title) font: \(family ?? standard)")
            .popover(isPresented: $isPicking, arrowEdge: .leading) {
                FontPicker(standard: standard, family: $family)
            }
        }
    }
}

/// Every installed family in its own face, with search. Picking applies at
/// once and leaves the list open, so faces can be tried on the menu.
struct FontPicker: View {
    let standard: String
    @Binding var family: String?
    @State private var search = ""
    @State private var families: [String] = []

    private var found: [String] {
        let wanted = search.trimmingCharacters(in: .whitespaces)
        return wanted.isEmpty ? families : families.filter { $0.localizedStandardContains(wanted) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search fonts", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(10)
            Divider()
            if families.isEmpty {
                ProgressView().controlSize(.small).frame(maxHeight: .infinity)
            } else if found.isEmpty {
                Text("No font called “\(search)”").foregroundStyle(.secondary).frame(maxHeight: .infinity)
            } else {
                FontList(families: found, selected: family) { family = $0 }
            }
            Divider()
            HStack {
                Button("Style Default (\(standard))") { family = nil }.disabled(family == nil)
                Spacer()
            }
            .controlSize(.small)
            .padding(10)
        }
        .frame(width: 290, height: 380)
        .task { families = await FontFamilies.all() }
    }
}

enum FontFamilies {
    /// Family names in order, without the system's private ones. Reading
    /// the list takes a moment the first time, so it's done off the main thread.
    static func all() async -> [String] {
        await Task.detached {
            (CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? [])
                .filter { !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }.value
    }

    static func preview(_ family: String, size: CGFloat) -> Font { Font(face(family, size: size) as CTFont) }

    /// The family's own face, or the system's where it can't write its name.
    static func face(_ family: String, size: CGFloat) -> NSFont {
        let system = NSFont.systemFont(ofSize: size)
        guard let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) else { return system }
        let letters = CharacterSet(charactersIn: family).subtracting(.whitespaces)
        return font.coveredCharacterSet.isSuperset(of: letters) && !font.fontDescriptor.symbolicTraits.contains(.classSymbolic)
            ? font : system
    }
}

/// An AppKit table: it only makes the rows on screen, so hundreds of faces
/// scroll without loading them all first.
private struct FontList: NSViewRepresentable {
    let families: [String]
    let selected: String?
    let onSelect: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        let column = NSTableColumn(identifier: .init("family"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 26
        table.style = .plain
        table.backgroundColor = .clear
        table.allowsEmptySelection = true
        table.setAccessibilityLabel("Fonts")
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) { context.coordinator.update(self) }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: NSTableView?
        private var families: [String] = []
        private var onSelect: (String) -> Void = { _ in }
        private var isUpdating = false

        func update(_ list: FontList) {
            onSelect = list.onSelect
            guard let table else { return }
            isUpdating = true
            defer { isUpdating = false }
            let changed = families != list.families
            if changed {
                families = list.families
                table.reloadData()
            }
            let row = list.selected.flatMap { families.firstIndex(of: $0) }
            if table.selectedRow != (row ?? -1) {
                if let row { table.selectRowIndexes([row], byExtendingSelection: false) } else { table.deselectAll(nil) }
            }
            if changed, let row { table.scrollRowToVisible(row) }
        }

        func numberOfRows(in tableView: NSTableView) -> Int { families.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let id = NSUserInterfaceItemIdentifier("family")
            let cell: NSTableCellView
            if let used = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView {
                cell = used
            } else {
                cell = NSTableCellView()
                cell.identifier = id
                let label = NSTextField(labelWithString: "")
                label.lineBreakMode = .byTruncatingTail
                label.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(label)
                cell.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                    label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
                    label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
                ])
            }
            cell.textField?.stringValue = families[row]
            cell.textField?.font = FontFamilies.face(families[row], size: 14)
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table, families.indices.contains(table.selectedRow) else { return }
            onSelect(families[table.selectedRow])
        }
    }
}
