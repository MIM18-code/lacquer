import AVFoundation
import CryptoKit
import SwiftUI

extension MenuTemplate {
    /// The sound this menu asks for. `tracks`: the film's audio choice.
    func sound(film: URL, tracks: AudioSource) -> MenuSound? {
        switch music {
        case .none: return nil
        case .file(let path, let start):
            return MenuSound(source: URL(fileURLWithPath: path), start: start, volume: musicVolume)
        case .background:
            switch background {
            case .filmClip(let start):
                return tracks == .silence ? nil : MenuSound(source: film, start: start, volume: musicVolume, tracks: tracks)
            case .videoFile(let path, let start):
                return MenuSound(source: URL(fileURLWithPath: path), start: start, volume: musicVolume)
            case .filmFrame, .imageFile: return nil
            }
        }
    }
}

/// Everything that goes into a page's movie, boiled down to a string. The
/// buttons are drawn on top of the movie, so changing them keeps it.
enum MotionKey {
    static func make(page: MenuPage, loopSeconds: Double, sound: MenuSound?) -> String {
        var parts = ["\(loopSeconds)"]
        if let sound { parts.append("\(sound.source.path)|\(sound.start)|\(sound.volume)|\(String(describing: sound.tracks))") }
        if let m = page.motion {
            parts.append("\(m.source.path)|\(m.start)|\(m.placement)|\(m.treatment)|\(m.ground)|\(m.hdrTransfer ?? "")|\(m.deinterlace)")
        }
        parts.append(digest(page.motion?.overlay ?? page.background))
        return parts.joined(separator: "\n")
    }

    private static func digest(_ image: CGImage) -> String {
        guard let data = image.dataProvider?.data as Data? else { return UUID().uuidString }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Makes and plays the moving version of a menu page.
@MainActor
final class MotionPreview: ObservableObject {
    enum State: Equatable {
        case idle
        case building
        case playing(URL)
        case failed(String)
    }

    struct Request {
        var page: MenuPage
        var loopSeconds: Double
        var sound: MenuSound?
        var ffmpeg: URL
    }

    @Published private(set) var state: State = .idle
    private var task: Task<Void, Never>?
    /// The key of what's being built or played. Working it out takes a moment.
    private var current: Task<String, Never>?
    /// Movies already made, newest last.
    private var made: [(key: String, movie: URL)] = []
    private let kept = 4

    typealias Builder = @Sendable (_ request: Request, _ output: URL) async throws -> Void
    private let build: Builder

    init(build: @escaping Builder = { r, output in
        try await MenuMotionVideo.preview(of: r.page, loopSeconds: r.loopSeconds, sound: r.sound, ffmpeg: r.ffmpeg, to: output)
    }) {
        self.build = build
    }

    deinit {
        for (_, movie) in made { try? FileManager.default.removeItem(at: movie) }
    }

    var isActive: Bool {
        switch state {
        case .building, .playing: return true
        case .idle, .failed: return false
        }
    }

    func play(_ request: Request) {
        stop()
        state = .building
        let build = self.build
        let current = Task { await Self.key(for: request) }
        self.current = current
        task = Task { [weak self] in
            let key = await current.value
            guard let self, !Task.isCancelled else { return }
            if let hit = self.made.first(where: { $0.key == key }) {
                self.state = .playing(hit.movie)
                return
            }
            let output = FileManager.default.temporaryDirectory
                .appendingPathComponent("lacquer-menu-preview-\(UUID().uuidString).mp4")
            do {
                try await build(request, output)
                try Task.checkCancellation()
                self.keep(output, for: key)
                self.state = .playing(output)
            } catch {
                try? FileManager.default.removeItem(at: output)
                guard !Task.isCancelled else { return }
                self.state = .failed(Self.explain(error))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        current = nil
        state = .idle
    }

    /// The page was redrawn. Stops a movie that no longer matches it; one
    /// that does plays on.
    func pageChanged(to request: Request?) {
        guard let request else { return stop() }
        if case .failed = state { state = .idle }
        guard isActive, let current else { return }
        Task { [weak self] in
            let key = await Self.key(for: request), playing = await current.value
            // Something else may have been started by now, from a newer page.
            guard let self, self.current == current, key != playing else { return }
            self.stop()
        }
    }

    nonisolated private static func key(for request: Request) async -> String {
        MotionKey.make(page: request.page, loopSeconds: request.loopSeconds, sound: request.sound)
    }

    private func keep(_ movie: URL, for key: String) {
        made.append((key, movie))
        while made.count > kept { try? FileManager.default.removeItem(at: made.removeFirst().movie) }
    }

    private static func explain(_ error: Error) -> String {
        if (error as? CocoaError)?.code == .featureUnsupported {
            return "This version can't play the menu here yet. The picture shows where the loop starts."
        }
        return "The moving preview couldn't be made, so this is a still. \(error.localizedDescription)"
    }
}

/// A movie that loops without a gap and fills its frame.
struct LoopingMovie: NSViewRepresentable {
    let url: URL

    final class PlayerView: NSView {
        private let playerLayer = AVPlayerLayer()
        private var looper: AVPlayerLooper?
        private(set) var url: URL?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.videoGravity = .resize
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func play(_ url: URL) {
            guard url != self.url else { return }
            self.url = url
            let player = AVQueuePlayer()
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.player = player
            player.play()
        }

        func stop() {
            playerLayer.player?.pause()
            looper?.disableLooping()
            playerLayer.player = nil
        }
    }

    func makeNSView(context: Context) -> PlayerView { PlayerView() }
    func updateNSView(_ view: PlayerView, context: Context) { view.play(url) }
    static func dismantleNSView(_ view: PlayerView, coordinator: ()) { view.stop() }
}
