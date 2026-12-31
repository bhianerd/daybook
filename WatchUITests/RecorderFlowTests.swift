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

        button.tap()
        XCTAssertTrue(app.staticTexts["REC"].waitForExistence(timeout: 5), "should show the recording indicator")
        attachScreenshot(app, name: "recording")

        // The fake mic talks for 6 s, then is quiet for 6 s; batches are 5 s.
        let wrote = NSPredicate { _, _ in
            (Int(chunks.label.replacingOccurrences(of: "Chunks: ", with: "")) ?? 0) > before
        }
        expectation(for: wrote, evaluatedWith: nil)
        waitForExpectations(timeout: 30)

        button.tap()
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 5))
        attachScreenshot(app, name: "paused")
    }

    private func attachScreenshot(_ app: XCUIApplication, name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
