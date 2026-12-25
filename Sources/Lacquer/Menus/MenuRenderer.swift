import CoreGraphics
import Foundation

enum MenuRenderError: LocalizedError {
    case frameGrab(String)
    case imageUnreadable(String)
    case pageOutOfRange(Int)

    var errorDescription: String? {
        switch self {
        case .frameGrab(let why): return "Couldn't read a frame from the film. \(why)"
        case .imageUnreadable(let path): return "Couldn't open the background image \(path)."
        case .pageOutOfRange(let i): return "Menu has no page \(i)."
        }
    }
}

// MARK: - Frames from ffmpeg

/// Pulls single frames out of the film with ffmpeg, remembering recent ones
/// so editing text doesn't re-seek the film.
actor FrameStore {
    /// What a source needs before its frames look right.
    struct Traits: Hashable, Sendable {
        /// The HDR transfer ("smpte2084", "arib-std-b67") when stills need
        /// tonemapping to SDR, or nil.
        var hdrTransfer: String?
        /// True for interlaced sources: stills are deinterlaced so moving
        /// edges don't carry both fields woven together.
        var deinterlace = false
    }

    private let ffmpeg: URL
    /// The film's own, used for every source that doesn't bring its own.
    nonisolated let traits: Traits
    private var probed: [URL: Traits] = [:]
    private var assumesHD: [URL: Bool] = [:]
    private var pictures: [String: (modified: Date?, image: CGImage)] = [:]
    private var cache: [String: CGImage] = [:]
    private var order: [String] = []
    private var bytes = 0
    private let byteLimit = 240_000_000

    /// Stands in for ffmpeg in `--snapshot`, which has no films to read.
    /// Set once, before any frame is asked for.
    nonisolated(unsafe) static var offline: (@Sendable (_ film: URL, _ seconds: Double, _ box: CGSize) -> CGImage)?

    init(ffmpeg: URL, hdrTransfer: String? = nil, deinterlace: Bool = false) {
        self.ffmpeg = ffmpeg
        traits = Traits(hdrTransfer: hdrTransfer, deinterlace: deinterlace)
    }

    /// A frame scaled to fit within `box`, keeping the film's shape (pixel
    /// aspect applied).
    func frame(film: URL, at seconds: Double, fitting box: CGSize, traits own: Traits? = nil) async throws -> CGImage {
        let t = max(0, seconds)
        let traits = own ?? self.traits
        let key = "\(film.path)|\(Int((t * 1000).rounded()))|\(Int(box.width))x\(Int(box.height))|\(traits.hdrTransfer ?? "")|\(traits.deinterlace)"
        if let hit = cache[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let image: CGImage
        if let offline = Self.offline {
            image = offline(film, t, box)
        } else {
            let untagged = await isUntaggedHD(film)
            image = try await Self.grab(ffmpeg: ffmpeg, film: film, at: t, box: box, traits: traits, untaggedHD: untagged)
        }
        try Task.checkCancellation()
        cache[key] = image
        order.append(key)
        bytes += image.width * image.height * 4
        while bytes > byteLimit, let oldest = order.first, oldest != key {
            order.removeFirst()
            if let gone = cache.removeValue(forKey: oldest) { bytes -= gone.width * gone.height * 4 }
        }
        return image
    }

    /// A still image from disk, read again only when the file changes.
    func picture(_ path: String) -> CGImage? {
        let modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        if let hit = pictures[path], hit.modified == modified, modified != nil { return hit.image }
        guard let image = MenuImageIO.load(URL(fileURLWithPath: path)) else { return nil }
        pictures = [path: (modified, image)]   // a menu shows one at a time
        return image
    }

    /// What a video nobody has probed needs, from ffmpeg's own description.
    func traits(of video: URL) async -> Traits {
        if let hit = probed[video] { return hit }
        guard Self.offline == nil, let banner = await banner(of: video),
              let line = banner.split(separator: "\n").first(where: { $0.contains("Video:") }) else { return Traits() }
        var found = Traits(deinterlace: line.range(of: #"(top|bottom) (coded )?first"#, options: .regularExpression) != nil)
        if let transfer = ["smpte2084", "arib-std-b67"].first(where: line.contains),
           await ToolLocator.capabilities(ffmpeg: ffmpeg).canTonemapHDR {
            found.hdrTransfer = transfer
        }
        probed[video] = found
        return found
    }

    /// `MediaInfo.isUntaggedHD` for a file nobody has probed.
    private func isUntaggedHD(_ film: URL) async -> Bool {
        if let hit = assumesHD[film] { return hit }
        guard let line = await banner(of: film)?.split(separator: "\n").first(where: { $0.contains("Video:") }) else { return false }
        let result = Self.isUntaggedHD(description: String(line))
        assumesHD[film] = result
        return result
    }

    /// ffmpeg names the matrix, primaries and transfer with slashes, or one
    /// name when they're the same. Only the matrix counts here.
    nonisolated static func isUntaggedHD(description line: String) -> Bool {
        let matrix = line.range(of: #"[\w-]+(?=/[\w-]+/[\w-]+)"#, options: .regularExpression).map { String(line[$0]) } ?? line
        guard matrix.range(of: #"bt709|bt2020|smpte170m|bt470bg|smpte240m|fcc|ycgco"#, options: .regularExpression) == nil,
              line.range(of: #"smpte2084|arib-std-b67|rgb|bgr|gbr|pal8"#, options: .regularExpression) == nil,
              let size = line.range(of: #"\d{3,5}x\d{3,5}"#, options: .regularExpression) else { return false }
        let sides = line[size].split(separator: "x").compactMap { Int($0) }
        return MediaInfo.isHD(width: sides[0], height: sides[1])
    }

    /// What `ffmpeg -i` says about a file. It exits 1 without an output.
    private func banner(of film: URL) async -> String? {
        do {
            return try await ProcessRunner.run(ffmpeg, arguments: ["-hide_banner", "-i", film.path]).stderr
        } catch ProcessRunner.RunnerError.nonZeroExit(_, let err) {
            return err
        } catch {
            return nil
        }
    }

    /// Film length in seconds.
    func duration(of film: URL) async -> Double? {
        guard let stderr = await banner(of: film) else { return nil }
        guard let range = stderr.range(of: #"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)"#, options: .regularExpression) else { return nil }
        let parts = stderr[range].dropFirst("Duration: ".count).split(separator: ":")
        guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
        return h * 3600 + m * 60 + s
    }

    private static func grab(ffmpeg: URL, film: URL, at seconds: Double, box: CGSize,
                             traits: Traits, untaggedHD: Bool) async throws -> CGImage {
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("lacquer-menu-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: out) }
        let tonemap = traits.hdrTransfer.map { BluRayEncoder.tonemapFilters(transfer: $0).joined(separator: ",") + "," } ?? ""
        // Deinterlace first, ahead of the tonemap and scaling, so the fields are still intact.
        let deint = traits.deinterlace ? "bwdif=mode=send_frame:parity=auto:deint=all," : ""
        let tag = untaggedHD && traits.hdrTransfer == nil ? "setparams=colorspace=bt709," : ""
        // The picture's values go on the disc as they are. Tagged sRGB, so
        // nothing converts them again when the PNG is opened. Through gbrp,
        // because ffmpeg's direct route to rgb24 is a few levels out.
        let filter = tag + deint + tonemap + "scale=w=trunc(iw*sar/2)*2:h=ih,setsar=1,"
            + "scale=\(Int(box.width)):\(Int(box.height)):force_original_aspect_ratio=decrease:flags=lanczos,"
            + "format=gbrp,format=rgb24,setparams=color_primaries=bt709:color_trc=iec61966-2-1"
        do {
            try await ProcessRunner.run(ffmpeg, arguments: [
                "-hide_banner", "-loglevel", "error", "-y",
                "-ss", String(format: "%.3f", seconds), "-i", film.path,
                "-an", "-sn", "-dn", "-frames:v", "1", "-vf", filter, out.path
            ])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MenuRenderError.frameGrab(error.localizedDescription)
        }
        guard let image = MenuImageIO.load(out, maxPixel: 4096) else {
            throw MenuRenderError.frameGrab("No frame at \(String(format: "%.1f", seconds)) s.")
        }
        return image
    }
}

// MARK: - Renderer

/// Turns a template, a film and what goes on the disc into a `DiscMenu`.
/// Hold on to one instance per film: it caches the frames it has pulled.
final class MenuRenderer: Sendable {
    let frames: FrameStore

    /// Chapter thumbnails are taken this long after the chapter starts, to
    /// skip the fade-in a cut often begins with.
    static let thumbnailOffset = 1.0
    static let thumbnailBox = CGSize(width: 640, height: 360)

    init(ffmpeg: URL, hdrTransfer: String? = nil, deinterlace: Bool = false) {
        frames = FrameStore(ffmpeg: ffmpeg, hdrTransfer: hdrTransfer, deinterlace: deinterlace)
    }

    func render(template: MenuTemplate, film: URL, chapters: [Double], hasSubtitles: Bool) async throws -> DiscMenu {
        try await render(template: template, film: film,
                         content: MenuContent(chapters: chapters.map { DiscChapter(time: $0) }, hasSubtitles: hasSubtitles))
    }

    func renderPage(_ index: Int, template: MenuTemplate, film: URL, chapters: [Double], hasSubtitles: Bool) async throws -> MenuPage {
        try await renderPage(index, template: template, film: film,
                             content: MenuContent(chapters: chapters.map { DiscChapter(time: $0) }, hasSubtitles: hasSubtitles))
    }

    /// `filmAudio` is the film's sound as the job has it set, for a menu
    /// that uses the film's own; nil takes the file's first track.
    func render(template: MenuTemplate, film: URL, content: MenuContent, filmAudio: AudioSource? = nil) async throws -> DiscMenu {
        let plan = MenuPlanner.plan(template: template, content: content)
        let (still, motion) = try await background(template, film: film, box: MenuGeometry.size)
        let art = MenuPictures(still: still, tiles: try await tilePictures(
            plan.pages.flatMap(\.buttons).map(\.action), film: film, content: content))
        var pages: [MenuPage] = []
        for i in plan.pages.indices {
            try Task.checkCancellation()
            pages.append(Self.composePage(plan: plan, index: i, pictures: art, motion: motion))
        }
        return Self.menu(pages, template: template, film: film, filmAudio: filmAudio)
    }

    /// One page, for live preview. Only the thumbnails that page shows are
    /// fetched. `width` under 1920 draws a smaller page, much faster: its
    /// images shrink, its rects stay in frame pixels, its colours aren't
    /// reduced to a disc palette, and it has no `motion`.
    func renderPage(_ index: Int, template: MenuTemplate, film: URL, content: MenuContent, width: Int = 1920) async throws -> MenuPage {
        let plan = MenuPlanner.plan(template: template, content: content)
        guard plan.pages.indices.contains(index) else { throw MenuRenderError.pageOutOfRange(index) }
        let (still, motion) = try await background(template, film: film, box: MenuGeometry.size)
        let tiles = try await tilePictures(plan.pages[index].buttons.map(\.action), film: film, content: content)
        try Task.checkCancellation()
        return Self.composePage(plan: plan, index: index, pictures: MenuPictures(still: still, tiles: tiles),
                                motion: motion, width: width)
    }

    /// The main page as the TV shows it, small: for the disc list.
    func thumbnail(template: MenuTemplate, film: URL, content: MenuContent, width: Int = 480) async throws -> CGImage {
        try await thumbnails(of: [template], film: film, content: content, width: width)[0]
    }

    /// The same for every style with this template's picture, title and
    /// look: for the style gallery. Reads the film once.
    func styleThumbnails(template: MenuTemplate, film: URL, content: MenuContent, width: Int = 480) async throws -> [MenuStylePreset: CGImage] {
        let styles = MenuStylePreset.allCases
        let images = try await thumbnails(of: styles.map { var t = template; t.style = $0; return t },
                                          film: film, content: content, width: width)
        return Dictionary(uniqueKeysWithValues: zip(styles, images))
    }

    /// All of `templates` share the first one's background.
    private func thumbnails(of templates: [MenuTemplate], film: URL, content: MenuContent, width: Int) async throws -> [CGImage] {
        // Twice the size it's drawn at, so the poster's crop stays sharp.
        let (still, _) = try await background(templates[0], film: film, box: CGSize(width: width * 2, height: width * 9 / 8))
        return try templates.map {
            try Task.checkCancellation()
            return MenuPreview.thumbnail(template: $0, content: content, still: still, width: width)
        }
    }

    func duration(of film: URL) async -> Double? { await frames.duration(of: film) }

    /// A small frame for the designer's frame picker.
    func previewFrame(film: URL, at seconds: Double) async throws -> CGImage {
        try await frames.frame(film: film, at: seconds, fitting: CGSize(width: 480, height: 270))
    }

    // MARK: Fetching

    /// Where a moving background comes from.
    struct Clip: Sendable {
        var source: URL
        var start: Double
        var traits = FrameStore.Traits()
    }

    /// The background's picture (a clip's first frame) and the clip itself.
    private func background(_ template: MenuTemplate, film: URL, box: CGSize) async throws -> (CGImage, Clip?) {
        switch template.background {
        case .filmFrame(let seconds):
            return (try await frames.frame(film: film, at: seconds, fitting: box), nil)
        case .imageFile(let path):
            guard let image = await frames.picture(path) else { throw MenuRenderError.imageUnreadable(path) }
            return (image, nil)
        case .filmClip(let start):
            let clip = Clip(source: film, start: max(0, start), traits: frames.traits)
            return (try await frames.frame(film: film, at: clip.start, fitting: box), clip)
        case .videoFile(let path, let start):
            let url = URL(fileURLWithPath: path)
            let clip = Clip(source: url, start: max(0, start), traits: await frames.traits(of: url))
            return (try await frames.frame(film: url, at: clip.start, fitting: box, traits: clip.traits), clip)
        }
    }

    private struct Shot: Sendable {
        var tile: MenuPictures.Tile
        var film: URL
        /// Tried in order: a chapter at the very end can't give them all.
        var times: [Double]
        var traits: FrameStore.Traits
    }

    private func tilePictures(_ actions: [MenuAction], film: URL, content: MenuContent) async throws -> [MenuPictures.Tile: CGImage] {
        let shots = actions.compactMap { action -> Shot? in
            switch action {
            case .playChapter(let n):
                let c = content.chapters[n]
                return Shot(tile: .scene(n), film: film, times: [c.frame, c.time + Self.thumbnailOffset, c.time].compactMap { $0 },
                            traits: frames.traits)
            case .playExtra(let n):
                let e = content.extras[n]
                return Shot(tile: .extra(n), film: e.film, times: [e.frame, 0],
                            traits: .init(hdrTransfer: e.hdrTransfer, deinterlace: e.deinterlace))
            default:
                return nil
            }
        }
        var result: [MenuPictures.Tile: CGImage] = [:]
        let frames = self.frames
        try await withThrowingTaskGroup(of: (MenuPictures.Tile, CGImage?).self) { group in
            var waiting = shots[...]
            func launch() {
                guard let shot = waiting.popFirst() else { return }
                group.addTask {
                    for t in shot.times {
                        if let img = try? await frames.frame(film: shot.film, at: t, fitting: Self.thumbnailBox, traits: shot.traits) {
                            return (shot.tile, img)
                        }
                        try Task.checkCancellation()
                    }
                    return (shot.tile, nil)
                }
            }
            for _ in 0..<4 { launch() }
            while let (tile, image) = try await group.next() {
                result[tile] = image
                launch()
            }
        }
        return result
    }

    // MARK: Composing (no ffmpeg)

    /// Builds a complete menu from stills you already have.
    static func compose(template: MenuTemplate, chapters: [Double], hasSubtitles: Bool,
                        still: CGImage, thumbnails: [Int: CGImage]) -> DiscMenu {
        compose(template: template, content: MenuContent(chapters: chapters.map { DiscChapter(time: $0) }, hasSubtitles: hasSubtitles),
                pictures: MenuPictures(still: still, tiles: Dictionary(uniqueKeysWithValues: thumbnails.map { (.scene($0.key), $0.value) })))
    }

    /// Without the film there's no clip or sound: `motion` and `sound` stay nil.
    static func compose(template: MenuTemplate, content: MenuContent, pictures: MenuPictures) -> DiscMenu {
        let plan = MenuPlanner.plan(template: template, content: content)
        return DiscMenu(pages: plan.pages.indices.map { composePage(plan: plan, index: $0, pictures: pictures) },
                        loopSeconds: MenuTemplate.stillLoopSeconds)
    }

    static func composePage(plan: MenuPlan, index: Int, pictures: MenuPictures, motion clip: Clip? = nil, width: Int = 1920) -> MenuPage {
        let page = plan.pages[index]
        let scale = CGFloat(min(max(width, 64), 1920)) / 1920
        let art = MenuArt(plan: plan, page: page, pictures: pictures, moves: clip != nil, scale: scale)
        let isFull = scale == 1

        var motion: MenuMotion?
        var background: CGImage
        // Only the main page moves. The pages behind it are for reading
        // thumbnails, and a still of the same picture leaves the disc's
        // space to the film.
        if let clip, page.kind == .main, isFull {
            let overlay = art.overlay()
            motion = MenuMotion(source: clip.source, start: clip.start, placement: page.picture, treatment: art.treatment,
                                ground: plan.style.ground, overlay: overlay,
                                hdrTransfer: clip.traits.hdrTransfer, deinterlace: clip.traits.deinterlace)
            background = art.firstFrame(under: overlay)
        } else {
            background = art.background()
        }

        var images = page.buttons.flatMap { b in MenuArt.ButtonState.allCases.map { art.button(b, $0) } }
        if isFull { images = MenuPalette.reduce(images) }
        let buttons = page.buttons.enumerated().map { i, b -> MenuButton in
            let n = page.neighbours[i]
            return MenuButton(id: i, rect: b.rect,
                              normal: images[i * 3], selected: images[i * 3 + 1], activated: images[i * 3 + 2],
                              up: n.up, down: n.down, left: n.left, right: n.right, action: b.action)
        }
        return MenuPage(background: background, motion: motion, buttons: buttons, defaultButton: page.defaultButton)
    }

    private static func menu(_ pages: [MenuPage], template: MenuTemplate, film: URL, filmAudio: AudioSource?) -> DiscMenu {
        let volume = template.musicVolume.isFinite ? min(max(template.musicVolume, 0), 1) : 1
        var sound: MenuSound?
        switch template.music {
        case .none:
            break
        case .file(let path, let start):
            sound = MenuSound(source: URL(fileURLWithPath: path), start: max(0, start), volume: volume)
        case .background:
            // A still has no sound of its own; neither has a silent film.
            if let clip = pages[0].motion, clip.source != film || filmAudio != .silence {
                sound = MenuSound(source: clip.source, start: clip.start, volume: volume,
                                  tracks: clip.source == film ? filmAudio : nil)
            }
        }
        let loops = pages[0].motion != nil || sound != nil
        return DiscMenu(pages: pages, loopSeconds: loops ? template.clampedLoopSeconds : MenuTemplate.stillLoopSeconds, sound: sound)
    }
}

/// The film's part of a menu: the picture behind it and one per tile.
struct MenuPictures: Sendable {
    enum Tile: Hashable, Sendable { case scene(Int), extra(Int) }

    var still: CGImage
    var tiles: [Tile: CGImage] = [:]
}

// MARK: - Art

/// The pixels of one page: its background and the three states of each button.
struct MenuArt {
    enum ButtonState: CaseIterable { case normal, selected, activated }

    static let underlineThickness: CGFloat = 8
    private static let ringWidth: CGFloat = 8
    private static let corner: CGFloat = 4

    /// How far Poster's selected label steps right, for its type size.
    static func dashShift(_ size: CGFloat) -> CGFloat { (size * 1.7).rounded() }

    let plan: MenuPlan
    let page: PlannedPage
    let pictures: MenuPictures
    /// The picture is a clip, so it can't take the shape of its first frame.
    let moves: Bool
    let scale: CGFloat

    private var style: MenuStyle { plan.style }
    private var isMain: Bool { page.kind == .main }
    private var frame: CGRect { MenuGeometry.frame }

    // MARK: Layers

    func background() -> CGImage {
        let c = MenuCanvas(width: 1920, height: 1080, opaque: true, scale: scale, deep: scale == 1)
        drawPicture(c)
        drawOverlay(c)
        return c.makeImage()
    }

    /// Everything that goes over the picture, on a transparent frame.
    func overlay() -> CGImage {
        let c = canvas(opaque: false)
        drawOverlay(c)
        return c.makeImage()
    }

    /// The same page as `background()`, put together the way the disc's
    /// clip is: overlay over picture.
    func firstFrame(under overlay: CGImage) -> CGImage {
        let c = canvas(opaque: true)
        drawPicture(c)
        c.draw(overlay, in: frame, fit: .fill)
        return c.makeImage()
    }

    var treatment: MenuMotion.Treatment { style.preset == .typographic ? .tinted(tint) : .colour }

    private func canvas(opaque: Bool) -> MenuCanvas {
        MenuCanvas(width: 1920, height: 1080, opaque: opaque, scale: scale)
    }

    // MARK: Picture

    private var tint: MenuColor { MenuColor(hex: isPaper ? 0xCFC4B6 : 0x5A4A3F) }
    /// Dark text on a light page.
    private var isPaper: Bool { style.veil.luminance > 0.5 }

    /// A one-sheet keeps its own proportions; anything else is cropped to
    /// the usual two by three.
    private var pictureRect: CGRect {
        let still = pictures.still, rect = page.picture
        let shape = CGFloat(still.width) / CGFloat(max(1, still.height))
        guard style.preset == .poster, isMain, !moves, shape < 0.85 else { return rect }
        let width = (rect.height * min(max(shape, 0.6), 0.76) / 2).rounded() * 2
        return CGRect(x: rect.maxX - width, y: rect.minY, width: width, height: rect.height)
    }

    private func drawPicture(_ c: MenuCanvas) {
        c.fill(frame, style.ground)
        guard isMain else { return }
        if style.preset == .typographic {
            c.fill(page.picture, tint)
            c.draw(pictures.still, in: page.picture, fit: .fill, blend: .luminosity)
        } else {
            c.draw(pictures.still, in: pictureRect, fit: .fill)
        }
    }

    // MARK: Overlay

    private func drawOverlay(_ c: MenuCanvas) {
        if isMain { drawScrims(c) } else { drawTileGround(c) }

        // At full shade the scrims carry the text and this only firms up its
        // edges; as they fade out it takes over.
        drawHalo(c, strength: 0.3 + 0.6 * (1 - min(style.shade, 1)))
        for d in page.decor {
            c.fill(d.rect, d.role == .accentBar ? style.accent : style.text.with(alpha: 0.25))
        }
        if let art = page.art { c.draw(art.image, in: art.rect, fit: .fit) }
        for t in page.texts {
            let color: MenuColor
            switch t.role {
            case .title, .header: color = style.text
            case .subtitle: color = style.subtitleColor
            case .indicator: color = style.text.with(alpha: 0.7)
            }
            c.draw(t.block, atX: t.drawX, baseline: t.baseline, align: t.align, width: t.width, color: color)
        }
        // Thumbnails live in the background so they keep full colour.
        for b in page.buttons {
            guard let thumb = b.content.thumb else { continue }
            c.fillRounded(thumb, radius: Self.corner, MenuColor(hex: 0x15151A))
            let image: CGImage?
            switch b.content {
            case .scene(let n, _, _, _): image = pictures.tiles[.scene(n)]
            case .extra(let n, _, _, _): image = pictures.tiles[.extra(n)]
            case .text: image = nil
            }
            if let image { c.draw(image, in: thumb, fit: .fill, cornerRadius: Self.corner) }
        }
    }

    private func veil(_ alpha: Double) -> MenuColor { style.veil.with(alpha: min(1, alpha * style.shade)) }

    /// Fades that start and stop gently: a straight ramp shows its ends.
    private func eased(_ alpha: Double) -> [(CGFloat, MenuColor)] {
        (0...8).map { i in
            let t = Double(i) / 8
            return (CGFloat(t), veil(alpha * (1 - t * t * (3 - 2 * t))))
        }
    }

    private func drawScrims(_ c: MenuCanvas) {
        let picture = pictureRect
        switch style.preset {
        case .fullFrame:
            c.fill(frame, veil(0.06))
            c.linearGradient(in: frame, from: CGPoint(x: 0, y: 1120), to: CGPoint(x: 0, y: 300), stops: eased(0.86))
            c.linearGradient(in: frame, from: .zero, to: CGPoint(x: 1240, y: 0), stops: eased(0.42))
        case .titleCard:
            c.outside(picture) { c.fill(frame, style.ground) }
            c.fill(picture, veil(0.26))
            pool(c, around: page.bounds(of: .title) ?? .null, alpha: 0.5, clip: picture)
        case .typographic:
            c.fill(CGRect(x: 0, y: 0, width: picture.minX, height: 1080), style.ground)
            c.fill(picture, veil(0.34))
            let fade = (0...8).map { i -> (CGFloat, MenuColor) in
                let t = Double(i) / 8
                return (CGFloat(t), style.ground.with(alpha: 1 - t * t * (3 - 2 * t)))
            }
            c.linearGradient(in: picture, from: CGPoint(x: picture.minX, y: 0), to: CGPoint(x: 1380, y: 0), stops: fade)
        case .marquee:
            c.fill(frame, veil(0.14))
            c.linearGradient(in: frame, from: CGPoint(x: 0, y: 1080), to: CGPoint(x: 0, y: 200), stops: eased(0.8))
            pool(c, around: page.bounds(of: .title) ?? .null, alpha: 0.4, clip: frame)
        case .sidebar:
            if let panel = page.panel { c.fill(panel, veil(0.94)) }
        case .poster:
            c.outside(picture) {
                c.draw(backdrop(0.6 * min(style.shade, 1) + 0.24 * max(0, style.shade - 1)), in: frame, fit: .fill)
                // The sheet stands a little off the wall behind it.
                c.ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 60 * scale,
                                color: MenuColor.black.with(alpha: 0.6).cgColor)
                c.fill(picture, .black)
            }
        }
        // A group dragged away from the style's own scrim takes some along,
        // more of it the further it goes.
        let p = plan.placement
        for (group, dx, dy) in [(MenuGroup.title, p.titleX, p.titleY), (.buttons, p.buttonsX, p.buttonsY)] {
            guard let bounds = page.bounds(of: group) else { continue }
            pool(c, around: bounds, alpha: 0.5 * min(1, hypot(dx, dy) / 300), clip: frame)
        }
    }

    /// A soft pool of shade a good deal larger than `rect`.
    private func pool(_ c: MenuCanvas, around rect: CGRect, alpha: Double, clip: CGRect) {
        guard !rect.isNull, alpha > 0 else { return }
        let rx = rect.width * 0.6 + 260, ry = rect.height * 0.6 + 190
        c.radialGradient(center: CGPoint(x: rect.midX, y: rect.midY), radius: rx, scaleY: ry / rx, stops: eased(alpha), clip: clip)
    }

    /// Behind the tiles, where the picture is only atmosphere. The shade
    /// doesn't go below what small labels need.
    private func drawTileGround(_ c: MenuCanvas) {
        let shade = max(style.shade, 0.75)
        switch style.preset {
        case .titleCard, .typographic:
            break   // their own flat page
        case .fullFrame, .marquee, .poster:
            c.draw(backdrop(min(1, 0.74 * shade)), in: frame, fit: .fill)
        case .sidebar:
            c.draw(backdrop(min(1, 0.7 * shade)), in: frame, fit: .fill)
            if let panel = page.panel { c.fill(panel, style.veil.with(alpha: 0.9)) }
        }
    }

    private struct BackdropKey: Hashable {
        var still: ObjectIdentifier
        var width: Int
        var veil: [Double]
        var amount: Double
    }

    private func backdrop(_ amount: Double) -> CGImage {
        let still = pictures.still, veil = style.veil
        let width = Int((1920 * scale).rounded()), height = Int((1080 * scale).rounded())
        // The entry keeps the still, so its identity stays its own.
        return MenuImageCache.shared.value(BackdropKey(still: ObjectIdentifier(still), width: width,
                                                       veil: [veil.r, veil.g, veil.b], amount: amount)) {
            (MenuImageOps.backdrop(still, width: width, height: height, veil: veil, amount: min(1, amount)), still)
        }.0
    }

    /// A soft dark edge around all the words, so they hold up over a bright
    /// sky without a box behind them. The buttons' share is drawn here too:
    /// in their own images it would eat the disc's 255 colours and band.
    private func drawHalo(_ c: MenuCanvas, strength: Double) {
        if style.selection == .dash, let list = page.bounds(of: .buttons) {
            // Even under all of the list, then gone gently.
            c.radialGradient(center: CGPoint(x: list.minX + 160, y: list.midY), radius: 620, scaleY: (list.height * 0.6 + 160) / 620,
                             stops: [(0, style.veil.with(alpha: 0.6 * strength))] + (0...8).map { i in
                                 let t = Double(i) / 8
                                 return (CGFloat(0.4 + 0.6 * t), style.veil.with(alpha: 0.6 * strength * (1 - t * t * (3 - 2 * t))))
                             }, clip: frame)
        }
        for (size, radius, alpha) in [(CGFloat(0.25), 9, strength), (0.5, 4, strength * 0.8)] {
            let mask = MenuCanvas(width: 1920, height: 1080, opaque: false, scale: size)
            if let art = page.art, !isDark(art.image) { mask.draw(art.image, in: art.rect, fit: .fit) }
            for t in page.texts {
                mask.draw(t.block, atX: t.drawX, baseline: t.baseline, align: t.align, width: t.width, color: style.veil)
            }
            // Poster's labels move when they're selected, so theirs is a pool
            // under the whole list.
            for b in page.buttons where style.selection != .dash {
                for label in b.labels {
                    mask.draw(label.block, atX: b.rect.minX + label.x, baseline: b.rect.minY + label.baseline, color: style.veil)
                }
            }
            mask.ctx.setBlendMode(.sourceIn)
            mask.fill(frame, style.veil)
            MenuImageOps.soften(mask, radius: radius)
            // Twice, so the middle is dense and the edge still soft.
            let image = mask.makeImage()
            c.draw(image, in: frame, fit: .fill, alpha: alpha)
            c.draw(image, in: frame, fit: .fill, alpha: alpha)
        }
    }

    /// Dark lettering would only be smudged by a dark halo.
    private func isDark(_ image: CGImage) -> Bool {
        MenuImageCache.shared.value(ObjectIdentifier(image)) {
            let c = MenuCanvas(width: 32, height: 32, opaque: false)
            c.draw(image, in: c.bounds, fit: .fit)
            let p = MenuImageIO.straightRGBA(c.makeImage())
            var light = 0.0, weight = 0.0
            for i in stride(from: 0, to: p.count, by: 4) {
                let a = Double(p[i + 3])
                light += a * MenuColor(Double(p[i]) / 255, Double(p[i + 1]) / 255, Double(p[i + 2]) / 255).luminance
                weight += a
            }
            return (weight > 0 && light / weight < 0.12, image)
        }.0
    }

    // MARK: Buttons

    func button(_ b: PlannedButton, _ state: ButtonState) -> CGImage {
        let c = MenuCanvas(width: Int(b.rect.width), height: Int(b.rect.height), opaque: false, scale: scale)
        if let thumb = b.content.thumb {
            drawTile(c, b, thumb: thumb.offsetBy(dx: -b.rect.minX, dy: -b.rect.minY), state)
        } else {
            drawTextButton(c, b, state)
        }
        return c.makeImage()
    }

    private func drawTextButton(_ c: MenuCanvas, _ b: PlannedButton, _ state: ButtonState) {
        guard let label = b.labels.first else { return }
        let rect = c.bounds, h = rect.height, size = label.block.fontSize
        let middle = label.baseline - label.block.capHeight / 2
        var color = state == .normal ? style.text.with(alpha: style.dimAlpha) : state == .selected ? style.text : style.accent
        var x = label.x
        let mark = state == .activated ? style.text : style.accent

        switch style.selection {
        case _ where state == .normal:
            break
        case .underline:
            c.fill(CGRect(x: 0, y: h - Self.underlineThickness, width: rect.width, height: Self.underlineThickness), mark)
        case .capsule:
            c.fillRounded(rect, radius: h / 2, (state == .selected ? style.text : style.accent).with(alpha: state == .selected ? 0.2 : 0.4))
            c.strokeRounded(rect, radius: h / 2, width: 5, state == .selected ? style.text : style.accent)
        case .marker:
            let side = (size * (state == .activated ? 0.62 : 0.5)).rounded()
            c.fill(CGRect(x: 0, y: (middle - side / 2).rounded(), width: side, height: side), style.accent)
        case .plate:
            c.fillRounded(rect, radius: 6, mark)
            color = mark.ink
        case .row:
            c.fill(rect, state == .activated ? style.accent : style.text)
            c.fill(CGRect(x: 0, y: 0, width: 10, height: h), mark)
            color = (state == .activated ? style.accent : style.text).ink
        case .dash:
            c.fill(CGRect(x: 0, y: (middle - 3).rounded(), width: (size * 1.25).rounded(), height: 6), mark)
            x += Self.dashShift(size)
        }
        c.draw(label.block, atX: x, baseline: label.baseline, color: color)
    }

    private func drawTile(_ c: MenuCanvas, _ b: PlannedButton, thumb: CGRect, _ state: ButtonState) {
        let dim = style.dimAlpha
        var name = style.text.with(alpha: dim), time = style.text.with(alpha: dim * 0.8)
        let mark = state == .activated ? style.text : style.accent
        switch (state, style.selection) {
        case (.normal, _):
            c.fillRounded(thumb, radius: Self.corner, MenuColor.black.with(alpha: 0.4))
        case (_, .plate), (_, .row):
            // The whole card lights up, picture excepted.
            let fill = style.selection == .plate ? mark : state == .activated ? style.accent : style.text
            c.outside(thumb) { c.fillRounded(c.bounds, radius: 6, fill) }
            name = fill.ink
            time = fill.ink
        default:
            c.ring(around: thumb, gap: 4, width: Self.ringWidth, radius: Self.corner, mark)
            name = state == .activated ? style.accent : style.text
            time = name
        }
        if state == .activated { c.fillRounded(thumb, radius: Self.corner, style.accent.with(alpha: 0.27)) }
        for label in b.labels {
            c.draw(label.block, atX: label.x, baseline: label.baseline, color: label.role == .name ? name : time)
        }
    }
}
