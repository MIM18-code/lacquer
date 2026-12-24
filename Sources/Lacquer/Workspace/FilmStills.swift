import SwiftUI

/// Stills from films for the interface: disc posters, chapter pictures,
/// extras. One per app, so a frame is only read from disk once.
@MainActor
final class FilmStills: ObservableObject {
    static let shared = FilmStills()

    private struct Key: Hashable {
        var film: URL
        var milliseconds: Int
        var width: Int
    }

    private var images: [Key: CGImage] = [:]
    private var order: [Key] = []
    private var stores: [String: FrameStore] = [:]
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// ffmpeg runs at once. More would fight the encode for the disk.
    private let limit = 3
    private let capacity = 400

    /// What's already in memory, for drawing without a flash.
    func cached(film: URL, at seconds: Double, width: Int) -> CGImage? {
        images[Key(film: film, milliseconds: Int(seconds * 1000), width: width)]
    }

    /// nil when the film can't be read there.
    func still(film: URL, info: MediaInfo, at seconds: Double, width: Int, ffmpeg: URL, canTonemap: Bool) async -> CGImage? {
        let key = Key(film: film, milliseconds: Int(seconds * 1000), width: width)
        if let hit = images[key] { return hit }
        await acquire()
        defer { release() }
        guard !Task.isCancelled else { return nil }
        if let hit = images[key] { return hit }
        let transfer = info.isHDR && canTonemap ? info.colorTransfer : nil
        let storeKey = "\(ffmpeg.path)|\(transfer ?? "")|\(info.sourceIsInterlaced)"
        let store = stores[storeKey] ?? FrameStore(ffmpeg: ffmpeg, hdrTransfer: transfer, deinterlace: info.sourceIsInterlaced)
        stores[storeKey] = store
        guard let image = try? await store.frame(film: film, at: seconds,
                                                 fitting: CGSize(width: width, height: width * 9 / 16)) else { return nil }
        if images[key] == nil { order.append(key) }
        images[key] = image
        while order.count > capacity { images[order.removeFirst()] = nil }
        return image
    }

    private func acquire() async {
        if running < limit { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }
}

/// One frame of a film, 16:9, on black. Fills its width.
struct FilmStill: View {
    let film: URL
    let info: MediaInfo
    let seconds: Double
    /// Pixels to read, not points.
    var pixelWidth: Int = 320
    var cornerRadius: CGFloat = 5

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var image: CGImage?

    var body: some View {
        Color.black
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image = FilmStills.shared.cached(film: film, at: seconds, width: pixelWidth) ?? image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium).scaledToFit()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .task(id: "\(film.path)|\(seconds)") {
                guard let tools = coordinator.tools else { return }
                if let new = await FilmStills.shared.still(film: film, info: info, at: seconds, width: pixelWidth,
                                                           ffmpeg: tools.ffmpeg,
                                                           canTonemap: coordinator.capabilities.canTonemapHDR) {
                    image = new
                }
            }
            .accessibilityHidden(true)
    }
}
