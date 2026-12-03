import Foundation
import SwiftUI
import AppKit

/// Drives the UI: the job queue, the sidebar settings and the run loop.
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
    /// Queue rows showing their format, audio, subtitle and menu controls.
    @Published var expandedJobIDs: Set<UUID> = []

    /// The queue run. Internal so tests can stand in a run without encoding.
    var runTask: Task<Void, Never>?
    /// Files being probed right now, so the same file added twice at once
    /// (Open With plus a drop) becomes one job.
    private var loading: Set<URL> = []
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

    init(defaults: UserDefaults = .standard, queueFile: URL? = nil, discoversTools: Bool = true) {
        self.defaults = defaults
        self.queueFile = queueFile
        self.discoversTools = discoversTools
        self.settings = EncodeSettings.load(from: defaults)
    }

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
            Task {
                let caps = await ToolLocator.capabilities(ffmpeg: found.ffmpeg)
                self.capabilities = caps
            }
            if !didRestoreQueue {
                didRestoreQueue = true
                // Set here, not in the task, so Start and adds wait from now.
                isRestoring = true
                Task { await restoreQueue() }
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

    /// File › Add Files… and the toolbar button: pick masters or folders.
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
        if !failures.isEmpty {
            errorTitle = failures.count == 1 ? "This file wasn't added" : "\(failures.count) files weren't added"
            errorMessage = failures.joined(separator: "\n\n")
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
            if let index = unrestored.firstIndex(where: {
                URL(fileURLWithPath: $0.inputPath).standardizedFileURL == key
            }) {
                unrestored[index].apply(to: &job)
                unrestored.remove(at: index)
            }
            jobs.append(job)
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
        mutateEditable(jobID) { $0.subtitleURL = url }
    }

    func setSubtitleLanguage(_ code: String, for jobID: UUID) {
        mutateEditable(jobID) { $0.subtitleLanguageCode = code }
    }

    func setAudioSource(_ source: AudioSource, for jobID: UUID) {
        mutateEditable(jobID) { $0.audioSource = source }
    }

    func setMenu(_ menu: MenuTemplate?, for jobID: UUID) {
        mutateEditable(jobID) { $0.menu = menu }
    }

    /// Chapter times for a job under the current settings; the menu's scene
    /// pages follow them.
    func chapters(for job: EncodeJob) -> [Double] {
        settings.chapters.chapterTimes(duration: job.mediaInfo.duration)
    }

    func setStandardOverride(_ standard: VideoStandard?, for jobID: UUID) {
        mutateEditable(jobID) { $0.standardOverride = standard }
    }

    func plan(for job: EncodeJob) -> EncodePlan {
        EncodePlan.make(EncodeRequest(job: job, settings: settings), capabilities: capabilities)
    }

    // MARK: - Queue management

    func toggleExpanded(_ id: UUID) {
        if expandedJobIDs.contains(id) { expandedJobIDs.remove(id) } else { expandedJobIDs.insert(id) }
    }

    func removeJob(_ job: EncodeJob) {
        guard job.status != .running else { return }
        jobs.removeAll { $0.id == job.id }
        expandedJobIDs.remove(job.id)
    }

    func retry(_ job: EncodeJob) {
        mutateJob(id: job.id) {
            guard $0.status.canRetry else { return }
            $0.status = .pending
            $0.startedOutputMode = nil
            $0.startedStandard = nil
            $0.stage = .idle
            $0.progress = 0
            $0.errorMessage = nil
        }
    }

    func retryFailed() {
        for job in jobs where job.status.canRetry { retry(job) }
    }

    func clearFinished() {
        jobs.removeAll { $0.status == .done }
    }

    // MARK: - Run

    func start() {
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

    /// The toolbar, footer and Queue › Stop (⌘.) come here. Past 5% the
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
        alert.informativeText = "\(job.inputURL.lastPathComponent) is \(Int(job.progress * 100))% encoded. Stopping deletes what's done so far. The rest of the queue stays."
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
        mutateJob(id: jobID) {
            $0.status = .running
            $0.startedOutputMode = request.settings.outputMode
            $0.startedStandard = request.standard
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
                $0.stage = .idle
                $0.progress = 0
            }
            return false
        } catch {
            let message = error.localizedDescription
            appendLog("  ✗ \(message)")
            mutateJob(id: jobID) {
                $0.status = .failed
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
    /// missing) can't save an empty queue over the real one.
    private(set) var queueLoaded = false
    /// Saved entries whose drive isn't connected. They're written back
    /// unchanged so a later launch, with the drive, can restore them.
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
        guard let saved = try? JSONDecoder().decode([SavedJob].self, from: data) else {
            // Nothing in it can come back, so it may be replaced.
            appendLog("The saved queue couldn't be read; starting with an empty queue.")
            queueLoaded = true
            return nil
        }
        var restored: [EncodeJob] = []
        var kept: [SavedJob] = []
        var offline: [String] = []
        var missing: [String] = []
        var unreadable: [String] = []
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
                entry.apply(to: &job)
                restored.append(job)
            } catch {
                unreadable.append(Self.unreadableMessage(for: url, error: error))
            }
        }
        // A master added some other way before the restore keeps its own job.
        let present = Set(jobs.filter { $0.status != .done }.map { $0.inputURL.standardizedFileURL })
        restored.removeAll { present.contains($0.inputURL.standardizedFileURL) }
        for job in restored { logAdded(job) }
        unrestored = kept
        queueLoaded = true
        jobs = restored + jobs

        let count = offline.count + missing.count + unreadable.count
        guard count > 0 else { return nil }
        var lines: [String] = []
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
        return (count == 1 ? "1 disc wasn't restored" : "\(count) discs weren't restored",
                lines.joined(separator: "\n\n"))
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

    private func mutateEditable(_ id: UUID, _ block: (inout EncodeJob) -> Void) {
        mutateJob(id: id) {
            guard $0.status.isEditable else { return }
            block(&$0)
        }
    }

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
