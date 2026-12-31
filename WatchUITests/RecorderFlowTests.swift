import XCTest

/// A scripted run on the watch simulator with the fake microphone: start,
/// let it "talk" and go quiet, check chunks get written, then pause.
final class RecorderFlowTests: XCTestCase {
    func testStartWriteChunksAndPause() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookNoHours", "YES"]
        app.launch()

        let button = app.buttons["recordButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        let chunks = app.descendants(matching: .any)["chunkCount"]
        XCTAssertTrue(chunks.waitForExistence(timeout: 5))
        let before = Int(chunks.label.replacingOccurrences(of: "Chunks: ", with: "")) ?? 0

        let status = app.descendants(matching: .any)["statusLabel"]
        button.tap()
        let recording = NSPredicate(format: "label == 'REC'")
        let shown = XCTNSPredicateExpectation(predicate: recording, object: status)
        if XCTWaiter.wait(for: [shown], timeout: 8) != .completed {
            XCTFail("should show the recording indicator; screen was:\n\(app.debugDescription)")
        }
        attachScreenshot(app, name: "recording")

        // The fake mic talks for 6 s, then is quiet for 6 s; batches are 5 s.
        let wrote = NSPredicate { _, _ in
            (Int(chunks.label.replacingOccurrences(of: "Chunks: ", with: "")) ?? 0) > before
        }
        expectation(for: wrote, evaluatedWith: nil)
        waitForExpectations(timeout: 30)

        button.tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Paused'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 8), .completed)
        attachScreenshot(app, name: "paused")
    }

    /// The one-tap battery test with 4-second steps: it moves through B to E and stops by itself.
    func testAutomaticBatteryTestRunsAllStepsAndStops() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookAutoStepSeconds", "4", "-DaybookNoHours", "YES"]
        app.launch()
        let open = app.buttons["Battery test"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        for _ in 0..<3 where !open.isHittable { app.swipeUp() }
        open.tap()
        let run = app.buttons["runAutoTest"]
        XCTAssertTrue(run.waitForExistence(timeout: 10))
        run.tap()
        XCTAssertTrue(app.descendants(matching: .any)["autoTestStatus"].waitForExistence(timeout: 10),
                      "should show the running test")
        attachScreenshot(app, name: "auto test running")
        // 4 steps x 4 s, plus slack: the run button comes back when it's done.
        XCTAssertTrue(run.waitForExistence(timeout: 45), "the test should finish by itself")
        attachScreenshot(app, name: "auto test finished")
        // Only a run that went through every step says it finished (stopping early doesn't).
        let message = app.descendants(matching: .any)["testResult"]
        XCTAssertTrue(message.waitForExistence(timeout: 10), "should show the result")
        XCTAssertTrue(message.label.hasPrefix("Battery test finished"), "got: \(message.label)")
    }

    /// Inside the recording hours, opening the app starts recording with no tap.
    func testOpeningInsideRecordingHoursStartsByItself() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookHoursAllDay", "YES"]
        app.launch()
        let status = app.descendants(matching: .any)["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'REC'"), object: status)
        if XCTWaiter.wait(for: [shown], timeout: 10) != .completed {
            XCTFail("should start recording on open; screen was:\n\(app.debugDescription)")
        }
        attachScreenshot(app, name: "started on open")
        app.buttons["recordButton"].tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Paused'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 8), .completed)
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
