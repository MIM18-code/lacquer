import SwiftUI

/// The workspace's Menu tab: a gallery to start from, then the editor.
struct MenuStudio: View {
    let jobID: UUID
    var opening = StudioOpening()

    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        if let job = coordinator.jobs.first(where: { $0.id == jobID }) {
            if coordinator.tools == nil {
                Text("Menus need the encoding tools, which weren't found.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let menu = job.menu, let ffmpeg = coordinator.tools?.ffmpeg {
                StudioEditor(job: job, template: menu, ffmpeg: ffmpeg, opening: opening).id(jobID)
            } else {
                MenuGallery(job: job, designs: coordinator.designs)
            }
        }
    }
}

/// The disc's first menu page as a small picture, for the disc list. Falls
/// back to a film frame when the disc has no menu.
struct MenuPoster: View {
    let job: EncodeJob
    var pixelWidth: Int = 320
    var cornerRadius: CGFloat = 5

    @EnvironmentObject private var coordinator: EncodeCoordinator

    var body: some View {
        if let menu = job.menu, Features.discMenus,
           (job.startedOutputMode ?? coordinator.settings.outputMode) != .m2tsOnly {
            // Slow to follow, so typing a title doesn't redraw the list on every key.
            MenuThumb(MenuInputs(job: job, template: menu, coordinator: coordinator), cornerRadius: cornerRadius, settle: 0.8)
        } else {
            FilmStill(film: job.inputURL, info: job.mediaInfo, seconds: job.mediaInfo.pictureDuration * 0.25,
                      pixelWidth: pixelWidth, cornerRadius: cornerRadius)
        }
    }
}
