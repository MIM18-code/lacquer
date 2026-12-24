import SwiftUI
import UniformTypeIdentifiers
import AppKit

/// Colors that belong to Lacquer itself. Lacquer red is the one accent:
/// controls, the fill and progress bars and the Start button all tint with
/// `accent`. Status colours stay semantic (green done, orange caution, red
/// blocked or failed) and always come with an icon. The blue-violet sheen
/// only appears inside the disc graphic.
enum LacquerStyle {
    /// Lacquer red, a touch lighter in dark mode so it holds up on grey.
    static let accent = Color(nsColor: NSColor(name: "LacquerAccent") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0xE0 / 255, green: 0x48 / 255, blue: 0x48 / 255, alpha: 1)
            : NSColor(srgbRed: 0xB0 / 255, green: 0x25 / 255, blue: 0x2A / 255, alpha: 1)
    })
    static let lacquerBright = Color(red: 0.89, green: 0.25, blue: 0.25)
    static let discBlack = Color(red: 0.094, green: 0.094, blue: 0.106)
    static let discSheen = Color(red: 0.42, green: 0.44, blue: 0.95)
}

struct ContentView: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var isDropTargeted = false
    @State private var showActivity = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            SettingsSidebar()
                .navigationSplitViewColumnWidth(min: 290, ideal: 310, max: 380)
        } detail: {
            VStack(spacing: 0) {
                queueArea
                if showActivity {
                    Divider()
                    activityPanel
                }
                if !coordinator.jobs.isEmpty {
                    Divider()
                    footer
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
                return true
            }
            .overlay {
                if isDropTargeted && !coordinator.jobs.isEmpty {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(LacquerStyle.accent, lineWidth: 3)
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
        }
        .navigationTitle(AppInfo.name)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .tint(LacquerStyle.accent)
        .onAppear { coordinator.loadTools() }
        .alert(coordinator.errorTitle, isPresented: .init(
            get: { coordinator.errorMessage != nil },
            set: { if !$0 { coordinator.errorMessage = nil } }
        )) {
            Button("OK") { coordinator.errorMessage = nil }
        } message: {
            Text(coordinator.errorMessage ?? "")
        }
    }

    private var subtitle: String {
        let pending = coordinator.jobs.filter { $0.status == .pending }.count
        if coordinator.isRunning, let job = coordinator.jobs.first(where: { $0.status == .running }) {
            return "Encoding \(job.inputURL.lastPathComponent)"
        }
        let failed = coordinator.jobs.filter { $0.status == .failed }.count
        switch pending {
        case 0 where failed == 1: return "1 disc failed"
        case 0 where failed > 1: return "\(failed) discs failed"
        case 0: return coordinator.jobs.isEmpty ? "Blu-ray discs from a finished master" : "Nothing waiting"
        case 1: return "1 disc waiting"
        default: return "\(pending) discs waiting"
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                pickFiles()
            } label: {
                Label("Add Files", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .help("Add masters to the queue (⌘O)")

            Toggle(isOn: $showActivity) {
                Label("Activity", systemImage: "list.bullet.rectangle")
            }
            .labelStyle(.titleAndIcon)
            .help("Show what each encode is doing")
        }
        // Its own item, so the toolbar keeps its button style.
        ToolbarItem(placement: .primaryAction) {
            if coordinator.isRunning {
                Button {
                    coordinator.requestStop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.bordered)
                .disabled(coordinator.stopRequested)
                .help("Stop the current disc and delete its partial output. The rest of the queue stays. (⌘.)")
            } else {
                Button {
                    coordinator.start()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .labelStyle(.titleAndIcon)
                // The toolbar draws .borderedProminent as a plain toolbar
                // button, so Start uses a drawn filled style there.
                .buttonStyle(PrimaryButtonStyle())
                .disabled(startBlockedReason != nil)
                .help(startBlockedReason ?? "Encode every waiting disc (⌘↩)")
            }
        }
    }

    /// Why Start can't run right now, or nil when it can.
    private var startBlockedReason: String? {
        if coordinator.tools == nil { return "The encoding tools weren't found." }
        if coordinator.isRunning { return "Already encoding." }
        if coordinator.isRestoring { return "Bringing back the saved queue…" }
        if !coordinator.hasPendingJobs {
            return coordinator.jobs.isEmpty ? "Add a master first." : "Nothing is waiting. Retry a failed disc to run it again."
        }
        return nil
    }

    // MARK: - Queue

    @ViewBuilder
    private var queueArea: some View {
        if coordinator.jobs.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(coordinator.jobs) { job in
                        JobRow(
                            job: job,
                            plan: coordinator.plan(for: job),
                            settings: coordinator.settings,
                            chapterCount: coordinator.chapters(for: job).count,
                            expanded: coordinator.expandedJobIDs.contains(job.id),
                            onToggleExpanded: { coordinator.toggleExpanded(job.id) },
                            onRemove: { coordinator.removeJob(job) },
                            onRetry: { coordinator.retry(job) },
                            onReveal: { reveal(job.outputURL) },
                            onOpenLog: { if let log = job.logURL { NSWorkspace.shared.open(log) } },
                            onAttachSubtitle: { attachSubtitle(to: job) },
                            onClearSubtitle: { coordinator.setSubtitle(nil, for: job.id) },
                            onSelectAudio: { coordinator.setAudioSource($0, for: job.id) },
                            onSelectStandard: { coordinator.setStandardOverride($0, for: job.id) },
                            onSelectSubtitleLanguage: { coordinator.setSubtitleLanguage($0, for: job.id) },
                            onEditMenu: {
                                if job.menu == nil {
                                    coordinator.setMenu(.suggested(forFilm: job.inputURL, duration: job.mediaInfo.duration),
                                                        for: job.id)
                                }
                                openWindow(id: "menu", value: job.id)
                            },
                            onRemoveMenu: { coordinator.setMenu(nil, for: job.id) },
                            onRevealSource: { reveal(job.inputURL) }
                        )
                        Divider()
                            .padding(.leading, 70)
                            .padding(.trailing, 18)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private var emptyState: some View {
        let dropping = isDropTargeted
        return VStack(spacing: 14) {
            DiscBadge(status: .done, progress: 1, blocked: false, showsBadge: false)
                .frame(width: 104, height: 104)
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text(dropping ? "Release to add" : "Drop finished masters here")
                .font(.title2.weight(.semibold))
            Text("ProRes, DNxHR, H.264 or HEVC. Each file becomes one disc.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .help("Lacquer reads " + EncodeCoordinator.videoExtensions.sorted()
                    .map { "." + $0 }.joined(separator: ", ") + " files.")
            Button("Choose Files…") { pickFiles() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            Text("Add masters  ·  Check fit, subtitles and menu  ·  Start (⌘↩)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            if coordinator.tools == nil {
                Label("The encoding tools weren't found, so files can't be read.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .padding(.top, 6)
            }
        }
        .padding(28)
        .frame(width: 520)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(dropping ? LacquerStyle.accent.opacity(0.06) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(dropping ? LacquerStyle.accent : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            footerSummary
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
            Spacer()
            if coordinator.jobs.contains(where: { $0.status.canRetry }) && !coordinator.isRunning {
                Button("Retry All") { coordinator.retryFailed() }
            }
            Button("Clear Done") { coordinator.clearFinished() }
                .disabled(!coordinator.jobs.contains { $0.status == .done })
            if coordinator.isRunning {
                Button {
                    coordinator.requestStop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(coordinator.stopRequested)
                .help("Stop the current disc and delete its partial output (⌘.)")
            } else {
                Button {
                    coordinator.start()
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(startBlockedReason != nil)
                .help(startBlockedReason ?? "Encode every waiting disc (⌘↩)")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(.bar)
    }

    /// "1 encoding · 2 waiting · 1 failed · 1 won't fit · about 46.5 GB to
    /// write", leaving out the counts that are zero.
    private var footerSummary: Text {
        var running = 0, waiting = 0, failed = 0, stopped = 0, blocked = 0, done = 0
        var bytes: Int64 = 0
        for job in coordinator.jobs {
            switch job.status {
            case .running: running += 1
            case .done: done += 1
            case .failed: failed += 1
            case .cancelled: stopped += 1
            case .pending:
                let plan = coordinator.plan(for: job)
                if plan.isBlocked {
                    blocked += 1
                } else {
                    waiting += 1
                    bytes += plan.estimatedBytes
                }
            }
        }
        var parts: [Text] = []
        if running > 0 { parts.append(Text("\(running) encoding")) }
        if waiting > 0 { parts.append(Text("\(waiting) waiting")) }
        if failed > 0 { parts.append(Text("\(failed) failed").foregroundColor(.red)) }
        if stopped > 0 { parts.append(Text("\(stopped) stopped")) }
        if blocked > 0 { parts.append(Text("\(blocked) won't fit").foregroundColor(.red)) }
        if done > 0 && parts.isEmpty { parts.append(Text("\(done) done")) }
        if bytes > 0 { parts.append(Text("\(formatGB(bytes)) to write")) }
        guard var line = parts.first else { return Text("") }
        for part in parts.dropFirst() { line = line + Text(" · ") + part }
        return line
    }

    private var activityPanel: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(coordinator.log.isEmpty ? "Nothing has run yet." : coordinator.log)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(coordinator.log.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(10)
                Color.clear.frame(height: 1).id("logEnd")
            }
            .frame(height: 150)
            .background(Color(nsColor: .textBackgroundColor))
            .onAppear { proxy.scrollTo("logEnd", anchor: .bottom) }
            .onChange(of: coordinator.log) { _ in
                proxy.scrollTo("logEnd", anchor: .bottom)
            }
        }
    }

    // MARK: - Helpers

    private func handleDrop(providers: [NSItemProvider]) {
        // Preserve drop order by indexing into a pre-allocated array.
        let count = providers.count
        var collected: [URL?] = Array(repeating: nil, count: count)
        let lock = NSLock()
        let group = DispatchGroup()

        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadDataRepresentation(
                forTypeIdentifier: UTType.fileURL.identifier
            ) { data, _ in
                defer { group.leave() }
                guard let data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                lock.lock()
                collected[index] = url
                lock.unlock()
            }
        }

        group.notify(queue: .main) {
            let urls = collected.compactMap { $0 }
            Task { @MainActor in
                await coordinator.loadInputs(urls)
            }
        }
    }

    private func pickFiles() {
        coordinator.chooseAndAddFiles()
    }

    private func attachSubtitle(to job: EncodeJob) {
        let panel = NSOpenPanel()
        var allowed: [UTType] = [.plainText]
        if let srt = UTType(filenameExtension: "srt") {
            allowed.insert(srt, at: 0)
        }
        panel.allowedContentTypes = allowed
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose an .srt subtitle file"
        panel.directoryURL = job.inputURL.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.setSubtitle(url, for: job.id)
        }
    }

    private func reveal(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// A filled lacquer-red button for the toolbar's Start and the menu
/// designer's Done. Toolbars ignore `.borderedProminent`, and a drawn style
/// looks the same whatever the window's key state.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, 14)
            .frame(minWidth: 64, minHeight: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isEnabled ? LacquerStyle.accent : Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.black.opacity(configuration.isPressed ? 0.18 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - Menu designer window

/// Hosts the menu designer for one job in its own window. Edits go straight
/// to the job; the window closes itself if the job leaves the queue.
struct MenuDesignerWindow: View {
    let jobID: UUID
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let job = coordinator.jobs.first(where: { $0.id == jobID }),
           let ffmpeg = coordinator.tools?.ffmpeg {
            let info = job.mediaInfo
            MenuDesignerView(
                template: Binding(
                    get: { coordinator.jobs.first { $0.id == jobID }?.menu
                        ?? .suggested(forFilm: job.inputURL, duration: info.duration) },
                    set: { coordinator.setMenu($0, for: jobID) }
                ),
                film: job.inputURL,
                chapters: coordinator.chapters(for: job).map(\.time),
                ffmpeg: ffmpeg,
                hasSubtitles: job.subtitleURL != nil,
                hdrTransfer: info.isHDR && coordinator.capabilities.canTonemapHDR ? info.colorTransfer : nil,
                deinterlace: info.sourceIsInterlaced
            )
            .navigationTitle("Menu for \(job.inputURL.lastPathComponent)")
            .disabled(!job.status.isEditable)
        } else {
            Text("This disc is no longer in the queue.")
                .foregroundStyle(.secondary)
                .frame(width: 400, height: 200)
                .onAppear { dismiss() }
        }
    }
}

// MARK: - Settings sidebar

struct SettingsSidebar: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        VStack(spacing: 0) {
        Form {
            Section {
                Picker("Size", selection: $coordinator.settings.discSize) {
                    Text("BD-25, single layer").tag(DiscSize.bd25)
                    Text("BD-50, dual layer").tag(DiscSize.bd50)
                }
                Picker("Output", selection: $coordinator.settings.outputMode) {
                    Text("BDMV folder").tag(OutputMode.bdmvFolder)
                    Text("Disc image (.iso)").tag(OutputMode.iso)
                    Text("M2TS for Toast").tag(OutputMode.m2tsOnly)
                }
                LabeledContent("Save to") {
                    HStack(spacing: 6) {
                        Text(coordinator.settings.outputFolder?.lastPathComponent ?? "Next to each master")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(coordinator.settings.outputFolderPath ?? "Each disc is written in the same folder as its master.")
                        Menu {
                            Button("Choose Folder…") { chooseOutputFolder() }
                            if coordinator.settings.outputFolderPath != nil {
                                Button("Next to Each Master") { coordinator.settings.outputFolderPath = nil }
                            }
                        } label: {
                            Image(systemName: "folder")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel("Change where discs are saved")
                    }
                }
            } header: {
                Text("Disc")
            } footer: {
                Footnote(outputHint)
            }

            Section {
                Picker("Format", selection: $coordinator.settings.videoStandard) {
                    Text("Match each master").tag(VideoStandard?.none)
                    ForEach(VideoStandard.allCases) { Text($0.rawValue).tag(VideoStandard?.some($0)) }
                }
                Toggle(isOn: $coordinator.settings.twoPass) {
                    Text("Two-pass encode")
                    Text("Takes about twice as long and spends bits more wisely. Leave it on for the final disc.")
                }
            } header: {
                Text("Video")
            } footer: {
                Footnote(videoHint)
            }

            Section {
                Picker("AC-3", selection: $coordinator.settings.audioBitrateKbps) {
                    Text("448 kbps").tag(448)
                    Text("640 kbps").tag(640)
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Audio")
            } footer: {
                Footnote("640 is the usual choice for 5.1. Stereo and mono stop at 448, and 7.1 folds down to 5.1.")
            }

            Section {
                Picker("Chapters", selection: $coordinator.settings.chapters.mode) {
                    Text("None").tag(ChaptersMode.none)
                    Text("Every 5 minutes").tag(ChaptersMode.auto5)
                    Text("Every 10 minutes").tag(ChaptersMode.auto10)
                    Text("At times I list").tag(ChaptersMode.custom)
                }
                if coordinator.settings.chapters.mode == .custom {
                    TextField("Times", text: $coordinator.settings.chapters.customText,
                              prompt: Text("0:00, 5:30, 12:00"), axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .lineLimit(2...4)
                }
            } header: {
                Text("Chapters")
            } footer: {
                Footnote(chaptersHint)
            }
        }
        .formStyle(.grouped)
        // Below the form, not a safe-area inset, and without fixedSize:
        // either one shifted the whole split view upward.
        if !coordinator.jobs.isEmpty {
            Divider()
            // Matches the queue footer's height, so the two bars line up.
            Text("Settings here apply to discs that haven't started. Each disc can override them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .minimumScaleFactor(0.9)
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 40)
                .background(.bar)
        }
        }
    }

    private var videoHint: String {
        if coordinator.settings.videoStandard == nil {
            return "Keeps every frame. 25 and 29.97 fps masters go on the disc as 1080i, the only Blu-ray format at those rates."
        }
        return "Every disc uses this format unless you change it on the disc."
    }

    private var chaptersHint: String {
        switch coordinator.settings.chapters.mode {
        case .none:
            return Features.discMenus
                ? "No skip points, and a disc menu gets no Scenes page."
                : "No skip points. The disc plays straight through."
        case .auto5, .auto10:
            return "Next and Previous on the remote jump between chapters."
                + (Features.discMenus ? " A disc menu's Scenes page uses them too." : "")
        case .custom:
            return "Separate times with commas or new lines: 1:02:30, 5:30, or seconds."
        }
    }

    private var outputHint: String {
        switch coordinator.settings.outputMode {
        case .bdmvFolder:
            return "A folder you can burn with Toast or any Blu-ray authoring app."
        case .iso:
            return "One disc image for a duplicator or a burning app."
        case .m2tsOnly:
            return "One video file for authoring in Toast. No chapters or menus."
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose where finished discs are saved"
        if panel.runModal() == .OK, let url = panel.url {
            coordinator.settings.outputFolderPath = url.path
        }
    }
}

/// Disc sizes are sold in decimal gigabytes, so show them that way.
func formatGB(_ bytes: Int64) -> String {
    let gb = Double(bytes) / 1_000_000_000
    return gb >= 10 ? String(format: "%.1f GB", gb) : String(format: "%.2f GB", gb)
}

/// Section footnote: left-aligned and wrapping. The grouped form's default
/// footer centres a short line and truncates a long one.
private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Disc badge

/// The job's status drawn as a disc: blank while waiting, a lacquer-red
/// ring filling around the rim while it encodes, a badge when it ends.
struct DiscBadge: View {
    let status: JobStatus
    let progress: Double
    let blocked: Bool
    var showsBadge = true

    var body: some View {
        ZStack {
            Canvas { ctx, size in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                let r = rect.width / 2
                let hub = Path(ellipseIn: CGRect(x: center.x - r * 0.3, y: center.y - r * 0.3,
                                                 width: r * 0.6, height: r * 0.6))
                let hole = Path(ellipseIn: CGRect(x: center.x - r * 0.1, y: center.y - r * 0.1,
                                                  width: r * 0.2, height: r * 0.2))
                let disc = Path(ellipseIn: rect)
                if status == .pending || status == .cancelled {
                    // A blank: outline only.
                    ctx.stroke(disc, with: .color(.secondary.opacity(0.55)), lineWidth: 1.5)
                    ctx.stroke(hub, with: .color(.secondary.opacity(0.35)), lineWidth: 1)
                } else {
                    ctx.fill(disc, with: .color(LacquerStyle.discBlack))
                    ctx.fill(disc, with: .conicGradient(
                        Gradient(colors: [.clear, LacquerStyle.discSheen.opacity(0.45), .clear, .clear,
                                          LacquerStyle.discSheen.opacity(0.35), .clear, .clear]),
                        center: center, angle: .degrees(-40)))
                    // A faint rim keeps the black disc visible on a dark window.
                    ctx.stroke(disc, with: .color(.white.opacity(0.18)), lineWidth: 1)
                    ctx.fill(hub, with: .color(Color(white: 0.32)))
                    ctx.fill(hole, with: .color(Color(nsColor: .windowBackgroundColor)))
                }
            }
            if status == .running {
                Circle()
                    .trim(from: 0, to: max(0.02, progress))
                    .stroke(LacquerStyle.lacquerBright, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(1.75)
                    .animation(.linear(duration: 0.4), value: progress)
            }
            if showsBadge, let badge {
                Image(systemName: badge.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, badge.color)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(-1.5))
                    .offset(x: 13, y: 13)
            }
        }
        .frame(minWidth: 38, minHeight: 38)
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    private var badge: (symbol: String, color: Color)? {
        switch status {
        case .done: return ("checkmark.circle.fill", .green)
        case .failed: return ("exclamationmark.circle.fill", .red)
        case .cancelled: return ("stop.circle.fill", .gray)
        case .pending: return blocked ? ("exclamationmark.circle.fill", .red) : nil
        case .running: return nil
        }
    }

    private var accessibilityText: String {
        switch status {
        case .running: return "Encoding, \(Int(progress * 100)) percent"
        case .pending: return blocked ? "Won't fit" : "Waiting"
        default: return status.rawValue
        }
    }
}

// MARK: - Job row

/// A fixed "now" for the running row's elapsed and remaining time. Only
/// `--snapshot` sets it, so its renders don't depend on the clock.
private struct FixedNowKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    var fixedNow: Date? {
        get { self[FixedNowKey.self] }
        set { self[FixedNowKey.self] = newValue }
    }
}

struct JobRow: View {
    let job: EncodeJob
    let plan: EncodePlan
    let settings: EncodeSettings
    /// Chapter count under the current settings; the menu's Scenes page needs two.
    var chapterCount: Int = 0
    /// Shows the format, audio, subtitle and menu controls. Rows start
    /// closed; failures and warnings show either way, so closing a row
    /// never hides a problem. Kept by the caller: a lazy stack drops a
    /// row's own state when it scrolls away.
    var expanded = false
    var onToggleExpanded: () -> Void = {}
    let onRemove: () -> Void
    let onRetry: () -> Void
    let onReveal: () -> Void
    let onOpenLog: () -> Void
    let onAttachSubtitle: () -> Void
    let onClearSubtitle: () -> Void
    let onSelectAudio: (AudioSource) -> Void
    let onSelectStandard: (VideoStandard?) -> Void
    let onSelectSubtitleLanguage: (String) -> Void
    var onEditMenu: () -> Void = {}
    var onRemoveMenu: () -> Void = {}
    var onRevealSource: () -> Void = {}

    @State private var isHovered = false
    @Environment(\.fixedNow) private var fixedNow

    /// ISO 639-2/B 3-letter codes for the languages a duplication-house disc
    /// is most likely to ship with. Players that filter subtitle tracks by
    /// preferred language need a real tag, not a wildcard "und".
    static let subtitleLanguageOptions: [(label: String, code: String)] = [
        ("English",     "eng"),
        ("Spanish",     "spa"),
        ("French",      "fre"),
        ("German",      "ger"),
        ("Italian",     "ita"),
        ("Portuguese",  "por"),
        ("Japanese",    "jpn"),
        ("Korean",      "kor"),
        ("Chinese",     "chi"),
        ("Russian",     "rus"),
        ("Arabic",      "ara"),
        ("Hindi",       "hin"),
        ("Undetermined", "und")
    ]

    private var info: MediaInfo { job.mediaInfo }
    private var standard: VideoStandard { job.standard(with: settings) }
    private var outputMode: OutputMode { job.startedOutputMode ?? settings.outputMode }
    private var isRunning: Bool { job.status == .running }

    /// Caution and blocking warnings, minus a failed job's own reason.
    private var notices: [PlanWarning] {
        plan.warnings.filter { $0.level != .info && $0.text != job.errorMessage }
    }
    private var infoNotes: [PlanWarning] {
        plan.warnings.filter { $0.level == .info && $0.text != job.errorMessage }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            DiscBadge(status: job.status, progress: job.progress,
                      blocked: job.status == .pending && plan.isBlocked)
                .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 8) {
                header
                sourceLine
                switch job.status {
                case .running:
                    runningLine
                case .done:
                    doneLine
                case .failed:
                    failureCallout
                case .cancelled:
                    Text("Stopped. The partial disc was deleted.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .pending:
                    DiscFillBar(plan: plan, settings: settings)
                }
                if job.status.isEditable {
                    // A failed row folds its warnings into the failure block.
                    if job.status != .failed { noticeCallout }
                    if expanded {
                        infoLines
                        controls
                            .padding(.top, 2)
                    } else {
                        summaryLine
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(rowBackground)
        .onHover { isHovered = $0 }
        .contextMenu { contextMenuItems }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isRunning {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LacquerStyle.accent.opacity(0.05))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
        } else if isHovered {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
        }
    }

    // MARK: Header and source

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(job.inputURL.lastPathComponent)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(job.inputURL.path)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                if job.logURL != nil && job.status != .failed {
                    iconButton("doc.text", help: "Open this disc's log", action: onOpenLog)
                }
                if job.status == .cancelled {
                    iconButton("arrow.clockwise", help: "Put it back in the queue", action: onRetry)
                }
                if !isRunning {
                    iconButton("xmark", help: "Remove from the queue", action: onRemove)
                }
                if job.status.isEditable {
                    iconButton("chevron.right", help: expanded ? "Hide details" : "Show details", action: toggle)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private var sourceLine: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(info.width)×\(info.height), \(VideoStandard.formatRate(info.frameRate)) fps\(info.sourceIsInterlaced ? " interlaced" : ""), \(formatDuration(info.duration))")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            Image(systemName: "arrow.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityLabel("becomes")
            OutputTag(text: "\(standard.shortName) · \(outputMode.rowName)")
        }
        .monospacedDigit()
    }

    // MARK: Status lines

    private var runningLine: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    CapsuleBar(fraction: job.progress, color: LacquerStyle.accent)
                        .frame(width: DiscFillBar.barWidth)
                    Text("\(Int(job.progress * 100))%")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                    Text(job.stage.rawValue)
                        .font(.callout)
                }
                Text(timingText(now: fixedNow ?? context.date))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var doneLine: some View {
        HStack(spacing: 6) {
            if let output = job.outputURL {
                Button(action: onReveal) {
                    Label(output.lastPathComponent, systemImage: "folder")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .help("Show \(output.lastPathComponent) in Finder")
                if let size = Self.fileSize(output) {
                    Text("·").foregroundStyle(.tertiary)
                    Text(formatGB(size))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            } else {
                Text("Done").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }

    /// An ISO or M2TS file's size on disk. Nil for a BDMV folder: adding it
    /// up means walking the whole tree, which doesn't belong on the main thread.
    static func fileSize(_ url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey]),
              values.isDirectory == false,
              let size = values.totalFileAllocatedSize
        else { return nil }
        return Int64(size)
    }

    /// "about 1 hr, 11 min left · elapsed 0:51:40". Reads `now` from the
    /// timeline, so it ticks between progress updates.
    private func timingText(now: Date) -> String {
        guard let start = job.startedAt else { return "Starting…" }
        let elapsed = max(0, now.timeIntervalSince(start))
        let elapsedText = "Elapsed \(formatDuration(elapsed))"
        guard job.progress >= 0.02, job.progress < 1 else { return "Estimating… · \(elapsedText)" }
        let remaining = elapsed * (1 - job.progress) / job.progress
        guard remaining >= 5 else { return elapsedText }
        let f = DateComponentsFormatter()
        f.allowedUnits = remaining >= 3600 ? [.hour, .minute] : [.minute, .second]
        f.unitsStyle = .short
        guard let left = f.string(from: remaining) else { return elapsedText }
        return "About \(left) left · \(elapsedText)"
    }

    // MARK: Callouts

    private var failureCallout: some View {
        Callout(tint: .red, symbol: "xmark.octagon.fill") {
            VStack(alignment: .leading, spacing: 8) {
                Text(job.errorMessage ?? "The encode failed.")
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(8)
                ForEach(Array(notices.enumerated()), id: \.offset) { _, w in
                    Label {
                        Text(w.text).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: icon(for: w.level)).foregroundStyle(color(for: w.level))
                    }
                    .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Retry", action: onRetry)
                        .help("Put it back in the queue")
                    if job.logURL != nil {
                        Button("Show Log", action: onOpenLog)
                            .help("Open this disc's log")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var noticeCallout: some View {
        if !notices.isEmpty {
            let blocking = notices.contains { $0.level == .blocking }
            Callout(tint: blocking ? .red : .orange,
                    symbol: blocking ? "xmark.octagon.fill" : "exclamationmark.triangle.fill") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(notices.enumerated()), id: \.offset) { _, w in
                        Text(w.text).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var infoLines: some View {
        ForEach(Array(infoNotes.enumerated()), id: \.offset) { _, w in
            Label {
                Text(w.text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "info.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func icon(for level: PlanWarning.Level) -> String {
        switch level {
        case .info: return "info.circle"
        case .caution: return "exclamationmark.triangle.fill"
        case .blocking: return "xmark.octagon.fill"
        }
    }

    private func color(for level: PlanWarning.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .caution: return .orange
        case .blocking: return .red
        }
    }

    // MARK: Collapsed summary

    private var summaryLine: some View {
        Button(action: toggle) {
            Text(summaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show format, audio, subtitle and menu settings")
    }

    private var summaryText: String {
        var parts: [String] = []
        if let override = job.standardOverride {
            parts.append(override.shortName)
        } else if let sidebar = settings.videoStandard {
            parts.append("Sidebar format (\(sidebar.shortName))")
        } else {
            parts.append("Match master")
        }
        parts.append(info.label(for: job.audioSource))
        if job.subtitleURL != nil {
            let language = Self.subtitleLanguageOptions.first { $0.code == job.subtitleLanguageCode }?.label
            parts.append(language.map { "\($0) subtitles" } ?? "subtitles")
        } else {
            parts.append("no subtitles")
        }
        if Features.discMenus {
            if let menu = job.menu, outputMode != .m2tsOnly {
                parts.append("\(menu.style.displayName) menu")
            } else {
                parts.append("no menu")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func toggle() {
        withAnimation(.easeOut(duration: 0.18)) { onToggleExpanded() }
    }

    // MARK: Controls

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }

    private var controls: some View {
        let suggested = VideoStandard.suggested(forFrameRate: info.frameRate,
                                                interlaced: info.sourceIsInterlaced)
        let followLabel = settings.videoStandard.map { "Sidebar setting (\($0.shortName))" }
            ?? "Match master (\(suggested.shortName))"
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 7) {
            GridRow {
                fieldLabel("Format")
                Picker("Format for \(job.inputURL.lastPathComponent)", selection: Binding(
                    get: { job.standardOverride },
                    set: { onSelectStandard($0) }
                )) {
                    Text(followLabel).tag(VideoStandard?.none)
                    ForEach(VideoStandard.allCases) { Text($0.rawValue).tag(VideoStandard?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            GridRow {
                fieldLabel("Audio")
                let options = info.audioOptions
                if options.count == 1, let only = options.first {
                    Text(only.label)
                        .font(.callout)
                        .lineLimit(1)
                } else {
                    Picker("Audio for \(job.inputURL.lastPathComponent)", selection: Binding(
                        get: { job.audioSource },
                        set: { onSelectAudio($0) }
                    )) {
                        ForEach(options) { opt in
                            Text(opt.label).tag(opt.source)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            GridRow {
                fieldLabel("Subtitles")
                if let sub = job.subtitleURL {
                    HStack(spacing: 8) {
                        Text(sub.lastPathComponent)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(-1)
                            .help(sub.path)
                        Picker("Subtitle language", selection: Binding(
                            get: { job.subtitleLanguageCode.isEmpty ? "eng" : job.subtitleLanguageCode },
                            set: { onSelectSubtitleLanguage($0) }
                        )) {
                            ForEach(Self.subtitleLanguageOptions, id: \.code) { opt in
                                Text(opt.label).tag(opt.code)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .help("The language players show for this subtitle track")
                        textButton("Remove", help: "Take the subtitles off this disc", action: onClearSubtitle)
                    }
                } else {
                    Button("Add .srt…", action: onAttachSubtitle)
                        .help("Soft subtitles that viewers can turn on and off")
                }
            }
            if Features.discMenus {
                GridRow {
                    fieldLabel("Menu")
                    menuCell
                }
            }
        }
        .controlSize(.small)
    }

    @ViewBuilder
    private var menuCell: some View {
        if outputMode == .m2tsOnly {
            // The menu stays on the job, ready if the output changes back.
            Text("Menus need a BDMV folder or ISO")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let menu = job.menu {
            HStack(spacing: 8) {
                Text(menuSummary(menu))
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
                Button("Edit…", action: onEditMenu)
                textButton("Remove", help: "The disc plays as soon as it's inserted", action: onRemoveMenu)
            }
        } else {
            Button("Add Menu…", action: onEditMenu)
                .help("Without a menu, the disc plays as soon as it's inserted")
        }
    }

    private func menuSummary(_ menu: MenuTemplate) -> String {
        var text = menu.style.displayName
        if !menu.title.isEmpty { text += ", “\(menu.title)”" }
        if menu.includeScenes && chapterCount < 2 { text += ". No Scenes page: chapters are off" }
        return text
    }

    private func textButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.borderless)
            .foregroundStyle(LacquerStyle.accent)
            .help(help)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .gridColumnAlignment(.trailing)
    }

    // MARK: Context menu

    @ViewBuilder
    private var contextMenuItems: some View {
        if job.status == .done, job.outputURL != nil {
            Button("Show in Finder", action: onReveal)
        }
        if job.logURL != nil {
            Button("Show Log", action: onOpenLog)
        }
        Button("Show Source in Finder", action: onRevealSource)
        if job.status.canRetry {
            Divider()
            Button("Retry", action: onRetry)
        }
        if !isRunning {
            Divider()
            Button("Remove", action: onRemove)
        }
    }
}

// MARK: - Row components

/// The one bar style: a 6-pt capsule track with a coloured fill. Used for
/// disc fill and encode progress.
struct CapsuleBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.09))
                Capsule()
                    .fill(color)
                    .frame(width: max(6, geo.size.width * min(max(fraction, 0), 1)))
                    .animation(.linear(duration: 0.4), value: fraction)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// What the master becomes: "1080p24 · BDMV folder".
struct OutputTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.07)))
    }
}

/// A tinted block for a failure or a warning that needs attention.
struct Callout<Content: View>: View {
    let tint: Color
    let symbol: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(tint == .orange ? 0.10 : 0.08))
        )
    }
}

// MARK: - Disc fill

/// How much of the disc this film will take, and the video bitrate that
/// buys. The bitrate is the number that decides picture quality, so it sits
/// next to the bar instead of in a tooltip.
struct DiscFillBar: View {
    let plan: EncodePlan
    let settings: EncodeSettings

    static let barWidth: CGFloat = 170

    var body: some View {
        let mbps = Double(plan.videoBitrate) / 1_000_000
        let rate = String(format: "%.1f Mbps", mbps)
        let size = formatGB(plan.estimatedBytes)
        if settings.outputMode == .m2tsOnly {
            Text("About \(size), video at \(rate)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        } else {
            let disc = settings.discSize
            let fraction = min(Double(plan.estimatedBytes) / Double(disc.capacityBytes), 1)
            let capacity = disc == .bd25 ? "25 GB" : "50 GB"
            HStack(spacing: 10) {
                CapsuleBar(fraction: fraction, color: fillColor)
                    .frame(width: Self.barWidth)
                Text(plan.isBlocked
                     ? "Won't fit on \(disc.shortName)"
                     : "\(size) of \(capacity), video at \(rate)")
                    .font(.callout)
                    .foregroundStyle(plan.isBlocked ? .red : .secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var fillColor: Color {
        if plan.isBlocked { return .red }
        if plan.videoBitrate < BluRayEncoder.videoBitrateQualityFloor { return .orange }
        // Neutral when the disc fits: the accent belongs to the encode that is running,
        // so a waiting row shouldn't look like it has started.
        return Color.secondary.opacity(0.55)
    }
}
