import AppKit
import Darwin
import Foundation
import GhosttyKit
import SwiftUI
import Testing
@testable import Ghostty

@Suite @MainActor
struct FlashSettingsModelTests {
    @Test
    func settingsSearchMatchesSectionsChoicesKeysAndWorkspacePreferences() {
        let clear = FlashSettingsFilter(query: "   ")
        #expect(!clear.isSearching)
        #expect(clear.sections == FlashSettingsSection.allCases)
        #expect(clear.settings.count == FlashSetting.all.count)
        #expect(clear.workspace == FlashWorkspaceSetting.allCases)
        #expect(FlashSettingsFilter(query: "clipboard   PASTE").sections == [.terminal])
        #expect(FlashSettingsFilter(query: "Compact Tabs").settings.map(\.key) == ["macos-titlebar-style"])
        #expect(FlashSettingsFilter(query: "minimum-contrast").settings.map(\.key) == ["minimum-contrast"])
        #expect(FlashSettingsFilter(query: "hidden browser").workspace == [.hiddenFiles])
        #expect(FlashSettingsFilter(query: "workspace height").workspace == [.cardHeight])
        #expect(FlashSettingsFilter(query: "nonexistent-key").sections.isEmpty)
    }

    @Test
    func previewDoesNotCommitOrReadCustomThemePathsUntilApply() throws {
        let fixture = try Fixture(config: "font-size = 14\n")
        let model = fixture.model()
        let theme = try setting("theme")
        #expect(model.themeSample != nil)
        let file = fixture.root.appendingPathComponent("Preview")
        try Data("foreground = #ff0000\n".utf8).write(to: file)
        model.set(file.path, for: theme)
        #expect(model.themeSample == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
        model.discard()
        #expect(model.themeSample != nil)
        #expect(!model.isDirty)
        if let bundled = model.themeNames.first {
            #expect(model.sample(for: bundled) != nil)
            #expect(!model.isDirty)
            model.set(bundled, for: theme)
            #expect(model.themeSample != nil)
            #expect(model.isDirty)
            #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
        }
    }

    @Test
    func appearanceControlsRoundTripWithoutChangingUntouchedToggleSpelling() throws {
        let fixture = try Fixture(config: "minimum-contrast = 2\nunfocused-split-opacity = 0.8\n")
        try fixture.writeOverrides("font-thicken = T\n")
        let model = fixture.model()
        let contrast = try setting("minimum-contrast")
        let dimming = try setting("unfocused-split-opacity")
        let thicken = try setting("font-thicken")
        #expect(model.value(for: contrast) == "2")
        #expect(model.value(for: dimming) == "0.8")
        #expect(FlashSetting.toggleIsOn(model.value(for: thicken)))
        model.set("4.5", for: contrast)
        model.set("0.65", for: dimming)
        #expect(model.apply())
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8).hasPrefix("font-thicken = T\n"))
        let config = Ghostty.Config(at: fixture.configURL.path)
        let pointer = try #require(config.config)
        var minimum: Double = 0
        #expect(ghostty_config_get(pointer, &minimum, contrast.key, UInt(contrast.key.utf8.count)))
        #expect(minimum == 4.5)
        #expect(abs(config.unfocusedSplitOpacity - 0.35) < 0.0001)
    }

    @Test(arguments: ["light", "dark"])
    func eitherMissingThemeBranchPreventsSavingAllChanges(missing: String) throws {
        let fixture = try Fixture(config: "font-size = 13\n")
        let original = "font-size = 15\n"
        try fixture.writeOverrides(original)
        let light = fixture.root.appendingPathComponent("light")
        let dark = fixture.root.appendingPathComponent("dark")
        let valid = missing == "light" ? dark : light
        try Data("foreground = ffffff\n".utf8).write(to: valid)
        var reloads = 0
        let model = fixture.model { reloads += 1 }
        model.colorScheme = missing == "light" ? .dark : .light
        model.set("light:\(light.path),dark:\(dark.path)", for: try setting("theme"))
        model.sidebarRowHeight = 96
        #expect(!model.apply())
        #expect(model.error?.contains(missing.capitalized) == true)
        #expect(model.isDirty)
        #expect(reloads == 0)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == original)
        #expect(fixture.persistedPreference(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == nil)
    }

    @Test
    func themeSampleAndInheritedSettingsFollowAppearanceWithoutOverwritingDrafts() throws {
        let fixture = try Fixture(config: "font-size = 13\n")
        let light = fixture.root.appendingPathComponent("light")
        let dark = fixture.root.appendingPathComponent("dark")
        try Data("background = ffffff\ncursor-style = bar\n".utf8).write(to: light)
        try Data("background = 010203\ncursor-style = underline\n".utf8).write(to: dark)
        let model = fixture.model()
        let theme = try setting("theme")
        let cursor = try setting("cursor-style")
        model.colorScheme = .dark
        model.set("light:\(light.path),dark:\(dark.path)", for: theme)
        #expect(model.themeSample == nil)
        model.colorScheme = .light
        #expect(model.themeSample == nil)
        #expect(model.apply())
        let lightSample = try #require(model.themeSample)
        #expect(model.value(for: cursor) == "bar")
        model.colorScheme = .dark
        let darkSample = try #require(model.themeSample)
        #expect(darkSample.background != lightSample.background)
        #expect(model.value(for: cursor) == "underline")
        #expect(!model.isDirty)
        model.discard()
        #expect(model.themeSample?.background == darkSample.background)
        model.set("18", for: try setting("font-size"))
        model.set("block", for: cursor)
        model.reset(cursor)
        #expect(model.value(for: cursor) == "underline")
        model.colorScheme = .light
        #expect(model.themeSample?.background == lightSample.background)
        #expect(model.value(for: cursor) == "bar")
        #expect(model.value(forKey: "font-size") == "18")
        #expect(model.isDirty)
    }

    @Test(arguments: [false, true])
    func returningToSavedThemeAfterResetRestoresInheritedFields(savedOverride: Bool) throws {
        let fixture = try Fixture(config: "font-size = 13\n")
        let saved = fixture.root.appendingPathComponent("saved")
        let draft = fixture.root.appendingPathComponent("draft")
        try Data("background = 010203\ncursor-style = bar\n".utf8).write(to: saved)
        try Data("background = ffffff\ncursor-style = underline\n".utf8).write(to: draft)
        let original = "theme = \(saved.path)\n" + (savedOverride ? "cursor-style = block\n" : "")
        try fixture.writeOverrides(original)
        var reloads = 0
        let model = fixture.model { reloads += 1 }
        let theme = try setting("theme")
        let cursor = try setting("cursor-style")
        let background = try #require(model.themeSample).background

        model.set(draft.path, for: theme)
        if !savedOverride { model.set("block", for: cursor) }
        model.reset(cursor)
        #expect(model.value(for: cursor) == "underline")
        #expect(model.themeSample?.background != background)

        model.set(saved.path, for: theme)
        #expect(model.value(for: cursor) == "bar")
        #expect(model.themeSample?.background == background)
        #expect(!model.isOverridden(cursor))
        #expect(model.isDirty == savedOverride)
        #expect(model.error == nil)
        #expect(reloads == 0)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == original)
    }

    @Test(arguments: ["light", "dark", "system"])
    func interfaceThemeAppliesAndMapsToAppAppearance(value: String) throws {
        let fixture = try Fixture(config: "window-theme = auto\nbackground = #ffffff\n")
        let model = fixture.model()
        let interfaceTheme = try setting("window-theme")
        #expect(interfaceTheme.section == .appearance)
        #expect(model.value(for: interfaceTheme) == "auto")
        model.set(value, for: interfaceTheme)
        #expect(model.apply())
        let config = Ghostty.Config(at: fixture.configURL.path)
        #expect(config.loaded)
        #expect(config.errors.isEmpty)
        #expect(config.windowTheme == value)
        let appearance = NSAppearance(ghosttyConfig: config)
        switch value {
        case "light": #expect(appearance?.name == .aqua)
        case "dark": #expect(appearance?.name == .darkAqua)
        default: #expect(appearance == nil)
        }
        #expect(fixture.model().value(for: interfaceTheme) == value)
        #expect(try String(contentsOf: fixture.configURL, encoding: .utf8) ==
                "window-theme = auto\nbackground = #ffffff\n")
    }

    @Test(arguments: ["macos-command-dividers", "macos-context-prompt", "macos-prompt-at-bottom"])
    func shellTogglePersistsAndResetsToManualPreference(key: String) throws {
        let manual = "\(key) = false\n"
        let fixture = try Fixture(config: manual)
        let toggle = try setting(key)
        #expect(toggle.section == .terminal)
        let model = fixture.model()
        #expect(model.value(for: toggle) == "false")
        model.set("true", for: toggle)
        #expect(model.apply())
        let config = Ghostty.Config(at: fixture.configURL.path)
        let pointer = try #require(config.config)
        var enabled = false
        #expect(ghostty_config_get(pointer, &enabled, toggle.key, UInt(toggle.key.utf8.count)))
        #expect(enabled)

        let reopened = fixture.model()
        #expect(reopened.isOverridden(toggle))
        #expect(reopened.value(for: toggle) == "true")
        reopened.reset(toggle)
        #expect(reopened.apply())
        let restored = fixture.model()
        #expect(!restored.isOverridden(toggle))
        #expect(restored.value(for: toggle) == "false")
        #expect(try String(contentsOf: fixture.configURL, encoding: .utf8) == manual)
    }

    @Test
    func guiSettingsOverrideRecursiveIncludesWithoutChangingManualFiles() throws {
        let fixture = try Fixture(config: "font-size = 12\nconfig-file = included.ghostty\n")
        let included = fixture.root.appendingPathComponent("included.ghostty")
        try Data("font-size = 14\n".utf8).write(to: included)
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        let fontSize = try setting("font-size")
        #expect(model.didLoad)
        #expect(model.value(for: fontSize) == "14")
        #expect(!model.isOverridden(fontSize))

        model.set("18", for: fontSize)
        #expect(model.apply())
        #expect(reloadCount == 1)
        #expect(!model.isDirty)
        #expect(try fixture.effectiveFontSize() == 18)
        #expect(try fixture.effectiveFontSize(loadSettings: false) == 14)
        #expect(try String(contentsOf: fixture.configURL, encoding: .utf8) ==
                "font-size = 12\nconfig-file = included.ghostty\n")
        #expect(try String(contentsOf: included, encoding: .utf8) == "font-size = 14\n")

        model.discard()
        #expect(model.value(for: fontSize) == "18")
        #expect(model.isOverridden(fontSize))
    }

    @Test
    func resetRemovesOnlyTheGuiOverrideAndRestoresManualConfiguration() throws {
        let fixture = try Fixture(config: "font-size = 20\n")
        try fixture.writeOverrides("# Keep this note\nfont-size = 32\nright-click-action = paste\n")
        let model = fixture.model()
        let fontSize = try setting("font-size")
        #expect(model.value(for: fontSize) == "32")
        model.reset(fontSize)
        #expect(model.value(for: fontSize) == "20")
        #expect(model.apply())
        #expect(try fixture.effectiveFontSize() == 20)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) ==
                "# Keep this note\nright-click-action = paste\n")
        #expect(model.isOverridden(try setting("right-click-action")))
        #expect(!model.isOverridden(fontSize))
    }

    @Test
    func discardDoesNotWriteTerminalSettingsOrWorkspacePreferences() throws {
        let fixture = try Fixture(config: "font-size = 13\n")
        fixture.defaults.set(14.0, forKey: TerminalSessionSidebarPreferences.sessionFontSizeKey)
        fixture.defaults.set(92.0, forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey)
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        let fontSize = try setting("font-size")
        model.set("24", for: fontSize)
        model.sidebarFontSize = 17
        model.sidebarRowHeight = 140
        model.showHiddenFiles = true
        #expect(model.isDirty)
        model.discard()
        #expect(model.value(for: fontSize) == "13")
        #expect(model.sidebarFontSize == 14)
        #expect(model.sidebarRowHeight == 92)
        #expect(!model.showHiddenFiles)
        #expect(!model.isDirty)
        #expect(reloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionFontSizeKey) == 14)
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == 92)
        #expect(fixture.persistedPreference(forKey: FlashFileBrowserPreferences.showingHiddenFilesKey) == nil)
    }

    @Test
    func invalidCoreValuePreventsBothTerminalAndWorkspaceWrites() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        let original = "font-size = 14\n"
        try fixture.writeOverrides(original)
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        model.set("not-a-cursor-shape", for: try setting("cursor-style"))
        model.sidebarFontSize = 17
        model.sidebarRowHeight = 140
        #expect(!model.apply())
        #expect(model.error != nil)
        #expect(model.isDirty)
        #expect(reloadCount == 0)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == original)
        #expect(fixture.persistedPreference(forKey: TerminalSessionSidebarPreferences.sessionFontSizeKey) == nil)
        #expect(fixture.persistedPreference(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == nil)
        #expect(try fixture.effectiveFontSize() == 14)
    }

    @Test(arguments: ["5", "200", "nan", "inf", "not-a-number"])
    func invalidNumericDraftPreservesTheSavedConfiguration(value: String) throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        try fixture.writeOverrides("font-size = 14\n")
        let model = fixture.model()
        model.set(value, for: try setting("font-size"))
        #expect(!model.apply())
        #expect(model.error != nil)
        #expect(model.isDirty)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == "font-size = 14\n")
        #expect(try fixture.effectiveFontSize() == 14)
    }

    @Test
    func invalidWorkspaceSizePreventsTerminalWrite() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        let model = fixture.model()
        model.set("18", for: try setting("font-size"))
        model.fileBrowserWidth = FlashFileBrowserPreferences.widthRange.upperBound + 1
        #expect(!model.apply())
        #expect(model.error != nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
        #expect(fixture.persistedPreference(forKey: FlashFileBrowserPreferences.widthKey) == nil)
    }

    @Test(arguments: [47.0, 201.0, Double.nan, Double.infinity])
    func invalidSessionCardHeightPreventsAllWrites(height: Double) throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        fixture.defaults.set(92.0, forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey)
        let model = fixture.model()
        model.set("18", for: try setting("font-size"))
        model.sidebarRowHeight = height
        model.showHiddenFiles = true
        #expect(!model.apply())
        #expect(model.error != nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == 92)
        #expect(fixture.persistedPreference(forKey: FlashFileBrowserPreferences.showingHiddenFilesKey) == nil)
    }

    @Test
    func sessionCardHeightIsStagedUntilApplyAndPersistsWhenReopened() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        #expect(model.sidebarRowHeight == TerminalSessionSidebarPreferences.defaultSessionRowHeight)
        model.sidebarRowHeight = 140
        #expect(model.isDirty)
        #expect(fixture.persistedPreference(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == nil)
        #expect(model.apply())
        #expect(!model.isDirty)
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == 140)
        #expect(fixture.model().sidebarRowHeight == 140)
        #expect(reloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))

        model.sidebarRowHeight = TerminalSessionSidebarPreferences.defaultSessionRowHeight
        #expect(model.apply())
        #expect(fixture.model().sidebarRowHeight == TerminalSessionSidebarPreferences.defaultSessionRowHeight)
    }

    @Test
    func reloadCallbackRunsOnlyOnceForASuccessfulTerminalSave() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        model.set("18", for: try setting("font-size"))
        #expect(model.apply())
        #expect(reloadCount == 1)
        #expect(model.apply())
        #expect(reloadCount == 1)
        model.showHiddenFiles = true
        #expect(model.apply())
        #expect(reloadCount == 1)
        #expect(fixture.defaults.bool(forKey: FlashFileBrowserPreferences.showingHiddenFilesKey))
        #expect(!model.isDirty)
    }

    @Test
    func concurrentFileEditIsRefusedUntilExplicitDiscard() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        try fixture.writeOverrides("font-size = 14\n")
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        let fontSize = try setting("font-size")
        model.set("18", for: fontSize)
        try fixture.writeOverrides("# External edit\nfont-size = 19\n")
        #expect(!model.apply())
        #expect(model.error != nil)
        #expect(reloadCount == 0)
        #expect(model.value(for: fontSize) == "18")
        #expect(try fixture.effectiveFontSize() == 19)
        model.discard()
        #expect(model.value(for: fontSize) == "19")
        #expect(model.error == nil)
        #expect(!model.isDirty)
    }

    @Test
    func workspaceOnlyApplyPreservesPreferencesChangedByOtherWindows() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        model.sidebarFontSize = 16
        fixture.defaults.set(310.0, forKey: TerminalSessionSidebarPreferences.sidebarWidthKey)
        fixture.defaults.set(140.0, forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey)
        fixture.defaults.set(390.0, forKey: FlashFileBrowserPreferences.widthKey)
        fixture.defaults.set(true, forKey: FlashFileBrowserPreferences.showingHiddenFilesKey)
        #expect(model.apply())
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionFontSizeKey) == 16)
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sidebarWidthKey) == 310)
        #expect(fixture.defaults.double(forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey) == 140)
        #expect(fixture.defaults.double(forKey: FlashFileBrowserPreferences.widthKey) == 390)
        #expect(fixture.defaults.bool(forKey: FlashFileBrowserPreferences.showingHiddenFilesKey))
        #expect(reloadCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
    }

    @Test
    func configurationWithoutSidecarRetainsExistingValuesAndCreatesNothing() throws {
        let fixture = try Fixture(config: "font-size = 21\nright-click-action = context-menu\n")
        let config = Ghostty.Config(at: fixture.configURL.path)
        #expect(config.loaded)
        #expect(config.errors.isEmpty)
        #expect(try fixture.effectiveFontSize() == 21)
        let pointer = try #require(config.config)
        let key = "right-click-action"
        var value: UnsafePointer<CChar>?
        #expect(ghostty_config_get(pointer, &value, key, UInt(key.utf8.count)))
        #expect(String(cString: try #require(value)) == "context-menu")
        #expect(!FileManager.default.fileExists(atPath: fixture.overrideURL.path))
    }

    @Test
    func explicitValidationCandidateReplacesTheSavedOverlayForThatLoadOnly() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        try fixture.writeOverrides("font-size = 14\n")
        let candidate = fixture.root.appendingPathComponent("candidate.ghostty")
        try Data("font-size = 18\n".utf8).write(to: candidate)
        #expect(try fixture.effectiveFontSize(settingsOverride: candidate) == 18)
        #expect(try fixture.effectiveFontSize() == 14)
        #expect(try fixture.effectiveFontSize(loadSettings: false, settingsOverride: candidate) == 12)
    }

    @Test
    func everyChoiceOfferedByTheGuiIsAcceptedByTheCoreParser() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        for setting in FlashSetting.all {
            guard case .choice(let options) = setting.kind else { continue }
            for option in options {
                try fixture.writeOverrides("\(setting.key) = \(option.value)\n")
                let config = Ghostty.Config(at: fixture.configURL.path)
                #expect(config.loaded)
                #expect(config.errors.isEmpty, "Unsupported GUI option: \(setting.key) = \(option.value)")
            }
        }
    }

    @Test(arguments: [
        (["ghostty"], true),
        (["ghostty", "--config-default-files=false"], false),
        (["ghostty", "--config-default-files=true"], true),
        (["ghostty", "--config-default-files=false", "--config-default-files=true"], true),
        (["ghostty", "--config-default-files=true", "--config-default-files=false"], false),
        (["ghostty", "--config-default-files=false", "--config-default-files"], true),
        (["ghostty", "-e", "echo", "--config-default-files=false"], true),
        (["ghostty", "--config-default-files=false", "-e", "echo", "--config-default-files=true"], false),
        (["ghostty", "--", "echo", "--config-default-files=false"], false),
        (["ghostty", "--config-default-files=false", "--", "--config-default-files=true"], true),
    ])
    func guiDefaultsFollowCliOrderAndIgnoreCommandArguments(arguments: [String], expected: Bool) {
        #expect(Ghostty.Config.settingsEnabled(at: nil, arguments: arguments, environment: [:]) == expected)
    }

    @Test(arguments: [
        ("0", false), ("f", false), ("F", false), ("false", false),
        ("1", true), ("t", true), ("T", true), ("true", true), ("", true),
    ])
    func guiDefaultsAcceptTheSameBooleanSpellingsAsTheCore(value: String, expected: Bool) {
        #expect(Ghostty.Config.settingsEnabled(
            at: nil,
            arguments: ["ghostty", "--config-default-files=false", "--config-default-files=\(value)"],
            environment: [:]
        ) == expected)
    }

    @Test
    func explicitConfigurationAndIgnoredCliArgumentsKeepTheirGuiSettings() {
        let arguments = ["ghostty", "--config-default-files=false"]
        #expect(Ghostty.Config.settingsEnabled(at: "/tmp/explicit.ghostty", arguments: arguments, environment: [:]))
        #expect(Ghostty.Config.settingsEnabled(
            at: nil, arguments: arguments, environment: ["__XCODE_BUILT_PRODUCTS_DIR_PATHS": "/tmp/build"]
        ))
        #expect(Ghostty.Config.settingsEnabled(
            at: nil, arguments: arguments, environment: ["GHOSTTY_TEST_DISABLE_CLI_ARGS": "true"]
        ))
    }

    @Test
    func guiThemeUpdatesUntouchedScalarValuesAfterApplyingAndReopening() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        let themeURL = fixture.root.appendingPathComponent("custom-theme")
        try Data("background-opacity = 0.65\ncursor-style = underline\n".utf8).write(to: themeURL)
        let theme = try setting("theme")
        let opacity = try setting("background-opacity")
        let cursor = try setting("cursor-style")
        let model = fixture.model()
        let inheritedCursor = model.value(for: cursor)
        #expect(model.value(for: opacity) == "1")
        model.set(themeURL.path, for: theme)
        #expect(model.apply())
        #expect(model.value(for: opacity) == "0.65")
        #expect(model.value(for: cursor) == "underline")
        #expect(!model.isOverridden(opacity))
        #expect(!model.isOverridden(cursor))

        let reopened = fixture.model()
        #expect(reopened.value(for: opacity) == "0.65")
        #expect(reopened.value(for: cursor) == "underline")
        reopened.set("", for: theme)
        #expect(reopened.value(for: opacity) == "1")
        #expect(reopened.value(for: cursor) == inheritedCursor)
        #expect(reopened.apply())
        #expect(reopened.value(for: opacity) == "1")
        #expect(reopened.value(for: cursor) == inheritedCursor)
    }

    @Test
    func resettingACursorOverridePreviewsTheRemainingSavedAndDraftTheme() throws {
        let fixture = try Fixture(config: "font-size = 12\n")
        let savedTheme = fixture.root.appendingPathComponent("saved-theme")
        let draftTheme = fixture.root.appendingPathComponent("draft-theme")
        try Data("cursor-style = bar\n".utf8).write(to: savedTheme)
        try Data("cursor-style = block_hollow\n".utf8).write(to: draftTheme)
        let original = "theme = \(savedTheme.path)\ncursor-style = underline\n"
        try fixture.writeOverrides(original)
        var reloadCount = 0
        let model = fixture.model { reloadCount += 1 }
        let cursor = try setting("cursor-style")
        let theme = try setting("theme")
        #expect(model.value(for: cursor) == "underline")

        model.reset(cursor)
        #expect(model.value(for: cursor) == "bar")
        #expect(model.error == nil)
        #expect(!model.isOverridden(cursor))
        #expect(model.isOverridden(theme))
        #expect(reloadCount == 0)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == original)

        model.set("underline", for: cursor)
        model.set(draftTheme.path, for: theme)
        model.reset(cursor)
        #expect(model.value(for: cursor) == "block_hollow")
        #expect(model.value(for: theme) == draftTheme.path)
        #expect(model.error == nil)
        #expect(reloadCount == 0)
        #expect(try String(contentsOf: fixture.overrideURL, encoding: .utf8) == original)
        #expect(model.apply())
        #expect(reloadCount == 1)
        #expect(model.value(for: cursor) == "block_hollow")
    }

    @Test
    func fifoSidecarIsIgnoredWithoutBlockingConfigurationLoading() throws {
        let fixture = try Fixture(config: "font-size = 23\n")
        #expect(Darwin.mkfifo(fixture.overrideURL.path, 0o600) == 0)
        #expect(try fixture.effectiveFontSize() == 23)
    }

    private func setting(_ key: String) throws -> FlashSetting {
        try #require(FlashSetting.all.first { $0.key == key })
    }

    private final class Fixture {
        let root: URL
        let defaults: UserDefaults
        private let suiteName: String
        var configURL: URL { root.appendingPathComponent("config.ghostty") }
        var overrideURL: URL { FlashSettingsStore.location(configPath: configURL.path) }

        init(config: String) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            suiteName = "FlashSettingsModelTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(config.utf8).write(to: configURL)
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }

        @MainActor
        func model(reload: @escaping () -> Void = {}) -> FlashSettingsModel {
            FlashSettingsModel(configPath: configURL.path, defaults: defaults, reload: reload)
        }

        func writeOverrides(_ text: String) throws {
            try Data(text.utf8).write(to: overrideURL)
        }

        func persistedPreference(forKey key: String) -> Any? {
            // object(forKey:) also searches process-wide registration defaults,
            // which unrelated suites can register while these tests are running.
            defaults.persistentDomain(forName: suiteName)?[key]
        }

        func effectiveFontSize(loadSettings: Bool = true, settingsOverride: URL? = nil) throws -> Float {
            let config = Ghostty.Config(
                at: configURL.path, settingsOverride: settingsOverride, loadSettings: loadSettings
            )
            #expect(config.loaded)
            #expect(config.errors.isEmpty)
            let pointer = try #require(config.config)
            let key = "font-size"
            var value: Float = 0
            #expect(ghostty_config_get(pointer, &value, key, UInt(key.utf8.count)))
            return value
        }
    }
}
