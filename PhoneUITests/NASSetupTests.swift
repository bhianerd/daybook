import XCTest

/// NAS setup against a stand-in WebDAV folder on the test machine (scripts/fake_webdav.py
/// on 127.0.0.1:8089): a wrong password says so, the right one says it's signed in and
/// waiting for the PC, and the main screen keeps that instead of "Not set up".
final class NASSetupTests: XCTestCase {
    func testSavingThePasswordChecksTheSignInAndKeepsTheResult() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookResetNAS", "YES"]
        app.launch()
        let headline = app.descendants(matching: .any)["nasHeadline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 15), "screen was:\n\(app.debugDescription)")
        XCTAssertTrue(headline.label.contains("Not set up: add the NAS address"), "got: \(headline.label)")
        headline.tap()

        let address = app.textFields["nasAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap(); address.typeText("http://127.0.0.1:8089/daybook")
        let user = app.textFields["nasUser"]
        user.tap(); user.typeText("tester")
        let password = app.secureTextFields["nasPassword"]
        password.tap(); password.typeText("wrong-pass")
        app.buttons["nasSave"].tap()
        let settingsHeadline = app.descendants(matching: .any)["nasSettingsHeadline"]
        XCTAssertTrue(waitFor(settingsHeadline, labelContains: "didn't accept", timeout: 15),
                      "got: \(settingsHeadline.label)")

        password.tap(); password.typeText("right-pass")
        app.buttons["nasSave"].tap()
        XCTAssertTrue(waitFor(settingsHeadline, labelContains: "Signed in to the NAS. Waiting for your PC's key", timeout: 15),
                      "got: \(settingsHeadline.label)")
        shot(app, "nas settings signed in")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(waitFor(headline, labelContains: "Signed in to the NAS. Waiting for your PC's key", timeout: 10),
                      "main screen got: \(headline.label)")
        XCTAssertTrue(app.descendants(matching: .any)["nasAudioLine"].label.contains("sent to the NAS"))
        shot(app, "main screen signed in")

        // Reopening the app (which also tries an automatic upload) keeps the result.
        app.terminate()
        app.launchArguments = ["-DaybookNoPrompts", "YES"]
        app.launch()
        XCTAssertTrue(headline.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(headline, labelContains: "Signed in to the NAS", timeout: 15), "after reopening: \(headline.label)")
    }

    private func waitFor(_ e: XCUIElement, labelContains text: String, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }
}
