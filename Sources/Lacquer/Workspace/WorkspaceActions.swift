import AppKit
import UniformTypeIdentifiers

// Things the window and the menu bar both do.

extension EncodeCoordinator {
    /// Why Start can't run right now, or nil when it can.
    var startBlockedReason: String? {
        if tools == nil { return "The encoding tools weren't found." }
        if isRunning { return "Already encoding." }
        if isRestoring { return "Bringing back the discs from last time…" }
        if !hasPendingJobs {
            return jobs.isEmpty ? "Add a film first." : "Nothing is waiting. Retry a failed disc to run it again."
        }
        return nil
    }

    func addMenu(to job: EncodeJob) {
        setMenu(.suggested(forFilm: job.inputURL, duration: job.mediaInfo.pictureDuration), for: job.id, action: "Add Menu")
    }

    func chooseSubtitles(for job: EncodeJob) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["srt", "vtt"].compactMap { UTType(filenameExtension: $0) } + [.plainText]
        panel.message = "Choose an .srt or .vtt subtitle file for \(job.name)"
        panel.prompt = "Add"
        panel.directoryURL = job.inputURL.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { addSubtitles(url, to: job.id) }
    }

    /// Reads the file first, so a wrong one is refused now and not at Start.
    func addSubtitles(_ url: URL, to jobID: UUID) {
        do {
            _ = try SubtitlePrep.read(url)
            // It may have started while the panel was open.
            if let job = jobs.first(where: { $0.id == jobID }), !job.status.isEditable {
                return show(error: "\(job.name) has started, so they were left off.", title: "Those subtitles weren't added")
            }
            setSubtitle(url, for: jobID)
        } catch {
            show(error: error.localizedDescription, title: "Those subtitles weren't added")
        }
    }

    func chooseExtras(for job: EncodeJob) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .quickTimeMovie, .mpeg4Movie]
        panel.allowsMultipleSelection = true
        panel.message = "Choose trailers, deleted scenes or other bonus films for \(job.name)"
        panel.prompt = "Add"
        panel.directoryURL = job.inputURL.deletingLastPathComponent()
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        tab = .extras
        Task { await addExtras(urls, to: job.id) }
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose where finished discs are saved"
        if panel.runModal() == .OK, let url = panel.url { editSettings("Change Save Location") { $0.outputFolderPath = url.path } }
    }

    func showInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openLog(of job: EncodeJob) {
        if let log = job.logURL { NSWorkspace.shared.open(log) }
    }

    // MARK: List

    /// Selects the disc `offset` rows away, staying inside the list.
    func selectDisc(offset: Int) {
        guard let index = jobs.firstIndex(where: { $0.id == selectedJobID }),
              jobs.indices.contains(index + offset) else { return }
        selectedJobID = jobs[index + offset].id
    }

    func canMoveSelectedDisc(by offset: Int) -> Bool {
        guard let index = jobs.firstIndex(where: { $0.id == selectedJobID }) else { return false }
        return jobs.indices.contains(index + offset)
    }

    /// Moves the selected disc one row up (-1) or down (1).
    func moveSelectedDisc(by offset: Int) {
        guard canMoveSelectedDisc(by: offset), let index = jobs.firstIndex(where: { $0.id == selectedJobID }) else { return }
        moveJobs(fromOffsets: [index], toOffset: offset < 0 ? index + offset : index + offset + 1)
    }
}
