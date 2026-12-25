import SwiftUI
import XCTest
@testable import Lacquer

/// The Menu tab in the whole window, worked with the keyboard.
@MainActor
final class MenuStudioWindowTests: XCTestCase {
    private func open() throws -> (EncodeCoordinator, OffscreenWindow) {
        FrameStore.offline = { film, seconds, box in SnapshotFilm.still(film: film, seconds: seconds, box: box) }
        Features.discMenusOverride = true
        let suite = "lacquer.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let c = EncodeCoordinator(defaults: defaults, discoversTools: false)
        let tool = URL(fileURLWithPath: "/usr/bin/true")
        c.tools = ExternalTools(ffmpeg: tool, ffprobe: tool, tsMuxeR: tool)
        let info = MediaInfo(duration: 1200, width: 1920, height: 1080, videoCodec: "prores", frameRate: 24,
                             audioStreams: [], sourceIsInterlaced: false)
        var job = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Night Ferry.mov"), mediaInfo: info)
        job.menu = .suggested(forFilm: job.inputURL, duration: 1200)
        var next = EncodeJob(inputURL: URL(fileURLWithPath: "/Films/Second Film.mov"), mediaInfo: info)
        next.menu = job.menu
        c.jobs = [job, next]
        c.selectedJobID = job.id
        c.tab = .menu
        let window = OffscreenWindow(ContentView().environmentObject(c), size: NSSize(width: 1280, height: 820))
        addTeardownBlock { @MainActor in
            window.close()
            FrameStore.offline = nil
            Features.discMenusOverride = nil
            defaults.removePersistentDomain(forName: suite)
        }
        return (c, window)
    }

    /// Where a group is on the disc's 1920×1080 main page.
    private func place(_ group: MenuGroup, _ c: EncodeCoordinator) throws -> CGRect {
        let job = c.jobs[0]
        let plan = MenuPlanner.plan(template: try XCTUnwrap(job.menu), content: c.menuContent(for: job))
        return try XCTUnwrap(plan.pages[0].bounds(of: group))
    }

    /// Straight to the view with the keyboard: AppKit sends keys on only in
    /// the window that's in front.
    private func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in window: OffscreenWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, characters: "",
                                                   charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        try XCTUnwrap(window.firstResponder).keyDown(with: event)
        window.spin(0.15)
    }

    func testTheKeysMoveTheTitleAndNotTheDiscList() throws {
        let (up, down, right, space) = (UInt16(126), UInt16(125), UInt16(124), UInt16(49))
        let (c, window) = try open()
        let before = try place(.title, c)
        window.waitUntil { !window.all(PreviewKeys.KeyView.self).isEmpty }
        window.makeFirstResponder(try XCTUnwrap(window.all(PreviewKeys.KeyView.self).first?.view))
        window.spin(1)
        try press(space, in: window)
        try press(up, in: window)
        XCTAssertEqual(try place(.title, c).minY - before.minY, -2, accuracy: 0.5)
        try press(right, .shift, in: window)
        XCTAssertEqual(try place(.title, c).minX - before.minX, 20, accuracy: 0.5)
        try press(down, .shift, in: window)
        XCTAssertEqual(try place(.title, c).minY - before.minY, 18, accuracy: 0.5)
        XCTAssertEqual(Set(c.undoStack.map(\.name)), ["Move Title"])
        XCTAssertEqual(c.selectedJob?.name, "Night Ferry")
        while c.canUndo { c.undo() }
        XCTAssertEqual(try place(.title, c), before)
    }
}
