import AppKit
import Foundation
import SwiftUI

/// A project browser for one session's working directory.
///
/// Directory enumeration and mutations are owned by the model so this view
/// never performs filesystem I/O on the render path. Folders open in this same
/// list, keeping the terminal's right sidebar compact at every depth.
struct FlashFileBrowserSidebar: View {
    let controller: TerminalController
    let onClose: () -> Void

    @ObservedObject var sessionState: FlashFileBrowserSessionState
    @StateObject var model: FlashFileBrowserModel
    @StateObject var presentation: FlashFileBrowserPresentationStore
    @StateObject var gitModel = FlashGitChangesModel()

    private struct GitTarget: Equatable {
        let directory: URL?
        let showsChanges: Bool
    }

    @AppStorage(
        FlashFileBrowserPreferences.showingHiddenFilesKey,
        store: FlashFileBrowserPreferences.store
    ) var showingHiddenFiles = FlashFileBrowserPreferences.storedShowingHiddenFiles

    @AppStorage(
        FlashFileBrowserPreferences.showingDetailsKey,
        store: FlashFileBrowserPreferences.store
    ) var showingDetails = FlashFileBrowserPreferences.storedShowingDetails

    let fileNameSize: Double
    var detailFontSize: Double { max(9, fileNameSize - 1) }

    @State var searchText = ""
    @State var selectedItemIDs: Set<FlashFileBrowserItem.ID> = []
    @State var sortOrder = FlashFileBrowserListOrdering.defaultSortOrder
    @State var dialog: Dialog?
    @State var draftName = ""
    @State var creationNotice: String?
    @State var revealPresentation: FlashFileBrowserRevealPresentation?
    @FocusState var focusedControl: FocusTarget?

    init(
        controller: TerminalController,
        fileNameSize: Double,
        onClose: @escaping () -> Void
    ) {
        self.controller = controller
        self.fileNameSize = fileNameSize
        self.onClose = onClose
        _sessionState = ObservedObject(
            wrappedValue: controller.fileBrowserSessionState
        )
        _model = StateObject(
            wrappedValue: FlashFileBrowserModel(
                showingHiddenFiles: FlashFileBrowserPreferences.storedShowingHiddenFiles
            )
        )
        _presentation = StateObject(
            wrappedValue: FlashFileBrowserPresentationStore(
                selectedTypes: controller.fileBrowserSessionState.selectedFileTypes,
                sort: FlashFileBrowserPreferences.storedShowingDetails ? .defaultOrder : .projectOrder
            )
        )
    }

    enum Dialog: Identifiable {
        case create(FlashFileBrowserModel.NewItemKind, revision: UInt)
        case rename(FlashFileBrowserItem)
        case moveToTrash([FlashFileBrowserItem])

        var id: String {
            switch self {
            case .create(let kind, let revision):
                "new-\(kind)-\(revision)"
            case .rename(let item):
                "rename-\(item.id)"
            case .moveToTrash(let items):
                "trash-\(items.map(\.id).sorted().joined(separator: "|"))"
            }
        }
    }

    enum FocusTarget: Hashable {
        case search
        case fileList
    }

    var isSelectedSession: Bool {
        sessionState.isSelectedSession
    }

    private func addChangeToPrompt(_ url: URL) {
        guard isSelectedSession, let directory = sessionState.workingDirectoryURL,
              let surface = controller.sessionMetadata.boundSurface else { return }
        Task { @MainActor [weak surface] in
            guard await gitModel.validateReference(url, in: directory),
                  sessionState.showsChanges, isSelectedSession, sessionState.workingDirectoryURL == directory,
                  let surface, surface === controller.sessionMetadata.boundSurface else { return }
            controller.addPromptReferences([url])
        }
    }

    var selectedFileTypes: Set<FlashFileBrowserFileType> {
        sessionState.selectedFileTypes
    }

    private var presentationSort: FlashFileBrowserPresentationSort {
        showingDetails ? FlashFileBrowserListOrdering.presentationSort(from: sortOrder) : .projectOrder
    }

    private var dialogIsPresented: Binding<Bool> {
        Binding(
            get: { dialog != nil },
            set: { isPresented in
                if !isPresented { dialog = nil }
            }
        )
    }

    private var dialogTitle: String {
        switch dialog {
        case .create(let kind, _):
            kind == .folder ? "New Folder" : "New File"
        case .rename:
            "Rename Item"
        case .moveToTrash:
            "Move to Trash?"
        case nil:
            "Files"
        }
    }

    var body: some View {
        let synchronizationID = sessionState.synchronizationID
        let showingChanges = sessionState.showsChanges
        let gitTarget = GitTarget(
            directory: synchronizationID.isSelectedSession ? synchronizationID.workingDirectoryURL : nil,
            showsChanges: showingChanges
        )
        let snapshot = presentation.snapshot
        let presentedItems = snapshot.items
        let presentedSelection = presentation.presentedSelection(selectedItemIDs)
        let activeRevealPresentation = revealPresentation?.validated(
            currentDirectory: model.currentDirectory,
            snapshot: snapshot
        )

        VStack(spacing: 0) {
            sidebarTabs
            if showingChanges {
                FlashGitChangesView(fontSize: fileNameSize, model: gitModel, addToPrompt: addChangeToPrompt)
            } else {
                header(selectedItems: presentedSelection)
                navigationBar
                browserContent(
                    visibleItems: presentedItems,
                    selectedItems: presentedSelection,
                    revealPresentation: activeRevealPresentation
                )
                if let errorMessage = model.errorMessage {
                    errorBanner(errorMessage)
                }
                footer(
                    visibleItems: presentedItems,
                    selectedItems: presentedSelection
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(FlashTheme.font(fileNameSize))
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        .background(FlashTheme.sidebar)
        .task(id: gitTarget) {
            guard !Task.isCancelled else { return }
            gitModel.observe(gitTarget.directory, showsChanges: gitTarget.showsChanges)
        }
        .task(id: creationNotice) {
            guard creationNotice != nil else { return }
            do {
                try await Task.sleep(for: .seconds(4))
                creationNotice = nil
            } catch { return }
        }
        .task(id: showingChanges ? nil : synchronizationID) {
            guard !Task.isCancelled, sessionState.showsChanges == showingChanges else { return }
            if showingChanges {
                model.setDirectoryMonitoringEnabled(false)
                return
            }
            guard sessionState.synchronizationID == synchronizationID else { return }
            model.setDirectoryMonitoringEnabled(synchronizationID.isSelectedSession)
            guard synchronizationID.isSelectedSession else { return }
            let request = sessionState.revealRequest
            await model.synchronize(
                sessionID: synchronizationID.sessionID,
                directory: synchronizationID.workingDirectoryURL
            )
            guard !Task.isCancelled,
                  let request,
                  sessionState.revealRequest?.id == request.id else { return }
            await reveal(request)
        }
        .onDisappear {
            gitModel.stop()
            model.setDirectoryMonitoringEnabled(false)
        }
        .onChange(of: showingHiddenFiles) { newValue in
            creationNotice = nil
            revealPresentation = nil
            presentation.dismissReveal()
            Task {
                await model.setShowingHiddenFiles(newValue)
            }
        }
        .onChange(of: model.itemsRevision) { _ in
            presentation.setSource(
                items: model.items,
                directory: model.currentDirectory,
                sourceRevision: model.itemsRevision
            )
        }
        .onChange(of: model.currentDirectory) { directory in
            let changedPath = directory.map {
                FlashFileBrowserPathPolicy.standardized($0).path
            }
            let currentPath = model.currentDirectory.map {
                FlashFileBrowserPathPolicy.standardized($0).path
            }
            guard changedPath == currentPath else { return }
            creationNotice = nil
            if case .create = dialog { dialog = nil }
            // A reveal can finish before SwiftUI delivers this directory change.
            if revealPresentation?.directoryPath != currentPath {
                revealPresentation = nil
            }
            presentation.setDirectory(directory)
        }
        .onChange(of: searchText) { query in
            model.dismissReveal()
            revealPresentation = nil
            presentation.setSearchQuery(query)
        }
        .onChange(of: selectedFileTypes) { selectedTypes in
            model.dismissReveal()
            revealPresentation = nil
            presentation.setSelectedTypes(selectedTypes)
        }
        .onChange(of: presentationSort) { newSort in
            presentation.setSort(newSort)
        }
        .onChange(of: selectedItemIDs) { itemIDs in
            guard itemIDs == selectedItemIDs, let revealPresentation,
                  !itemIDs.contains(revealPresentation.targetItemID) else { return }
            self.revealPresentation = nil
            presentation.dismissReveal()
            model.dismissReveal()
        }
        .onChange(of: presentation.snapshotRevision) { _ in
            let reconciledSelection = presentation.snapshot.reconciledSelection(
                selectedItemIDs
            )
            if selectedItemIDs != reconciledSelection {
                selectedItemIDs = reconciledSelection
            }
        }
        .alert(dialogTitle, isPresented: dialogIsPresented) {
            switch dialog {
            case .create(let kind, let revision):
                TextField(kind == .folder ? "Folder name" : "File name", text: $draftName)
                Button("Cancel", role: .cancel) {
                    dialog = nil
                }
                Button("Create") {
                    let name = draftName
                    dialog = nil
                    creationNotice = nil
                    Task {
                        guard let url = await model.create(kind, named: name, at: revision),
                              revision == model.locationRevision else { return }
                        let hidden = !showingHiddenFiles && url.lastPathComponent.hasPrefix(".")
                        creationNotice = "Created \(url.lastPathComponent)" + (hidden ? " (hidden)" : "")
                    }
                }
                .disabled(draftName.isEmpty)
            case .rename(let item):
                TextField("New name", text: $draftName)
                Button("Cancel", role: .cancel) {
                    dialog = nil
                }
                Button("Rename") {
                    let name = draftName
                    dialog = nil
                    Task { await model.rename(item, to: name) }
                }
            case .moveToTrash(let items):
                Button("Cancel", role: .cancel) {
                    dialog = nil
                }
                Button("Move to Trash", role: .destructive) {
                    dialog = nil
                    Task { await model.moveToTrash(items) }
                }
            case nil:
                Button("OK", role: .cancel) {}
            }
        } message: {
            if case .moveToTrash(let items) = dialog {
                if items.count == 1, let item = items.first {
                    Text("“\(item.displayName)” can be recovered from the Trash.")
                } else {
                    Text("The \(items.count) selected items can be recovered from the Trash.")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(showingChanges ? "Git Changes" : "Working Directory Files")
        .accessibilityIdentifier("terminal-file-sidebar")
        .sidebarFontSizeForTesting(fileNameSize)
    }

}
