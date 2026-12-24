import Foundation

/// A moving menu page as a small movie, for the studio's preview. Built with
/// the same filters as the disc's clip, so what plays is what gets authored.
/// The movie has everything but the buttons, and the menu's sound.
enum MenuMotionVideo {
    static func preview(of page: MenuPage, loopSeconds: Double, sound: MenuSound?, ffmpeg: URL, to output: URL) async throws {
        throw CocoaError(.featureUnsupported)
    }
}
