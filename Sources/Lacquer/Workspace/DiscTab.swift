import SwiftUI

/// The Disc tab: how it fits (or how it's going, or how it went), then this
/// disc's settings beside the ones every disc shares.
struct DiscTab: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        let plan = coordinator.plan(for: job)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch job.status {
                case .running: RunningView(job: job)
                case .done: DoneView(job: job)
                case .failed:
                    FailedView(job: job)
                    WarningList(job: job, plan: plan)
                case .cancelled:
                    Callout(mark: .stopped, text: "Stopped. The partial disc was deleted.") {
                        Button("Retry") { coordinator.retry(job) }
                            .help("Encode this disc again from the beginning")
                    }
                    WarningList(job: job, plan: plan)
                case .pending:
                    FitView(plan: plan)
                    WarningList(job: job, plan: plan)
                }
                HStack(alignment: .top, spacing: 20) {
                    ThisDiscPanel(job: job)
                    EveryDiscPanel()
                }
            }
            .frame(maxWidth: 1280, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Fit

private struct FitView: View {
    let plan: EncodePlan
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        if coordinator.settings.outputMode == .m2tsOnly {
            VStack(alignment: .leading, spacing: 4) {
                Text("About \(formatGB(plan.estimatedBytes)), one M2TS file")
                    .font(.title3.weight(.semibold))
                Text("Video at \(formatMbps(plan.videoBitrate)). Bring the file into Toast to make the disc.")
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
        } else {
            gauge(DiscGauge(plan: plan, disc: coordinator.settings.discSize))
        }
    }

    private func gauge(_ gauge: DiscGauge) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: gauge.mark.symbol)
                    .foregroundStyle(gauge.mark.color)
                    .accessibilityHidden(true)
                Text(gauge.verdict)
                    .font(.title3.weight(.semibold))
                Spacer(minLength: 12)
                Text("Video at \(formatMbps(plan.videoBitrate))")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("How much data each second of picture gets. More looks better, up to Blu-ray's limit; below 8 Mbps compression starts to show.")
            }
            bar(gauge)
            HStack(spacing: 20) {
                ForEach(gauge.parts) { part in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(color(part.kind, gauge))
                            .overlay(RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                            .frame(width: 10, height: 10)
                        Text(part.kind.rawValue)
                        Text(formatGB(part.bytes)).foregroundStyle(.secondary)
                    }
                    .help(part.kind == .free ? "Lacquer leaves a little clear for the disc's own files." : "")
                    .accessibilityElement(children: .combine)
                }
                Spacer(minLength: 0)
                Text("\(coordinator.settings.discSize.shortName) holds \(formatGB(gauge.capacityBytes))")
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .monospacedDigit()
            .lineLimit(1)
        }
    }

    private func bar(_ gauge: DiscGauge) -> some View {
        GeometryReader { geo in
            let gaps = CGFloat(gauge.parts.count - 1) * 1.5
            let widths = Self.widths(gauge, in: geo.size.width - gaps)
            HStack(spacing: 1.5) {
                ForEach(Array(gauge.parts.enumerated()), id: \.element.kind) { index, part in
                    Rectangle().fill(color(part.kind, gauge)).frame(width: widths[index])
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(alignment: .leading) {
                // Where the disc runs out, when the film runs past it.
                if gauge.totalBytes > gauge.capacityBytes {
                    Rectangle().fill(Color.primary)
                        .frame(width: 2, height: 26)
                        .offset(x: geo.size.width * Double(gauge.capacityBytes) / Double(gauge.totalBytes))
                }
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }

    /// In proportion, but a part too small to see still gets a sliver,
    /// taken from the biggest one.
    private static func widths(_ gauge: DiscGauge, in width: CGFloat) -> [CGFloat] {
        var widths = gauge.parts.map { max(4, width * Double($0.bytes) / Double(gauge.totalBytes)) }
        if let widest = widths.indices.max(by: { widths[$0] < widths[$1] }) {
            widths[widest] = max(4, widths[widest] - (widths.reduce(0, +) - width))
        }
        return widths
    }

    /// Greys for what's fine: red belongs to the running disc and to trouble.
    private func color(_ kind: DiscGauge.Kind, _ gauge: DiscGauge) -> Color {
        switch kind {
        case .film: return gauge.mark == .blocked ? .red : Color.primary.opacity(0.62)
        case .extras: return Color.primary.opacity(0.36)
        case .menu: return Color.primary.opacity(0.20)
        case .free: return Color.primary.opacity(0.06)
        }
    }
}

/// The plan's warnings, worst first, each with the buttons that clear it.
private struct WarningList: View {
    let job: EncodeJob
    let plan: EncodePlan
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        let serious = plan.warnings.filter { $0.level > .info && $0.text != job.errorMessage }
            .sorted { $0.level > $1.level }
        let notes = plan.warnings.filter { $0.level == .info }
        if !serious.isEmpty || !notes.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(serious, id: \.text) { warning in
                    let fixes = PlanFix.fixes(for: warning, job: job, settings: coordinator.settings,
                                              capabilities: coordinator.capabilities)
                    Callout(mark: StatusMark(warning.level), text: warning.text) {
                        if !fixes.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(fixes) { fix in
                                    Button(fix.title) { coordinator.apply(fix, to: job.id) }.help(fix.help)
                                }
                            }
                        }
                    }
                }
                ForEach(notes, id: \.text) { note in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: StatusMark.info.symbol).accessibilityHidden(true)
                        Text(note.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                }
            }
        }
    }
}

// MARK: - Running, done, failed

private struct RunningView: View {
    let job: EncodeJob
    @Environment(\.fixedNow) private var fixedNow

    /// In the order the pipeline works: extras come before the film.
    private var steps: [String] {
        ["Check the film"] + (hasExtras ? [extrasTitle] : []) + ["Encode video", "Encode audio", "Author the disc"]
    }

    private var hasExtras: Bool { job.startedWithExtras }

    private var extrasTitle: String {
        if case .encodingExtra(let n, let count) = job.stage, count > 1 { return "Encode extra \(n) of \(count)" }
        return job.extras.count == 1 ? "Encode the extra" : "Encode \(job.extras.count) extras"
    }

    private var currentStep: Int {
        let film = hasExtras ? 2 : 1
        switch job.stage {
        case .encodingExtra: return 1
        case .encodingVideo: return film
        case .encodingAudio: return film + 1
        case .muxing: return film + 2
        case .idle, .checking, .done, .failed: return 0
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = fixedNow ?? context.date
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(Int(job.progress * 100))%")
                        .font(.system(size: 34, weight: .semibold))
                    Text(remaining(now))
                        .font(.title3)
                    Spacer(minLength: 12)
                    if let elapsed = EncodeTiming.elapsed(job, now: now) {
                        Text("Running for \(formatDuration(elapsed))").foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
            }
            ProgressCapsule(fraction: job.progress, height: 10)
            HStack(spacing: 24) {
                let current = currentStep, steps = steps
                ForEach(steps.indices, id: \.self) { index in
                    HStack(spacing: 6) {
                        Image(systemName: index < current ? "checkmark.circle.fill" : index == current ? "circle.inset.filled" : "circle")
                            .foregroundStyle(index < current ? AnyShapeStyle(.green)
                                             : index == current ? AnyShapeStyle(LacquerStyle.accent) : AnyShapeStyle(.tertiary))
                        Text(steps[index])
                            .fontWeight(index == current ? .semibold : .regular)
                            .foregroundStyle(index == current ? .primary : .secondary)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(steps[index])
                    .accessibilityValue(index < current ? "done" : index == current ? "now" : "still to come")
                }
            }
            .font(.callout)
        }
        .accessibilityElement(children: .contain)
    }

    private func remaining(_ now: Date) -> String {
        guard let left = EncodeTiming.remaining(job, now: now) else { return "Working out how long this takes…" }
        return "About \(EncodeTiming.short(left)) left"
    }
}

private struct DoneView: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var size: Int64?

    private var mode: OutputMode { job.startedOutputMode ?? coordinator.settings.outputMode }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: StatusMark.done.symbol)
                    .foregroundStyle(StatusMark.done.color)
                    .accessibilityHidden(true)
                Text("The disc is ready").font(.title3.weight(.semibold))
            }
            if let output = job.outputURL {
                HStack(spacing: 12) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: output.path))
                        .resizable()
                        .frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(output.lastPathComponent)
                            .fontWeight(.medium)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text([output.deletingLastPathComponent().path, size.map(formatGB)].compactMap { $0 }.joined(separator: " · "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(output.path)
                    Spacer(minLength: 12)
                    if job.logURL != nil {
                        Button("Show Log") { coordinator.openLog(of: job) }
                            .help("Open the full record of what happened (⌘L)")
                    }
                    Button("Show in Finder") { coordinator.showInFinder(output) }
                    if mode != .m2tsOnly {
                        BurnButton(burner: coordinator.burner, disc: output)
                    }
                }
                .padding(12)
                .panelBackground()
                .task(id: output) { size = await Self.sizeOnDisk(output) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("What to do next").fontWeight(.medium)
                Text(nextStep)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var nextStep: String {
        let check = " Play the first disc all the way through before you make copies."
        switch mode {
        case .bdmvFolder:
            return "Burn it to a blank Blu-ray disc. If you use another burning app, leave the files inside the folder as they are." + check
        case .iso:
            return "Burn it to a blank Blu-ray disc, or send the image to a duplicator." + check
        case .m2tsOnly:
            return "Bring the file into Toast to add a menu and burn the disc." + check
        }
    }

    /// A BDMV folder is a tree of files, so this runs off the main thread.
    private static func sizeOnDisk(_ url: URL) async -> Int64? {
        await Task.detached {
            let keys: Set<URLResourceKey> = [.fileSizeKey, .isDirectoryKey]
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            guard values.isDirectory == true else { return values.fileSize.map(Int64.init) }
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
            var total: Int64 = 0
            while let file = files?.nextObject() as? URL {
                total += Int64((try? file.resourceValues(forKeys: keys))?.fileSize ?? 0)
            }
            return total
        }.value
    }
}

private struct BurnButton: View {
    @ObservedObject var burner: BurnModel
    let disc: URL
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Burn…") {
            burner.choose(disc)
            openWindow(id: BurnWindow.id)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(burner.isBusy)
        .help(burner.isBusy ? "Another burn is going on. File > Burn a Disc shows it." : "Write this disc to a blank BD-R or a BD-RE")
    }
}

private struct FailedView: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: StatusMark.blocked.symbol)
                    .foregroundStyle(StatusMark.blocked.color)
                    .accessibilityHidden(true)
                Text("This disc failed").font(.title3.weight(.semibold))
            }
            Text(job.errorMessage ?? "The encode failed.")
                .textSelection(.enabled)
                .lineLimit(10)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Retry") { coordinator.retry(job) }
                    .help("Put it back in line to run again (⌘R)")
                if job.logURL != nil {
                    Button("Show Log") { coordinator.openLog(of: job) }
                        .help("Open the full record of what happened (⌘L)")
                }
            }
        }
    }
}

// MARK: - This disc

private struct ThisDiscPanel: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator

    private var editable: Bool { job.status.isEditable }
    private var info: MediaInfo { job.mediaInfo }
    private var settings: EncodeSettings { coordinator.settings }
    private var mode: OutputMode { job.startedOutputMode ?? settings.outputMode }

    var body: some View {
        SettingsPanel(title: "This Disc", caption: editable ? "Only \(job.name)" : job.status == .running ? "What it's being made with" : "What it was made with") {
            SettingRow(title: "Format") { format }
            SettingRow(title: "Audio") { audio }
            SettingRow(title: "Subtitles", note: job.subtitleURL?.lastPathComponent) { subtitles }
            SettingRow(title: "Chapters", isLast: !Features.discMenus) { chapters }
            if Features.discMenus {
                SettingRow(title: "Menu") { menu }
                SettingRow(title: "Extras", isLast: true) { extras }
            }
        }
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .help(text)
    }

    @ViewBuilder
    private var format: some View {
        if editable {
            let suggested = VideoStandard.suggested(forFrameRate: info.frameRate, interlaced: info.sourceIsInterlaced)
            Picker("Format", selection: Binding(get: { job.standardOverride },
                                                set: { coordinator.setStandardOverride($0, for: job.id) })) {
                Text(settings.videoStandard.map { "Same as every disc (\($0.shortName))" }
                     ?? "Match master (\(suggested.shortName))").tag(VideoStandard?.none)
                Divider()
                ForEach(VideoStandard.allCases) { Text($0.rawValue).tag(VideoStandard?.some($0)) }
            }
            .labelsHidden()
            .hugging()
        } else {
            value(job.standard(with: settings).rawValue)
        }
    }

    @ViewBuilder
    private var audio: some View {
        let options = info.audioOptions
        if editable && options.count > 1 {
            Picker("Audio", selection: Binding(get: { job.audioSource },
                                               set: { coordinator.setAudioSource($0, for: job.id) })) {
                ForEach(options) { Text($0.label).tag($0.source) }
            }
            .labelsHidden()
            .hugging()
        } else {
            value(info.label(for: job.audioSource))
        }
    }

    @ViewBuilder
    private var subtitles: some View {
        if let file = job.subtitleURL {
            if editable {
                HStack(spacing: 4) {
                    Picker("Subtitle language", selection: Binding(
                        get: { job.subtitleLanguageCode.isEmpty ? "eng" : job.subtitleLanguageCode },
                        set: { coordinator.setSubtitleLanguage($0, for: job.id) }
                    )) {
                        ForEach(SubtitleLanguage.all, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("The language players show for this subtitle track")
                    RemoveButton(label: "Remove \(file.lastPathComponent)") { coordinator.setSubtitle(nil, for: job.id) }
                }
            } else {
                value(SubtitleLanguage.name(for: job.subtitleLanguageCode))
            }
        } else if editable {
            Button("Add .srt…") { coordinator.chooseSubtitles(for: job) }
                .help("Subtitles viewers can turn on and off")
        } else {
            value("None")
        }
    }

    private func jump(_ title: String, to tab: WorkspaceTab, help: String) -> some View {
        Button(title) { coordinator.tab = tab }.help(help)
    }

    private var chapters: some View {
        HStack(spacing: 8) {
            let count = coordinator.chapters(for: job).count
            value(count == 0 ? "None" : mode == .m2tsOnly ? leftOff : "\(count)\(job.chapters == nil && editable ? chapterRule : "")")
            jump(editable ? "Edit…" : "Show", to: .chapters, help: "Go to the Chapters tab")
        }
    }

    private var leftOff: String { "Left off an M2TS file" }

    private var chapterRule: String {
        switch settings.chapters.mode {
        case .auto5: return ", every 5 minutes"
        case .auto10: return ", every 10 minutes"
        case .none, .custom: return ""
        }
    }

    @ViewBuilder
    private var menu: some View {
        if let menu = job.menu {
            HStack(spacing: 8) {
                value(mode == .m2tsOnly ? leftOff : menu.style.displayName)
                jump(editable ? "Edit…" : "Show", to: .menu, help: "Go to the Menu tab")
            }
        } else if !editable {
            value("None")
        } else if mode == .m2tsOnly {
            value("Needs a BDMV folder or ISO")
        } else {
            Button("Add a Menu") {
                coordinator.addMenu(to: job)
                coordinator.tab = .menu
            }
            .help("Without one, the film plays as soon as the disc goes in")
        }
    }

    @ViewBuilder
    private var extras: some View {
        if job.extras.isEmpty {
            if editable {
                Button("Add Extras…") { coordinator.chooseExtras(for: job) }
                    .help("Trailers, deleted scenes and other bonus films")
            } else {
                value("None")
            }
        } else {
            HStack(spacing: 8) {
                let total = job.extras.map(\.mediaInfo.duration).reduce(0, +)
                value(mode == .m2tsOnly ? leftOff : !editable && !job.startedWithExtras ? "Left off, with no menu to open them"
                      : "\(job.extras.count == 1 ? "1 extra" : "\(job.extras.count) extras"), \(formatDuration(total))")
                jump(editable ? "Edit…" : "Show", to: .extras, help: "Go to the Extras tab")
            }
        }
    }
}

private extension View {
    /// A pop-up as wide as its words, until there isn't room for them.
    func hugging() -> some View {
        ViewThatFits(in: .horizontal) {
            fixedSize()
            self
        }
    }
}

/// ISO 639-2/B codes for the languages a disc is most likely to ship with.
/// Players that pick subtitles by preferred language need a real tag, not
/// a wildcard "und".
enum SubtitleLanguage {
    static let all: [(name: String, code: String)] = [
        ("English", "eng"), ("Spanish", "spa"), ("French", "fre"), ("German", "ger"), ("Italian", "ita"),
        ("Portuguese", "por"), ("Japanese", "jpn"), ("Korean", "kor"), ("Chinese", "chi"), ("Russian", "rus"),
        ("Arabic", "ara"), ("Hindi", "hin"), ("Undetermined", "und")
    ]

    static func name(for code: String) -> String { all.first { $0.code == code }?.name ?? code }
}

/// A quiet × at the end of a row.
struct RemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: - Every disc

private struct EveryDiscPanel: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        SettingsPanel(title: "Every Disc", caption: "Shared by all discs that haven't started") {
            SettingRow(title: "Size") {
                Picker("Size", selection: setting(\.discSize, "Change Size")) {
                    Text("BD-25, single layer").tag(DiscSize.bd25)
                    Text("BD-50, dual layer").tag(DiscSize.bd50)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Output", note: outputNote) {
                Picker("Output", selection: setting(\.outputMode, "Change Output")) {
                    Text("BDMV folder").tag(OutputMode.bdmvFolder)
                    Text("Disc image (.iso)").tag(OutputMode.iso)
                    Text("M2TS for Toast").tag(OutputMode.m2tsOnly)
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Save to") {
                Menu {
                    Button("Choose Folder…") { coordinator.chooseOutputFolder() }
                    Button("Next to Each Master") { coordinator.editSettings("Change Save Location") { $0.outputFolderPath = nil } }
                        .disabled(coordinator.settings.outputFolderPath == nil)
                } label: {
                    Text(coordinator.settings.outputFolder?.lastPathComponent ?? "Next to each master")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .fixedSize()
                .help(coordinator.settings.outputFolderPath ?? "Each disc is written in the same folder as its master.")
            }
            SettingRow(title: "Video format", note: coordinator.settings.videoStandard == nil
                       ? "Keeps every frame. 25 and 29.97 fps masters become 1080i, the only Blu-ray format at those rates." : nil) {
                Picker("Video format", selection: setting(\.videoStandard, "Change Video Format")) {
                    Text("Match each master").tag(VideoStandard?.none)
                    Divider()
                    ForEach(VideoStandard.allCases) { Text($0.rawValue).tag(VideoStandard?.some($0)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingRow(title: "Two-pass encode", note: "Takes about twice as long and looks better. Leave it on for the final disc.") {
                Toggle("Two-pass encode", isOn: setting(\.twoPass, "Change Two-Pass Encode"))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            SettingRow(title: "Audio bitrate") {
                Picker("Audio bitrate", selection: setting(\.audioBitrateKbps, "Change Audio Bitrate")) {
                    Text("448 kbps").tag(448)
                    Text("640 kbps").tag(640)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("AC-3. 640 is the usual choice for 5.1; stereo and mono stop at 448.")
            }
            SettingRow(title: "Chapters", note: chaptersNote, isLast: coordinator.settings.chapters.mode != .custom) {
                Picker("Chapters", selection: setting(\.chapters.mode, "Change Chapters")) {
                    Text("None").tag(ChaptersMode.none)
                    Text("Every 5 minutes").tag(ChaptersMode.auto5)
                    Text("Every 10 minutes").tag(ChaptersMode.auto10)
                    Text("At times I list").tag(ChaptersMode.custom)
                }
                .labelsHidden()
                .fixedSize()
            }
            if coordinator.settings.chapters.mode == .custom {
                TextField("Chapter times", text: setting(\.chapters.customText, "Change Chapter Times", merging: "chapter times"),
                          prompt: Text("0:00, 5:30, 12:00"), axis: .vertical)
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(2...4)
                    .textFieldStyle(.roundedBorder)
                    .padding(12)
            }
        }
    }

    private func setting<Value>(_ path: WritableKeyPath<EncodeSettings, Value>, _ name: String,
                                merging key: String? = nil) -> Binding<Value> {
        Binding(get: { coordinator.settings[keyPath: path] },
                set: { new in coordinator.editSettings(name, merging: key) { $0[keyPath: path] = new } })
    }

    private var outputNote: String {
        switch coordinator.settings.outputMode {
        case .bdmvFolder: return "A folder to burn here or with another Blu-ray app."
        case .iso: return "One disc image to burn here or send to a duplicator."
        case .m2tsOnly: return "One video file to author in Toast. No chapters, menu or extras."
        }
    }

    private var chaptersNote: String {
        coordinator.settings.chapters.mode == .custom
            ? "Separate times with commas or new lines: 1:02:30, 5:30, or seconds."
            : "For discs without their own list in the Chapters tab."
    }
}
