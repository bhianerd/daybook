import XCTest

/// The Listen screen with two 3-second test tones: tapping the older one plays it, then
/// carries on into the newer one, then stops. Tapping a playing clip stops it.
final class ListenTests: XCTestCase {
    func testPlaysOnIntoTheNextClipThenStops() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSampleClips", "YES", "-DaybookNoPrompts", "YES"]
        app.launch()
        let listen = app.buttons["Listen to recordings"]
        for _ in 0..<4 where !listen.waitForExistence(timeout: 3) || !listen.isHittable { app.swipeUp() }
        listen.tap()
        // Names are daybook-<UTC time>-<n>.m4a; the test tones start at 1_800_000_000 s.
        let older = app.buttons["clip-daybook-20270115T080000Z-0000.m4a"]
        let newer = app.buttons["clip-daybook-20270115T080003Z-0001.m4a"]
        XCTAssertTrue(older.waitForExistence(timeout: 10), "screen was:\n\(app.debugDescription)")
        older.tap()
        XCTAssertTrue(wait(older, for: "playing", timeout: 3))
        XCTAssertTrue(wait(newer, for: "playing", timeout: 8), "should carry on into the next clip")
        XCTAssertTrue(wait(newer, for: "stopped", timeout: 8), "should stop after the last clip")
        // Tap to play, tap again to stop.
        newer.tap()
        XCTAssertTrue(wait(newer, for: "playing", timeout: 3))
        newer.tap()
        XCTAssertTrue(wait(newer, for: "stopped", timeout: 3))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "listen"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func wait(_ element: XCUIElement, for value: String, timeout: TimeInterval) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [e], timeout: timeout) == .completed
    }
}
