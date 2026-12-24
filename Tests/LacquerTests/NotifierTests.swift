import XCTest
@testable import Lacquer

final class NotifierTests: XCTestCase {
    func testOneDiscDone() {
        let m = Notifier.summary(done: 1, failed: 0, names: ["Night Ferry"])
        XCTAssertEqual(m.title, "Disc ready: Night Ferry")
        XCTAssertEqual(m.body, "Every disc in the list is finished.")
    }

    func testOneDiscFailed() {
        let m = Notifier.summary(done: 0, failed: 1, names: ["Short Film HLG"])
        XCTAssertEqual(m.title, "Disc failed: Short Film HLG")
    }

    func testMixedCounts() {
        let m = Notifier.summary(done: 3, failed: 1, names: ["A", "B", "C", "D"])
        XCTAssertEqual(m.title, "3 discs done, 1 failed")
        XCTAssertEqual(m.body, "A, B, C and 1 more")
    }

    func testPluralsAndAllFailed() {
        XCTAssertEqual(Notifier.summary(done: 2, failed: 0, names: ["A", "B"]).title, "2 discs done")
        XCTAssertEqual(Notifier.summary(done: 1, failed: 1, names: ["A", "B"]).title, "1 disc done, 1 failed")
        XCTAssertEqual(Notifier.summary(done: 0, failed: 2, names: ["A", "B"]).title, "2 discs failed")
        XCTAssertEqual(Notifier.summary(done: 2, failed: 0, names: ["A", "B"]).body, "A and B")
    }

    func testListFormatting() {
        XCTAssertEqual(Notifier.list([]), "")
        XCTAssertEqual(Notifier.list(["A"]), "A")
        XCTAssertEqual(Notifier.list(["A", "B", "C"]), "A, B and C")
        XCTAssertEqual(Notifier.list(["A", "B", "C", "D", "E"]), "A, B, C and 2 more")
    }

    /// Test runs aren't inside an .app, so nothing may reach UNUserNotificationCenter.
    @MainActor
    func testUnavailableOutsideAnAppBundle() {
        XCTAssertFalse(Notifier.isAvailable)
        Notifier.requestAuthorizationIfNeeded()   // must not raise
    }
}
