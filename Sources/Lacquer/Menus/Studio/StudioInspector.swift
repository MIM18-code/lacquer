import SwiftUI

/// The settings beside the preview, one part at a time.
struct StudioInspector: View {
    @ObservedObject var model: StudioModel
    let job: EncodeJob
    let template: MenuTemplate
    let edits: MenuEdits
    let inputs: MenuInputs
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $model.section) {
                ForEach(StudioSection.allCases) {
                    Text($0.title).tag($0).help($0.fullTitle).accessibilityLabel($0.fullTitle)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .frame(height: 44)
            Divider()
            ScrollView {
                Group {
                    switch model.section {
                    case .style: 
                        StyleSection(model: model, job: job, template: template, edits: edits, inputs: inputs,
                                     designs: coordinator.designs)
                    case .background:
                        BackgroundSection(model: model, job: job, template: template, edits: edits)
                            .disabled(!job.status.isEditable)
                    case .text:
                        TextSection(model: model, template: template, edits: edits).disabled(!job.status.isEditable)
                    case .pages:
                        PagesSection(model: model, job: job, template: template, edits: edits, inputs: inputs)
                            .disabled(!job.status.isEditable)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Each section starts at its top.
            .id(model.section)
        }
    }
}

// MARK: - Shared pieces

struct InspectorHeading: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
    }
}

struct InspectorNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Goes back to the style's own setting. Keeps its place when there's
/// nothing to undo, so rows don't jump.
struct ResetButton: View {
    let isChanged: Bool
    let what: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Reset \(what)", systemImage: "arrow.uturn.backward")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .help("Back to the style's own \(what)")
        .opacity(isChanged ? 1 : 0)
        .disabled(!isChanged)
        .accessibilityHidden(!isChanged)
    }
}

/// A name, its value, and the slider under them.
struct SliderRow: View {
    let title: String
    let readout: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isChanged = false
    var help = ""
    var reset: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title)
                Spacer(minLength: 4)
                if let reset { ResetButton(isChanged: isChanged, what: title.lowercased(), action: reset) }
                Text(readout).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(readout)
        }
        .help(help)
    }
}

/// A point in the film (or another file): a slider to get near it, and a
/// field and steps to land on it.
struct TimeRow: View {
    let title: String
    @Binding var seconds: Double
    let duration: Double

    @State private var typed: String?
    @FocusState private var isTyping: Bool
    private var latest: Double { max(0, duration - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                Spacer(minLength: 4)
                TextField(title, text: Binding { typed ?? MenuWords.clock(seconds) } set: { typed = $0 })
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 70)
                    .focused($isTyping)
                    .onSubmit(commit)
                    .onChange(of: isTyping) { if !$0 { commit() } }
                    .help("Hours, minutes and seconds")
                Stepper(title, value: Binding { seconds } set: { seconds = min(max(0, $0), latest) }, step: 1)
                    .labelsHidden()
                    .help("One second at a time")
            }
            Slider(value: $seconds, in: 0...max(1, latest)) { Text(title) }
                .labelsHidden()
                .controlSize(.small)
                .accessibilityValue(MenuWords.clock(seconds))
        }
    }

    private func commit() {
        if let typed, let time = MenuWords.seconds(from: typed) { seconds = min(time, latest) }
        typed = nil
    }
}

/// A chosen file: its name, and a way to choose another or do without.
struct FileRow: View {
    let path: String
    let isMissing: Bool
    let onChoose: () -> Void
    var onRemove: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if isMissing {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Missing")
            }
            Text((path as NSString).lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
                .help(path)
            Spacer(minLength: 4)
            Button("Choose…", action: onChoose)
            if let onRemove {
                Button(action: onRemove) { Label("Remove", systemImage: "xmark") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Do without it")
            }
        }
        .controlSize(.small)
    }
}

// MARK: - Scenes and extras

struct PagesSection: View {
    @ObservedObject var model: StudioModel
    let job: EncodeJob
    let template: MenuTemplate
    let edits: MenuEdits
    let inputs: MenuInputs
    @EnvironmentObject private var coordinator: EncodeCoordinator

    private var chapters: Int { inputs.content.chapters.count }
    private var extras: Int { inputs.content.extras.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                InspectorHeading("Buttons")
                toggle("Scenes", \.includeScenes, "Change Buttons", works: chapters >= 2,
                       note: chapters >= 2 ? "\(chapters) scenes to pick from." : "Needs two or more chapters.",
                       link: ("Edit Chapters", .chapters))
                toggle("Extras", \.includeExtras, "Change Buttons", works: extras > 0,
                       note: extras > 0 ? "\(extras) \(extras == 1 ? "extra" : "extras") on this disc." : "Add a trailer or bonus film first.",
                       link: (extras > 0 ? "Edit Extras" : "Add Extras", .extras))
                toggle("Subtitles On and Off", \.includeSubtitles, "Change Buttons", works: inputs.content.hasSubtitles,
                       note: inputs.content.hasSubtitles ? "Subtitles start turned off." : "Needs a subtitle file (.srt).",
                       link: (inputs.content.hasSubtitles ? "Change Subtitles" : "Add Subtitles", .disc))
            }
            if template.includeScenes && chapters >= 2 || template.includeExtras && extras > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    InspectorHeading("Page layout")
                    HStack {
                        Text("Pictures across")
                        Spacer()
                        Picker("Pictures across", selection: edits.binding(\.scenePages.columns, "Change Page Layout")) {
                            ForEach(Array(ScenePageSettings.columnRange), id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    HStack {
                        Text("Rows")
                        Spacer()
                        Picker("Rows", selection: edits.binding(\.scenePages.rows, "Change Page Layout")) {
                            ForEach(Array(ScenePageSettings.rowRange), id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                    Toggle("Show times after the names", isOn: edits.binding(\.scenePages.showTimes, "Change Page Layout"))
                    InspectorNote(pageCountText)
                }
            }
        }
    }

    private var pageCountText: String {
        let count = max(0, (model.plan?.pages.count ?? 1) - 1)
        return "\(count) \(count == 1 ? "page" : "pages") besides the main menu. Scene names and pictures are set under Chapters."
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<MenuTemplate, Bool>, _ action: String, works: Bool,
                        note: String, link: (String, WorkspaceTab)) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Off and grey when the disc can't have it, whatever was asked for.
            Toggle(title, isOn: works ? edits.binding(path, action) : .constant(false)).disabled(!works)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                InspectorNote(note)
                Button(link.0) { coordinator.tab = link.1 }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .fixedSize()
            }
            .padding(.leading, 20)
        }
    }
}
