import XCTest

/// A scripted run on the watch simulator with the fake microphone: start,
/// let it "talk" and go quiet, check chunks get written, then pause.
final class RecorderFlowTests: XCTestCase {
    func testStartWriteChunksAndPause() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookSynthetic", "YES", "-DaybookBatchSeconds", "5"]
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

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
