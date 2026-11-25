import SwiftUI
import UIKit

/// Complice's colors, shared by the app, widget and share extension. Each has a light and a dark
/// variant so text on it keeps its contrast in both appearances.
extension Color {
    /// Accent: controls, links, selection.
    static let ink = Color(light: 0x2F3B52, dark: 0xA9B8D6)
    /// My bubbles; white text sits on it in both appearances.
    static let inkBubble = Color(light: 0x2F3B52, dark: 0x3A4864)
    /// Play Mood accents.
    static let plum = Color(light: 0x6A5577, dark: 0xB9A3C8)
    /// My Play Mood bubbles; white text sits on it in both appearances.
    static let plumBubble = Color(light: 0x5A4767, dark: 0x4B3B57)

    init(light: UInt32, dark: UInt32) {
        func rgb(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
}

/// So `.foregroundStyle(.ink)`, `.background(.plum, in:)` and friends work like the system colors.
extension ShapeStyle where Self == Color {
    static var ink: Color { Color.ink }
    static var inkBubble: Color { Color.inkBubble }
    static var plum: Color { Color.plum }
    static var plumBubble: Color { Color.plumBubble }
}
