import SwiftUI

/// The menu bar: File, Edit's undo, View and Disc.
struct WorkspaceCommands: Commands {
    @ObservedObject var coordinator: EncodeCoordinator
    @ObservedObject var typing: TypingUndo
    @Environment(\.openWindow) private var openWindow

    private var selected: EncodeJob? { coordinator.selectedJob }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(AppInfo.name)") { AppDelegate.showAbout() }
        }
        CommandGroup(replacing: .newItem) {
            Button("Add Films…") { coordinator.chooseAndAddFiles() }
                .keyboardShortcut("o")
            Button("Burn a Disc…") { openWindow(id: BurnWindow.id) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Divider()
            Button("Show Master in Finder") { coordinator.showInFinder(selected?.inputURL) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(selected == nil)
            Button("Show Disc in Finder") { coordinator.showInFinder(selected?.outputURL) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(selected?.outputURL == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            let undo = typing.undoTarget(coordinator), redo = typing.redoTarget(coordinator)
            Button(TypingUndo.title("Undo", target: undo, change: coordinator.undoStack.last?.name)) {
                typing.undo(coordinator)
            }
            .keyboardShortcut("z")
            .disabled(undo == .nothing)
            Button(TypingUndo.title("Redo", target: redo, change: coordinator.redoStack.last?.name)) {
                typing.redo(coordinator)
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(redo == .nothing)
        }
        SidebarCommands()
        CommandGroup(before: .sidebar) {
            ForEach(Array(WorkspaceTab.available.enumerated()), id: \.element) { index, tab in
                Toggle(tab.title, isOn: Binding(get: { coordinator.tab == tab && selected != nil },
                                                set: { _ in coordinator.tab = tab }))
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(selected == nil)
            }
            Divider()
            Button("Previous Disc") { coordinator.selectDisc(offset: -1) }
                .keyboardShortcut("[")
                .disabled(!coordinator.canMoveSelectedDisc(by: -1))
            Button("Next Disc") { coordinator.selectDisc(offset: 1) }
                .keyboardShortcut("]")
                .disabled(!coordinator.canMoveSelectedDisc(by: 1))
            Divider()
            Button(coordinator.showsActivity ? "Hide Activity" : "Show Activity") { coordinator.showsActivity.toggle() }
                .keyboardShortcut("a", modifiers: [.command, .option])
        }
        CommandMenu("Disc") {
            Button("Start") { coordinator.start() }
                .keyboardShortcut(.return)
                .disabled(coordinator.startBlockedReason != nil)
            Button("Stop") { coordinator.requestStop() }
                .keyboardShortcut(".")
                .disabled(!coordinator.isRunning || coordinator.stopRequested)
            Divider()
            discItems
            Divider()
            Button("Retry All") { coordinator.retryFailed() }
                .disabled(!coordinator.jobs.contains { $0.status.canRetry })
            Button("Clear Done") { coordinator.clearFinished() }
                .disabled(!coordinator.jobs.contains { $0.status == .done })
        }
    }

    @ViewBuilder
    private var discItems: some View {
        let editable = selected?.status.isEditable ?? false
        Button("Add Subtitles…") { if let selected { coordinator.chooseSubtitles(for: selected) } }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!editable)
        if Features.discMenus {
            Button("Add Extras…") { if let selected { coordinator.chooseExtras(for: selected) } }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!editable)
            if let selected, selected.menu != nil {
                Button("Remove Menu") { coordinator.setMenu(nil, for: selected.id, action: "Remove Menu") }
                    .disabled(!editable)
            } else {
                Button("Add a Menu") {
                    if let selected { coordinator.addMenu(to: selected) }
                    coordinator.tab = .menu
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!editable)
            }
        }
        Divider()
        Button("Move Up") { coordinator.moveSelectedDisc(by: -1) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(!coordinator.canMoveSelectedDisc(by: -1))
        Button("Move Down") { coordinator.moveSelectedDisc(by: 1) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!coordinator.canMoveSelectedDisc(by: 1))
        Divider()
        Button("Retry") { if let selected { coordinator.retry(selected) } }
            .keyboardShortcut("r")
            .disabled(!(selected?.status.canRetry ?? false))
        Button("Show Log") { if let selected { coordinator.openLog(of: selected) } }
            .keyboardShortcut("l")
            .disabled(selected?.logURL == nil)
        // No shortcut: ⌘⌫ would reach here before a text field. The Delete
        // key works in the list.
        Button("Remove") { if let selected { coordinator.requestRemove(selected) } }
            .disabled(selected == nil || selected?.status == .running)
    }
}
