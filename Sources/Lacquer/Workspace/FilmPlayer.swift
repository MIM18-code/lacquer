import AVFoundation
import SwiftUI

/// Where the film is, apart from `FilmPlayer` so thirty changes a second
/// only redraw the views that show the time.
@MainActor
final class FilmClock: ObservableObject {
    /// Seconds from the start of the film.
    @Published fileprivate(set) var time: Double = 0
    /// True when the film got there by playing, false when someone went there.
    fileprivate(set) var isRunning = false
}

/// Plays one film for an editor. Uses AVPlayer when macOS can play the
/// file; otherwise it shows stills read by ffmpeg, with the same controls
/// and no sound.
@MainActor
final class FilmPlayer: ObservableObject {
    enum Source: Equatable {
        /// Finding out whether macOS can play it. Stills until then.
        case opening
        case video
        /// macOS can't play this format.
        case stills
        case missing
    }

    @Published private(set) var source: Source = .opening
    /// 0 is paused; 2 is double speed, -1 backwards.
    @Published private(set) var rate: Float = 0
    /// The picture when there's no video to show.
    @Published private(set) var still: CGImage?

    let clock = FilmClock()
    let film: URL
    let timecode: FilmTimecode
    private let info: MediaInfo
    private(set) var player: AVPlayer?

    private var frames: FrameStore?
    private var opening: Task<Void, Never>?
    private var ticker: Timer?
    private var observers: [NSObjectProtocol] = []
    private var statusWatch: NSKeyValueObservation?
    private var timeObserver: Any?

    /// The place asked for while another seek is running. Only the newest
    /// matters, so dragging never builds up a backlog.
    private var wanted: (time: Double, exact: Bool)?
    private var isSeeking = false
    private var stillWanted: Double?
    private var isReadingStill = false

    /// Stills are read this wide; sharp enough for the viewer, and quick.
    private static let stillWidth = 1280

    init(film: URL, info: MediaInfo) {
        self.film = film
        self.info = info
        timecode = FilmTimecode(frameRate: info.frameRate)
    }

    var isPlaying: Bool { rate != 0 }
    private var lastTime: Double { timecode.seconds(ofFrame: timecode.lastFrame(duration: info.pictureDuration)) }

    /// The exact moment on screen; the clock is up to a thirtieth of a second behind.
    var now: Double {
        guard source == .video, let player, rate != 0, !isSeeking else { return clock.time }
        let t = player.currentTime().seconds
        return t.isFinite ? min(max(0, t), lastTime) : clock.time
    }

    // MARK: - Opening and closing

    func open(ffmpeg: URL?, canTonemap: Bool) {
        guard opening == nil else { return }
        if let ffmpeg {
            // Its own store, not FilmStills: these pictures are large and
            // shouldn't wait behind the list's, or push them out of memory.
            frames = FrameStore(ffmpeg: ffmpeg, hdrTransfer: info.isHDR && canTonemap ? info.colorTransfer : nil,
                                deinterlace: info.sourceIsInterlaced)
        }
        showStill(at: clock.time)
        // Nothing to play in a snapshot.
        if FrameStore.offline != nil {
            opening = Task {}
            return
        }
        let film = film
        opening = Task { [weak self] in
            let exists = await Task.detached { FileManager.default.fileExists(atPath: film.path) }.value
            guard exists else { self?.source = .missing; return }
            let asset = AVURLAsset(url: film, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let playable = await Self.canPlay(asset)
            guard !Task.isCancelled, let self else { return }
            if playable { self.start(asset) } else { self.source = .stills }
        }
    }

    private nonisolated static func canPlay(_ asset: AVURLAsset) async -> Bool {
        guard (try? await asset.load(.isPlayable)) == true,
              let track = try? await asset.loadTracks(withMediaType: .video).first else { return false }
        // A file can count as playable for its sound alone.
        return (try? await track.load(.isDecodable)) == true
    }

    private func start(_ asset: AVURLAsset) {
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        player.automaticallyWaitsToMinimizeStalling = false
        self.player = player
        statusWatch = item.observe(\.status) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in self?.statusChanged(status) }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd() }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
    }

    private func statusChanged(_ status: AVPlayerItem.Status) {
        switch status {
        case .readyToPlay where source == .opening:
            // Whatever was asked for while it opened carries on in video.
            let rate = rate
            stopTicker()
            source = .video
            seek(to: clock.time)
            if rate != 0 { play(rate) }
        case .failed:
            let rate = rate
            releasePlayer()
            source = .stills
            showStill(at: clock.time)
            if rate != 0 { play(rate) }
        default: break
        }
    }

    /// Stops everything: the tab, the disc or the window went away.
    func close() {
        opening?.cancel()
        opening = nil
        rate = 0
        stopTicker()
        releasePlayer()
        source = .opening
    }

    private func releasePlayer() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        statusWatch = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        isSeeking = false
        wanted = nil
    }

    // MARK: - Playing

    func togglePlay() { rate == 0 ? play(1) : pause() }

    /// L: play, then faster each press. J the same, backwards.
    func shuttle(_ direction: Float) {
        let next = rate * direction > 0 ? rate * 2 : direction
        play(min(max(next, -8), 8))
    }

    func play(_ newRate: Float) {
        if newRate > 0, clock.time >= lastTime - 0.001 { seek(to: 0) }
        rate = newRate
        guard source == .video, let player else { return startTicker() }
        if canPlay(newRate) {
            stopTicker()
            player.rate = newRate
        } else {
            player.pause()
            startTicker()
        }
    }

    func pause() {
        guard rate != 0 else { return }
        let time = now
        rate = 0
        stopTicker()
        player?.pause()
        land(at: time)
    }

    private func canPlay(_ rate: Float) -> Bool {
        guard let item = player?.currentItem else { return false }
        if rate < 0 { return rate == -1 ? item.canPlayReverse : item.canPlayFastReverse }
        return rate <= 2 || item.canPlayFastForward
    }

    /// Playing backwards, the end it reaches is the start.
    private func reachedEnd() {
        guard rate != 0 else { return }
        clock.time = rate < 0 ? 0 : lastTime
        rate = 0
        stopTicker()
    }

    private func tick(_ time: Double) {
        guard rate != 0, !isSeeking, ticker == nil, time.isFinite else { return }
        clock.isRunning = true
        clock.time = min(max(0, time), lastTime)
        if rate < 0, time <= 0 { pause() }
    }

    /// Moves the time along by hand, for stills and for speeds the file
    /// can't play at.
    private func startTicker() {
        stopTicker()
        var last = Date()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                let time = self.clock.time + now.timeIntervalSince(last) * Double(self.rate)
                last = now
                self.clock.isRunning = true
                self.clock.time = min(max(0, time), self.lastTime)
                self.show(self.clock.time, exact: false)
                if time <= 0 || time >= self.lastTime { self.pause() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: - Moving

    /// Goes to the frame at `seconds`.
    func seek(to seconds: Double) {
        clock.isRunning = false
        land(at: seconds)
    }

    /// Stops on a whole frame, so the time shown is the picture shown.
    private func land(at seconds: Double) {
        let frame = min(timecode.frame(at: seconds), timecode.lastFrame(duration: info.pictureDuration))
        clock.time = timecode.seconds(ofFrame: frame)
        show(clock.time, exact: true)
    }

    /// Follows a drag. Takes the closest picture that's quick to reach;
    /// finish with `seek(to:)`.
    func scrub(to seconds: Double) {
        if rate != 0 { pause() }
        clock.isRunning = false
        clock.time = min(timecode.seconds(ofFrame: timecode.frame(at: seconds)), lastTime)
        show(clock.time, exact: false)
    }

    func step(_ count: Int) {
        if rate != 0 { pause() }
        seek(to: timecode.seconds(ofFrame: max(0, timecode.frame(at: clock.time) + count)))
    }

    private func show(_ time: Double, exact: Bool) {
        guard source == .video else { return showStill(at: time) }
        wanted = (time, exact)
        seekNext()
    }

    private func seekNext() {
        guard !isSeeking, let target = wanted, let player else { return }
        wanted = nil
        isSeeking = true
        // Aim inside the frame: its start can round into the one before.
        let time = CMTime(seconds: target.time + 0.25 / timecode.exact, preferredTimescale: 600_000)
        let slack = target.exact ? CMTime.zero : CMTime(value: 1, timescale: 5)
        player.seek(to: time, toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            Task { @MainActor in
                self?.isSeeking = false
                self?.seekNext()
            }
        }
    }

    private func showStill(at time: Double) {
        stillWanted = time
        guard !isReadingStill, let frames else { return }
        isReadingStill = true
        let film = film
        let box = CGSize(width: Self.stillWidth, height: Self.stillWidth * 9 / 16)
        Task { [weak self] in
            while let time = self?.stillWanted {
                self?.stillWanted = nil
                let image = try? await frames.frame(film: film, at: time, fitting: box)
                // Video may have taken over while this was read.
                if let image, self?.source != .video { self?.still = image }
            }
            self?.isReadingStill = false
        }
    }
}

// MARK: - Picture

/// The film's picture on black: video, or stills until there is some.
struct FilmPicture: View {
    @ObservedObject var player: FilmPlayer

    var body: some View {
        ZStack {
            Color.black
            if let still = player.still {
                Image(decorative: still, scale: 1).resizable().interpolation(.high).scaledToFit()
            }
            if player.source == .video, let av = player.player {
                PlayerLayer(player: av)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Film picture")
        .accessibilityAddTraits(.isImage)
    }

    private struct PlayerLayer: NSViewRepresentable {
        let player: AVPlayer

        final class LayerView: NSView {
            let playerLayer = AVPlayerLayer()
            init() {
                super.init(frame: .zero)
                playerLayer.videoGravity = .resizeAspect
                layer = playerLayer
                wantsLayer = true
            }
            required init?(coder: NSCoder) { nil }
            // Clicks belong to the view underneath.
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }

        func makeNSView(context: Context) -> LayerView { LayerView() }
        func updateNSView(_ view: LayerView, context: Context) { view.playerLayer.player = player }
        static func dismantleNSView(_ view: LayerView, coordinator: ()) { view.playerLayer.player = nil }
    }
}
