import XCTest
import CoreGraphics
@testable import Lacquer

/// How the six menu styles look and hold up: layouts under every
/// combination of content, looks and placement, moving backgrounds, the
/// disc's graphics limits, and the live preview's speed.
final class MenuLookTests: XCTestCase {

    // MARK: Fixtures

    private static let chapterNames = ["Harbour Lights", "The Letter", "Night Crossing", "Marta Alone", "What the Captain Saw", "Morning",
                                       "The Long Way Home", "Ebb Tide"]

    private func content(chapters: Int = 8, extras: Int = 4, subtitles: Bool = true, named: Bool = true) -> MenuContent {
        let film = URL(fileURLWithPath: "/films/Night Ferry.mov")
        let names = ["Trailer", "Deleted Scenes", "Making Night Ferry: Eleven Nights on the Water", "Q&A at the Premiere"]
        return MenuContent(
            chapters: (0..<chapters).map { DiscChapter(time: Double($0) * 611, name: named && $0 < Self.chapterNames.count ? Self.chapterNames[$0] : "") },
            extras: (0..<extras).map {
                .init(name: $0 < names.count ? names[$0] : "Extra \($0 + 1)", film: film, duration: 95 + Double($0) * 640, frame: 10)
            },
            hasSubtitles: subtitles)
    }

    private func template(_ style: MenuStylePreset, title: String = "Night Ferry",
                          subtitle: String = "2026  ·  A film by Joshua Land") -> MenuTemplate {
        var t = MenuTemplate()
        t.title = title
        t.subtitle = subtitle
        t.style = style
        return t
    }

    private func still(_ scene: Int, width: Int = 1920, height: Int = 1080) -> CGImage {
        SnapshotFilm.draw(scene, width: width, height: height, drift: 0.3)
    }

    private func pictures(_ scene: Int, still own: CGImage? = nil) -> MenuPictures {
        var tiles: [MenuPictures.Tile: CGImage] = [:]
        for i in 0..<40 {
            tiles[.scene(i)] = SnapshotFilm.draw(i % 6, width: 640, height: 360, drift: 0.2)
            tiles[.extra(i)] = SnapshotFilm.draw((i + 3) % 6, width: 640, height: 360, drift: 0.7)
        }
        return MenuPictures(still: own ?? still(scene), tiles: tiles)
    }

    /// White lettering on a whole transparent frame, as title art often comes.
    private func writeTitleArt(to url: URL) throws {
        let c = MenuCanvas(width: 1920, height: 1080, opaque: false)
        let block = TypeBlock.line("NIGHT FERRY", font: MenuFont(face: .named("Futura-CondensedExtraBold"), size: 200), tracking: 6)
        c.draw(block, atX: 400, baseline: 560, color: MenuColor(hex: 0xFFE9C9))
        c.fill(CGRect(x: 400, y: 600, width: block.width, height: 14), MenuColor(hex: 0xE2543B))
        try MenuImageIO.writePNG(c.makeImage(), to: url)
    }

    // MARK: Layout

    private let safe = MenuGeometry.titleSafe

    /// Everything a person could be stopped by on a page, whatever the
    /// template says.
    private func assertUsable(_ page: PlannedPage, _ what: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        for b in page.buttons {
            XCTAssertTrue(safe.contains(b.rect), "\(what()): button \(b.rect) leaves title-safe", file: file, line: line)
            XCTAssertEqual(b.rect, b.rect.integral, what(), file: file, line: line)
            XCTAssertFalse(b.labels.isEmpty, what(), file: file, line: line)
            for label in b.labels {
                XCTAssertLessThanOrEqual(label.x + label.block.width, b.rect.width + 0.5, "\(what()): a label runs out of its button", file: file, line: line)
                XCTAssertLessThanOrEqual(label.baseline + label.block.inkBottom, b.rect.height, "\(what()): a label is cut off below", file: file, line: line)
                XCTAssertGreaterThanOrEqual(label.baseline - label.block.inkTop, 0, "\(what()): a label is cut off above", file: file, line: line)
            }
        }
        for (i, a) in page.buttons.enumerated() {
            for b in page.buttons[(i + 1)...] {
                XCTAssertFalse(a.rect.intersects(b.rect), "\(what()): \(a.rect) overlaps \(b.rect)", file: file, line: line)
            }
        }
        for t in page.texts {
            XCTAssertTrue(safe.insetBy(dx: -0.5, dy: -0.5).contains(t.bounds), "\(what()): \(t.role) \(t.bounds) leaves title-safe", file: file, line: line)
        }
        if let art = page.art { XCTAssertTrue(safe.insetBy(dx: -0.5, dy: -0.5).contains(art.rect), "\(what()): title art \(art.rect)", file: file, line: line) }

        // Every arrow goes the way it points. Up and Down leave the row, and
        // from a tile they find the next tile that way if there is one.
        func isTile(_ i: Int) -> Bool { page.buttons[i].content.thumb != nil }
        for (i, n) in page.neighbours.enumerated() {
            let here = page.buttons[i].rect
            func rect(_ j: Int) -> CGRect { page.buttons[j].rect }
            if let j = n.up { XCTAssertLessThanOrEqual(rect(j).maxY, here.minY, "\(what()): Up from \(i) goes to \(j)", file: file, line: line) }
            if let j = n.down { XCTAssertGreaterThanOrEqual(rect(j).minY, here.maxY, "\(what()): Down from \(i) goes to \(j)", file: file, line: line) }
            if let j = n.left { XCTAssertLessThan(rect(j).midX, here.midX, "\(what()): Left from \(i) goes to \(j)", file: file, line: line) }
            if let j = n.right { XCTAssertGreaterThan(rect(j).midX, here.midX, "\(what()): Right from \(i) goes to \(j)", file: file, line: line) }
            guard isTile(i) else { continue }
            if page.buttons.indices.contains(where: { isTile($0) && rect($0).maxY <= here.minY }) {
                XCTAssertTrue(n.up.map(isTile) ?? false, "\(what()): Up from tile \(i) misses the tiles above it", file: file, line: line)
            }
            if page.panel != nil, page.buttons.indices.contains(where: { isTile($0) && rect($0).minY >= here.maxY }) {
                XCTAssertTrue(n.down.map(isTile) ?? false, "\(what()): Down from tile \(i) misses the tiles below it", file: file, line: line)
            }
        }

        // Any button from any other with the arrows alone.
        for start in page.buttons.indices {
            var reached: Set<Int> = [start], queue = [start]
            while let i = queue.popLast() {
                let n = page.neighbours[i]
                for t in [n.up, n.down, n.left, n.right].compactMap({ $0 }) where reached.insert(t).inserted { queue.append(t) }
            }
            XCTAssertEqual(reached.count, page.buttons.count, "\(what()): can't reach everything from button \(start)", file: file, line: line)
        }
    }

    private func assertTitleClearOfButtons(_ page: PlannedPage, _ what: String) {
        guard let title = page.bounds(of: .title), let buttons = page.bounds(of: .buttons) else { return }
        XCTAssertFalse(title.intersects(buttons), "\(what): title \(title) runs into the buttons \(buttons)")
    }

    func testEveryStyleHoldsEveryLanguageTitleAndGrid() {
        let titles = ["Night Ferry", "", "The Assassination of Jesse James by the Coward Robert Ford", "夜のフェリー"]
        for style in MenuStylePreset.allCases {
            for (i, language) in MenuLabels.Language.allCases.enumerated() {
                for (j, content) in [content(), content(chapters: 14, extras: 9), content(chapters: 0, extras: 2, subtitles: false)].enumerated() {
                    var t = template(style, title: titles[(i + j) % titles.count], subtitle: i % 3 == 0 ? "" : "2026  ·  A film by Someone")
                    t.labels.language = language
                    t.scenePages.columns = 2 + (i + j) % 2
                    t.scenePages.rows = 1 + (i + j) / 2 % 2
                    let plan = MenuPlanner.plan(template: t, content: content)
                    XCTAssertEqual(plan.pages.count, 1 + plan.scenePageCount + plan.extrasPageCount)
                    for (n, page) in plan.pages.enumerated() { assertUsable(page, "\(style) \(language) content \(j) page \(n)") }
                    assertTitleClearOfButtons(plan.pages[0], "\(style) \(language) content \(j)")
                }
            }
        }
    }

    func testTheLongestWordsAPersonCanTypeStillFit() {
        for style in MenuStylePreset.allCases {
            for word in [String(repeating: "W", count: MenuLabels.maxLength), "Jump to a Favourite Scene Ju"] {
                var t = template(style)
                for key in MenuLabels.Key.allCases { t.labels.set(word, for: key) }
                t.look.titleScale = 1.6
                let plan = MenuPlanner.plan(template: t, content: content(chapters: 14, named: false))
                for page in plan.pages { assertUsable(page, "\(style) \(word)") }
                assertTitleClearOfButtons(plan.pages[0], "\(style) \(word)")
            }
        }
    }

    /// Words of different lengths break the bottom row in different places.
    func testMainMenuPreviousAndNextFitWhateverTheySay() {
        let words = ["Menu", "Back to the Main Menu", "Earlier Scenes in the Film", String(repeating: "W", count: MenuLabels.maxLength)]
        for style in MenuStylePreset.allCases {
            for main in words {
                for previous in words {
                    for next in words {
                        var t = template(style)
                        t.labels.set(main, for: .mainMenu)
                        t.labels.set(previous, for: .previous)
                        t.labels.set(next, for: .next)
                        // The middle one of three pages has all three.
                        t.scenePages.columns = 2
                        t.scenePages.rows = 1
                        let page = MenuPlanner.plan(template: t, content: content(chapters: 5, extras: 0)).pages[2]
                        assertUsable(page, "\(style) “\(main)” “\(previous)” “\(next)”")
                    }
                }
            }
        }
    }

    /// Names that need one line and names that need two, next to each other
    /// and over each other, on every size of page.
    func testTheArrowsWorkAmongNamesOfAnyLength() {
        let names = ["Dawn", "What the Captain Saw From the Bridge That Night", "The Letter",
                     "Making Night Ferry: Eleven Nights on the Water", String(repeating: "Wide ", count: 12)]
        for style in MenuStylePreset.allCases {
            for font in [nil, "Zapfino"] {
                for columns in ScenePageSettings.columnRange {
                    for rows in ScenePageSettings.rowRange {
                        for (chapters, extras, shift) in [(11, 8, 0), (11, 3, 1), (10, 7, 2), (9, 4, 4)] {
                            var t = template(style)
                            t.look.bodyFont = font
                            t.scenePages.columns = columns
                            t.scenePages.rows = rows
                            var c = content(chapters: chapters, extras: extras)
                            // Not in step with the columns, so short and long meet both ways.
                            for i in c.chapters.indices { c.chapters[i].name = names[(i * i + shift) % names.count] }
                            for i in c.extras.indices { c.extras[i].name = names[(i * i + shift) % names.count] }
                            for (n, page) in MenuPlanner.plan(template: t, content: c).pages.enumerated().dropFirst() {
                                assertUsable(page, "\(style) \(font ?? "") \(columns)×\(rows), names from \(shift), page \(n)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testLooksNeverPushAnythingOffTheScreen() {
        for style in MenuStylePreset.allCases {
            for family in ["Zapfino", "Impact", "Courier New", "No Such Font"] {
                for scale in [0.6, 1.6, .nan] {
                    var t = template(style)
                    t.look.titleFont = family
                    t.look.bodyFont = family
                    t.look.titleScale = scale
                    let plan = MenuPlanner.plan(template: t, content: content())
                    for page in plan.pages { assertUsable(page, "\(style) \(family) ×\(scale)") }
                    assertTitleClearOfButtons(plan.pages[0], "\(style) \(family) ×\(scale)")
                }
            }
        }
    }

    // MARK: Buttons and extras

    func testTheMainPageOffersEverythingInOrder() {
        for style in MenuStylePreset.allCases {
            let plan = MenuPlanner.plan(template: template(style), content: content())
            XCTAssertEqual(plan.pages[0].buttons.map(\.action),
                           [.playFilm, .goToPage(1), .goToPage(3), .setSubtitles(on: true), .setSubtitles(on: false)])
            guard case .extras(0, 1, 0, 4) = plan.pages[3].kind else { return XCTFail("page 3 should be the extras") }

            var none = template(style)
            none.includeExtras = false
            XCTAssertEqual(MenuPlanner.plan(template: none, content: content()).extrasPageCount, 0)
        }
    }

    func testExtrasPageLikeScenes() {
        let plan = MenuPlanner.plan(template: template(.fullFrame), content: content(chapters: 3, extras: 14))
        XCTAssertEqual(plan.extrasPageCount, 3)
        let pages = plan.pages.dropFirst(2)
        XCTAssertEqual(pages.flatMap(\.buttons).compactMap { if case .playExtra(let n) = $0.action { return n } else { return nil } }, Array(0..<14))
        XCTAssertEqual(pages.map { $0.buttons.compactMap { if case .goToPage(let n) = $0.action { return n } else { return nil } } },
                       [[0, 3], [0, 2, 4], [0, 3]])
        guard case .extra(0, _, let name, let time) = plan.pages[2].buttons[0].content else { return XCTFail("no extra in the first tile") }
        XCTAssertEqual(name, "Trailer")
        XCTAssertEqual(time, "1:35")
    }

    func testASingleExtraIsPlayedFromTheMainPage() {
        var t = template(.sidebar)
        let one = content(extras: 1)
        func button(_ t: MenuTemplate, _ c: MenuContent) -> (String, MenuAction) {
            let b = MenuPlanner.plan(template: t, content: c).pages[0].buttons[2]
            guard case .text(let word) = b.content else { return ("", b.action) }
            return (word, b.action)
        }
        XCTAssertTrue(button(t, one) == ("Trailer", .playExtra(0)))
        XCTAssertEqual(MenuPlanner.plan(template: t, content: one).extrasPageCount, 0)

        // A name that says too much for a button gets the page back.
        var long = one
        long.extras[0].name = "Making Night Ferry: Eleven Nights on the Water"
        XCTAssertTrue(button(t, long) == ("Extras", .goToPage(3)))
        XCTAssertEqual(MenuPlanner.plan(template: t, content: long).extrasPageCount, 1)

        // So does the filmmaker's own word for it.
        t.labels.set("Bonus Reel", for: .extras)
        XCTAssertTrue(button(t, one) == ("Bonus Reel", .goToPage(3)))
    }

    // MARK: Placement

    func testDraggingStopsAtTheSafeAreaAndSaysWhere() throws {
        for style in MenuStylePreset.allCases {
            for (x, y) in [(5000.0, 5000.0), (-5000, -5000), (5000, -5000), (.nan, .infinity)] {
                var t = template(style)
                t.placement = MenuPlacement(titleX: x, titleY: y, buttonsX: x, buttonsY: y)
                let plan = MenuPlanner.plan(template: t, content: content())
                assertUsable(plan.pages[0], "\(style) dragged by \(x), \(y)")
                XCTAssertTrue(plan.placement.titleX.isFinite && plan.placement.buttonsY.isFinite)

                // What it says it used gives the same page again.
                t.placement = plan.placement
                let again = MenuPlanner.plan(template: t, content: content())
                XCTAssertEqual(again.placement, plan.placement)
                XCTAssertEqual(again.pages[0].buttons.map(\.rect), plan.pages[0].buttons.map(\.rect))

                // And the page moved by exactly that much.
                let still = MenuPlanner.plan(template: template(style), content: content()).pages[0]
                for (group, dx, dy) in [(MenuGroup.title, plan.placement.titleX, plan.placement.titleY),
                                        (.buttons, plan.placement.buttonsX, plan.placement.buttonsY)] {
                    let before = try XCTUnwrap(still.bounds(of: group)), after = try XCTUnwrap(plan.pages[0].bounds(of: group))
                    XCTAssertEqual(after.minX - before.minX, dx, accuracy: 0.01)
                    XCTAssertEqual(after.minY - before.minY, dy, accuracy: 0.01)
                }
            }
        }
    }

    func testAnUndraggedPageReportsNoPlacement() {
        for style in MenuStylePreset.allCases {
            XCTAssertTrue(MenuPlanner.plan(template: template(style), content: content()).placement.isDefault, "\(style)")
        }
    }

    /// The bounds have to hold everything drawn for the group, or a drag
    /// could push part of it off the screen.
    func testGroupBoundsHoldWhatIsDrawn() throws {
        for style in MenuStylePreset.allCases {
            let page = MenuPlanner.plan(template: template(style), content: content()).pages[0]
            let title = try XCTUnwrap(page.bounds(of: .title)), buttons = try XCTUnwrap(page.bounds(of: .buttons))
            for t in page.texts { XCTAssertTrue(title.contains(t.bounds), "\(style)") }
            for d in page.decor where d.role == .accentBar { XCTAssertTrue(title.contains(d.rect), "\(style)") }
            for b in page.buttons { XCTAssertTrue(buttons.contains(b.rect), "\(style)") }

            let bare = MenuPlanner.plan(template: template(style, title: " ", subtitle: ""), content: content())
            XCTAssertNil(bare.pages[0].bounds(of: .title), "\(style): no title, so nothing to drag")
            XCTAssertNil(bare.pages[1].bounds(of: .buttons), "\(style): only the main page has groups")
        }
    }

    // MARK: Looks

    func testShadeZeroLeavesThePictureAlone() {
        let picture = still(2)
        let bytes = MenuImageIO.straightRGBA(picture)
        /// Largest difference from the picture along the frame's right edge, where no style puts words.
        func change(_ style: MenuStylePreset, _ shade: Double) -> Int {
            var t = template(style)
            t.look.shade = shade
            let plan = MenuPlanner.plan(template: t, content: content())
            let page = MenuRenderer.composePage(plan: plan, index: 0, pictures: MenuPictures(still: picture))
            let drawn = MenuImageIO.straightRGBA(page.background)
            var most = 0
            for y in stride(from: 100, to: 980, by: 20) {
                let i = (y * 1920 + 1900) * 4
                for c in 0..<3 { most = max(most, abs(Int(drawn[i + c]) - Int(bytes[i + c]))) }
            }
            return most
        }
        for style in [MenuStylePreset.fullFrame, .marquee] {
            XCTAssertLessThanOrEqual(change(style, 0), 2, "\(style)")
            XCTAssertGreaterThan(change(style, 1), 20, "\(style)")
            XCTAssertGreaterThan(change(style, 1.5), change(style, 1), "\(style)")
        }
        // The Sidebar's picture is clear at any shade: only its panel fades.
        XCTAssertLessThanOrEqual(change(.sidebar, 1.5), 2)
    }

    /// White words over a white picture, with the scrims switched off.
    func testWordsHoldUpOnTheirOwnWithoutShade() throws {
        let white = MenuCanvas(width: 1920, height: 1080, opaque: true)
        white.fill(white.bounds, MenuColor(hex: 0xFFFFFF))
        let picture = white.makeImage()
        for style in MenuStylePreset.allCases {
            var t = template(style)
            t.look.shade = 0
            let plan = MenuPlanner.plan(template: t, content: content())
            let page = MenuRenderer.composePage(plan: plan, index: 0, pictures: MenuPictures(still: picture))
            let drawn = MenuImageIO.straightRGBA(page.background)
            for b in plan.pages[0].buttons {
                let label = try XCTUnwrap(b.labels.first)
                // Behind the middle of the word, where its own ink goes.
                let x0 = Int(b.rect.minX + label.x), y = Int(b.rect.minY + label.baseline - label.block.capHeight / 2)
                var sum = 0.0, n = 0.0
                for x in stride(from: x0 + 4, to: x0 + Int(label.block.width) - 4, by: 2) {
                    let i = (y * 1920 + x) * 4
                    sum += MenuColor(Double(drawn[i]) / 255, Double(drawn[i + 1]) / 255, Double(drawn[i + 2]) / 255).luminance
                    n += 1
                }
                XCTAssertLessThan(sum / n, 0.35, "\(style): \(b.content) is white on white")
            }
        }
    }

    func testAccentAndTextColoursReachThePage() {
        for style in MenuStylePreset.allCases {
            var t = template(style)
            t.look.accent = 0x3DDC5B
            t.look.text = 0xFFF0A0
            let plan = MenuPlanner.plan(template: t, content: content())
            let page = MenuRenderer.composePage(plan: plan, index: 0, pictures: MenuPictures(still: still(3)))
            func has(_ hex: UInt32, _ images: [CGImage]) -> Bool {
                let want = MenuColor(hex: hex)
                return images.contains { image in
                    let p = MenuImageIO.straightRGBA(image)
                    return stride(from: 0, to: p.count, by: 4).contains { i in
                        p[i + 3] > 250 && abs(Double(p[i]) / 255 - want.r) < 0.05 && abs(Double(p[i + 1]) / 255 - want.g) < 0.05
                            && abs(Double(p[i + 2]) / 255 - want.b) < 0.05
                    }
                }
            }
            let button = page.buttons[1]
            XCTAssertTrue(has(0x3DDC5B, [button.selected, button.activated]), "\(style): accent")
            XCTAssertTrue(has(0xFFF0A0, [button.selected, button.activated, page.background]), "\(style): text")
        }
    }

    func testDarkAccentsAreLiftedUntilTheyShow() {
        for style in MenuStylePreset.allCases {
            for (text, accent) in [(UInt32?.none, UInt32(0x00001E)), (nil, 0x1B2A6B), (0x111111, 0xFFF6C0)] {
                var t = template(style)
                t.look.text = text
                t.look.accent = accent
                let s = MenuStyle.style(for: t)
                XCTAssertGreaterThanOrEqual(s.accent.contrast(with: s.veil), 3, "\(style) \(accent)")
                XCTAssertGreaterThan(s.text.contrast(with: s.veil), 7, "\(style): text needs a veil it stands out from")
            }
        }
    }

    /// The selected button has to be findable without telling colours apart:
    /// it differs in lightness, and by a good deal.
    func testSelectionShowsInLightnessAlone() {
        for style in MenuStylePreset.allCases {
            let plan = MenuPlanner.plan(template: template(style), content: content())
            for index in plan.pages.indices {
                let page = MenuRenderer.composePage(plan: plan, index: index, pictures: pictures(1), width: 480)
                func grey(_ highlight: MenuPreview.Highlight) -> [UInt8] {
                    let p = MenuImageIO.straightRGBA(MenuPreview.composite(page, highlight: highlight))
                    return stride(from: 0, to: p.count, by: 4).map {
                        UInt8(0.2126 * Double(p[$0]) + 0.7152 * Double(p[$0 + 1]) + 0.0722 * Double(p[$0 + 2]))
                    }
                }
                let plain = grey(.none)
                for i in page.buttons.indices {
                    let lit = grey(.selected(i))
                    let changed = zip(plain, lit).filter { abs(Int($0) - Int($1)) > 40 }.count
                    XCTAssertGreaterThan(changed, 25, "\(style) page \(index) button \(i): only \(changed) of 129,600 pixels change")
                }
            }
        }
    }

    // MARK: Title art and fonts

    func testTitleArtTakesTheTitlesPlace() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-title-art-\(UUID().uuidString).png")
        try writeTitleArt(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        for style in MenuStylePreset.allCases {
            for (dx, scale) in [(0.0, 1.0), (4000, 1.6)] {
                var t = template(style)
                t.look.titleArt = url.path
                t.look.titleScale = scale
                t.placement.titleX = dx
                let page = MenuPlanner.plan(template: t, content: content()).pages[0]
                let art = try XCTUnwrap(page.art, "\(style)")
                XCTAssertFalse(page.texts.contains { $0.role == .title }, "\(style): both the art and the title")
                XCTAssertTrue(try XCTUnwrap(page.bounds(of: .title)).contains(art.rect), "\(style)")
                // The empty frame around the lettering doesn't count.
                XCTAssertGreaterThan(art.rect.width / art.rect.height, 3, "\(style)")
                assertUsable(page, "\(style) title art")
            }
            var missing = template(style)
            missing.look.titleArt = "/no/such/art.png"
            let page = MenuPlanner.plan(template: missing, content: content()).pages[0]
            XCTAssertNil(page.art)
            XCTAssertTrue(page.texts.contains { $0.role == .title }, "\(style): missing art brings the title back")
        }
    }

    func testFontsFallBackQuietly() {
        func name(_ font: MenuFont, _ text: String) -> String { CTFontCopyFamilyName(font.ctFont(for: text)) as String }
        let own = MenuFont(face: .named("Futura-Medium"), size: 60)
        var chosen = MenuFont(face: .family("Georgia", .regular), size: 60, fallback: own.face)
        XCTAssertEqual(name(chosen, "Night Ferry"), "Georgia")
        chosen.face = .family("No Such Font", .regular)
        XCTAssertEqual(name(chosen, "Night Ferry"), "Futura")

        // Every style writes Japanese with a Japanese face, whatever was picked.
        for style in MenuStylePreset.allCases {
            var t = template(style)
            t.look.bodyFont = "Georgia"
            let s = MenuStyle.style(for: t)
            for font in [s.titleFont, s.buttonFont, s.labelFont, s.headerFont, s.subtitleFont] {
                XCTAssertTrue(name(font, "字幕オン").hasPrefix("Hiragino"), "\(style): \(name(font, "字幕オン"))")
            }
        }
    }

    // MARK: Disc limits

    /// 255 colours a page and the decoder's buffer, without the encoder
    /// having to throw colours away.
    func testEveryPageFitsTheGraphicsDecoder() throws {
        let looks: [(String, (inout MenuTemplate) -> Void)] = [
            ("as it comes", { _ in }),
            ("coloured", { $0.look.accent = 0x7A3CF0; $0.look.text = 0xFFE3B8; $0.labels.language = .japanese }),
            ("dark on light", { $0.look.text = 0x111111; $0.look.accent = 0xB3261E; $0.look.shade = 1.5; $0.scenePages.columns = 2 })
        ]
        let art = pictures(1)
        for style in MenuStylePreset.allCases {
            for (what, change) in looks {
                var t = template(style)
                change(&t)
                let plan = MenuPlanner.plan(template: t, content: content(chapters: 6))
                for index in plan.pages.indices {
                    let page = MenuRenderer.composePage(plan: plan, index: index, pictures: art)
                    XCTAssertLessThanOrEqual(MenuPalette.colorCount(of: page), MenuPalette.maxEntries, "\(style) \(what) page \(index)")
                    let set = try IGSEncoder.displaySet(buttons: page.buttons.map {
                        .init(rect: $0.rect, normal: $0.normal, selected: $0.selected, activated: $0.activated,
                              up: $0.up ?? $0.id, down: $0.down ?? $0.id, left: $0.left ?? $0.id, right: $0.right ?? $0.id, commands: [])
                    }, defaultButton: page.defaultButton, maxCodedBytes: .max)
                    XCTAssertLessThan(set.codedBytes, IGSEncoder.codedDataBufferBytes * 9 / 10, "\(style) \(what) page \(index)")
                }
            }
        }
    }

    // MARK: Moving backgrounds

    private func movingPage(_ style: MenuStylePreset, _ change: (inout MenuTemplate) -> Void = { _ in }) -> MenuPage {
        var t = template(style)
        change(&t)
        let clip = MenuRenderer.Clip(source: URL(fileURLWithPath: "/films/drone.mov"), start: 12,
                                     traits: .init(hdrTransfer: "smpte2084", deinterlace: true))
        return MenuRenderer.composePage(plan: MenuPlanner.plan(template: t, content: content()), index: 0, pictures: pictures(2), motion: clip)
    }

    /// What the author builds: ground, the clip covering its placement,
    /// treated, and the straight-alpha overlay on top.
    private func authored(_ motion: MenuMotion, frame: CGImage) -> [Double] {
        let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
        c.fill(c.bounds, motion.ground)
        c.draw(frame, in: motion.placement, fit: .fill)
        var under = MenuImageIO.straightRGBA(c.makeImage()).map(Double.init)
        if case .tinted(let tint) = motion.treatment {
            let c = MenuCanvas(width: 1920, height: 1080, opaque: true)
            c.fill(c.bounds, motion.ground)
            c.fill(motion.placement, tint)
            c.draw(frame, in: motion.placement, fit: .fill, blend: .luminosity)
            under = MenuImageIO.straightRGBA(c.makeImage()).map(Double.init)
        }
        let over = MenuImageIO.straightRGBA(motion.overlay)
        for i in stride(from: 0, to: over.count, by: 4) {
            let a = Double(over[i + 3]) / 255
            for k in 0..<3 { under[i + k] = Double(over[i + k]) * a + under[i + k] * (1 - a) }
        }
        return under
    }

    func testAMovingPageIsItsOverlayOverTheFirstFrame() throws {
        for style in MenuStylePreset.allCases {
            let page = movingPage(style)
            let motion = try XCTUnwrap(page.motion, "\(style)")
            XCTAssertEqual(motion.overlay.width, 1920)
            XCTAssertEqual(motion.overlay.height, 1080)
            let wanted = authored(motion, frame: still(2))
            let drawn = MenuImageIO.straightRGBA(page.background)
            var worst = 0.0, sum = 0.0
            for i in drawn.indices where i % 4 != 3 {
                let d = abs(Double(drawn[i]) - wanted[i])
                worst = max(worst, d)
                sum += d
            }
            XCTAssertLessThanOrEqual(worst, 4, "\(style)")
            XCTAssertLessThan(sum / Double(drawn.count) * 4 / 3, 1, "\(style)")
        }
    }

    /// A still page and the same page moving should be the same design.
    func testAMovingPageLooksLikeTheStillOne() {
        for style in MenuStylePreset.allCases {
            let plan = MenuPlanner.plan(template: template(style), content: content())
            let still = MenuRenderer.composePage(plan: plan, index: 0, pictures: pictures(2))
            let moving = movingPage(style)
            XCTAssertEqual(still.buttons.map(\.rect), moving.buttons.map(\.rect))
            let a = MenuImageIO.straightRGBA(still.background), b = MenuImageIO.straightRGBA(moving.background)
            let sum = zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            XCTAssertLessThan(Double(sum) / Double(a.count), 1.5, "\(style)")
        }
    }

    func testMotionSaysWhereAndHowTheClipIsShown() throws {
        for style in MenuStylePreset.allCases {
            let motion = try XCTUnwrap(movingPage(style).motion)
            XCTAssertEqual(motion.source.path, "/films/drone.mov")
            XCTAssertEqual(motion.start, 12)
            XCTAssertEqual(motion.hdrTransfer, "smpte2084")
            XCTAssertTrue(motion.deinterlace)
            XCTAssertTrue(MenuGeometry.frame.contains(motion.placement))
            // H.264 is coded in 2 × 2 blocks of colour.
            for edge in [motion.placement.minX, motion.placement.minY, motion.placement.width, motion.placement.height] {
                XCTAssertEqual(edge.truncatingRemainder(dividingBy: 2), 0, "\(style): \(motion.placement)")
            }
            if case .tinted = motion.treatment { XCTAssertEqual(style, .typographic) } else { XCTAssertNotEqual(style, .typographic) }

            // The clip has to show through somewhere, and not all over the words.
            let over = MenuImageIO.straightRGBA(motion.overlay)
            let p = motion.placement
            let clear = stride(from: Int(p.minY) + 4, to: Int(p.maxY), by: 16).flatMap { y in
                stride(from: Int(p.minX) + 4, to: Int(p.maxX), by: 16).map { x in over[(y * 1920 + x) * 4 + 3] }
            }.filter { $0 < 160 }.count
            XCTAssertGreaterThan(clear, 100, "\(style)")
        }
    }

    /// ffmpeg reads the overlay's PNG with straight alpha: premultiplied
    /// colours would leave dark fringes round every letter.
    func testTheOverlaySurvivesFFmpeg() async throws {
        var candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
        if let dir = ProcessInfo.processInfo.environment["DISC_TOOLS_DIR"] { candidates.insert(dir + "/ffmpeg", at: 0) }
        guard let ffmpeg = candidates.first(where: FileManager.default.isExecutableFile) else { throw XCTSkip("no ffmpeg available") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lacquer-overlay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let page = movingPage(.fullFrame)
        let motion = try XCTUnwrap(page.motion)
        let under = dir.appendingPathComponent("under.png"), over = dir.appendingPathComponent("over.png"), out = dir.appendingPathComponent("out.png")
        try MenuImageIO.writePNG(still(2), to: under)
        try MenuImageIO.writePNG(motion.overlay, to: over)
        try await ProcessRunner.run(URL(fileURLWithPath: ffmpeg), arguments: [
            "-hide_banner", "-loglevel", "error", "-y", "-i", under.path, "-i", over.path,
            "-filter_complex", "[0]format=gbrp[a];[1]format=gbrap[b];[a][b]overlay=format=gbrp:alpha=straight,format=rgb24", out.path
        ])
        let made = MenuImageIO.straightRGBA(try XCTUnwrap(MenuImageIO.load(out))), wanted = MenuImageIO.straightRGBA(page.background)
        let worst = zip(made, wanted).map { abs(Int($0) - Int($1)) }.max() ?? 255
        XCTAssertLessThanOrEqual(worst, 6)
    }

    // MARK: Sound and loops

    /// Runs `body` with frames drawn instead of read, as `--snapshot` does.
    private func withDrawnFrames(_ body: () async throws -> Void) async rethrows {
        FrameStore.offline = { SnapshotFilm.still(film: $0, seconds: $1, box: $2) }
        defer { FrameStore.offline = nil }
        try await body()
    }

    func testSoundAndLoopFollowTheTemplate() async throws {
        let film = URL(fileURLWithPath: "/films/Night Ferry.mov")
        let renderer = MenuRenderer(ffmpeg: URL(fileURLWithPath: "/nonexistent"), hdrTransfer: "arib-std-b67", deinterlace: true)
        func menu(audio: AudioSource? = nil, _ change: (inout MenuTemplate) -> Void) async throws -> DiscMenu {
            var t = template(.fullFrame)
            t.loopSeconds = 12
            t.musicVolume = 0.5
            change(&t)
            return try await renderer.render(template: t, film: film, content: content(chapters: 0, extras: 0), filmAudio: audio)
        }
        try await withDrawnFrames {
            let still = try await menu { $0.background = .filmFrame(seconds: 9) }
            XCTAssertNil(still.sound)
            XCTAssertNil(still.pages[0].motion)
            XCTAssertEqual(still.loopSeconds, MenuTemplate.stillLoopSeconds)

            // The film's own clip: its picture traits, and the tracks the job uses.
            let clip = try await menu(audio: .stream(2)) { $0.background = .filmClip(start: 44); $0.music = .background }
            XCTAssertEqual(clip.pages[0].motion?.source, film)
            XCTAssertEqual(clip.pages[0].motion?.start, 44)
            XCTAssertEqual(clip.pages[0].motion?.hdrTransfer, "arib-std-b67")
            XCTAssertEqual(clip.pages[0].motion?.deinterlace, true)
            XCTAssertEqual(clip.sound, MenuSound(source: film, start: 44, volume: 0.5, tracks: .stream(2)))
            XCTAssertEqual(clip.loopSeconds, 12)

            // Another video keeps to itself.
            let drone = URL(fileURLWithPath: "/clips/drone.mov")
            let video = try await menu(audio: .stream(2)) { $0.background = .videoFile(path: drone.path, start: 3); $0.music = .background; $0.loopSeconds = 500 }
            XCTAssertEqual(video.pages[0].motion?.source, drone)
            XCTAssertNil(video.pages[0].motion?.hdrTransfer)
            XCTAssertEqual(video.sound, MenuSound(source: drone, start: 3, volume: 0.5))
            XCTAssertEqual(video.loopSeconds, MenuTemplate.loopRange.upperBound)

            // Music over a still loops with the music.
            let music = try await menu { $0.music = .file(path: "/music/theme.wav", start: 7); $0.musicVolume = 9 }
            XCTAssertEqual(music.sound, MenuSound(source: URL(fileURLWithPath: "/music/theme.wav"), start: 7, volume: 1))
            XCTAssertEqual(music.loopSeconds, 12)

            // Nothing to hear behind a still, or in a silent film.
            let quiet = try await menu { $0.music = .background }
            XCTAssertNil(quiet.sound)
            XCTAssertEqual(quiet.loopSeconds, MenuTemplate.stillLoopSeconds)
            let silent = try await menu(audio: .silence) { $0.background = .filmClip(start: 0); $0.music = .background }
            XCTAssertNil(silent.sound)
            XCTAssertNotNil(silent.pages[0].motion)
        }
    }

    // MARK: Live preview

    func testSmallPagesKeepFrameCoordinates() async throws {
        let film = URL(fileURLWithPath: "/films/Night Ferry.mov")
        let renderer = MenuRenderer(ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        try await withDrawnFrames {
            for style in MenuStylePreset.allCases {
                let full = try await renderer.renderPage(1, template: template(style), film: film, content: content())
                let small = try await renderer.renderPage(1, template: template(style), film: film, content: content(), width: 960)
                XCTAssertEqual(small.background.width, 960)
                XCTAssertEqual(small.background.height, 540)
                XCTAssertEqual(small.buttons.map(\.rect), full.buttons.map(\.rect), "\(style)")
                for b in small.buttons {
                    XCTAssertEqual(CGFloat(b.selected.width), b.rect.width / 2, accuracy: 1)
                    XCTAssertEqual(CGFloat(b.selected.height), b.rect.height / 2, accuracy: 1)
                }
                // The same page to look at.
                let big = MenuCanvas(width: 1920, height: 1080, opaque: true, scale: 0.5)
                big.draw(MenuPreview.composite(full, highlight: .selected(1)), in: MenuGeometry.frame, fit: .fill)
                let a = MenuImageIO.straightRGBA(big.makeImage()), b = MenuImageIO.straightRGBA(MenuPreview.composite(small, highlight: .selected(1)))
                XCTAssertLessThan(Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count), 3, "\(style)")
            }
        }
    }

    func testThumbnailsForTheGallery() async throws {
        let renderer = MenuRenderer(ffmpeg: URL(fileURLWithPath: "/nonexistent"))
        let film = URL(fileURLWithPath: "/films/Night Ferry.mov")
        try await withDrawnFrames {
            let all = try await renderer.styleThumbnails(template: template(.fullFrame), film: film, content: content())
            XCTAssertEqual(Set(all.keys), Set(MenuStylePreset.allCases))
            for image in all.values {
                XCTAssertEqual(image.width, 480)
                XCTAssertEqual(image.height, 270)
            }
            let one = try await renderer.thumbnail(template: template(.poster), film: film, content: content(), width: 320)
            XCTAssertEqual(one.width, 320)
        }
    }

    /// Dragging the title or a slider redraws the page at every step.
    /// Prints what that took; the limit is loose, because test machines are
    /// busy, and counts this thread's own time. It's for the app people get:
    /// unoptimized, the loops over pixels take ten times as long, so a debug
    /// build only prints. To check the limit:
    ///
    ///     swift test -c release -Xswiftc -enable-testing --filter testSmallPagesAreQuick
    func testSmallPagesAreQuick() {
        func now(_ clock: clockid_t) -> Double { Double(clock_gettime_nsec_np(clock)) / 1e6 }
        let art = pictures(1)
        for style in MenuStylePreset.allCases {
            for index in [0, 1] {
                func draw(_ step: Double) {
                    var t = template(style)
                    t.placement.titleX = step * 20
                    t.look.shade = 0.9 + step / 100   // blurs the backdrop again
                    let plan = MenuPlanner.plan(template: t, content: content())
                    _ = MenuRenderer.composePage(plan: plan, index: index, pictures: art, width: 960)
                }
                draw(0)
                var own: [Double] = [], all: [Double] = [], wall: [Double] = []
                for step in 1...7 {
                    let start = (now(CLOCK_THREAD_CPUTIME_ID), now(CLOCK_PROCESS_CPUTIME_ID), now(CLOCK_UPTIME_RAW))
                    draw(Double(step))
                    own.append(now(CLOCK_THREAD_CPUTIME_ID) - start.0)
                    all.append(now(CLOCK_PROCESS_CPUTIME_ID) - start.1)
                    wall.append(now(CLOCK_UPTIME_RAW) - start.2)
                }
                print("MENU SPEED \(style) page \(index) at 960: \(Int(own.sorted()[3])) ms of its own, \(Int(all.sorted()[3])) ms over every thread, \(Int(wall.min()!)) ms on the clock at best")
                #if !DEBUG
                XCTAssertLessThan(own.min()!, 150, "\(style) page \(index)")
                #endif
            }
        }
    }

    // MARK: Contact sheets

    /// Draws every style for looking at, when `LACQUER_MENU_SHEETS` names a
    /// folder:
    ///
    ///     LACQUER_MENU_SHEETS=/tmp/sheets swift test --filter MenuLookTests/testContactSheets
    func testContactSheets() throws {
        guard let path = ProcessInfo.processInfo.environment["LACQUER_MENU_SHEETS"] else {
            throw XCTSkip("set LACQUER_MENU_SHEETS to a folder to draw the sheets")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let only = ProcessInfo.processInfo.environment["LACQUER_MENU_ONLY"]
        let art = folder.appendingPathComponent("title-art.png")
        try writeTitleArt(to: art)

        func page(_ t: MenuTemplate, _ c: MenuContent, _ p: MenuPictures, _ index: Int = 0, select: Int? = nil) -> CGImage {
            let plan = MenuPlanner.plan(template: t, content: c)
            let i = min(index, plan.pages.count - 1)
            let made = MenuRenderer.composePage(plan: plan, index: i, pictures: p)
            return MenuPreview.composite(made, highlight: .selected(min(select ?? 0, made.buttons.count - 1)))
        }
        func sheet(_ name: String, columns: Int, _ cells: () -> [CGImage]) throws {
            guard only.map(name.hasPrefix) ?? true else { return }
            let images = cells()
            let w = 960, h = 540, gap = 16
            let rows = (images.count + columns - 1) / columns
            let c = MenuCanvas(width: columns * (w + gap) + gap, height: rows * (h + gap) + gap, opaque: true)
            c.fill(c.bounds, MenuColor(hex: 0x808080))
            for (i, image) in images.enumerated() {
                c.draw(image, in: CGRect(x: gap + (i % columns) * (w + gap), y: gap + (i / columns) * (h + gap), width: w, height: h), fit: .fill)
            }
            try MenuImageIO.writePNG(c.makeImage(), to: folder.appendingPathComponent("\(name).png"))
        }

        let styles = MenuStylePreset.allCases
        let long = "The Assassination of Jesse James by the Coward Robert Ford"
        let p = (0..<6).map { pictures($0) }

        try sheet("1-main", columns: 2) { styles.map { page(template($0), content(), p[0], select: 0) } }
        try sheet("2-bright", columns: 2) { styles.map { page(template($0), content(), p[2], select: 1) } }
        try sheet("3-long-title", columns: 2) { styles.map { page(template($0, title: long, subtitle: "Official Selection, Sundance Film Festival  ·  A film by Someone Else"), content(), p[4], select: 3) } }
        try sheet("4-short", columns: 2) { styles.map { page(template($0, title: "Ebb", subtitle: ""), content(chapters: 0, extras: 0, subtitles: false), p[3]) } }
        try sheet("5-scenes", columns: 2) { styles.map { page(template($0), content(chapters: 14), p[0], 2, select: 1) } }
        try sheet("6-extras", columns: 2) { styles.map { page(template($0), content(chapters: 1), p[5], 1, select: 2) } }
        try sheet("7-shade", columns: 3) {
            styles.flatMap { s in [0, 1, 1.5].map { shade in var t = template(s); t.look.shade = shade; return page(t, content(extras: 1), p[2], select: 2) } }
        }
        try sheet("8-looks", columns: 3) {
            styles.flatMap { s -> [CGImage] in
                var a = template(s); a.look.accent = 0x1B2A6B; a.look.titleFont = "Futura"; a.look.bodyFont = "Avenir"; a.look.titleScale = 1.4
                var b = template(s); b.look.text = 0x1A1A1A; b.look.accent = 0xB3261E
                var c = template(s); c.look.titleArt = art.path
                return [page(a, content(), p[1], select: 1), page(b, content(), p[5], select: 1), page(c, content(), p[4], select: 4)]
            }
        }
        try sheet("9-languages", columns: 3) {
            styles.flatMap { s -> [CGImage] in
                var a = template(s, title: "夜のフェリー", subtitle: "2026年  ·  監督 山田花子"); a.labels.language = .japanese
                var b = template(s, title: "Le Pont de l’Été"); b.labels.language = .french
                var c = template(s); c.labels.set("Play the Whole Feature Film", for: .play); c.labels.set("Jump to a Favourite Scene", for: .scenes)
                c.labels.set("Behind the Scenes & More", for: .extras)
                return [page(a, content(named: false), p[0], select: 1), page(b, content(), p[3], select: 3), page(c, content(), p[5], select: 1)]
            }
        }
        try sheet("10-tiles", columns: 3) {
            styles.flatMap { s -> [CGImage] in
                var a = template(s); a.scenePages.columns = 2; a.labels.language = .japanese
                var b = template(s); b.scenePages.rows = 1; b.scenePages.showTimes = false
                return [page(a, content(named: false), p[0], 1), page(b, content(), p[2], 2, select: 3), page(template(s), content(chapters: 1, extras: 2), p[4], 1)]
            }
        }
        try sheet("11-placement", columns: 3) {
            styles.flatMap { s -> [CGImage] in
                var a = template(s); a.placement = MenuPlacement(titleX: 900, titleY: -900, buttonsX: 0, buttonsY: 0)
                var b = template(s); b.placement = MenuPlacement(titleX: 0, titleY: 0, buttonsX: 2000, buttonsY: -300)
                var c = template(s); c.look.titleScale = 0.6
                return [page(a, content(), p[2]), page(b, content(extras: 0), p[2], select: 2), page(c, content(), p[0])]
            }
        }
        try sheet("13-moving", columns: 3) {
            styles.flatMap { s -> [CGImage] in
                // The clip's first frame as the page has it, then two later
                // ones built from the parts the disc's clip is made of.
                let first = SnapshotFilm.draw(1, width: 1920, height: 1080, drift: 0)
                let plan = MenuPlanner.plan(template: template(s), content: content())
                let made = MenuRenderer.composePage(plan: plan, index: 0, pictures: MenuPictures(still: first),
                                                    motion: .init(source: URL(fileURLWithPath: "/clip.mov"), start: 0))
                return [0, 0.5, 1].map { drift in
                    guard drift > 0, let motion = made.motion else { return MenuPreview.composite(made, highlight: .selected(1)) }
                    let bytes = authored(motion, frame: SnapshotFilm.draw(1, width: 1920, height: 1080, drift: drift)).map { UInt8($0) }
                    var later = made
                    later.background = MenuImageIO.image(width: 1920, height: 1080, straightRGBA: bytes)!
                    return MenuPreview.composite(later, highlight: .selected(1))
                }
            }
        }
        try sheet("14-each-button", columns: 5) {
            styles.flatMap { s in (0..<5).map { page(template(s), content(), p[4], select: $0) } }
        }
        let onesheet = still(0, width: 1000, height: 1500)
        try sheet("12-poster-art", columns: 2) {
            [page(template(.poster), content(), pictures(0, still: onesheet), select: 2),
             page(template(.poster), content(), pictures(0, still: still(4, width: 1200, height: 1600)), select: 0)]
        }
        for s in styles where only == nil || only == "full" {
            try MenuImageIO.writePNG(page(template(s), content(), p[0], select: 1), to: folder.appendingPathComponent("full-\(s.rawValue).png"))
            try MenuImageIO.writePNG(page(template(s), content(), p[0], 1, select: 1), to: folder.appendingPathComponent("full-\(s.rawValue)-scenes.png"))
        }
    }
}
