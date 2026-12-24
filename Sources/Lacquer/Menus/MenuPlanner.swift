import CoreGraphics
import Foundation

// Layout without drawing: which pages exist, where every button and line of
// text sits, and how the remote moves between buttons. Pure geometry, so
// the tests check safe areas and paging without touching ffmpeg or pixels.

struct MenuNeighbours: Equatable, Sendable {
    var up: Int?
    var down: Int?
    var left: Int?
    var right: Int?
}

struct PlannedButton: Sendable {
    enum Content: Sendable {
        case text(String)
        /// A chapter tile: `thumb` is the picture's rect on the frame (not
        /// inside the button), `scene` and `time` make up the label.
        case scene(chapter: Int, thumb: CGRect, scene: String, time: String?)
        /// The same for one of the disc's extras; `time` is its length.
        case extra(index: Int, thumb: CGRect, name: String, time: String?)

        var thumb: CGRect? {
            switch self {
            case .text: return nil
            case .scene(_, let thumb, _, _), .extra(_, let thumb, _, _): return thumb
            }
        }
    }

    /// Laid-out words, placed from the button's top-left corner.
    struct Label: Sendable {
        enum Role: Sendable { case name, time }
        var role: Role
        var block: TypeBlock
        var x: CGFloat
        var baseline: CGFloat
    }

    var rect: CGRect
    var content: Content
    var action: MenuAction
    var labels: [Label] = []
}

/// A line or block of text that is part of the background (not a button).
struct PlacedText: Sendable {
    enum Role: Sendable { case title, subtitle, header, indicator }
    var role: Role
    var block: TypeBlock
    /// Left edge of the region the block is aligned in.
    var x: CGFloat
    /// The first line's baseline.
    var baseline: CGFloat
    /// Width of that region.
    var width: CGFloat
    var align: TypeBlock.Align

    var bounds: CGRect {
        let w = block.width
        let left: CGFloat
        switch align {
        case .left: left = x
        case .center: left = x + (width - w) / 2
        case .right: left = x + width - w
        }
        return CGRect(x: left, y: baseline - block.inkTop, width: w, height: block.height)
    }

    /// Where to draw it so the letters themselves line up on the left.
    var drawX: CGFloat { align == .left ? x - block.bearing : x }
}

/// The filmmaker's own lettering where the title text would be.
struct PlacedArt: Sendable {
    var image: CGImage
    var rect: CGRect
}

struct PlannedDecor: Sendable {
    /// Accent bars go with the title and move with it.
    enum Role: Sendable { case accentBar, hairline }
    var role: Role
    var rect: CGRect
}

struct PlannedPage: Sendable {
    enum Kind: Equatable, Sendable {
        case main
        /// `index` counts from 0; `firstChapter` is the chapter in the first tile.
        case scenes(index: Int, of: Int, firstChapter: Int, count: Int)
        /// `firstExtra` is the extra in the page's first tile or row.
        case extras(index: Int, of: Int, firstExtra: Int, count: Int)
    }
    var kind: Kind
    var buttons: [PlannedButton]
    var neighbours: [MenuNeighbours]
    var texts: [PlacedText]
    var art: PlacedArt?
    var decor: [PlannedDecor]
    /// Where the picture sits on the frame.
    var picture = MenuGeometry.frame
    /// The Sidebar's panel.
    var panel: CGRect?
    var defaultButton: Int = 0
}

struct MenuPlan: Sendable {
    var style: MenuStyle
    var pages: [PlannedPage]
    var hasScenes: Bool
    var hasSubtitles: Bool
    /// The template's placement after keeping both groups inside the
    /// title-safe area: what the page really uses. Store this after a drag,
    /// so pushing past the edge doesn't build up travel to undo.
    var placement = MenuPlacement()
    /// Pages come in this order: main, scenes, extras.
    var scenePageCount = 0
    var extrasPageCount = 0
}

/// The parts of the main page a person can drag.
enum MenuGroup: CaseIterable, Sendable { case title, buttons }

extension PlannedPage {
    /// The rect around a group on the frame; nil when the page hasn't got it.
    func bounds(of group: MenuGroup) -> CGRect? {
        guard kind == .main else { return nil }
        let rects: [CGRect]
        switch group {
        case .title:
            rects = texts.map(\.bounds) + [art?.rect].compactMap { $0 }
                + decor.filter { $0.role == .accentBar }.map(\.rect)
        case .buttons: rects = buttons.map(\.rect)
        }
        guard let first = rects.first else { return nil }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    fileprivate mutating func move(_ group: MenuGroup, dx: CGFloat, dy: CGFloat) {
        switch group {
        case .title:
            for i in texts.indices { texts[i].x += dx; texts[i].baseline += dy }
            for i in decor.indices { decor[i].rect = decor[i].rect.offsetBy(dx: dx, dy: dy) }
            if let old = art { art?.rect = old.rect.offsetBy(dx: dx, dy: dy) }
        case .buttons:
            for i in buttons.indices { buttons[i].rect = buttons[i].rect.offsetBy(dx: dx, dy: dy) }
        }
    }
}

// MARK: - Navigation

enum MenuNavigation {
    /// Picks, for each button and direction, the nearest button that lies
    /// that way. Left and right only reach buttons on the same row (so a
    /// tile on the row above doesn't count), and up and down only buttons
    /// off it: neighbours whose names take one line and two have different
    /// centres. Up and down prefer what's directly in line. In line means
    /// sharing some width, so a list whose rows differ in length still
    /// steps one row at a time.
    static func neighbours(for rects: [CGRect]) -> [MenuNeighbours] {
        rects.indices.map { i in
            var n = MenuNeighbours()
            let c = center(rects[i])
            var best: [Direction: (score: CGFloat, index: Int)] = [:]
            for j in rects.indices where j != i {
                let d = center(rects[j])
                let dx = d.x - c.x, dy = d.y - c.y
                // On the same row, the rects share some height.
                let sameRow = rects[i].minY < rects[j].maxY && rects[j].minY < rects[i].maxY
                if dx > 1, sameRow { consider(.right, dx + 2 * abs(dy), j, &best) }
                if dx < -1, sameRow { consider(.left, -dx + 2 * abs(dy), j, &best) }
                let apart = max(0, rects[i].minX - rects[j].maxX, rects[j].minX - rects[i].maxX)
                if dy > 1, !sameRow { consider(.down, dy + 3 * apart + 0.1 * abs(dx), j, &best) }
                if dy < -1, !sameRow { consider(.up, -dy + 3 * apart + 0.1 * abs(dx), j, &best) }
            }
            n.right = best[.right]?.index
            n.left = best[.left]?.index
            n.down = best[.down]?.index
            n.up = best[.up]?.index
            return n
        }
    }

    private enum Direction { case up, down, left, right }

    private static func consider(_ d: Direction, _ score: CGFloat, _ j: Int,
                                 _ best: inout [Direction: (score: CGFloat, index: Int)]) {
        if let current = best[d], current.score <= score { return }
        best[d] = (score, j)
    }

    private static func center(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
}

// MARK: - Buttons in rows and columns

/// The box around a text button's label.
private struct ButtonShape {
    var leading: CGFloat
    var trailing: CGFloat
    var height: CGFloat
    var baseline: CGFloat

    /// Where a label starts: a "J" that hooks out to the left moves in by
    /// the hook, or the button's edge would cut it off.
    func start(_ block: TypeBlock) -> CGFloat { max(leading, block.overhangLeft.rounded(.up)) }

    func width(_ block: TypeBlock) -> CGFloat { start(block) + block.width.rounded(.up) + trailing }

    /// One shape for labels that sit together, so their baselines line up.
    init(for blocks: [TypeBlock], selection: MenuStyle.Selection) {
        let size = blocks.map(\.fontSize).max() ?? 0
        let cap = blocks.map(\.capHeight).max() ?? 0
        let above = blocks.map(\.inkTop).max() ?? 0, below = blocks.map(\.inkBottom).max() ?? 0
        switch selection {
        case .underline:
            leading = 0; trailing = 0
            baseline = (above + 4).rounded(.up)
            height = (baseline + max(size * 0.3, below + 4)).rounded(.up) + MenuArt.underlineThickness
        case .capsule: (leading, trailing, height, baseline) = (size * 0.8, size * 0.8, size * 1.7, 0)
        case .marker: (leading, trailing, height, baseline) = (size * 0.92, 0, size * 1.4, 0)
        case .plate: (leading, trailing, height, baseline) = (size * 0.62, size * 0.62, size * 1.5, 0)
        case .row: (leading, trailing, height, baseline) = (size * 0.6, size * 0.4, size * 1.62, 0)
        case .dash: (leading, trailing, height, baseline) = (0, MenuArt.dashShift(size), size * 1.4, 0)
        }
        if baseline == 0 {
            // Centred on the capitals, with room for tall accents and tails.
            height = height.rounded()
            baseline = max(((height + cap) / 2).rounded(), (above + 4).rounded(.up))
            height = max(height, (baseline + below + 4).rounded(.up))
        }
        leading = leading.rounded(.up)
        trailing = max(trailing, blocks.map(\.overhangRight).max() ?? 0).rounded(.up)
    }
}

/// Text buttons placed from (0, 0).
private struct ButtonGroup {
    var rects: [CGRect] = []
    var labels: [PlannedButton.Label] = []

    var size: CGSize {
        CGSize(width: rects.map(\.maxX).max() ?? 0, height: rects.map(\.maxY).max() ?? 0)
    }

    /// Smallest type a button shrinks to before its words are cut.
    static let minSize: CGFloat = 32

    private static func sizes(from base: CGFloat, to least: CGFloat) -> [CGFloat] {
        Array(stride(from: base, to: least, by: -2)) + [min(base, least)]
    }

    private static func blocks(_ words: [String], style: MenuStyle, size: CGFloat, maxWidth: CGFloat?) -> [TypeBlock] {
        let words = style.buttonUppercase ? words.map { $0.uppercased() } : words
        let font = style.buttonFont.resolved(for: words.joined()).sized(size)
        let tracking = style.buttonTracking * size / style.buttonFont.size
        return words.map { word in
            guard let maxWidth else { return TypeBlock.line(word, font: font, tracking: tracking) }
            return TypeBlock.truncated(word, font: font, tracking: tracking, maxWidth: maxWidth)
        }
    }

    /// Side by side in one row, or in two when one would need small type.
    /// `second` is the button that starts the second row.
    static func rows(_ words: [String], second: Int, style: MenuStyle, width: CGFloat, gap: CGFloat, centred: Bool) -> ButtonGroup {
        func attempt(_ rows: [Range<Int>], _ size: CGFloat, cut: Bool = false) -> ButtonGroup? {
            let k = size / style.buttonFont.size
            let gap = (gap * k).rounded()
            let longest = CGFloat(rows.map(\.count).max() ?? 1)
            var set = blocks(words, style: style, size: size, maxWidth: nil)
            let shape = ButtonShape(for: set, selection: style.selection)
            if cut {
                let room = (width - gap * (longest - 1)) / longest - shape.leading - shape.trailing
                set = blocks(words, style: style, size: size, maxWidth: room.rounded(.down) - 8)
            }
            var group = ButtonGroup()
            var y: CGFloat = 0
            for row in rows {
                let widths = row.map { shape.width(set[$0]) }
                let total = widths.reduce(0, +) + gap * CGFloat(row.count - 1)
                guard total <= width else { return nil }
                var x = centred ? ((width - total) / 2).rounded() : 0
                for (i, w) in zip(row, widths) {
                    group.rects.append(CGRect(x: x, y: y, width: w, height: shape.height))
                    group.labels.append(.init(role: .name, block: set[i], x: shape.start(set[i]), baseline: shape.baseline))
                    x += w + gap
                }
                y += shape.height + (size * 0.4).rounded()
            }
            return group
        }
        let all = words.indices
        let base = style.buttonFont.size
        for size in sizes(from: base, to: (base * 0.84).rounded()) {
            if let group = attempt([all], size) { return group }
        }
        let splits = words.count > 1
            ? ([second] + all.dropFirst().filter { $0 != second }).map { [all.lowerBound..<$0, $0..<all.upperBound] } : [[all]]
        for size in sizes(from: base, to: minSize) {
            for split in splits {
                if let group = attempt(split, size) { return group }
            }
        }
        return attempt(splits[0], minSize, cut: true) ?? ButtonGroup()
    }

    /// One under another. `fill` makes every button as wide as the column.
    static func column(_ words: [String], style: MenuStyle, width: CGFloat, height: CGFloat, gap: CGFloat, fill: Bool) -> ButtonGroup {
        func attempt(_ size: CGFloat, cut: Bool = false) -> ButtonGroup? {
            var set = blocks(words, style: style, size: size, maxWidth: nil)
            let shape = ButtonShape(for: set, selection: style.selection)
            let room = width - shape.leading - shape.trailing
            if cut { set = blocks(words, style: style, size: size, maxWidth: room.rounded(.down) - 8) }
            guard cut || set.allSatisfy({ shape.width($0) <= width }) else { return nil }
            let count = CGFloat(words.count)
            let spare = count > 1 ? (height - shape.height * count) / (count - 1) : gap
            guard cut || spare >= 0 else { return nil }
            var group = ButtonGroup()
            for (i, block) in set.enumerated() {
                group.rects.append(CGRect(x: 0, y: CGFloat(i) * (shape.height + max(0, min(gap, spare.rounded(.down)))),
                                          width: fill ? width : shape.width(block),
                                          height: shape.height))
                group.labels.append(.init(role: .name, block: block, x: shape.start(block), baseline: shape.baseline))
            }
            return group
        }
        for size in sizes(from: style.buttonFont.size, to: minSize) {
            if let group = attempt(size) { return group }
        }
        return attempt(minSize, cut: true) ?? ButtonGroup()
    }

    func buttons(at origin: CGPoint, _ items: [MenuPlanner.Item]) -> [PlannedButton] {
        zip(zip(rects, labels), items).map { placed, item in
            PlannedButton(rect: placed.0.offsetBy(dx: origin.x.rounded(), dy: origin.y.rounded()),
                          content: .text(item.word), action: item.action, labels: [placed.1])
        }
    }
}

// MARK: - Title

/// Title (or its art), subtitle and rules, placed from y = 0.
private struct TitleGroup {
    var texts: [PlacedText] = []
    var art: PlacedArt?
    var decor: [PlannedDecor] = []
    var height: CGFloat = 0

    struct Room {
        var x: CGFloat
        var width: CGFloat
        var height: CGFloat
        var maxLines: Int
        var minSize: CGFloat = 52
        var align = TypeBlock.Align.left
        /// Title to subtitle, as the eye sees it.
        var gap: CGFloat
        var ruleAbove: CGSize?
        var ruleBelow: CGSize?
        var ruleGap: CGFloat = 0
    }

    init(_ template: MenuTemplate, style: MenuStyle, in room: Room) {
        let title = template.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = template.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artImage = MenuTitleArt.load(template.look.titleArt)
        guard artImage != nil || !title.isEmpty || !subtitle.isEmpty else { return }

        func rule(_ size: CGSize) {
            let x = room.align == .center ? room.x + (room.width - size.width) / 2 : room.x
            decor.append(PlannedDecor(role: .accentBar, rect: CGRect(x: x, y: height, width: size.width, height: size.height)))
            height += size.height
        }
        func place(_ role: PlacedText.Role, _ block: TypeBlock) {
            // The baseline sits on a whole pixel: every edge of the type is sharper for it.
            let baseline = (height + block.inkTop).rounded(.up)
            texts.append(PlacedText(role: role, block: block, x: room.x, baseline: baseline, width: room.width, align: room.align))
            height = (baseline - block.inkTop + block.height).rounded(.up)
        }

        if let size = room.ruleAbove { rule(size); height += room.ruleGap }
        let below = room.ruleBelow.map { $0.height + room.ruleGap } ?? 0
        let subtitleBlock = subtitle.isEmpty ? nil : Self.subtitle(subtitle, style: style, width: room.width)
        let titleRoom = room.height - height - below - (subtitleBlock.map { $0.height + room.gap + 2 } ?? 0)
        if let artImage {
            let scale = min(1.6, style.titleFont.size / MenuStyle.style(for: style.preset).titleFont.size)
            let box = CGSize(width: min(room.width, max(700, room.width * 0.85) * scale), height: min(titleRoom, style.titleFont.size * 2.4))
            let k = min(box.width / CGFloat(artImage.width), box.height / CGFloat(artImage.height))
            let w = (CGFloat(artImage.width) * k).rounded(), h = (CGFloat(artImage.height) * k).rounded()
            let x = room.align == .center ? room.x + ((room.width - w) / 2).rounded() : room.x
            art = PlacedArt(image: artImage, rect: CGRect(x: x, y: height, width: max(1, w), height: max(1, h)))
            height += h
        } else if !title.isEmpty {
            place(.title, TypeBlock.fitting(style.titleUppercase ? title.uppercased() : title,
                                            font: style.titleFont, tracking: style.titleTracking,
                                            maxWidth: room.width, maxHeight: titleRoom, maxLines: room.maxLines,
                                            minSize: min(room.minSize, style.titleFont.size), lineHeight: style.titleLineHeight))
        }
        if let subtitleBlock {
            if height > 0, !texts.isEmpty || art != nil {
                // Measured from the title's last baseline: a "g" up there
                // shouldn't push this line down.
                let tail = texts.last?.block.inkBottom ?? 0
                height = max(height + 10, height - tail + room.gap)
            }
            place(.subtitle, subtitleBlock)
        }
        if let size = room.ruleBelow { height += room.ruleGap; rule(size) }
    }

    /// "2026 · A film by Someone" breaks at its dots, not around them, when
    /// it needs a second line.
    private static func subtitle(_ text: String, style: MenuStyle, width: CGFloat) -> TypeBlock {
        var text = style.subtitleUppercase ? text.uppercased() : text
        // En spaces around the dots: fonts tuck an "A" into a word space, and
        // the dot would sit off centre.
        text = text.replacingOccurrences(of: #"\s+([·•|])\s+"#, with: "\u{2002}$1\u{2002}", options: .regularExpression)
        // A narrow column gets a third line rather than an ellipsis.
        let maxLines = width < 600 ? 3 : 2
        func fit(_ s: String) -> TypeBlock {
            TypeBlock.fitting(s, font: style.subtitleFont, tracking: style.subtitleTracking, maxWidth: width,
                              maxHeight: CGFloat(maxLines) * MenuPlanner.subtitleMaxHeight / 2, maxLines: maxLines,
                              minSize: 34, lineHeight: 1.22)
        }
        let whole = fit(text)
        guard whole.lines.count > 1 else { return whole }
        let parts = text.components(separatedBy: CharacterSet(charactersIn: "·•|"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // Fill the first line as far as it goes.
        for first in stride(from: parts.count - 1, through: 1, by: -1) {
            let lines = [parts[..<first], parts[first...]].map { $0.joined(separator: "\u{2002}·\u{2002}") }
            let broken = fit(lines.joined(separator: "\n"))
            if broken.lines.count <= max(2, whole.lines.count), broken.fontSize >= whole.fontSize { return broken }
        }
        return whole
    }
}

// MARK: - Planner

enum MenuPlanner {
    /// Room for up to two lines of subtitle.
    static let subtitleMaxHeight: CGFloat = 110
    private static let safe = MenuGeometry.titleSafe

    struct Item {
        var word: String
        var action: MenuAction
    }

    static func plan(template: MenuTemplate, chapters: [Double], hasSubtitles: Bool) -> MenuPlan {
        plan(template: template, content: MenuContent(chapters: chapters.map { DiscChapter(time: $0) },
                                                      hasSubtitles: hasSubtitles))
    }

    static func plan(template: MenuTemplate, content: MenuContent) -> MenuPlan {
        let style = MenuStyle.style(for: template)
        let labels = template.labels
        let settings = template.scenePages.clamped
        let showSubtitles = template.includeSubtitles && content.hasSubtitles

        let scenes = template.includeScenes && content.chapters.count >= 2
            ? content.chapters.enumerated().map { i, chapter in
                Tile(name: template.sceneName(i, in: content.chapters),
                     time: settings.showTimes ? timeString(chapter.time) : nil, action: .playChapter(i))
            } : []
        var extras = template.includeExtras
            ? content.extras.enumerated().map { i, extra in
                Tile(name: extraName(extra, i, labels), time: timeString(extra.duration), action: .playExtra(i))
            } : []

        let scenePages = pageCount(scenes.count, settings)
        var items = [Item(word: labels.text(.play), action: .playFilm)]
        if !scenes.isEmpty { items.append(Item(word: labels.text(.scenes), action: .goToPage(1))) }
        if let only = loneExtra(content, template) {
            items.append(Item(word: only, action: .playExtra(0)))
            extras = []
        } else if !extras.isEmpty {
            items.append(Item(word: labels.text(.extras), action: .goToPage(1 + scenePages)))
        }
        // The two subtitle buttons stay together when the row breaks.
        let second = showSubtitles && items.count > 1 ? items.count : (items.count + 1) / 2
        if showSubtitles {
            items.append(Item(word: labels.text(.subtitlesOn), action: .setSubtitles(on: true)))
            items.append(Item(word: labels.text(.subtitlesOff), action: .setSubtitles(on: false)))
        }

        var main = mainPage(template: template, style: style, items: items, second: max(1, second))
        let placement = place(&main, template.placement)
        main.neighbours = MenuNavigation.neighbours(for: main.buttons.map(\.rect))

        let extraPages = pageCount(extras.count, settings)
        let scene = tilePages(scenes, header: labels.text(.scenes), firstPage: 1, style: style, settings: settings, labels: labels) {
            .scenes(index: $0, of: scenePages, firstChapter: $1, count: $2)
        }
        let extra = tilePages(extras, header: labels.text(.extras), firstPage: 1 + scenePages, style: style, settings: settings, labels: labels) {
            .extras(index: $0, of: extraPages, firstExtra: $1, count: $2)
        }
        return MenuPlan(style: style, pages: [main] + scene + extra, hasScenes: !scenes.isEmpty, hasSubtitles: showSubtitles,
                        placement: placement, scenePageCount: scenePages, extrasPageCount: extraPages)
    }

    static func timeString(_ seconds: Double) -> String {
        let total = max(0, Int((seconds.isFinite ? seconds : 0).rounded(.down)))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private static func pageCount(_ tiles: Int, _ settings: ScenePageSettings) -> Int {
        (tiles + settings.perPage - 1) / settings.perPage
    }

    private static func extraName(_ extra: MenuContent.MenuExtra, _ index: Int, _ labels: MenuLabels) -> String {
        let name = extra.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "\(labels.text(.extras)) \(index + 1)" : name
    }

    /// What the main page's button says when it plays the disc's only extra
    /// itself: "Trailer" tells more than "Extras", and a page with one tile
    /// on it is a detour. A name too long for a button, or the filmmaker's
    /// own word for Extras, keeps the button and the page.
    private static func loneExtra(_ content: MenuContent, _ template: MenuTemplate) -> String? {
        guard template.includeExtras, content.extras.count == 1,
              template.labels.text(.extras) == template.labels.language.word(.extras) else { return nil }
        let name = content.extras[0].name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (1...loneExtraNameLimit).contains(name.count) ? name : nil
    }

    static let loneExtraNameLimit = 18

    // MARK: Main page

    private static func mainPage(template: MenuTemplate, style: MenuStyle, items: [Item], second: Int) -> PlannedPage {
        let words = items.map(\.word)
        var picture = MenuGeometry.frame
        var panel: CGRect?
        var buttons: [PlannedButton]
        let title: TitleGroup
        let titleY: CGFloat

        func rows(gap: CGFloat, centred: Bool) -> ButtonGroup {
            ButtonGroup.rows(words, second: second, style: style, width: safe.width, gap: gap, centred: centred)
        }

        switch style.mainLayout {
        case .lowerLeftRow:
            let row = rows(gap: 60, centred: false)
            let top = safe.maxY - row.size.height
            buttons = row.buttons(at: CGPoint(x: safe.minX, y: top), items)
            title = TitleGroup(template, style: style, in: .init(
                x: safe.minX, width: 1360, height: top - 56 - safe.minY, maxLines: 3, gap: 58))
            titleY = top - 56 - title.height

        case .centredCard:
            // The picture is a 2.40:1 band; the buttons sit in the bar below
            // it, which takes some of the band when they need two rows.
            let row = rows(gap: 20, centred: true)
            let top = safe.maxY - row.size.height
            buttons = row.buttons(at: CGPoint(x: safe.minX, y: top), items)
            // An even height: a moving picture's colour comes in pairs of rows.
            picture = CGRect(x: 0, y: 72, width: 1920, height: ((top - 28 - 72) / 2).rounded(.down) * 2)
            let rule = CGSize(width: 96, height: 3)
            title = TitleGroup(template, style: style, in: .init(
                x: 300, width: 1320, height: picture.height - 120, maxLines: 3, align: .center, gap: 62,
                ruleAbove: rule, ruleBelow: rule, ruleGap: 46))
            titleY = max(safe.minY, picture.midY - title.height / 2)

        case .leftColumn:
            picture = CGRect(x: 700, y: 0, width: 1220, height: 1080)
            let column = ButtonGroup.column(words, style: style, width: 900, height: 440, gap: 8, fill: false)
            let top = safe.maxY - column.size.height
            buttons = column.buttons(at: CGPoint(x: safe.minX, y: top), items)
            title = TitleGroup(template, style: style, in: .init(
                x: safe.minX, width: 1180, height: top - 48 - safe.minY, maxLines: 4, gap: 66,
                ruleAbove: CGSize(width: 96, height: 12), ruleGap: 40))
            titleY = safe.minY

        case .centredRow:
            let row = rows(gap: 28, centred: true)
            let top = safe.maxY - 24 - row.size.height
            buttons = row.buttons(at: CGPoint(x: safe.minX, y: top), items)
            title = TitleGroup(template, style: style, in: .init(
                x: safe.minX, width: safe.width, height: min(560, top - 52 - safe.minY), maxLines: 2, minSize: 72,
                align: .center, gap: 64))
            titleY = top - 52 - title.height

        case .panelColumn:
            panel = panelRect
            let width = panelRect.width - safe.minX - 48
            let column = ButtonGroup.column(words, style: style, width: width, height: 430, gap: 6, fill: true)
            // The title lines up with the words, not with the selected row's
            // edge, which hangs out to the left.
            let inset = column.labels.map(\.x).min() ?? 0
            title = TitleGroup(template, style: style, in: .init(
                x: safe.minX + inset, width: width - inset, height: safe.height - column.size.height - 56, maxLines: 4, minSize: 44, gap: 60,
                ruleBelow: CGSize(width: 64, height: 6), ruleGap: 40))
            // One list, centred on the frame.
            let gap: CGFloat = title.height > 0 ? 44 : 0
            titleY = ((1080 - title.height - gap - column.size.height) / 2).rounded()
            buttons = column.buttons(at: CGPoint(x: safe.minX, y: titleY + title.height + gap), items)

        case .besidePoster:
            picture = posterRect
            let column = ButtonGroup.column(words, style: style, width: 800, height: 400, gap: 4, fill: false)
            // The last label's baseline sits on the poster's bottom edge.
            let last = column.rects.last.map { $0.height - (column.labels.last?.baseline ?? 0) } ?? 0
            let top = min(safe.maxY - column.size.height, posterRect.maxY - column.size.height + last)
            buttons = column.buttons(at: CGPoint(x: safe.minX, y: top), items)
            title = TitleGroup(template, style: style, in: .init(
                x: safe.minX, width: 820, height: top - 64 - safe.minY, maxLines: 4, gap: 62))
            titleY = top - 64 - title.height
        }

        var page = PlannedPage(kind: .main, buttons: buttons, neighbours: [], texts: title.texts, art: title.art,
                               decor: title.decor, picture: picture, panel: panel)
        page.move(.title, dx: 0, dy: titleY.rounded())
        return page
    }

    /// Two thirds as wide as it is tall, like a one-sheet.
    static let posterRect = CGRect(x: 1152, y: 108, width: 576, height: 864)
    static let panelRect = CGRect(x: 0, y: 0, width: 736, height: 1080)

    /// Moves both groups by as much of the wanted offset as keeps them
    /// inside title-safe and off each other, and says how much that was. A
    /// placement that suits one film's title can be shared with a film whose
    /// title is three lines tall, so the buttons give way.
    private static func place(_ page: inout PlannedPage, _ wanted: MenuPlacement) -> MenuPlacement {
        guard !wanted.isDefault else { return wanted }
        let home = page
        func offset(_ want: Double, _ low: CGFloat, _ high: CGFloat, _ safeLow: CGFloat, _ safeHigh: CGFloat) -> CGFloat {
            let least = min(0, safeLow - low).rounded(.up), most = max(0, safeHigh - high).rounded(.down)
            return min(max(CGFloat(want.isFinite ? want : 0).rounded(), least), most)
        }
        var used = wanted
        if let b = page.bounds(of: .title) {
            let dx = offset(wanted.titleX, b.minX, b.maxX, safe.minX, safe.maxX)
            let dy = offset(wanted.titleY, b.minY, b.maxY, safe.minY, safe.maxY)
            page.move(.title, dx: dx, dy: dy)
            (used.titleX, used.titleY) = (Double(dx), Double(dy))
        }
        if let b = page.bounds(of: .buttons) {
            let dx = offset(wanted.buttonsX, b.minX, b.maxX, safe.minX, safe.maxX)
            let dy = offset(wanted.buttonsY, b.minY, b.maxY, safe.minY, safe.maxY)
            page.move(.buttons, dx: dx, dy: dy)
            (used.buttonsX, used.buttonsY) = (Double(dx), Double(dy))
        }
        guard let title = page.bounds(of: .title), let buttons = page.bounds(of: .buttons),
              let titleHome = home.bounds(of: .title), let buttonsHome = home.bounds(of: .buttons) else { return used }
        // No closer than 24, or than the style itself puts them.
        let gap = min(24, max(0, max(titleHome.minY - buttonsHome.maxY, buttonsHome.minY - titleHome.maxY).rounded(.down)))
        let taken = title.insetBy(dx: 0, dy: -gap)
        guard buttons.intersects(taken) else { return used }
        let free = [(taken.minY - buttons.maxY).rounded(.down), (taken.maxY - buttons.minY).rounded(.up)]
            .filter { buttons.minY + $0 >= safe.minY && buttons.maxY + $0 <= safe.maxY }
        guard let dy = free.min(by: { abs($0) < abs($1) }) else {
            page = home
            return MenuPlacement()
        }
        page.move(.buttons, dx: 0, dy: dy)
        used.buttonsY += Double(dy)
        return used
    }

    // MARK: Scene and extras pages

    private struct Tile {
        var name: String
        var time: String?
        var action: MenuAction
    }

    /// Space around a thumbnail for the selection ring.
    static let ringMargin: CGFloat = 12

    private static func tilePages(_ tiles: [Tile], header: String, firstPage: Int, style: MenuStyle,
                                  settings: ScenePageSettings, labels: MenuLabels,
                                  kind: (_ index: Int, _ first: Int, _ count: Int) -> PlannedPage.Kind) -> [PlannedPage] {
        let count = pageCount(tiles.count, settings)
        // A page that never fills its grid gets a smaller grid and bigger pictures.
        var grid = settings
        if count == 1 {
            // Four make a square rather than a row and a leftover.
            grid.columns = tiles.count == 4 && grid.rows == 2 ? 2 : min(grid.columns, max(2, tiles.count))
            grid.rows = min(grid.rows, (tiles.count + grid.columns - 1) / grid.columns)
        }
        // The same for every page, so the pictures don't change size on Next.
        let label = tileLabel(for: tiles, grid: grid, style: style)
        return (0..<count).map { index in
            let first = index * settings.perPage
            let shown = Array(tiles[first..<min(first + settings.perPage, tiles.count)])
            var nav = [Item(word: labels.text(.mainMenu), action: .goToPage(0))]
            if index > 0 { nav.append(Item(word: labels.text(.previous), action: .goToPage(firstPage + index - 1))) }
            if index < count - 1 { nav.append(Item(word: labels.text(.next), action: .goToPage(firstPage + index + 1))) }
            let indicator = count > 1 ? "\(index + 1) / \(count)" : nil
            let kind = kind(index, first, shown.count)
            return style.mainLayout == .panelColumn
                ? panelTilePage(kind, shown, header, indicator, nav, grid, label, style)
                : tilePage(kind, shown, header, indicator, nav, grid, label, style)
        }
    }

    private static func headerBlock(_ header: String, style: MenuStyle, width: CGFloat) -> TypeBlock {
        TypeBlock.fitting(style.headerUppercase ? header.uppercased() : header, font: style.headerFont,
                          tracking: style.headerTracking, maxWidth: width, maxHeight: 130, maxLines: 1, minSize: 48, lineHeight: 1.1)
    }

    /// Header on top, tiles, and Main Menu / Previous / Next along the bottom.
    private static func tilePage(_ kind: PlannedPage.Kind, _ tiles: [Tile], _ header: String, _ indicator: String?,
                                 _ nav: [Item], _ grid: ScenePageSettings, _ label: TileLabel, _ style: MenuStyle) -> PlannedPage {
        let centred = style.mainLayout == .centredCard || style.mainLayout == .centredRow
        // Words line up with the pictures; the rings around them hang out.
        let column = safe.insetBy(dx: ringMargin, dy: 0)
        var texts: [PlacedText] = []
        var decor: [PlannedDecor] = []

        let head = headerBlock(header, style: style, width: column.width - 400)
        let number = indicator.map { TypeBlock.line($0, font: style.labelFont, tracking: 1) }
        let baseline = (safe.minY + max(head.inkTop, number?.inkTop ?? 0)).rounded(.up)
        texts.append(PlacedText(role: .header, block: head, x: column.minX, baseline: baseline, width: column.width,
                                align: centred ? .center : .left))
        if let number {
            texts.append(PlacedText(role: .indicator, block: number, x: column.minX, baseline: baseline, width: column.width, align: .right))
        }
        var top = baseline + max(head.inkBottom, 14).rounded(.up) + 20
        if style.mainLayout == .centredCard {
            decor.append(PlannedDecor(role: .hairline, rect: CGRect(x: column.minX, y: top - 4, width: column.width, height: 2)))
            top += 18
        }

        // Main Menu at the left, the rest at the right; or all together.
        // Poster's labels step right when selected, which leaves them no
        // right edge to line up on, and brings them close to the next one.
        let row = ButtonGroup.rows(nav.map(\.word), second: 1, style: style, width: column.width,
                                   gap: style.selection == .dash ? 84 : 48, centred: centred)
        let navTop = safe.maxY - row.size.height
        var navButtons = row.buttons(at: CGPoint(x: column.minX, y: navTop), nav)
        if !centred, style.selection != .dash {
            // Row by row: long words can leave Previous next to Main Menu and
            // Next on its own below.
            let ends = Dictionary(grouping: navButtons, by: \.rect.minY).mapValues { $0.map(\.rect.maxX).max() ?? 0 }
            for i in navButtons.indices.dropFirst() {
                navButtons[i].rect.origin.x += column.maxX - ends[navButtons[i].rect.minY, default: column.maxX]
            }
        }

        let area = CGRect(x: safe.minX, y: top, width: safe.width, height: navTop - 30 - top)
        var buttons = label.place == .right
            ? besideTiles(tiles, in: area, grid, label, style, centred: centred)
            : belowTiles(tiles, in: area, grid, label, style, centred: centred)
        buttons += navButtons
        return PlannedPage(kind: kind, buttons: buttons, neighbours: MenuNavigation.neighbours(for: buttons.map(\.rect)),
                           texts: texts, decor: decor)
    }

    /// Pictures as large as the space allows, name and time under each.
    private static func belowTiles(_ tiles: [Tile], in area: CGRect, _ grid: ScenePageSettings, _ label: TileLabel,
                                   _ style: MenuStyle, centred: Bool) -> [PlannedButton] {
        let cols = CGFloat(grid.columns), rows = CGFloat(grid.rows)
        let line = (label.size * 1.2).rounded()
        let labelHeight = line * (label.place == .stacked ? 2 : 1) + 8
        let rowGap: CGFloat = 10
        let cellHeight = ((area.height - rowGap * (rows - 1)) / rows).rounded(.down)
        let thumbWidth = min((cellHeight - 2 * ringMargin - labelHeight) * 16 / 9, tileWidth(grid) - 2 * ringMargin)
        let thumb = CGSize(width: (thumbWidth / 2).rounded(.down) * 2, height: (thumbWidth * 9 / 32).rounded(.down) * 2)
        let cell = CGSize(width: thumb.width + 2 * ringMargin, height: thumb.height + 2 * ringMargin + labelHeight)
        let spread = (area.width - cols * cell.width) / max(1, cols - 1)
        // Two pictures pushed to opposite edges would look like strangers.
        let gap = min(spread, centred || grid.columns == 2 ? 56 : spread).rounded(.down)
        let spare = area.height - rows * cell.height - rowGap * (rows - 1)

        return tiles.enumerated().map { k, tile in
            let r = k / grid.columns, c = k % grid.columns
            var x = area.minX + CGFloat(c) * (cell.width + gap)
            if centred {
                // A short last row sits in the middle too.
                let inRow = CGFloat(min(grid.columns, tiles.count - r * grid.columns))
                x += ((area.width - inRow * cell.width - (inRow - 1) * gap) / 2).rounded()
            }
            let rect = CGRect(x: x, y: (area.minY + spare / 2).rounded() + CGFloat(r) * (cell.height + rowGap),
                              width: cell.width, height: cell.height)
            let picture = CGRect(origin: CGPoint(x: rect.minX + ringMargin, y: rect.minY + ringMargin), size: thumb)
            let time = label.time(tile, style)
            let room = thumb.width - (label.place == .stacked ? 0 : time.map { $0.width + TileLabel.gap } ?? 0)
            let name = TypeBlock.truncated(tile.name, font: label.font, tracking: style.labelTracking, maxWidth: room)
            let first = (2 * ringMargin + thumb.height + (line + name.capHeight) / 2).rounded()
            var labels = [PlannedButton.Label(role: .name, block: name, x: ringMargin, baseline: first)]
            if let time {
                labels.append(label.place == .stacked
                    ? .init(role: .time, block: time, x: ringMargin, baseline: first + line)
                    : .init(role: .time, block: time, x: ringMargin + thumb.width - time.width, baseline: first))
            }
            return button(tile, rect, picture, labels)
        }
    }

    /// Two columns leave room to the right of each picture, enough for a
    /// name three or four lines long.
    private static func besideTiles(_ tiles: [Tile], in area: CGRect, _ grid: ScenePageSettings, _ label: TileLabel,
                                    _ style: MenuStyle, centred: Bool) -> [PlannedButton] {
        let cellWidth = tileWidth(grid), rows = CGFloat(grid.rows)
        let thumb = CGSize(width: 384, height: 216)
        let cellHeight = thumb.height + 2 * ringMargin
        let rowGap = min(56, area.height - rows * cellHeight).rounded(.down)
        let top = (area.minY + (area.height - rows * cellHeight - rowGap * (rows - 1)) / 2).rounded()
        let textX = ringMargin + thumb.width + 28, textY = ringMargin + 8

        return tiles.enumerated().map { k, tile in
            let r = k / grid.columns, c = k % grid.columns
            let isAlone = c == 0 && k == tiles.count - 1
            let x = centred && isAlone ? (area.midX - cellWidth / 2).rounded() : area.minX + CGFloat(c) * (cellWidth + tileGap)
            let rect = CGRect(x: x, y: top + CGFloat(r) * (cellHeight + rowGap), width: cellWidth, height: cellHeight)
            let picture = CGRect(origin: CGPoint(x: rect.minX + ringMargin, y: rect.minY + ringMargin), size: thumb)
            let line = label.size * 1.2
            // Taller than its line in a script face such as Zapfino.
            let timeRoom = max(line, label.time(tile, style).map { $0.height + 8 } ?? 0)
            let name = TypeBlock.fitting(tile.name, font: label.font, tracking: style.labelTracking,
                                         maxWidth: cellWidth - textX - ringMargin,
                                         maxHeight: cellHeight - textY - timeRoom, maxLines: 4,
                                         minSize: 36, lineHeight: 1.2)
            // Level with the top of the picture.
            let first = (textY + name.inkTop).rounded()
            var labels = [PlannedButton.Label(role: .name, block: name, x: textX, baseline: first)]
            var small = label
            small.font.size = name.fontSize
            if let time = small.time(tile, style) {
                let last = first + CGFloat(name.lines.count - 1) * name.pitch
                let below = max(name.fontSize * 1.2, name.inkBottom + time.inkTop + 4)
                labels.append(.init(role: .time, block: time, x: textX, baseline: (last + below).rounded()))
            }
            return button(tile, rect, picture, labels)
        }
    }

    /// Least space between two tiles.
    private static let tileGap: CGFloat = 24

    /// Widest a tile can be in a grid across the title-safe area.
    private static func tileWidth(_ grid: ScenePageSettings) -> CGFloat {
        let cols = CGFloat(grid.columns)
        return ((safe.width - tileGap * (cols - 1)) / cols).rounded(.down)
    }

    private static func button(_ tile: Tile, _ rect: CGRect, _ thumb: CGRect, _ labels: [PlannedButton.Label]) -> PlannedButton {
        let content: PlannedButton.Content
        if case .playExtra(let n) = tile.action {
            content = .extra(index: n, thumb: thumb, name: tile.name, time: tile.time)
        } else if case .playChapter(let n) = tile.action {
            content = .scene(chapter: n, thumb: thumb, scene: tile.name, time: tile.time)
        } else {
            content = .text(tile.name)
        }
        return PlannedButton(rect: rect, content: content, action: tile.action, labels: labels)
    }

    /// How the words that go with the pictures are set, the same on every page.
    private struct TileLabel {
        enum Place {
            /// Under the picture, name at the left and time at the right.
            case inline
            /// Under the picture, time under the name.
            case stacked
            /// Beside the picture.
            case right
        }
        var font: MenuFont
        var place: Place
        var hasTime: Bool
        /// The Sidebar's narrow tiles break names over two lines.
        var nameLines = 1

        var size: CGFloat { font.size }
        static let gap: CGFloat = 22

        func time(_ tile: Tile, _ style: MenuStyle) -> TypeBlock? {
            tile.time.map { TypeBlock.line($0, font: style.labelFont.sized(size), tracking: style.labelTracking) }
        }
    }

    /// Name and time share a line while every name fits beside its time,
    /// if need be a size smaller. When one doesn't, times move under the
    /// names rather than cut "The Long Way Home" to "The Long Way…".
    private static func tileLabel(for tiles: [Tile], grid: ScenePageSettings, style: MenuStyle) -> TileLabel {
        let font = style.labelFont.resolved(for: tiles.map(\.name).joined())
        let small = font.sized(36)
        let hasTime = tiles.contains { $0.time != nil }
        if style.mainLayout == .panelColumn {
            let width: CGFloat = grid.columns == 2 ? 520 : 336
            let long = tiles.contains { TypeBlock.line($0.name, font: small).width > width }
            return TileLabel(font: small, place: .stacked, hasTime: hasTime, nameLines: long ? 2 : 1)
        }
        if grid.columns == 2, grid.rows == 2 { return TileLabel(font: font, place: .right, hasTime: hasTime) }

        // The pictures come out at least this wide: narrower when two rows
        // of them have two-line labels.
        let wide = min(tileWidth(grid) - 2 * ringMargin, grid.rows == 1 ? 620 : 400)
        let narrow = grid.rows == 1 ? wide : 352
        func fits(_ label: TileLabel) -> Bool {
            tiles.allSatisfy { tile in
                let name = TypeBlock.line(tile.name, font: label.font, tracking: style.labelTracking).width
                let time = label.place == .inline ? label.time(tile, style).map { $0.width + TileLabel.gap } ?? 0 : 0
                return name + time <= (label.place == .inline ? wide : narrow)
            }
        }
        let below: TileLabel.Place = hasTime ? .stacked : .inline
        let tries = [TileLabel(font: font, place: .inline, hasTime: hasTime), TileLabel(font: small, place: .inline, hasTime: hasTime),
                     TileLabel(font: font, place: below, hasTime: hasTime), TileLabel(font: small, place: below, hasTime: hasTime)]
        return tries.first(where: fits) ?? tries[3]
    }

    /// The Sidebar keeps its panel: header and buttons in it, tiles beside
    /// it with room for two lines of name.
    private static func panelTilePage(_ kind: PlannedPage.Kind, _ tiles: [Tile], _ header: String, _ indicator: String?,
                                      _ nav: [Item], _ grid: ScenePageSettings, _ label: TileLabel, _ style: MenuStyle) -> PlannedPage {
        let panel = CGRect(x: 0, y: 0, width: 568, height: 1080)
        let width = panel.width - safe.minX - 44
        let head = headerBlock(header, style: style, width: width - 40)
        let baseline = (safe.minY + ringMargin + head.inkTop).rounded(.up)
        let column = ButtonGroup.column(nav.map(\.word), style: style, width: width, height: 320, gap: 6, fill: true)
        // In line with the words in the list, as on the main page.
        let inset = column.labels.map(\.x).min() ?? 0
        var texts = [PlacedText(role: .header, block: head, x: safe.minX + inset, baseline: baseline, width: width - inset, align: .left)]
        if let indicator {
            texts.append(PlacedText(role: .indicator, block: TypeBlock.line(indicator, font: style.labelFont),
                                    x: safe.minX + inset, baseline: baseline + 66, width: width - inset, align: .left))
        }
        let navButtons = column.buttons(at: CGPoint(x: safe.minX, y: safe.maxY - column.size.height), nav)

        let left = panel.maxX + 44, gap: CGFloat = 12
        let cols = CGFloat(grid.columns)
        let cellWidth = ((safe.maxX - left - gap * (cols - 1)) / cols).rounded(.down)
        let size = label.size, line = (size * 1.2).rounded()
        let nameLines = label.nameLines
        let labelHeight = line * CGFloat(nameLines + (label.hasTime ? 1 : 0)) + 14
        let rows = CGFloat(grid.rows)
        let cellHeight = ((safe.height - 18 * (rows - 1)) / rows).rounded(.down)
        let thumbWidth = min(cellWidth - 2 * ringMargin, (cellHeight - 2 * ringMargin - labelHeight) * 16 / 9)
        let thumb = CGSize(width: (thumbWidth / 2).rounded(.down) * 2, height: (thumbWidth * 9 / 32).rounded(.down) * 2)
        let tileHeight = 2 * ringMargin + thumb.height + labelHeight
        // Two rows reach from the header down to the panel's last button.
        let rowGap = max(18, min(96, (safe.height - rows * tileHeight) / max(1, rows - 1))).rounded(.down)

        var buttons = tiles.enumerated().map { k, tile -> PlannedButton in
            let name = TypeBlock.fitting(tile.name, font: label.font, tracking: 0, maxWidth: thumb.width,
                                         maxHeight: line * CGFloat(nameLines), maxLines: nameLines, minSize: size, lineHeight: 1.2)
            let rect = CGRect(x: left + CGFloat(k % grid.columns) * (cellWidth + gap),
                              y: safe.minY + CGFloat(k / grid.columns) * (tileHeight + rowGap),
                              width: thumb.width + 2 * ringMargin,
                              height: tileHeight - line * CGFloat(nameLines - name.lines.count))
            let first = (2 * ringMargin + thumb.height + 4 + name.capHeight).rounded()
            var labels = [PlannedButton.Label(role: .name, block: name, x: ringMargin, baseline: first)]
            if let time = tile.time {
                labels.append(.init(role: .time, block: TypeBlock.line(time, font: style.labelFont.sized(size)),
                                    x: ringMargin, baseline: first + CGFloat(name.lines.count) * line))
            }
            return button(tile, rect, CGRect(origin: CGPoint(x: rect.minX + ringMargin, y: rect.minY + ringMargin), size: thumb), labels)
        }
        let tileCount = buttons.count
        let amongTiles = MenuNavigation.neighbours(for: buttons.map(\.rect))
        buttons += navButtons
        var neighbours = MenuNavigation.neighbours(for: buttons.map(\.rect))
        // Left from any first tile leads into the panel, and Right out of it.
        for i in 0..<tileCount {
            if neighbours[i].left == nil { neighbours[i].left = tileCount }
            neighbours[i].up = amongTiles[i].up
            neighbours[i].down = amongTiles[i].down
        }
        for i in tileCount..<buttons.count {
            neighbours[i].right = min(grid.columns * ((tileCount - 1) / grid.columns), tileCount - 1)
            // Up and Down stay in the panel's own list.
            neighbours[i].up = i > tileCount ? i - 1 : nil
            neighbours[i].down = i < buttons.count - 1 ? i + 1 : nil
        }
        return PlannedPage(kind: kind, buttons: buttons, neighbours: neighbours, texts: texts, decor: [], panel: panel)
    }
}
