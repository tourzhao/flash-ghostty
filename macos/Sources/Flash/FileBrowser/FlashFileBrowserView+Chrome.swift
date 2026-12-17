import AppKit
import Foundation
import SwiftUI

extension FlashFileBrowserSidebar {
    private var availableFileTypes: [FlashFileBrowserFileType] {
        presentation.snapshot.availableFileTypes
    }

    var sidebarTabs: some View {
        HStack(spacing: 6) {
            browserTab("Files", changes: false)
            browserTab("Changes", changes: true)
            Spacer(minLength: 0)
            browserButton(
                systemName: "xmark",
                help: "Close File Sidebar",
                identifier: "terminal-file-sidebar.close",
                action: onClose
            )
        }
        .padding(.horizontal, 8)
        .frame(height: FlashTheme.toolbarHeight)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func browserTab(_ title: String, changes: Bool) -> some View {
        let selected = sessionState.showsChanges == changes
        let count = changes ? gitModel.changedFileCount : nil
        return Button {
            guard !selected else { return }
            focusedControl = nil
            // Explicitly leaving Files supersedes any pending reveal. Finish
            // its directory handoff before Changes reads the session's CWD.
            if changes, let request = sessionState.revealRequest {
                controller.acknowledgeFileBrowserRevealRequest(request.id)
            }
            sessionState.showsChanges = changes
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(FlashTheme.font(min(15, fileNameSize), weight: selected ? .medium : .regular))
                if let count {
                    Text(verbatim: count > 999 ? "999+" : String(count))
                        .font(FlashTheme.font(min(12, detailFontSize), weight: .medium))
                        .monospacedDigit()
                        .padding(.horizontal, 5)
                        .frame(minHeight: 16)
                        .background(FlashTheme.selection, in: Capsule())
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(height: FlashTheme.toolbarHeight)
            .foregroundStyle(selected ? FlashTheme.text : FlashTheme.secondaryText)
            .overlay(alignment: .bottom) {
                if selected { Capsule().fill(FlashTheme.accent).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(count.map { String($0) } ?? "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(changes ? "terminal-file-sidebar.changes" : "terminal-file-sidebar.files")
    }

    func header(selectedItems: [FlashFileBrowserItem]) -> some View {
        HStack(spacing: 2) {
            directoryMenu
            Spacer(minLength: 2)
            moreMenu(selectedItems: selectedItems)
        }
        .padding(.horizontal, 8)
        .frame(height: max(28, ceil(fileNameSize * 1.25)))
    }

    private func moreMenu(selectedItems: [FlashFileBrowserItem]) -> some View {
        Menu {
            if !selectedItems.isEmpty {
                addToPromptCommand(for: selectedItems)
                Divider()
            }
            directoryCommands(inContextMenu: false)
            Divider()
            Toggle("Show Hidden Files", isOn: $showingHiddenFiles)
                .disabled(model.currentDirectory == nil)
                .accessibilityIdentifier("terminal-file-sidebar.toggle-hidden")
            Toggle("Show Date and Kind Columns", isOn: $showingDetails)
                .accessibilityIdentifier("terminal-file-sidebar.toggle-details")
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .medium))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(FlashTheme.secondaryText)
        .fixedSize()
        .help("File actions and display options")
        .accessibilityLabel("More File Actions")
        .accessibilityIdentifier("terminal-file-sidebar.more")
    }

    func addToPromptCommand(for items: [FlashFileBrowserItem]) -> some View {
        let revision = model.locationRevision
        return Button("Add to Prompt") {
            guard isSelectedSession, model.locationRevision == revision else { return }
            controller.addPromptReferences(items.map(\.url))
        }
        .accessibilityIdentifier("terminal-file-sidebar.add-to-prompt")
    }

    @ViewBuilder
    func directoryCommands(inContextMenu: Bool) -> some View {
        // The shell can switch directories while a menu is still on screen.
        let revision = model.locationRevision
        if let directory = model.currentDirectory {
            let suffix = inContextMenu ? " in \(directory.lastPathComponent)…" : "…"
            Button("New File\(suffix)") {
                newItem(.file, at: revision)
            }
            .disabled(model.isPerformingOperation)
            .accessibilityIdentifier("terminal-file-sidebar.new-file")

            Button("New Folder\(suffix)") {
                newItem(.folder, at: revision)
            }
            .disabled(model.isPerformingOperation)
            .accessibilityIdentifier("terminal-file-sidebar.new-folder")
        }

        Button(inContextMenu ? "Paste" : pasteTitle) {
            guard model.locationRevision == revision else { return }
            pasteFiles()
        }
        .disabled(model.currentDirectory == nil || model.isPerformingOperation)
        .accessibilityIdentifier("terminal-file-sidebar.paste")
    }

    private var directoryMenu: some View {
        let directory = model.currentDirectory
        let ancestors = model.ancestors
        return Menu {
            if let directory {
                Button("Copy Directory Path") {
                    copyPaths([directory])
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                }
            }
            if !ancestors.isEmpty {
                Divider()
                ForEach(ancestors, id: \.self) { ancestor in
                    let isRoot = ancestor == model.sessionRoot
                    Button {
                        Task { await model.navigate(to: ancestor) }
                    } label: {
                        Label(ancestor.lastPathComponent, systemImage: isRoot ? "house" : "folder")
                    }
                    .disabled(model.isLoading)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(FlashTheme.secondaryText)
                Text((showingDetails ? directory : model.sessionRoot)?.lastPathComponent ?? "Files")
                    .font(FlashTheme.font(fileNameSize, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: max(24, ceil(fileNameSize * 1.25)))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(FlashTheme.text)
        .disabled(directory == nil)
        .help(directory.map { $0.path + "\nGo to Parent Folder  ⌘↑" } ?? "Waiting for directory")
        .accessibilityLabel("Files")
        .accessibilityValue(directory?.path ?? "Waiting for directory")
        .accessibilityIdentifier("terminal-file-sidebar.directory")
    }

    /// Only the active branch is open. Cap the indentation in a narrow pane
    /// and keep every ancestor available from the directory menu.
    func projectBranch(depth: Int) -> some View {
        let ancestors = model.ancestors
        let current = model.currentDirectory
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(ancestors.indices.prefix(depth).reversed(), id: \.self) { index in
                let folder = index == 0 ? current : ancestors[index - 1]
                let parent = ancestors[index]
                Button {
                    Task { await model.navigate(to: parent) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .medium))
                            .frame(width: 16)
                        Text(folder?.lastPathComponent ?? "")
                            .font(FlashTheme.font(fileNameSize, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.leading, 8 + CGFloat(depth - index - 1) * 12)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(FlashFileBrowserButtonStyle())
                .disabled(model.isLoading)
                .help("Collapse Folder and Return to \(parent.path)")
                .accessibilityLabel("Collapse \(folder?.lastPathComponent ?? "Folder")")
                .accessibilityIdentifier("terminal-file-sidebar.ancestor.\(index)")
            }
        }
        .padding(.horizontal, 8)
    }

    var navigationBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                browserButton(
                    systemName: "chevron.left",
                    help: "Back",
                    identifier: "terminal-file-sidebar.back"
                ) {
                    Task { await model.goBack() }
                }
                .disabled(!model.canGoBack || model.isLoading || model.isPerformingOperation)

                browserButton(
                    systemName: "chevron.right",
                    help: "Forward",
                    identifier: "terminal-file-sidebar.forward"
                ) {
                    Task { await model.goForward() }
                }
                .disabled(!model.canGoForward || model.isLoading || model.isPerformingOperation)

                searchField
                    .padding(.horizontal, 2)

                if model.currentDirectory != model.sessionRoot {
                    browserButton(
                        systemName: "house",
                        help: "Working Directory",
                        identifier: "terminal-file-sidebar.root"
                    ) {
                        Task { await model.goToRoot() }
                    }
                    .disabled(model.isLoading)
                }

                browserButton(
                    systemName: "arrow.clockwise",
                    help: "Refresh",
                    identifier: "terminal-file-sidebar.refresh"
                ) {
                    Task { await model.reload() }
                }
                .disabled(model.currentDirectory == nil || model.isLoading)
            }

            if !selectedFileTypes.isEmpty {
                selectedFileTypeBar
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(FlashTheme.mutedText)
                .accessibilityHidden(true)

            TextField(
                "Filter files",
                text: $searchText,
                prompt: Text("Filter files").foregroundColor(FlashTheme.secondaryText)
            )
                .textFieldStyle(.plain)
                .font(FlashTheme.font(fileNameSize))
                .focused($focusedControl, equals: .search)
                .onExitCommand {
                    searchText = ""
                    focusedControl = .fileList
                }
                .help("Filter Files  ⌘F")
                .accessibilityLabel("Filter Files")
                .accessibilityIdentifier("terminal-file-sidebar.search")

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(FlashTheme.mutedText)
                }
                .buttonStyle(.plain)
                .help("Clear Name Filter")
                .accessibilityLabel("Clear Name Filter")
                .accessibilityIdentifier("terminal-file-sidebar.search.clear")
            }

            typeFilterMenu
        }
        .padding(.horizontal, 4)
        .frame(height: max(24, ceil(fileNameSize * 1.25)))
        .background(
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .fill(FlashTheme.field)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                .strokeBorder(
                    focusedControl == .search ? FlashTheme.accent : FlashTheme.border,
                    lineWidth: 1
                )
        )
    }

    private var typeFilterMenu: some View {
        Menu {
            if availableFileTypes.isEmpty {
                Text("No File Types")
            } else {
                ForEach(availableFileTypes) { fileType in
                    Toggle(
                        fileType.displayName,
                        isOn: fileTypeSelectionBinding(fileType)
                    )
                }
            }

            Divider()

            Button("Show All File Types") {
                controller.synchronizeFileBrowserSelectedFileTypes([])
            }
            .disabled(selectedFileTypes.isEmpty)
        } label: {
            Image(
                systemName: selectedFileTypes.isEmpty
                    ? "line.3.horizontal.decrease"
                    : "line.3.horizontal.decrease.circle.fill"
            )
            .font(.system(size: 12))
            .foregroundStyle(
                selectedFileTypes.isEmpty
                    ? FlashTheme.secondaryText
                    : FlashTheme.accent
            )
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(selectedFileTypes.isEmpty ? FlashTheme.secondaryText : FlashTheme.accent)
        .fixedSize()
        .help("Filter by File Type")
        .accessibilityLabel("Filter by File Type")
        .accessibilityValue(
            selectedFileTypes.isEmpty
                ? "All types"
                : "\(selectedFileTypes.count) selected"
        )
        .accessibilityIdentifier("terminal-file-sidebar.type-filter")
    }

    private var selectedFileTypeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(selectedFileTypes.sorted()) { fileType in
                    Button {
                        var selection = selectedFileTypes
                        selection.remove(fileType)
                        controller.synchronizeFileBrowserSelectedFileTypes(selection)
                    } label: {
                        HStack(spacing: 3) {
                            Text(fileType.displayName)
                                .lineLimit(1)
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .medium))
                        }
                        .font(FlashTheme.font(detailFontSize))
                        .foregroundStyle(FlashTheme.secondaryText)
                        .padding(.horizontal, 7)
                        .frame(height: max(20, ceil(detailFontSize * 1.25) + 2))
                        .background(
                            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                                .fill(FlashTheme.selection)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                                .strokeBorder(
                                    FlashTheme.selectionBorder,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Remove \(fileType.displayName) filter")
                    .accessibilityLabel("Remove \(fileType.displayName) filter")
                    .accessibilityIdentifier(
                        "terminal-file-sidebar.type-filter.selected.\(fileType.id)"
                    )
                }
            }
        }
        .frame(height: max(20, ceil(detailFontSize * 1.25) + 2))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected File Types")
    }

    private func fileTypeSelectionBinding(
        _ fileType: FlashFileBrowserFileType
    ) -> Binding<Bool> {
        Binding(
            get: { selectedFileTypes.contains(fileType) },
            set: { isSelected in
                var selection = selectedFileTypes
                if isSelected {
                    selection.insert(fileType)
                } else {
                    selection.remove(fileType)
                }
                controller.synchronizeFileBrowserSelectedFileTypes(selection)
            }
        )
    }

    func footer(
        visibleItems: [FlashFileBrowserItem],
        selectedItems: [FlashFileBrowserItem]
    ) -> some View {
        HStack(spacing: 6) {
            Text(creationNotice ?? footerItemCount(
                visibleItems: visibleItems,
                selectedItems: selectedItems
            ))
                .lineLimit(1)
                .font(FlashTheme.font(detailFontSize))
                .foregroundStyle(creationNotice == nil ? FlashTheme.mutedText : FlashTheme.text)
                .monospacedDigit()
                .help(creationNotice ?? "")

            Spacer()

            if model.isLoading || model.isPerformingOperation {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(
                        model.isPerformingOperation ? "Updating Files" : "Loading Files"
                    )
            }

            if !selectedItems.isEmpty {
                browserButton(
                    systemName: "doc.on.doc",
                    help: copyTitle(for: selectedItems),
                    identifier: "terminal-file-sidebar.copy"
                ) {
                    copyFiles(selectedItems)
                }
                .disabled(model.isPerformingOperation)

                browserButton(
                    systemName: "trash",
                    help: trashTitle(for: selectedItems),
                    identifier: "terminal-file-sidebar.trash"
                ) {
                    presentTrashConfirmation(for: selectedItems)
                }
                .disabled(model.isPerformingOperation)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: max(30, ceil(detailFontSize * 1.25) + 4))
        .overlay(alignment: .top) {
            FlashTheme.border.frame(height: 1)
        }
    }

    func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color(nsColor: .systemOrange))
                .accessibilityHidden(true)

            Text(message)
                .font(FlashTheme.font(detailFontSize))
                .foregroundStyle(FlashTheme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                model.clearError()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(FlashFileBrowserButtonStyle())
            .help("Dismiss Error")
            .accessibilityLabel("Dismiss Error")
        }
        .padding(10)
        .background(FlashTheme.elevatedSurface)
        .overlay(alignment: .top) {
            FlashTheme.border.frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("terminal-file-sidebar.error")
    }

    private func browserButton(
        systemName: String,
        help: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(FlashFileBrowserButtonStyle())
        .help(help)
        .accessibilityLabel(help)
        .accessibilityIdentifier(identifier)
    }

}

private struct FlashFileBrowserButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(FlashTheme.secondaryText)
            .background(
                RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                    .fill(background(isPressed: configuration.isPressed))
            )
            .opacity(isEnabled ? 1 : 0.35)
            .onHover { isHovering = $0 }
    }

    private func background(isPressed: Bool) -> Color {
        guard isEnabled else { return .clear }
        if isPressed { return FlashTheme.selection }
        return isHovering ? FlashTheme.hover : .clear
    }
}
