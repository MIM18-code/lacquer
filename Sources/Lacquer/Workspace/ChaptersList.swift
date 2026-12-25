import SwiftUI

/// The chapters in order: picture, name and time, all editable in place.
struct ChaptersList: View {
    @ObservedObject var model: ChaptersModel
    let list: [DiscChapter]
    let ids: [Int]
    let isEditable: Bool
    /// The chapter whose name is being typed, by its id.
    @FocusState.Binding var naming: Int?
    /// The one whose time is.
    @State private var timing: Int?

    private struct Row: Identifiable {
        let id: Int, index: Int
        let chapter: DiscChapter
    }
    private struct Place: Equatable { let id: Int, time: Double }

    var body: some View {
        let rows = zip(ids, list).enumerated().map { Row(id: $1.0, index: $0, chapter: $1.1) }
        let typedIn = rows.first { $0.id == naming ?? timing }.map { Place(id: $0.id, time: $0.chapter.time) }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(rows) { row in
                        ChapterRow(model: model, id: row.id, index: row.index, chapter: row.chapter, isCurrent: row.index == model.current,
                                   canDelete: isEditable && model.marks.canDelete(row.index, in: list),
                                   isEditable: isEditable, naming: $naming, timing: $timing) { nameNext(after: row.id, proxy) }
                    }
                }
                .padding(8)
            }
            .onChange(of: model.current) { _ in showCurrent(proxy) }
            .onChange(of: model.notice) { notice in
                // The message shortens the list, which can push the row out.
                if notice != nil { DispatchQueue.main.async { showCurrent(proxy) } }
            }
            .onChange(of: naming) { id in
                if let id { see(id) }
            }
            .onChange(of: typedIn) { [typedIn] now in
                // The chapter being typed in can have moved to where there's no row yet.
                guard let now, now.id == typedIn?.id else { return }
                proxy.scrollTo(now.id)
                guard naming == now.id else { return }
                see(now.id)
                DispatchQueue.main.async { naming = now.id }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chapters")
    }

    private func showCurrent(_ proxy: ScrollViewProxy) {
        // The row being typed in keeps still.
        guard naming == nil, timing == nil, let current = model.current, model.ids.indices.contains(current) else { return }
        proxy.scrollTo(model.ids[current])
    }

    /// Seeing the scene helps name it.
    private func see(_ id: Int) {
        if let i = model.index(of: id), i != model.current { model.player.seek(to: model.list[i].time) }
    }

    private func nameNext(after id: Int, _ proxy: ScrollViewProxy) {
        guard let i = model.index(of: id), i + 1 < model.ids.count else {
            naming = nil
            return
        }
        let next = model.ids[i + 1]
        // The next row may not exist until it's scrolled to.
        proxy.scrollTo(next)
        DispatchQueue.main.async { naming = next }
    }
}

private struct ChapterRow: View {
    let model: ChaptersModel
    let id: Int
    let index: Int
    let chapter: DiscChapter
    let isCurrent: Bool
    let canDelete: Bool
    let isEditable: Bool
    @FocusState.Binding var naming: Int?
    @Binding var timing: Int?
    let onReturn: () -> Void

    @State private var isHovering = false

    private var spoken: String { chapter.name.isEmpty ? "chapter \(index + 1)" : chapter.name }

    /// Does something to this chapter, wherever it is in the list by now.
    private func act(_ action: (Int) -> Void) {
        if let i = model.index(of: id) { action(i) }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "\(index + 1)")
                .font(.callout.monospacedDigit().weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .frame(width: 20, alignment: .trailing)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            Button(action: go) {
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
                    TimecodeField(time: model.timecode.string(at: chapter.time), label: "Start of \(spoken)") { _, byReturn in
                        model.typingEnded(byReturn: byReturn)
                    } onDraft: { draft in
                        model.typing(draft, for: id, was: model.timecode.string(at: chapter.time))
                        if draft != nil { timing = id } else if timing == id { timing = nil }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 68)
                    .disabled(!isEditable || index == 0)
                    .overlay { if !isEditable || index == 0 { goes } }
                    .help(index == 0 ? "The first chapter always starts with the film" : "Click to type another time")
                    if chapter.frame != nil {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .onTapGesture(perform: go)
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
                .contentShape(Rectangle())
                // Behind the fields: over them, a click in one makes SwiftUI drop the next click.
                .onTapGesture(perform: go)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onDisappear {
            // Scrolled away, or another tab or disc: the typing ended there.
            guard timing == id else { return }
            timing = nil
            model.typingEnded(byReturn: false)
        }
        .contextMenu { if isEditable { menu } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chapter \(index + 1)")
    }

    private func go() {
        naming = nil
        act(model.go)
    }

    /// Over a field that can't be typed in, which would take the click.
    private var goes: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: go).accessibilityHidden(true)
    }

    private var name: some View {
        TextField("Scene \(index + 1)", text: Binding(get: { chapter.name }, set: { new in
            if new != chapter.name { act { model.rename($0, to: new) } }
        }))
        .textFieldStyle(.plain)
        .font(.body)
        .focused($naming, equals: id)
        .onSubmit(onReturn)
        .onExitCommand { naming = nil }
        .disabled(!isEditable)
        .overlay { if !isEditable { goes } }
        .lineLimit(1)
        .truncationMode(.tail)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(naming == id ? Color(nsColor: .textBackgroundColor) : Color.primary.opacity(isEditable ? isHovering ? 0.1 : 0.05 : 0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(LacquerStyle.accent.opacity(naming == id ? 0.8 : 0), lineWidth: 1.5)
        )
        .padding(.leading, -5)
        .help(isEditable ? "Click to name this chapter. The menu shows the name." : "")
        .accessibilityLabel("Name of chapter \(index + 1)")
    }

    private var actions: some View {
        HStack(spacing: 2) {
            Button { act { model.setPicture($0, to: model.player.now) } } label: {
                Image(systemName: "camera").frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .help("Use the frame in the player as this chapter's menu picture")
            .accessibilityLabel("Use Current Frame for \(spoken)")
            Button { act(model.delete) } label: {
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
        Button("Use Current Frame as Picture") { act { model.setPicture($0, to: model.player.now) } }
        Button("Use Automatic Picture") { act { model.setPicture($0, to: nil) } }
            .disabled(chapter.frame == nil)
        Divider()
        Button("Delete Chapter") { act(model.delete) }
            .disabled(!canDelete)
    }
}

/// Shows a timecode; click and type another. Return or clicking away
/// accepts it, Escape doesn't.
struct TimecodeField: View {
    let time: String
    let label: String
    /// Called with what was typed and whether Return ended it.
    let accept: (_ typed: String, _ byReturn: Bool) -> Void
    /// What's typed so far; nil when that's nothing, or no longer wanted.
    var onDraft: (String?) -> Void = { _ in }

    @State private var draft: String?
    /// The draft before any typing. The time may have moved on since.
    @State private var untouched = ""
    @State private var byReturn = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField("", text: Binding(get: { draft ?? time }, set: { new in
            // The field also sets its text when it gets the cursor and when it loses it.
            guard isFocused, new != draft else { return }
            onDraft(new == (draft == nil ? time : untouched) ? nil : new)
            draft = new
        }))
            .textFieldStyle(.plain)
            .focused($isFocused)
            .onSubmit {
                byReturn = true
                isFocused = false
            }
            .onExitCommand {
                draft = nil
                isFocused = false
            }
            .onChange(of: isFocused) { focused in
                if focused {
                    // Hold still while typing, even if the film is playing.
                    draft = time
                    untouched = time
                    byReturn = false
                } else {
                    if let draft, draft != untouched { accept(draft, byReturn) }
                    draft = nil
                    onDraft(nil)
                }
            }
            .accessibilityLabel(label)
    }
}
