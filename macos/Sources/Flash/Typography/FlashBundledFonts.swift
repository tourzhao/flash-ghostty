import CoreText
import Foundation

/// Fonts belong to this process only; users do not need to install them in
/// Font Book, and other applications' font choices remain unaffected.
enum FlashBundledFonts {
    static let postScriptNames = [
        "Hack-Regular", "Hack-Bold", "Hack-Italic", "Hack-BoldItalic",
        "Roboto-Regular", "Roboto-Medium", "Roboto-Bold"
    ]

    static var terminalFontAvailable: Bool {
        registeredFontNames.contains("Hack-Regular")
    }

    /// Static initialization is thread-safe and runs once, before font discovery
    /// or the native CLI action. Config loading also forces it in test hosts.
    static func register() {
        _ = registeredFontNames
    }

    private static let registeredFontNames: Set<String> = {
        var available = Set<String>()
        for name in postScriptNames {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else {
                Ghostty.logger.warning("Bundled font is missing: \(name, privacy: .public)")
                continue
            }

            var error: Unmanaged<CFError>?
            let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            let registrationError = error?.takeRetainedValue()
            if registered {
                // The bundled files' PostScript names are verified by tests.
                // Avoid starting system-wide font discovery on the main thread.
                available.insert(name)
                continue
            }

            let font = CTFontCreateWithName(name as CFString, 13, nil)
            // CoreText can return a substitute font; check the actual name.
            if CTFontCopyPostScriptName(font) as String == name {
                available.insert(name)
            } else {
                let detail = registrationError.map { CFErrorCopyDescription($0) as String } ?? "Font name did not match"
                Ghostty.logger.warning(
                    "Could not register bundled font \(name, privacy: .public): \(detail, privacy: .public)"
                )
            }
        }
        return available
    }()
}
