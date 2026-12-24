import Foundation

/// A moving menu page as a small movie, for the studio's preview. Built with
/// the same filters as the disc's clip, so what plays is what gets authored.
/// The movie has everything but the buttons, and the menu's sound.
enum MenuMotionVideo {
    /// Writes a 960×540 .mp4 to `output`, replacing what's there once the
    /// new one is whole. Cancelling the task stops ffmpeg and leaves
    /// `output` as it was.
    static func preview(of page: MenuPage, loopSeconds: Double, sound: MenuSound?, ffmpeg: URL, to output: URL) async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("lacquer-preview-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let clip = MenuClip(ffmpeg: ffmpeg, workDir: work)
        let sources = MenuSourceCache(ffmpeg: ffmpeg)
        let frames = MenuClip.frames(loopSeconds: loopSeconds)
        let seconds = MenuClip.seconds(frames: frames)
        var decoded: MenuClip.Sound?
        if let sound { decoded = try await clip.decode(sound, menu: [page], seconds: seconds, sources: sources) }

        let movie = work.appendingPathComponent("preview.mp4")
        let audio = decoded == nil ? [] : ["-map", "[a]", "-c:a", "aac", "-b:a", "160k", "-t", String(format: "%.4f", seconds)]
        try await clip.render(page, frames: frames, shrink: 2, name: "preview", sound: decoded, sources: sources,
                              output: ["-c:v", "libx264", "-preset", "superfast", "-crf", "20"] + MenuClip.bt709
                                  + audio + ["-movflags", "+faststart", movie.path])
        try Task.checkCancellation()
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: movie, to: output)
    }
}
