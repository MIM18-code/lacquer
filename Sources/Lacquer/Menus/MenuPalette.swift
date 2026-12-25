import CoreGraphics
import Foundation

/// HDMV menu overlays share one 256-entry palette per page, each entry a
/// colour plus alpha. Entry 255 is reserved, so we aim for at most 255
/// including transparent.
enum MenuPalette {
    static let maxEntries = 255

    /// Alpha is snapped to multiples of 17 (16 levels, 0...255).
    static let alphaLevels = 16

    // MARK: Counting

    /// Distinct RGBA values across every state image of every button on a
    /// page. All fully transparent pixels count as one entry.
    static func colorCount(of menu: DiscMenu, page: Int) -> Int {
        colorCount(of: menu.pages[page])
    }

    static func colorCount(of page: MenuPage) -> Int {
        colorCount(of: page.buttons.flatMap { [$0.normal, $0.selected, $0.activated] })
    }

    static func colorCount(of images: [CGImage]) -> Int {
        var seen = Set<UInt32>()
        for image in images {
            let bytes = MenuImageIO.straightRGBA(image)
            bytes.withUnsafeBufferPointer { p in
                var i = 0
                var last: UInt32 = 0xFFFF_FFFF
                while i < p.count {
                    let a = UInt32(p[i + 3])
                    let key = a == 0 ? 0 : UInt32(p[i]) << 24 | UInt32(p[i + 1]) << 16 | UInt32(p[i + 2]) << 8 | a
                    if key != last { seen.insert(key); last = key }
                    i += 4
                }
            }
        }
        return seen.count
    }

    // MARK: Quantizing

    /// Reduces a set of images that will share one palette to at most
    /// `maxEntries` colours, keeping their sizes. Alpha snaps to 16 levels
    /// and RGB to as many base colours as then fit. Only pairs that occur
    /// count, so flat shapes with soft edges, and text knocked out of a solid
    /// block, both come through with nothing you can see lost.
    static func reduce(_ images: [CGImage], maxEntries: Int = MenuPalette.maxEntries) -> [CGImage] {
        let decoded = images.map { MenuImageIO.straightRGBA($0) }

        // Every colour with its alpha level, and how many pixels have it.
        var counts: [UInt32: Int] = [:]
        for bytes in decoded {
            bytes.withUnsafeBufferPointer { p in
                // Runs of one colour (fills, the veil) are common: batch them.
                var runKey: UInt32 = 0, run = 0
                for i in stride(from: 0, to: p.count, by: 4) {
                    let key = snapped(p, i)
                    if key != runKey {
                        if runKey != 0 { counts[runKey, default: 0] += run }
                        runKey = key; run = 0
                    }
                    run += 1
                }
                if runKey != 0 { counts[runKey, default: 0] += run }
            }
        }
        // Weight each RGB by alpha² over pixels solid enough to trust their colour.
        var weights: [UInt32: Double] = [:]
        for (key, count) in counts where key & 0xF >= 4 {
            weights[key >> 4, default: 0] += Double(count) * Double((key & 0xF) * (key & 0xF))
        }
        let heaviest = weights.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map { unpack($0.key) }

        // As many base colours as leave the pairs in use under the limit.
        let least = max(1, (maxEntries - 1) / (alphaLevels - 1))
        var palette = Palette(centres: [], nearest: [:])
        for limit in [96, 72, 56, 44, 34, 26, 20, least] where limit >= least {
            palette = Palette(heaviest: heaviest, limit: limit, keys: Set(counts.keys.map { $0 >> 4 }))
            let used = Set(counts.keys.map { UInt32(palette.nearest[$0 >> 4]!) << 4 | $0 & 0xF })
            if used.count < maxEntries { break }
        }

        return zip(images, decoded).map { image, bytes in
            var out = bytes
            out.withUnsafeMutableBufferPointer { p in
                var lastKey: UInt32 = .max
                var last = (r: UInt8(0), g: UInt8(0), b: UInt8(0), a: UInt8(0))
                for i in stride(from: 0, to: p.count, by: 4) {
                    let key = snapped(UnsafeBufferPointer(p), i)
                    if key != lastKey {
                        lastKey = key
                        if key == 0 {
                            last = (0, 0, 0, 0)
                        } else {
                            let c = palette.centres[palette.nearest[key >> 4]!]
                            last = (UInt8(c.r), UInt8(c.g), UInt8(c.b), UInt8(Int(key & 0xF) * 255 / (alphaLevels - 1)))
                        }
                    }
                    p[i] = last.r; p[i + 1] = last.g; p[i + 2] = last.b; p[i + 3] = last.a
                }
            }
            return MenuImageIO.image(width: image.width, height: image.height, straightRGBA: out) ?? image
        }
    }

    /// RGB and alpha level packed as 0x0RRGGBBA; 0 is transparent.
    @inline(__always)
    private static func snapped(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> UInt32 {
        let level = (UInt32(p[i + 3]) * UInt32(alphaLevels - 1) + 127) / 255
        return level == 0 ? 0 : UInt32(p[i]) << 20 | UInt32(p[i + 1]) << 12 | UInt32(p[i + 2]) << 4 | level
    }

    private struct Palette {
        var centres: [(r: Int, g: Int, b: Int)]
        /// Index of the centre each colour goes to.
        var nearest: [UInt32: Int]

        init(centres: [(r: Int, g: Int, b: Int)], nearest: [UInt32: Int]) {
            self.centres = centres
            self.nearest = nearest
        }

        /// Leader clustering, heaviest colour first: a colour within 12 RGB
        /// units of an existing centre joins it. Rounding noise at low alpha
        /// lands here and merges into its real colour.
        init(heaviest: [(r: Int, g: Int, b: Int)], limit: Int, keys: Set<UInt32>) {
            centres = []
            nearest = [:]
            for c in heaviest where !centres.contains(where: { distance($0, c) <= 12 * 12 }) {
                centres.append(c)
                if centres.count == limit { break }
            }
            if centres.isEmpty { centres = [(255, 255, 255)] }
            for key in keys {
                let c = unpack(key)
                var best = 0, bestDistance = Int.max
                for (i, centre) in centres.enumerated() {
                    let d = distance(centre, c)
                    if d < bestDistance { bestDistance = d; best = i }
                }
                nearest[key] = best
            }
        }
    }

    private static func unpack(_ key: UInt32) -> (r: Int, g: Int, b: Int) {
        (Int(key >> 16 & 0xFF), Int(key >> 8 & 0xFF), Int(key & 0xFF))
    }

    private static func distance(_ a: (r: Int, g: Int, b: Int), _ b: (r: Int, g: Int, b: Int)) -> Int {
        let dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b
        return dr * dr + dg * dg + db * db
    }
}
