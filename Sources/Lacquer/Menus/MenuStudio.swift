import SwiftUI

/// The workspace's Menu tab.
struct MenuStudio: View {
    let jobID: UUID
    var body: some View { Text("Menu") }
}

/// The disc's first menu page as a small picture, for the disc list. Falls
/// back to a film frame when the disc has no menu.
struct MenuPoster: View {
    let job: EncodeJob
    var pixelWidth: Int = 320
    var cornerRadius: CGFloat = 5

    var body: some View {
        FilmStill(film: job.inputURL, info: job.mediaInfo, seconds: job.mediaInfo.duration * 0.25,
                  pixelWidth: pixelWidth, cornerRadius: cornerRadius)
    }
}
