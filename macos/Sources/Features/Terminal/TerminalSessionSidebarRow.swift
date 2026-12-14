import AppKit
import Foundation
import SwiftUI

private enum TerminalSessionToolIcons {
    static let codex = applicationIcon(bundleIdentifier: "com.openai.codex")
    static let claudeCode = applicationIcon(bundleIdentifier: "com.anthropic.claudefordesktop")

    private static func applicationIcon(bundleIdentifier: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: bundleIdentifier
        ) else { return nil }

        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

struct TerminalSessionSidebarRow: View {

    private let hostController: TerminalController
    @ObservedObject private var sessionController: TerminalController
    @ObservedObject private var sessionMetadata: TerminalSessionMetadataMonitor
    private let allControllers: [TerminalController]
    private let isSelected: Bool
    private let fontSize: Double
    private let rowHeight: Double
    private let searchQuery: String

    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var draftTitle = ""
    @State private var attentionSummary = SessionAttentionSummary()
    @FocusState private var isRenameFieldFocused: Bool

    init(
        hostController: TerminalController,
        sessionController: TerminalController,
        sessionMetadata: TerminalSessionMetadataMonitor,
        allControllers: [TerminalController],
        isSelected: Bool,
        fontSize: Double,
        rowHeight: Double,
        searchQuery: String
    ) {
        self.hostController = hostController
        _sessionController = ObservedObject(wrappedValue: sessionController)
        _sessionMetadata = ObservedObject(wrappedValue: sessionMetadata)
        self.allControllers = allControllers
        self.isSelected = isSelected
        self.fontSize = fontSize
        self.rowHeight = TerminalSessionSidebarPreferences.sessionRowHeight(rowHeight)
        self.searchQuery = searchQuery
    }

    private var rowIdentifier: String {
        "terminal-session-sidebar.row.\(sessionController.sessionID)"
    }

    private var title: String {
        sessionController.sidebarLabel.title
    }

    private var tabColor: NSColor? {
        (sessionController.window as? TerminalWindow)?.tabColor.displayColor
    }

    private var sessionTool: TerminalSessionTool {
        sessionMetadata.tool
    }

    private var activityStatus: TerminalSessionActivityStatus {
        sessionMetadata.activityStatus
    }

    private var subtitle: String? {
        sessionMetadata.lastInstruction ?? sessionController.sidebarLabel.path
    }

    private var hasInstruction: Bool {
        sessionMetadata.lastInstruction != nil
    }

    private var showsDetails: Bool {
        rowHeight >= TerminalSessionSidebarPreferences.expandedSessionRowHeight
    }

    private var singleLine: Bool {
        subtitle == nil && !showsDetails
    }

    private var selectionStroke: Color {
        guard isSelected else { return .clear }
        return tabColor.map { Color(nsColor: $0).opacity(0.55) } ?? FlashTheme.selectionBorder
    }

    private var detailHeight: CGFloat {
        max(14, ceil(subtitleSize * 1.25))
    }

    private var subtitleSize: Double {
        max(9, fontSize - 2)
    }

    private var titleHeight: CGFloat {
        max(isRenaming ? 22 : 16, ceil(fontSize * 1.25))
    }

    // Keep the requested card height when larger type or the name field
    // needs more vertical space. The title always gets the first line.
    private var verticalInset: CGFloat {
        let minimumTextHeight = titleHeight + (showsDetails ? 2 : 1) * (detailHeight + 1)
        return min(8, max(0, (rowHeight - minimumTextHeight) / 2))
    }

    private var actionWidth: CGFloat {
        if isRenaming || isHovered || isSelected { return 46 }
        return sessionController.bell ? 24 : 0
    }

    private var attentionPresentation: TerminalSessionAttentionPresentation? {
        TerminalSessionAttentionPresentation(summary: attentionSummary)
    }

    private var sessionAccentColor: Color {
        switch sessionTool {
        case .codex:
            return Color(nsColor: .systemTeal)
        case .claudeCode:
            return Color(nsColor: .systemOrange)
        case .terminal:
            return FlashTheme.secondaryText
        }
    }

    private var rowBackground: Color {
        if isSelected {
            if let tabColor { return Color(nsColor: tabColor).opacity(0.20) }
            return FlashTheme.selection
        }

        if let tabColor { return Color(nsColor: tabColor).opacity(isHovered ? 0.14 : 0.06) }
        return isHovered ? FlashTheme.hover : .clear
    }

    private var canCloseOtherSessions: Bool {
        allControllers.count > 1
    }

    private var canCloseSessionsToRight: Bool {
        guard let index = allControllers.firstIndex(where: { $0 === sessionController }) else {
            return false
        }

        return index < allControllers.count - 1
    }

    var body: some View {
        ZStack(alignment: singleLine ? .trailing : .topTrailing) {
            sessionNameControl
            trailingControls
                .frame(height: titleHeight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, verticalInset)
        .frame(height: rowHeight)
        .background(
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .fill(rowBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .strokeBorder(selectionStroke, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu { contextMenu }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(rowIdentifier)
        .onReceive(SessionAttentionCoordinator.shared.attentionUpdates(for: sessionController.sessionID.rawValue)) {
            if attentionSummary != $0 { attentionSummary = $0 }
        }
    }

    @ViewBuilder
    private var sessionNameControl: some View {
        if isRenaming {
            sessionContent
        } else {
            Button {
                hostController.selectSessionFromSidebar(sessionController)
            } label: {
                sessionContent
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded { beginRename() })
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(
                [title, sessionController.sidebarLabel.toolName, attentionPresentation?.accessibilityDescription,
                 sessionMetadata.lastInstruction, sessionController.sidebarLabel.path]
                    .compactMap { $0 }.joined(separator: "\n")
            )
            .accessibilityLabel("Select \(title)")
            .accessibilityValue(
                accessibilityValue
            )
            .accessibilityHint("Select session. Double-click to rename.")
            .accessibilityIdentifier("\(rowIdentifier).select")
        }
    }

    private var sessionContent: some View {
        HStack(alignment: singleLine ? .center : .top, spacing: 8) {
            sessionIcon
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    sessionTitle
                    attentionBadge
                }
                .frame(height: titleHeight)
                .padding(.trailing, actionWidth)
                .layoutPriority(1)

                if let subtitle {
                    highlighted(subtitle)
                        .font(FlashTheme.font(subtitleSize))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .lineLimit(hasInstruction ? nil : 1)
                        .truncationMode(hasInstruction ? .tail : .head)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(subtitle)
                }

                if showsDetails {
                    HStack(spacing: 4) {
                        if hasInstruction, let path = sessionController.sidebarLabel.path {
                            Image(systemName: "folder")
                            highlighted(path)
                                .truncationMode(.head)
                        } else {
                            highlighted(sessionController.sidebarLabel.toolName)
                            Text("·")
                            Text(activityStatusLabel)
                                .foregroundStyle(activityStatus == .ready ? FlashTheme.secondaryText : activityStatusColor)
                        }
                    }
                    .font(FlashTheme.font(subtitleSize))
                    .foregroundStyle(FlashTheme.secondaryText)
                    .lineLimit(1)
                    .frame(height: detailHeight)
                    .layoutPriority(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: singleLine ? .leading : .topLeading)
    }

    private func highlighted(_ value: String) -> Text {
        guard !searchQuery.isEmpty else { return Text(verbatim: value) }
        var text = AttributedString(value)
        if let match = text.range(of: searchQuery, options: .caseInsensitive, locale: .current) {
            text[match].foregroundColor = FlashTheme.text
            text[match].backgroundColor = FlashTheme.accent.opacity(0.25)
        }
        return Text(text)
    }

    @ViewBuilder
    private var sessionTitle: some View {
        if isRenaming {
            TextField("Session name", text: $draftTitle)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .font(FlashTheme.font(fontSize))
                .focused($isRenameFieldFocused)
                .onSubmit { commitRename(restoreTerminalFocus: true) }
                .onExitCommand { cancelRename(restoreTerminalFocus: true) }
                .padding(.horizontal, 4)
                .frame(height: titleHeight)
                .background(FlashTheme.field, in: RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(FlashTheme.accent, lineWidth: 1)
                )
                .accessibilityLabel("Session Name")
                .accessibilityHint("Leave blank to use an automatic session title")
                .accessibilityIdentifier("\(rowIdentifier).name-field")
        } else {
            highlighted(title)
                .font(FlashTheme.font(fontSize))
                .foregroundStyle(FlashTheme.text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var attentionBadge: some View {
        if let presentation = attentionPresentation {
            Image(systemName: presentation.systemImage)
                .font(.system(size: 11))
                .foregroundStyle(presentation.accentColor)
                .help(presentation.accessibilityDescription)
                .accessibilityLabel(presentation.accessibilityDescription)
                .accessibilityIdentifier("\(rowIdentifier).attention")
        }
    }

    private var accessibilityValue: String {
        var parts: [String] = []
        if isSelected { parts.append("Selected") }
        parts.append(activityStatusLabel)
        if let attentionPresentation {
            parts.append(attentionPresentation.accessibilityDescription)
        }
        if let subtitle {
            parts.append(hasInstruction ? "Last instruction: \(subtitle)" : "Working directory: \(subtitle)")
        }
        return parts.joined(separator: ", ")
    }

    private var activityStatusLabel: String {
        switch activityStatus {
        case .ready: return "Ready"
        case .active: return "Active"
        case .paused: return "Needs input"
        case .completed: return "Complete"
        case .failed: return "Failed"
        }
    }

    private var activityStatusSystemName: String {
        switch activityStatus {
        case .ready: return "circle.fill"
        case .active: return "bolt.fill"
        case .paused: return "pause.fill"
        case .completed: return "checkmark"
        case .failed: return "exclamationmark"
        }
    }

    private var activityStatusColor: Color {
        switch activityStatus {
        case .ready: return Color(nsColor: .systemGray)
        case .active: return FlashTheme.accent
        case .paused: return Color(nsColor: .systemOrange)
        case .completed: return Color(nsColor: .systemGreen)
        case .failed: return Color(nsColor: .systemRed)
        }
    }

    private var sessionIcon: some View {
        sessionIconGlyph
            .frame(width: 24, height: 24)
            .overlay(alignment: .topTrailing) {
                if let tabColor {
                    Circle()
                        .fill(Color(nsColor: tabColor))
                        .frame(width: 7, height: 7)
                        .overlay(
                            Circle()
                                .stroke(FlashTheme.sidebar, lineWidth: 1)
                        )
                        .offset(x: 2, y: -2)
                        .accessibilityLabel("Tab color")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if activityStatus != .ready {
                    Image(systemName: activityStatusSystemName)
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(activityStatusColor)
                        .frame(width: 11, height: 11)
                        .background(FlashTheme.sidebar, in: Circle())
                        .offset(x: 2, y: 2)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sessionIconGlyph: some View {
        switch sessionTool {
        case .codex:
            if let icon = TerminalSessionToolIcons.codex {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
            } else {
                Text("C")
                    .font(FlashTheme.font(14, weight: .medium))
                    .foregroundStyle(sessionAccentColor)
            }
        case .claudeCode:
            if let icon = TerminalSessionToolIcons.claudeCode {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
            } else {
                Text("✳")
                    .font(FlashTheme.font(15))
                    .foregroundStyle(sessionAccentColor)
            }
        case .terminal:
            Image(systemName: "terminal")
                .font(.system(size: 16))
                .foregroundStyle(isSelected ? FlashTheme.text : FlashTheme.secondaryText)
        }
    }

    private var trailingControls: some View {
        HStack(spacing: 2) {
            if isRenaming {
                rowActionButton(
                    systemName: "checkmark",
                    help: "Save Session Name",
                    identifier: "\(rowIdentifier).save-name"
                ) {
                    commitRenameFromButton()
                }

                rowActionButton(
                    systemName: "xmark",
                    help: "Cancel Rename",
                    identifier: "\(rowIdentifier).cancel-name"
                ) {
                    cancelRename(restoreTerminalFocus: true)
                }
            } else if isHovered || isSelected {
                rowActionButton(
                    systemName: "pencil",
                    help: "Rename Session",
                    identifier: "\(rowIdentifier).rename",
                    action: beginRename
                )

                if isHovered {
                    rowActionButton(
                        systemName: "xmark",
                        help: "Close Session",
                        identifier: "\(rowIdentifier).close"
                    ) {
                        hostController.closeSessionFromSidebar(sessionController)
                    }
                } else {
                    // Keep the rename target in the same slot when hover adds
                    // the close button. Without a reserved second slot, the
                    // pencil moves between pointer-down and pointer-up and the
                    // click can accidentally close the session instead.
                    Color.clear
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
            } else if sessionController.bell {
                Image(systemName: "bell.fill")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundColor(.orange)
                    .frame(width: 20, height: 20)
                    .accessibilityLabel("Bell active")
            }
        }
        .frame(width: actionWidth, height: 20, alignment: .trailing)
    }

    private func rowActionButton(
        systemName: String,
        help: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10))
                .frame(width: 20, height: 20)
                .foregroundStyle(FlashTheme.secondaryText)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(identifier)
    }

    @ViewBuilder
    private var contextMenu: some View {
        Button("Rename Session") {
            // Wait for the context menu to dismiss before requesting focus.
            DispatchQueue.main.async {
                beginRename()
            }
        }

        Divider()

        Button("Close Other Sessions") {
            hostController.closeOtherSessionsFromSidebar(sessionController)
        }
        .disabled(!canCloseOtherSessions)

        Button("Close Sessions to the Right") {
            hostController.closeSessionsToRightFromSidebar(sessionController)
        }
        .disabled(!canCloseSessionsToRight)

        Divider()

        Button("Close Session", role: .destructive) {
            hostController.closeSessionFromSidebar(sessionController)
        }
    }

    private func beginRename() {
        guard !isRenaming else { return }

        draftTitle = sessionController.titleOverride ?? ""
        isRenaming = true

        DispatchQueue.main.async {
            guard isRenaming else { return }
            isRenameFieldFocused = true
        }
    }

    private func commitRename(restoreTerminalFocus: Bool) {
        guard isRenaming else { return }

        let newTitle = draftTitle
        isRenaming = false
        isRenameFieldFocused = false
        hostController.setSessionNameFromSidebar(sessionController, name: newTitle)

        if restoreTerminalFocus {
            DispatchQueue.main.async {
                hostController.restoreTerminalFocusAfterSidebarRename()
            }
        }
    }

    /// A button click can arrive while an input method still owns marked text.
    /// End editing first and commit on the following main-loop turn so SwiftUI
    /// has published the final composed value into `draftTitle`. Reading the
    /// binding immediately can otherwise drop the last composed word.
    private func commitRenameFromButton() {
        guard isRenaming else { return }

        isRenameFieldFocused = false
        DispatchQueue.main.async {
            guard isRenaming else { return }
            commitRename(restoreTerminalFocus: true)
        }
    }

    private func cancelRename(restoreTerminalFocus: Bool) {
        guard isRenaming else { return }

        isRenaming = false
        isRenameFieldFocused = false

        if restoreTerminalFocus {
            DispatchQueue.main.async {
                hostController.restoreTerminalFocusAfterSidebarRename()
            }
        }
    }
}

extension TerminalSessionAttentionPresentation {
    var accentColor: Color {
        switch self {
        case .unreadCompletion: return Color(nsColor: .systemGreen)
        case .needsInput: return Color(nsColor: .systemOrange)
        }
    }
}
