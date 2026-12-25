import AppKit
import SwiftUI
import XCTest
@testable import Lacquer

/// In the disc list Delete removes the whole disc, so the list only gets
/// that key when it was the last thing clicked.
@MainActor
final class DiscListKeysTests: XCTestCase {
    private let size = NSSize(width: 1280, height: 820)

    /// The whole window, with three ten-minute films of two chapters each.
    private func open(_ tab: WorkspaceTab) throws -> (EncodeCoordinator, OffscreenWindow) {
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        let suite = "lacquer.keys.\(UUID().uuidString)"
        let c = EncodeCoordinator(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), discoversTools: false)
        let info = MediaInfo(duration: 600, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                             audioStreams: [], sourceIsInterlaced: false)
        c.jobs = ["One", "Two", "Three"].map { EncodeJob(inputURL: URL(fileURLWithPath: "/Films/\($0).mov"), mediaInfo: info) }
        for i in c.jobs.indices { c.jobs[i].extras = [DiscExtra(url: URL(fileURLWithPath: "/Films/Trailer.mov"), mediaInfo: info)] }
        c.selectedJobID = c.jobs[0].id
        c.confirmRemove = { _ in true }
        c.tab = tab
        let window = OffscreenWindow(ContentView().environmentObject(c), size: size)
        window.spin(1)
        addTeardownBlock { @MainActor in
            window.close()
            FrameStore.offline = nil
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        return (c, window)
    }

    private func list(in window: OffscreenWindow) throws -> (view: NSTableView, frame: CGRect) {
        try XCTUnwrap(window.all(NSTableView.self).min { $0.frame.minX < $1.frame.minX })
    }

    /// A list takes no clicks in an app that isn't in front, so what one
    /// does there is done by hand after it.
    private func clickDisc(_ row: Int, _ c: EncodeCoordinator, _ window: OffscreenWindow) throws {
        let (view, frame) = try list(in: window)
        window.click(frame.minX + 150, frame.minY + view.rect(ofRow: row).midY)
        window.makeFirstResponder(view)
        c.selectedJobID = c.jobs[row].id
        window.spin(1)
    }

    private func show(_ tab: WorkspaceTab, _ c: EncodeCoordinator, _ window: OffscreenWindow) {
        c.tab = tab
        window.spin(1)
    }

    private func names(_ c: EncodeCoordinator) -> [String] { c.jobs.map(\.name) }
    private func chapters(_ c: EncodeCoordinator) -> [Double]? { c.selectedJob?.resolvedChapters(with: c.settings).map(\.time) }

    func testDeleteOnTheChaptersTabDeletesAChapterNotTheDisc() throws {
        let (c, window) = try open(.disc)
        try clickDisc(1, c, window)
        show(.chapters, c, window)
        window.press("\u{F701}", code: 125)
        XCTAssertEqual(c.selectedJob?.name, "Two", "The down arrow goes to the next chapter, not the next disc")
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        window.pressDelete()
        XCTAssertEqual(chapters(c), [])
        // With no chapter left to delete, the disc still stays.
        window.pressDelete()
        XCTAssertEqual(names(c), ["One", "Two", "Three"])
    }

    func testDeleteIsTheChaptersFromTheStart() throws {
        let (c, window) = try open(.chapters)
        window.press("\u{F701}", code: 125)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        // However the list got the keyboard, it wasn't by a click.
        window.makeFirstResponder(try list(in: window).view)
        window.pressDelete()
        window.press("\u{F701}", code: 125)
        XCTAssertEqual(c.selectedJob?.name, "One")
        // ⌘] and the like show another disc without going to the list.
        c.selectedJobID = c.jobs[2].id
        window.spin(1)
        window.press("\u{F701}", code: 125)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        XCTAssertEqual(names(c), ["One", "Two", "Three"])
    }

    func testTheListHasItsKeysOnTheChaptersTabOnceClicked() throws {
        let (c, window) = try open(.chapters)
        try clickDisc(1, c, window)
        window.pressDelete()
        XCTAssertEqual(names(c), ["One", "Three"])
        // The keys that mean nothing to a list are still the player's.
        window.press("\u{F703}", code: 124, .shift)
        window.press("m", code: 46)
        XCTAssertEqual(chapters(c), [0, 1, 300])

        // A click in the tab gives the rest back to the chapters.
        window.click(700, 350)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0, 300])
        XCTAssertEqual(names(c), ["One", "Three"])

        // So does going to another tab and back.
        try clickDisc(0, c, window)
        show(.disc, c, window)
        show(.chapters, c, window)
        window.press("\u{F701}", code: 125)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        XCTAssertEqual(names(c), ["One", "Three"])
    }

    /// The way in from the Disc tab's Edit… button.
    func testTheChaptersGetTheKeysAfterAClickInAnotherTab() throws {
        let (c, window) = try open(.disc)
        try clickDisc(1, c, window)
        window.click(760, 790)
        XCTAssertFalse(window.firstResponder is NSTableView)
        show(.chapters, c, window)
        window.press("\u{F701}", code: 125)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        // The same view can get the keyboard back on the next disc.
        c.selectedJobID = c.jobs[2].id
        window.spin(1)
        window.makeFirstResponder(try XCTUnwrap(window.all(TabKeyboard.Holder.self).first?.view))
        window.press("\u{F701}", code: 125)
        window.pressDelete()
        XCTAssertEqual(chapters(c), [0])
        XCTAssertEqual(names(c), ["One", "Two", "Three"])
    }

    func testDeleteInANameStaysInTheName() throws {
        let (c, window) = try open(.disc)
        try clickDisc(0, c, window)
        show(.chapters, c, window)
        window.press("\u{F701}", code: 125)
        window.press("\r", code: 36)
        try window.type("Storm")
        window.pressDelete()
        XCTAssertEqual(c.selectedJob?.chapters?.map(\.name), ["", "Stor"])
        XCTAssertEqual(names(c), ["One", "Two", "Three"])
    }

    func testDeleteInTheListRemovesTheDiscOnTheOtherTabs() throws {
        for tab in [WorkspaceTab.disc, .menu, .extras] {
            let (c, window) = try open(tab)
            try clickDisc(1, c, window)
            window.pressDelete()
            XCTAssertEqual(names(c), ["One", "Three"], "\(tab)")
            window.close()
        }
    }

    /// Little in a tab takes the keyboard when clicked. It used to stay with
    /// the list, where Delete then removed the disc being worked on.
    func testClickingInATabTakesTheKeyboardOffTheList() throws {
        for tab in [WorkspaceTab.disc, .menu, .extras] {
            let (c, window) = try open(tab)
            try clickDisc(1, c, window)
            window.click(760, 790)
            window.pressDelete()
            XCTAssertEqual(names(c), ["One", "Two", "Three"], "\(tab)")
            window.close()
        }
    }
}
