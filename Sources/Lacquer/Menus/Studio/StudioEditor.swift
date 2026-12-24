import SwiftUI
import UniformTypeIdentifiers

/// How the studio opens. The app always starts plain; `--snapshot` asks for
/// particular states.
struct StudioOpening {
    var section: StudioSection = .style
    var page = 0
    var mode: StudioMode = .edit
    var selection: MenuGroup?
}

/// The editor for a disc that has a menu: preview, filmstrip, inspector.
struct StudioEditor: View {
    let job: EncodeJob
    let template: MenuTemplate
    let ffmpeg: URL
    let opening: StudioOpening

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @StateObject private var model = StudioModel()
    @AppStorage("menuStudio.hidesInspector") private var hidesInspector = false
    @State private var showSafeAreas = false

    private var edits: MenuEdits { MenuEdits(coordinator: coordinator, jobID: job.id) }
    private var isEditable: Bool { job.status.isEditable }
    private var inputs: MenuInputs { MenuInputs(job: job, template: template, coordinator: coordinator) }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    StudioBar(model: model, motion: model.motion, template: template, isEditable: isEditable,
                              showSafeAreas: $showSafeAreas, hidesInspector: $hidesInspector,
                              onRemove: { coordinator.setMenu(nil, for: job.id, action: "Remove Menu") })
                    Divider()
                    stage
                    Divider()
                    StudioFilmstrip(model: model, inputs: inputs)
                }
                if !hidesInspector || model.mode == .tryIt {
                    Divider()
                    side.frame(width: geo.size.width < 860 ? 264 : 300)
                }
            }
        }
        .task(id: inputs) {
            model.filmTracks = job.audioSource
            model.update(inputs, ffmpeg: ffmpeg)
        }
        .onChange(of: job.audioSource) { model.filmTracks = $0 }
        .onChange(of: isEditable) { _ in model.editabilityChanged(inputs, ffmpeg: ffmpeg) }
        .onAppear {
            model.section = opening.section
            model.update(inputs, ffmpeg: ffmpeg)
            model.open(page: opening.page)
            if opening.mode == .tryIt { model.setMode(.tryIt) }
            if let selection = opening.selection { model.select(selection) }
        }
        .onDisappear { model.close() }
    }

    private var stage: some View {
        VStack(spacing: 8) {
            StudioNotes(job: job, model: model, edits: edits)
            VStack(spacing: 8) {
                StudioPreview(model: model, motion: model.motion, edits: edits, isEditable: isEditable,
                              showSafeAreas: showSafeAreas, onDropFiles: useDropped)
                StudioCaption(model: model, motion: model.motion, edits: edits, isEditable: isEditable)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var side: some View {
        if model.mode == .tryIt {
            RemotePanel(model: model, hasSubtitles: model.plan?.hasSubtitles ?? false)
        } else {
            StudioInspector(model: model, job: job, template: template, edits: edits, inputs: inputs)
        }
    }

    /// A picture or video becomes the background, a sound file the music.
    private func useDropped(_ urls: [URL]) -> Bool {
        guard let url = urls.first(where: { StudioFiles.kind(of: $0) != nil }), let kind = StudioFiles.kind(of: url) else {
            model.say("That file isn't a picture, a video or sound.", isProblem: true)
            return false
        }
        switch kind {
        case .image: edits.change("Change Background") { $0.setBackground(.imageFile(path: url.path)) }
        case .video: edits.change("Change Background") { $0.setBackground(.videoFile(path: url.path, start: 0)) }
        case .audio: edits.change("Change Music") { $0.music = .file(path: url.path, start: 0) }
        }
        model.section = .background
        return true
    }
}

// MARK: - The bar over the preview

private struct StudioBar: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var motion: MotionPreview
    let template: MenuTemplate
    let isEditable: Bool
    @Binding var showSafeAreas: Bool
    @Binding var hidesInspector: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Picker("Mode", selection: Binding { model.mode } set: { model.setMode($0) }) {
                Text("Edit").tag(StudioMode.edit)
                Text("Try It").tag(StudioMode.tryIt)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Edit the menu, or use it with a remote as on a player")

            if template.loops { playback }
            Spacer(minLength: 0)

            if model.mode == .edit {
                BarToggle(title: "TV Safe Area", icon: "viewfinder", isOn: $showSafeAreas)
                    .help("Show the edges some TVs cut off. Text stays inside the inner line.")
                Menu {
                    Button("Remove Menu", role: .destructive, action: onRemove).disabled(!isEditable)
                } label: {
                    Label("More", systemImage: "ellipsis").frame(width: 28, height: 24)
                }
                .tint(.secondary)
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("Remove the menu. The disc then starts playing by itself.")
                BarToggle(title: "Settings", icon: "sidebar.right", isOn: Binding { !hidesInspector } set: { hidesInspector = !$0 })
                    .help(hidesInspector ? "Show the settings beside the preview" : "Hide the settings for a larger preview")
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .frame(height: 44)
    }

    @ViewBuilder
    private var playback: some View {
        if motion.state == .building {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Making the preview…").foregroundStyle(.secondary).lineLimit(1)
                Button("Cancel") { motion.stop() }
            }
        } else {
            Button {
                model.togglePlayback()
            } label: {
                Label(motion.isActive ? "Stop" : "Play", systemImage: motion.isActive ? "stop.fill" : "play.fill")
            }
            .disabled(model.motionRequest == nil)
            .help(motion.isActive ? "Go back to the still picture"
                  : model.motionRequest == nil ? "Nothing on this page moves. Open the main page to play it."
                  : "Play this page with its moving background and music")
        }
    }
}

/// A quiet icon that shows whether it's on.
private struct BarToggle: View {
    let title: String
    let icon: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .foregroundStyle(isOn ? LacquerStyle.accent : .secondary)
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(isOn ? 0.08 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Notes over the preview

/// Things that need doing before this menu can go on a disc.
private struct StudioNotes: View {
    let job: EncodeJob
    @ObservedObject var model: StudioModel
    let edits: MenuEdits
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        if !job.status.isEditable {
            note(job.status == .running ? "This disc is encoding, so its menu can't be changed."
                                        : "This disc is finished, so its menu can't be changed.", icon: "lock", tint: .secondary)
        } else if (job.startedOutputMode ?? coordinator.settings.outputMode) == .m2tsOnly {
            note("An M2TS file has no menu. Make a BDMV folder or ISO to use this one.",
                 icon: "exclamationmark.triangle.fill", tint: .orange)
        }
        if model.missing.count > 1 {
            note("\(model.missing.map(\.name).formatted()) aren't where they were. The disc needs them before it can be made.",
                 icon: "exclamationmark.triangle.fill", tint: .orange) {
                Button("Look Again") { model.retry() }.help("Check again, once the drive is connected")
            }
        } else if let file = model.missing.first {
            note(text(for: file), icon: "exclamationmark.triangle.fill", tint: .orange) {
                Button("Look Again") { model.retry() }
                    .help("Check again, once its drive is connected")
                if file.use != .film, job.status.isEditable {
                    Button("Choose Another…") { replace(file) }
                }
            }
        }
        if let problem = model.shown?.backgroundProblem {
            note("The background can't be opened, so a film frame stands in. \(problem)",
                 icon: "exclamationmark.triangle.fill", tint: .orange)
        } else if let problem = model.problem, model.missing.isEmpty {
            note("This page couldn't be drawn. \(problem)", icon: "exclamationmark.triangle.fill", tint: .orange) {
                Button("Try Again") { model.retry() }
            }
        }
    }

    private func text(for file: MenuFile) -> String {
        switch file.use {
        case .film: return "\(file.name) isn't where it was. Connect the drive it's on to see its pictures."
        case .background: return "\(file.name) isn't where it was, so a film frame stands in. The disc needs it before it can be made."
        case .titleArt: return "\(file.name) isn't where it was, so the title is shown as text. The disc needs it before it can be made."
        case .music: return "\(file.name) isn't where it was. The disc needs it before it can be made."
        }
    }

    private func replace(_ file: MenuFile) {
        switch file.use {
        case .film: break
        case .background:
            guard let url = StudioFiles.choose([.image, .movie], message: "Choose a picture or video for the background.") else { return }
            edits.change("Change Background") {
                $0.setBackground(StudioFiles.kind(of: url) == .video ? .videoFile(path: url.path, start: 0) : .imageFile(path: url.path))
            }
        case .titleArt:
            guard let url = StudioFiles.choose([.png], message: "Choose a PNG of the title.") else { return }
            edits.change("Change Title Art") { $0.look.titleArt = url.path }
        case .music:
            guard let url = StudioFiles.choose([.audio, .movie], message: "Choose music for the menu.") else { return }
            edits.change("Change Music") { $0.music = .file(path: url.path, start: 0) }
        }
    }

    private func note(_ text: String, icon: String, tint: Color) -> some View {
        note(text, icon: icon, tint: tint) { EmptyView() }
    }

    private func note(_ text: String, icon: String, tint: Color, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            HStack(spacing: 6) { actions() }.controlSize(.small).fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

// MARK: - The line under the preview

private struct StudioCaption: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var motion: MotionPreview
    let edits: MenuEdits
    let isEditable: Bool
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        HStack(spacing: 10) {
            if let notice = model.notice {
                Label(notice.text, systemImage: (notice.isProblem ? StatusMark.caution : .done).symbol)
                    .labelStyle(NoticeLabel(color: (notice.isProblem ? StatusMark.caution : .done).color))
                    .help(notice.text)
                if notice.canUndo(coordinator.undoStack) {
                    Button("Undo") {
                        coordinator.undo()
                        model.notice = nil
                    }
                }
            } else {
                Text(hint).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(hint)
            }
            Spacer(minLength: 0)
            if model.mode == .edit, isEditable, model.pageIndex == 0, !edits.template.placement.isDefault {
                Button("Reset Position") {
                    edits.change("Reset Position") { $0.placement = MenuPlacement() }
                }
                .help("Put the title and buttons back where the style has them")
                .fixedSize()
            }
        }
        .font(.callout)
        .controlSize(.small)
        .frame(height: 20)
    }

    private var hint: String {
        if case .failed(let why) = motion.state { return why }
        guard let page = model.currentPage, let plan = model.plan else { return "" }
        if model.mode == .tryIt {
            if model.remote.playing != nil { return "Top Menu brings the menu back, as on a player." }
            guard page.buttons.indices.contains(model.remote.selected) else { return "" }
            let button = page.buttons[model.remote.selected]
            return "\(MenuWords.label(of: button, content: model.content)): \(MenuWords.describe(button.action, plan: plan, content: model.content))"
        }
        guard isEditable else { return "Try It still works." }
        switch model.pageIndex == 0 ? model.selection : nil {
        case .title: return "Drag, or use the arrow keys. Click again to edit the text."
        case .buttons: return "Drag, or use the arrow keys."
        case nil where page.kind == .main: return "Drag the title or the buttons to move them. Drop a picture to use it."
        case nil: return "This page is laid out for you. Pages, on the right, sets what it shows."
        }
    }
}

private struct NoticeLabel: LabelStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(color)
            configuration.title.lineLimit(1)
        }
    }
}

// MARK: - Filmstrip

private struct StudioFilmstrip: View {
    @ObservedObject var model: StudioModel
    let inputs: MenuInputs
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array((model.plan?.pages ?? []).enumerated()), id: \.offset) { i, page in
                        cell(i, page).id(i)
                    }
                    if let missing = missingPages {
                        Button(missing.title) { coordinator.tab = missing.tab }
                            .buttonStyle(.borderless)
                            .help(missing.help)
                            .frame(height: 63)
                            .padding(.leading, 4)
                    }
                }
                .padding(.leading, 24)
                .padding(.trailing, 14)
                .padding(.vertical, 10)
            }
            .onChange(of: model.pageIndex) { proxy.scrollTo($0) }
        }
        .frame(height: 98)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu pages")
    }

    private func cell(_ i: Int, _ page: PlannedPage) -> some View {
        let selected = model.pageIndex == i
        return Button { model.open(page: i) } label: {
            VStack(spacing: 4) {
                MenuThumb(inputs, page: i, cornerRadius: 4)
                    .frame(width: 104)
                    .padding(2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(selected ? LacquerStyle.accent : .clear, lineWidth: 2)
                    )
                Text(MenuWords.name(of: page.kind))
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(MenuWords.name(of: page.kind)) page")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The way to a page this disc could have.
    private var missingPages: (title: String, tab: WorkspaceTab, help: String)? {
        if inputs.content.chapters.count < 2 {
            return ("Add Chapters for a Scenes Page", .chapters, "With two or more chapters the menu gets a page to pick them from")
        }
        return nil
    }
}

// MARK: - Files

enum StudioFiles {
    enum Kind { case image, video, audio }

    @MainActor
    static func kind(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .audio) { return .audio }
        return type.conforms(to: .movie) || EncodeCoordinator.videoExtensions.contains(url.pathExtension.lowercased()) ? .video : nil
    }

    @MainActor
    static func choose(_ types: [UTType], message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
