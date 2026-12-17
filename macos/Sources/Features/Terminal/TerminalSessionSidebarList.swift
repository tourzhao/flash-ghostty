import AppKit
import Combine
import Foundation
import GhosttyKit
import SwiftUI

struct TerminalSessionSidebar: View {
    @ObservedObject private var controller: TerminalController
    @ObservedObject private var workspace: SessionWorkspace
    @ObservedObject private var projectRoots: SessionProjectRoots
    @AppStorage("SessionSidebarProjects", store: TerminalSessionSidebarPreferences.store)
    private var storedProjects = Data()
    @Binding private var sessionFontSize: Double
    private let effectiveSessionFontSize: Double
    @Binding private var sessionRowHeight: Double
    private let refreshGeneration: UInt
    @AppStorage(
        TerminalSessionSidebarPreferences.groupByProjectKey,
        store: TerminalSessionSidebarPreferences.store
    ) private var groupByProject = true
    @StateObject private var search = TerminalSessionSidebarSearch()
    @State private var isFontSizePopoverPresented = false
    @FocusState private var isSearchFocused: Bool

    init(
        controller: TerminalController,
        sessionFontSize: Binding<Double>,
        effectiveSessionFontSize: Double,
        sessionRowHeight: Binding<Double>,
        refreshGeneration: UInt
    ) {
        _controller = ObservedObject(wrappedValue: controller)
        _workspace = ObservedObject(wrappedValue: controller.sessionWorkspace)
        _projectRoots = ObservedObject(wrappedValue: controller.sessionWorkspace.projectRoots)
        _sessionFontSize = sessionFontSize
        self.effectiveSessionFontSize = effectiveSessionFontSize
        _sessionRowHeight = sessionRowHeight
        self.refreshGeneration = refreshGeneration
    }

    private var effectiveSessionRowHeight: Double {
        TerminalSessionSidebarPreferences.displayedRowHeight(base: sessionRowHeight, fontSize: effectiveSessionFontSize)
    }

    private var sessionControllers: [TerminalController] {
        // Reading the revision makes tab membership and ordering mutations an
        // explicit dependency of this view, even though the rows are computed.
        _ = refreshGeneration
        _ = controller.sessionSidebarRevision
        return controller.sessionSidebarControllers
    }

    var body: some View {
        let sessions = sessionControllers
        let query = workspace.sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = SearchSources(sessions: sessions)
        let labels = sessions.map(\.sidebarLabel)
        let visible = sessions.indices.filter { index in
            search.matches(
                ObjectIdentifier(sessions[index]), query: query, label: labels[index], grouped: groupByProject
            )
        }
        let directories = groupByProject ? Set(labels.compactMap(\.path)) : []
        let projects = SessionProjectPreferences(data: storedProjects)
        let layout = TerminalSessionSidebarLayout(
            labels: labels, visible: visible, grouped: groupByProject,
            roots: projectRoots.paths, projects: projects, searching: !query.isEmpty
        )

        VStack(spacing: 0) {
            newSessionBar
            header(first: layout.firstSession.map { sessions[$0] }, count: visible.count, query: query)

            if layout.items.isEmpty {
                emptySearchResult
            } else {
                sessionList(layout, all: sessions, searchQuery: query, projects: projects)
            }
        }
        .task(id: directories) { await projectRoots.observe(directories) }
        .onAppear { observeSearch(sources) }
        .onChange(of: sources) { observeSearch($0) }
        .onDisappear { search.stopObserving() }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FlashTheme.sidebar)
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        // Establish a semantic boundary before assigning the identifier.
        // Without this, SwiftUI flattens the VStack and the outer
        // `terminal-session-root` identifier propagates to its children,
        // leaving no accessibility element for the sidebar itself.
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Session Sidebar")
        .accessibilityIdentifier("terminal-session-sidebar")
        .sidebarFontSizeForTesting(effectiveSessionFontSize)
    }

    private enum RowID: Hashable {
        case project(String?)
        case session(SessionWorkspace.SessionID)
    }

    private struct RevealTarget: Equatable {
        let id: RowID
        let index: Int
        let rowHeight: Double
    }

    private func sessionList(
        _ layout: TerminalSessionSidebarLayout,
        all: [TerminalController],
        searchQuery: String,
        projects: SessionProjectPreferences
    ) -> some View {
        // Keep the session's identity even when a cd moves it beneath another
        // header or a search hides its neighbors.
        // A lazy row can outlive an AppStorage grouping change. Use this
        // layout's mode together with its matching project path indices.
        let grouped = !layout.projectPaths.isEmpty
        let rows = layout.items.map { item -> (id: RowID, item: TerminalSessionSidebarLayout.Item) in
            switch item {
            case .project(let project): return (.project(project.path), item)
            case .session(let index): return (.session(all[index].sessionID), item)
            }
        }
        let selected = all.firstIndex { controller.isSessionSelectedFromSidebar($0) }
        let selectedProject = grouped ? selected.flatMap { layout.projectPaths[$0] } : nil
        let index = rows.firstIndex { row in
            guard case .session(let index) = row.item else { return false }
            return selected == index
        } ?? rows.firstIndex { $0.id == .project(selectedProject) } ?? 0
        let target = RevealTarget(id: rows[index].id, index: index, rowHeight: effectiveSessionRowHeight)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(rows, id: \.id) { row in
                        switch row.item {
                        case .project(let project):
                            let hidden = project.path.flatMap { layout.collapsedMembers[$0] } ?? []
                            projectHeader(
                                project, preferences: projects, searching: !searchQuery.isEmpty,
                                selected: selectedProject == project.path,
                                hidden: Set(hidden.map { all[$0].sessionID.rawValue })
                            )
                        case .session(let index):
                            let session = all[index]
                            TerminalSessionSidebarRow(
                                hostController: controller,
                                sessionController: session,
                                sessionMetadata: session.sessionMetadata,
                                tabIndex: index,
                                tabCount: all.count,
                                projectTitles: layout.projectTitles,
                                projectPath: grouped ? layout.projectPaths[index] : nil,
                                grouped: grouped,
                                isSelected: controller.isSessionSelectedFromSidebar(session),
                                fontSize: effectiveSessionFontSize,
                                rowHeight: effectiveSessionRowHeight,
                                searchQuery: searchQuery
                            )
                        }
                    }
                }
                .padding([.horizontal, .bottom], 8)
                .padding(.top, 4)
            }
            .accessibilityIdentifier("terminal-session-sidebar.list")
            .task(id: target) {
                // Give the remounted lazy stack a layout pass before resolving
                // the selected row. A nil anchor keeps visible rows in place.
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo(target.id)
            }
        }
    }

    private func projectHeader(
        _ project: TerminalSessionSidebarLayout.Project,
        preferences: SessionProjectPreferences,
        searching: Bool,
        selected: Bool,
        hidden: Set<UUID>
    ) -> some View {
        let collapsed = !searching && project.path.map(preferences.collapsed.contains) == true
        let pinned = project.path.map(preferences.pinned.contains) == true
        return HStack(spacing: 4) {
            if let path = project.path {
                Button {
                    updateProjects { $0.toggleCollapsed(path) }
                } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 18, height: 22)
                        .contentShape(Rectangle())
                }
                .disabled(searching || project.count == 0)
                .help(collapsed ? "Expand project" : "Collapse project")
                .accessibilityLabel("\(collapsed ? "Expand" : "Collapse") \(project.title)")
                .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
                .accessibilityIdentifier("terminal-session-sidebar.project.toggle")
            } else {
                Image(systemName: "square.stack").accessibilityHidden(true)
            }
            Text(verbatim: project.title)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(selected ? FlashTheme.text : FlashTheme.secondaryText)
                .help(project.path ?? project.title)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(project.path ?? "")
                .accessibilityIdentifier("terminal-session-sidebar.project")
                .frame(minHeight: 22)
                .overlay {
                    // Keep the heading readable as text and the chevron as
                    // the single accessible disclosure button.
                    if !searching, project.count > 0, let path = project.path {
                        Color.clear.contentShape(Rectangle())
                            .onTapGesture { updateProjects { $0.toggleCollapsed(path) } }
                            .accessibilityHidden(true)
                    }
                }
            if !hidden.isEmpty {
                ProjectCount(sessions: hidden, fontSize: effectiveSessionFontSize)
                    .id(hidden)
            } else {
                Self.sessionCount(project.count, fontSize: effectiveSessionFontSize)
            }
            if let path = project.path {
                Button {
                    updateProjects { $0.togglePin(path) }
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .foregroundStyle(pinned ? FlashTheme.accent : FlashTheme.secondaryText)
                        .opacity(pinned ? 1 : 0.75)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .help(pinned ? "Unpin project" : "Pin project")
                .accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(project.title)")
                .accessibilityValue(pinned ? "Pinned" : "Unpinned")
                .accessibilityIdentifier("terminal-session-sidebar.project.pin")

                Button {
                    newProjectSession(at: path)
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .help("New session in \(path)")
                .accessibilityLabel("New session in \(project.title)")
                .accessibilityIdentifier("terminal-session-sidebar.project.new-session")
            }
        }
        .buttonStyle(.plain)
        .font(FlashTheme.font(max(10, effectiveSessionFontSize - 1), weight: .medium))
        .foregroundStyle(FlashTheme.secondaryText)
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            selected && collapsed ? FlashTheme.selection : .clear,
            in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
        )
    }

    private static func sessionCount(_ count: Int, fontSize: Double) -> some View {
        Text("\(count)")
            .font(FlashTheme.font(max(10, fontSize - 2)))
            .monospacedDigit()
            .accessibilityLabel(count == 1 ? "1 session" : "\(count) sessions")
    }

    private struct ProjectCount: View {
        let sessions: Set<UUID>
        let fontSize: Double
        @State private var count = 0

        var body: some View {
            HStack(spacing: 5) {
                if count > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.circle.fill")
                        Text("\(count)").monospacedDigit()
                    }
                    .fixedSize()
                    .foregroundStyle(FlashTheme.needsInput)
                    .help(count == 1 ? "1 session needs input" : "\(count) sessions need input")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Sessions needing input")
                    .accessibilityValue("\(count)")
                    .accessibilityIdentifier("terminal-session-sidebar.project.waiting")
                }
                TerminalSessionSidebar.sessionCount(sessions.count, fontSize: fontSize)
            }
            .onReceive(SessionAttentionCoordinator.shared.waitingCount(for: sessions)) {
                if count != $0 { count = $0 }
            }
        }
    }

    private func updateProjects(_ change: (inout SessionProjectPreferences) -> Void) {
        var projects = SessionProjectPreferences(data: storedProjects)
        change(&projects)
        storedProjects = projects.data
    }

    private func newProjectSession(at path: String) {
        Task { @MainActor in
            let exists = await Task.detached(priority: .userInitiated) {
                var directory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
            }.value
            guard let window = controller.window, window.isVisible, let delegate = NSApp.delegate as? AppDelegate else {
                return
            }
            guard exists else {
                let alert = NSAlert()
                alert.messageText = "Project folder unavailable"
                alert.informativeText = path
                await alert.beginSheetModal(for: window)
                return
            }
            updateProjects { $0.expand(path) }
            workspace.sidebarSearch = ""
            var config = Ghostty.SurfaceConfiguration()
            // A project tab always starts at the chosen root. Copy only the
            // inherited font, without allocating the previous working path.
            if let pointer = delegate.ghostty.config.config, let size = controller.sessionMetadata.fontSizePoints.value {
                let key = "window-inherit-font-size"
                var inherit = true
                _ = ghostty_config_get(pointer, &inherit, key, UInt(key.utf8.count))
                if inherit { config.fontSize = Float(size) }
            }
            config.context = GHOSTTY_SURFACE_CONTEXT_TAB
            config.workingDirectory = path
            delegate.requestNewTerminalTab(from: window, baseConfig: config)
        }
    }

    private func header(first: TerminalController?, count: Int, query: String) -> some View {
        HStack(spacing: 4) {
            searchField
                .onSubmit {
                    if !query.isEmpty, let first {
                        controller.selectSessionFromSidebar(first)
                    }
                    returnFocusToTerminal()
                }
                .onExitCommand {
                    workspace.sidebarSearch = ""
                    returnFocusToTerminal()
                }

            Text("\(count)")
                .font(FlashTheme.font(max(9, effectiveSessionFontSize - 2)))
                .monospacedDigit()
                .foregroundStyle(FlashTheme.secondaryText)
                .fixedSize()
                .accessibilityLabel("\(count) sessions")
                .accessibilityIdentifier("terminal-session-sidebar.count")

            fontSizeButton
        }
        .padding(.horizontal, 8)
        .frame(height: FlashTheme.toolbarHeight)
    }

    private func newSession() {
        workspace.sidebarSearch = ""
        if groupByProject, let path = controller.sidebarLabel.path {
            let project = projectRoots.paths[path] ?? path
            if SessionProjectPreferences(data: storedProjects).collapsed.contains(project) {
                updateProjects { $0.expand(project) }
            }
        }
        controller.newSessionFromSidebar()
    }

    private var newSessionBar: some View {
        HStack(spacing: 0) {
            Button(action: newSession) {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .foregroundStyle(FlashTheme.accent)
                    Text("New session")
                        .lineLimit(1)
                }
                .font(FlashTheme.font(effectiveSessionFontSize, weight: .medium))
                .frame(maxWidth: .infinity, minHeight: FlashTheme.toolbarHeight, alignment: .leading)
                .padding(.leading, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New terminal tab")
            .accessibilityIdentifier("terminal-session-sidebar.new-session")

            Menu {
                Button(action: newSession) {
                    Label("New Terminal Tab", systemImage: "terminal")
                }
                Button {
                    controller.newWindow(nil)
                } label: {
                    Label("New Window", systemImage: "macwindow")
                }
                Divider()
                Button {
                    controller.splitRight(controller)
                } label: {
                    Label("Split Right", systemImage: "rectangle.split.2x1")
                }
                Button {
                    controller.splitDown(controller)
                } label: {
                    Label("Split Down", systemImage: "rectangle.split.1x2")
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(FlashTheme.secondaryText)
            .fixedSize()
            .padding(.trailing, 4)
            .help("New terminal tab, window, or split")
            .accessibilityLabel("New Session Options")
            .accessibilityIdentifier("terminal-session-sidebar.new")
        }
        .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    private var fontSizeButton: some View {
        Button {
            isFontSizePopoverPresented.toggle()
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13))
                .foregroundStyle(FlashTheme.secondaryText)
                .frame(width: 24, height: 24)
                .background(
                    isFontSizePopoverPresented ? FlashTheme.selection : .clear,
                    in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isFontSizePopoverPresented, arrowEdge: .bottom) {
            TerminalSessionAppearancePopover(
                value: sessionFontSize,
                rowHeight: sessionRowHeight,
                grouped: groupByProject,
                onCommit: { fontSize, rowHeight, grouped in
                    if let grouped { groupByProject = grouped }
                    if let rowHeight { sessionRowHeight = rowHeight }
                    if let fontSize { sessionFontSize = fontSize }
                }
            )
        }
        .help("Session grouping, text size and card height")
        .accessibilityLabel("Session Appearance")
        .accessibilityIdentifier("terminal-session-sidebar.font-size")
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(FlashTheme.secondaryText)
                .accessibilityHidden(true)

            TextField(
                "Search sessions",
                text: $workspace.sidebarSearch,
                prompt: Text("Search").foregroundColor(FlashTheme.secondaryText)
            )
                .textFieldStyle(.plain)
                .font(FlashTheme.font(effectiveSessionFontSize))
                .focused($isSearchFocused)
                .help("Search by name, directory, tool, or last instruction")
                .accessibilityLabel("Search Sessions")
                .accessibilityIdentifier("terminal-session-sidebar.search")

            if !workspace.sidebarSearch.isEmpty {
                Button {
                    workspace.sidebarSearch = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(FlashTheme.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("terminal-session-sidebar.clear-search")
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .frame(height: max(24, ceil(effectiveSessionFontSize * 1.25)))
        .background(
            isSearchFocused ? FlashTheme.field : .clear,
            in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .strokeBorder(isSearchFocused ? FlashTheme.accent : .clear)
        }
    }

    private var emptySearchResult: some View {
        VStack(spacing: 9) {
            Spacer()

            Image(systemName: "magnifyingglass.circle")
                .font(.system(size: 25, weight: .light))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)

            Text("No matching sessions")
                .font(FlashTheme.font(effectiveSessionFontSize))
                .foregroundStyle(FlashTheme.secondaryText)

            if !workspace.sidebarSearch.isEmpty {
                Button("Clear Search") {
                    workspace.sidebarSearch = ""
                }
                .buttonStyle(.plain)
                .font(FlashTheme.font(effectiveSessionFontSize))
                .foregroundStyle(FlashTheme.accent)
                .accessibilityIdentifier("terminal-session-sidebar.empty-clear-search")
            }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-session-sidebar.empty")
    }

    private func returnFocusToTerminal() {
        isSearchFocused = false
        controller.restoreTerminalFocusAfterSidebarRename()
    }

    private struct SearchSources: Equatable {
        let sessions: [TerminalController]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sessions.elementsEqual(rhs.sessions, by: { $0 === $1 })
        }
    }

    /// A hidden row can change another project's title or start matching a
    /// search. Keep one subscription per tab on the mounted sidebar only.
    private func observeSearch(_ sources: SearchSources) {
        search.retainSources(sources.sessions.map(ObjectIdentifier.init))
        for session in sources.sessions {
            search.observe(ObjectIdentifier(session)) {
                let metadata = session.sessionMetadata
                return Publishers.CombineLatest4(
                    session.$titleOverride, metadata.$workingDirectory, metadata.$lastInstruction, metadata.$tool
                )
                .map { name, directory, instruction, tool in
                    TerminalSessionSidebarLabel(
                        name: name, tool: tool, instruction: instruction, directory: directory
                    )
                }
            }
        }
    }
}

extension TerminalController {
    var sidebarLabel: TerminalSessionSidebarLabel {
        TerminalSessionSidebarLabel(
            name: titleOverride,
            tool: sessionMetadata.tool,
            instruction: sessionMetadata.lastInstruction,
            directory: sessionMetadata.workingDirectory
        )
    }
}

/// Stages layout changes until the popover closes, avoiding reentrant layout
/// of the SwiftUI view that presents it. Only changed preferences are committed.
private struct TerminalSessionAppearancePopover: View {
    @Environment(\.dismiss) private var dismiss

    private let initialValue: Double
    private let initialRowHeight: Double
    private let initialGrouping: Bool
    private let onCommit: (Double?, Double?, Bool?) -> Void
    @State private var draftValue: Double
    @State private var draftRowHeight: Double
    @State private var draftGrouping: Bool

    init(value: Double, rowHeight: Double, grouped: Bool, onCommit: @escaping (Double?, Double?, Bool?) -> Void) {
        let value = TerminalSessionSidebarPreferences.sessionFontSize(value)
        let rowHeight = TerminalSessionSidebarPreferences.sessionRowHeight(rowHeight)
        self.initialValue = value
        self.initialRowHeight = rowHeight
        self.initialGrouping = grouped
        self.onCommit = onCommit
        _draftValue = State(initialValue: value)
        _draftRowHeight = State(initialValue: rowHeight)
        _draftGrouping = State(initialValue: grouped)
    }

    private var effectiveValue: Double {
        TerminalSessionSidebarPreferences.sessionFontSize(draftValue)
    }

    private var effectiveRowHeight: Double {
        TerminalSessionSidebarPreferences.sessionRowHeight(draftRowHeight)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Session Appearance")
                .font(FlashTheme.font(12, weight: .medium))

            Toggle("Group by project", isOn: $draftGrouping)
                .toggleStyle(.checkbox)
                .font(FlashTheme.font(12))
                .help("Group sessions by Git worktree or working folder. Turn off to show native tab order.")
                .accessibilityIdentifier("terminal-session-sidebar.group-by-project")

            HStack {
                Text("Density")
                    .font(FlashTheme.font(12))
                Spacer()
                Picker("Density", selection: $draftRowHeight) {
                    Text("Compact").tag(TerminalSessionSidebarPreferences.defaultSessionRowHeight)
                    Text("Expanded").tag(TerminalSessionSidebarPreferences.expandedSessionRowHeight)
                    if effectiveRowHeight != TerminalSessionSidebarPreferences.defaultSessionRowHeight &&
                        effectiveRowHeight != TerminalSessionSidebarPreferences.expandedSessionRowHeight {
                        Text("Custom").tag(effectiveRowHeight)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .accessibilityIdentifier("terminal-session-sidebar.density")
            }

            HStack(spacing: 8) {
                Text("Sidebar text")
                    .font(FlashTheme.font(12))
                    .frame(maxWidth: .infinity, alignment: .leading)

                controlButton(
                    systemName: "textformat.size.smaller",
                    help: "Decrease sidebar base text size",
                    identifier: "terminal-session-sidebar.font-size.session.decrease"
                ) {
                    adjust(by: -TerminalSessionSidebarPreferences.fontSizeStep)
                }
                .disabled(
                    effectiveValue <=
                        TerminalSessionSidebarPreferences.sessionFontSizeRange.lowerBound
                )

                Text("\(TerminalSessionSidebarPreferences.label(for: effectiveValue)) pt")
                    .font(FlashTheme.monoFont(11))
                    .monospacedDigit()
                    .frame(width: 50)
                    .accessibilityLabel("Sidebar base text size")
                    .accessibilityValue(
                        "\(TerminalSessionSidebarPreferences.label(for: effectiveValue)) points"
                    )
                    .accessibilityIdentifier(
                        "terminal-session-sidebar.font-size.session.value"
                    )

                controlButton(
                    systemName: "textformat.size.larger",
                    help: "Increase sidebar base text size",
                    identifier: "terminal-session-sidebar.font-size.session.increase"
                ) {
                    adjust(by: TerminalSessionSidebarPreferences.fontSizeStep)
                }
                .disabled(
                    effectiveValue >=
                        TerminalSessionSidebarPreferences.sessionFontSizeRange.upperBound
                )

                controlButton(
                    systemName: "arrow.counterclockwise",
                    help: "Reset sidebar base text size",
                    identifier: "terminal-session-sidebar.font-size.session.reset"
                ) {
                    draftValue = TerminalSessionSidebarPreferences.defaultSessionFontSize
                }
                .disabled(
                    effectiveValue ==
                        TerminalSessionSidebarPreferences.defaultSessionFontSize
                )
            }

            Divider()
            rowHeightControl

            Text("The base size applies to both sidebars. Zoom follows the focused terminal. Expanded cards show the directory and last instruction together.")
                .font(FlashTheme.font(11))
                .foregroundStyle(FlashTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("terminal-session-sidebar.font-size.done")
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(FlashTheme.surface)
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        // Keep the popover identifier from replacing its controls' identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-session-sidebar.font-size.popover")
        .onDisappear {
            let value = effectiveValue
            let rowHeight = effectiveRowHeight
            let grouped = draftGrouping
            guard value != initialValue || rowHeight != initialRowHeight || grouped != initialGrouping else { return }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                onCommit(
                    value != initialValue ? value : nil,
                    rowHeight != initialRowHeight ? rowHeight : nil,
                    grouped != initialGrouping ? grouped : nil
                )
            }
        }
    }

    private var rowHeightControl: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Session card height")
                    .font(FlashTheme.font(12))
                Spacer()
                Text("\(TerminalSessionSidebarPreferences.label(for: effectiveRowHeight)) pt")
                    .font(FlashTheme.monoFont(11))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .accessibilityLabel("Session card height")
                    .accessibilityValue("\(TerminalSessionSidebarPreferences.label(for: effectiveRowHeight)) points")
                    .accessibilityIdentifier("terminal-session-sidebar.row-height.value")
                controlButton(
                    systemName: "arrow.counterclockwise",
                    help: "Reset Session card height",
                    identifier: "terminal-session-sidebar.row-height.reset"
                ) {
                    draftRowHeight = TerminalSessionSidebarPreferences.defaultSessionRowHeight
                }
                .disabled(effectiveRowHeight == TerminalSessionSidebarPreferences.defaultSessionRowHeight)
            }
            Slider(
                value: $draftRowHeight,
                in: TerminalSessionSidebarPreferences.sessionRowHeightRange,
                step: TerminalSessionSidebarPreferences.rowHeightStep
            )
            .accessibilityLabel("Session card height")
            .accessibilityIdentifier("terminal-session-sidebar.row-height.slider")
        }
    }

    private func controlButton(
        systemName: String,
        help: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .regular))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(FlashTheme.elevatedSurface)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(identifier)
    }

    private func adjust(by amount: Double) {
        draftValue = TerminalSessionSidebarPreferences.sessionFontSize(
            effectiveValue + amount
        )
    }
}
