import SwiftUI

/// A player's remote, for the mouse. The keyboard does the same things.
struct RemotePanel: View {
    @ObservedObject var model: StudioModel
    let hasSubtitles: Bool

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 4) {
                Text("Remote").font(.headline)
                Text("Works like the one for your player.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            pad
            Button { press(.topMenu) } label: { Text("Top Menu").frame(width: 110) }
                .controlSize(.large)
                .help("Back to the main menu, from a page or from the film")

            if hasSubtitles {
                HStack(spacing: 6) {
                    Image(systemName: model.remote.subtitlesOn ? "captions.bubble.fill" : "captions.bubble")
                        .accessibilityHidden(true)
                    Text(model.remote.subtitlesOn ? "Subtitles are on" : "Subtitles are off")
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
            Text("Arrow keys move, Return is OK, Esc goes back.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pad: some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                key(.up, "chevron.up", "Up")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
            GridRow {
                key(.left, "chevron.left", "Left")
                Button { press(.ok) } label: { Text("OK").fontWeight(.semibold) }
                    .buttonStyle(RemoteKeyStyle(isMain: true))
                    .help("Press the selected button")
                key(.right, "chevron.right", "Right")
            }
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                key(.down, "chevron.down", "Down")
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            }
        }
    }

    private func key(_ key: MenuRemote.Key, _ symbol: String, _ name: String) -> some View {
        Button { press(key) } label: { Image(systemName: symbol).fontWeight(.semibold) }
            .buttonStyle(RemoteKeyStyle())
            .accessibilityLabel(name)
    }

    private func press(_ key: MenuRemote.Key) {
        model.press(key)
        model.focusPreview()
    }
}

private struct RemoteKeyStyle: ButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15))
            .foregroundStyle(isMain ? Color.white : Color.primary)
            .frame(width: 58, height: 50)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isMain ? LacquerStyle.accent : Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.black.opacity(configuration.isPressed ? 0.18 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
