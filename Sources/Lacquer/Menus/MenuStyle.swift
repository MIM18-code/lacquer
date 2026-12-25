import AppKit
import CoreGraphics
import Foundation

/// The 1920×1080 frame and the TV safe areas inside it. Titles and
/// buttons stay in title-safe (10% in on every side); nothing important
/// goes outside action-safe (5%).
enum MenuGeometry {
    static let size = CGSize(width: 1920, height: 1080)
    static let frame = CGRect(origin: .zero, size: size)
    static let actionSafe = CGRect(x: 96, y: 54, width: 1728, height: 972)
    static let titleSafe = CGRect(x: 192, y: 108, width: 1536, height: 864)
}

/// How a menu looks: a preset with the filmmaker's fonts and colours on
/// top. `MenuPlanner` reads it to place things and `MenuArt` to draw them;
/// the art that belongs to one preset (scrims, the letterbox band, the
/// panel) lives in `MenuArt`.
struct MenuStyle: Sendable {
    /// How the focused button reads from the couch. Each changes shape as
    /// well as brightness, so nobody has to tell two colours apart.
    enum Selection: Sendable {
        /// Full-strength text over a thick bar.
        case underline
        /// Outlined, softly filled capsule around the text.
        case capsule
        /// Accent square before the text.
        case marker
        /// Solid block of the accent with the text knocked out.
        case plate
        /// Solid light row as wide as the column.
        case row
        /// The text steps right behind a long dash.
        case dash
    }

    enum MainLayout: Sendable {
        case lowerLeftRow
        case centredCard
        case leftColumn
        case centredRow
        case panelColumn
        case besidePoster
    }

    enum SubtitleInk: Sendable { case text, accent }

    let preset: MenuStylePreset
    let selection: Selection
    let mainLayout: MainLayout

    /// Strong text and the accent used for selection.
    var text: MenuColor
    var accent: MenuColor
    /// Page colour where the preset has a flat one.
    var ground: MenuColor
    /// What the style darkens the picture with. Turns to paper under dark
    /// text, which black would swallow.
    var veil = MenuColor.black
    /// How strongly: 0 not at all, 1 as the style has it, 1.5 the most.
    var shade = 1.0
    /// Opacity of unselected text.
    var dimAlpha = 0.68

    var titleFont: MenuFont
    var titleTracking: CGFloat = 0
    var titleUppercase = false
    var titleLineHeight: CGFloat = 1.04
    var subtitleFont: MenuFont
    var subtitleTracking: CGFloat = 0
    var subtitleUppercase = false
    var subtitleInk = SubtitleInk.text
    var buttonFont: MenuFont
    var buttonTracking: CGFloat = 0
    var buttonUppercase = false
    /// Name and time under each thumbnail.
    var labelFont: MenuFont
    var labelTracking: CGFloat = 0
    var headerFont: MenuFont
    var headerTracking: CGFloat = 0
    var headerUppercase = false

    var subtitleColor: MenuColor { subtitleInk == .accent ? accent.legible(on: veil, contrast: 4.5) : text.with(alpha: 0.86) }

    // MARK: Looks

    /// The preset with the template's fonts, colours and shade.
    static func style(for template: MenuTemplate) -> MenuStyle {
        var s = style(for: template.style)
        let look = template.look
        if let hex = look.text {
            s.text = MenuColor(hex: hex)
            if s.text.luminance < 0.18 {
                s.veil = MenuColor(hex: 0xF3EFE7)
                s.ground = s.veil
            }
        }
        // Flat pages are checked against their own colour, the others
        // against the veil that sits between the mark and the picture.
        s.accent = (look.accent.map { MenuColor(hex: $0) } ?? s.accent).legible(on: s.veil)
        if let shade = look.shade.finite { s.shade = shade.clamped(to: MenuLook.shadeRange) }
        if let scale = look.titleScale.finite {
            s.titleFont.size = (s.titleFont.size * scale.clamped(to: MenuLook.titleScaleRange)).rounded()
        }
        func use(_ family: String?, _ weight: NSFont.Weight, for font: inout MenuFont) {
            guard let family, !family.isEmpty else { return }
            font.fallback = font.face
            font.face = .family(family, weight)
        }
        use(look.titleFont, s.titleWeight, for: &s.titleFont)
        use(look.titleFont, s.titleWeight, for: &s.headerFont)
        use(look.bodyFont, .medium, for: &s.subtitleFont)
        use(look.bodyFont, .medium, for: &s.buttonFont)
        use(look.bodyFont, .medium, for: &s.labelFont)
        return s
    }

    /// The weight asked of another title font, near the preset's own.
    private var titleWeight: NSFont.Weight {
        switch preset {
        case .fullFrame, .titleCard, .poster: return .regular
        case .sidebar: return .medium
        case .typographic: return .bold
        case .marquee: return .heavy
        }
    }

    // MARK: Presets

    static func style(for preset: MenuStylePreset) -> MenuStyle {
        func font(_ name: String, _ size: CGFloat, japanese: String = "HiraginoSans-W6") -> MenuFont {
            MenuFont(face: .named(name), size: size, japanese: japanese)
        }
        func serif(_ size: CGFloat) -> MenuFont {
            MenuFont(face: .serif(.regular), size: size, japanese: "HiraMinProN-W6")
        }
        switch preset {
        case .fullFrame:
            return MenuStyle(
                preset: preset, selection: .underline, mainLayout: .lowerLeftRow,
                text: MenuColor(hex: 0xF5F1E8), accent: MenuColor(hex: 0xE6B45E), ground: MenuColor(hex: 0x0A0A0A),
                titleFont: serif(112), titleTracking: -0.5,
                subtitleFont: font("AvenirNext-Medium", 40), subtitleTracking: 1.5,
                buttonFont: font("AvenirNext-DemiBold", 44), buttonTracking: 0.5,
                labelFont: font("AvenirNext-DemiBold", 40),
                headerFont: serif(72))
        case .titleCard:
            return MenuStyle(
                preset: preset, selection: .capsule, mainLayout: .centredCard,
                text: MenuColor(hex: 0xF4F1EA), accent: MenuColor(hex: 0xD8C9A3), ground: MenuColor(hex: 0x050505),
                titleFont: font("Didot", 104, japanese: "HiraMinProN-W6"), titleTracking: 10,
                titleUppercase: true, titleLineHeight: 1.1,
                subtitleFont: font("GillSans", 40), subtitleTracking: 7, subtitleUppercase: true,
                buttonFont: font("GillSans", 42), buttonTracking: 5, buttonUppercase: true,
                labelFont: font("GillSans", 40), labelTracking: 1.5,
                headerFont: font("Didot", 64, japanese: "HiraMinProN-W6"), headerTracking: 12, headerUppercase: true)
        case .typographic:
            return MenuStyle(
                preset: preset, selection: .marker, mainLayout: .leftColumn,
                text: MenuColor(hex: 0xF5F5F5), accent: MenuColor(hex: 0xFF4B3A), ground: MenuColor(hex: 0x0B0B0D),
                titleFont: font("HelveticaNeue-Bold", 148, japanese: "HiraginoSans-W7"), titleTracking: -4,
                titleLineHeight: 0.96,
                subtitleFont: font("HelveticaNeue-Medium", 40), subtitleTracking: 0.5, subtitleInk: .accent,
                buttonFont: font("HelveticaNeue-Medium", 50),
                labelFont: font("HelveticaNeue-Medium", 40),
                headerFont: font("HelveticaNeue-Bold", 84, japanese: "HiraginoSans-W7"), headerTracking: -2)
        case .marquee:
            return MenuStyle(
                preset: preset, selection: .plate, mainLayout: .centredRow,
                text: MenuColor(hex: 0xFFFFFF), accent: MenuColor(hex: 0xFFDB2E), ground: MenuColor(hex: 0x0C0C10),
                dimAlpha: 0.9,
                titleFont: font("AvenirNextCondensed-Heavy", 232, japanese: "HiraginoSans-W8"), titleTracking: -2,
                titleUppercase: true, titleLineHeight: 0.84,
                subtitleFont: font("AvenirNextCondensed-DemiBold", 46), subtitleTracking: 3, subtitleUppercase: true,
                buttonFont: font("AvenirNextCondensed-Bold", 50), buttonTracking: 1.5, buttonUppercase: true,
                labelFont: font("AvenirNextCondensed-DemiBold", 42), labelTracking: 0.5,
                headerFont: font("AvenirNextCondensed-Heavy", 104, japanese: "HiraginoSans-W8"), headerUppercase: true)
        case .sidebar:
            return MenuStyle(
                preset: preset, selection: .row, mainLayout: .panelColumn,
                text: MenuColor(hex: 0xF2F4F5), accent: MenuColor(hex: 0x4FC3C8), ground: MenuColor(hex: 0x10161B),
                veil: MenuColor(hex: 0x10161B), dimAlpha: 0.8,
                titleFont: font("Futura-Medium", 80), titleTracking: -1, titleLineHeight: 1.02,
                subtitleFont: font("Futura-Medium", 40),
                buttonFont: font("Futura-Medium", 44),
                labelFont: font("Futura-Medium", 40),
                headerFont: font("Futura-Medium", 72), headerTracking: -1)
        case .poster:
            return MenuStyle(
                preset: preset, selection: .dash, mainLayout: .besidePoster,
                text: MenuColor(hex: 0xF7F3EC), accent: MenuColor(hex: 0xF0A07A), ground: MenuColor(hex: 0x0A0A0A),
                titleFont: font("Baskerville", 116, japanese: "HiraMinProN-W6"), titleTracking: -1, titleLineHeight: 0.98,
                subtitleFont: font("Baskerville-Italic", 46, japanese: "HiraMinProN-W6"),
                buttonFont: font("Baskerville-SemiBold", 50, japanese: "HiraMinProN-W6"),
                labelFont: font("Baskerville-SemiBold", 42, japanese: "HiraMinProN-W6"),
                headerFont: font("Baskerville", 84, japanese: "HiraMinProN-W6"), headerTracking: -0.5)
        }
    }
}

private extension Double {
    /// nil for the infinities and NaN a damaged file could hold.
    var finite: Double? { isFinite ? self : nil }

    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
