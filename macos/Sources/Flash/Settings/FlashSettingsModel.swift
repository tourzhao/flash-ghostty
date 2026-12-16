import AppKit
import GhosttyKit
import SwiftUI

/// A small, static sample of terminal colors. The preview never executes a shell
/// or opens a user-entered path while the user is typing.
struct FlashThemeSample {
    let background: Color
    let foreground: Color
    let prompt: Color
    let directory: Color

    init?(config: Ghostty.Config) {
        guard let pointer = config.config else { return nil }
        var foreground = ghostty_config_color_s()
        var palette = ghostty_config_palette_s()
        guard ghostty_config_get(pointer, &foreground, "foreground", 10),
              ghostty_config_get(pointer, &palette, "palette", 7) else { return nil }
        background = config.backgroundColor
        self.foreground = Color(nsColor: NSColor(ghostty: foreground))
        prompt = Color(nsColor: NSColor(ghostty: palette.colors.2))
        directory = Color(nsColor: NSColor(ghostty: palette.colors.4))
    }
}

@MainActor
final class FlashSettingsModel: ObservableObject {
    @Published private(set) var overrides: [String: String] = [:]
    @Published var sidebarFontSize = TerminalSessionSidebarPreferences.defaultSessionFontSize
    @Published var sidebarRowHeight = TerminalSessionSidebarPreferences.defaultSessionRowHeight
    @Published var sidebarWidth = TerminalSessionSidebarPreferences.defaultSidebarWidth
    @Published var fileBrowserWidth = FlashFileBrowserPreferences.defaultWidth
    @Published var showHiddenFiles = false
    @Published var error: String?
    @Published private(set) var status: String?
    @Published private(set) var didLoad = false

    let fontNames: [String]
    let themeNames: [String]
    @Published var colorScheme: ColorScheme = NSApplication.shared.effectiveAppearance.isDark ? .dark : .light
    @Published private var applied: [ColorScheme: EffectiveSettings] = [:]
    @Published private var preview: [ColorScheme: EffectiveSettings] = [:]
    private var previewTheme: String?
    private var bundledSample: FlashThemeSample?
    private let configPath: String?
    private let store: FlashSettingsStore
    private let defaults: UserDefaults
    private let reload: () -> Void
    private let openConfiguration: () -> Void
    private var snapshot: FlashSettingsStore.Snapshot?
    private var initialWorkspace: Workspace = .init()

    private struct EffectiveSettings {
        let values: [String: String]
        let sample: FlashThemeSample?
    }

    private struct Workspace: Equatable {
        var fontSize = TerminalSessionSidebarPreferences.defaultSessionFontSize
        var rowHeight = TerminalSessionSidebarPreferences.defaultSessionRowHeight
        var sidebarWidth = TerminalSessionSidebarPreferences.defaultSidebarWidth
        var browserWidth = FlashFileBrowserPreferences.defaultWidth
        var hidden = false
    }

    convenience init(app: Ghostty.App) {
        self.init(
            configPath: app.configPath,
            reload: { [weak app] in app?.reloadConfig() },
            openConfiguration: { [weak app] in app?.openConfigFile() }
        )
    }

    init(
        configPath: String?,
        defaults: UserDefaults = .ghostty,
        reload: @escaping () -> Void = {},
        openConfiguration: @escaping () -> Void = {}
    ) {
        self.configPath = configPath
        self.defaults = defaults
        self.reload = reload
        self.openConfiguration = openConfiguration
        store = FlashSettingsStore(fileURL: FlashSettingsStore.location(configPath: configPath), allowedKeys: FlashSetting.keys)
        fontNames = NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let themeDirectory = Bundle.main.resourceURL?.appendingPathComponent("ghostty/themes", isDirectory: true)
        themeNames = themeDirectory.flatMap {
            try? FileManager.default.contentsOfDirectory(atPath: $0.path)
        }?.filter { !$0.hasPrefix(".") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending } ?? []
        discard()
    }

    var isDirty: Bool {
        overrides != (snapshot?.values ?? [:]) || workspace != initialWorkspace
    }

    private var workspace: Workspace {
        Workspace(
            fontSize: sidebarFontSize,
            rowHeight: sidebarRowHeight,
            sidebarWidth: sidebarWidth,
            browserWidth: fileBrowserWidth,
            hidden: showHiddenFiles
        )
    }

    func value(for setting: FlashSetting) -> String {
        value(forKey: setting.key)
    }

    func value(forKey key: String) -> String {
        overrides[key] ?? preview[colorScheme]?.values[key] ?? ""
    }

    func isOverridden(_ setting: FlashSetting) -> Bool { overrides[setting.key] != nil }

    var themeSample: FlashThemeSample? {
        if overrides["theme"] == previewTheme { return preview[colorScheme]?.sample }
        if overrides["theme"] == snapshot?.values["theme"] { return applied[colorScheme]?.sample }
        return bundledSample
    }

    /// Preview only trusted bundled themes. Saved colors include any overrides
    /// in the user's configuration and are refreshed after applying changes.
    func sample(for name: String) -> FlashThemeSample? {
        if name == (snapshot?.values["theme"] ?? "") { return applied[colorScheme]?.sample }
        guard themeNames.contains(name),
              let file = Bundle.main.resourceURL?.appendingPathComponent("ghostty/themes/\(name)"),
              let pointer = ghostty_config_new() else { return nil }
        let config = Ghostty.Config(config: pointer)
        ghostty_config_load_file(pointer, file.path)
        return FlashThemeSample(config: config)
    }

    func set(_ value: String, for setting: FlashSetting) {
        if case .text = setting.kind, value.isEmpty {
            reset(setting)
            return
        }
        overrides[setting.key] = value
        error = nil
        status = nil
        guard setting.key == "theme" else { return }
        if let snapshot, value == snapshot.values["theme"], value != previewTheme {
            // A reset may have resolved inherited fields against a different
            // draft theme. Reuse saved values unless an override was removed.
            if snapshot.values.keys.allSatisfy({ overrides[$0] != nil }) {
                preview = applied
                previewTheme = value
            } else {
                refreshPreview()
            }
        } else {
            bundledSample = sample(for: value)
        }
    }

    func reset(_ setting: FlashSetting) {
        overrides.removeValue(forKey: setting.key)
        error = nil
        status = nil
        refreshPreview()
    }

    private func refreshPreview() {
        guard let snapshot else { return }
        do {
            preview = try store.withCandidate(values: overrides, expected: snapshot) { candidate in
                try readSettings(candidate: candidate)
            }
            previewTheme = overrides["theme"]
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Reload is also the explicit resolution for a concurrently edited file.
    func discard() {
        do {
            guard Ghostty.Config.settingsEnabled(at: configPath) else {
                throw SettingsError("GUI settings are disabled for this launch. Start without --config-default-files=false to edit them.")
            }
            let newSnapshot = try store.read()
            let effective = try readSettings()
            snapshot = newSnapshot
            overrides = newSnapshot.values
            updateSavedSettings(effective)
            sidebarFontSize = TerminalSessionSidebarPreferences.sessionFontSize(
                number(for: TerminalSessionSidebarPreferences.sessionFontSizeKey,
                       fallback: TerminalSessionSidebarPreferences.defaultSessionFontSize)
            )
            sidebarRowHeight = TerminalSessionSidebarPreferences.sessionRowHeight(
                number(for: TerminalSessionSidebarPreferences.sessionRowHeightKey,
                       fallback: TerminalSessionSidebarPreferences.defaultSessionRowHeight)
            )
            sidebarWidth = TerminalSessionSidebarPreferences.sidebarWidth(
                number(for: TerminalSessionSidebarPreferences.sidebarWidthKey,
                       fallback: TerminalSessionSidebarPreferences.defaultSidebarWidth)
            )
            fileBrowserWidth = FlashFileBrowserPreferences.width(
                number(for: FlashFileBrowserPreferences.widthKey, fallback: FlashFileBrowserPreferences.defaultWidth)
            )
            showHiddenFiles = defaults.bool(forKey: FlashFileBrowserPreferences.showingHiddenFilesKey)
            initialWorkspace = workspace
            didLoad = true
            error = nil
            status = nil
        } catch {
            didLoad = false
            self.error = error.localizedDescription
        }
    }

    @discardableResult
    func apply() -> Bool {
        guard didLoad, let snapshot else { return false }
        guard isDirty else { return true }
        do {
            try validateDraft()
            let changedTerminalSettings = overrides != snapshot.values
            if changedTerminalSettings {
                var validated: [ColorScheme: EffectiveSettings] = [:]
                self.snapshot = try store.save(values: overrides, expected: snapshot) { candidate in
                    validated = try readSettings(candidate: candidate)
                }
                updateSavedSettings(validated)
            }
            // Write only changed UI preferences. Other windows may have resized
            // a sidebar or changed hidden-file visibility while Settings was open.
            saveWorkspace()
            initialWorkspace = workspace
            if changedTerminalSettings { reload() }
            status = changedTerminalSettings
                ? "Settings applied. Window layout changes take effect in new windows."
                : "Workspace settings applied."
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func openConfigurationFile() { openConfiguration() }

    func openOverridesFile() {
        guard FileManager.default.fileExists(atPath: store.fileURL.path) else {
            error = "The settings file will be created when you apply your first terminal setting."
            return
        }
        let workspace = NSWorkspace.shared
        guard let editor = workspace.defaultApplicationURL(forExtension: "ghostty") ?? workspace.defaultTextEditor else {
            error = "Choose a default text editor in macOS to open configuration files."
            return
        }
        workspace.open([store.fileURL], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    private func number(for key: String, fallback: Double) -> Double {
        (defaults.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
    }

    private func updateSavedSettings(_ effective: [ColorScheme: EffectiveSettings]) {
        applied = effective
        preview = effective
        previewTheme = overrides["theme"]
        bundledSample = nil
    }

    /// Capture both appearances from the same inputs before committing a draft.
    /// Existing invalid files remain editable. Appearance switches can then
    /// update the preview without reading paths entered in the text field.
    private func readSettings(candidate: URL? = nil) throws -> [ColorScheme: EffectiveSettings] {
        let config = Ghostty.Config(at: configPath, settingsOverride: candidate)
        guard let pointer = config.config else { throw SettingsError("The terminal configuration could not be loaded.") }
        var result: [ColorScheme: EffectiveSettings] = [:]
        for scheme in [ColorScheme.light, .dark] {
            let target = scheme == .light ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK
            guard ghostty_config_set_color_scheme(pointer, target) else {
                throw SettingsError("The terminal color scheme could not be loaded.")
            }
            if candidate != nil, !config.errors.isEmpty {
                let name = scheme == .light ? "Light" : "Dark"
                throw SettingsError("\(name) appearance has invalid settings. " + config.errors.joined(separator: "\n"))
            }
            result[scheme] = EffectiveSettings(values: Self.readValues(from: config), sample: FlashThemeSample(config: config))
        }
        return result
    }

    private func validateDraft() throws {
        for setting in FlashSetting.all {
            guard let value = overrides[setting.key], value != snapshot?.values[setting.key] else { continue }
            if case .number(let range, _, _) = setting.kind {
                guard let number = Double(value), number.isFinite, range.contains(number) else {
                    throw SettingsError("\(setting.title) must be a number between \(range.lowerBound) and \(range.upperBound).")
                }
            }
        }
        guard sidebarFontSize.isFinite, TerminalSessionSidebarPreferences.sessionFontSizeRange.contains(sidebarFontSize),
              sidebarRowHeight.isFinite, TerminalSessionSidebarPreferences.sessionRowHeightRange.contains(sidebarRowHeight),
              sidebarWidth.isFinite, TerminalSessionSidebarPreferences.sidebarWidthRange.contains(sidebarWidth),
              fileBrowserWidth.isFinite, FlashFileBrowserPreferences.widthRange.contains(fileBrowserWidth) else {
            throw SettingsError("Choose a workspace size within the displayed range.")
        }
    }

    private func saveWorkspace() {
        if sidebarFontSize != initialWorkspace.fontSize {
            defaults.set(sidebarFontSize, forKey: TerminalSessionSidebarPreferences.sessionFontSizeKey)
        }
        if sidebarRowHeight != initialWorkspace.rowHeight {
            defaults.set(sidebarRowHeight, forKey: TerminalSessionSidebarPreferences.sessionRowHeightKey)
        }
        if sidebarWidth != initialWorkspace.sidebarWidth {
            defaults.set(sidebarWidth, forKey: TerminalSessionSidebarPreferences.sidebarWidthKey)
        }
        if fileBrowserWidth != initialWorkspace.browserWidth {
            defaults.set(fileBrowserWidth, forKey: FlashFileBrowserPreferences.widthKey)
        }
        if showHiddenFiles != initialWorkspace.hidden {
            defaults.set(showHiddenFiles, forKey: FlashFileBrowserPreferences.showingHiddenFilesKey)
        }
    }

    private static func readValues(from config: Ghostty.Config) -> [String: String] {
        guard let pointer = config.config else { return [:] }
        var values: [String: String] = [:]
        for setting in FlashSetting.all {
            let key = setting.key
            switch key {
            case "font-family", "theme":
                // These aggregate types have no C getter. Empty means inherit;
                // never invent a font or flatten a light/dark theme selection.
                values[key] = ""
            case "font-size":
                var value: Float = 13
                _ = ghostty_config_get(pointer, &value, key, UInt(key.utf8.count))
                values[key] = String(format: "%g", value)
            case "background-opacity":
                values[key] = String(format: "%g", config.backgroundOpacity)
            case "minimum-contrast", "unfocused-split-opacity":
                var value: Double = 1
                _ = ghostty_config_get(pointer, &value, key, UInt(key.utf8.count))
                values[key] = String(format: "%g", value)
            case "background-blur":
                var value: Int16 = 0
                _ = ghostty_config_get(pointer, &value, key, UInt(key.utf8.count))
                switch value {
                case -2: values[key] = "macos-glass-clear"
                case -1: values[key] = "macos-glass-regular"
                case 0: values[key] = "false"
                case 20: values[key] = "true"
                default: values[key] = String(value)
                }
            default:
                if case .toggle = setting.kind {
                    var value = key == "cursor-style-blink"
                    _ = ghostty_config_get(pointer, &value, key, UInt(key.utf8.count))
                    values[key] = value ? "true" : "false"
                } else {
                    var value: UnsafePointer<CChar>?
                    if ghostty_config_get(pointer, &value, key, UInt(key.utf8.count)), let value {
                        values[key] = String(cString: value)
                    }
                }
            }
        }
        return values
    }

    private struct SettingsError: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
}
