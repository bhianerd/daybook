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
        let recording = NSPredicate(format: "label == 'Recording'")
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
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Off'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 8), .completed)
        attachScreenshot(app, name: "paused")
    }

    /// The one-tap battery test with 4-second steps: it moves through B to E and stops by itself.
    func testAutomaticBatteryTestRunsAllStepsAndStops() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookAutoStepSeconds", "4", "-DaybookNoHours", "YES"]
        app.launch()
        let settings = app.buttons["settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        for _ in 0..<3 where !settings.isHittable { app.swipeUp() }
        settings.tap()
        let open = app.buttons["batteryTest"]
        // It's at the bottom of Settings, which only loads rows as they scroll into view.
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        for _ in 0..<8 where !(open.exists && open.isHittable) { app.swipeUp() }
        XCTAssertTrue(open.waitForExistence(timeout: 5), "screen was:\n\(app.debugDescription)")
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

    /// Off the charger, opening the app starts recording with no tap.
    func testOpeningOffTheChargerStartsByItself() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookHoursAllDay", "YES"]
        app.launch()
        let status = app.descendants(matching: .any)["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Recording'"), object: status)
        if XCTWaiter.wait(for: [shown], timeout: 10) != .completed {
            XCTFail("should start recording on open; screen was:\n\(app.debugDescription)")
        }
        attachScreenshot(app, name: "started on open")
        app.buttons["recordButton"].tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Off'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 8), .completed)
    }

    /// Send to iPhone while recording: the audio still in memory is saved at once (a new
    /// chunk appears well before the 60-second batch would end), and recording carries on
    /// without stopping, so later audio is still saved.
    func testSendWhileRecordingSavesTheLatestAudioAndKeepsRecording() throws {
        let app = XCUIApplication()
        // Talking for 2 minutes and 60 s batches: nothing is written by itself during the test.
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "60", "-DaybookHoursAllDay", "YES",
                               "-DaybookSyntheticTalkSeconds", "120"]
        app.launch()
        let status = app.descendants(matching: .any)["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let rec = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Recording'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [rec], timeout: 10), .completed, "should start on open")
        let chunks = app.descendants(matching: .any)["chunkCount"]
        func count() -> Int { Int(chunks.label.replacingOccurrences(of: "Chunks: ", with: "")) ?? 0 }
        let before = count()
        sleep(3)
        XCTAssertEqual(count(), before, "nothing should be written yet")
        let send = app.buttons["sendToIPhone"]
        for _ in 0..<3 where !send.isHittable { app.swipeUp() }
        send.tap()
        let saved = NSPredicate { _, _ in count() > before }
        expectation(for: saved, evaluatedWith: nil)
        waitForExpectations(timeout: 8)
        XCTAssertEqual(status.label, "Recording", "the mic must keep running after Send")
        XCTAssertTrue(app.descendants(matching: .any)["sendProgress"].waitForExistence(timeout: 5), "should say how the copy is going")
        attachScreenshot(app, name: "sent while recording")
        // Recording carried on: pausing now saves the audio heard since the Send.
        let afterSend = count()
        sleep(3)
        for _ in 0..<3 where !app.buttons["recordButton"].isHittable { app.swipeDown() }
        app.buttons["recordButton"].tap()
        let more = NSPredicate { _, _ in count() > afterSend }
        expectation(for: more, evaluatedWith: nil)
        waitForExpectations(timeout: 10)
    }

    /// On the charger, opening Daybook leaves the mic off and says so.
    func testOnTheChargerOpeningDoesNotStart() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookHoursAllDay", "YES", "-DaybookFakeCharger", "YES"]
        app.launch()
        let status = app.descendants(matching: .any)["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        sleep(3)
        XCTAssertEqual(status.label, "On charger")
        attachScreenshot(app, name: "on charger")
    }

    /// Turned off by hand, it stays off when Daybook opens again off the charger.
    func testTurnedOffByHandStaysOffOnReopen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5", "-DaybookHoursAllDay", "YES"]
        app.launch()
        let status = app.descendants(matching: .any)["statusLabel"]
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        let rec = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Recording'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [rec], timeout: 10), .completed)
        app.buttons["recordButton"].tap()
        let paused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Off'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [paused], timeout: 8), .completed)
        app.terminate()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5"]
        app.launch()
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        sleep(3)
        XCTAssertEqual(status.label, "Off", "turned off by hand should stay off")
        app.buttons["recordButton"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Recording'"), object: status)], timeout: 8), .completed)
        app.buttons["recordButton"].tap()
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
