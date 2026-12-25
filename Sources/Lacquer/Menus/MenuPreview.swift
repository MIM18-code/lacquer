import CoreGraphics
import Foundation

/// What a TV shows: the page background with every button's normal image
/// and the chosen one in its selected (or activated) state.
enum MenuPreview {
    enum Highlight { case none, selected(Int), activated(Int) }

    /// Works for pages of any size: rects are in frame pixels either way.
    static func composite(_ page: MenuPage, highlight: Highlight, showSafeAreas: Bool = false) -> CGImage {
        let c = MenuCanvas(width: 1920, height: 1080, opaque: true, scale: CGFloat(page.background.width) / 1920)
        c.draw(page.background, in: MenuGeometry.frame, fit: .fill)
        for (i, b) in page.buttons.enumerated() {
            var image = b.normal
            switch highlight {
            case .selected(let k) where k == i: image = b.selected
            case .activated(let k) where k == i: image = b.activated
            default: break
            }
            c.draw(image, in: b.rect, fit: .fill)
        }
        if showSafeAreas {
            c.ctx.setLineWidth(2)
            c.ctx.setLineDash(phase: 0, lengths: [10, 8])
            c.ctx.setStrokeColor(MenuColor(1, 0.3, 0.3, 0.9).cgColor)
            c.ctx.stroke(MenuGeometry.titleSafe)
            c.ctx.setStrokeColor(MenuColor(1, 0.85, 0.2, 0.9).cgColor)
            c.ctx.stroke(MenuGeometry.actionSafe)
        }
        return c.makeImage()
    }

    /// The main page with its first button selected, `width` pixels wide,
    /// from a still you already have.
    static func thumbnail(template: MenuTemplate, content: MenuContent, still: CGImage, width: Int = 480) -> CGImage {
        let plan = MenuPlanner.plan(template: template, content: content)
        let page = MenuRenderer.composePage(plan: plan, index: 0, pictures: MenuPictures(still: still), width: width)
        return composite(page, highlight: .selected(page.defaultButton))
    }
}
