import SwiftUI

/// The workspace's Chapters tab: the film, its chapters, and a timeline.
struct ChaptersEditor: View {
    let jobID: UUID
    @Binding var listWasClicked: Bool
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        if let job = coordinator.jobs.first(where: { $0.id == jobID }) {
            // A new disc gets a new player; the old one stops with its view.
            ChaptersWorkspace(model: ChaptersModel(job: job, coordinator: coordinator), listWasClicked: $listWasClicked).id(jobID)
        }
    }
}

struct ChaptersWorkspace: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @StateObject private var model: ChaptersModel
    @Binding private var listWasClicked: Bool
    /// The chapter whose name is being typed, by its id.
    @FocusState private var naming: Int?
    @State private var isFilling = false
    @State private var isShowingKeys = false
    @State private var isDropTargeted = false
    @State private var importing: ImportText?

    struct ImportText: Identifiable {
        let id = UUID()
        var text: String
    }

    init(model: @autoclosure @escaping () -> ChaptersModel, listWasClicked: Binding<Bool> = .constant(false)) {
        _model = StateObject(wrappedValue: model())
        _listWasClicked = listWasClicked
    }

    var body: some View {
        let list = model.list, ids = model.ids, isEditable = model.isEditable
        GeometryReader { geo in
            VStack(spacing: 0) {
                header(list, isEditable)
                Divider()
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        viewer
                        transport(isEditable)
                    }
                    Divider()
                    Group {
                        if list.isEmpty {
                            empty(isEditable)
                        } else {
                            ChaptersList(model: model, list: list, ids: ids, isEditable: isEditable, naming: $naming)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    // Makes the list shorter; laid over it, the message can
                    // hide the very chapter it's about.
                    .safeAreaInset(edge: .bottom, spacing: 0) { notice }
                    // Last, or the message makes the column wider. In the
                    // smallest window the play controls need the room more.
                    .frame(width: min(440, max(min(324, geo.size.width - 388), geo.size.width * 0.38)))
                }
                Divider()
                ChaptersTimeline(model: model, list: list, ids: ids, isEditable: isEditable)
                    .padding(.leading, 15)
                    .padding(.trailing, 8)
                    .padding(.vertical, 6)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .background(ChapterKeyListener(listWasClicked: $listWasClicked, onKey: press, onPress: model.pressBegan,
                                       onRelease: model.pressEnded, onClose: model.player.close))
        .overlay {
            if isDropTargeted { DropHint(text: "Import a chapter list, or add films as new discs") }
        }
        .onDrop(of: [.fileURL], delegate: ChapterFileDrop(isTargeted: $isDropTargeted, openList: openFile) { films in
            Task { await coordinator.loadInputs(films) }
        })
        .sheet(item: $importing) { request in
            ChaptersImportSheet(model: model, text: request.text) { importing = nil }
        }
        .tint(LacquerStyle.accent)
        .onAppear { model.player.open(ffmpeg: coordinator.tools?.ffmpeg, canTonemap: coordinator.capabilities.canTonemapHDR) }
        .onDisappear { model.player.close() }
        .onChange(of: list) { _ in model.updateCurrent() }
    }

    // MARK: - Header

    private func header(_ list: [DiscChapter], _ isEditable: Bool) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(list.isEmpty ? "No chapters" : list.count == 1 ? "1 chapter" : "\(list.count) chapters")
                    .font(.headline)
                HStack(spacing: 5) {
                    Text(source(isEditable))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if isEditable, !model.isFollowing {
                        Button("Use the Every Disc Setting") { model.followQueue() }
                            .buttonStyle(.borderless)
                            .foregroundStyle(LacquerStyle.accent)
                            .fixedSize()
                            .help("Drop this disc's own chapters and use the setting for every disc: \(model.queueSetting)")
                    }
                }
                .font(.callout)
            }
            Spacer(minLength: 8)
            Group {
                Button("Fill…") { isFilling = true }
                    .help("Make a set of chapters in one go")
                    .popover(isPresented: $isFilling, arrowEdge: .bottom) {
                        ChaptersFillPanel(model: model) { isFilling = false }
                    }
                Button("Import…") { importing = ImportText(text: "") }
                    .help("Paste a list, or bring in markers from Resolve or Premiere")
            }
            .disabled(!isEditable)
            Menu {
                Button("Copy with Timecode") { model.copy(frames: true) }.disabled(list.isEmpty)
                Button("Copy for a Video Description") { model.copy(frames: false) }.disabled(list.isEmpty)
                Divider()
                Button("Keyboard Shortcuts") { isShowingKeys = true }
                Divider()
                Button("Remove All Chapters") { model.removeAll() }.disabled(!isEditable || list.isEmpty)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .tint(.secondary)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More")
            .popover(isPresented: $isShowingKeys, arrowEdge: .bottom) { ChaptersKeysPanel() }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    private func source(_ isEditable: Bool) -> String {
        guard isEditable else {
            return "This disc has started, so its chapters can't change."
        }
        return model.isFollowing ? "From the Every Disc setting: \(model.queueSetting). Changes here are for this disc."
                                 : "For this disc only."
    }

    // MARK: - Player

    private var viewer: some View {
        FilmPicture(player: model.player)
            .overlay(alignment: .bottom) { PlayerNote(player: model.player) }
            .contentShape(Rectangle())
            .onTapGesture {
                naming = nil
                model.player.togglePlay()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func transport(_ isEditable: Bool) -> some View {
        TransportBar(model: model, player: model.player, isEditable: isEditable) {
            naming = nil
            model.add()
        }
    }

    // MARK: - No chapters

    private func empty(_ isEditable: Bool) -> some View {
        VStack(spacing: 14) {
            VStack(spacing: 4) {
                Text("No chapters").font(.title3.weight(.semibold))
                Text(isEditable ? "Viewers can't skip between scenes, and the menu has no scene page. Play the film and press M at each scene, or start from a set."
                                : "This disc has none.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isEditable {
                VStack(spacing: 8) {
                    if !model.info.chapters.isEmpty {
                        wide("Use the \(model.info.chapters.count) in the File") { model.fillFromFile() }
                    }
                    wide("Every \(model.fillMinutes) Minutes") { model.fillEvery() }
                    wide("Import a List…") { importing = ImportText(text: "") }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func wide(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(width: 170) }.controlSize(.large)
    }

    // MARK: - Messages

    @ViewBuilder
    private var notice: some View {
        if let notice = model.notice {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: notice.isProblem ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(notice.isProblem ? .orange : .secondary)
                    .accessibilityHidden(true)
                Text(notice.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { model.dismissNotice() } label: { Image(systemName: "xmark").font(.caption) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss")
            }
            .font(.callout)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            .padding(10)
        }
    }

    // MARK: - Keys and files

    private func press(_ key: ChapterKey) {
        let second = model.timecode.nominal
        switch key {
        case .playPause: model.player.togglePlay()
        case .pause: model.player.pause()
        case .shuttle(let direction): model.player.shuttle(direction)
        case .step(let frames): model.player.step(frames)
        case .second(let count): model.player.step(count * second)
        case .previous: model.goToPrevious()
        case .next: model.goToNext()
        case .start: model.player.seek(to: 0)
        case .end: model.player.seek(to: model.info.pictureDuration)
        case .add: model.add()
        case .delete: if let i = model.current { model.delete(i) }
        case .rename: if let i = model.current, model.isEditable, model.ids.indices.contains(i) { naming = model.ids[i] }
        case .nudge(let frames): model.nudge(frames)
        case .nudgeSecond(let count): model.nudge(count * second)
        case .zoomIn: model.timeline.zoom(to: model.timeline.zoom * 2, around: model.player.clock.time)
        case .zoomOut: model.timeline.zoom(to: model.timeline.zoom / 2, around: model.player.clock.time)
        }
    }

    private func openFile(_ url: URL) {
        guard model.isEditable else { return model.say(ChaptersModel.hasStarted, isProblem: true) }
        Task {
            switch await ChapterFile.text(of: url) {
            case .success(let text): importing = ImportText(text: text)
            case .failure(let error): model.say("\(url.lastPathComponent): \(error.localizedDescription)", isProblem: true)
            }
        }
    }
}

/// Why the film doesn't play, when it can't.
private struct PlayerNote: View {
    @ObservedObject var player: FilmPlayer

    var body: some View {
        if let text {
            Text(text)
                .font(.caption)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.7)))
                .padding(10)
        }
    }

    private var text: String? {
        switch player.source {
        case .stills: return "macOS can't play this format, so you see still pictures and hear no sound."
        case .missing: return "The film isn't where it was. Is its drive connected?"
        case .opening, .video: return nil
        }
    }
}

// MARK: - Transport

/// Play controls, the time, and Add Chapter next to them.
private struct TransportBar: View {
    let model: ChaptersModel
    @ObservedObject var player: FilmPlayer
    let isEditable: Bool
    let add: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                button("backward.end.fill", "Previous Chapter", "Previous chapter (↑)") { model.goToPrevious() }
                button("backward.frame.fill", "Back One Frame", "Back one frame (←, or ⇧← for a second)") { player.step(-1) }
                button(player.isPlaying ? "pause.fill" : "play.fill", player.isPlaying ? "Pause" : "Play",
                       player.isPlaying ? "Pause (Space or K)" : "Play (Space, or L; J goes backwards)", size: 17) { player.togglePlay() }
                button("forward.frame.fill", "Forward One Frame", "Forward one frame (→, or ⇧→ for a second)") { player.step(1) }
                button("forward.end.fill", "Next Chapter", "Next chapter (↓)") { model.goToNext() }
            }
            ClockField(clock: player.clock, model: model)
            if abs(player.rate) > 1 || player.rate < 0 {
                Text(verbatim: "\(Int(player.rate))×")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Speed \(Int(player.rate)) times")
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Button("Add Chapter", action: add).fixedSize()
                Button("Add", action: add).fixedSize().accessibilityLabel("Add Chapter")
            }
            .layoutPriority(1)
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!isEditable)
            .help("Add a chapter at the playhead (M)")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 44)
    }

    private func button(_ symbol: String, _ title: String, _ help: String, size: CGFloat = 13,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 28, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .help(help)
        .accessibilityLabel(title)
    }

    private struct ClockField: View {
        @ObservedObject var clock: FilmClock
        let model: ChaptersModel

        var body: some View {
            TimecodeField(time: model.timecode.string(at: clock.time), label: "Playhead timecode") { _, _ in
                model.goToTyped()
            } onDraft: { model.typedPlayhead = $0 }
                .font(.system(size: 15, weight: .medium).monospacedDigit())
                .frame(width: 98)
                .help("Click to type a time to go to")
        }
    }
}

// MARK: - Panels

/// Whole sets of chapters: every so often, evenly, or the file's own.
struct ChaptersFillPanel: View {
    @ObservedObject var model: ChaptersModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    Text("Every")
                    number($model.fillMinutes, 1...60, "Minutes between chapters")
                    Text(model.fillMinutes == 1 ? "minute" : "minutes")
                    fill("Fill Every \(model.fillMinutes) Minutes") { model.fillEvery() }
                }
                GridRow {
                    Text("Evenly into")
                    number($model.fillCount, 2...99, "Number of chapters")
                    Text("chapters")
                    fill("Fill Evenly into \(model.fillCount)") { model.fillEvenly() }
                }
                if !model.info.chapters.isEmpty {
                    GridRow {
                        Text("The \(model.info.chapters.count) already in the film's file").gridCellColumns(3)
                        fill("Use Chapters in the File", title: "Use") { model.fillFromFile() }
                    }
                }
            }
            Text("Takes the place of the chapters here now. Undo brings them back.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .fixedSize()
        .tint(LacquerStyle.accent)
    }

    private func number(_ value: Binding<Int>, _ range: ClosedRange<Int>, _ label: String) -> some View {
        HStack(spacing: 2) {
            TextField("", value: Binding(get: { value.wrappedValue },
                                         set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 44)
                .accessibilityLabel(label)
            Stepper(label, value: value, in: range).labelsHidden()
        }
    }

    private func fill(_ label: String, title: String = "Fill", _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            close()
        } label: {
            Text(title).frame(minWidth: 26)
        }
        .accessibilityLabel(label)
    }
}

struct ChaptersKeysPanel: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(ChapterKey.help, id: \.keys) { row in
                GridRow {
                    Text(verbatim: row.keys).font(.callout.weight(.medium)).gridColumnAlignment(.trailing)
                    Text(row.does).foregroundStyle(.secondary)
                }
            }
        }
        .font(.callout)
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard shortcuts")
    }
}
