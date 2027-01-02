import XCTest

/// The home screen with two 3-second test tones that follow on from each other: they show
/// as one stretch, which plays through both and stops. Tapping it while playing stops it.
final class ListenTests: XCTestCase {
    func testAStretchPlaysThroughItsClipsThenStops() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSampleClips", "YES", "-DaybookNoPrompts", "YES", "-DaybookSkipOnboarding", "YES"]
        app.launch()
        // Named daybook-<UTC time>-<n>.m4a; the test tones start at 1_800_000_000 s.
        let stretch = app.buttons["stretch-daybook-20270115T080000Z-0000.m4a"]
        XCTAssertTrue(stretch.waitForExistence(timeout: 15), "screen was:\n\(app.debugDescription)")
        XCTAssertTrue(stretch.label.contains("6 seconds"), "got: \(stretch.label)")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "iphone home"
        shot.lifetime = .keepAlways
        add(shot)
        stretch.tap()
        XCTAssertTrue(wait(stretch, for: "playing", timeout: 10))
        XCTAssertTrue(wait(stretch, for: "stopped", timeout: 12), "should stop after the last clip")
        stretch.tap()
        XCTAssertTrue(wait(stretch, for: "playing", timeout: 10))
        stretch.tap()
        XCTAssertTrue(wait(stretch, for: "stopped", timeout: 3))
    }

    private func wait(_ element: XCUIElement, for value: String, timeout: TimeInterval) -> Bool {
        let e = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: element)
        return XCTWaiter.wait(for: [e], timeout: timeout) == .completed
    }
}
