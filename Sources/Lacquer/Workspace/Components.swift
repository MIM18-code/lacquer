import SwiftUI
import UniformTypeIdentifiers

/// Colors that belong to Lacquer itself. Lacquer red is the one accent:
/// controls, selection, progress and the Start button all tint with
/// `accent`. Status colours stay semantic (green done, orange caution, red
/// blocked or failed) and always come with an icon.
enum LacquerStyle {
    /// Lacquer red, a touch lighter in dark mode so it holds up on grey.
    static let accent = Color(nsColor: NSColor(name: "LacquerAccent") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0xE0 / 255, green: 0x48 / 255, blue: 0x48 / 255, alpha: 1)
            : NSColor(srgbRed: 0xB0 / 255, green: 0x25 / 255, blue: 0x2A / 255, alpha: 1)
    })
    /// Behind the selected disc. Opaque, because it covers the system's own
    /// highlight, which follows the Mac's accent colour.
    static let selection = Color(nsColor: NSColor(name: "LacquerSelection") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x5C / 255, green: 0x35 / 255, blue: 0x36 / 255, alpha: 1)
            : NSColor(srgbRed: 0xE6 / 255, green: 0xCB / 255, blue: 0xCB / 255, alpha: 1)
    })
}

/// Disc sizes are sold in decimal gigabytes, so show them that way.
func formatGB(_ bytes: Int64) -> String {
    let gb = Double(bytes) / 1_000_000_000
    if gb < 0.995 { return "\(max(1, Int((gb * 1000).rounded()))) MB" }
    return String(format: "%.1f GB", gb)
}

/// Rounds down, so a rate just under a limit never reads as the limit itself.
func formatMbps(_ bitsPerSecond: Int) -> String {
    String(format: "%.1f Mbps", Double(bitsPerSecond / 100_000) / 10)
}

/// A filled lacquer-red button. Toolbars ignore `.borderedProminent`, and a
/// drawn style looks the same whatever the window's key state.
struct PrimaryButtonStyle: ButtonStyle {
    /// Taller, for the one button of an empty screen.
    var isLarge = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: isLarge ? 13.5 : 12.5, weight: .semibold))
            .foregroundStyle(isEnabled ? Color.white : Color.secondary)
            .padding(.horizontal, isLarge ? 18 : 14)
            .frame(minWidth: 64, minHeight: isLarge ? 32 : 26)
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

/// Encode progress: a capsule track with a red fill.
struct ProgressCapsule: View {
    let fraction: Double
    var height: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.10))
                Capsule()
                    .fill(LacquerStyle.accent)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
                    .animation(reduceMotion ? nil : .linear(duration: 0.4), value: fraction)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// How a state or warning is marked: always a symbol and a colour together.
enum StatusMark: Equatable {
    case info, done, caution, blocked, stopped

    init(_ level: PlanWarning.Level) {
        switch level {
        case .info: self = .info
        case .caution: self = .caution
        case .blocking: self = .blocked
        }
    }

    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .done: return "checkmark.circle.fill"
        case .caution: return "exclamationmark.triangle.fill"
        case .blocked: return "xmark.octagon.fill"
        case .stopped: return "stop.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .info, .stopped: return .secondary
        case .done: return .green
        case .caution: return .orange
        case .blocked: return .red
        }
    }
}

/// A tinted block for something that needs attention, with its buttons
/// under the words.
struct Callout<Actions: View>: View {
    let mark: StatusMark
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: mark.symbol)
                .foregroundStyle(mark.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(mark == .info ? Color.primary.opacity(0.05) : mark.color.opacity(0.10))
        )
    }
}

extension Callout where Actions == EmptyView {
    init(mark: StatusMark, text: String) {
        self.init(mark: mark, text: text) { EmptyView() }
    }
}

/// A titled group of settings, drawn like System Settings' grouped rows.
struct SettingsPanel<Content: View>: View {
    let title: String
    let caption: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(caption)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            VStack(spacing: 0) { content }
                .panelBackground()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

extension View {
    func panelBackground() -> some View {
        background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// One line of a `SettingsPanel`: a name on the left, its control on the
/// right, an optional note under both.
struct SettingRow<Control: View>: View {
    let title: String
    var note: String?
    var isLast = false
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 12) {
                Text(title).layoutPriority(1)
                Spacer(minLength: 0)
                control
            }
            .frame(minHeight: 24)
            if let note {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .overlay(alignment: .bottom) {
            if !isLast { Divider().padding(.leading, 12) }
        }
    }
}

/// What a drop would do, shown over the part of the window it would land on.
struct DropHint: View {
    let text: String

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(LacquerStyle.accent, lineWidth: 3)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.8))
            )
            .overlay {
                Label(text, systemImage: "plus")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(LacquerStyle.accent))
                    .padding(.horizontal, 20)
            }
            .padding(6)
            .allowsHitTesting(false)
    }
}

enum FileDrop {
    /// Files arrive on any thread, each into its own place in the order
    /// they were dragged.
    private final class Slots: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL?]
        init(count: Int) { urls = Array(repeating: nil, count: count) }
        subscript(index: Int) -> URL? {
            get { lock.lock(); defer { lock.unlock() }; return urls[index] }
            set { lock.lock(); defer { lock.unlock() }; urls[index] = newValue }
        }
    }

    static func urls(from providers: [NSItemProvider], then use: @escaping @MainActor ([URL]) -> Void) {
        let slots = Slots(count: providers.count)
        let group = DispatchGroup()
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                slots[index] = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = providers.indices.compactMap { slots[$0] }
            Task { @MainActor in use(urls) }
        }
    }
}

/// A fixed "now" for elapsed and remaining times. Only `--snapshot` sets
/// it, so its renders don't depend on the clock.
private struct FixedNowKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

extension EnvironmentValues {
    var fixedNow: Date? {
        get { self[FixedNowKey.self] }
        set { self[FixedNowKey.self] = newValue }
    }
}
