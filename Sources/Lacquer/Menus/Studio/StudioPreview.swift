import SwiftUI

private extension Color {
    /// The accent as it is in dark mode, whatever the window's: a menu's
    /// picture is dark either way.
    static let markOnPicture = Color(red: 0.88, green: 0.28, blue: 0.28)
}

/// The menu page as a TV shows it, and where it's worked on: click the
/// title or the buttons, drag them, type on the picture, or use it like a
/// player with a remote.
struct StudioPreview: View {
    @ObservedObject var model: StudioModel
    @ObservedObject var motion: MotionPreview
    let edits: MenuEdits
    let isEditable: Bool
    var showSafeAreas: Bool
    var onDropFiles: ([URL]) -> Bool

    /// The keyboard was moved here with Tab; a click shows what it chose instead.
    @State private var showsFocus = false
    @State private var isDropTarget = false
    @State private var hovered: MenuGroup?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let space = "studio.preview"

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width / MenuGeometry.size.width
            ZStack(alignment: .topLeading) {
                PreviewKeys(requests: model.focusRequests, onKey: handle, onFocus: { showsFocus = $0 })
                picture(size: geo.size, scale: scale)
                if model.mode == .edit {
                    if showSafeAreas || model.drag != nil { safeAreas(scale) }
                    if isEditable, model.pageIndex == 0 { handles(scale) }
                    guides(scale)
                    if let role = model.typing {
                        PictureTextField(role: role, model: model, edits: edits, scale: scale)
                    }
                } else {
                    targets(scale)
                    if let playing = model.remote.playing, let job = edits.job {
                        PlayingScreen(playing: playing, job: job, content: model.content,
                                      onEnd: model.finishPlaying, onTopMenu: { model.press(.topMenu) })
                    }
                }
                if model.shown == nil, model.isDrawing { ProgressView().controlSize(.small).frame(width: geo.size.width, height: geo.size.height) }
                if isDropTarget { dropHint(geo.size) }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: Self.space)
            .contentShape(Rectangle())
            .clipped()
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .background(Color.black)
        .overlay(Rectangle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5).allowsHitTesting(false))
        .overlay {
            if showsFocus, model.selection == nil {
                Rectangle().strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3).padding(-3)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            isEditable && onDropFiles(urls.filter(\.isFileURL))
        } isTargeted: { isDropTarget = $0 && isEditable && model.mode == .edit }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Menu preview")
        .accessibilityValue(spokenDescription)
    }

    // MARK: The picture

    @ViewBuilder
    private func picture(size: CGSize, scale: CGFloat) -> some View {
        if let shown = model.shown {
            Image(decorative: shown.page.background, scale: 1)
                .resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .onTapGesture { if model.mode == .edit { model.select(nil) } else { model.focusPreview() } }
            if case .playing(let movie) = motion.state {
                LoopingMovie(url: movie).frame(width: size.width, height: size.height).allowsHitTesting(false)
            }
            let shift = buttonShift(from: shown)
            ForEach(shown.page.buttons) { button in
                let rect = button.rect.offsetBy(dx: shift.width, dy: shift.height)
                Image(decorative: image(of: button, on: shown), scale: 1)
                    .resizable().interpolation(.high)
                    .frame(width: rect.width * scale, height: rect.height * scale)
                    .offset(x: rect.minX * scale, y: rect.minY * scale)
                    .allowsHitTesting(false)
            }
        } else if let small = model.inputs.flatMap({ MenuThumbnails.shared.cached($0.page(model.pageIndex)) }) {
            Image(decorative: small, scale: 1).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
        }
    }

    private func image(of button: MenuButton, on shown: DrawnPage) -> CGImage {
        let selected = model.mode == .tryIt && shown.key.page == model.remote.page ? model.remote.selected : shown.page.defaultButton
        if model.pressed == button.id { return button.activated }
        return button.id == selected ? button.selected : button.normal
    }

    /// The buttons follow the pointer at once; the page catches up when it's drawn.
    private func buttonShift(from shown: DrawnPage) -> CGSize {
        guard let drag = model.drag, drag.group == .buttons, shown.key.page == 0,
              let drawn = shown.plan.pages[0].bounds(of: .buttons) else { return .zero }
        return CGSize(width: drag.move.rect.minX - drawn.minX, height: drag.move.rect.minY - drawn.minY)
    }

    // MARK: Editing

    private func handles(_ scale: CGFloat) -> some View {
        ForEach(MenuGroup.allCases, id: \.self) { group in
            if let rect = model.bounds(of: group), !(group == .title && model.typing != nil) {
                GroupHandle(group: group, isSelected: model.selection == group, isHovered: hovered == group,
                            size: CGSize(width: rect.width * scale + 16, height: rect.height * scale + 12))
                    .onHover { inside in
                        if inside { hovered = group } else if hovered == group { hovered = nil }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.space))
                            .onChanged { value in
                                let free = NSEvent.modifierFlags.contains(.command)
                                model.drag(group, by: CGSize(width: value.translation.width / scale,
                                                             height: value.translation.height / scale),
                                           snap: free ? 0 : 7 / scale)
                            }
                            .onEnded { _ in store(model.endDrag(), group) }
                    )
                    .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(Self.space)).onEnded { tap in
                        clicked(group, atY: tap.location.y / scale)
                    })
                    .offset(x: rect.minX * scale - 8, y: rect.minY * scale - 6)
                    .help(group == .title ? "Drag to move. Click again to edit the text." : "Drag to move the buttons.")
                    .accessibilityElement()
                    .accessibilityLabel(group == .title ? "Title" : "Buttons")
                    .accessibilityAddTraits(model.selection == group ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { clicked(group, atY: rect.minY) }
                    .accessibilityAction(named: "Move Left") { nudge(group, -10, 0) }
                    .accessibilityAction(named: "Move Right") { nudge(group, 10, 0) }
                    .accessibilityAction(named: "Move Up") { nudge(group, 0, -10) }
                    .accessibilityAction(named: "Move Down") { nudge(group, 0, 10) }
            }
        }
    }

    /// The first click selects; the next one edits the line under it.
    private func clicked(_ group: MenuGroup, atY y: CGFloat) {
        guard model.selection == group, group == .title else { return model.select(group) }
        // A title drawn from a picture has no text to type over.
        guard edits.template.look.titleArt == nil else { return }
        let lines = model.currentPage?.texts.filter { $0.role == .title || $0.role == .subtitle } ?? []
        model.typing = lines.min { abs($0.bounds.midY - y) < abs($1.bounds.midY - y) }?.role
    }

    private func nudge(_ group: MenuGroup, _ dx: CGFloat, _ dy: CGFloat) {
        store(model.nudged(group, dx: dx, dy: dy), group, merging: "nudge.\(group)")
    }

    private func store(_ placement: MenuPlacement?, _ group: MenuGroup, merging key: String? = nil) {
        guard let placement else { return }
        edits.change(group == .title ? "Move Title" : "Move Buttons", merging: key) { $0.placement = placement }
    }

    private func safeAreas(_ scale: CGFloat) -> some View {
        ForEach([MenuGeometry.actionSafe, MenuGeometry.titleSafe], id: \.minX) { rect in
            Rectangle()
                .strokeBorder(Color.white.opacity(rect == MenuGeometry.titleSafe ? 0.75 : 0.35),
                              style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .frame(width: rect.width * scale, height: rect.height * scale)
                .offset(x: rect.minX * scale, y: rect.minY * scale)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func guides(_ scale: CGFloat) -> some View {
        ForEach(model.drag?.move.guides ?? [], id: \.self) { guide in
            let vertical = guide.axis == .vertical
            Rectangle()
                .fill(Color.markOnPicture)
                .frame(width: vertical ? 1 : MenuGeometry.size.width * scale,
                       height: vertical ? MenuGeometry.size.height * scale : 1)
                .offset(x: vertical ? guide.position * scale : 0, y: vertical ? 0 : guide.position * scale)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Trying it

    /// Lets the mouse stand in for the remote.
    private func targets(_ scale: CGFloat) -> some View {
        ForEach(Array((model.currentPage?.buttons ?? []).enumerated()), id: \.offset) { i, button in
            Color.clear
                .contentShape(Rectangle())
                .frame(width: button.rect.width * scale, height: button.rect.height * scale)
                .onTapGesture {
                    model.point(at: i)
                    model.press(.ok)
                    model.focusPreview()
                }
                .offset(x: button.rect.minX * scale, y: button.rect.minY * scale)
                .accessibilityElement()
                .accessibilityLabel(MenuWords.label(of: button, content: model.content))
                .accessibilityHint(model.plan.map {
                    MenuWords.describe(button.action, plan: $0, content: model.content)
                } ?? "")
                .accessibilityAddTraits(i == model.remote.selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction {
                    model.point(at: i)
                    model.press(.ok)
                }
        }
    }

    // MARK: Keyboard

    private func handle(_ key: PreviewKeys.Key, shift: Bool) -> Bool {
        if model.mode == .tryIt {
            switch key {
            case .up: model.press(.up)
            case .down: model.press(.down)
            case .left: model.press(.left)
            case .right: model.press(.right)
            case .enter, .space: model.press(.ok)
            case .escape:
                // Back out one step at a time: film, page, then the remote itself.
                if model.remote.playing == nil, model.remote.page == 0 { model.setMode(.edit) } else { model.press(.topMenu) }
            }
            return true
        }
        guard isEditable, model.pageIndex == 0 else { return false }
        let step: CGFloat = shift ? 20 : 2
        switch key {
        case .up, .down, .left, .right:
            guard let group = model.selection else { return false }
            nudge(group, key == .left ? -step : key == .right ? step : 0, key == .up ? -step : key == .down ? step : 0)
        case .space:
            model.select(model.selection == .title || model.bounds(of: .title) == nil ? .buttons : .title)
        case .enter:
            guard model.selection == .title else { return false }
            clicked(.title, atY: model.bounds(of: .title)?.minY ?? 0)
        case .escape:
            if model.drag != nil { model.cancelDrag() } else if model.selection != nil { model.select(nil) } else { return false }
        }
        return true
    }

    // MARK: Words

    private var spokenDescription: String {
        guard let page = model.currentPage else { return "Drawing" }
        let name = MenuWords.name(of: page.kind) + " page"
        if model.mode == .tryIt {
            if let playing = model.remote.playing {
                return MenuWords.describe(playing, content: model.content)
            }
            let selected = page.buttons.indices.contains(model.remote.selected)
                ? MenuWords.label(of: page.buttons[model.remote.selected], content: model.content) : "Nothing"
            return "\(name). \(selected) is selected."
        }
        let title = edits.template.title
        let buttons = page.buttons.map { MenuWords.label(of: $0, content: model.content) }.joined(separator: ", ")
        return "\(name). \(page.kind == .main && !title.isEmpty ? "Title: \(title). " : "")Buttons: \(buttons)."
    }

    private func dropHint(_ size: CGSize) -> some View {
        ZStack {
            Color.black.opacity(0.6)
            Text("Drop a picture or video for the background, or a sound file for music")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding()
        }
        .frame(width: size.width, height: size.height)
        .overlay(Rectangle().strokeBorder(LacquerStyle.accent, lineWidth: 3))
        .allowsHitTesting(false)
    }
}

/// The outline around the title or the buttons.
private struct GroupHandle: View {
    let group: MenuGroup
    let isSelected: Bool
    let isHovered: Bool
    let size: CGSize

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .overlay {
                if isSelected {
                    // A dark line under the red keeps it visible on any picture.
                    Rectangle().strokeBorder(Color.black.opacity(0.5), lineWidth: 3.5)
                    Rectangle().strokeBorder(Color.markOnPicture, lineWidth: 1.5).padding(1)
                } else if isHovered {
                    Rectangle().strokeBorder(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .contentShape(Rectangle())
            .frame(width: size.width, height: size.height)
    }
}

// MARK: - Typing on the picture

/// A text field over the line being edited, in its own font and place.
private struct PictureTextField: View {
    let role: PlacedText.Role
    @ObservedObject var model: StudioModel
    let edits: MenuEdits
    let scale: CGFloat

    /// Where the line was last; an emptied line isn't on the page at all.
    @State private var place: PlacedText?
    @FocusState private var isFocused: Bool

    var body: some View {
        let line = model.currentPage?.texts.first { $0.role == role } ?? place
        if let line {
            let style = MenuStyle.style(for: edits.template.style)
            let font = (role == .title ? style.titleFont : style.subtitleFont).sized(max(11, line.block.fontSize * scale))
            let family = role == .title ? edits.template.look.titleFont : edits.template.look.bodyFont
            let alignment: TextAlignment = line.align == .center ? .center : line.align == .right ? .trailing : .leading
            TextField(role == .title ? "Title" : "Subtitle",
                      text: edits.binding(role == .title ? \.title : \.subtitle,
                                          role == .title ? "Change Title" : "Change Subtitle", merging: "\(role)"),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(family.map { Font.custom($0, size: font.size) } ?? Font(font.ctFont()))
                .foregroundStyle(.white)
                .multilineTextAlignment(alignment)
                .focused($isFocused)
                .onSubmit(finish)
                .onExitCommand(perform: finish)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(width: line.width * scale + 12, alignment: Alignment(horizontal: alignment == .center ? .center : alignment == .trailing ? .trailing : .leading, vertical: .center))
                .background(Color.black.opacity(0.85))
                .overlay(Rectangle().strokeBorder(Color.markOnPicture, lineWidth: 1.5))
                .environment(\.colorScheme, .dark)
                .offset(x: line.x * scale - 6, y: line.bounds.minY * scale - 3)
                .onAppear {
                    place = line
                    isFocused = true
                }
                .onChange(of: isFocused) { focused in if !focused, model.typing == role { model.typing = nil } }
        }
    }

    private func finish() {
        model.typing = nil
        model.focusPreview()
    }
}

// MARK: - What plays

/// Stands in for the film while the remote has something playing.
private struct PlayingScreen: View {
    let playing: MenuRemote.Playing
    let job: EncodeJob
    let content: MenuContent
    let onEnd: () -> Void
    let onTopMenu: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black
            still
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(MenuWords.describe(playing, content: content)).font(.headline).lineLimit(1)
                    Text(afterwards).font(.callout).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Skip to End", action: onEnd).help("See where the disc goes when this finishes")
                Button("Top Menu", action: onTopMenu).help("What the remote's Top Menu button does")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.75))
            .environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder
    private var still: some View {
        switch playing {
        case .film(let start):
            FilmStill(film: job.inputURL, info: job.mediaInfo,
                      seconds: min(start + MenuRenderer.thumbnailOffset, max(0, job.mediaInfo.pictureDuration - 0.5)),
                      pixelWidth: 960, cornerRadius: 0)
        case .extra(let n):
            if job.extras.indices.contains(n) {
                let extra = job.extras[n]
                FilmStill(film: extra.url, info: extra.mediaInfo, seconds: extra.frameSeconds, pixelWidth: 960, cornerRadius: 0)
            }
        }
    }

    private var afterwards: String {
        switch playing {
        case .film: return "The main menu comes back when it ends."
        case .extra: return "This page comes back when it ends."
        }
    }
}

// MARK: - Keyboard

/// Takes the arrow keys, Return, Space and Escape once the preview is
/// clicked or tabbed to.
struct PreviewKeys: NSViewRepresentable {
    enum Key { case up, down, left, right, enter, space, escape }

    /// Goes up each time the preview should become first responder.
    var requests: Int
    /// Returns false for a key it has no use for.
    var onKey: (Key, _ shift: Bool) -> Bool
    /// Called with true when Tab brought the keyboard here, false when it leaves.
    var onFocus: (Bool) -> Void

    final class Coordinator { var seen = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    final class KeyView: NSView {
        var onKey: (Key, Bool) -> Bool = { _, _ in false }
        var onFocus: (Bool) -> Void = { _ in }
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
        // Reported a turn later: focus can move while SwiftUI is updating.
        override func becomeFirstResponder() -> Bool {
            let byTab = NSApp.currentEvent.map { $0.type == .keyDown && $0.keyCode == 48 } ?? false
            DispatchQueue.main.async { [weak self] in self?.onFocus(byTab) }
            return true
        }
        override func resignFirstResponder() -> Bool {
            DispatchQueue.main.async { [weak self] in self?.onFocus(false) }
            return true
        }
        override func keyDown(with event: NSEvent) {
            let keys: [UInt16: Key] = [123: .left, 124: .right, 125: .down, 126: .up, 36: .enter, 76: .enter, 49: .space, 53: .escape]
            let plain = event.modifierFlags.isDisjoint(with: [.command, .option, .control])
            if plain, let key = keys[event.keyCode], onKey(key, event.modifierFlags.contains(.shift)) { return }
            super.keyDown(with: event)
        }
        override func isAccessibilityElement() -> Bool { false }
    }

    func makeNSView(context: Context) -> KeyView { KeyView() }

    func updateNSView(_ view: KeyView, context: Context) {
        view.onKey = onKey
        view.onFocus = onFocus
        if context.coordinator.seen != requests {
            context.coordinator.seen = requests
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
    }
}
