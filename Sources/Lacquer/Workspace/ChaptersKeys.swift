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
    var onKey: (ChapterKey) -> Void
    var onClose: () -> Void

    final class Listener: NSView {
        var onKey: (ChapterKey) -> Void = { _ in }
        var onClose: () -> Void = {}
        private var monitor: Any?
        private var closing: NSObjectProtocol?

        override var acceptsFirstResponder: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.take(event) ?? false } ? nil : event
            }
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                                             queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
            DispatchQueue.main.async { [weak self] in
                // Otherwise a new window puts the cursor in the first name.
                guard let self, let window = self.window, window.firstResponder === window else { return }
                window.makeFirstResponder(self)
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let closing { NotificationCenter.default.removeObserver(closing) }
            monitor = nil
            closing = nil
        }

        /// Whether the event was one of the tab's keys, and used.
        func take(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil,
                  let key = ChapterKey(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                                       modifiers: event.modifierFlags) else { return false }
            let focused = window.firstResponder
            if focused is NSText { return false }
            // The view around the tab can hold the focus; only something else, a list or a button, wants its keys.
            if key.belongsToFocusedControl, let view = focused as? NSView, !isDescendant(of: view) { return false }
            onKey(key)
            return true
        }
    }

    func makeNSView(context: Context) -> Listener { Listener() }
    func updateNSView(_ view: Listener, context: Context) {
        view.onKey = onKey
        view.onClose = onClose
    }
    static func dismantleNSView(_ view: Listener, coordinator: ()) { view.stop() }
}
