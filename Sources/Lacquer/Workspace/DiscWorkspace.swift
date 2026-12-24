import SwiftUI

/// The selected disc: what it is, what it becomes, and its four tabs.
struct DiscWorkspace: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                DiscHeader(job: job)
                tabs
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            Divider()
            tabContent
                // Each disc gets its own view state: scrolling, open popovers.
                .id(job.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var tabs: some View {
        HStack(spacing: 22) {
            ForEach(WorkspaceTab.available) { tab in
                TabButton(title: tab.title,
                          count: tab.count(chapters: coordinator.chapters(for: job).count, extras: job.extras.count),
                          isChecked: tab == .menu && job.menu != nil,
                          isSelected: coordinator.tab == tab) { coordinator.tab = tab }
                    .help("\(tab.title) (⌘\((WorkspaceTab.available.firstIndex(of: tab) ?? 0) + 1))")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Disc sections")
    }

    @ViewBuilder
    private var tabContent: some View {
        switch coordinator.tab {
        case .disc: DiscTab(job: job)
        case .chapters: ChaptersEditor(jobID: job.id)
        case .menu: MenuStudio(jobID: job.id)
        case .extras: ExtrasEditor(jobID: job.id)
        }
    }
}

private struct DiscHeader: View {
    let job: EncodeJob
    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        let info = job.mediaInfo
        let becomes = "\(job.standard(with: coordinator.settings).shortName), \((job.startedOutputMode ?? coordinator.settings.outputMode).rowName)"
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(job.inputURL.path)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Text(verbatim: "\(info.width)×\(info.height), \(VideoStandard.formatRate(info.frameRate)) fps\(info.sourceIsInterlaced ? " interlaced" : ""), \(formatDuration(info.duration))")
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("becomes")
                    Text(becomes)
                }
                .monospacedDigit()
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !job.status.isEditable && coordinator.tab != .disc {
                Label(job.status == .running ? "Can't be changed while it encodes" : "Finished, so it can't be changed",
                      systemImage: "lock.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct TabButton: View {
    let title: String
    let count: Int?
    let isChecked: Bool
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .fontWeight(isSelected ? .semibold : .regular)
                    // Bold is wider; reserve it so the tabs don't shift.
                    .background(Text(title).fontWeight(.semibold).hidden().fixedSize())
                if let count {
                    Text("\(count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if isChecked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(isSelected || isHovered ? .primary : .secondary)
            .padding(.bottom, 9)
            .padding(.top, 3)
            .overlay(alignment: .bottom) {
                if isSelected {
                    Rectangle().fill(LacquerStyle.accent).frame(height: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(count.map { "\($0)" } ?? (isChecked ? "added" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
