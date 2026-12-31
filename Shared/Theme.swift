import SwiftUI

/// Daybook's look, built on Apple's watchOS design language (SF Pro Rounded, SF Symbols,
/// full-screen tinted backgrounds) rather than a third-party kit. One accent per state:
/// coral red while recording, mint while paused, amber for anything that needs a look.
enum Theme {
    static let recording = Color(red: 1.00, green: 0.27, blue: 0.33)
    static let paused = Color(red: 0.20, green: 0.84, blue: 0.62)
    static let warning = Color(red: 1.00, green: 0.78, blue: 0.25)

    static func tint(recording: Bool) -> Color { recording ? Self.recording : Self.paused }

    static func title(_ style: Font.TextStyle = .title2) -> Font { .system(style, design: .rounded).weight(.semibold) }
    static func body(_ style: Font.TextStyle = .footnote) -> Font { .system(style, design: .rounded) }
}
