import Foundation
import SwiftUI
import AppKit

/// The parts of a disc the workspace shows one at a time.
enum WorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case disc, chapters, menu, extras
    var id: String { rawValue }

    var title: String {
        switch self {
        case .disc: return "Disc"
        case .chapters: return "Chapters"
        case .menu: return "Menu"
        case .extras: return "Extras"
        }
    }
}

/// Drives the UI: the job queue, the shared settings and the run loop.
/// The encode itself lives in `EncodePipeline`.
@MainActor
final class EncodeCoordinator: ObservableObject {
    @Published var jobs: [EncodeJob] = [] {
        didSet {
            scheduleQueueSave()
            // Removing or retrying a disc mid-run changes how many are left.
            if runningJobID != nil { updateRunBadge() }
        }
    }
    @Published var runningJobID: UUID?
    @Published var log: String = ""
    @Published var settings: EncodeSettings {
        didSet { if settings != oldValue { settings.save(to: defaults) } }
    }
    @Published var errorMessage: String?
    /// Headline for the alert showing `errorMessage`.
    @Published var errorTitle = "Lacquer couldn't continue"
    @Published var tools: ExternalTools?
    @Published var capabilities: BluRayEncoder.Capabilities = .none
    @Published private(set) var stopRequested = false
    /// The disc shown in the workspace, and which of its tabs. Both are
    /// remembered for the next launch.
    @Published var selectedJobID: UUID? {
        didSet {
            if let job = selectedJob { defaults.set(job.inputURL.path, forKey: Self.selectedDiscKey) }
        }
    }
    @Published var tab: WorkspaceTab {
        didSet { defaults.set(tab.rawValue, forKey: Self.tabKey) }
    }
    func show(error message: String, title: String) {
        errorTitle = title
        errorMessage = message
    }

    /// The Activity panel at the bottom of the window.
    @Published var showsActivity = false
    @Published private(set) var undoStack: [UndoStep] = []
    @Published private(set) var redoStack: [UndoStep] = []
    /// The clock undo merging reads; tests replace it.
    var now: () -> Date = Date.init
    /// Menu designs saved for other discs.
    let designs: MenuDesignLibrary

    /// The queue run. Internal so tests can stand in a run without encoding.
    var runTask: Task<Void, Never>?
    /// Files being probed right now, so the same file added twice at once
    /// (Open With plus a drop) becomes one job.
    private var loading: Set<URL> = []
    /// Discs with extras being read, and how many drops of them. Such a
    /// disc doesn't start until they're in.
    @Published private(set) var readingExtras: [UUID: Int] = [:]
    /// The subtitles and extras that didn't come back with a master added by hand.
    private var leftBehind = LeftBehind()
    /// Files added while the saved queue is coming back; they're added
    /// after it, so a master already in it isn't added twice.
    private var deferredInputs: [URL] = []

    /// Where settings are loaded from and saved to. Snapshot and tests pass
    /// their own suite so they never touch the user's preferences.
    let defaults: UserDefaults
    /// Where the queue is saved between launches; nil keeps it in memory
    /// only (Snapshot, tests).
    let queueFile: URL?
    /// False for `--snapshot`, which brings stand-in tools: the window's
    /// onAppear would otherwise swap in this Mac's tools or raise the
    /// missing-tools alert.
    let discoversTools: Bool

    /// The Burn a Disc window's. It outlives the window, as a burn does.
    let burner: BurnModel

    init(defaults: UserDefaults = .standard, queueFile: URL? = nil, discoversTools: Bool = true,
         designsFile: URL? = nil, burner: BurnModel? = nil) {
        self.burner = burner ?? BurnModel()
        self.defaults = defaults
        self.designs = MenuDesignLibrary(file: designsFile)
        self.queueFile = queueFile
        self.discoversTools = discoversTools
        self.settings = EncodeSettings.load(from: defaults)
        let savedTab = defaults.string(forKey: Self.tabKey).flatMap(WorkspaceTab.init(rawValue:))
        self.tab = savedTab.flatMap { WorkspaceTab.available.contains($0) ? $0 : nil } ?? .disc
    }

    static let selectedDiscKey = "selectedDisc"
    static let tabKey = "workspaceTab"

    var selectedJob: EncodeJob? { jobs.first { $0.id == selectedJobID } }

    /// ~/Library/Application Support/Lacquer/queue.json
    static var defaultQueueFile: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Lacquer", isDirectory: true)
            .appendingPathComponent("queue.json")
    }

    var isRunning: Bool { runTask != nil }
    var hasPendingJobs: Bool { jobs.contains { $0.status == .pending } }

    // MARK: - Setup

    func loadTools() {
        guard discoversTools else { return }
        do {
            let found = try ToolLocator.locate()
            tools = found
            if !didRestoreQueue {
                didRestoreQueue = true
                // Set here, not in the task, so Start and adds wait from now.
                isRestoring = true
                Task {
                    // Before any disc: whether HDR can be converted decides how
                    // its pictures look, and those are kept.
                    capabilities = await ToolLocator.capabilities(ffmpeg: found.ffmpeg)
                    await restoreQueue()
                }
            }
        } catch {
            tools = nil
            errorTitle = "Encoding tools are missing"
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Input

    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "mxf", "mkv", "avi", "mts", "m2ts", "ts", "mpg", "mpeg", "webm"
    ]

    /// Every Add Films button and menu item: pick masters or folders.
    func chooseAndAddFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .quickTimeMovie, .mpeg4Movie, .folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await loadInputs(urls) }
    }

    func loadInputs(_ urls: [URL]) async {
        if isRestoring {
            deferredInputs += urls
            return
        }
        // Expand dropped folders one level so a folder of reels works.
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                let children = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                files += children
                    .filter { Self.videoExtensions.contains($0.pathExtension.lowercased()) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                files.append(url)
            }
        }
        var failures: [String] = []
        for url in files {
            if let reason = await loadInput(url) { failures.append(reason) }
        }
        if !failures.isEmpty || !leftBehind.notes.isEmpty {
            errorTitle = failures.isEmpty ? LeftBehind.title
                : failures.count == 1 ? "This file wasn't added" : "\(failures.count) files weren't added"
            errorMessage = (failures + leftBehind.notes).joined(separator: "\n\n")
            leftBehind = LeftBehind()
        }
    }

    /// Returns a failure message instead of alerting, so a multi-file drop
    /// reports every bad file in one alert.
    @discardableResult
    func loadInput(_ url: URL) async -> String? {
        guard let tools else {
            return "The encoding tools weren't found, so \(url.lastPathComponent) can't be read."
        }
        let key = url.standardizedFileURL
        if loading.contains(key) || jobs.contains(where: { $0.inputURL.standardizedFileURL == key && $0.status != .done }) {
            return nil
        }
        loading.insert(key)
        defer { loading.remove(key) }
        do {
            let info = try await MediaProbe(ffprobe: tools.ffprobe).probe(url)
            var job = EncodeJob(inputURL: url, mediaInfo: info)
            // A master held back because its drive was offline gets its saved
            // choices when the drive comes back and it's added again.
            func isThisMaster(_ entry: SavedJob) -> Bool {
                URL(fileURLWithPath: entry.inputPath).standardizedFileURL == key
            }
            if let entry = unrestored.first(where: isThisMaster) {
                let left = await restore(entry, to: &job, ffprobe: tools.ffprobe)
                leftBehind.add(left)
                // Not before the disc can join the list: quitting while the extras are read would lose it.
                unrestored.removeAll(where: isThisMaster)
            }
            jobs.append(job)
            if selectedJobID == nil { selectedJobID = job.id }
            logAdded(job)
            return nil
        } catch {
            return Self.unreadableMessage(for: url, error: error)
        }
    }

    private func logAdded(_ job: EncodeJob) {
        let info = job.mediaInfo
        appendLog(String(
            format: "+ %@  %d×%d  %@ fps%@  %@  %@",
            job.inputURL.lastPathComponent,
            info.width, info.height,
            VideoStandard.formatRate(info.frameRate),
            info.sourceIsInterlaced ? " interlaced" : "",
            info.videoCodec,
            formatDuration(info.duration)
        ))
        appendLog("    audio: \(info.label(for: job.audioSource))")
    }

    /// ffprobe's own errors ("moov atom not found") mean little to most
    /// people; say what's likely wrong and what to do.
    static func unreadableMessage(for url: URL, error: Error) -> String {
        let name = url.lastPathComponent
        let detail = "\(error)"
        if detail.contains("moov atom not found") {
            return "\(name) isn't a complete movie file. If it's still exporting or copying, wait for it to finish and add it again."
        }
        if detail.contains("No video stream") {
            return "\(name) has no video, so there's nothing to put on a disc."
        }
        if detail.contains("Invalid data found") {
            return "\(name) isn't a video format Lacquer can read. Export a ProRes, DNxHR, H.264 or HEVC master and add that."
        }
        return "\(name) couldn't be read. \(error.localizedDescription)"
    }

    // MARK: - Per-job settings

    /// Mutators are no-ops while the job is running; the pipeline has
    /// already taken its snapshot.
    func setSubtitle(_ url: URL?, for jobID: UUID) {
        edit(jobID, url == nil ? "Remove Subtitles" : "Add Subtitles") { $0.subtitleURL = url }
    }

    func setSubtitleLanguage(_ code: String, for jobID: UUID) {
        edit(jobID, "Change Subtitle Language") { $0.subtitleLanguageCode = code }
    }

    func setAudioSource(_ source: AudioSource, for jobID: UUID) {
        edit(jobID, "Change Audio Track") { $0.audioSource = source }
    }

    /// `merging`: changes with the same key within a moment of each other
    /// (typing, dragging a slider) undo as one step.
    func setMenu(_ menu: MenuTemplate?, for jobID: UUID, action: String = "Change Menu", merging key: String? = nil) {
        edit(jobID, action, merging: key) { $0.menu = menu }
    }

    /// The chapters a disc gets: its own, or the ones the setting for every
    /// disc makes. The menu's scene pages follow them.
    func chapters(for job: EncodeJob) -> [DiscChapter] {
        job.resolvedChapters(with: settings)
    }

    /// Gives a disc its own chapters; nil goes back to the setting for every disc.
    func setChapters(_ chapters: [DiscChapter]?, for jobID: UUID, action: String = "Change Chapters",
                     merging key: String? = nil) {
        edit(jobID, action, merging: key) { job in
            let duration = job.mediaInfo.pictureDuration
            job.chapters = chapters.map { DiscChapter.normalized($0, duration: duration) }
        }
    }

    func setStandardOverride(_ standard: VideoStandard?, for jobID: UUID) {
        edit(jobID, "Change Format") { $0.standardOverride = standard }
    }

    /// What the menu shows besides its design: chapters, extras, subtitles.
    func menuContent(for job: EncodeJob) -> MenuContent {
        MenuContent(chapters: chapters(for: job),
                    extras: MenuContent.extras(job.extras, canTonemap: capabilities.canTonemapHDR),
                    hasSubtitles: job.subtitleURL != nil)
    }

    /// Puts a saved design on several discs. A disc without a menu gets one.
    /// Undoes as one step. Returns how many discs changed.
    @discardableResult
    func applyDesign(_ design: MenuDesign, to jobIDs: [UUID], action: String? = nil) -> Int {
        let group = UUID()
        var changed = 0
        for id in jobIDs {
            let before = jobs.first { $0.id == id }?.menu
            edit(id, action ?? "Apply \(design.name)", group: group) {
                let base = $0.menu ?? .suggested(forFilm: $0.inputURL, duration: $0.mediaInfo.pictureDuration)
                $0.menu = design.applied(to: base)
            }
            if jobs.first(where: { $0.id == id })?.menu != before { changed += 1 }
        }
        return changed
    }

    // MARK: - Extras

    /// Probes the files and adds them to a disc as bonus films. Reports
    /// every file that couldn't be read in one alert.
    func addExtras(_ urls: [URL], to jobID: UUID) async {
        guard let tools else { return }
        readingExtras[jobID, default: 0] += 1
        defer {
            let left = (readingExtras[jobID] ?? 1) - 1
            readingExtras[jobID] = left > 0 ? left : nil
        }
        var added: [DiscExtra] = []
        var failures: [String] = []
        for url in urls {
            do {
                let extra = DiscExtra(url: url, mediaInfo: try await MediaProbe(ffprobe: tools.ffprobe).probe(url))
                if extra.isTooShort {
                    failures.append("\(url.lastPathComponent) is under a second long, too short for a disc.")
                } else {
                    added.append(extra)
                }
            } catch {
                failures.append(Self.unreadableMessage(for: url, error: error))
            }
        }
        if !added.isEmpty {
            if let job = jobs.first(where: { $0.id == jobID }), !job.status.isEditable {
                failures += added.map { "\($0.url.lastPathComponent) came too late: \(job.name) has started." }
            }
            edit(jobID, added.count == 1 ? "Add Extra" : "Add Extras") { job in
                let present = Set(job.extras.map(\.url.standardizedFileURL))
                for extra in added where !present.contains(extra.url.standardizedFileURL) {
                    // Its drive is back: it takes up where it left off.
                    if let i = job.offlineExtras.firstIndex(where: { $0.url.standardizedFileURL == extra.url.standardizedFileURL }) {
                        let back = job.offlineExtras.remove(at: i)
                        let returned = back.saved.restored(with: extra.mediaInfo)
                        job.extras.insert(returned, at: back.place(in: job.extras))
                        // The ones still away that came after it still do.
                        for later in job.offlineExtras.indices[i...] { job.offlineExtras[later].after.append(returned.id) }
                    } else {
                        job.extras.append(extra)
                    }
                }
            }
        }
        if !failures.isEmpty {
            errorTitle = failures.count == 1 ? "This extra wasn't added" : "\(failures.count) extras weren't added"
            errorMessage = failures.joined(separator: "\n\n")
        }
    }

    func setExtras(_ extras: [DiscExtra], for jobID: UUID, action: String = "Change Extras", merging key: String? = nil) {
        edit(jobID, action, merging: key) { $0.extras = extras }
    }

    // MARK: - Undo

    /// Everything a person can change about one disc. An undo step swaps a
    /// whole copy, so no change needs its own inverse.
    struct DiscEdits: Equatable {
        var standardOverride: VideoStandard?
        var audioSource: AudioSource
        var subtitleURL: URL?
        var subtitleLanguageCode: String
        var menu: MenuTemplate?
        var chapters: [DiscChapter]?
        var extras: [DiscExtra]
        var offlineExtras: [OfflineExtra]

        init(_ job: EncodeJob) {
            standardOverride = job.standardOverride
            audioSource = job.audioSource
            subtitleURL = job.subtitleURL
            subtitleLanguageCode = job.subtitleLanguageCode
            menu = job.menu
            chapters = job.chapters
            extras = job.extras
            offlineExtras = job.offlineExtras
        }

        func apply(to job: inout EncodeJob) {
            job.standardOverride = standardOverride
            job.audioSource = audioSource
            job.subtitleURL = subtitleURL
            job.subtitleLanguageCode = subtitleLanguageCode
            job.menu = menu
            job.chapters = chapters
            job.extras = extras
            job.offlineExtras = offlineExtras
        }
    }

    struct UndoStep: Equatable {
        enum State: Equatable {
            case disc(DiscEdits)
            /// The settings every disc shares.
            case shared(EncodeSettings)
        }

        /// nil for the shared settings.
        var jobID: UUID?
        var name: String
        var before: State
        var after: State
        var key: String?
        var time: Date
        /// Steps made together, such as one design put on several discs,
        /// undo together.
        var group: UUID?
    }

    static let undoLimit = 200
    /// Same-key changes closer together than this undo as one.
    static let undoMergeWindow: TimeInterval = 1.5

    /// Every change to a disc goes through here, so all of them can be
    /// undone. A no-op while the disc is encoding or done.
    func edit(_ id: UUID, _ name: String, merging key: String? = nil, group: UUID? = nil,
              _ change: (inout EncodeJob) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].status.isEditable else { return }
        let before = DiscEdits(jobs[index])
        var job = jobs[index]
        change(&job)
        let after = DiscEdits(job)
        guard after != before else { return }
        jobs[index] = job
        record(UndoStep(jobID: id, name: name, before: .disc(before), after: .disc(after), key: key, time: now(),
                        group: group))
    }

    /// Every change a person makes to the settings all discs share goes
    /// through here, so it can be undone too.
    func editSettings(_ name: String, merging key: String? = nil, _ change: (inout EncodeSettings) -> Void) {
        let before = settings
        var after = settings
        change(&after)
        guard after != before else { return }
        settings = after
        record(UndoStep(jobID: nil, name: name, before: .shared(before), after: .shared(after), key: key, time: now()))
    }

    private func record(_ step: UndoStep) {
        redoStack = []
        if let key = step.key, let last = undoStack.last, last.key == key, last.jobID == step.jobID,
           step.time.timeIntervalSince(last.time) < Self.undoMergeWindow {
            undoStack[undoStack.count - 1].after = step.after
            undoStack[undoStack.count - 1].time = step.time
            // Typed and then deleted again: nothing left to undo.
            if last.before == step.after { undoStack.removeLast() }
            return
        }
        undoStack.append(step)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    /// A disc that has started keeps what it has. The shared settings can
    /// always change; only discs still waiting read them.
    private func canChange(_ step: UndoStep) -> Bool {
        guard let id = step.jobID else { return true }
        return jobs.first { $0.id == id }?.status.isEditable ?? false
    }

    private func restore(_ state: UndoStep.State, of step: UndoStep) {
        guard canChange(step) else { return }
        switch state {
        case .shared(let old): settings = old
        case .disc(let edits): if let id = step.jobID { mutateJob(id: id) { edits.apply(to: &$0) } }
        }
    }

    var canUndo: Bool { Self.lastSteps(undoStack).contains(where: canChange) }
    var canRedo: Bool { Self.lastSteps(redoStack).contains(where: canChange) }

    /// The newest step and the others made with it, newest first.
    private static func lastSteps(_ stack: [UndoStep]) -> [UndoStep] {
        guard let last = stack.last else { return [] }
        guard let group = last.group else { return [last] }
        return Array(stack.reversed().prefix { $0.group == group })
    }

    func undo() {
        guard canUndo else { return }
        let steps = Self.lastSteps(undoStack)
        undoStack.removeLast(steps.count)
        for step in steps { restore(step.before, of: step) }
        redoStack += steps
        select(oneOf: steps)
    }

    func redo() {
        guard canRedo else { return }
        let steps = Self.lastSteps(redoStack)
        redoStack.removeLast(steps.count)
        for step in steps { restore(step.after, of: step) }
        // Typing after a redo starts a new step.
        undoStack += steps.map {
            var done = $0
            done.key = nil
            return done
        }
        select(oneOf: steps)
    }

    /// Shows what the undo changed, staying on the disc shown when it's among them.
    private func select(oneOf steps: [UndoStep]) {
        if steps.contains(where: { $0.jobID == nil }) {
            tab = .disc
        } else if !steps.contains(where: { $0.jobID == selectedJobID }) { selectedJobID = steps.first?.jobID }
    }

    private func dropUndo(for id: UUID) {
        undoStack.removeAll { $0.jobID == id }
        redoStack.removeAll { $0.jobID == id }
    }

    func plan(for job: EncodeJob) -> EncodePlan {
        EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: capabilities)
    }

    // MARK: - Queue management

    func removeJob(_ job: EncodeJob) {
        // As it is now: it may have started while Remove was asking.
        guard let index = jobs.firstIndex(where: { $0.id == job.id }), jobs[index].status != .running else { return }
        // The row that takes its place, or the one before it at the end.
        if selectedJobID == job.id {
            let next = index + 1 < jobs.count ? index + 1 : index - 1
            selectedJobID = jobs.indices.contains(next) ? jobs[next].id : nil
        }
        jobs.remove(at: index)
        dropUndo(for: job.id)
        if jobs.isEmpty { tab = .disc }
    }

    /// The Delete key and Remove come here. Removing can't be undone, so a
    /// disc with work in it asks first.
    func requestRemove(_ job: EncodeJob) {
        guard jobs.first(where: { $0.id == job.id })?.status != .running else { return NSSound.beep() }
        let untouched = EncodeJob(inputURL: job.inputURL, mediaInfo: job.mediaInfo)
        let hasWork = job.status != .done && DiscEdits(job) != DiscEdits(untouched)
        if !hasWork || confirmRemove(job) { removeJob(job) }
    }

    /// Asks whether to remove `job`. Tests replace it so no alert shows.
    var confirmRemove: (EncodeJob) -> Bool = { job in
        let alert = NSAlert()
        alert.messageText = "Remove “\(job.name)” from the list?"
        alert.informativeText = "What you set up for this disc is lost. The master stays where it is."
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Discs encode in list order, so dragging one up runs it sooner.
    func moveJobs(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moved = source.sorted().compactMap { jobs.indices.contains($0) ? jobs[$0] : nil }
        guard !moved.isEmpty else { return }
        var result = jobs.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let insertion = min(max(0, destination - source.filter { $0 < destination }.count), result.count)
        result.insert(contentsOf: moved, at: insertion)
        jobs = result
    }

    func retry(_ job: EncodeJob) {
        mutateJob(id: job.id) {
            guard $0.status.canRetry else { return }
            $0.status = .pending
            $0.stage = .idle
            $0.progress = 0
            $0.errorMessage = nil
        }
    }

    func retryFailed() {
        for job in jobs where job.status.canRetry { retry(job) }
    }

    func clearFinished() {
        for job in jobs where job.status == .done { removeJob(job) }
    }

    // MARK: - Run

    func start() {
        // A time counts once its field gives up the keyboard, which ⌘↩ and
        // the menu bar don't ask of it. It has until the first disc runs.
        for window in NSApp?.windows ?? [] where (window.firstResponder as? NSText)?.isFieldEditor == true {
            window.makeFirstResponder(nil)
        }
        guard runTask == nil, tools != nil, !isRestoring else { return }
        // A chosen output folder that can't be written would fail every
        // job in turn; catch it once, up front.
        if let folder = settings.outputFolder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !EncodePipeline.isWritable(folder) {
                errorTitle = "Can't save to that folder"
                errorMessage = "Lacquer can't save to \(folder.path). Choose another folder under Save to, or set it back to next to each master."
                return
            }
        }
        stopRequested = false
        Notifier.requestAuthorizationIfNeeded()
        runTask = Task { [weak self] in
            // A pop-up menu applies its new value a beat after it closes, so
            // "pick BDMV, press ⌘↩" could start with the old setting. Give
            // that change time to land before the first job reads settings.
            try? await Task.sleep(nanoseconds: 350_000_000)
            if !Task.isCancelled { await self?.runQueue() }
            self?.runTask = nil
        }
    }

    /// The toolbar and Disc › Stop (⌘.) come here. Past 5% the
    /// encode is real work, so ask before throwing it away; Return keeps
    /// encoding. Quit goes through `stopForQuit()`; it asks on its own.
    func requestStop() {
        guard isRunning, !stopRequested else { return }
        guard let job = jobs.first(where: { $0.status == .running }), job.progress >= 0.05 else {
            stop()
            return
        }
        guard confirmStop(job) else { return }
        // The queue keeps going while the alert is up. If the confirmed disc
        // finished and the next one started, the next one keeps encoding.
        if isRunning, runningJobID == job.id { stop() }
    }

    /// Asks whether to stop `job`. Tests replace it so no alert shows.
    var confirmStop: (EncodeJob) -> Bool = { job in
        let alert = NSAlert()
        alert.messageText = "Stop and delete the partial disc?"
        alert.informativeText = "\(job.inputURL.lastPathComponent) is \(Int(job.progress * 100))% encoded. Stopping deletes what's done so far. The other discs stay in the list."
        alert.addButton(withTitle: "Keep Encoding")
        let stop = alert.addButton(withTitle: "Stop")
        stop.hasDestructiveAction = true
        alert.alertStyle = .warning
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Stops the running job (its partial output is deleted) and leaves the
    /// rest of the queue pending.
    func stop() {
        stopRequested = true
        runTask?.cancel()
    }

    /// Stops the running job and returns once its cleanup (deleting the
    /// partial output, closing the log) has finished.
    func stopAndWait() async {
        guard let task = runTask else { return }
        stop()
        await task.value
    }

    /// Quit: marks the disc encoding now to run again next launch and stops
    /// it in the same step, then saves. A disc already stopped with Stop
    /// stays stopped.
    func stopForQuit() async {
        if !stopRequested { interruptedByQuit = runningJobID }
        await stopAndWait()
        saveQueueNow()
    }

    private func runQueue() async {
        // Keep the Mac awake for the whole queue; idle sleep would pause
        // a multi-hour encode.
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Encoding a Blu-ray"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        var finished = 0
        var failed = 0
        var names: [String] = []
        while !Task.isCancelled,
              let job = jobs.first(where: { $0.status == .pending }) {
            guard readingExtras[job.id] == nil else {
                try? await Task.sleep(nanoseconds: 100_000_000)
                continue
            }
            updateRunBadge()
            let ok = await run(job)
            if ok || !Task.isCancelled {
                names.append(job.inputURL.deletingPathExtension().lastPathComponent)
            }
            if ok { finished += 1 } else if !Task.isCancelled { failed += 1 }
        }
        // Failures stay on the badge until the person comes back to look;
        // if Lacquer is in front, they're already looking.
        Notifier.setBadge(stopRequested || NSApp.isActive ? nil : failed)
        if finished + failed > 0 && !stopRequested {
            Notifier.queueFinished(done: finished, failed: failed, names: names)
            appendLog(failed == 0
                ? "Queue finished: \(finished) done."
                : "Queue finished: \(finished) done, \(failed) failed.")
        }
    }

    /// While encoding, the Dock badge counts the discs left, this one included.
    private func updateRunBadge() {
        Notifier.setBadge(jobs.filter { $0.status == .pending || $0.status == .running }.count)
    }

    private func run(_ job: EncodeJob) async -> Bool {
        guard let tools else { return false }
        let jobID = job.id
        runningJobID = jobID
        defer { runningJobID = nil }

        let request = EncodeRequest(job: job, settings: settings)
        let chapters = chapters(for: job)
        // What this disc is made from is settled now.
        dropUndo(for: jobID)
        mutateJob(id: jobID) {
            $0.status = .running
            $0.startedOutputMode = request.settings.outputMode
            $0.startedStandard = request.standard
            $0.startedChapters = chapters
            $0.stage = .checking
            $0.progress = 0
            $0.startedAt = Date()
            $0.errorMessage = nil
        }
        appendLog("")
        appendLog("▶ \(job.inputURL.lastPathComponent)")

        let pipeline = EncodePipeline(tools: tools, capabilities: capabilities)
        do {
            let output = try await pipeline.run(
                request,
                onStage: { [weak self] stage, overall in
                    Task { @MainActor in
                        self?.mutateJob(id: jobID) {
                            guard $0.status == .running else { return }
                            $0.stage = stage
                            $0.progress = overall
                        }
                    }
                },
                onLog: { [weak self] line in
                    Task { @MainActor in self?.appendLog(line) }
                }
            )
            mutateJob(id: jobID) {
                $0.status = .done
                $0.stage = .done
                $0.progress = 1
                $0.outputURL = output.output
                $0.logURL = output.log
            }
            appendLog("  log: \(output.log.lastPathComponent)")
            return true
        } catch is CancellationError {
            appendLog("  ■ stopped")
            mutateJob(id: jobID) {
                $0.status = .cancelled
                $0.startedOutputMode = nil
                $0.startedStandard = nil
                $0.startedChapters = nil
                $0.stage = .idle
                $0.progress = 0
            }
            return false
        } catch {
            let message = error.localizedDescription
            appendLog("  ✗ \(message)")
            mutateJob(id: jobID) {
                $0.status = .failed
                $0.startedOutputMode = nil
                $0.startedStandard = nil
                $0.startedChapters = nil
                $0.stage = .failed
                $0.errorMessage = message
                $0.logURL = (error as? EncodePipeline.PipelineError)?.logURL
            }
            return false
        }
    }

    // MARK: - Saved queue

    private var didRestoreQueue = false
    /// True while the saved queue is being probed back in. Start waits, and
    /// files added meanwhile go in after it.
    @Published private(set) var isRestoring = false
    /// Set once the saved queue has been read, or found absent. Until then
    /// nothing is written, so a launch that never restores (the tools are
    /// missing) can't save an empty queue over the real one. Also stays
    /// unset when part of the file couldn't be read or copied.
    private(set) var queueLoaded = false
    /// Saved entries whose master is on a drive that isn't connected, or
    /// can't be read yet. They're written back unchanged so a later launch
    /// can restore them.
    private var unrestored: [SavedJob] = []
    private var saveTask: Task<Void, Never>?
    private var lastSaved: Data?
    /// The job a quit stopped. It's saved as pending, not stopped, so it
    /// runs again next time.
    private(set) var interruptedByQuit: UUID?

    /// Saves at most every half second. Progress updates change `jobs`
    /// constantly but not what's saved, so unchanged JSON isn't rewritten.
    private func scheduleQueueSave() {
        guard queueFile != nil, queueLoaded, !isRestoring, saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard let self else { return }
            self.saveTask = nil
            self.saveQueueNow()
        }
    }

    func saveQueueNow() {
        guard let queueFile, queueLoaded, !isRestoring else { return }
        var saved = jobs.compactMap { SavedJob($0, interrupted: $0.id == interruptedByQuit) }
        let inQueue = Set(saved.map(\.inputPath))
        saved += unrestored.filter { !inQueue.contains($0.inputPath) }
        guard let data = try? JSONEncoder().encode(saved), data != lastSaved else { return }
        do {
            try FileManager.default.createDirectory(at: queueFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: queueFile, options: .atomic)
            lastSaved = data
        } catch {
            appendLog("Couldn't save the queue: \(error.localizedDescription)")
        }
    }

    /// Probes each saved master again and puts the saved choices back. The
    /// restored discs appear together once every probe is done, ahead of
    /// anything added meanwhile.
    func restoreQueue() async {
        isRestoring = true
        let report = await restoreSavedJobs()
        isRestoring = false
        if jobs.isEmpty { tab = .disc }
        lastSaved = nil
        saveQueueNow()
        if let report {
            errorTitle = report.title
            errorMessage = report.message
        }
        let deferred = deferredInputs
        deferredInputs = []
        if !deferred.isEmpty { await loadInputs(deferred) }
    }

    /// Returns the alert for discs that didn't come back, if any.
    private func restoreSavedJobs() async -> (title: String, message: String)? {
        guard let queueFile else { return nil }
        guard FileManager.default.fileExists(atPath: queueFile.path) else {
            queueLoaded = true
            return nil
        }
        guard let tools, let data = try? Data(contentsOf: queueFile) else { return nil }
        // Each entry on its own, so one that can't be read costs only itself.
        let entries = try? JSONDecoder().decode([SavedEntry?].self, from: data)
        let saved = entries?.compactMap { $0?.job } ?? []
        let broken = entries?.filter { $0?.job == nil } ?? []
        var mayReplace = true
        var copyNote = ""
        if entries == nil || !broken.isEmpty {
            // The next save leaves out what couldn't be read, so the file is
            // copied first. If it can't be, it isn't replaced.
            if let copy = Self.keepUnreadable(queueFile) {
                copyNote = "A copy of the saved queue as it was is at \(copy.path)."
            } else {
                mayReplace = false
                copyNote = "It couldn't be copied, so it was left as it is, and changes to the queue won't be saved this time."
            }
            appendLog("Part of the saved queue couldn't be read. \(copyNote)")
        }
        guard entries != nil else {
            queueLoaded = mayReplace
            return ("The saved queue couldn't be read", "Lacquer started with an empty queue. \(copyNote)")
        }
        var restored: [EncodeJob] = []
        var kept: [SavedJob] = []
        var offline: [String] = []
        var missing: [String] = []
        var unreadable: [String] = []
        var left = LeftBehind()
        var seen: Set<String> = []
        for entry in saved {
            let url = URL(fileURLWithPath: entry.inputPath)
            guard seen.insert(url.standardizedFileURL.path).inserted else { continue }
            guard FileManager.default.fileExists(atPath: url.path) else {
                if Self.isOnDisconnectedVolume(url) {
                    kept.append(entry)
                    offline.append(url.lastPathComponent)
                } else {
                    missing.append(url.lastPathComponent)
                }
                continue
            }
            do {
                var job = EncodeJob(inputURL: url, mediaInfo: try await MediaProbe(ffprobe: tools.ffprobe).probe(url))
                left.add(await restore(entry, to: &job, ffprobe: tools.ffprobe))
                restored.append(job)
            } catch {
                // Still exporting or copying, most likely. It can be read
                // later, so its choices wait like those of an offline master.
                kept.append(entry)
                unreadable.append(Self.unreadableMessage(for: url, error: error))
            }
        }
        // A master added some other way before the restore keeps its own job.
        let present = Set(jobs.filter { $0.status != .done }.map { $0.inputURL.standardizedFileURL })
        restored.removeAll { present.contains($0.inputURL.standardizedFileURL) }
        for job in restored { logAdded(job) }
        unrestored = kept
        queueLoaded = mayReplace
        jobs = restored + jobs
        if selectedJobID == nil {
            let last = defaults.string(forKey: Self.selectedDiscKey)
            selectedJobID = (jobs.first { $0.inputURL.path == last } ?? jobs.first)?.id
        }
        let count = offline.count + missing.count + unreadable.count + broken.count
        var lines = left.notes
        guard count > 0 || !lines.isEmpty else { return nil }
        if !offline.isEmpty {
            lines.append((offline.count == 1 ? "This master is on a drive that isn't connected: "
                                              : "These masters are on a drive that isn't connected: ")
                         + offline.joined(separator: ", ")
                         + ". Connect the drive and open Lacquer again to bring \(offline.count == 1 ? "it" : "them") back.")
        }
        if !missing.isEmpty {
            lines.append((missing.count == 1 ? "This master is missing: " : "These masters are missing: ")
                         + missing.joined(separator: ", ") + ".")
        }
        lines += unreadable
        if !unreadable.isEmpty {
            lines.append("What you set up for \(unreadable.count == 1 ? "this disc" : "these discs") is kept, "
                         + "and comes back when the master can be read and you add it again or open Lacquer again.")
        }
        if !broken.isEmpty {
            let names = broken.map { $0?.inputPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "one without a name" }
            lines.append((broken.count == 1 ? "This entry in the saved queue couldn't be read: "
                                            : "These entries in the saved queue couldn't be read: ")
                         + names.joined(separator: ", ") + ". \(copyNote)")
        }
        let title = count == 0 ? LeftBehind.title
            : count == 1 ? "1 disc wasn't restored" : "\(count) discs weren't restored"
        return (title,
                lines.joined(separator: "\n\n"))
    }

    /// One entry of queue.json, readable or not.
    private struct SavedEntry: Decodable {
        var job: SavedJob?
        var inputPath: String?

        private enum CodingKeys: CodingKey { case inputPath }

        init(from decoder: Decoder) {
            job = try? SavedJob(from: decoder)
            inputPath = try? decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .inputPath)
        }
    }

    /// Copies a queue file that can't all be read to "queue.unreadable.json"
    /// beside it, never over an earlier copy. Nil if that fails.
    private static func keepUnreadable(_ file: URL) -> URL? {
        let fm = FileManager.default
        var number = 1
        while true {
            let name = file.deletingPathExtension().lastPathComponent + ".unreadable" + (number == 1 ? "" : "-\(number)")
            let copy = file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension("json")
            if fm.contentsEqual(atPath: file.path, andPath: copy.path) { return copy }
            if !fm.fileExists(atPath: copy.path) {
                return (try? fm.copyItem(at: file, to: copy)) == nil ? nil : copy
            }
            number += 1
        }
    }

    /// Files that didn't come back with their discs, by name.
    private struct LeftBehind {
        static let title = "Some files weren't restored"
        var offlineSubtitles: [String] = [], lostSubtitles: [String] = []
        var offlineExtras: [String] = [], unreadableExtras: [String] = [], lostExtras: [String] = []

        mutating func add(_ other: LeftBehind) {
            offlineSubtitles += other.offlineSubtitles
            lostSubtitles += other.lostSubtitles
            offlineExtras += other.offlineExtras
            unreadableExtras += other.unreadableExtras
            lostExtras += other.lostExtras
        }

        var notes: [String] {
            func note(_ names: [String], _ one: String, _ many: String, _ then: String = "") -> [String] {
                names.isEmpty ? [] : ["\(names.count == 1 ? one : many): \(names.joined(separator: ", ")).\(then)"]
            }
            let it = offlineExtras.count == 1 ? "it" : "them"
            return note(lostSubtitles, "This subtitle file couldn't be found and was taken off its disc",
                        "These subtitle files couldn't be found and were taken off their discs")
                + note(offlineSubtitles, "This subtitle file is on a drive that isn't connected",
                       "These subtitle files are on a drive that isn't connected", " Connect the drive before you press Start.")
                + note(lostExtras, "This extra couldn't be found and was taken off its disc",
                       "These extras couldn't be found and were taken off their discs")
                + note(offlineExtras, "This extra is on a drive that isn't connected", "These extras are on a drive that isn't connected",
                       " Connect the drive and open Lacquer again to bring \(it) back.")
                + note(unreadableExtras, "This extra can't be read yet", "These extras can't be read yet",
                       " \(unreadableExtras.count == 1 ? "It may still be exporting. It's" : "They may still be exporting. They're") kept with the disc. "
                           + "Once exporting is finished, add \(unreadableExtras.count == 1 ? "it" : "them") again or open Lacquer again.")
        }
    }

    /// Puts the saved choices back on a freshly probed disc. An extra on a
    /// drive that isn't connected, or that can't be read yet, is kept with the
    /// disc for next time.
    private func restore(_ entry: SavedJob, to job: inout EncodeJob, ffprobe: URL) async -> LeftBehind {
        let master = job.inputURL.lastPathComponent
        func name(_ url: URL) -> String { "\(url.lastPathComponent) (on \(master))" }
        var left = LeftBehind()
        entry.apply(to: &job)
        if let subtitle = entry.subtitlePath.map({ URL(fileURLWithPath: $0) }) {
            if job.subtitleURL == nil { left.lostSubtitles.append(name(subtitle)) }
            else if Self.isOnDisconnectedVolume(subtitle) { left.offlineSubtitles.append(name(subtitle)) }
        }
        var seen: Set<URL> = []
        for extra in entry.extras ?? [] {
            let url = URL(fileURLWithPath: extra.path)
            guard seen.insert(url.standardizedFileURL).inserted else { continue }
            if Self.isOnDisconnectedVolume(url) {
                job.offlineExtras.append(OfflineExtra(saved: extra, after: job.extras.map(\.id)))
                left.offlineExtras.append(name(url))
            } else if let info = try? await MediaProbe(ffprobe: ffprobe).probe(url) {
                job.extras.append(extra.restored(with: info))
            } else if FileManager.default.fileExists(atPath: url.path) {
                job.offlineExtras.append(OfflineExtra(saved: extra, after: job.extras.map(\.id), isUnreadable: true))
                left.unreadableExtras.append(name(url))
            } else {
                left.lostExtras.append(name(url))
            }
        }
        return left
    }

    /// True for a file under /Volumes/<name> when that volume isn't
    /// mounted: an external drive or share that's unplugged, not a file
    /// that was moved or deleted.
    nonisolated static func isOnDisconnectedVolume(_ url: URL) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 3, parts[1] == "Volumes" else { return false }
        return !FileManager.default.fileExists(atPath: "/Volumes/" + parts[2])
    }

    // MARK: - Helpers

    private func mutateJob(id: UUID, _ block: (inout EncodeJob) -> Void) {
        if let idx = jobs.firstIndex(where: { $0.id == id }) {
            block(&jobs[idx])
        }
    }

    private func appendLog(_ line: String) {
        log.append(line + "\n")
        // The on-screen log is a summary; the full record is in each job's
        // .log file. Cap it so a long session doesn't grow without bound.
        if log.count > 200_000 {
            log = String(log.suffix(150_000))
        }
    }
}
