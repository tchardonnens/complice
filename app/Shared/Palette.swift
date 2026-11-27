import SwiftUI
import UIKit

/// Complice's colors, shared by the app, widget and share extension. Each has a light and a dark
/// variant so text on it keeps its contrast in both appearances.
extension Color {
    /// Accent: controls, links, selection. Black, or white in dark mode.
    static let ink = Color(light: 0x000000, dark: 0xFFFFFF)
    /// Play Mood: the chat, its banner and its badge while it's on. White text keeps 4.5:1 on both.
    static let play = Color(light: 0xC2185B, dark: 0xD63370)

    init(light: UInt32, dark: UInt32) {
        func rgb(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
}

/// So `.foregroundStyle(.ink)`, `.background(.ink, in:)` and friends work like the system colors.
extension ShapeStyle where Self == Color {
    static var ink: Color { Color.ink }
    static var play: Color { Color.play }
}
