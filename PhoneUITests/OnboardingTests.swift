import XCTest

/// Onboarding on a fresh install, then as after an update. Uses the stand-in NAS
/// (scripts/fake_webdav.py on 127.0.0.1:8089, test login only), never a real address.
final class OnboardingTests: XCTestCase {
    func testFreshInstallThenUpdate() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookResetNAS", "YES", "-DaybookResetOnboarding", "YES",
                               "-DaybookFreshInstall", "YES"]
        app.launch()
        let title = app.staticTexts["onboardingTitle"]

        // 1. What Daybook does. Only Continue: this one can't be skipped.
        XCTAssertTrue(title.waitForExistence(timeout: 15), "screen was:\n\(app.debugDescription)")
        XCTAssertEqual(title.label, "Your day, remembered")
        XCTAssertFalse(app.buttons["onboardingSkip"].exists)
        shot(app, "onboarding 1 welcome")
        app.buttons["onboardingNext"].tap()

        // 2. Permissions, with a reason for each. Skipped here (iOS's own prompts aren't part of the app).
        XCTAssertTrue(waitFor(title, equals: "Add context to your day"))
        shot(app, "onboarding 2 permissions")
        app.buttons["onboardingSkip"].tap()

        // 3. NAS sign-in, tested on the spot.
        XCTAssertTrue(waitFor(title, equals: "Connect your NAS"))
        shot(app, "onboarding 3 nas")
        let address = app.textFields["nasAddress"]
        address.tap(); address.typeText("http://127.0.0.1:8089/daybook")
        let user = app.textFields["nasUser"]
        user.tap(); user.typeText("tester")
        let password = app.secureTextFields["nasPassword"]
        password.tap(); password.typeText("wrong-pass")
        app.buttons["nasTest"].tap()
        let result = app.descendants(matching: .any)["nasResult"]
        XCTAssertTrue(waitFor(result, contains: "didn't accept", timeout: 20), "got: \(result.label)")
        password.tap(); password.typeText("right-pass")
        app.buttons["nasTest"].tap()
        XCTAssertTrue(waitFor(result, contains: "Connected", timeout: 20), "got: \(result.label)")
        shot(app, "onboarding 3 nas connected")
        app.buttons["onboardingNext"].tap()

        // 4. The watch. There's no paired watch here, so it's skipped after the screenshot.
        XCTAssertTrue(waitFor(title, equals: "Try it with your watch"))
        shot(app, "onboarding 4 watch")
        app.buttons["onboardingSkip"].tap()
        XCTAssertTrue(app.buttons["homeStatus"].waitForExistence(timeout: 10))
        shot(app, "iphone home after onboarding")

        // As after an update: the NAS is set up and permissions were asked, so only the watch step is left.
        app.terminate()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookResetOnboarding", "YES", "-DaybookPermissionsAsked", "YES"]
        app.launch()
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(title, equals: "Try it with your watch"), "an update should skip done steps; got: \(title.label)")
        XCTAssertFalse(app.staticTexts["onboardingStep"].exists, "one step left: no step count")
        app.buttons["onboardingSkip"].tap()
        XCTAssertTrue(app.buttons["homeStatus"].waitForExistence(timeout: 10))
    }

    private func waitFor(_ e: XCUIElement, equals text: String, timeout: TimeInterval = 10) -> Bool {
        let p = NSPredicate(format: "label == %@", text)
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    private func waitFor(_ e: XCUIElement, contains text: String, timeout: TimeInterval) -> Bool {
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
