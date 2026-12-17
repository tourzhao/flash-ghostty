import AppKit
import SwiftUI

/// Shared chrome colors follow the application's Light, Dark, or System appearance.
/// Terminal ANSI colors remain owned by the terminal's color theme.
enum FlashTheme {
    static let cornerRadius: CGFloat = 7
    static let toolbarHeight: CGFloat = 36
    static let canvas = color(light: 0xFAF9F6, dark: 0x212120)
    static let sidebar = color(light: 0xF3F2ED, dark: 0x1A1A19)
    static let surface = color(light: 0xFFFFFD, dark: 0x242423)
    static let elevatedSurface = color(light: 0xFFFFFF, dark: 0x30302E)
    static let field = color(light: 0xFBFAF7, dark: 0x20201F)
    static let border = color(light: 0xDFDDD6, dark: 0x393936)
    static let hover = color(light: 0xECEAE4, dark: 0x292927)
    static let selection = color(light: 0xE6E3DB, dark: 0x353531)
    static let selectionBorder = color(light: 0xC8C4BA, dark: 0x54544F)
    static let text = color(light: 0x262522, dark: 0xEFEDE7)
    static let secondaryText = color(light: 0x625F57, dark: 0xB5B3AB)
    static let mutedText = color(light: 0x746F66, dark: 0x98968E)
    static let accent = color(light: 0x9F472A, dark: 0xEA9675)
    static let onAccent = color(light: 0xFFFFFF, dark: 0x27170F)
    // Small status text and dots need contrast on selected rows in both modes.
    static let needsInput = color(light: 0x8C4300, dark: 0xFFB454)
    static let completed = color(light: 0x187439, dark: 0x46D872)
    static let failed = color(light: 0xAF2525, dark: 0xFF746E)

    static func interfaceFont(_ size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "Roboto-Bold"
        case .medium, .semibold: name = "Roboto-Medium"
        default: name = "Roboto-Regular"
        }
        return NSFont(name: name, size: size) ?? NSFont.systemFont(ofSize: size, weight: weight)
    }

    static func font(_ size: Double, weight: NSFont.Weight = .regular) -> Font {
        Font(interfaceFont(size, weight: weight))
    }

    static func monoFont(_ size: Double) -> Font {
        guard let font = NSFont(name: "Hack-Regular", size: size) else {
            return .system(size: size, weight: .regular, design: .monospaced)
        }
        return Font(font)
    }

    private static func color(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
