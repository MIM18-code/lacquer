import Accelerate
import AppKit
import CoreGraphics
import CoreImage
import CoreText

// Small drawing layer under the menu renderer: a top-left-origin bitmap
// canvas, CoreText typesetting, and the few image operations menus need.

/// sRGB colour with straight (non-premultiplied) alpha.
struct MenuColor: Equatable, Sendable {
    var r: Double, g: Double, b: Double, a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    /// 0xRRGGBB
    init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255, alpha)
    }

    func with(alpha: Double) -> MenuColor { MenuColor(r, g, b, alpha) }
    func scaled(alpha k: Double) -> MenuColor { MenuColor(r, g, b, a * k) }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    static let black = MenuColor(0, 0, 0)
    static let clear = MenuColor(0, 0, 0, 0)

    /// Relative luminance, 0 (black) to 1 (white), ignoring alpha.
    var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// 1 (the same) to 21 (black on white).
    func contrast(with other: MenuColor) -> Double {
        let a = luminance, b = other.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    func mixed(with other: MenuColor, _ k: Double) -> MenuColor {
        MenuColor(r + (other.r - r) * k, g + (other.g - g) * k, b + (other.b - b) * k, a)
    }

    /// This colour, made lighter or darker only as far as it takes to stand
    /// out from `background`: a navy accent on a black page would otherwise
    /// mark the selected button with nothing. It keeps its hue for as long
    /// as it can, so navy turns blue before it turns grey.
    func legible(on background: MenuColor, contrast wanted: Double = 3) -> MenuColor {
        guard contrast(with: background) < wanted else { return self }
        let peak = max(r, g, b)
        let onDark = background.luminance < 0.3
        let vivid = onDark && peak > 0.05 ? MenuColor(r / peak, g / peak, b / peak, a) : self
        let end = onDark ? MenuColor(1, 1, 1, a) : MenuColor(0, 0, 0, a)
        for step in 1...40 {
            let k = Double(step) / 20
            let tried = k <= 1 ? mixed(with: vivid, k) : vivid.mixed(with: end, k - 1)
            if tried.contrast(with: background) >= wanted { return tried }
        }
        return end
    }

    /// Black or white for text on a fill of this colour.
    var ink: MenuColor { luminance > 0.2 ? MenuColor(hex: 0x111111) : MenuColor(hex: 0xFFFFFF) }
}

enum MenuImageIO {
    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func load(_ url: URL, maxPixel: Int = 3840) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    /// Straight-alpha RGBA bytes, row-major, top row first.
    static func straightRGBA(_ image: CGImage) -> [UInt8] {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: srgb,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // Un-premultiply in place.
        bytes.withUnsafeMutableBufferPointer { p in
            var i = 0
            let n = p.count
            while i < n {
                let a = Int(p[i + 3])
                if a == 0 {
                    p[i] = 0; p[i + 1] = 0; p[i + 2] = 0
                } else if a < 255 {
                    for c in 0..<3 {
                        p[i + c] = UInt8(min(255, (Int(p[i + c]) * 255 + a / 2) / a))
                    }
                }
                i += 4
            }
        }
        return bytes
    }

    /// Builds a premultiplied RGBA image from straight-alpha bytes.
    static func image(width: Int, height: Int, straightRGBA bytes: [UInt8]) -> CGImage? {
        var premul = bytes
        premul.withUnsafeMutableBufferPointer { p in
            var i = 0
            let n = p.count
            while i < n {
                let a = Int(p[i + 3])
                if a < 255 {
                    for c in 0..<3 { p[i + c] = UInt8((Int(p[i + c]) * a + 127) / 255) }
                }
                i += 4
            }
        }
        let data = Data(premul) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: srgb,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// A bitmap you draw on with the origin at the top-left, y down.
/// `width` and `height` are in frame pixels: a `scale` under 1 makes a
/// smaller bitmap that is drawn on with the same coordinates. A `deep`
/// canvas works in 16 bits and dithers down at the end: large dark fades in
/// 8 bits show as bands on a TV. It is slower, so previews do without.
final class MenuCanvas {
    let width: Int
    let height: Int
    let ctx: CGContext
    private let deep: Bool

    /// `opaque` canvases have no alpha channel and start black.
    init(width frameWidth: Int, height frameHeight: Int, opaque: Bool, scale: CGFloat = 1, deep: Bool = false) {
        self.deep = deep
        width = frameWidth
        height = frameHeight
        let width = max(1, Int((CGFloat(frameWidth) * scale).rounded()))
        let height = max(1, Int((CGFloat(frameHeight) * scale).rounded()))
        var info = opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        if deep { info |= CGBitmapInfo.byteOrder16Little.rawValue }
        ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0,
                        space: MenuImageIO.srgb, bitmapInfo: info)!
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSmoothing(false)   // grey-scale AA only: no LCD fringes in video
        ctx.setShouldSmoothFonts(false)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setShouldSubpixelQuantizeFonts(false)
        if opaque {
            ctx.setFillColor(MenuColor.black.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / CGFloat(frameWidth), y: -CGFloat(height) / CGFloat(frameHeight))
    }

    func makeImage() -> CGImage { deep ? dithered() : ctx.makeImage()! }

    /// 16 bits to 8 with noise in place of rounding. Colours that are exact
    /// in 8 bits stay exactly flat.
    private func dithered() -> CGImage {
        let out = CGContext(data: nil, width: ctx.width, height: ctx.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: MenuImageIO.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        guard let source = ctx.data, let target = out.data else { return ctx.makeImage()! }
        var noise = MenuNoise()
        for y in 0..<ctx.height {
            let from = (source + y * ctx.bytesPerRow).assumingMemoryBound(to: UInt16.self)
            let to = (target + y * out.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in 0..<ctx.width {
                let n = noise.next() % 65535
                for c in 0..<3 { to[x * 4 + c] = UInt8((UInt32(from[x * 4 + c]) * 255 + n) / 65535) }
                to[x * 4 + 3] = 255
            }
        }
        return out.makeImage()!
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    // MARK: Shapes

    func fill(_ rect: CGRect, _ color: MenuColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(rect)
    }

    func fillRounded(_ rect: CGRect, radius: CGFloat, _ color: MenuColor) {
        ctx.setFillColor(color.cgColor)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
    }

    /// Stroke fully inside `rect`.
    func strokeRounded(_ rect: CGRect, radius: CGFloat, width: CGFloat, _ color: MenuColor) {
        let inner = rect.insetBy(dx: width / 2, dy: width / 2)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(width)
        ctx.addPath(CGPath(roundedRect: inner, cornerWidth: max(0, radius - width / 2),
                           cornerHeight: max(0, radius - width / 2), transform: nil))
        ctx.strokePath()
    }

    /// A ring around `inner`: the band between `inner` grown by `gap + width` and `inner` grown by `gap`.
    func ring(around inner: CGRect, gap: CGFloat, width: CGFloat, radius: CGFloat, _ color: MenuColor) {
        let outer = inner.insetBy(dx: -(gap + width), dy: -(gap + width))
        strokeRounded(outer, radius: radius + gap + width, width: width, color)
    }

    func linearGradient(in rect: CGRect, from: CGPoint, to: CGPoint, stops: [(CGFloat, MenuColor)]) {
        let space = MenuImageIO.srgb
        let colors = stops.map { $0.1.cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let g = CGGradient(colorsSpace: space, colors: colors, locations: locations) else { return }
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    func radialGradient(center: CGPoint, radius: CGFloat, scaleY: CGFloat = 1, stops: [(CGFloat, MenuColor)], clip: CGRect) {
        let colors = stops.map { $0.1.cgColor } as CFArray
        let locations = stops.map { $0.0 }
        guard let g = CGGradient(colorsSpace: MenuImageIO.srgb, colors: colors, locations: locations) else { return }
        ctx.saveGState()
        ctx.clip(to: clip)
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1, y: scaleY)
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius,
                               options: [.drawsAfterEndLocation])
        ctx.restoreGState()
    }

    // MARK: Images

    enum Fit { case fill, fit }

    func draw(_ image: CGImage, in rect: CGRect, fit: Fit, alpha: CGFloat = 1, blend: CGBlendMode = .normal,
              cornerRadius: CGFloat = 0) {
        let iw = CGFloat(image.width), ih = CGFloat(image.height)
        guard iw > 0, ih > 0 else { return }
        let scale = fit == .fill ? max(rect.width / iw, rect.height / ih) : min(rect.width / iw, rect.height / ih)
        let dw = iw * scale, dh = ih * scale
        let dest = CGRect(x: rect.midX - dw / 2, y: rect.midY - dh / 2, width: dw, height: dh)
        ctx.saveGState()
        if cornerRadius > 0 {
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.clip()
        } else {
            ctx.clip(to: rect)
        }
        ctx.setAlpha(alpha)
        ctx.setBlendMode(blend)
        // Flip so the image isn't upside down in our y-down space.
        ctx.translateBy(x: dest.minX, y: dest.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        ctx.restoreGState()
    }

    /// Runs `body` with drawing kept out of `hole`.
    func outside(_ hole: CGRect, _ body: () -> Void) {
        ctx.saveGState()
        ctx.addRect(bounds)
        ctx.addRect(hole)
        ctx.clip(using: .evenOdd)
        body()
        ctx.restoreGState()
    }

    // MARK: Text

    /// Draws a typeset block with its first line's baseline at `baseline`.
    /// `align` is applied per line against `blockWidth` (the block's own
    /// width when nil).
    func draw(_ text: TypeBlock, atX x: CGFloat, baseline: CGFloat, align: TypeBlock.Align = .left,
              width blockWidth: CGFloat? = nil, color: MenuColor) {
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let w = blockWidth ?? text.width
        for (i, line) in text.lines.enumerated() {
            let dx: CGFloat
            switch align {
            case .left: dx = 0
            case .center: dx = (w - line.width) / 2
            case .right: dx = w - line.width
            }
            ctx.textPosition = CGPoint(x: x + dx, y: baseline + CGFloat(i) * text.pitch)
            CTLineDraw(line.line, ctx)
        }
        ctx.restoreGState()
    }
}

// MARK: - Typesetting

struct MenuFont: Sendable {
    enum Face: Hashable, Sendable {
        case named(String)
        /// System serif (New York).
        case serif(NSFont.Weight)
        case system(NSFont.Weight)
        /// An installed family, at the weight nearest to this.
        case family(String, NSFont.Weight)
    }

    var face: Face
    var size: CGFloat
    /// The style's own face, for when the filmmaker's choice isn't
    /// installed or can't write the text.
    var fallback: Face?
    /// Writes the text when neither can and it has Japanese in it. Covers
    /// Latin too, so a mixed title keeps one voice.
    var japanese = "HiraginoSans-W6"

    func ctFont(for text: String = "") -> CTFont {
        Self.make(resolved(for: text).face, size) ?? NSFont.systemFont(ofSize: size, weight: .medium) as CTFont
    }

    /// This font with its face settled for `text`: the first that can write
    /// all of it, or else the first installed, and Core Text borrows what is
    /// missing glyph by glyph. Labels that sit together are resolved
    /// together, so a missing "é" doesn't change just one of them.
    func resolved(for text: String) -> MenuFont {
        var candidates = [face, fallback].compactMap { $0 }
        if Self.isJapanese(text) { candidates.append(.named(japanese)) }
        let installed = candidates.compactMap { face in Self.make(face, size).map { (face, $0) } }
        let best = installed.first { Self.covers($0.1, text) } ?? installed.first
        return MenuFont(face: best?.0 ?? .system(.medium), size: size, fallback: nil, japanese: japanese)
    }

    func sized(_ size: CGFloat) -> MenuFont {
        var f = self
        f.size = size
        return f
    }

    /// nil when it isn't installed.
    private static func make(_ face: Face, _ size: CGFloat) -> CTFont? {
        switch face {
        case .named(let name):
            return NSFont(name: name, size: size).map { $0 as CTFont }
        case .serif(let weight):
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            if let d = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: d, size: size) { return f as CTFont }
            return (NSFont(name: "Georgia", size: size) ?? base) as CTFont
        case .system(let weight):
            return NSFont.systemFont(ofSize: size, weight: weight) as CTFont
        case .family(let name, let weight):
            let wanted: [CFString: Any] = [
                kCTFontFamilyNameAttribute: name,
                kCTFontTraitsAttribute: [kCTFontWeightTrait: weight.rawValue]
            ]
            return CTFontDescriptorCreateMatchingFontDescriptor(
                CTFontDescriptorCreateWithAttributes(wanted as CFDictionary),
                Set([kCTFontFamilyNameAttribute]) as CFSet
            ).map { CTFontCreateWithFontDescriptor($0, size, nil) }
        }
    }

    /// Letters and digits only: nobody sees a borrowed "·" or "…".
    private static func covers(_ font: CTFont, _ text: String) -> Bool {
        let units = Array(String(String.UnicodeScalarView(
            text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })).utf16)
        guard !units.isEmpty else { return true }
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count)
    }

    private static func isJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || $0.properties.isIdeographic }
    }
}

struct TypeLine {
    let line: CTLine
    let width: CGFloat
}

/// Laid-out text: wrapped lines plus metrics, ready to measure and draw.
///
/// Its height is what the eye sees, from the top of the capitals (or a
/// taller accent) down to the last line's baseline or descenders, so a gap
/// set in pixels looks the same whatever the font's own line metrics say.
struct TypeBlock {
    enum Align { case left, center, right }

    var lines: [TypeLine]
    var capHeight: CGFloat
    /// First line's ink above its baseline, at least the capital height.
    var inkTop: CGFloat
    /// Last line's ink below its baseline.
    var inkBottom: CGFloat
    /// How far ink sticks out past the origin and the width: swashes,
    /// leaning capitals.
    var overhangLeft: CGFloat
    var overhangRight: CGFloat
    /// White space the font leaves before the leftmost letter. In a big
    /// title it's enough to look out of line with what's above and below.
    var bearing: CGFloat
    /// Distance between baselines.
    var pitch: CGFloat
    var fontSize: CGFloat
    /// A word was longer than the line and had to be cut in two.
    var splitsWord: Bool

    var width: CGFloat { lines.map(\.width).max() ?? 0 }
    var height: CGFloat {
        lines.isEmpty ? 0 : inkTop + inkBottom + CGFloat(lines.count - 1) * pitch
    }

    /// Single line, no wrapping.
    static func line(_ text: String, font: MenuFont, tracking: CGFloat = 0) -> TypeBlock {
        layout(text, font: font, tracking: tracking, maxWidth: nil, lineHeight: 1.2)
    }

    static func layout(_ text: String, font: MenuFont, tracking: CGFloat = 0, maxWidth: CGFloat?,
                       lineHeight: CGFloat) -> TypeBlock {
        let ct = font.ctFont(for: text)
        // Tracking, not kern: kern switches off the font's own pair
        // kerning, and at display sizes that shows.
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ct,
            NSAttributedString.Key(kCTTrackingAttributeName as String): tracking,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let capHeight = CTFontGetCapHeight(ct)
        var lines: [TypeLine] = []
        var inks: [CGRect] = []
        var splitsWord = false
        // Honour explicit newlines, then wrap each paragraph.
        for paragraph in text.components(separatedBy: .newlines) where !paragraph.isEmpty {
            let str = NSMutableAttributedString(string: paragraph, attributes: attrs)
            centreDots(in: str, font: ct, tracking: tracking)
            let characters = str.string as NSString
            let typesetter = CTTypesetterCreateWithAttributedString(str)
            var start = 0
            while start < str.length {
                var count = str.length - start
                if let maxWidth {
                    // The last letter's tracking isn't ink, so it may hang over.
                    count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(maxWidth + max(0, tracking))))
                    if start + count < str.length, isInsideWord(characters, start + count) { splitsWord = true }
                }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
                lines.append(TypeLine(line: line, width: max(0, CGFloat(width))))
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                inks.append(ink.isNull || ink.isInfinite ? .zero : ink)
                start += count
            }
        }
        // Lines never touch, however tall the script or its accents.
        var pitch = font.size * lineHeight
        for (above, below) in zip(inks, inks.dropFirst()) {
            pitch = max(pitch, -above.minY + below.maxY + font.size * 0.08)
        }
        return TypeBlock(lines: lines, capHeight: capHeight,
                         inkTop: max(capHeight, inks.first?.maxY ?? 0),
                         inkBottom: max(0, -(inks.last?.minY ?? 0)),
                         overhangLeft: max(0, inks.map { -$0.minX }.max() ?? 0),
                         overhangRight: max(0, zip(inks, lines).map { $0.maxX - $1.width }.max() ?? 0),
                         bearing: max(0, inks.map(\.minX).min() ?? 0),
                         pitch: pitch, fontSize: font.size, splitsWord: splitsWord)
    }

    /// Gill Sans and Baskerville draw "·" off to one side of its own width,
    /// which shows when it stands between two words. Takes the difference
    /// off the space before it.
    private static func centreDots(in text: NSMutableAttributedString, font: CTFont, tracking: CGFloat) {
        let characters = text.string as NSString
        var dot = characters.range(of: "\u{2002}·")
        guard dot.location != NSNotFound else { return }
        var unit: UniChar = 0xB7, glyph: CGGlyph = 0, ink = CGRect.zero, advance = CGSize.zero
        guard CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1) else { return }
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &ink, 1)
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, &advance, 1)
        let lean = ink.minX + ink.maxX - advance.width
        while dot.location != NSNotFound {
            let space = NSRange(location: dot.location, length: 1)
            // Core Text ignores kern where there's tracking.
            text.removeAttribute(NSAttributedString.Key(kCTTrackingAttributeName as String), range: space)
            text.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: tracking - lean, range: space)
            dot = characters.range(of: "\u{2002}·", range: NSRange(location: NSMaxRange(dot), length: characters.length - NSMaxRange(dot)))
        }
    }

    /// True between two letters of a script that only breaks between words.
    /// Katakana may break anywhere, but a loanword reads badly in two.
    private static func isInsideWord(_ s: NSString, _ i: Int) -> Bool {
        func letter(_ c: unichar) -> Bool {
            c < 0x2E80 && Unicode.Scalar(c).map(CharacterSet.alphanumerics.contains) ?? false
        }
        func katakana(_ c: unichar) -> Bool { (0x30A1...0x30FA).contains(c) || c == 0x30FC }
        let before = s.character(at: i - 1), after = s.character(at: i)
        return letter(before) && letter(after) || katakana(before) && katakana(after)
    }

    /// Fits `text` in `maxWidth`, at most `maxLines` lines and `maxHeight`
    /// tall. Shrinks the font down to `minSize` first, rather than cut a
    /// word in two. If it still doesn't fit, cuts the text and ends it with
    /// an ellipsis, so the result always stays inside the limits however
    /// long the text is. Wrapped lines come out about equally long.
    static func fitting(_ text: String, font: MenuFont, tracking: CGFloat,
                        maxWidth: CGFloat, maxHeight: CGFloat, maxLines: Int, minSize: CGFloat,
                        lineHeight: CGFloat) -> TypeBlock {
        let font = font.resolved(for: text)
        func fits(_ b: TypeBlock) -> Bool {
            b.lines.count <= max(1, maxLines) && b.height <= maxHeight + 0.01 && b.width <= maxWidth + 0.5
        }
        func set(_ s: String, _ size: CGFloat, width: CGFloat) -> TypeBlock {
            layout(s, font: font.sized(size), tracking: tracking * size / font.size, maxWidth: width, lineHeight: lineHeight)
        }
        var size = max(font.size, minSize)
        var block = set(text, size, width: maxWidth)
        while size > minSize, !fits(block) || block.splitsWord {
            size = max(minSize, size - max(2, (size * 0.03).rounded()))
            block = set(text, size, width: maxWidth)
        }
        guard fits(block) else {
            return longestPrefix(of: text) { head in
                let b = set(head, size, width: maxWidth)
                return fits(b) ? b : nil
            }
        }
        guard block.lines.count > 1 else { return block }
        // The narrowest measure that needs no more lines evens them out, so
        // one short word isn't left alone on the last.
        let count = block.lines.count, split = block.splitsWord
        var narrow = maxWidth * 0.3, wide = maxWidth
        while wide - narrow > 4 {
            let mid = (narrow + wide) / 2
            let candidate = set(text, size, width: mid)
            if fits(candidate), candidate.lines.count <= count, candidate.splitsWord == split {
                block = candidate
                wide = mid
            } else {
                narrow = mid
            }
        }
        return block
    }

    /// One line no wider than `maxWidth`, cut with an ellipsis if it has to be.
    static func truncated(_ text: String, font: MenuFont, tracking: CGFloat = 0, maxWidth: CGFloat) -> TypeBlock {
        let font = font.resolved(for: text)
        let whole = line(text, font: font, tracking: tracking)
        if whole.width <= maxWidth { return whole }
        return longestPrefix(of: text) { head in
            let b = line(head, font: font, tracking: tracking)
            return b.width <= maxWidth ? b : nil
        }
    }

    private static func longestPrefix(of text: String, _ attempt: (String) -> TypeBlock?) -> TypeBlock {
        let chars = Array(text)
        let loose = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        var best: TypeBlock?
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            var head = Substring(String(chars[0..<mid]))
            while let last = head.unicodeScalars.last, loose.contains(last) { head.unicodeScalars.removeLast() }
            if let fitted = attempt(head + "\u{2026}") { best = fitted; lo = mid } else { hi = mid - 1 }
        }
        return best ?? line("\u{2026}", font: MenuFont(face: .system(.medium), size: 36))
    }
}

/// Quick, repeatable noise for dithering: a page drawn twice comes out the same.
struct MenuNoise {
    private var state: UInt32 = 0x9E37_79B9

    mutating func next() -> UInt32 {
        state ^= state << 13; state ^= state >> 17; state ^= state << 5
        return state
    }
}

// MARK: - Image effects

enum MenuImageOps {
    /// Works on the encoded values, as the canvas does, in floating point.
    private static let ciContext = CIContext(options: [
        .workingColorSpace: MenuImageIO.srgb, .workingFormat: CIFormat.RGBAf, .cacheIntermediates: false
    ])

    /// The picture blurred beyond recognition and darkened, to sit behind
    /// text. `amount` is how far it goes towards `veil`; the corners go a
    /// little further. Worked out in floating point and dithered: 8-bit steps
    /// in a large dark gradient show as bands on a TV.
    static func backdrop(_ image: CGImage, width: Int, height: Int, veil: MenuColor, amount: Double) -> CGImage {
        // Blurring a small copy looks the same and costs nothing.
        let small = MenuCanvas(width: 320, height: 180, opaque: true)
        small.draw(image, in: small.bounds, fit: .fill)
        let source = CIImage(cgImage: small.makeImage())
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let centre = CIVector(x: extent.midX, y: extent.midY)
        func color(_ alpha: Double) -> CIColor {
            CIColor(red: veil.r, green: veil.g, blue: veil.b, alpha: alpha, colorSpace: MenuImageIO.srgb) ?? .black
        }
        var out = source.clampedToExtent()
            .applyingGaussianBlur(sigma: 7)
            .transformed(by: CGAffineTransform(scaleX: extent.width / source.extent.width, y: extent.height / source.extent.height))
        out = CIImage(color: color(amount)).composited(over: out)
        let corners = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": centre, "inputRadius0": extent.width * 0.3, "inputRadius1": extent.width * 0.75,
            "inputColor0": color(0), "inputColor1": color(0.5 * amount)
        ])?.outputImage
        if let corners { out = corners.composited(over: out) }

        var floats = [Float](repeating: 0, count: width * height * 4)
        floats.withUnsafeMutableBytes {
            ciContext.render(out, toBitmap: $0.baseAddress!, rowBytes: width * 16, bounds: extent,
                             format: .RGBAf, colorSpace: MenuImageIO.srgb)
        }
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        var noise = MenuNoise()
        floats.withUnsafeBufferPointer { f in
            bytes.withUnsafeMutableBufferPointer { b in
                for i in stride(from: 0, to: f.count, by: 4) {
                    let dither = Float(noise.next() & 0xFFFF) / 65536
                    for c in 0..<3 { b[i + c] = UInt8(max(0, min(255, f[i + c] * 255 + dither))) }
                }
            }
        }
        return MenuImageIO.image(width: width, height: height, straightRGBA: bytes) ?? small.makeImage()
    }

    /// Spreads what's drawn on a transparent canvas by about `radius` of its
    /// pixels in every direction.
    static func soften(_ canvas: MenuCanvas, radius: Int) {
        guard let data = canvas.ctx.data else { return }
        var source = vImage_Buffer(data: data, height: vImagePixelCount(canvas.ctx.height),
                                   width: vImagePixelCount(canvas.ctx.width), rowBytes: canvas.ctx.bytesPerRow)
        guard var out = try? vImage_Buffer(width: canvas.ctx.width, height: canvas.ctx.height, bitsPerPixel: 32) else { return }
        defer { out.free() }
        let kernel = UInt32(radius * 2 + 1)
        vImageTentConvolve_ARGB8888(&source, &out, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend))
        for row in 0..<canvas.ctx.height {
            memcpy(data + row * canvas.ctx.bytesPerRow, out.data + row * out.rowBytes, canvas.ctx.width * 4)
        }
    }
}

/// Pictures made from other pictures (backdrops, trimmed title art), kept
/// so that typing a title doesn't make them again.
final class MenuImageCache: @unchecked Sendable {
    static let shared = MenuImageCache()

    private let lock = NSLock()
    private var entries: [(key: AnyHashable, value: Any)] = []
    private let capacity = 24

    /// The value for `key`, made the first time it's asked for.
    func value<T>(_ key: AnyHashable, make: () -> T) -> T {
        lock.lock()
        if let i = entries.firstIndex(where: { $0.key == key }), let hit = entries[i].value as? T {
            entries.append(entries.remove(at: i))   // the last to be dropped
            lock.unlock()
            return hit
        }
        lock.unlock()
        let made = make()
        lock.lock()
        entries.removeAll { $0.key == key }
        entries.append((key, made))
        if entries.count > capacity { entries.removeFirst() }
        lock.unlock()
        return made
    }
}

/// The filmmaker's own lettering, in place of the title text.
enum MenuTitleArt {
    private struct Key: Hashable {
        var path: String
        var modified: Date?
    }

    /// The picture without its empty margins (title art often comes as a
    /// whole transparent frame), or nil when there's nothing to show.
    static func load(_ path: String?) -> CGImage? {
        guard let path, !path.isEmpty else { return nil }
        let modified = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
        guard modified != nil else { return nil }
        return MenuImageCache.shared.value(Key(path: path, modified: modified)) {
            MenuImageIO.load(URL(fileURLWithPath: path)).flatMap(trimmed)
        }
    }

    static func trimmed(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        let c = MenuCanvas(width: w, height: h, opaque: false)
        c.draw(image, in: c.bounds, fit: .fill)
        guard let data = c.ctx.data else { return nil }
        var minX = w, maxX = -1, minY = h, maxY = -1
        for y in 0..<h {
            let row = (data + y * c.ctx.bytesPerRow).assumingMemoryBound(to: UInt8.self)
            guard let first = (0..<w).first(where: { row[$0 * 4 + 3] > 8 }) else { continue }
            let last = (first..<w).last { row[$0 * 4 + 3] > 8 } ?? first
            minX = min(minX, first); maxX = max(maxX, last)
            minY = min(minY, y); maxY = y
        }
        guard maxX >= minX else { return nil }
        return c.makeImage().cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}
