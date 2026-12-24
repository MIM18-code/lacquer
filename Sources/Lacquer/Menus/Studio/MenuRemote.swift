import Foundation

/// A player's remote on a planned menu: which page is up, which button is
/// selected and what is playing. Follows what the authored disc does, so
/// Top Menu and the end of the film both land on the first page, and an
/// extra comes back to the page it was started from.
struct MenuRemote: Equatable {
    enum Key { case up, down, left, right, ok, topMenu }

    enum Playing: Equatable {
        /// The film, from this time.
        case film(from: Double)
        case extra(Int)
    }

    private(set) var page = 0
    private(set) var selected = 0
    private(set) var subtitlesOn = false
    private(set) var playing: Playing?
    private var returnPage = 0

    /// Starts on `page`, with the button the page opens on.
    init(plan: MenuPlan? = nil, page: Int = 0) {
        if let plan { open(page, in: plan) }
    }

    mutating func press(_ key: Key, plan: MenuPlan, content: MenuContent) {
        if key == .topMenu {
            playing = nil
            open(0, in: plan)
            return
        }
        // Arrow keys and OK do nothing on the menu while a film is up.
        guard playing == nil, plan.pages.indices.contains(page) else { return }
        let current = plan.pages[page]
        guard current.buttons.indices.contains(selected) else { return }
        let next = current.neighbours[selected]
        switch key {
        case .up: selected = next.up ?? selected
        case .down: selected = next.down ?? selected
        case .left: selected = next.left ?? selected
        case .right: selected = next.right ?? selected
        case .ok: activate(current.buttons[selected].action, plan: plan, content: content)
        case .topMenu: break
        }
    }

    /// Pointing at a button, which a mouse can do and a remote can't.
    mutating func select(_ button: Int, plan: MenuPlan) {
        guard playing == nil, plan.pages.indices.contains(page),
              plan.pages[page].buttons.indices.contains(button) else { return }
        selected = button
    }

    /// What plays runs out.
    mutating func finishPlaying(plan: MenuPlan) {
        guard playing != nil else { return }
        playing = nil
        open(returnPage, in: plan)
    }

    /// The menu changed under the remote: keep to pages and buttons it has.
    mutating func follow(_ plan: MenuPlan) {
        if !plan.pages.indices.contains(page) {
            open(0, in: plan)
        } else if !plan.pages[page].buttons.indices.contains(selected) {
            selected = plan.pages[page].defaultButton
        }
    }

    mutating func open(_ index: Int, in plan: MenuPlan) {
        page = plan.pages.indices.contains(index) ? index : 0
        selected = plan.pages[page].defaultButton
    }

    private mutating func activate(_ action: MenuAction, plan: MenuPlan, content: MenuContent) {
        switch action {
        case .playFilm:
            returnPage = 0
            playing = .film(from: 0)
        case .playChapter(let n):
            returnPage = 0
            playing = .film(from: content.chapters.indices.contains(n) ? content.chapters[n].time : 0)
        case .playExtra(let n):
            returnPage = page
            playing = .extra(n)
        case .goToPage(let target): open(target, in: plan)
        case .setSubtitles(let on): subtitlesOn = on
        }
    }
}

enum MenuWords {
    /// Always with hours: "0:12:30".
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }

    /// Reads "1:02:03", "2:03" or "90"; nil when it isn't a time.
    static func seconds(from text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part), value.isFinite, value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// "Main", "Scenes", "Scenes 2", "Extras".
    static func name(of kind: PlannedPage.Kind) -> String {
        switch kind {
        case .main: return "Main"
        case .scenes(let index, let count, _, _): return count > 1 ? "Scenes \(index + 1)" : "Scenes"
        case .extras(let index, let count, _, _): return count > 1 ? "Extras \(index + 1)" : "Extras"
        }
    }

    static func label(of button: PlannedButton, content: MenuContent) -> String {
        if case .text(let text) = button.content { return text }
        if case .scene(_, _, let scene, let time) = button.content { return time.map { "\(scene), \($0)" } ?? scene }
        // A picture of an extra is told by what it plays.
        if case .playExtra(let n) = button.action, content.extras.indices.contains(n) { return content.extras[n].name }
        return "Picture"
    }

    /// What pressing OK on a button does.
    static func describe(_ action: MenuAction, plan: MenuPlan, content: MenuContent) -> String {
        switch action {
        case .playFilm: return "Plays the film from the start"
        case .playChapter(let n):
            let time = content.chapters.indices.contains(n) ? content.chapters[n].time : 0
            return "Plays the film from \(clock(time))"
        case .goToPage(let n):
            guard plan.pages.indices.contains(n) else { return "Opens another page" }
            return n == 0 ? "Goes back to the main menu" : "Opens \(name(of: plan.pages[n].kind))"
        case .setSubtitles(let on): return on ? "Turns subtitles on for the film" : "Turns subtitles off for the film"
        case .playExtra(let n):
            return content.extras.indices.contains(n) ? "Plays \(content.extras[n].name), then comes back here" : "Plays an extra"
        }
    }

    static func describe(_ playing: MenuRemote.Playing, content: MenuContent) -> String {
        switch playing {
        case .film(let start): return start > 0 ? "Plays the film from \(clock(start))" : "Plays the film from the start"
        case .extra(let n): return content.extras.indices.contains(n) ? "Plays \(content.extras[n].name)" : "Plays an extra"
        }
    }
}
