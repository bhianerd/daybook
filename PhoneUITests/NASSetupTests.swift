import XCTest

/// The whole NAS path against a stand-in WebDAV folder on the test machine
/// (scripts/fake_webdav.py on 127.0.0.1:8089, test login only): NAS unreachable, wrong
/// password, the right one, an upload the NAS reports short (the iPhone keeps its copy),
/// a full upload, and pairing the PC. After the test, scripts/verify_nas_roundtrip.py opens
/// the uploaded files with the key from the pairing file, as the PC will.
final class NASSetupTests: XCTestCase {
    private let nas = "http://127.0.0.1:8089/daybook"

    func testNASWorksOnItsOwnEndToEnd() throws {
        try setToy("test-short-head.txt", "off")
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookResetNAS", "YES", "-DaybookSampleClips", "YES",
                               "-DaybookSkipOnboarding", "YES"]
        app.launch()
        let headline = app.buttons["homeStatus"]
        XCTAssertTrue(headline.waitForExistence(timeout: 15), "screen was:\n\(app.debugDescription)")
        XCTAssertTrue(headline.label.contains("Tap to set up your NAS"), "got: \(headline.label)")
        headline.tap()

        // 1. Nothing listening at that address.
        let address = app.textFields["nasAddress"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap(); address.typeText("http://127.0.0.1:9/daybook")
        let user = app.textFields["nasUser"]
        user.tap(); user.typeText("tester")
        let password = app.secureTextFields["nasPassword"]
        password.tap(); password.typeText("wrong-pass")
        let save = app.buttons["nasSave"]
        XCTAssertTrue(save.isEnabled, "Save should be on once a password is typed; screen was:\n\(app.debugDescription)")
        save.tap()
        let settingsHeadline = app.descendants(matching: .any)["nasSettingsHeadline"]
        XCTAssertTrue(waitFor(settingsHeadline, contains: "can't reach the NAS", timeout: 30),
                      "got: \(settingsHeadline.label); screen was:\n\(app.debugDescription)")
        if !settingsHeadline.label.contains("can't reach") { return }  // the rest can't pass; the screen dump says why

        // 2. The right address, the wrong password.
        address.tap()
        address.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + nas)
        app.buttons["checkSignIn"].tap()
        XCTAssertTrue(waitFor(settingsHeadline, contains: "didn't accept", timeout: 15), "got: \(settingsHeadline.label)")

        // 3. The right password: connected, with no PC involved.
        password.tap(); password.typeText("right-pass")
        app.buttons["nasSave"].tap()
        XCTAssertTrue(waitFor(settingsHeadline, contains: "Connected", timeout: 15), "got: \(settingsHeadline.label)")
        shot(app, "nas connected")

        // 4. The NAS reports a short file: the upload stops and the iPhone keeps its copies.
        try setToy("test-short-head.txt", "on")
        let send = app.buttons["sendToNAS"]
        send.tap()
        let note = app.descendants(matching: .any)["nasUploadNote"]
        XCTAssertTrue(waitFor(note, contains: "didn't get the whole file", timeout: 20), "got: \(note.label)")

        // 5. A full upload.
        try setToy("test-short-head.txt", "off")
        send.tap()
        XCTAssertTrue(waitFor(note, contains: "Sent 2 recording", timeout: 20), "got: \(note.label)")

        // 6. Pair the PC: the code goes to the stand-in NAS for the check after the test.
        let pair = app.buttons["pairPC"]
        for _ in 0..<4 where !pair.isHittable { app.swipeUp() }
        pair.tap()
        let codeRow = app.descendants(matching: .any)["pairingCode"]
        XCTAssertTrue(codeRow.waitForExistence(timeout: 15))
        let text = codeRow.label + " " + ((codeRow.value as? String) ?? "")
        let code = try XCTUnwrap(text.range(of: #"[0-9A-Z]{4}(-[0-9A-Z]{4}){4}"#, options: .regularExpression)
            .map { String(text[$0]) }, "no code in: \(text)")
        try setToy("test-pairing-code.txt", code)
        shot(app, "paired")

        // 7. The main screen says where the audio is.
        for _ in 0..<4 where !app.navigationBars.buttons.element(boundBy: 0).isHittable { app.swipeDown() }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(waitFor(headline, contains: "All saved to your NAS", timeout: 10), "home got: \(headline.label)")
        // The PC hasn't taken its copy, so the key warning shows.
        XCTAssertTrue(app.descendants(matching: .any)["keyWarning"].waitForExistence(timeout: 5), "should warn about the key")
        shot(app, "home after upload")
        app.buttons["settings"].tap()
        let audio = app.descendants(matching: .any)["nasAudioLine"]
        XCTAssertTrue(waitFor(audio, contains: "0 recordings on this iPhone waiting, 2 sent to the NAS", timeout: 10),
                      "got: \(audio.label)")
        shot(app, "iphone settings")

        // 8. Reopening keeps it (and updating keeps the address, password and key). With the
        // iPhone's kept copies gone, the recordings come from the NAS: listed, fetched,
        // unlocked with the iPhone's key and played.
        app.terminate()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookSkipOnboarding", "YES", "-DaybookNoKeptCopies", "YES"]
        app.launch()
        XCTAssertTrue(headline.waitForExistence(timeout: 15))
        XCTAssertTrue(waitFor(headline, contains: "All saved to your NAS", timeout: 15), "after reopening: \(headline.label)")
        let stretch = app.buttons["stretch-daybook-20270115T080000Z-0000.m4a"]
        for _ in 0..<4 where !stretch.waitForExistence(timeout: 5) { app.swipeUp() }
        XCTAssertTrue(stretch.exists, "the NAS recordings should be listed; screen was:\n\(app.debugDescription)")
        shot(app, "home from the NAS")
        stretch.tap()
        let playing = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'playing'"), object: stretch)
        XCTAssertEqual(XCTWaiter.wait(for: [playing], timeout: 20), .completed,
                       "should fetch, unlock and play from the NAS; got \(String(describing: stretch.value))")
    }

    /// Writes a small file to the stand-in NAS (test switches and the pairing code).
    private func setToy(_ name: String, _ text: String) throws {
        var req = URLRequest(url: URL(string: "\(nas)/\(name)")!)
        req.httpMethod = "PUT"
        req.httpBody = Data(text.utf8)
        req.setValue("Basic " + Data("tester:right-pass".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let done = expectation(description: "put \(name)")
        var status = 0
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 90)  // a slow runner once took 61 s for the first request
        XCTAssertTrue([200, 201].contains(status), "the stand-in NAS answered \(status)")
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
