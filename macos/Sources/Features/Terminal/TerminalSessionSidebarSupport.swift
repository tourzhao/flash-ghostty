import Combine
import Foundation

/// Global, user-adjustable presentation preferences for the session sidebar.
/// These are AppKit UI preferences rather than terminal configuration, so they
/// live in Ghostty's UserDefaults domain and apply to every sidebar window.
enum TerminalSessionSidebarPreferences {
    static let store = UserDefaults.ghostty

    static let sessionFontSizeKey = "SessionSidebarSessionFontSize"
    static let groupByProjectKey = "SessionSidebarGroupByProject"
    static let sessionRowHeightKey = "SessionSidebarSessionRowHeight"
    static let sidebarWidthKey = "SessionSidebarWidth"

    static let defaultSessionFontSize = 12.0
    // The bundled theme pairs 13 pt terminal text with 12 pt sidebar labels.
    static let referenceTerminalFontSize = 13.0
    static let defaultSessionRowHeight = 48.0
    static let expandedSessionRowHeight = 72.0
    static let defaultSidebarWidth = 248.0
    static let sessionFontSizeRange = 9.0...18.0
    static let sessionRowHeightRange = defaultSessionRowHeight...200.0
    static let sidebarWidthRange = 200.0...360.0
    static let fontSizeStep = 0.5
    static let rowHeightStep = 4.0

    static func sessionFontSize(_ value: Double) -> Double {
        sanitized(value, defaultValue: defaultSessionFontSize, range: sessionFontSizeRange)
    }

    /// Apply the focused terminal's point change to the stored preference.
    /// Allow zoom past the slider maximum, within the 36 pt window toolbar.
    static func displayedFontSize(base: Double, terminal: Double?) -> Double {
        let base = sessionFontSize(base)
        guard let terminal, terminal.isFinite, terminal > 0 else { return base }
        return min(24, max(sessionFontSizeRange.lowerBound, base + (terminal - referenceTerminalFontSize)))
    }

    static func displayedRowHeight(base: Double, fontSize: Double) -> Double {
        let height = sessionRowHeight(base)
        let lines = height >= expandedSessionRowHeight ? 2.0 : 1.0
        let content = ceil(fontSize * 1.25) + lines * (ceil((fontSize - 1) * 1.25) + 1)
        return max(height, content)
    }

    static func sidebarWidth(_ value: Double) -> Double {
        sanitized(value, defaultValue: defaultSidebarWidth, range: sidebarWidthRange)
    }

    static func sessionRowHeight(_ value: Double) -> Double {
        sanitized(value, defaultValue: defaultSessionRowHeight, range: sessionRowHeightRange)
    }

    static var storedSessionFontSize: Double {
        let value = (store.object(forKey: sessionFontSizeKey) as? NSNumber)?.doubleValue
            ?? defaultSessionFontSize
        return sessionFontSize(value)
    }

    static var storedSidebarWidth: Double {
        let value = (store.object(forKey: sidebarWidthKey) as? NSNumber)?.doubleValue
            ?? defaultSidebarWidth
        return sidebarWidth(value)
    }

    static func label(for value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }

    private static func sanitized(
        _ value: Double,
        defaultValue: Double,
        range: ClosedRange<Double>
    ) -> Double {
        guard value.isFinite else { return defaultValue }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// The user-defined name is independent of automatic sidebar labels.
enum TerminalSessionName {
    static let unnamed = "Blank"
    static let sidebarWindowTitle = "FLASH-Ghostty"

    static func windowTitle(isSidebar: Bool, regularTitle: String) -> String {
        isSidebar ? sidebarWindowTitle : regularTitle
    }

    static func displayName(for titleOverride: String?, fallback: @autoclosure () -> String = unnamed) -> String {
        customName(titleOverride) ?? fallback()
    }

    static func customName(_ titleOverride: String?) -> String? {
        guard let title = titleOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }
}

/// Derive labels from the same bounded metadata used for search. Never read
/// terminal contents or a project directory while rendering the sidebar.
struct TerminalSessionSidebarLabel: Equatable {
    let name: String?
    let tool: TerminalSessionTool
    let instruction: String?
    let directory: URL?

    var toolName: String {
        switch tool {
        case .terminal: return "Terminal"
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        }
    }

    var title: String {
        title(projectTitles: [:])
    }

    func title(projectTitles: [String: String]) -> String {
        if let custom = TerminalSessionName.customName(name) { return custom }
        guard let directory, !directory.lastPathComponent.isEmpty else {
            return tool == .terminal ? TerminalSessionName.unnamed : toolName
        }
        return projectTitles[directory.path] ?? directory.lastPathComponent
    }

    /// A manual name opts out of automatic naming and collision resolution.
    var projectPath: String? {
        TerminalSessionName.customName(name) == nil ? directory?.path : nil
    }

    // Folder headers already provide the project context. Keep ordinary
    // shell titles stable instead of promoting commands to session names.
    var taskTitle: String? {
        if let custom = TerminalSessionName.customName(name) { return custom }
        return tool == .terminal ? nil : TerminalSessionName.customName(instruction)
    }

    func groupedTitle(tab: Int, project: String?) -> String {
        if let taskTitle { return taskTitle }
        if let project, let path, path.hasPrefix(project + "/") {
            return String(path.dropFirst(project.count + 1))
        }
        return "\(toolName) · \(tab)"
    }

    func secondaryText(below title: String, grouped: Bool) -> String? {
        if let task = TerminalSessionName.customName(instruction), task != title { return task }
        // The icon and project heading already identify a shell at the root.
        // A tool name adds context only when the task replaced the tab name.
        if grouped { return taskTitle == nil || title == toolName ? nil : toolName }
        return path == title ? nil : path
    }

    /// Only expand matching folder names from different locations. Tabs in
    /// the same project share a title and keep their individual task subtitles.
    /// Use the full workspace, so typing in Search never changes these names.
    static func projectTitles(for labels: [Self]) -> [String: String] {
        guard labels.count > 1 else { return [:] }
        return projectTitles(paths: Set(labels.compactMap(\.projectPath)))
    }

    static func projectTitles(paths: Set<String>) -> [String: String] {
        guard paths.count > 1 else { return [:] }
        var titles: [String: String] = [:]
        var collisions = Dictionary(grouping: paths) { ($0 as NSString).lastPathComponent }
            .values.filter { $0.count > 1 }
        var depth = 2
        while !collisions.isEmpty {
            var next: [[String]] = []
            for group in collisions {
                let byTitle = Dictionary(grouping: group) { path in
                    path.split(separator: "/", omittingEmptySubsequences: false)
                        .suffix(depth).joined(separator: "/")
                }
                for (title, matches) in byTitle {
                    if matches.count == 1 {
                        titles[matches[0]] = title
                    } else {
                        next.append(matches)
                    }
                }
            }
            collisions = next
            depth += 1
        }
        return titles
    }

    var path: String? {
        SessionWorkingDirectory.displayPath(for: directory)
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query) ||
            toolName.localizedCaseInsensitiveContains(query) ||
            instruction?.localizedCaseInsensitiveContains(query) == true ||
            path?.localizedCaseInsensitiveContains(query) == true
    }
}

enum SessionActivityTime {
    static func label(since activity: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(activity)
        if elapsed < 60 { return "now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60))m" }
        if elapsed < 86400 { return "\(Int(elapsed / 3600))h" }
        return "\(Int(elapsed / 86400))d"
    }
}

/// Sidebar-only projection. The positions refer to native tabs, whose order
/// still drives shortcuts, restoration and close-to-the-right.
struct TerminalSessionSidebarLayout {
    struct Project: Equatable {
        let path: String?
        let title: String
        let count: Int
    }

    enum Item: Equatable {
        case project(Project)
        case session(Int)
    }

    let items: [Item]
    let projectTitles: [String: String]
    let projectPaths: [String?]
    let firstSession: Int?
    private(set) var collapsedMembers: [String: [Int]] = [:]

    init(
        labels: [TerminalSessionSidebarLabel],
        visible: [Int],
        grouped: Bool,
        roots: [String: String] = [:],
        projects: SessionProjectPreferences = .init(),
        searching: Bool = false
    ) {
        guard grouped else {
            items = visible.map(Item.session)
            projectTitles = TerminalSessionSidebarLabel.projectTitles(for: labels)
            projectPaths = []
            firstSession = visible.first
            return
        }

        // Establish project order and resolve duplicate names before filtering.
        // Renamed sessions still participate and move on directory changes.
        let paths = labels.map { $0.path.map { roots[$0] ?? $0 } }
        projectPaths = paths
        var seen = Set<String?>()
        let order = (projects.pinned.map(Optional.some) + paths).filter { seen.insert($0).inserted }
        let titles = TerminalSessionSidebarLabel.projectTitles(paths: Set(order.compactMap { $0 }))
        let groups = Dictionary(grouping: visible) { paths[$0] }
        var rows: [Item] = []
        var first: Int?
        for path in order {
            let members = groups[path] ?? []
            guard !members.isEmpty || (!searching && path.map(projects.pinned.contains) == true) else { continue }
            let title = path.map { titles[$0] ?? ($0 as NSString).lastPathComponent } ?? "Sessions"
            rows.append(.project(Project(path: path, title: title, count: members.count)))
            if !searching, let path, projects.collapsed.contains(path) {
                collapsedMembers[path] = members
                continue
            }
            if first == nil { first = members.first }
            rows.append(contentsOf: members.map(Item.session))
        }
        items = rows
        projectTitles = titles
        firstSession = first
    }
}

/// The live sidebar owns these subscriptions. Keep at most one match per
/// controller, keyed by its object identity so restored tabs can reuse a
/// session ID without inheriting an old controller's observations.
@MainActor
final class TerminalSessionSidebarSearch: ObservableObject {
    private struct Match {
        let query: String
        let label: TerminalSessionSidebarLabel
        let grouped: Bool
        let visible: Bool
    }

    @Published private var membershipRevision: UInt = 0
    private var cache: [ObjectIdentifier: Match] = [:]
    private var observations: [ObjectIdentifier: AnyCancellable] = [:]

    func matches(
        _ id: ObjectIdentifier, query: String, label: TerminalSessionSidebarLabel, grouped: Bool = false
    ) -> Bool {
        if let cached = cache[id], cached.query == query, cached.label == label, cached.grouped == grouped {
            return cached.visible
        }
        let visible = label.matches(query)
        cache[id] = Match(query: query, label: label, grouped: grouped, visible: visible)
        return visible
    }

    func observe<P: Publisher>(_ id: ObjectIdentifier, updates: () -> P)
        where P.Output == TerminalSessionSidebarLabel, P.Failure == Never {
        guard observations[id] == nil else { return }
        observations[id] = updates().sink { [weak self] label in
            guard let self, let cached = self.cache[id], cached.label != label else { return }
            // Combine delivers the incoming values before @Published storage
            // changes. Use those values directly. Rows refresh their own text.
            let visible = self.matches(id, query: cached.query, label: label, grouped: cached.grouped)
            let moved = cached.grouped ? cached.label.path != label.path : cached.label.projectPath != label.projectPath
            if visible != cached.visible || moved {
                self.membershipRevision &+= 1
            }
        }
    }

    func retainSources(_ sources: [ObjectIdentifier]) {
        let live = Set(sources)
        observations = observations.filter { live.contains($0.key) }
        cache = cache.filter { live.contains($0.key) }
    }

    func stopObserving() {
        observations.removeAll()
    }
}

/// Presentation only: unread and input state come from the shared attention
/// tracker, not from the sidebar's latest metadata status.
enum TerminalSessionAttentionPresentation: Equatable {
    case unreadCompletion
    case needsInput

    init?(summary: SessionAttentionSummary) {
        if summary.needsInput {
            self = .needsInput
        } else if summary.hasUnreadCompletion {
            self = .unreadCompletion
        } else {
            return nil
        }
    }

    var label: String {
        switch self {
        case .unreadCompletion: return "Unread"
        case .needsInput: return "Needs input"
        }
    }

    var systemImage: String {
        switch self {
        case .unreadCompletion: return "circle.fill"
        case .needsInput: return "exclamationmark.circle.fill"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .unreadCompletion:
            return "Unread completed result. View the completed pane to clear this reminder."
        case .needsInput:
            return "Needs input. Viewing this session does not clear this reminder."
        }
    }
}

enum SessionWorkingDirectory {
    static func displayPath(for url: URL?) -> String? {
        guard let url else { return nil }

        let path = url.standardizedFileURL.path
        guard !path.isEmpty else { return nil }
        return path
    }
}
