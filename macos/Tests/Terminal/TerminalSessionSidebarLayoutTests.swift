import Combine
import Foundation
import Testing
@testable import Ghostty

struct TerminalSessionSidebarLayoutTests {
    @Test @MainActor func newWorkspaceMakesRoomForBothSidebarsWithoutChangingTheMinimum() {
        typealias Root = TerminalSessionRootView
        let initial = Root.initialWorkspaceWidth(
            windowWidth: 800, screenWidth: 2200, sidebarVisible: true, filesVisible: true
        )
        #expect(initial - Root.sidebarChromeWidth(isVisible: true) - Root.fileBrowserChromeWidth(isVisible: true) == 720)
        #expect(Root.initialWorkspaceWidth(
            windowWidth: 800, screenWidth: 1000, sidebarVisible: true, filesVisible: true
        ) == 940)
        #expect(Root.initialWorkspaceWidth(
            windowWidth: 800, screenWidth: 2200, sidebarVisible: false, filesVisible: false
        ) == 800)
    }

    private typealias Layout = TerminalSessionSidebarLayout
    private typealias Label = TerminalSessionSidebarLabel

    private func label(
        _ path: String?, name: String? = nil, instruction: String? = nil, tool: TerminalSessionTool = .claudeCode
    ) -> Label {
        Label(
            name: name,
            tool: tool,
            instruction: instruction,
            directory: path.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
    }

    @Test func interleavedTabsKeepNativeIndicesAndResolveFolderCollisions() {
        let labels = [
            label("/a/app", name: "Review"), label("/b/app"), label("/a/app"), label(nil), label("/b/app")
        ]
        let layout = Layout(labels: labels, visible: Array(labels.indices), grouped: true)
        #expect(layout.items == [
            .project(.init(path: "/a/app", title: "a/app", count: 2)), .session(0), .session(2),
            .project(.init(path: "/b/app", title: "b/app", count: 2)), .session(1), .session(4),
            .project(.init(path: nil, title: "Sessions", count: 1)), .session(3),
        ])
        #expect(layout.firstSession == 0)
    }

    @Test func filteringPreservesProjectOrderAndEnterSelectsFirstDisplayedMatch() {
        let labels = [label("/a/lib/api"), label("/other"), label("/a/lib/api"), label("/b/lib/api", name: "Build")]
        let filtered = Layout(labels: labels, visible: [1, 2], grouped: true)
        #expect(filtered.items == [
            .project(.init(path: "/a/lib/api", title: "a/lib/api", count: 1)), .session(2),
            .project(.init(path: "/other", title: "other", count: 1)), .session(1),
        ])
        #expect(filtered.firstSession == 2)
        let flat = Layout(labels: labels, visible: [1, 2], grouped: false)
        #expect(flat.items == [.session(1), .session(2)])
        #expect(flat.projectTitles.isEmpty)
        #expect(flat.firstSession == 1)
        let empty = Layout(labels: labels, visible: [], grouped: true)
        #expect(empty.items.isEmpty)
        #expect(empty.firstSession == nil)
    }

    @Test func taskTitlesPreferExplicitNamesAndKeepShellCommandsOutOfTitles() {
        #expect(label("/app", name: "  Review  ", instruction: "Check tests").taskTitle == "Review")
        #expect(label("/app", instruction: "Fix tests").taskTitle == "Fix tests")
        #expect(label("/app", instruction: "检查日志", tool: .codex).taskTitle == "检查日志")
        #expect(label("/app", instruction: "   ").taskTitle == nil)
        #expect(label("/app", instruction: "cd /app", tool: .terminal).taskTitle == nil)
    }

    @Test func secondaryTextAvoidsRepeatingManualTitlesAndTasks() {
        let task = label("/app", instruction: "  Fix tests  ")
        #expect(task.secondaryText(below: "Fix tests", grouped: true) == "Claude Code")
        #expect(task.secondaryText(below: "app", grouped: false) == "Fix tests")
        let manual = label("/app", name: "Review", instruction: "Review")
        #expect(manual.secondaryText(below: "Review", grouped: false) == "/app")
        #expect(label("/app").secondaryText(below: "Claude Code · 1", grouped: true) == nil)
    }

    @Test func gitWorktreesGroupNestedSessionsWithoutChangingNativeOrder() {
        let labels = [
            label("/repo/Sources", name: "Review"), label("/plain"),
            label("/repo/Tests"), label("/linked/Tests")
        ]
        let roots = ["/repo/Sources": "/repo", "/repo/Tests": "/repo", "/linked/Tests": "/linked"]
        let layout = Layout(labels: labels, visible: Array(labels.indices), grouped: true, roots: roots)
        #expect(layout.items == [
            .project(.init(path: "/repo", title: "repo", count: 2)), .session(0), .session(2),
            .project(.init(path: "/plain", title: "plain", count: 1)), .session(1),
            .project(.init(path: "/linked", title: "linked", count: 1)), .session(3),
        ])
        #expect(labels[0].groupedTitle(tab: 1, project: "/repo") == "Review")
        #expect(labels[2].groupedTitle(tab: 3, project: "/repo") == "Tests")
        #expect(labels[1].groupedTitle(tab: 2, project: "/plain") == "Claude Code · 2")
        #expect(label("/repo", tool: .terminal).groupedTitle(tab: 4, project: "/repo") == "Terminal · 4")
        #expect(label("/repo", instruction: "Fix lint").groupedTitle(tab: 4, project: "/repo") == "Fix lint")
    }

    @Test func pinnedAndCollapsedProjectsSurviveReloadAndSearchOnlyTemporarilyOpensMatches() {
        var projects = SessionProjectPreferences()
        projects.togglePin("/empty")
        projects.togglePin("/later")
        projects.toggleCollapsed("/later")
        let restored = SessionProjectPreferences(data: projects.data)
        #expect(projects == restored)
        #expect(SessionProjectPreferences(data: Data([0])) == SessionProjectPreferences())

        let labels = [label("/first"), label("/later")]
        let layout = Layout(labels: labels, visible: [0, 1], grouped: true, projects: restored)
        #expect(layout.items == [
            .project(.init(path: "/empty", title: "empty", count: 0)),
            .project(.init(path: "/later", title: "later", count: 1)),
            .project(.init(path: "/first", title: "first", count: 1)), .session(0),
        ])
        #expect(layout.firstSession == 0)
        #expect(layout.collapsedMembers["/later"] == [1])
        let search = Layout(labels: labels, visible: [1], grouped: true, projects: restored, searching: true)
        #expect(search.collapsedMembers.isEmpty)
        #expect(search.items == [.project(.init(path: "/later", title: "later", count: 1)), .session(1)])
        #expect(search.firstSession == 1)
        #expect(Layout(labels: labels, visible: [], grouped: true, projects: restored, searching: true).items.isEmpty)
        #expect(Layout(labels: labels, visible: [0, 1], grouped: false, projects: restored).items == [.session(0), .session(1)])
        #expect(restored.collapsed.contains("/later"))
        projects.expand("/later")
        projects.togglePin("/empty")
        #expect(projects.pinned == ["/later"])
        #expect(Layout(labels: labels, visible: [0, 1], grouped: true, projects: projects).firstSession == 1)
    }

    @Test @MainActor func projectRootCacheExpiresAndDropsInactiveDirectories() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = directory.appendingPathComponent("root", isDirectory: true)
        let cache = SessionProjectRoots { _ in
            FileManager.default.fileExists(atPath: marker.path) ? marker : nil
        }
        let path = directory.path
        await cache.refresh([path], now: 0)
        #expect(cache.paths == [path: path])
        try FileManager.default.createDirectory(at: marker, withIntermediateDirectories: false)
        await cache.refresh([path], now: 29)
        #expect(cache.paths == [path: path])
        await cache.refresh([path], now: 30)
        #expect(cache.paths == [path: marker.path])
        await cache.refresh([], now: 31)
        #expect(cache.paths.isEmpty)
    }

    @Test func activityAgeHandlesTimeChangesAndUsesCompactUnits() {
        let start = Date(timeIntervalSince1970: 0)
        func age(_ seconds: TimeInterval) -> String {
            SessionActivityTime.label(since: start, now: start.addingTimeInterval(seconds))
        }
        #expect(age(-64) == "now")
        #expect(age(59) == "now")
        #expect(age(60) == "1m")
        #expect(age(3599) == "59m")
        #expect(age(3600) == "1h")
        #expect(age(86400) == "1d")
    }

    @MainActor
    @Test func renamedSessionsRegroupOnDirectoryChangeOnly() {
        let search = TerminalSessionSidebarSearch()
        let source = CurrentValueSubject<Label, Never>(label("/app", name: "Review"))
        let id = ObjectIdentifier(source)
        var changes = 0
        let observation = search.objectWillChange.sink { changes += 1 }
        defer { observation.cancel() }
        _ = search.matches(id, query: "", label: source.value, grouped: true)
        search.observe(id) { source }
        source.send(label("/app", name: "Review", instruction: "Check tests"))
        #expect(changes == 0)
        source.send(label("/different", name: "Review"))
        #expect(changes == 1)
        _ = search.matches(id, query: "", label: source.value, grouped: false)
        source.send(label("/third", name: "Review"))
        #expect(changes == 1)
    }
}
