import SwiftUI

/// The style, its colours, and designs kept for other discs.
struct StyleSection: View {
    @ObservedObject var model: StudioModel
    let job: EncodeJob
    let template: MenuTemplate
    let edits: MenuEdits
    let inputs: MenuInputs
    @ObservedObject var designs: MenuDesignLibrary

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var accents: [UInt32] = []
    @State private var isSaving = false
    @State private var renaming: MenuDesign?
    @State private var deleting: MenuDesign?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 2)

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(MenuStylePreset.allCases) { style in
                    tile(style.displayName, template: with(style), isSelected: template.style == style, help: style.blurb) {
                        edits.change("Change Style") { $0.style = style }
                    }
                }
            }
            .disabled(!job.status.isEditable)
            Divider()
            colours.disabled(!job.status.isEditable)
            Divider()
            savedDesigns
        }
        .task(id: paletteKey) { await loadPalette() }
    }

    private func with(_ style: MenuStylePreset) -> MenuTemplate {
        var other = template
        other.style = style
        return other
    }

    private func tile(_ name: String, template: MenuTemplate, isSelected: Bool, help: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                MenuThumb(inputs.with(template), cornerRadius: 4, settle: 0.6)
                    .padding(2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isSelected ? LacquerStyle.accent : .clear, lineWidth: 2)
                    )
                Text(name).font(.caption).lineLimit(1).foregroundStyle(isSelected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(name)
        .accessibilityHint(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Colours

    private var colours: some View {
        let style = MenuStyle.style(for: template.style)
        return VStack(alignment: .leading, spacing: 12) {
            ColourRow(title: "Accent", what: "accent color", standard: style.accent, choices: accents,
                      value: edits.binding(\.look.accent, "Change Accent Color", merging: "accent"),
                      help: "The mark on the selected button, and small details")
            ColourRow(title: "Text", what: "text color", standard: style.text, choices: [0xFFFFFF] + FilmPalette.texts(from: Array(accents.prefix(4))),
                      value: edits.binding(\.look.text, "Change Text Color", merging: "text colour"),
                      help: "The title and the buttons")
        }
    }

    /// The frame the colours come from.
    private var paletteKey: String {
        switch template.background {
        case .filmFrame(let s), .filmClip(let s): return "\(job.inputURL.path)|\(Int(s))"
        case .imageFile(let path): return path
        case .videoFile(let path, let s): return "\(path)|\(Int(s))"
        }
    }

    private func loadPalette() async {
        // The slider passes a lot of frames on the way to the one wanted.
        if !accents.isEmpty { do { try await Task.sleep(nanoseconds: 400_000_000) } catch { return } }
        guard let ffmpeg = coordinator.tools?.ffmpeg else { return }
        let image: CGImage?
        switch template.background {
        case .filmFrame(let s), .filmClip(let s):
            image = await FilmStills.shared.still(film: job.inputURL, info: job.mediaInfo, at: s.rounded(.down),
                                                  width: FrameSuggestions.stillWidth, ffmpeg: ffmpeg,
                                                  canTonemap: coordinator.capabilities.canTonemapHDR)
        case .videoFile(let path, let s):
            var plain = job.mediaInfo
            plain.colorTransfer = ""
            plain.sourceIsInterlaced = false
            image = await FilmStills.shared.still(film: URL(fileURLWithPath: path), info: plain, at: s.rounded(.down),
                                                  width: FrameSuggestions.stillWidth, ffmpeg: ffmpeg, canTonemap: false)
        case .imageFile(let path):
            image = await Task.detached { MenuImageIO.load(URL(fileURLWithPath: path), maxPixel: FrameSuggestions.stillWidth) }.value
        }
        guard let image, !Task.isCancelled else { return }
        accents = FilmPalette.accents(in: image)
    }

    // MARK: Saved designs

    private var savedDesigns: some View {
        VStack(alignment: .leading, spacing: 10) {
            InspectorHeading("Your designs")
            if designs.designs.isEmpty {
                InspectorNote("Save this look to use it on other discs. Each keeps its own title, picture and music.")
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(designs.designs) { design in
                        let applied = design.applied(to: template)
                        tile(design.name, template: applied, isSelected: applied == template,
                             help: "Use \(design.name). The title, picture and music stay.") {
                            coordinator.applyDesign(design, to: [job.id])
                        }
                        .disabled(!job.status.isEditable)
                        .contextMenu { manage(design) }
                        .overlay(alignment: .topTrailing) {
                            Menu { manage(design) } label: { Label("Manage \(design.name)", systemImage: "ellipsis.circle.fill") }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .labelStyle(.iconOnly)
                                .fixedSize()
                                .tint(.white)
                                .shadow(color: .black.opacity(0.6), radius: 1.5)
                                .padding(6)
                                .help("Rename or delete")
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button("Save Design…") { isSaving = true }
                    .popover(isPresented: $isSaving, arrowEdge: .leading) {
                        NamePopover(title: "Save this look", name: suggestedName, taken: designs.designs.map(\.name), verb: "Save") { name in
                            attempt {
                                try designs.save(template, as: name)
                                model.say("Saved as \(name).")
                            }
                        }
                    }
                Button("Use on Every Disc") {
                    let spread = edits.useOnEveryDisc()
                    model.say(spread.message, undoing: spread.changed > 0 ? coordinator.undoStack.last?.group : nil,
                              isProblem: spread.changed == 0 && spread.same == 0)
                }
                .disabled(coordinator.jobs.count < 2)
                .help("Give every waiting disc this look. Each keeps its own title, picture and music, and a disc without a menu gets one.")
            }
            .controlSize(.small)
        }
        .popover(item: $renaming, arrowEdge: .leading) { design in
            NamePopover(title: "Rename \(design.name)", name: design.name,
                        taken: designs.designs.filter { $0.id != design.id }.map(\.name), verb: "Rename", mayReplace: false) { name in
                attempt { try designs.rename(design.id, to: name) }
            }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this design")?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            presenting: deleting) { design in
            Button("Delete", role: .destructive) { attempt { try designs.delete(design.id) } }
        } message: { _ in
            Text("Discs that use it keep their look.")
        }
    }

    @ViewBuilder
    private func manage(_ design: MenuDesign) -> some View {
        Button("Rename…") { renaming = design }
        Button("Delete…", role: .destructive) { deleting = design }
    }

    private var suggestedName: String {
        let base = template.style.displayName
        let taken = Set(designs.designs.map { $0.name.lowercased() })
        return ([base] + (2...99).map { "\(base) \($0)" }).first { !taken.contains($0.lowercased()) } ?? base
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            coordinator.errorTitle = "The design wasn't saved"
            coordinator.errorMessage = error.localizedDescription
        }
    }
}

/// Asks for a design's name.
private struct NamePopover: View {
    let title: String
    @State var name: String
    let taken: [String]
    let verb: String
    /// Saving under a used name replaces that design; renaming to one can't.
    var mayReplace = true
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTaken: Bool { taken.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            TextField("Name", text: $name).frame(width: 220).onSubmit(done)
            if isTaken {
                InspectorNote(mayReplace ? "Replaces the design with that name." : "Another design has that name.")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isTaken && mayReplace ? "Replace" : verb, action: done)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canFinish)
            }
        }
        .padding(16)
    }

    private var canFinish: Bool { !trimmed.isEmpty && (mayReplace || !isTaken) }

    private func done() {
        guard canFinish else { return }
        onDone(trimmed)
        dismiss()
    }
}

/// The style's own colour, a few from the film, and any other.
private struct ColourRow: View {
    let title: String
    let what: String
    let standard: MenuColor
    let choices: [UInt32]
    @Binding var value: UInt32?
    let help: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                Spacer()
                ResetButton(isChanged: value != nil, what: what) { value = nil }
                Text("Other").foregroundStyle(.secondary).accessibilityHidden(true)
                ColorPicker("Other \(what)", selection: Binding {
                    Color(cgColor: (value.map { MenuColor(hex: $0) } ?? standard).cgColor)
                } set: { value = Self.hex(of: $0) }, supportsOpacity: false)
                    .labelsHidden()
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous).inset(by: 3))
                    .padding(.trailing, -4)
                    .help("Any other color")
            }
            HStack(spacing: 7) {
                swatch(standard, isSelected: value == nil, name: "Style default") { value = nil }
                Divider().frame(height: 18)
                ForEach(choices, id: \.self) { hex in
                    swatch(MenuColor(hex: hex), isSelected: value == hex, name: "From the film, \(String(format: "#%06X", hex))") { value = hex }
                }
            }
        }
        .help(help)
    }

    private func swatch(_ colour: MenuColor, isSelected: Bool, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Circle()
                .fill(Color(cgColor: colour.cgColor))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                .frame(width: 20, height: 20)
                .padding(3)
                .overlay(Circle().strokeBorder(isSelected ? LacquerStyle.accent : .clear, lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel("\(title): \(name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private static func hex(of colour: Color) -> UInt32? {
        guard let c = NSColor(colour).usingColorSpace(.sRGB) else { return nil }
        func byte(_ x: CGFloat) -> UInt32 { UInt32((min(max(x, 0), 1) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }
}
