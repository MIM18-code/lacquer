import AppKit
import Combine

/// Decides what ⌘Z means: the text field being typed in, or the disc.
///
/// Most fields write each letter straight to the disc, where the typing is
/// one named undo step; for those the disc's undo is the right one. A field
/// that keeps its text to itself until Return only has its own undo.
@MainActor
final class TypingUndo: ObservableObject {
    enum Target: Equatable {
        case field, disc, nothing
    }

    /// When typing in the current field began; nil when nobody is typing.
    @Published private(set) var began: Date?
    /// The window ⌘Z would act on; tests replace it.
    var frontWindow: () -> NSWindow? = { NSApp?.keyWindow }
    private var watching: Set<AnyCancellable> = []

    init() {
        let center = NotificationCenter.default
        center.publisher(for: NSText.didBeginEditingNotification)
            .sink { [weak self] _ in self?.began = Date() }.store(in: &watching)
        center.publisher(for: NSText.didEndEditingNotification)
            .sink { [weak self] _ in self?.began = nil }.store(in: &watching)
        // The menu's titles depend on what the field can undo.
        center.publisher(for: NSText.didChangeNotification)
            .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &watching)
    }

    nonisolated static func target(fieldCan: Bool, typingBegan: Date?, lastDiscChange: Date?, discCan: Bool) -> Target {
        let typingReachedTheDisc = typingBegan.map { began in lastDiscChange.map { $0 >= began } ?? false } ?? false
        if fieldCan && !typingReachedTheDisc { return .field }
        return discCan ? .disc : .nothing
    }

    nonisolated static func title(_ verb: String, target: Target, change: String?) -> String {
        switch target {
        case .field: return "\(verb) Typing"
        case .disc: return change.map { "\(verb) \($0)" } ?? verb
        case .nothing: return verb
        }
    }

    /// The text being edited in the front window, if any.
    private var text: NSTextView? {
        guard began != nil, let view = frontWindow()?.firstResponder as? NSTextView, view.isEditable else { return nil }
        return view
    }

    func undoTarget(_ coordinator: EncodeCoordinator) -> Target {
        Self.target(fieldCan: text?.undoManager?.canUndo ?? false, typingBegan: began,
                    lastDiscChange: coordinator.undoStack.last?.time, discCan: coordinator.canUndo)
    }

    func redoTarget(_ coordinator: EncodeCoordinator) -> Target {
        Self.target(fieldCan: text?.undoManager?.canRedo ?? false, typingBegan: began,
                    lastDiscChange: coordinator.redoStack.last?.time, discCan: coordinator.canRedo)
    }

    func undo(_ coordinator: EncodeCoordinator) {
        switch undoTarget(coordinator) {
        case .field: text?.undoManager?.undo()
        case .disc: change { coordinator.undo() }
        case .nothing: break
        }
        objectWillChange.send()
    }

    func redo(_ coordinator: EncodeCoordinator) {
        switch redoTarget(coordinator) {
        case .field: text?.undoManager?.redo()
        case .disc: change { coordinator.redo() }
        case .nothing: break
        }
        objectWillChange.send()
    }

    /// The field's text is about to be replaced from outside, so its own
    /// steps no longer fit it.
    private func change(_ block: () -> Void) {
        text?.undoManager?.removeAllActions()
        block()
    }
}
