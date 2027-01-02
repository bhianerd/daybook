import XCTest

extension XCUIElement {
    /// Types into a text field and checks it all landed: a slow simulator can drop a key,
    /// and "127.0.0.1" with a dot missing is a host name, not an address.
    func replaceText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<3 {
            coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()  // cursor at the end
            let current = (value as? String) ?? ""
            let clear = current == (placeholderValue ?? "") ? 0 : current.count + 2
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: clear) + text)
            if (value as? String) == text { return }
        }
        XCTFail("couldn't type \(text); the field shows \(value ?? "nothing")", file: file, line: line)
    }
}
