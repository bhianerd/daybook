import XCTest

extension XCUIElement {
    /// Types into a text field and checks it all landed: a slow simulator can drop a key,
    /// and "127.0.0.1" with a dot missing is a host name, not an address.
    func replaceText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        func shown() -> String {
            let v = (value as? String) ?? ""
            return v == (placeholderValue ?? "") ? "" : v
        }
        for _ in 0..<3 {
            tap()
            for _ in 0..<3 where !shown().isEmpty {
                typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: shown().count + 2))
                if !shown().isEmpty { coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
            }
            typeText(text)
            if shown() == text { return }
        }
        XCTFail("couldn't type \(text); the field shows \(shown())", file: file, line: line)
    }
}
