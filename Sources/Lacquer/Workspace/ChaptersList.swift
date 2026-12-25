import SwiftUI

/// The chapters in order: picture, name and time, all editable in place.
struct ChaptersList: View {
    @ObservedObject var model: ChaptersModel
    let list: [DiscChapter]
    let isEditable: Bool
    /// The name being typed.
    @FocusState.Binding var naming: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(list.indices, id: \.self) { i in
                        ChapterRow(model: model, index: i, chapter: list[i], isCurrent: i == model.current,
                                   canDelete: isEditable && model.marks.canDelete(i, in: list),
                                   isEditable: isEditable, naming: $naming) { nameNext(after: i, proxy) }
                            .id(i)
                    }
                }
                .padding(8)
            }
            .onChange(of: model.current) { current in
                // Keep the row being typed in still.
                if let current, naming == nil { proxy.scrollTo(current) }
            }
            .onChange(of: model.notice) { notice in
                // The message shortens the list, which can push the row out.
                guard notice != nil, naming == nil, let current = model.current else { return }
                DispatchQueue.main.async { proxy.scrollTo(current) }
            }
            .onChange(of: naming) { row in
                guard let row, list.indices.contains(row) else { return }
                // Seeing the scene helps name it.
                if row != model.current { model.go(to: row) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chapters")
    }

    private func nameNext(after index: Int, _ proxy: ScrollViewProxy) {
        guard index + 1 < list.count else {
            naming = nil
            return
        }
        // The next row may not exist until it's scrolled to.
        proxy.scrollTo(index + 1)
        DispatchQueue.main.async { naming = index + 1 }
    }
}

private struct ChapterRow: View {
    let model: ChaptersModel
    let index: Int
    let chapter: DiscChapter
    let isCurrent: Bool
    let canDelete: Bool
    let isEditable: Bool
    @FocusState.Binding var naming: Int?
    let onReturn: () -> Void

    @State private var isHovering = false

    private var spoken: String { chapter.name.isEmpty ? "chapter \(index + 1)" : chapter.name }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.callout.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .frame(width: 20, alignment: .trailing)
                .accessibilityHidden(true)
            Button {
                naming = nil
                model.go(to: model.clicked(index))
            } label: {
                FilmStill(film: model.film, info: model.info, seconds: model.marks.picture(of: chapter), cornerRadius: 4)
                    .frame(width: 88)
                    .id(model.marks.picture(of: chapter))
            }
            .buttonStyle(.plain)
            .help("Go to this chapter")
            .accessibilityLabel("Go to \(spoken)")
            .accessibilityAddTraits(isCurrent ? .isSelected : [])

            VStack(alignment: .leading, spacing: 3) {
                name
                HStack(spacing: 6) {
                    TimecodeField(time: model.timecode.string(at: chapter.time), label: "Start of \(spoken)") { typed, was in
                        // Undo or an import can put another chapter in this row meanwhile.
                        guard was == model.timecode.string(at: chapter.time) else { return }
                        model.setTime(index, to: typed)
                        // It may have been a click on a name that ended the typing, and that row can have moved.
                        DispatchQueue.main.async {
                            if let row = naming, model.clicked(row) != row { naming = model.clicked(row) }
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 68)
                    .disabled(!isEditable || index == 0)
                    .help(index == 0 ? "The first chapter always starts with the film" : "Click to type another time")
                    if chapter.frame != nil {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .help("You chose this chapter's menu picture")
                            .accessibilityLabel("Menu picture chosen")
                    }
                }
            }
            actions.opacity(isEditable && (isHovering || isCurrent) ? 1 : 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isCurrent ? LacquerStyle.accent.opacity(0.13) : Color.primary.opacity(isHovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            naming = nil
            model.go(to: model.clicked(index))
        }
        .onHover { isHovering = $0 }
        .contextMenu { if isEditable { menu } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chapter \(index + 1)")
    }

    private var name: some View {
        TextField("Scene \(index + 1)", text: Binding(get: { chapter.name }, set: { new in
            if new != chapter.name { model.rename(index, to: new) }
        }))
        .textFieldStyle(.plain)
        .font(.body)
        .focused($naming, equals: index)
        .onSubmit(onReturn)
        .onExitCommand { naming = nil }
        .disabled(!isEditable)
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(naming == index ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(isEditable ? isHovering ? 0.1 : 0.05 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(LacquerStyle.accent.opacity(naming == index ? 0.8 : 0), lineWidth: 1.5)
        )
        .padding(.leading, -5)
        .help(isEditable ? "Click to name this chapter. The menu shows the name." : "")
        .accessibilityLabel("Name of chapter \(index + 1)")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button { model.setPicture(model.clicked(index), to: model.clickedFrame) } label: {
                Image(systemName: "camera").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .help("Use the frame in the player as this chapter's menu picture")
            .accessibilityLabel("Use Current Frame for \(spoken)")
            Button { model.delete(model.clicked(index)) } label: {
                Image(systemName: "trash").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .disabled(!canDelete)
            .opacity(canDelete ? 1 : 0.35)
            .help(canDelete ? "Delete this chapter" : "The first chapter always starts with the film")
            .accessibilityLabel("Delete \(spoken)")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .disabled(!isEditable)
    }

    @ViewBuilder
    private var menu: some View {
        Button("Use Current Frame as Picture") { model.setPicture(model.clicked(index), to: model.clickedFrame) }
        Button("Use Automatic Picture") { model.setPicture(model.clicked(index), to: nil) }
            .disabled(chapter.frame == nil)
        Divider()
        Button("Delete Chapter") { model.delete(model.clicked(index)) }
            .disabled(!canDelete)
    }
}

/// Shows a timecode; click and type another. Return or clicking away
/// accepts it, Escape doesn't.
struct TimecodeField: View {
    let time: String
    let label: String
    /// Called with what was typed and the time that was there before.
    let accept: (_ typed: String, _ was: String) -> Void

    @State private var draft: String?
    /// The draft before any typing. The time may have moved on since.
    @State private var untouched = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: Binding(get: { draft ?? time }, set: { if isFocused { draft = $0 } }))
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit { isFocused = false }
            .onExitCommand {
                draft = nil
                isFocused = false
            }
            .onChange(of: isFocused) { focused in
                if focused {
                    // Hold still while typing, even if the film is playing.
                    draft = time
                    untouched = time
                } else {
                    if let draft, draft != untouched { accept(draft, untouched) }
                    draft = nil
                }
            }
            .accessibilityLabel(label)
    }
}
