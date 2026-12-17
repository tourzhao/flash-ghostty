import Foundation

enum FlashSettingsSection: String, CaseIterable, Identifiable {
    case appearance, terminal, windows, workspace

    var id: String { rawValue }
    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .terminal: return "Terminal"
        case .windows: return "Windows"
        case .workspace: return "Workspace"
        }
    }
    var subtitle: String {
        switch self {
        case .appearance: return "Choose the theme, text, cursor, and pane appearance."
        case .terminal: return "Customize shell prompts, mouse, and clipboard."
        case .windows: return "Choose a window layout and how sessions reopen."
        case .workspace: return "Adjust FLASH's session sidebar and directory browser."
        }
    }
}

struct FlashSetting: Identifiable {
    struct Option {
        let value: String
        let title: String
    }

    enum Kind {
        case text(placeholder: String)
        case choice([Option])
        case number(range: ClosedRange<Double>, step: Double, unit: String)
        case toggle
    }

    enum Group: String, CaseIterable, Identifiable {
        case themes = "Themes"
        case window = "Window"
        case text = "Text"
        case cursor = "Cursor"
        case panes = "Panes"
        case shell = "Shell"
        case mouse = "Mouse & Clipboard"
        case layout = "Layout"
        case sessions = "Sessions"

        var id: String { rawValue }
        var section: FlashSettingsSection {
            switch self {
            case .themes, .window, .text, .cursor, .panes: return .appearance
            case .shell, .mouse: return .terminal
            case .layout, .sessions: return .windows
            }
        }

    }

    let key: String
    let title: String
    let help: String
    let group: Group
    var section: FlashSettingsSection { group.section }
    let kind: Kind
    var id: String { key }

    static let all: [Self] = [
        .init(key: "window-theme", title: "Interface theme",
              help: "Sync with macOS or choose Light or Dark.",
              group: .themes, kind: .choice(options([
                ("system", "Follow system"), ("light", "Light"), ("dark", "Dark"),
              ]))),
        .init(key: "font-family", title: "Font family",
              help: "Leave blank to use your configured fonts.",
              group: .text, kind: .text(placeholder: "From configuration")),
        .init(key: "font-size", title: "Font size", help: "The default terminal text size, in points.",
              group: .text, kind: .number(range: 6...144, step: 0.5, unit: "pt")),
        .init(key: "font-thicken", title: "Thicken font strokes",
              help: "Render terminal text with heavier strokes on macOS.", group: .text, kind: .toggle),
        .init(key: "minimum-contrast", title: "Minimum contrast",
              help: "Increase text contrast for readability. Use 1 to keep the original colors.",
              group: .text, kind: .number(range: 1...21, step: 0.5, unit: "")),
        .init(key: "unfocused-split-opacity", title: "Inactive pane opacity",
              help: "Dim inactive split panes to highlight the active pane. Use 1 for no dimming.",
              group: .panes, kind: .number(range: 0.15...1, step: 0.05, unit: "")),
        .init(key: "theme", title: "Terminal color theme",
              help: "Choose a theme or enter a name or path. Leave blank to use your configuration.",
              group: .themes, kind: .text(placeholder: "From configuration")),
        .init(key: "background-opacity", title: "Background opacity",
              help: "Lower values reveal the desktop. You may need to reopen opaque windows.",
              group: .window, kind: .number(range: 0.1...1, step: 0.05, unit: "")),
        .init(key: "background-blur", title: "Background material",
              help: "Requires transparency. Glass requires macOS 26 or later.",
              group: .window, kind: .choice(options([
                ("false", "None"), ("true", "Blur"),
                ("macos-glass-regular", "Glass"), ("macos-glass-clear", "Clear glass"),
              ]))),
        .init(key: "macos-context-prompt", title: "Two-line prompt",
              help: "Show the directory and last failure above the input in new sessions using the default macOS zsh prompt. Custom prompts are preserved.",
              group: .shell, kind: .toggle),
        .init(key: "macos-prompt-at-bottom", title: "Start at the bottom",
              help: "Begin the two-line prompt near the bottom in new zsh sessions. Turn off to start at the top.",
              group: .shell, kind: .toggle),
        .init(key: "macos-command-dividers", title: "Command dividers",
              help: "Draw a thin line between commands. Requires shell integration.",
              group: .shell, kind: .toggle),
        .init(key: "cursor-style", title: "Cursor shape",
              help: "Shell integration and terminal applications can request their own cursor shape.",
              group: .cursor, kind: .choice(options([
                ("block", "Block"), ("bar", "Bar"), ("underline", "Underline"), ("block_hollow", "Hollow block"),
              ]))),
        .init(key: "cursor-style-blink", title: "Blink cursor",
              help: "Terminal applications can override the cursor's blinking behavior.",
              group: .cursor, kind: .toggle),
        .init(key: "copy-on-select", title: "Copy selected text",
              help: "Automatically copy terminal selections to the system clipboard.",
              group: .mouse, kind: .choice(options([
                ("none", "Only when I copy"), ("clipboard", "Automatically"),
              ]))),
        .init(key: "right-click-action", title: "Terminal right-click",
              help: "Applies inside terminals. The file browser keeps its normal context menu.",
              group: .mouse, kind: .choice(options([
                ("copy", "Copy selection"), ("context-menu", "Show menu"), ("paste", "Paste"),
                ("copy-or-paste", "Copy selection, otherwise paste"), ("ignore", "Do nothing"),
              ]))),
        .init(key: "clipboard-paste-protection", title: "Warn about unsafe pastes",
              help: "Ask before pasting content that may execute commands.", group: .mouse, kind: .toggle),
        .init(key: "mouse-hide-while-typing", title: "Hide pointer while typing",
              help: "The pointer reappears when you move the mouse.", group: .mouse, kind: .toggle),
        .init(key: "macos-titlebar-style", title: "Window layout",
              help: "Session sidebar includes FLASH's file browser. Changes apply to newly opened windows.",
              group: .layout, kind: .choice(options([
                ("sidebar", "Session sidebar"), ("native", "Native title bar"),
                ("transparent", "Transparent title bar"), ("tabs", "Compact tabs"), ("hidden", "Hidden title bar"),
              ]))),
        .init(key: "window-save-state", title: "Restore sessions",
              help: "Restore windows and their session layout when FLASH-Ghostty next starts.",
              group: .sessions, kind: .choice(options([
                ("always", "Always"), ("default", "Follow macOS"), ("never", "Never"),
              ]))),
        .init(key: "confirm-close-surface", title: "Confirm before closing",
              help: "Protect running commands when closing a terminal.",
              group: .sessions, kind: .choice(options([
                ("true", "When a command is running"), ("always", "Always"), ("false", "Never"),
              ]))),
        .init(key: "quit-after-last-window-closed", title: "Quit after the last terminal closes",
              help: "Otherwise, keep FLASH-Ghostty available in the Dock.", group: .sessions, kind: .toggle),
    ]

    static var keys: Set<String> { Set(all.map(\.key)) }

    static func toggleIsOn(_ value: String) -> Bool {
        // Keep the original spelling on disk unless this switch is edited.
        ["1", "t", "T", "true"].contains(value)
    }

    private static func options(_ values: [(String, String)]) -> [Option] {
        values.map { Option(value: $0.0, title: $0.1) }
    }
}

/// FLASH workspace preferences use UserDefaults and never enter the terminal override file.
enum FlashWorkspaceSetting: String, CaseIterable, Identifiable {
    case fontSize = "sidebar-font-size"
    case cardHeight = "sidebar-row-height"
    case sidebarWidth = "sidebar-width"
    case browserWidth = "file-browser-width"
    case hiddenFiles = "show-hidden-files"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .fontSize: return "Sidebar base text size"
        case .cardHeight: return "Session card height"
        case .sidebarWidth: return "Sidebar width"
        case .browserWidth: return "Browser width"
        case .hiddenFiles: return "Show hidden files"
        }
    }
    var help: String? {
        switch self {
        case .fontSize: return "Both sidebars use this size at 13 pt terminal text and follow the focused pane’s zoom."
        case .cardHeight: return "Taller cards show more of each session’s last instruction. Applies to all sessions."
        case .hiddenFiles: return "Include files and folders whose names begin with a dot."
        default: return nil
        }
    }
    var isSidebar: Bool {
        switch self {
        case .fontSize, .cardHeight, .sidebarWidth: return true
        case .browserWidth, .hiddenFiles: return false
        }
    }
}

/// Search across the same metadata used for rendering. Never include user-entered values.
struct FlashSettingsFilter {
    let settings: [FlashSetting]
    let workspace: [FlashWorkspaceSetting]
    let isSearching: Bool

    init(query: String) {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        isSearching = !terms.isEmpty
        guard isSearching else {
            settings = FlashSetting.all
            workspace = FlashWorkspaceSetting.allCases
            return
        }
        func matches(_ text: String) -> Bool {
            terms.allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
        settings = FlashSetting.all.filter { setting in
            let label = [setting.section.title, setting.group.rawValue, setting.title, setting.key].joined(separator: " ")
            if matches(label + " " + setting.help) { return true }
            if case .choice(let options) = setting.kind {
                return options.contains { matches(label + " " + $0.title + " " + $0.value) }
            }
            return false
        }
        workspace = FlashWorkspaceSetting.allCases.filter { setting in
            let group = setting.isSidebar ? "Session Sidebar" : "File Browser"
            return matches(["Workspace", group, setting.title, setting.id, setting.help ?? ""].joined(separator: " "))
        }
    }

    var sections: [FlashSettingsSection] { FlashSettingsSection.allCases.filter { count(in: $0) > 0 } }

    func count(in section: FlashSettingsSection) -> Int {
        section == .workspace ? workspace.count : settings.filter { $0.section == section }.count
    }
}
