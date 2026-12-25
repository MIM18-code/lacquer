import AppKit
import SwiftUI

enum StudioSection: String, CaseIterable, Identifiable {
    case style, background, text, pages
    var id: String { rawValue }

    /// Short enough for four across.
    var title: String {
        switch self {
        case .style: return "Style"
        case .background: return "Background"
        case .text: return "Text"
        case .pages: return "Pages"
        }
    }

    var fullTitle: String {
        switch self {
        case .style: return "Style and saved designs"
        case .background: return "Background and sound"
        case .text: return "Text and buttons"
        case .pages: return "Scenes and extras"
        }
    }
}

enum StudioMode { case edit, tryIt }

/// The state of one disc's menu editor: which page is up, what's selected,
/// and the newest picture of it. Pages draw off the main thread, one at a
/// time; when one is done the newest change is drawn next, so a drag or a
/// slider shows as many steps as this Mac can draw and never a stale one
/// at the end.
@MainActor
final class StudioModel: ObservableObject {
    @Published private(set) var shown: DrawnPage?
    @Published private(set) var plan: MenuPlan?
    @Published private(set) var missing: [MenuFile] = []
    /// The page couldn't be drawn at all.
    @Published private(set) var problem: String?
    @Published private(set) var isDrawing = false

    @Published private(set) var pageIndex = 0
    @Published private(set) var mode: StudioMode = .edit
    @Published private(set) var remote = MenuRemote()
    /// The button just pressed, drawn in its pressed state for a moment.
    @Published private(set) var pressed: Int?

    @Published var section: StudioSection = .style
    @Published private(set) var selection: MenuGroup?
    @Published private(set) var drag: ActiveDrag?
    /// The line of text being typed on the picture.
    @Published var typing: PlacedText.Role?
    /// Goes up when the preview should take the keyboard.
    @Published private(set) var focusRequests = 0
    @Published var notice: Notice?

    let motion: MotionPreview

    struct ActiveDrag: Equatable {
        var group: MenuGroup
        var startRect: CGRect
        var startOffset: CGSize
        var move: MenuDrag.Move
    }

    struct Notice: Equatable {
        var text: String
        /// The undo steps, made together, that take back what it tells of.
        var steps: UUID?
        /// Something was refused, rather than done.
        var isProblem = false

        /// Undo takes back the newest change, so only offer it while that's this one.
        func canUndo(_ stack: [EncodeCoordinator.UndoStep]) -> Bool { steps != nil && stack.last?.group == steps }
    }

    private(set) var inputs: MenuInputs?
    private var ffmpeg: URL?
    private var drawing: Task<Void, Never>?
    /// The last key that failed, so it isn't tried over and over.
    private var failed: MenuPageKey?
    private var checkedFiles: [MenuFile] = []
    private var ignoresDrag = false
    /// Full-size pages, so going back to one is instant.
    private var recent: [DrawnPage] = []
    private let recentLimit = 5

    typealias Drawer = @Sendable (MenuPageKey, URL) async throws -> DrawnPage
    private let draw: Drawer

    init(motion: MotionPreview? = nil, draw: @escaping Drawer = { try await MenuDrawing.draw($0, ffmpeg: $1) }) {
        self.motion = motion ?? MotionPreview()
        self.draw = draw
    }

    // MARK: Drawing

    /// The disc's menu changed.
    func update(_ new: MenuInputs, ffmpeg: URL) {
        self.ffmpeg = ffmpeg
        if new != inputs {
            inputs = new
            replan()
            findMissing()
            // The music, its volume and the loop aren't in the picture, so it won't be drawn again.
            if wanted == shown?.key { motion.pageChanged(to: motionRequest) }
        }
        drawNext()
    }

    private func replan() {
        guard let current = effectiveInputs else { return }
        let plan = MenuPlanner.plan(template: current.template, content: current.content)
        self.plan = plan
        remote.follow(plan)
        if mode == .tryIt { pageIndex = remote.page }
        if !plan.pages.indices.contains(pageIndex) { pageIndex = 0 }
    }

    /// The disc's inputs with a drag in progress on top.
    private var effectiveInputs: MenuInputs? {
        guard let inputs else { return nil }
        guard let drag else { return inputs }
        var template = inputs.template
        template.placement[drag.group] = drag.move.offset
        return inputs.with(template)
    }

    private var wanted: MenuPageKey? { effectiveInputs?.page(pageIndex) }

    private func drawNext() {
        guard drawing == nil, let ffmpeg, let key = wanted, key != shown?.key, key != failed else { return }
        if let hit = recent.last(where: { $0.key == key }) {
            show(hit)
            return
        }
        isDrawing = true
        let draw = self.draw
        drawing = Task { [weak self] in
            let result: Result<DrawnPage, Error>
            do { result = .success(try await draw(key, ffmpeg)) } catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.drawing = nil
            self.isDrawing = false
            switch result {
            case .success(let page):
                self.keep(page)
                // A page nobody is looking at any more isn't worth showing.
                if page.key.page == self.pageIndex { self.show(page) }
            case .failure(let error):
                self.failed = key
                if key == self.wanted { self.problem = error.localizedDescription }
            }
            self.drawNext()
        }
    }

    private func show(_ page: DrawnPage) {
        shown = page
        problem = nil
        failed = nil
        motion.pageChanged(to: motionRequest)
    }

    private func keep(_ page: DrawnPage) {
        recent.removeAll { $0.key == page.key }
        recent.append(page)
        if recent.count > recentLimit { recent.removeFirst() }
        // The filmstrip and the disc list want the same page, smaller.
        guard drag == nil else { return }
        let picture = page.page, width = MenuThumbnails.width, key = page.key
        Task.detached(priority: .userInitiated) {
            let small = MenuDrawing.picture(of: picture, width: width)
            await MenuThumbnails.shared.store(small, for: key)
        }
    }

    private func findMissing() {
        guard let inputs else { return }
        // `--snapshot` draws its films, so none of them exist.
        let files = MenuFile.used(in: inputs.template, film: inputs.film)
            .filter { $0.use != .film || FrameStore.offline == nil }
        guard files != checkedFiles else { return }
        checkedFiles = files
        Task {
            let gone = await Task.detached { files.filter { !FileManager.default.fileExists(atPath: $0.path) } }.value
            if checkedFiles == files, missing != gone { missing = gone }
        }
    }

    /// Looks for the files again: a drive may be back.
    func retry() {
        failed = nil
        shown = nil
        recent = []
        checkedFiles = []
        findMissing()
        drawNext()
    }

    func close() {
        drawing?.cancel()
        drawing = nil
        motion.stop()
    }

    // MARK: Pages

    func open(page index: Int) {
        guard let plan, plan.pages.indices.contains(index) else { return }
        pageIndex = index
        selection = nil
        typing = nil
        if mode == .tryIt { remote = MenuRemote(plan: plan, page: index) }
        drawNext()
    }

    var currentPage: PlannedPage? {
        guard let plan, plan.pages.indices.contains(pageIndex) else { return nil }
        return plan.pages[pageIndex]
    }

    // MARK: Try it

    func setMode(_ new: StudioMode) {
        guard new != mode else { return }
        mode = new
        selection = nil
        typing = nil
        pressed = nil
        if new == .tryIt { remote = MenuRemote(plan: plan, page: pageIndex) }
        focusPreview()
    }

    func press(_ key: MenuRemote.Key) {
        guard let plan, let inputs else { return }
        if key == .ok, remote.playing == nil {
            // The pressed look shows first, as it does on a player.
            guard pressed == nil else { return }
            pressed = remote.selected
            Task {
                try? await Task.sleep(nanoseconds: 260_000_000)
                guard pressed != nil, mode == .tryIt else { return }
                pressed = nil
                remote.press(.ok, plan: plan, content: inputs.content)
                followRemote()
            }
            return
        }
        pressed = nil
        remote.press(key, plan: plan, content: inputs.content)
        followRemote()
    }

    func point(at button: Int) {
        guard let plan else { return }
        remote.select(button, plan: plan)
    }

    func finishPlaying() {
        guard let plan else { return }
        remote.finishPlaying(plan: plan)
        followRemote()
    }

    private func followRemote() {
        pageIndex = remote.page
        drawNext()
    }

    // MARK: Moving the title and buttons

    func select(_ group: MenuGroup?) {
        selection = group
        if group != nil { section = .text }
        typing = nil
        focusPreview()
    }

    func focusPreview() { focusRequests += 1 }

    /// Where a group is right now, on the 1920×1080 frame.
    func bounds(of group: MenuGroup) -> CGRect? {
        if let drag, drag.group == group { return drag.move.rect }
        return currentPage?.bounds(of: group)
    }

    /// `translation` in frame pixels from where the drag began.
    func drag(_ group: MenuGroup, by translation: CGSize, snap: CGFloat) {
        guard let inputs, pageIndex == 0, !ignoresDrag else { return }
        if drag?.group != group {
            guard let rect = currentPage?.bounds(of: group) else { return }
            let offset = inputs.template.placement[group]
            drag = ActiveDrag(group: group, startRect: rect, startOffset: offset,
                              move: MenuDrag.Move(offset: offset, rect: rect, guides: []))
            selection = group
            typing = nil
            focusPreview()
        }
        guard var current = drag else { return }
        let other = currentPage?.bounds(of: group == .title ? .buttons : .title)
        current.move = MenuDrag.move(current.startRect, offset: current.startOffset, by: translation, other: other, snap: snap)
        guard current != drag else { return }
        drag = current
        drawNext()
    }

    /// Ends the drag and returns the placement to store.
    func endDrag() -> MenuPlacement? {
        ignoresDrag = false
        guard let current = effectiveInputs, drag != nil else { return nil }
        let settled = settledPlacement(current.template)
        // Taken on here too, so nothing draws the old place in the moment
        // before the change comes back from the coordinator.
        var template = current.template
        template.placement = settled
        inputs = current.with(template)
        drag = nil
        replan()
        drawNext()
        return settled
    }

    /// Puts the group back, and leaves it there until the mouse comes up.
    func cancelDrag() {
        drag = nil
        ignoresDrag = true
        drawNext()
    }

    /// The disc has started, or can be changed again. Its handles come and
    /// go with that, so a drag under way never hears the mouse come up, and
    /// one let go too late wasn't stored. Shows what the disc has.
    func editabilityChanged(_ stored: MenuInputs, ffmpeg: URL) {
        drag = nil
        ignoresDrag = false
        typing = nil
        update(stored, ffmpeg: ffmpeg)
    }

    /// The placement after moving a group a few pixels with the keyboard.
    func nudged(_ group: MenuGroup, dx: CGFloat, dy: CGFloat) -> MenuPlacement? {
        guard var template = inputs?.template, pageIndex == 0, let rect = currentPage?.bounds(of: group) else { return nil }
        template.placement[group] = MenuDrag.move(rect, offset: template.placement[group],
                                                  by: CGSize(width: dx, height: dy)).offset
        return settledPlacement(template)
    }

    /// The planner has the last word on where things may go.
    private func settledPlacement(_ template: MenuTemplate) -> MenuPlacement {
        guard let inputs else { return template.placement }
        return MenuPlanner.plan(template: template, content: inputs.content).placement
    }

    /// What's on the disc for the menu to show.
    var content: MenuContent { inputs?.content ?? MenuContent() }

    // MARK: Moving picture

    var filmTracks: AudioSource = .silence {
        didSet { if filmTracks != oldValue { motion.pageChanged(to: motionRequest) } }
    }

    var motionRequest: MotionPreview.Request? {
        guard let inputs, let ffmpeg, let shown else { return nil }
        let sound = inputs.template.sound(film: inputs.film, tracks: filmTracks)
        // Only the main page moves, so a silent menu has nothing to play on the others.
        guard shown.page.motion != nil || sound != nil else { return nil }
        return MotionPreview.Request(page: shown.page, loopSeconds: inputs.template.clampedLoopSeconds, sound: sound, ffmpeg: ffmpeg)
    }

    func togglePlayback() {
        if motion.isActive {
            motion.stop()
        } else if let motionRequest {
            motion.play(motionRequest)
        }
    }

    // MARK: Notices

    func say(_ text: String, undoing steps: UUID? = nil, isProblem: Bool = false) {
        let new = Notice(text: text, steps: steps, isProblem: isProblem)
        notice = new
        if let window = NSApp?.mainWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if notice == new { notice = nil }
        }
    }
}

extension MenuTemplate {
    /// Changes the background. Its own sound only goes with one that moves.
    mutating func setBackground(_ new: MenuBackground) {
        background = new
        if !new.moves, music == .background { music = .none }
    }
}

/// Changes to one disc's menu, by way of the coordinator so they undo.
@MainActor
struct MenuEdits {
    let coordinator: EncodeCoordinator
    let jobID: UUID

    var job: EncodeJob? { coordinator.jobs.first { $0.id == jobID } }
    var template: MenuTemplate { job?.menu ?? MenuTemplate() }

    /// `merging`: continuous changes with the same key undo as one step.
    func change(_ action: String, merging key: String? = nil, _ body: (inout MenuTemplate) -> Void) {
        // A colour panel left open can still call back after the menu is gone.
        guard var menu = job?.menu else { return }
        body(&menu)
        coordinator.setMenu(menu, for: jobID, action: action, merging: key.map { "menu.\($0)" })
    }

    /// A change that uses a file. The queue runs on behind an open panel,
    /// so the disc may have started by the time one is chosen.
    func use(_ file: URL, _ action: String, _ body: (inout MenuTemplate) -> Void) {
        if let job, !job.status.isEditable {
            return coordinator.show(error: "\(file.lastPathComponent) came too late: \(job.name) has started.", title: "The menu wasn't changed")
        }
        change(action, body)
    }

    func binding<V>(_ path: WritableKeyPath<MenuTemplate, V>, _ action: String, merging key: String? = nil) -> Binding<V> {
        Binding { template[keyPath: path] } set: { value in change(action, merging: key) { $0[keyPath: path] = value } }
    }

    /// Puts this disc's look on every other disc that can still change.
    func useOnEveryDisc() -> DesignSpread {
        let design = MenuDesign(name: template.style.displayName, from: template)
        let others = coordinator.jobs.filter { $0.id != jobID }
        let open = others.filter(\.status.isEditable)
        let changed = coordinator.applyDesign(design, to: open.map(\.id), action: "Use Design on Every Disc")
        return DesignSpread(changed: changed, same: open.count - changed, locked: others.count - open.count)
    }
}

/// How "Use on Every Disc" went.
struct DesignSpread: Equatable {
    var changed: Int
    /// Already had this design.
    var same: Int
    /// Encoding or finished.
    var locked: Int

    var message: String {
        var parts: [String]
        switch changed {
        case 0: parts = [same > 0 ? "Every other disc already has this design." : "No other disc could be changed."]
        case 1: parts = ["1 other disc now has this design."]
        default: parts = ["\(changed) other discs now have this design."]
        }
        if locked > 0 { parts.append("\(locked) \(locked == 1 ? "is" : "are") encoding or finished, so \(locked == 1 ? "it was" : "they were") left alone.") }
        return parts.joined(separator: " ")
    }
}
