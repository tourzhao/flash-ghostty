import Foundation
import GhosttyKit
import Testing
@testable import Ghostty

@Suite
struct FlashGhosttyDefaultConfigTests {
    @Test func loadsBundledDarkAppearanceThroughCoreConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0x212120)
        #expect(try colorValue("foreground", in: config) == 0xEFEDE7)
        #expect(try enumValue("cursor-style", in: config) == "bar")
        #expect(try enumValue("window-theme", in: config) == "system")

        let pointer = try #require(config.config)
        var size: Float = 0
        #expect(ghostty_config_get(pointer, &size, "font-size", 9))
        #expect(Double(size) == TerminalSessionSidebarPreferences.referenceTerminalFontSize)
        var blink = false
        #expect(ghostty_config_get(pointer, &blink, "cursor-style-blink", 18))
        #expect(blink)
        var palette = ghostty_config_palette_s()
        #expect(ghostty_config_get(pointer, &palette, "palette", 7))
        #expect(rgb(palette.colors.0) == 0x616161)
        #expect(rgb(palette.colors.4) == 0xA5D5FE)
        #expect(rgb(palette.colors.15) == 0xFEFFFF)
    }

    @Test func userThemeReplacesBundledAppearance() throws {
        let theme = try TemporaryConfig("""
        background = 102030
        foreground = d0e0f0
        cursor-style = underline
        font-size = 17
        """, finalize: false)
        let config = try TemporaryConfig("theme = \(theme.temporaryFile.path)\n")
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0x102030)
        #expect(try colorValue("foreground", in: config) == 0xD0E0F0)
        #expect(try enumValue("cursor-style", in: config) == "underline")
        let pointer = try #require(config.config)
        var size: Float = 0
        #expect(ghostty_config_get(pointer, &size, "font-size", 9))
        #expect(size == 17)
    }

    @Test func manualColorsOverrideUserThemeDuringReplay() throws {
        let theme = try TemporaryConfig("background = 102030\nforeground = d0e0f0\n", finalize: false)
        let config = try TemporaryConfig("""
        background = abcdef
        theme = \(theme.temporaryFile.path)
        cursor-style = block
        """)
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0xABCDEF)
        #expect(try colorValue("foreground", in: config) == 0xD0E0F0)
        #expect(try enumValue("cursor-style", in: config) == "block")
    }

    @Test func recursiveThemeOverridesBundledAppearance() throws {
        let theme = try TemporaryConfig("background = 123456\n", finalize: false)
        let included = try TemporaryConfig("theme = \(theme.temporaryFile.path)\n", finalize: false)
        let config = try TemporaryConfig("config-file = \(included.temporaryFile.path)\n")
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0x123456)
    }

    @Test func guiThemeOverridesManualThemeWithoutOverwritingManualColors() throws {
        let manualTheme = try TemporaryConfig("background = 102030\nforeground = d0e0f0\n", finalize: false)
        let guiTheme = try TemporaryConfig("background = 314159\nforeground = abcdef\n", finalize: false)
        let config = try TemporaryConfig("""
        theme = \(manualTheme.temporaryFile.path)
        background = 123456
        """)
        let sidecar = FlashSettingsStore.location(configPath: config.temporaryFile.path)
        defer { try? FileManager.default.removeItem(at: sidecar) }
        try "theme = \(guiTheme.temporaryFile.path)\n".write(to: sidecar, atomically: true, encoding: .utf8)
        try config.reload(nil)
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0x123456)
        #expect(try colorValue("foreground", in: config) == 0xABCDEF)
    }

    @Test func emptyThemeExplicitlyDisablesBundledAppearance() throws {
        let config = try TemporaryConfig("theme =\n")
        #expect(config.errors.isEmpty)
        #expect(try colorValue("background", in: config) == 0x282C34)
        #expect(try enumValue("cursor-style", in: config) == "block")
        #expect(try enumValue("copy-on-select", in: config) == "clipboard")
    }

    @Test(arguments: ["macos-command-dividers", "macos-context-prompt", "macos-prompt-at-bottom"],
          ["", "theme =\n", "override"])
    func shellDefaultsRespectManualOverrides(key: String, source: String) throws {
        let expected = source != "override"
        let config = try TemporaryConfig(expected ? source : "\(key) = false\n")
        #expect(config.errors.isEmpty)
        let pointer = try #require(config.config)
        var enabled = !expected
        #expect(ghostty_config_get(pointer, &enabled, key, UInt(key.utf8.count)))
        #expect(enabled == expected)
    }

    @Test func preservesClipboardDefaultsThroughCoreConfig() throws {
        let config = try TemporaryConfig("")
        #expect(config.errors.isEmpty)
        #expect(try enumValue("copy-on-select", in: config) == "clipboard")
        #expect(try enumValue("middle-click-action", in: config) == "clipboard-paste")
        #expect(try enumValue("right-click-action", in: config) == "copy")
    }

    @Test func explicitClipboardPreferencesOverrideProductDefaults() throws {
        let config = try TemporaryConfig("""
        copy-on-select = false
        middle-click-action = ignore
        right-click-action = context-menu
        """)
        #expect(config.errors.isEmpty)
        #expect(try enumValue("copy-on-select", in: config) == "none")
        #expect(try enumValue("middle-click-action", in: config) == "ignore")
        #expect(try enumValue("right-click-action", in: config) == "context-menu")
    }

    @Test func preservesLegacyMacOSClipboardPreferences() throws {
        let config = try TemporaryConfig("""
        copy-on-select = true
        middle-click-action = primary-paste
        """)
        #expect(config.errors.isEmpty)
        #expect(try enumValue("copy-on-select", in: config) == "clipboard")
        #expect(try enumValue("middle-click-action", in: config) == "clipboard-paste")
    }

    private func enumValue(_ key: String, in config: Ghostty.Config) throws -> String {
        let pointer = try #require(config.config)
        var value: UnsafePointer<CChar>?
        #expect(ghostty_config_get(pointer, &value, key, UInt(key.utf8.count)))
        return String(cString: try #require(value))
    }

    private func colorValue(_ key: String, in config: Ghostty.Config) throws -> UInt32 {
        let pointer = try #require(config.config)
        var value = ghostty_config_color_s()
        #expect(ghostty_config_get(pointer, &value, key, UInt(key.utf8.count)))
        return rgb(value)
    }

    private func rgb(_ color: ghostty_config_color_s) -> UInt32 {
        UInt32(color.r) << 16 | UInt32(color.g) << 8 | UInt32(color.b)
    }

    @Test func enablesClaudeTerminalOwnedScrollback() throws {
        let resourceURL = try #require(Bundle.main.url(
            forResource: FlashGhosttyDefaultConfig.resourceName,
            withExtension: FlashGhosttyDefaultConfig.resourceExtension
        ))
        let source = try String(contentsOf: resourceURL, encoding: .utf8)

        #expect(source.contains(
            "env = CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN=1"
        ))
    }
}
