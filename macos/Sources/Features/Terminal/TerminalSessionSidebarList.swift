import AppKit
import Combine
import Foundation
import SwiftUI

struct TerminalSessionSidebar: View {
    @ObservedObject private var controller: TerminalController
    @ObservedObject private var workspace: SessionWorkspace
    @Binding private var sessionFontSize: Double
    @Binding private var sessionRowHeight: Double
    private let refreshGeneration: UInt
    @StateObject private var search = TerminalSessionSidebarSearch()
    @State private var isFontSizePopoverPresented = false
    @FocusState private var isSearchFocused: Bool

    init(
        controller: TerminalController,
        sessionFontSize: Binding<Double>,
        sessionRowHeight: Binding<Double>,
        refreshGeneration: UInt
    ) {
        _controller = ObservedObject(wrappedValue: controller)
        _workspace = ObservedObject(wrappedValue: controller.sessionWorkspace)
        _sessionFontSize = sessionFontSize
        _sessionRowHeight = sessionRowHeight
        self.refreshGeneration = refreshGeneration
    }

    private var effectiveSessionFontSize: Double {
        TerminalSessionSidebarPreferences.sessionFontSize(sessionFontSize)
    }

    private var effectiveSessionRowHeight: Double {
        TerminalSessionSidebarPreferences.sessionRowHeight(sessionRowHeight)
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
        let projectTitles = TerminalSessionSidebarLabel.projectTitles(for: labels)
        let visibleSessions = zip(sessions, labels).compactMap { session, label in
            search.matches(ObjectIdentifier(session), query: query, label: label) ? session : nil
        }

        VStack(spacing: 0) {
            header(visibleSessions: visibleSessions, query: query)

            if visibleSessions.isEmpty {
                emptySearchResult
            } else {
                sessionList(visibleSessions, all: sessions, projectTitles: projectTitles, searchQuery: query)
            }
        }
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
    }

    private struct RevealTarget: Equatable {
        let id: SessionWorkspace.SessionID
        let index: Int
        let rowHeight: Double
    }

    private func sessionList(
        _ visible: [TerminalController],
        all: [TerminalController],
        projectTitles: [String: String],
        searchQuery: String
    ) -> some View {
        let index = visible.firstIndex(where: controller.isSessionSelectedFromSidebar) ?? 0
        let target = RevealTarget(id: visible[index].sessionID, index: index, rowHeight: effectiveSessionRowHeight)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(visible, id: \.sessionID) { session in
                        TerminalSessionSidebarRow(
                            hostController: controller,
                            sessionController: session,
                            sessionMetadata: session.sessionMetadata,
                            allControllers: all,
                            projectTitles: projectTitles,
                            isSelected: controller.isSessionSelectedFromSidebar(session),
                            fontSize: effectiveSessionFontSize,
                            rowHeight: effectiveSessionRowHeight,
                            searchQuery: searchQuery
                        )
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

    private func header(visibleSessions: [TerminalController], query: String) -> some View {
        HStack(spacing: 4) {
            searchField
                .onSubmit {
                    if !query.isEmpty, let first = visibleSessions.first {
                        controller.selectSessionFromSidebar(first)
                    }
                    returnFocusToTerminal()
                }
                .onExitCommand {
                    workspace.sidebarSearch = ""
                    returnFocusToTerminal()
                }

            Text("\(visibleSessions.count)")
                .font(FlashTheme.font(10))
                .monospacedDigit()
                .foregroundStyle(FlashTheme.secondaryText)
                .fixedSize()
                .accessibilityLabel("\(visibleSessions.count) sessions")
                .accessibilityIdentifier("terminal-session-sidebar.count")

            fontSizeButton

            Menu {
                Button {
                    workspace.sidebarSearch = ""
                    controller.newSessionFromSidebar()
                } label: {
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
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .tint(FlashTheme.secondaryText)
            .fixedSize()
            .help("New terminal tab, window, or split")
            .accessibilityLabel("New Session")
            .accessibilityIdentifier("terminal-session-sidebar.new")
        }
        .padding(.horizontal, 8)
        .frame(height: FlashTheme.toolbarHeight)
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
                value: effectiveSessionFontSize,
                rowHeight: effectiveSessionRowHeight,
                onCommit: { fontSize, rowHeight in
                    if let rowHeight { sessionRowHeight = rowHeight }
                    if let fontSize {
                        sessionFontSize = fontSize
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak controller = controller] in
                            controller?.sessionSidebarFontSizeDidChange()
                        }
                    }
                }
            )
        }
        .help("Session appearance: text size and card height")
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
                .font(FlashTheme.font(12))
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
        .frame(height: 24)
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
                .font(FlashTheme.font(12))
                .foregroundStyle(FlashTheme.secondaryText)

            if !workspace.sidebarSearch.isEmpty {
                Button("Clear Search") {
                    workspace.sidebarSearch = ""
                }
                .buttonStyle(.plain)
                .font(FlashTheme.font(12))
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
    private let onCommit: (Double?, Double?) -> Void
    @State private var draftValue: Double
    @State private var draftRowHeight: Double

    init(value: Double, rowHeight: Double, onCommit: @escaping (Double?, Double?) -> Void) {
        let value = TerminalSessionSidebarPreferences.sessionFontSize(value)
        let rowHeight = TerminalSessionSidebarPreferences.sessionRowHeight(rowHeight)
        self.initialValue = value
        self.initialRowHeight = rowHeight
        self.onCommit = onCommit
        _draftValue = State(initialValue: value)
        _draftRowHeight = State(initialValue: rowHeight)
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
                Text("Session text")
                    .font(FlashTheme.font(12))
                    .frame(maxWidth: .infinity, alignment: .leading)

                controlButton(
                    systemName: "textformat.size.smaller",
                    help: "Decrease Session text font size",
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
                    .accessibilityLabel("Session text font size")
                    .accessibilityValue(
                        "\(TerminalSessionSidebarPreferences.label(for: effectiveValue)) points"
                    )
                    .accessibilityIdentifier(
                        "terminal-session-sidebar.font-size.session.value"
                    )

                controlButton(
                    systemName: "textformat.size.larger",
                    help: "Increase Session text font size",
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
                    help: "Reset Session text font size",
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

            Text("Changes apply to all sessions when you close this panel. Expanded cards show the working directory and last instruction together.")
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
            guard value != initialValue || rowHeight != initialRowHeight else { return }

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                onCommit(value != initialValue ? value : nil, rowHeight != initialRowHeight ? rowHeight : nil)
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
