import CoreGraphics
import Foundation

/// Stand-in film frames for `--snapshot`: six drawn scenes, so chapters,
/// posters and menus show different pictures without any film on disk. The
/// same film and time always give the same frame.
enum SnapshotFilm {
    static func still(film: URL, seconds: Double, box: CGSize) -> CGImage {
        let width = max(16, Int(min(box.width, box.height * 16 / 9)))
        let height = max(9, width * 9 / 16)
        // A new scene about every four minutes, in an order set by the name.
        let seed = film.lastPathComponent.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let shot = Int(max(0, seconds) / 240)
        let order = [0, 3, 1, 4, 2, 5]
        let scene = order[(seed + shot) % order.count]
        return draw(scene, width: width, height: height, drift: CGFloat((max(0, seconds) / 240).truncatingRemainder(dividingBy: 1)))
    }

    /// `drift` 0...1 moves the camera a little through the shot.
    static func draw(_ scene: Int, width: Int, height: Int, drift: CGFloat = 0) -> CGImage {
        let p = Painter(width: width, height: height)
        switch scene {
        case 0: ferry(p, drift)
        case 1: city(p, drift)
        case 2: ridges(p, drift)
        case 3: window(p, drift)
        case 4: storm(p, drift)
        default: woods(p, drift)
        }
        return p.ctx.makeImage()!
    }

    private struct Painter {
        let w: CGFloat, h: CGFloat
        let ctx: CGContext
        let space = CGColorSpace(name: CGColorSpace.sRGB)!

        init(width: Int, height: Int) {
            w = CGFloat(width); h = CGFloat(height)
            ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        }

        func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                                    CGFloat(hex & 255) / 255, a])!
        }

        /// A vertical wash; `stops` run from the bottom (0) to the top (1).
        func wash(_ stops: [(CGFloat, CGColor)], from y0: CGFloat = 0, to y1: CGFloat = 1) {
            let g = CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))!
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: y0 * h, width: w, height: (y1 - y0) * h + 1))
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: y0 * h), end: CGPoint(x: 0, y: y1 * h),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        }

        func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: CGColor) {
            let g = CGGradient(colorsSpace: space, colors: [c, c.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: CGPoint(x: x * w, y: y * h), startRadius: 0,
                                   endCenter: CGPoint(x: x * w, y: y * h), endRadius: r * h, options: [])
        }

        /// Fills everything under a line given as height (0...1) against x (0...1).
        func ground(_ c: CGColor, _ line: (CGFloat) -> CGFloat) {
            ctx.setFillColor(c)
            ctx.move(to: .zero)
            for i in 0...240 {
                let x = CGFloat(i) / 240
                ctx.addLine(to: CGPoint(x: x * w, y: line(x) * h))
            }
            ctx.addLine(to: CGPoint(x: w, y: 0))
            ctx.closePath()
            ctx.fillPath()
        }

        func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ c: CGColor) {
            ctx.setFillColor(c)
            ctx.fill(CGRect(x: x * w, y: y * h, width: width * w, height: height * h))
        }

        /// A repeatable value in 0..<1.
        func noise(_ i: Int) -> CGFloat {
            let v = sin(CGFloat(i) * 127.1 + 311.7) * 43758.5453
            return v - v.rounded(.down)
        }
    }

    /// Dusk over water, a ferry's lights on the horizon.
    private static func ferry(_ p: Painter, _ d: CGFloat) {
        let horizon: CGFloat = 0.42
        p.wash([(0, p.rgb(0xED8C52)), (0.35, p.rgb(0x784561)), (1, p.rgb(0x171A30))], from: horizon)
        p.wash([(0, p.rgb(0x0A0D17)), (1, p.rgb(0x4D3342))], to: horizon)
        p.glow(0.30, horizon, 0.42, p.rgb(0xFFB070, 0.55))
        p.ground(p.rgb(0x1A1421)) { x in horizon + 0.012 + 0.022 * abs(sin(x * 21)) * (x < 0.55 ? 1 : 0.6) }
        p.wash([(0, p.rgb(0x0A0D17)), (1, p.rgb(0x4D3342))], to: horizon)
        let x = 0.56 + d * 0.06
        p.box(x, horizon - 0.035, 0.17, 0.045, p.rgb(0x0C0C14))
        p.box(x + 0.03, horizon + 0.01, 0.10, 0.03, p.rgb(0x0C0C14))
        for i in 0..<11 { p.box(x + 0.012 + CGFloat(i) * 0.0135, horizon - 0.010, 0.006, 0.010, p.rgb(0xFFD185)) }
        for i in 0..<16 {
            let span = 0.13 - CGFloat(i) * 0.006
            p.box(0.30 - span / 2 + p.noise(i) * 0.02, horizon - 0.05 - CGFloat(i) * 0.024, span, 0.004, p.rgb(0xFAA86B, 0.24))
        }
        p.glow(x + 0.08, horizon - 0.06, 0.10, p.rgb(0xFFC878, 0.35))
    }

    /// Out-of-focus city lights in rain.
    private static func city(_ p: Painter, _ d: CGFloat) {
        p.wash([(0, p.rgb(0x05070F)), (0.6, p.rgb(0x111A33)), (1, p.rgb(0x060814))])
        let tints: [UInt32] = [0xFFB257, 0xFF6B4A, 0x5BC4FF, 0xFFE0A8, 0xE94F7C, 0x72E0C6]
        for i in 0..<46 {
            let x = (p.noise(i) + d * 0.08).truncatingRemainder(dividingBy: 1), y = 0.22 + p.noise(i + 90) * 0.55
            let r = (0.02 + p.noise(i + 40) * 0.055) * p.h
            p.ctx.setFillColor(p.rgb(tints[i % tints.count], 0.16 + p.noise(i + 7) * 0.30))
            p.ctx.fillEllipse(in: CGRect(x: x * p.w - r, y: y * p.h - r, width: 2 * r, height: 2 * r))
        }
        p.wash([(0, p.rgb(0x04050B, 0.95)), (1, p.rgb(0x04050B, 0))], to: 0.34)
        for i in 0..<18 { p.box(p.noise(i + 200), 0.02 + p.noise(i + 260) * 0.2, 0.05, 0.003, p.rgb(tints[i % tints.count], 0.30)) }
    }

    /// Mountain ridges at first light.
    private static func ridges(_ p: Painter, _ d: CGFloat) {
        p.wash([(0, p.rgb(0xF6C79A)), (0.45, p.rgb(0xB9A6B8)), (1, p.rgb(0x4B6288))], from: 0.3)
        p.glow(0.68 - d * 0.05, 0.62, 0.5, p.rgb(0xFFE6BE, 0.8))
        let tones: [UInt32] = [0xA892A6, 0x7B7394, 0x51557A, 0x2F3757, 0x151B30]
        for (i, tone) in tones.enumerated() {
            let base = 0.60 - CGFloat(i) * 0.115, f = 3 + CGFloat(i) * 1.7
            p.ground(p.rgb(tone)) { x in
                base + 0.06 * sin((x + d * 0.03 * CGFloat(i)) * f * 2.1 + CGFloat(i) * 2) + 0.022 * sin(x * f * 7.3 + CGFloat(i))
            }
        }
    }

    /// A person at a tall window in a dark room.
    private static func window(_ p: Painter, _ d: CGFloat) {
        p.wash([(0, p.rgb(0x0B0A0C)), (1, p.rgb(0x1E1A1C))])
        p.glow(0.70, 0.52, 0.85, p.rgb(0x8FA9B8, 0.42))
        for col in 0..<2 {
            for row in 0..<3 {
                p.box(0.61 + CGFloat(col) * 0.105, 0.20 + CGFloat(row) * 0.225, 0.096, 0.21, p.rgb(0xC9D8DC, 0.92 - CGFloat(row) * 0.05))
            }
        }
        p.glow(0.71, 0.55, 0.40, p.rgb(0xFFFFFF, 0.35))
        let x = 0.545 + d * 0.03
        p.ctx.setFillColor(p.rgb(0x0A090B))
        p.ctx.fillEllipse(in: CGRect(x: (x - 0.027) * p.w, y: 0.60 * p.h, width: 0.054 * p.w, height: 0.135 * p.h))
        p.ctx.addPath(CGPath(roundedRect: CGRect(x: (x - 0.068) * p.w, y: -0.1 * p.h, width: 0.136 * p.w, height: 0.70 * p.h),
                             cornerWidth: 0.05 * p.w, cornerHeight: 0.09 * p.h, transform: nil))
        p.ctx.fillPath()
        p.wash([(0, p.rgb(0x0B0A0C, 0.9)), (1, p.rgb(0x0B0A0C, 0))], to: 0.2)
    }

    /// A lighthouse over a grey sea.
    private static func storm(_ p: Painter, _ d: CGFloat) {
        p.wash([(0, p.rgb(0x8FA3A6)), (0.5, p.rgb(0x55686F)), (1, p.rgb(0x222D34))], from: 0.3)
        for i in 0..<9 { p.glow(p.noise(i) * 1.1, 0.66 + p.noise(i + 3) * 0.34, 0.34, p.rgb(0x182126, 0.30)) }
        p.ground(p.rgb(0x1D2529)) { x in 0.36 + max(0, 0.13 - abs(x - 0.24) * 0.62) }
        p.box(0.232, 0.46, 0.017, 0.21, p.rgb(0xDCE0DC)); p.box(0.229, 0.67, 0.023, 0.03, p.rgb(0x20272B))
        p.box(0.234, 0.68, 0.013, 0.014, p.rgb(0xFFEDB8))
        p.glow(0.24, 0.687, 0.20, p.rgb(0xFFEDB8, 0.65))
        let tones: [UInt32] = [0x4C6167, 0x3A4E55, 0x283A41, 0x18262C]
        for (i, tone) in tones.enumerated() {
            let k = CGFloat(i)
            p.ground(p.rgb(tone)) { x in 0.36 - k * 0.09 + (0.012 + k * 0.008) * sin(x * (34 - k * 6) + k * 1.9 + d * 6) }
        }
    }

    /// Tree trunks in blue-green fog.
    private static func woods(_ p: Painter, _ d: CGFloat) {
        p.wash([(0, p.rgb(0x25352F)), (0.5, p.rgb(0x8FAE9F)), (1, p.rgb(0x5C7F78))])
        p.glow(0.44, 0.60, 0.60, p.rgb(0xF2F0CF, 0.65))
        for layer in 0..<3 {
            let k = CGFloat(layer)
            let tone = p.rgb([0x6E8E83, 0x3F5B53, 0x152420][layer], [0.55, 0.85, 1][layer])
            for i in 0..<(16 - layer * 5) {
                let x = p.noise(i + layer * 50) * 1.1 - 0.05 + d * 0.02 * k
                p.box(x, 0.14 - k * 0.07, 0.006 + k * 0.009 + p.noise(i + 9) * 0.006, 1, tone)
            }
            p.ground(tone) { x in 0.24 - k * 0.075 + 0.014 * sin(x * (9 + k * 5) + k) }
        }
    }
}
