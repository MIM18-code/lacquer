import SwiftUI

/// The Menu tab for a disc without a menu: every style and saved design
/// drawn with this film's own picture and title. One click makes the menu.
struct MenuGallery: View {
    let job: EncodeJob

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @ObservedObject var designs: MenuDesignLibrary

    private var start: MenuTemplate { .suggested(forFilm: job.inputURL, duration: job.mediaInfo.pictureDuration) }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 3)

    var body: some View {
        if job.status.isEditable {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Pick a menu").font(.title2.weight(.semibold))
                        Text("Without one, the disc starts playing by itself. You can change everything afterwards.")
                            .foregroundStyle(.secondary)
                        if coordinator.settings.outputMode == .m2tsOnly {
                            Label("An M2TS file has no menu. Make a BDMV folder or ISO to use one.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .labelStyle(CautionLabel())
                                .padding(.top, 4)
                        }
                    }
                    if !designs.designs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Your designs").font(.headline)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                                ForEach(designs.designs) { design in
                                    tile(name: design.name, blurb: "Based on \(design.style.displayName)", template: design.applied(to: start))
                                }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        if !designs.designs.isEmpty { Text("Styles").font(.headline) }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                            ForEach(MenuStylePreset.allCases) { style in
                                tile(name: style.displayName, blurb: Self.firstSentence(style.blurb), help: style.blurb,
                                     template: styled(style))
                            }
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 1120, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 6) {
                Text("This disc has no menu").font(.title3.weight(.semibold))
                Text(job.status == .running ? "It's encoding now, and starts playing by itself."
                                            : "It's finished, and starts playing by itself.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func styled(_ style: MenuStylePreset) -> MenuTemplate {
        var template = start
        template.style = style
        return template
    }

    private func tile(name: String, blurb: String, help: String? = nil, template: MenuTemplate) -> some View {
        GalleryTile(name: name, blurb: blurb, inputs: MenuInputs(job: job, template: template, coordinator: coordinator)) {
            coordinator.setMenu(template, for: job.id, action: "Add Menu")
        }
        .help(help ?? "Make a menu with this design")
    }

    static func firstSentence(_ text: String) -> String {
        guard let end = text.range(of: ". ") else { return text }
        return String(text[..<end.lowerBound]) + "."
    }
}

private struct GalleryTile: View {
    let name: String
    let blurb: String
    let inputs: MenuInputs
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                MenuThumb(inputs, cornerRadius: 6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isHovered ? LacquerStyle.accent : .clear, lineWidth: 2.5)
                    )
                    .padding(.bottom, 5)
                Text(name).fontWeight(.semibold)
                Text(blurb)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Make a \(name) menu")
        .accessibilityHint(blurb)
    }
}

struct CautionLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.foregroundStyle(.orange)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
