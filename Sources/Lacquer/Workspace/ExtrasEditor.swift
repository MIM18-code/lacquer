import SwiftUI
import UniformTypeIdentifiers

/// The workspace's Extras tab: the bonus films on a disc, in menu order.
struct ExtrasEditor: View {
    let jobID: UUID
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var isDropTargeted = false

    var body: some View {
        if let job = coordinator.jobs.first(where: { $0.id == jobID }) {
            let editable = job.status.isEditable
            VStack(alignment: .leading, spacing: 0) {
                if editable, let need = ExtrasNeed(job: job, settings: coordinator.settings) {
                    Callout(mark: job.extras.isEmpty ? .info : .caution, text: need.text) {
                        Button(need.fix.title) { coordinator.apply(need.fix, to: jobID) }.help(need.fix.help)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                }
                if editable, !job.offlineExtras.isEmpty {
                    Callout(mark: .caution, text: offlineText(job.offlineExtras)) {
                        Button(PlanFix.dropOfflineExtras.title) { coordinator.apply(.dropOfflineExtras, to: jobID) }
                            .help(PlanFix.dropOfflineExtras.help)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                }
                if coordinator.readingExtras[jobID] != nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the new extras…").foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 18)
                }
                if job.extras.isEmpty {
                    empty(job)
                } else {
                    summary(job)
                    list(job)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            // Inside the window's own drop area, so it wins here.
            .modifier(ExtrasDrop(isEnabled: editable, isTargeted: $isDropTargeted) { urls in
                Task { await coordinator.addExtras(urls, to: jobID) }
            })
            .overlay {
                if isDropTargeted { DropHint(text: "Add as extras on \(job.name)") }
            }
        }
    }

    private func offlineText(_ extras: [OfflineExtra]) -> String {
        func note(_ isUnreadable: Bool, _ what: String, _ then: String) -> String? {
            let names = extras.filter { $0.isUnreadable == isUnreadable }.map(\.saved.name)
            return names.isEmpty ? nil : "\(what): \(names.joined(separator: ", ")). \(then) to bring \(names.count == 1 ? "it" : "them") back."
        }
        return [note(false, "Not connected", "Connect the drive and open Lacquer again"),
                note(true, "Can't be read yet", "Once exporting is finished, open Lacquer again")]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private func empty(_ job: EncodeJob) -> some View {
        VStack(spacing: 6) {
            Text(job.status.isEditable ? "Drop trailers, deleted scenes or a making-of here" : "No extras")
                .font(.title3.weight(.semibold))
            if job.status.isEditable {
                Text("Each one gets its own picture and button on the menu's Extras page. They share the disc with the film.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 400)
                Button("Add Extras…") { coordinator.chooseExtras(for: job) }
                    .buttonStyle(PrimaryButtonStyle(isLarge: true))
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if job.status.isEditable && !isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            }
        }
        .padding(24)
    }

    private func summary(_ job: EncodeJob) -> some View {
        let cost = ExtrasCost(job: job, settings: coordinator.settings, capabilities: coordinator.capabilities)
        // The settings may have changed since this disc started.
        let text = job.status.isEditable ? cost.text
            : !job.startedWithExtras ? "Left off this disc."
            : job.menu?.includeExtras == false ? "On the disc, but its menu has no button for them." : "On the disc, opened from its menu."
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(job.extras.count == 1 ? "1 extra" : "\(job.extras.count) extras"), \(formatDuration(cost.duration))")
                    .font(.headline)
                Text(text)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .monospacedDigit()
            Spacer(minLength: 0)
            if job.status.isEditable {
                Button("Add Extras…") { coordinator.chooseExtras(for: job) }
                    .help("Add more bonus films (⇧⌘E), or drop them on the list")
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func list(_ job: EncodeJob) -> some View {
        List {
            ForEach(job.extras) { extra in
                ExtraRow(extra: extra, editable: job.status.isEditable,
                         index: job.extras.firstIndex(of: extra) ?? 0, count: job.extras.count,
                         change: { action, key, change in
                             var extras = job.extras
                             guard let i = extras.firstIndex(where: { $0.id == extra.id }) else { return }
                             change(&extras[i])
                             coordinator.setExtras(extras, for: jobID, action: action, merging: key)
                         },
                         move: { offset in
                             guard let i = job.extras.firstIndex(of: extra) else { return }
                             move(job, [i], offset < 0 ? i + offset : i + offset + 1)
                         },
                         remove: {
                             coordinator.setExtras(job.extras.filter { $0.id != extra.id }, for: jobID, action: "Remove Extra")
                         })
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.visible)
            }
            .onMove(perform: job.status.isEditable ? { move(job, $0, $1) } : nil)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 16)
    }

    private func move(_ job: EncodeJob, _ source: IndexSet, _ destination: Int) {
        var extras = job.extras
        extras.move(fromOffsets: source, toOffset: destination)
        coordinator.setExtras(extras, for: jobID, action: "Reorder Extras")
    }
}

/// What stands between a disc's extras and its viewers.
enum ExtrasNeed: Equatable {
    case disc, menu, button

    init?(job: EncodeJob, settings: EncodeSettings) {
        if settings.outputMode == .m2tsOnly { self = .disc }
        else if job.menu == nil { self = .menu }
        else if job.menu?.includeExtras == false { self = .button }
        else { return nil }
    }

    var text: String {
        switch self {
        case .disc: return "Extras need a whole disc. The output is set to an M2TS file, which holds the film alone."
        case .menu: return "Viewers open extras from the disc's menu, and this disc doesn't have one."
        case .button: return "The Extras button is turned off on this disc's menu, so viewers can't get to these."
        }
    }

    var fix: PlanFix {
        switch self {
        case .disc: return .useBDMVFolder
        case .menu: return .addMenu
        case .button: return .showExtrasButton
        }
    }
}

/// What a disc's extras take from its film.
struct ExtrasCost: Equatable {
    var duration: Double
    var bytes: Int64
    var bitrateWithout: Int
    var bitrateWith: Int

    init(job: EncodeJob, settings: EncodeSettings, capabilities: BluRayEncoder.Capabilities) {
        var alone = job
        alone.extras = []
        let with = EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: capabilities)
        let without = EncodePlan.make(EncodeRequest(job: alone, settings: settings), capabilities: capabilities)
        duration = job.extras.map(\.mediaInfo.duration).reduce(0, +)
        bytes = with.extrasBytes
        bitrateWithout = without.videoBitrate
        bitrateWith = with.videoBitrate
    }

    var text: String {
        if bytes == 0 { return "Left off the disc for now." }
        let size = "They take \(formatGB(bytes))."
        if formatMbps(bitrateWith) == formatMbps(bitrateWithout) {
            return size + " The film keeps its full \(formatMbps(bitrateWith))."
        }
        return size + " The film's video goes from \(formatMbps(bitrateWithout)) to \(formatMbps(bitrateWith)) to make room."
    }
}

private struct ExtrasDrop: ViewModifier {
    let isEnabled: Bool
    @Binding var isTargeted: Bool
    let add: @MainActor ([URL]) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                FileDrop.urls(from: providers, then: add)
                return true
            }
        } else {
            content
        }
    }
}

private struct ExtraRow: View {
    let extra: DiscExtra
    let editable: Bool
    let index: Int
    let count: Int
    let change: (_ action: String, _ key: String?, (inout DiscExtra) -> Void) -> Void
    let move: (Int) -> Void
    let remove: () -> Void
    @State private var choosingFrame = false

    var body: some View {
        HStack(spacing: 14) {
            if editable {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .help("Drag to change the order on the menu")
                    .accessibilityHidden(true)
            }
            picture
            VStack(alignment: .leading, spacing: 6) {
                if editable {
                    TextField("Name", text: Binding(
                        get: { extra.name },
                        set: { name in change("Rename Extra", "extraName-\(extra.id)") { $0.name = name } }
                    ), prompt: Text("Name on the menu"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 380)
                } else {
                    Text(extra.name).fontWeight(.medium)
                }
                HStack(spacing: 10) {
                    Text(verbatim: "\(formatDuration(extra.mediaInfo.duration)), \(extra.mediaInfo.width)×\(extra.mediaInfo.height), \(VideoStandard.formatRate(extra.mediaInfo.frameRate)) fps")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .help(extra.url.path)
                    if extra.mediaInfo.audioOptions.count > 1 {
                        Picker("Audio for \(extra.name)", selection: Binding(
                            get: { extra.audioSource },
                            set: { source in change("Change Extra's Audio", nil) { $0.audioSource = source } }
                        )) {
                            ForEach(extra.mediaInfo.audioOptions) { Text($0.label).tag($0.source) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(maxWidth: 240)
                        .disabled(!editable)
                        .help("Which soundtrack goes on the disc")
                    }
                }
                .font(.callout)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if editable { RemoveButton(label: "Remove \(extra.name)", action: remove) }
        }
        .padding(.vertical, 10)
        .contextMenu {
            if editable {
                Button("Choose Picture…") { choosingFrame = true }
                Divider()
                Button("Move Up") { move(-1) }.disabled(index == 0)
                Button("Move Down") { move(1) }.disabled(index == count - 1)
                Divider()
                Button("Remove", action: remove)
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([extra.url]) }
        }
    }

    private var picture: some View {
        Button { choosingFrame = true } label: {
            FilmStill(film: extra.url, info: extra.mediaInfo, seconds: extra.frameSeconds, pixelWidth: 320)
                .frame(width: 128)
                .overlay(alignment: .bottomTrailing) {
                    if editable {
                        Image(systemName: "photo")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.6)))
                            .padding(5)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(!editable)
        .help("Choose the picture for its button on the menu")
        .accessibilityLabel("Choose picture for \(extra.name)")
        .popover(isPresented: $choosingFrame, arrowEdge: .trailing) {
            ExtraFramePicker(extra: extra) { frame in
                change("Change Extra's Picture", "extraFrame-\(extra.id)") { $0.frame = frame }
            }
        }
    }
}

/// Scrubs through an extra to choose its picture.
struct ExtraFramePicker: View {
    let extra: DiscExtra
    let choose: (Double?) -> Void
    /// The frame drawn. It trails the slider, so a fast drag doesn't ask
    /// for every frame it passes.
    @State private var shown: Double?

    private var last: Double { max(0.1, extra.mediaInfo.pictureDuration - 0.5) }

    var body: some View {
        let seconds = extra.frameSeconds
        VStack(alignment: .leading, spacing: 10) {
            FilmStill(film: extra.url, info: extra.mediaInfo, seconds: shown ?? seconds, pixelWidth: 960)
                .frame(width: 440)
            Slider(value: Binding(get: { seconds }, set: { choose($0) }), in: 0...last) { Text("Picture") }
                .labelsHidden()
                .accessibilityValue(formatDuration(seconds))
            HStack(spacing: 8) {
                Button { choose(max(0, seconds - 1)) } label: { Image(systemName: "chevron.left") }
                    .help("Back one second")
                    .accessibilityLabel("Back one second")
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button { choose(min(last, seconds + 1)) } label: { Image(systemName: "chevron.right") }
                    .help("Forward one second")
                    .accessibilityLabel("Forward one second")
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Text("\(formatDuration(seconds)) of \(formatDuration(extra.mediaInfo.duration))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                Button("Automatic") { choose(nil) }
                    .disabled(extra.frame == nil)
                    .help("Use the frame a quarter of the way in")
            }
        }
        .padding(14)
        .tint(LacquerStyle.accent)
        .task(id: seconds) {
            try? await Task.sleep(nanoseconds: 90_000_000)
            if !Task.isCancelled { shown = seconds }
        }
    }
}
