import SwiftUI

/// The discs, in the order they'll encode.
struct DiscList: View {
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        VStack(spacing: 0) {
            List(selection: selection) {
                ForEach(coordinator.jobs) { job in
                    DiscRow(job: job)
                        .tag(job.id)
                        .listRowBackground(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(coordinator.selectedJobID == job.id ? LacquerStyle.selection : .clear)
                                .padding(.horizontal, 10)
                        )
                        .contextMenu { menu(for: job) }
                }
                .onMove { coordinator.moveJobs(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.sidebar)
            .onDeleteCommand {
                if let job = coordinator.selectedJob { coordinator.requestRemove(job) }
            }
            .accessibilityLabel("Discs")
            Divider()
            footer
        }
    }

    /// Clicking empty space keeps the disc that's showing.
    private var selection: Binding<UUID?> {
        Binding(get: { coordinator.selectedJobID },
                set: { if let id = $0 { coordinator.selectedJobID = id } })
    }

    private var footer: some View {
        let summary = QueueSummary(jobs: coordinator.jobs, plan: coordinator.plan)
        return VStack(alignment: .leading, spacing: 7) {
            Group {
                if coordinator.isRestoring {
                    Text("Bringing back the discs from last time…")
                } else {
                    summary.parts.enumerated().reduce(Text("")) { line, part in
                        line + Text(part.offset > 0 ? " · " : "")
                            + (part.element.isProblem ? Text(part.element.text).foregroundColor(.red) : Text(part.element.text))
                    }
                    .help(summary.bytesToWrite > 0 ? "Needs about \(formatGB(summary.bytesToWrite)) for the waiting discs" : "")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            HStack(spacing: 6) {
                Button {
                    coordinator.chooseAndAddFiles()
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help("Add films to the list (⌘O), or drop them anywhere in the window")
                Spacer(minLength: 0)
                if coordinator.jobs.contains(where: { $0.status.canRetry }) {
                    Button("Retry All") { coordinator.retryFailed() }
                        .help("Put every failed or stopped disc back in line")
                }
                if coordinator.jobs.contains(where: { $0.status == .done }) {
                    Button("Clear Done") { coordinator.clearFinished() }
                        .help("Take finished discs off the list. Their files stay where they are.")
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func menu(for job: EncodeJob) -> some View {
        Button("Show Master in Finder") { coordinator.showInFinder(job.inputURL) }
        if job.outputURL != nil {
            Button("Show Disc in Finder") { coordinator.showInFinder(job.outputURL) }
        }
        if job.logURL != nil {
            Button("Show Log") { coordinator.openLog(of: job) }
        }
        if job.status.canRetry {
            Divider()
            Button("Retry") { coordinator.retry(job) }
        }
        if job.status != .running {
            Divider()
            Button("Remove") { coordinator.requestRemove(job) }
        }
    }
}

/// Text uses plain label colours: `.primary` turns white in a focused
/// selected row, which our own highlight is too light for.
private struct DiscRow: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator
    @Environment(\.fixedNow) private var fixedNow

    var body: some View {
        HStack(spacing: 10) {
            MenuPoster(job: job, pixelWidth: 320, cornerRadius: 4)
                .frame(width: 80, height: 45)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name)
                    .fontWeight(.medium)
                    .foregroundStyle(Color(nsColor: .labelColor))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if job.status == .running {
                    // Ticks so the time left moves between progress updates.
                    TimelineView(.periodic(from: .now, by: 10)) { state(now: fixedNow ?? $0.date) }
                    ProgressCapsule(fraction: job.progress, height: 4)
                } else {
                    state(now: fixedNow ?? Date())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func state(now: Date) -> some View {
        let line = DiscStateLine.make(job: job, plan: coordinator.plan(for: job), settings: coordinator.settings, now: now)
        return HStack(spacing: 4) {
            if let mark = line.mark {
                Image(systemName: mark.symbol)
                    .foregroundStyle(mark.color)
                    .accessibilityHidden(true)
            }
            Text(line.text)
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.caption)
        .monospacedDigit()
        .help(line.detail ?? "")
    }
}
