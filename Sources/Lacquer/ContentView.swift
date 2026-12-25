import SwiftUI
import UniformTypeIdentifiers

/// The one window: the disc list, the selected disc, and the activity log.
struct ContentView: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var isDropTargeted = false

    var body: some View {
        content
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                FileDrop.urls(from: providers) { urls in Task { await coordinator.loadInputs(urls) } }
                return true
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

    @ViewBuilder
    private var content: some View {
        if coordinator.jobs.isEmpty {
            VStack(spacing: 0) {
                EmptyWindow(isDropTargeted: isDropTargeted)
                activity
            }
        } else {
            NavigationSplitView {
                DiscList()
                    .navigationSplitViewColumnWidth(min: 250, ideal: 280, max: 320)
            } detail: {
                // Takes the size it's given and hides the content's own
                // wishes. A split view asked to be taller than the window
                // slides up under the title bar.
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        if let job = coordinator.selectedJob {
                            DiscWorkspace(job: job)
                        } else {
                            Text("Choose a disc from the list.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        activity
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .background(Color(nsColor: .textBackgroundColor))
            }
            .overlay {
                if isDropTargeted { DropHint(text: "Add as new discs") }
            }
        }
    }

    @ViewBuilder
    private var activity: some View {
        if coordinator.showsActivity {
            Divider()
            ActivityPanel()
        }
    }

    private var subtitle: String {
        guard let job = coordinator.jobs.first(where: { $0.status == .running }) else { return "" }
        return "Encoding \(job.name)"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                coordinator.chooseAndAddFiles()
            } label: {
                Label("Add Films", systemImage: "plus")
            }
            .labelStyle(.titleAndIcon)
            .help("Add finished masters, or drop them anywhere in the window. Each becomes one disc. (⌘O)")

            Toggle(isOn: $coordinator.showsActivity) {
                Label("Activity", systemImage: "list.bullet.rectangle")
            }
            .labelStyle(.titleAndIcon)
            .help("Show what each encode is doing (⌥⌘A)")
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
                .buttonStyle(PrimaryButtonStyle())
                .disabled(coordinator.stopRequested)
                .help("Stop the current disc and delete its partial output. The rest of the list stays. (⌘.)")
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
                .disabled(coordinator.startBlockedReason != nil)
                .help(coordinator.startBlockedReason ?? "Encode every waiting disc, from the top of the list down (⌘↩)")
            }
        }
    }
}

/// The window before any film is added.
private struct EmptyWindow: View {
    let isDropTargeted: Bool
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        Group {
            if coordinator.isRestoring {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Bringing back the discs from last time…").foregroundStyle(.secondary)
                }
            } else {
                dropZone
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var dropZone: some View {
        VStack(spacing: 0) {
            Image(systemName: isDropTargeted ? "plus.circle.fill" : "film")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isDropTargeted ? AnyShapeStyle(LacquerStyle.accent) : AnyShapeStyle(.secondary))
                .frame(height: 44)
                .accessibilityHidden(true)
            Text(isDropTargeted ? "Release to add" : "Drop finished films here")
                .font(.title.weight(.semibold))
                .padding(.top, 10)
            Text("Lacquer turns each one into a Blu-ray disc, with chapters, a menu and extras if you want them.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
                .padding(.top, 6)
            Button("Choose Films…") { coordinator.chooseAndAddFiles() }
                .buttonStyle(PrimaryButtonStyle(isLarge: true))
                .padding(.top, 20)
            Text("ProRes, DNxHR, H.264 or HEVC")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
                .help("Lacquer reads " + EncodeCoordinator.videoExtensions.sorted()
                    .map { "." + $0 }.joined(separator: ", ") + " files.")
            if coordinator.tools == nil {
                Callout(mark: .caution, text: "The encoding tools weren't found, so films can't be read.")
                    .padding(.top, 20)
            }
            HStack(alignment: .top, spacing: 28) {
                step(1, "Add films", "One disc for each master.")
                step(2, "Set up each disc", "Check it fits, then design the menu.")
                step(3, "Start", "Lacquer encodes them all in order.")
            }
            .padding(.top, 40)
        }
        .padding(40)
        .frame(width: 680)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isDropTargeted ? LacquerStyle.accent.opacity(0.06) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isDropTargeted ? LacquerStyle.accent : Color.secondary.opacity(0.35),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
    }

    private func step(_ number: Int, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(number). \(title)").fontWeight(.medium)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// What the encodes are doing, line by line.
private struct ActivityPanel: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(coordinator.log.isEmpty ? "Nothing has run yet." : coordinator.log)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(coordinator.log.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
                Color.clear.frame(height: 1).id("logEnd")
            }
            .onAppear { proxy.scrollTo("logEnd", anchor: .bottom) }
            .onChange(of: coordinator.log) { _ in
                proxy.scrollTo("logEnd", anchor: .bottom)
            }
        }
        .frame(height: 150)
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityLabel("Activity")
    }
}
