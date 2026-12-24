import CoreGraphics
import Foundation

// Suggestions taken from the film itself: colours that go with a frame, and
// frames that would make a good background.

enum FilmPalette {
    /// Up to `count` accent colours found in a picture, most present first,
    /// lightened enough to read on a dark menu.
    static func accents(in image: CGImage, count: Int = 5) -> [UInt32] {
        // Twelve hues; vivid pixels count for more than grey ones.
        var bins = [(weight: Double, h: Double, s: Double, v: Double)](repeating: (0, 0, 0, 0), count: 12)
        for (r, g, b) in pixels(of: image, width: 64, height: 36) {
            let (h, s, v) = hsv(r, g, b)
            guard s > 0.12, v > 0.08 else { continue }
            let weight = s * v
            let i = min(11, Int(h * 12))
            bins[i].weight += weight
            bins[i].h += h * weight
            bins[i].s += s * weight
            bins[i].v += v * weight
        }
        let total = bins.map(\.weight).reduce(0, +)
        guard total > 1 else { return [] }
        let found = bins.filter { $0.weight > total * 0.02 }
            .sorted { $0.weight > $1.weight }
            .prefix(count)
            .map { (h: $0.h / $0.weight, s: $0.s / $0.weight, v: $0.v / $0.weight) }
        var colours = found.map { readable(h: $0.h, s: $0.s, v: $0.v) }
        // A frame of mostly one colour still gets a choice: colours that sit well with it.
        for turn in [0.5, 0.42, 0.08, 0.92] where colours.count < min(4, count) {
            let next = readable(h: (found[0].h + turn).truncatingRemainder(dividingBy: 1), s: 0.55, v: 0.92)
            if !colours.contains(next) { colours.append(next) }
        }
        return colours
    }

    /// The same colours as pale tints, for text.
    static func texts(from accents: [UInt32]) -> [UInt32] {
        accents.map { hex in
            let c = MenuColor(hex: hex)
            func tint(_ x: Double) -> Double { x * 0.16 + 0.84 }
            return pack(tint(c.r), tint(c.g), tint(c.b))
        }
    }

    /// Relative luminance, 0...1.
    static func luminance(_ hex: UInt32) -> Double {
        let c = MenuColor(hex: hex)
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }

    static let leastLuminance = 0.22

    private static func readable(h: Double, s: Double, v: Double) -> UInt32 {
        var s = min(0.85, max(0.4, s * 1.25)), v = max(0.88, v)
        var hex = rgb(h, s, v)
        // Blues and reds stay dark at full value; let some white in.
        while luminance(hex) < leastLuminance, s > 0.05 {
            s -= 0.05
            v = min(1, v + 0.02)
            hex = rgb(h, s, v)
        }
        return hex
    }

    static func pixels(of image: CGImage, width: Int, height: Int) -> [(Double, Double, Double)] {
        let c = MenuCanvas(width: width, height: height, opaque: true)
        c.draw(image, in: c.bounds, fit: .fill)
        let bytes = MenuImageIO.straightRGBA(c.makeImage())
        return stride(from: 0, to: bytes.count, by: 4).map {
            (Double(bytes[$0]) / 255, Double(bytes[$0 + 1]) / 255, Double(bytes[$0 + 2]) / 255)
        }
    }

    private static func hsv(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let hi = max(r, g, b), lo = min(r, g, b), d = hi - lo
        guard d > 0 else { return (0, 0, hi) }
        var h = hi == r ? (g - b) / d : hi == g ? 2 + (b - r) / d : 4 + (r - g) / d
        h /= 6
        return (h < 0 ? h + 1 : h, d / hi, hi)
    }

    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> UInt32 {
        func channel(_ n: Double) -> Double {
            let k = (n + h * 6).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        return pack(channel(5), channel(3), channel(1))
    }

    private static func pack(_ r: Double, _ g: Double, _ b: Double) -> UInt32 {
        func byte(_ x: Double) -> UInt32 { UInt32((min(max(x, 0), 1) * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }
}

/// Picks frames worth offering as a background: not black, not flat, and
/// spread over the film.
enum FrameSuggestions {
    static let count = 6
    private static let looksPerPick = 3

    /// The times to look at, leaving out the titles and the end credits.
    static func candidates(duration: Double) -> [Double] {
        guard duration > 2 else { return [] }
        let n = count * looksPerPick
        let first = duration * 0.04, last = duration * 0.90
        return (0..<n).map { (first + (last - first) * (Double($0) + 0.5) / Double(n)).rounded(.down) }
    }

    struct Look {
        var seconds: Double
        /// How well the frame would do, 0 for one that's black or a flat colour.
        var score: Double
        /// The frame's lightness on a small grid, to tell two shots of the same thing.
        var luma: [Double]

        init(seconds: Double, score: Double, luma: [Double]) {
            self.seconds = seconds
            self.score = score
            self.luma = luma
        }

        init(_ image: CGImage, seconds: Double) {
            let luma = FilmPalette.pixels(of: image, width: 32, height: 18).map { 0.2126 * $0.0 + 0.7152 * $0.1 + 0.0722 * $0.2 }
            self.init(seconds: seconds, score: Self.score(luma), luma: luma)
        }

        /// 0 for the same picture, 1 for black against white.
        func difference(from other: Look) -> Double {
            zip(luma, other.luma).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(max(1, luma.count))
        }

        private static func score(_ luma: [Double]) -> Double {
            let mean = luma.reduce(0, +) / Double(luma.count)
            let spread = (luma.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(luma.count)).squareRoot()
            guard mean > 0.03, spread > 0.015 else { return 0 }
            // Text sits on it, so a frame that's mostly white does worse.
            return spread * (mean > 0.7 ? 0.4 : 1) + 0.02
        }
    }

    /// The best of each stretch of the film, in film order, passing over
    /// shots that look like one already picked. A stretch with nothing
    /// usable gives its place to the next best frame elsewhere.
    static func pick(_ looks: [Look]) -> [Double] {
        var picked: [Int] = []
        func worth(_ i: Int) -> Double {
            let nearest = picked.map { looks[i].difference(from: looks[$0]) }.min() ?? 1
            return looks[i].score * min(1, nearest / 0.1)
        }
        for start in stride(from: 0, to: looks.count, by: looksPerPick) {
            let stretch = start..<min(start + looksPerPick, looks.count)
            if let best = stretch.max(by: { worth($0) < worth($1) }), worth(best) > 0.01 { picked.append(best) }
        }
        while picked.count < count,
              let best = looks.indices.filter({ !picked.contains($0) && looks[$0].score > 0 }).max(by: { worth($0) < worth($1) }) {
            picked.append(best)
        }
        return picked.sorted().prefix(count).map { looks[$0].seconds }
    }

    @MainActor private static var known: [URL: [Double]] = [:]

    /// The film's suggestions, worked out once while the app is open.
    @MainActor
    static func times(film: URL, info: MediaInfo, ffmpeg: URL, canTonemap: Bool) async -> [Double] {
        if let times = known[film] { return times }
        let looks = await withTaskGroup(of: Look?.self) { group in
            for t in candidates(duration: info.pictureDuration) {
                group.addTask {
                    guard let image = await FilmStills.shared.still(film: film, info: info, at: t, width: stillWidth,
                                                                    ffmpeg: ffmpeg, canTonemap: canTonemap) else { return nil }
                    return Look(image, seconds: t)
                }
            }
            var all: [Look] = []
            for await look in group { if let look { all.append(look) } }
            return all.sorted { $0.seconds < $1.seconds }
        }
        guard !Task.isCancelled else { return [] }
        let times = pick(looks)
        if !times.isEmpty { known[film] = times }
        return times
    }

    /// Wide enough for the row they're shown in, so each is read once.
    static let stillWidth = 192
}
