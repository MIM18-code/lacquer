import AppKit
import SwiftUI

/// What the keyboard does on the Chapters tab, close to Resolve and Premiere.
enum ChapterKey: Equatable {
    case playPause, pause
    case shuttle(Float)
    /// Frames to move the playhead by; `second` moves a whole second.
    case step(Int), second(Int)
    case previous, next, start, end
    case add, delete, rename
    case nudge(Int), nudgeSecond(Int)
    case zoomIn, zoomOut

    /// nil for a key the tab leaves alone.
    init?(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        let held = modifiers.intersection([.command, .control, .option, .shift])
        let left: UInt16 = 123, right: UInt16 = 124
        switch (keyCode, held) {
        case (left, []): self = .step(-1)
        case (right, []): self = .step(1)
        case (left, .shift): self = .second(-1)
        case (right, .shift): self = .second(1)
        case (left, .option): self = .nudge(-1)
        case (right, .option): self = .nudge(1)
        case (left, [.option, .shift]): self = .nudgeSecond(-1)
        case (right, [.option, .shift]): self = .nudgeSecond(1)
        case (126, []), (126, .shift): self = .previous
        case (125, []), (125, .shift): self = .next
        case (115, []): self = .start
        case (119, []): self = .end
        case (49, []): self = .playPause
        case (51, []), (117, []): self = .delete
        case (36, []), (76, []): self = .rename
        default:
            guard held.isEmpty else { return nil }
            switch characters.lowercased() {
            case "j": self = .shuttle(-1)
            case "k": self = .pause
            case "l": self = .shuttle(1)
            case "m": self = .add
            case "=": self = .zoomIn
            case "-": self = .zoomOut
            default: return nil
            }
        }
    }

    /// Keys that mean something else to a list or button that has the focus.
    var belongsToFocusedControl: Bool {
        switch self {
        case .playPause, .previous, .next, .rename, .delete: return true
        default: return false
        }
    }

    static let help: [(keys: String, does: String)] = [
        ("Space", "Play or pause"),
        ("J  K  L", "Back, pause, forward; press again for faster"),
        ("←  →", "One frame"),
        ("⇧←  ⇧→", "One second"),
        ("↑  ↓", "Previous or next chapter"),
        ("M", "Add a chapter at the playhead"),
        ("Return", "Name the current chapter; again for the next one"),
        ("⌥←  ⌥→", "Move the current chapter by a frame, with ⇧ by a second"),
        ("Delete", "Delete the current chapter"),
        ("=  −", "Zoom the timeline")
    ]
}

/// Listens for the tab's keys while its window is in front and no text is
/// being typed, and says when the window closes.
struct ChapterKeyListener: NSViewRepresentable {
    /// Whether the disc list was clicked more recently than this tab. Only
    /// then are Delete, Return, Space and the up and down arrows the list's.
    @Binding var listWasClicked: Bool
    var onKey: (ChapterKey) -> Void
    /// Any key or press in the window, before anything acts on it.
    var onKeyDown: () -> Void
    var onMouseDown: () -> Void
    var onClose: () -> Void

    final class Listener: NSView {
        var onKey: (ChapterKey) -> Void = { _ in }
        var onKeyDown: () -> Void = {}
        var onMouseDown: () -> Void = {}
        var onClose: () -> Void = {}
        var listWasClicked: Binding<Bool> = .constant(false)
        private var monitors: [Any] = []
        private var closing: NSObjectProtocol?

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitors = [
                NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
                },
                NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    MainActor.assumeIsolated { self?.clicked(event) }
                    return event
                }
            ].compactMap { $0 }
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                             queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
            DispatchQueue.main.async { [weak self] in
                // Otherwise the disc list keeps the keyboard, or a new
                // window puts the cursor in the first name.
                guard let self, let window = self.window else { return }
                let focused = window.firstResponder
                guard focused === window || focused is TabKeyboard.Holder
                        || focused is NSTableView && !self.listWasClicked.wrappedValue else { return }
                window.makeFirstResponder(self)
            }
        }

        func stop() {
            monitors.forEach(NSEvent.removeMonitor)
            if let closing { NotificationCenter.default.removeObserver(closing) }
            monitors = []
            closing = nil
        }

        /// The picture, the rows and the buttons don't take the keyboard
        /// when clicked. It would stay with the disc list, or with a field.
        private func clicked(_ event: NSEvent) {
            guard let window, event.window === window, window.attachedSheet == nil else { return }
            onMouseDown()
            let target = window.contentView?.superview?.hitTest(event.locationInWindow)
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                listWasClicked.wrappedValue = false
                if !(target is NSText || target is NSTextField) { window.makeFirstResponder(self) }
            } else if let target, sequence(first: target, next: \.superview).contains(where: { $0 is NSTableView }) {
                listWasClicked.wrappedValue = true
            }
        }

        /// Whether the event was one of the tab's keys, and used.
        func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            onKeyDown()
            guard let key = ChapterKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                                       modifiers: event.modifierFlags) else { return false }
            let focused = window.firstResponder
            if focused is NSText { return false }
            // The view around the tab can hold the focus; only something else, a list or a button, wants its keys.
            if key.belongsToFocusedControl, let view = focused as? NSView, !isDescendant(of: view), !(view is TabKeyboard.Holder),
               listWasClicked.wrappedValue || !(view is NSTableView) { return false }
            onKey(key)
            return true
        }
    }

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) {
        view.listWasClicked = $listWasClicked
        view.onKey = onKey
        view.onKeyDown = onKeyDown
        view.onMouseDown = onMouseDown
        view.onClose = onClose
    }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}
