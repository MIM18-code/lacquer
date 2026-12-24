import CoreGraphics
import Foundation
import SwiftUI

// Drawing menu pages for the screen: the big preview, the filmstrip, the
// style tiles and the disc list all come through here, off the main thread.

/// Everything a disc's menu is drawn from.
struct MenuInputs: Equatable, Sendable {
    var film: URL
    var duration: Double
    /// The film's PQ/HLG transfer when its stills need tonemapping.
    var hdrTransfer: String?
    var deinterlace = false
    var template: MenuTemplate
    var content: MenuContent

    /// One page of it, without whatever that page doesn't show, so a change
    /// to the music doesn't redraw anything and typing a title only redraws
    /// the main page.
    func page(_ index: Int) -> MenuPageKey {
        var inputs = self
        let plain = MenuTemplate()
        inputs.template.music = plain.music
        inputs.template.musicVolume = plain.musicVolume
        inputs.template.loopSeconds = plain.loopSeconds
        if index == 0 {
            inputs.template.scenePages = plain.scenePages
            inputs.template.sceneNames = []
            // The main page only asks whether there are scenes to pick from.
            inputs.content.chapters = content.chapters.count >= 2 ? [DiscChapter(time: 0), DiscChapter(time: 1)] : []
        } else {
            inputs.template.title = ""
            inputs.template.subtitle = ""
            inputs.template.placement = plain.placement
            inputs.template.look.titleArt = nil
        }
        return MenuPageKey(inputs: inputs, page: index)
    }

    func with(_ template: MenuTemplate) -> MenuInputs {
        var copy = self
        copy.template = template
        return copy
    }
}

extension MenuInputs {
    @MainActor
    init(job: EncodeJob, template: MenuTemplate, coordinator: EncodeCoordinator) {
        let info = job.mediaInfo
        self.init(film: job.inputURL, duration: info.pictureDuration,
                  hdrTransfer: info.isHDR && coordinator.capabilities.canTonemapHDR ? info.colorTransfer : nil,
                  deinterlace: info.sourceIsInterlaced, template: template, content: coordinator.menuContent(for: job))
    }
}

/// What one drawn page depends on. Equal keys draw the same picture.
struct MenuPageKey: Equatable, Sendable {
    var inputs: MenuInputs
    var page: Int
}

/// A file the menu uses, listed when it isn't where it was.
struct MenuFile: Equatable, Identifiable, Sendable {
    enum Use: Sendable { case film, background, titleArt, music }
    var use: Use
    var path: String

    var id: String { "\(use)" }
    var name: String { (path as NSString).lastPathComponent }

    /// Every file a menu needs, there or not.
    static func used(in template: MenuTemplate, film: URL) -> [MenuFile] {
        var used = [MenuFile(use: .film, path: film.path)]
        switch template.background {
        case .imageFile(let path), .videoFile(let path, _): used.append(MenuFile(use: .background, path: path))
        case .filmFrame, .filmClip: break
        }
        if let art = template.look.titleArt { used.append(MenuFile(use: .titleArt, path: art)) }
        if case .file(let path, _) = template.music { used.append(MenuFile(use: .music, path: path)) }
        return used
    }
}

struct DrawnPage: Sendable {
    var key: MenuPageKey
    var page: MenuPage
    var plan: MenuPlan
    /// The background couldn't be used, so a film frame stands in for it.
    var backgroundProblem: String?
}

enum MenuDrawing {
    /// Renderers keep the frames they've read, so films that need the same
    /// treatment share one.
    private static let renderers = Renderers()

    private final class Renderers: @unchecked Sendable {
        private var byKey: [String: MenuRenderer] = [:]
        private let lock = NSLock()

        func renderer(ffmpeg: URL, hdrTransfer: String?, deinterlace: Bool) -> MenuRenderer {
            lock.lock(); defer { lock.unlock() }
            let key = "\(ffmpeg.path)|\(hdrTransfer ?? "")|\(deinterlace)"
            if let known = byKey[key] { return known }
            let new = MenuRenderer(ffmpeg: ffmpeg, hdrTransfer: hdrTransfer, deinterlace: deinterlace)
            byKey[key] = new
            return new
        }
    }

    static func renderer(for inputs: MenuInputs, ffmpeg: URL) -> MenuRenderer {
        renderers.renderer(ffmpeg: ffmpeg, hdrTransfer: inputs.hdrTransfer, deinterlace: inputs.deinterlace)
    }

    /// Draws one page. A background or title picture that can't be opened
    /// is stood in for, so the rest of the page can still be worked on.
    static func draw(_ key: MenuPageKey, ffmpeg: URL, width: Int = 1920) async throws -> DrawnPage {
        let inputs = key.inputs
        let renderer = renderer(for: inputs, ffmpeg: ffmpeg)
        var template = inputs.template
        let missing = MenuFile.used(in: template, film: inputs.film)
            .filter { $0.use != .film && !FileManager.default.fileExists(atPath: $0.path) }.map(\.use)
        if missing.contains(.titleArt) { template.look.titleArt = nil }
        let stand = MenuBackground.filmFrame(seconds: (inputs.duration * 0.25).rounded())
        if missing.contains(.background) { template.background = stand }

        func render(_ template: MenuTemplate) async throws -> DrawnPage {
            DrawnPage(key: key,
                      page: try await renderer.renderPage(key.page, template: template, film: inputs.film, content: inputs.content, width: width),
                      plan: MenuPlanner.plan(template: template, content: inputs.content))
        }
        do {
            return try await render(template)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard case .filmFrame = template.background else {
                template.background = stand
                var page = try await render(template)
                page.backgroundProblem = error.localizedDescription
                return page
            }
            throw error
        }
    }

    /// The page as a TV shows it, buttons included, at a smaller size.
    static func picture(of page: MenuPage, width: Int) -> CGImage {
        let full = MenuPreview.composite(page, highlight: page.buttons.isEmpty ? .none : .selected(page.defaultButton))
        let c = MenuCanvas(width: width, height: width * 9 / 16, opaque: true)
        c.draw(full, in: c.bounds, fit: .fill)
        return c.makeImage()
    }
}

// MARK: - Small pages

/// Small pictures of menu pages, kept so lists and filmstrips scroll
/// without drawing anything twice.
@MainActor
final class MenuThumbnails {
    static let shared = MenuThumbnails()

    static let width = 384
    private var kept: [(key: MenuPageKey, image: CGImage)] = []
    private let capacity = 160
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// Pages drawn at once, leaving room for the big preview and an encode.
    private let limit = 2

    func cached(_ key: MenuPageKey) -> CGImage? {
        guard let i = kept.lastIndex(where: { $0.key == key }) else { return nil }
        // Newest last, so the ones in use outlive the rest.
        let hit = kept.remove(at: i)
        kept.append(hit)
        return hit.image
    }

    func store(_ image: CGImage, for key: MenuPageKey) {
        kept.removeAll { $0.key == key }
        kept.append((key, image))
        if kept.count > capacity { kept.removeFirst(kept.count - capacity) }
    }

    /// nil when the page can't be drawn, or nobody wants it any more.
    func image(_ key: MenuPageKey, ffmpeg: URL) async -> CGImage? {
        if let hit = cached(key) { return hit }
        if running < limit { running += 1 } else { await withCheckedContinuation { waiting.append($0) } }
        defer { if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() } }
        guard !Task.isCancelled else { return nil }
        if let hit = cached(key) { return hit }
        let width = Self.width
        let drawing = Task.detached(priority: .utility) {
            MenuDrawing.picture(of: try await MenuDrawing.draw(key, ffmpeg: ffmpeg, width: 960).page, width: width)
        }
        let image = try? await withTaskCancellationHandler { try await drawing.value } onCancel: { drawing.cancel() }
        if let image { store(image, for: key) }
        return image
    }
}

/// A menu page as a small 16:9 picture that fills its width. Keeps showing
/// the last one until the next is ready.
struct MenuThumb: View {
    let key: MenuPageKey
    var cornerRadius: CGFloat = 5
    /// Seconds to let a change settle before drawing it again.
    var settle: Double = 0.25

    @EnvironmentObject private var coordinator: EncodeCoordinator
    @State private var image: CGImage?

    init(_ inputs: MenuInputs, page: Int = 0, cornerRadius: CGFloat = 5, settle: Double = 0.25) {
        key = inputs.page(page)
        self.cornerRadius = cornerRadius
        self.settle = settle
    }

    var body: some View {
        Color.black
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .overlay {
                if let image = MenuThumbnails.shared.cached(key) ?? image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
            )
            .task(id: key) {
                guard let ffmpeg = coordinator.tools?.ffmpeg else { return }
                if image != nil, MenuThumbnails.shared.cached(key) == nil {
                    do { try await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000)) } catch { return }
                }
                if let new = await MenuThumbnails.shared.image(key, ffmpeg: ffmpeg) { image = new }
            }
            .accessibilityHidden(true)
    }
}
