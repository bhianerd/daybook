import XCTest

/// Updating from build 15, which locked recordings before uploading them. The stand-in NAS
/// starts with what build 15 left: two locked recordings, a locked day context file, and
/// one file locked to some other key that can never open here. The test checks a locked
/// recording still plays, then that the conversion to plain files survives being cut off
/// partway (the NAS refuses uploads after the first one), finishes on the next run,
/// and leaves the unreadable file alone. scripts/verify_nas_roundtrip.py checks the
/// folder again afterwards.
final class UpdateFromLockedTests: XCTestCase {
    private let nas = "http://127.0.0.1:8089/daybook"

    func testLockedRecordingsTurnIntoPlainFiles() throws {
        try setToy("test-wipe.txt", "")
        let app = XCUIApplication()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookResetNAS", "YES", "-DaybookSampleClips", "YES",
                               "-DaybookSkipOnboarding", "YES", "-DaybookNoKeptCopies", "YES",
                               "-DaybookTestNAS", nas, "-DaybookSeedLocked", "YES"]
        app.launch()

        // 1. What build 15 left is listed and still plays (opened with the old key).
        var files: [String] = []
        for _ in 0..<30 {
            files = try nasFiles()
            if files.filter({ $0.hasSuffix(".dbk2") }).count == 4 { break }
            Thread.sleep(forTimeInterval: 2)
        }
        XCTAssertEqual(files.filter { $0.hasSuffix(".dbk2") }.count, 4, "seeded: \(files)")
        let stretch = app.buttons["stretch-daybook-20270115T080000Z-0000.m4a"]
        app.swipeDown()  // list the NAS again
        for _ in 0..<6 where !stretch.waitForExistence(timeout: 10) { app.swipeDown() }
        XCTAssertTrue(stretch.exists, "the locked recordings should be listed; screen was:\n\(app.debugDescription)")
        stretch.tap()
        XCTAssertTrue(wait(stretch, for: "playing", timeout: 20), "a locked recording should still play")
        stretch.tap()
        shot(app, "home with locked recordings")

        // 2. The NAS takes one upload, then refuses: the conversion stops partway.
        try setToy("test-fail-puts-after.txt", "1 .m4a")
        app.buttons["settings"].tap()
        app.descendants(matching: .any)["nasSettings"].tap()
        let send = app.buttons["sendToNAS"]
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        send.tap()
        let note = app.descendants(matching: .any)["nasUploadNote"]
        XCTAssertTrue(waitFor(note, contains: "Converting older recordings stopped", timeout: 40), "got: \(note.label)")
        files = try nasFiles()
        XCTAssertEqual(files.filter(isPlainRecording).count, 1, "one converted before the NAS refused: \(files)")
        XCTAssertEqual(files.filter { $0.hasSuffix(".dbk2") }.count, 3, "the rest still locked, none lost: \(files)")

        // 3. The next run finishes, and leaves the file that can't be opened as it is.
        try setToy("test-fail-puts-after.txt", "off")
        send.tap()
        XCTAssertTrue(waitFor(note, contains: "couldn't be opened", timeout: 40), "got: \(note.label)")
        files = try nasFiles()
        XCTAssertEqual(files.filter(isPlainRecording).count, 2, "both recordings plain: \(files)")
        XCTAssertEqual(files.filter { $0.hasSuffix(".dbk2") }, ["2027-01-14/daybook-20270114T120000Z-0099.m4a.dbk2"],
                       "only the unreadable file is still locked: \(files)")
        XCTAssertTrue(files.contains("context/context-2027-01-14.json"), "the day context is plain too: \(files)")
        shot(app, "conversion finished")

        // 4. Home still plays the recording, now from the plain file.
        app.terminate()
        app.launchArguments = ["-DaybookNoPrompts", "YES", "-DaybookSkipOnboarding", "YES", "-DaybookNoKeptCopies", "YES"]
        app.launch()
        for _ in 0..<6 where !stretch.waitForExistence(timeout: 10) { app.swipeDown() }
        XCTAssertTrue(stretch.exists, "screen was:\n\(app.debugDescription)")
        stretch.tap()
        XCTAssertTrue(wait(stretch, for: "playing", timeout: 20), "the plain recording should play")
        shot(app, "home after conversion")
    }

    private func isPlainRecording(_ path: String) -> Bool {
        path.range(of: #"^\d{4}-\d{2}-\d{2}/\d{2}-\d{2}-\d{2}_UTC[+-]\d{4}\.m4a$"#, options: .regularExpression) != nil
    }

    /// Every file on the stand-in NAS (one level of folders, two under places/), test switches left out.
    private func nasFiles() throws -> [String] {
        func list(_ path: String) throws -> [(name: String, folder: Bool)] {
            var req = URLRequest(url: URL(string: "\(nas)/\(path)")!)
            req.httpMethod = "PROPFIND"
            req.setValue("1", forHTTPHeaderField: "Depth")
            req.setValue("Basic " + Data("tester:right-pass".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            let done = expectation(description: "list \(path)")
            var body = ""
            URLSession.shared.dataTask(with: req) { data, _, _ in
                body = String(decoding: data ?? Data(), as: UTF8.self)
                done.fulfill()
            }.resume()
            wait(for: [done], timeout: 60)
            let hrefs = body.components(separatedBy: "<d:href>").dropFirst().compactMap { $0.components(separatedBy: "</d:href>").first }
            let me = "/daybook/" + path
            return hrefs.filter { $0 != me && $0 != me + "/" }.map { href in
                let folder = href.hasSuffix("/")
                let trimmed = folder ? String(href.dropLast()) : href
                return (String(trimmed.split(separator: "/").last ?? ""), folder)
            }
        }
        var out: [String] = []
        for top in try list("") where !top.name.hasPrefix("test-") {
            guard top.folder else { out.append(top.name); continue }
            for e in try list(top.name + "/") {
                if e.folder {
                    out += try list("\(top.name)/\(e.name)/").map { "\(top.name)/\(e.name)/\($0.name)" }
                } else {
                    out.append("\(top.name)/\(e.name)")
                }
            }
        }
        return out.sorted()
    }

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
        wait(for: [done], timeout: 90)
        XCTAssertTrue([200, 201].contains(status), "the stand-in NAS answered \(status)")
    }

    private func wait(_ e: XCUIElement, for value: String, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "value == %@", value)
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
