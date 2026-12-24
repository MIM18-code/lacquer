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
        return bins.filter { $0.weight > total * 0.02 }
            .sorted { $0.weight > $1.weight }
            .prefix(count)
            .map { bin in readable(h: bin.h / bin.weight, s: bin.s / bin.weight, v: bin.v / bin.weight) }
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

    /// How well a frame would do, 0 for one that's black or a flat colour.
    static func score(_ image: CGImage) -> Double {
        let luma = FilmPalette.pixels(of: image, width: 32, height: 18).map { 0.2126 * $0.0 + 0.7152 * $0.1 + 0.0722 * $0.2 }
        let mean = luma.reduce(0, +) / Double(luma.count)
        let spread = (luma.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(luma.count)).squareRoot()
        guard mean > 0.03, spread > 0.015 else { return 0 }
        // Text sits on it, so a frame that's mostly white does worse.
        return spread * (mean > 0.7 ? 0.4 : 1) + 0.02
    }

    /// The best of each stretch of the film, in film order. A stretch with
    /// nothing usable gives its place to the next best frame elsewhere.
    static func pick(_ scored: [(seconds: Double, score: Double)]) -> [Double] {
        var picked: [Int] = []
        for start in stride(from: 0, to: scored.count, by: looksPerPick) {
            let stretch = start..<min(start + looksPerPick, scored.count)
            if let best = stretch.max(by: { scored[$0].score < scored[$1].score }), scored[best].score > 0 { picked.append(best) }
        }
        let rest = scored.indices.filter { !picked.contains($0) && scored[$0].score > 0 }
            .sorted { scored[$0].score > scored[$1].score }
        picked += rest.prefix(max(0, count - picked.count))
        return picked.sorted().prefix(count).map { scored[$0].seconds }
    }

    @MainActor private static var known: [URL: [Double]] = [:]

    /// The film's suggestions, worked out once while the app is open.
    @MainActor
    static func times(film: URL, info: MediaInfo, ffmpeg: URL, canTonemap: Bool) async -> [Double] {
        if let times = known[film] { return times }
        let scored = await withTaskGroup(of: (Double, Double)?.self) { group in
            for t in candidates(duration: info.duration) {
                group.addTask {
                    guard let image = await FilmStills.shared.still(film: film, info: info, at: t, width: stillWidth,
                                                                    ffmpeg: ffmpeg, canTonemap: canTonemap) else { return nil }
                    return (t, score(image))
                }
            }
            var all: [(seconds: Double, score: Double)] = []
            for await result in group { if let result { all.append((result.0, result.1)) } }
            return all.sorted { $0.seconds < $1.seconds }
        }
        guard !Task.isCancelled else { return [] }
        let times = pick(scored)
        if !times.isEmpty { known[film] = times }
        return times
    }

    /// Wide enough for the row they're shown in, so each is read once.
    static let stillWidth = 192
}
