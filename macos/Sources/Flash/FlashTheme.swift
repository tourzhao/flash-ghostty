import AppKit
import SwiftUI

/// Shared chrome colors follow the application's Light, Dark, or System appearance.
/// Terminal ANSI colors remain owned by the terminal's color theme.
enum FlashTheme {
    static let cornerRadius: CGFloat = 4
    static let toolbarHeight: CGFloat = 36
    static let canvas = color(light: 0xF9F9FA, dark: 0x050505)
    static let sidebar = color(light: 0xF0F1F3, dark: 0x111111)
    static let surface = color(light: 0xFFFFFF, dark: 0x171717)
    static let elevatedSurface = color(light: 0xFFFFFF, dark: 0x242424)
    static let field = color(light: 0xF5F5F7, dark: 0x0B0B0B)
    static let border = color(light: 0xDCDEE3, dark: 0x2A2A2A)
    static let hover = color(light: 0xE6E8ED, dark: 0x1D1D1D)
    static let selection = color(light: 0xE2E3E5, dark: 0x292929)
    static let selectionBorder = color(light: 0xC7C9CC, dark: 0x414141)
    static let text = color(light: 0x23252C, dark: 0xE6E6E6)
    static let secondaryText = color(light: 0x60646F, dark: 0x9B9B9B)
    static let mutedText = color(light: 0x737884, dark: 0x777777)
    static let accent = color(light: 0x007FA8, dark: 0x19AAD8)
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
