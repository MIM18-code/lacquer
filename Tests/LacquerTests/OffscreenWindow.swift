import AppKit
import SwiftUI
import XCTest

/// A real window for clicks and keys, parked off the screen: AppKit moves
/// titled windows onto it, and tests shouldn't flash there.
@MainActor
final class OffscreenWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    /// A key nothing takes would beep.
    override func noResponder(for eventSelector: Selector) {}

    convenience init<V: View>(_ view: V, size: NSSize = NSSize(width: 1000, height: 700)) {
        _ = NSApplication.shared
        self.init(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.titled, .closable],
                  backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        contentView = NSHostingView(rootView: view)
        setFrameOrigin(NSPoint(x: -9000, y: -9000))
        orderFrontRegardless()
        setFrameOrigin(NSPoint(x: -9000, y: -9000))
        spin(0.6)
    }

    func spin(_ seconds: Double = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// SwiftUI takes its time in a window that isn't on screen.
    func waitUntil(_ condition: () -> Bool) {
        for _ in 0..<40 where !condition() { spin(0.1) }
    }

    func press(_ characters: String, code: UInt16 = 0, _ modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        NSApp.sendEvent(event)
        spin(0.15)
    }

    func pressDelete() { press("\u{7F}", code: 51) }

    /// Types into the field being edited. An app in the background gets no
    /// text input from key events, so this goes to the field directly.
    func type(_ text: String) throws {
        waitUntil { firstResponder is NSTextView }
        let editor = try XCTUnwrap(firstResponder as? NSTextView)
        editor.insertText(text, replacementRange: editor.selectedRange())
        spin(0.15)
    }

    func pressReturnInField() throws { try inField(#selector(NSResponder.insertNewline(_:))) }
    func pressTabInField() throws { try inField(#selector(NSResponder.insertTab(_:))) }

    private func inField(_ command: Selector) throws {
        try XCTUnwrap(firstResponder as? NSTextView).doCommand(by: command)
        spin()
    }

    /// Whether a click is under way. The mouse itself has no part in it.
    private(set) static var isPressed = false

    /// A click, in points from the top left of the content. `held` is how
    /// long the button stays down.
    func click(_ x: Double, _ y: Double, held: Double = 0) {
        Self.isPressed = true
        // Controls wait inside mouseDown for the button to come up, so that
        // has to be on its way first.
        var isUp = false
        let release = Timer(timeInterval: held, repeats: false) { [self] _ in
            MainActor.assumeIsolated {
                NSApp.postEvent(mouse(.leftMouseUp, x, y), atStart: false)
                isUp = true
            }
        }
        if held > 0 { RunLoop.main.add(release, forMode: .common) } else { release.fire() }
        NSApp.sendEvent(mouse(.leftMouseDown, x, y))
        while !isUp { spin(0.05) }
        // Wait for the mouse-up: one left behind would end the next click early.
        while let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
            if event.type == .leftMouseUp { Self.isPressed = false }
            NSApp.sendEvent(event)
        }
        Self.isPressed = false
        spin()
    }

    private func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: contentView!.bounds.height - y), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func click(_ rect: CGRect, held: Double = 0) { click(rect.midX, rect.midY, held: held) }

    /// Every view of a kind, top to bottom, with where it is from the top
    /// left of the content.
    func all<T: NSView>(_ kind: T.Type) -> [(view: T, frame: CGRect)] {
        func find(in view: NSView) -> [T] { (view as? T).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(in: contentView!).map { view in
            var frame = view.convert(view.bounds, to: contentView)
            if !contentView!.isFlipped { frame.origin.y = contentView!.bounds.height - frame.maxY }
            return (view, frame)
        }.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }
}
