import SwiftUI

/// The words on the menu, and the letters they're set in.
struct TextSection: View {
    @ObservedObject var model: StudioModel
    let template: MenuTemplate
    let edits: MenuEdits

    @AppStorage("menuStudio.showsWording") private var showsWording = false
    @State private var isArtTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                InspectorHeading("Title")
                TextField("Title", text: edits.binding(\.title, "Change Title", merging: "title"), prompt: Text("Title"), axis: .vertical)
                    .lineLimit(1...3)
                    .disabled(template.look.titleArt != nil)
                TextField("Subtitle", text: edits.binding(\.subtitle, "Change Subtitle", merging: "subtitle"),
                          prompt: Text("Subtitle, such as a year or a director"), axis: .vertical)
                    .lineLimit(1...2)
                titleArt
                SliderRow(title: "Title size", readout: "\(Int((template.look.titleScale * 100).rounded()))%",
                          value: edits.binding(\.look.titleScale, "Change Title Size", merging: "title size"),
                          range: MenuLook.titleScaleRange, isChanged: template.look.titleScale != 1) {
                    edits.change("Reset Title Size") { $0.look.titleScale = 1 }
                }
                .padding(.top, 4)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                InspectorHeading("Fonts")
                FontRow(title: "Title", what: "title font", standard: standardFamily(\.titleFont),
                        family: edits.binding(\.look.titleFont, "Change Title Font", merging: "title font"))
                FontRow(title: "Buttons", what: "button font", standard: standardFamily(\.buttonFont),
                        family: edits.binding(\.look.bodyFont, "Change Button Font", merging: "body font"))
            }
            Divider()
            wording
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Position")
                    InspectorNote(template.placement.isDefault ? "Where the style has it. Drag on the picture to move it." : "Moved.")
                }
                Spacer(minLength: 4)
                Button("Reset Position") { edits.change("Reset Position") { $0.placement = MenuPlacement() } }
                    .controlSize(.small)
                    .disabled(template.placement.isDefault)
            }
        }
    }

    // MARK: Title art

    @ViewBuilder
    private var titleArt: some View {
        if let path = template.look.titleArt {
            FileRow(path: path, isMissing: model.missing.contains { $0.use == .titleArt }, onChoose: chooseArt) {
                edits.change("Remove Title Art") { $0.look.titleArt = nil }
            }
            InspectorNote("This picture is shown in place of the title.")
        } else {
            Button(action: chooseArt) {
                Text("Use a Picture of the Title…").frame(maxWidth: .infinity)
            }
            .controlSize(.small)
            .overlay {
                if isArtTarget {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(LacquerStyle.accent, lineWidth: 2)
                }
            }
            .help("A PNG with a clear background, such as the film's own title. Choose it, or drop it here.")
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first(where: { $0.pathExtension.lowercased() == "png" }) else {
                    model.say("Title art has to be a PNG.", isProblem: true)
                    return false
                }
                edits.use(url, "Add Title Art") { $0.look.titleArt = url.path }
                return true
            } isTargeted: { isArtTarget = $0 }
        }
    }

    private func chooseArt() {
        guard let url = StudioFiles.choose([.png], message: "Choose a PNG of the title with a clear background.") else { return }
        edits.use(url, template.look.titleArt == nil ? "Add Title Art" : "Change Title Art") { $0.look.titleArt = url.path }
    }

    private func standardFamily(_ path: KeyPath<MenuStyle, MenuFont>) -> String {
        let name = CTFontCopyFamilyName(MenuStyle.style(for: template.style)[keyPath: path].ctFont()) as String
        // The system's own fonts have names that aren't for showing.
        guard name.hasPrefix(".") else { return name }
        return name.contains("NewYork") || name.contains("New York") ? "New York" : "San Francisco"
    }

    // MARK: Wording

    private var wording: some View {
        VStack(alignment: .leading, spacing: 8) {
            InspectorHeading("Wording")
            HStack {
                Text("Language")
                Spacer()
                Picker("Language", selection: edits.binding(\.labels.language, "Change Language")) {
                    ForEach(MenuLabels.Language.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            DisclosureGroup(isExpanded: $showsWording) {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                    ForEach(MenuLabels.Key.allCases, id: \.self) { key in
                        let usual = template.labels.language.word(key)
                        GridRow {
                            Text(Self.name(of: key)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            TextField(Self.name(of: key), text: word(key), prompt: Text(usual)).labelsHidden()
                            ResetButton(isChanged: template.labels.custom[key.rawValue] != nil, what: "word (\(usual))") {
                                edits.change("Reset Wording") { $0.labels.set("", for: key) }
                            }
                        }
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack {
                    Text("Change the words")
                    if !template.labels.custom.isEmpty {
                        Text("\(template.labels.custom.count) changed").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { showsWording.toggle() }
            }
        }
    }

    private func word(_ key: MenuLabels.Key) -> Binding<String> {
        Binding { template.labels.custom[key.rawValue] ?? "" } set: { text in
            edits.change("Change Wording", merging: "label.\(key.rawValue)") { $0.labels.set(text, for: key) }
        }
    }

    static func name(of key: MenuLabels.Key) -> String {
        switch key {
        case .play: return "Play"
        case .scenes: return "Scenes"
        case .extras: return "Extras"
        case .subtitlesOn: return "Subtitles on"
        case .subtitlesOff: return "Subtitles off"
        case .mainMenu: return "Main menu"
        case .previous: return "Previous"
        case .next: return "Next"
        case .scene: return "Scene 1, 2…"
        }
    }
}
