import SwiftUI

/// Paste a list or bring in a file, and see the chapters it makes before
/// anything changes.
struct ChaptersImportSheet: View {
    @ObservedObject var model: ChaptersModel
    @State var text: String
    let close: () -> Void

    /// Typed by the person; nil works it out from the list.
    @State private var start: String?
    @State private var replaces = true
    @State private var fileProblem: String?
    @FocusState private var isTyping: Bool

    private var result: Result<ChapterImport.Reading, Error> {
        Result { try ChapterImport.read(text, frameRate: model.info.frameRate, duration: model.info.pictureDuration, start: start) }
    }
    private var hasOwn: Bool { !model.isFollowing && model.list.count > 1 }
    private var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }

    var body: some View {
        let result = result
        let reading = try? result.get()
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Import Chapters").font(.headline)
                Spacer()
                Button("Choose File…", action: chooseFile)
                    .help("A text, CSV, EDL, XML or RTF file. You can also drop one on the Chapters tab.")
            }
            HStack(spacing: 6) {
                Text("Paste a list with a time on each line, or choose a marker export.")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("Timeline starts at")
                TimecodeField(time: start ?? reading?.start ?? "00:00:00:00", label: "Timecode the timeline starts at") { typed, _ in start = typed }
                    .monospacedDigit()
                    .frame(width: 74)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                    .help("Taken off every time in the list. Resolve timelines usually start at 01:00:00:00.")
            }
            .font(.callout)
            HStack(spacing: 12) {
                source
                preview(result)
            }
            messages(result)
            Divider()
            HStack(spacing: 12) {
                if hasOwn {
                    Picker("Chapters here now", selection: $replaces) {
                        Text("Replace the \(model.list.count) here now").tag(true)
                        Text("Add to them").tag(false)
                    }
                    .pickerStyle(.radioGroup)
                    .horizontalRadioGroupLayout()
                    .labelsHidden()
                }
                Spacer(minLength: 8)
                Button("Cancel", role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(actionTitle(reading)) {
                    guard let reading else { return }
                    model.bringIn(reading.chapters, replacing: replaces || !hasOwn)
                    close()
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(reading?.chapters.isEmpty ?? true)
            }
        }
        .padding(20)
        .frame(width: 700, height: 500)
        .tint(LacquerStyle.accent)
        .onAppear {
            isTyping = true
            model.player.pause()
        }
    }

    private func actionTitle(_ reading: ChapterImport.Reading?) -> String {
        switch reading?.chapters.count ?? 0 {
        case 0: return "Import"
        case 1: return "Import 1 Chapter"
        case let n: return "Import \(n) Chapters"
        }
    }

    private var source: some View {
        TextEditor(text: $text)
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .focused($isTyping)
            .padding(6)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(verbatim: "0:00 Opening\n12:30 The Harbor\n01:02:10:12 Storm")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 11)
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .modifier(Pane())
            .accessibilityLabel("Chapter list to import")
    }

    private func preview(_ result: Result<ChapterImport.Reading, Error>) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                if let chapters = try? result.get().chapters, !chapters.isEmpty {
                    ForEach(chapters.indices, id: \.self) { i in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(verbatim: model.timecode.string(at: chapters[i].time))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(verbatim: chapters[i].name.isEmpty ? "No name" : chapters[i].name)
                                .foregroundStyle(chapters[i].name.isEmpty ? .secondary : .primary)
                                .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    Text("The chapters found show here.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
        }
        .modifier(Pane())
    }

    private struct Pane: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        }
    }

    // MARK: What went wrong, what was left out

    @ViewBuilder
    private func messages(_ result: Result<ChapterImport.Reading, Error>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let fileProblem {
                message(fileProblem, isProblem: true)
            } else if !isEmpty {
                switch result {
                case .failure(let error): message(error.localizedDescription, isProblem: true)
                case .success(let reading):
                    ForEach(Array(reading.problems.prefix(2).enumerated()), id: \.offset) { _, p in
                        message("Line \(p.line): \(p.reason)", isProblem: true)
                    }
                    if reading.problems.count > 2 {
                        message("\(reading.problems.count - 2) more lines can't be used. The rest still import.", isProblem: true)
                    }
                    if !reading.notes.isEmpty { message(reading.notes.joined(separator: " "), isProblem: false) }
                }
            }
        }
    }

    private func message(_ text: String, isProblem: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(isProblem ? .orange : .secondary)
                .accessibilityLabel(isProblem ? "Problem" : "Note")
            Text(verbatim: text)
                .foregroundStyle(isProblem ? .primary : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }

    // MARK: Files

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ChapterFile.types
        panel.prompt = "Open"
        panel.message = "Choose a chapter list or a marker export"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            switch await ChapterFile.text(of: url) {
            case .success(let new):
                text = new
                start = nil
                fileProblem = nil
            case .failure(let error): fileProblem = error.localizedDescription
            }
        }
    }
}
