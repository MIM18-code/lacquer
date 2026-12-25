import SwiftUI
import UniformTypeIdentifiers

/// File > Burn a Disc: writes an .iso file or a Blu-ray folder to BD-R or
/// BD-RE. Its own window, so films can be worked on and encoded meanwhile.
struct BurnWindow: View {
    static let id = "burn"
    static let title = "Burn a Disc"

    @ObservedObject var model: BurnModel
    @State private var isDropping = false
    @State private var asksToErase = false
    @State private var asksToStop = false
    /// The disc the erase question is about.
    @State private var discToErase = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            sourcePanel
            burnerPanel
            VStack(spacing: 0) {
                SettingRow(title: "Copies") {
                    HStack(spacing: 8) {
                        Text("\(model.copies)").monospacedDigit()
                        Stepper("Copies", value: $model.copies, in: 1...99).labelsHidden()
                    }
                }
                SettingRow(title: "Check each disc after burning",
                           note: "Reads the whole disc back and compares it. Takes about as long as burning.", isLast: true) {
                    Toggle("Check each disc after burning", isOn: $model.checksDiscs)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }
            .panelBackground()
            .disabled(model.isBusy)
            BurnStatusView(model: model)
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            HStack {
                Spacer()
                buttons
            }
        }
        .tint(LacquerStyle.accent)
        .padding(20)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
        .overlay { if isDropping { DropHint(text: "Burn This") } }
        .onDrop(of: [.fileURL], isTargeted: model.isBusy ? nil : $isDropping) { providers in
            guard !model.isBusy else { return false }
            FileDrop.urls(from: providers) { if let url = $0.first { model.choose(url) } }
            return true
        }
        .onAppear { model.windowOpened() }
        .onDisappear { model.windowClosed() }
        .onChange(of: model.discNumber) { _ in asksToErase = false }
        .onChange(of: model.isWritingDisc) { if !$0 { asksToStop = false } }
        .confirmationDialog("Erase this disc and burn?", isPresented: $asksToErase) {
            Button("Erase and Burn", role: .destructive) {
                if model.phase == .waitingForDisc { model.eraseDiscAndBurn(discToErase) } else { model.start(erasing: discToErase) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything on the BD-RE in the burner is replaced. This can't be undone.")
        }
        .confirmationDialog(model.isChecking ? "Stop checking the disc?" : "Stop burning?", isPresented: $asksToStop) {
            Button(model.isChecking ? "Stop Checking" : "Stop Burning", role: .destructive) { model.stop() }
            Button(model.isChecking ? "Keep Checking" : "Keep Burning", role: .cancel) {}
        } message: {
            Text(model.isChecking ? "The disc is written, but it won't have been read back to the end."
                                  : "A BD-R stopped partway can't be used again. A BD-RE can be erased and burned again.")
        }
    }

    // MARK: - What to burn

    private var sourcePanel: some View {
        HStack(spacing: 12) {
            sourceIcon.frame(width: 36, height: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(sourceTitle).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(sourceDetail)
                    .font(.callout)
                    .foregroundStyle(sourceIsBad ? AnyShapeStyle(StatusMark.blocked.color) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Choose…") { chooseSource() }
                .disabled(model.isBusy)
                .help("Choose an .iso file or a folder that holds BDMV")
        }
        .padding(12)
        .panelBackground()
    }

    @ViewBuilder private var sourceIcon: some View {
        switch model.source {
        case .ready(let source):
            Image(nsImage: NSWorkspace.shared.icon(forFile: source.url.path)).resizable()
        case .bad:
            Image(systemName: StatusMark.blocked.symbol).font(.title2).foregroundStyle(StatusMark.blocked.color)
        case .none, .checking:
            Image(systemName: "opticaldisc").font(.system(size: 26)).foregroundStyle(.secondary)
        }
    }

    private var sourceIsBad: Bool { if case .bad = model.source { return true } else { return false } }

    private var sourceTitle: String {
        switch model.source {
        case .none: return "Nothing chosen yet"
        case .checking(let url): return url.lastPathComponent
        case .ready(let source): return source.url.lastPathComponent
        case .bad: return "This can't be burned"
        }
    }

    private var sourceDetail: String {
        switch model.source {
        case .none: return "Choose or drop an .iso file or a Blu-ray folder."
        case .checking: return "Checking…"
        case .bad(let reason): return reason
        case .ready(let source):
            let size = formatGB(source.bytes)
            if source.kind == .folder { return "Blu-ray folder · \(size)" }
            return source.isUDF ? "Disc image · \(size)" : "Disc image · \(size) · No UDF, so Blu-ray players won't read it"
        }
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.diskImage, UTType(filenameExtension: "iso"), .folder].compactMap { $0 }
        panel.canChooseDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose an .iso file, or a folder that holds BDMV."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.choose(url)
    }

    // MARK: - Burner

    private var burnerPanel: some View {
        HStack(spacing: 12) {
            Image(systemName: "externaldrive").font(.system(size: 22)).foregroundStyle(.secondary)
                .frame(width: 36, height: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if model.drives.count > 1 {
                    Picker("Burner", selection: $model.driveID) {
                        ForEach(model.drives) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(model.isBusy)
                } else {
                    Text(model.drive?.name ?? "No disc burner found").fontWeight(.medium).lineLimit(1)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let mark = discNote.mark {
                        Image(systemName: mark.symbol).foregroundStyle(mark.color).accessibilityHidden(true)
                    }
                    Text(discNote.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }
            Spacer(minLength: 12)
            if model.drive != nil {
                Button("Eject") { model.eject() }
                    .disabled(model.isWritingDisc)
                    .help("Eject the disc, or open an empty tray")
            }
        }
        .padding(12)
        .panelBackground()
    }

    private var discNote: (mark: StatusMark?, text: String) {
        guard let drive = model.drive else { return (nil, "Connect a Blu-ray burner to this Mac.") }
        guard drive.writesBluRay else { return (.blocked, "This drive can't write Blu-ray discs.") }
        if model.isWritingDisc { return (nil, "In use") }
        switch model.contents {
        case .empty: return (nil, "No disc in it")
        case .busy: return (nil, "Reading the disc…")
        case .disc(let media):
            if model.isUsedDisc { return (nil, "Take out the disc") }
            if case .unusable(let reason) = model.verdict { return (.caution, reason) }
            let name = media.kind == .bdR ? "BD-R" : media.kind == .bdRE ? "BD-RE" : "disc"
            if media.kind == .other { return (.caution, "Not a recordable Blu-ray disc") }
            if media.isBlank { return (.done, "Blank \(name) · holds \(formatGB(media.bytes))") }
            return media.canBeOverwritten
                ? (.caution, "\(name) with something on it · holds \(formatGB(media.bytes)) once erased")
                : (.caution, "\(name) that's already been used")
        }
    }

    // MARK: - Buttons

    @ViewBuilder private var buttons: some View {
        if model.isBusy {
            if model.canEraseWhileWaiting {
                Button("Erase This Disc…") { askToErase() }
            }
            Button(model.phase == .waitingForDisc ? "Cancel" : "Stop") {
                if model.isWritingDisc { asksToStop = true } else { model.stop() }
            }
            .keyboardShortcut(model.isWritingDisc ? nil : .cancelAction)
            .disabled(model.phase == .stopping)
        } else {
            Button(burnTitle) {
                if model.verdict == .needsErasing { askToErase() } else { model.start() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canBurn)
        }
    }

    private func askToErase() {
        discToErase = model.discNumber
        asksToErase = true
    }

    private var burnTitle: String {
        if case .failed = model.phase { return "Try Again" }
        if model.verdict == .needsErasing { return "Erase and Burn…" }
        return model.copies == 1 ? "Burn" : "Burn \(model.copies) Discs"
    }
}

/// How the burn is going, or how it ended.
private struct BurnStatusView: View {
    @ObservedObject var model: BurnModel

    var body: some View {
        switch model.phase {
        case .idle:
            Text("Discs are closed when they're finished, so nothing can be added later. Keep the burner plugged in and still while it works.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .preparing:
            progress(model.readySource?.kind == .folder ? "Making the disc image" : "Checking the disc image", model.imageFraction, detail: nil)
        case .waitingForDisc:
            Callout(mark: .info, text: waitingText)
        case .burning(let progress):
            self.progress(title(progress.stage), progress.fraction,
                          detail: model.remaining.map { "About \(EncodeTiming.short($0)) left" })
        case .stopping:
            progress("Stopping", nil, detail: "Waiting for the burner to let go of the disc.")
        case .stopped(let point):
            Callout(mark: .stopped, text: stoppedText(point))
        case .failed(let reason):
            Callout(mark: .blocked, text: reason + (model.copiesDone > 0 ? "\n\(countDone) before this one." : ""))
        case .done(let tally):
            Callout(mark: tally.unconfirmed > 0 ? .caution : .done, text: doneText(tally))
        }
    }

    private func progress(_ title: String, _ fraction: Double?, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title + (model.copies > 1 && model.isWritingDisc ? " disc \(min(model.copiesDone + 1, model.copies)) of \(model.copies)" : ""))
                    .fontWeight(.medium)
                Spacer()
                if let fraction { Text("\(Int(fraction * 100))%").monospacedDigit().foregroundStyle(.secondary) }
            }
            if let fraction {
                ProgressCapsule(fraction: fraction)
            } else {
                ProgressView().progressViewStyle(.linear).tint(LacquerStyle.accent)
            }
            if let detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .combine)
    }

    private func title(_ stage: BurnProgress.Stage) -> String {
        switch stage {
        case .preparing: return "Preparing"
        case .erasing: return "Erasing"
        case .writing: return "Burning"
        case .finishing: return "Finishing"
        case .checking: return "Checking"
        }
    }

    private var countDone: String { model.copiesDone == 1 ? "1 disc was burned" : "\(model.copiesDone) discs were burned" }

    private var waitingText: String {
        let next = model.copiesDone > 0 ? "Disc \(model.copiesDone) of \(model.copies) is done. Take it out and put in the next blank disc."
                                        : "Put in a blank disc."
        return next + " Burning starts by itself."
    }

    private func stoppedText(_ point: BurnModel.StopPoint) -> String {
        switch point {
        case .beforeWriting:
            return model.copiesDone > 0 ? "Stopped. \(countDone)." : "Stopped before anything was written."
        case .whileWriting: return "Stopped partway. This disc won't play. A BD-RE can be erased and used again; a BD-R can't."
        case .whileChecking: return "The disc is written, but checking it was stopped before the end."
        }
    }

    private func doneText(_ tally: BurnModel.Tally) -> String {
        let one = tally.burned == 1
        var text = one ? "The disc is burned" : "All \(tally.burned) discs are burned"
        if tally.matched == tally.burned {
            text += one ? " and matches the image" : " and match the image"
        } else if tally.matched > 0 {
            text += ", and \(tally.matched) of them matched the image when read back"
        }
        text += "."
        if tally.unconfirmed > 0 {
            text += one ? " macOS didn't read it back to the end, so it's unchecked."
                        : " macOS didn't read \(tally.unconfirmed) of them back to the end."
        }
        return text + " Play the first one all the way through on your own player before you make more."
    }
}
