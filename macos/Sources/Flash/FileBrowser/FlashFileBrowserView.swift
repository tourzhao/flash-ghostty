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

    @AppStorage(
        FlashFileBrowserPreferences.showingHiddenFilesKey,
        store: FlashFileBrowserPreferences.store
    ) var showingHiddenFiles = FlashFileBrowserPreferences.storedShowingHiddenFiles

    @AppStorage(
        FlashFileBrowserPreferences.showingDetailsKey,
        store: FlashFileBrowserPreferences.store
    ) var showingDetails = FlashFileBrowserPreferences.storedShowingDetails

    @AppStorage(
        TerminalSessionSidebarPreferences.sessionFontSizeKey,
        store: TerminalSessionSidebarPreferences.store
    ) var storedSessionFontSize = TerminalSessionSidebarPreferences.defaultSessionFontSize

    @State var searchText = ""
    @State var selectedItemIDs: Set<FlashFileBrowserItem.ID> = []
    @State var sortOrder = FlashFileBrowserListOrdering.defaultSortOrder
    @State var dialog: Dialog?
    @State var draftName = ""
    @State var revealPresentation: FlashFileBrowserRevealPresentation?
    @FocusState var focusedControl: FocusTarget?

    init(
        controller: TerminalController,
        onClose: @escaping () -> Void
    ) {
        self.controller = controller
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

    private var taskIdentity: String {
        let path = directoryForCurrentTask?.standardizedFileURL.path ?? "<nil>"
        let requestID = sessionState.revealRequest?.id.uuidString ?? "<none>"
        return "\(sessionState.sessionID.rawValue.uuidString)|\(path)|\(isSelectedSession)|\(requestID)"
    }

    private var directoryForCurrentTask: URL? {
        sessionState.workingDirectoryURL
    }

    var isSelectedSession: Bool {
        sessionState.isSelectedSession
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
        let snapshot = presentation.snapshot
        let presentedItems = snapshot.items
        let presentedSelection = snapshot.resolveSelection(selectedItemIDs) ?? []
        let activeRevealPresentation = revealPresentation?.validated(
            currentDirectory: model.currentDirectory,
            presentedItems: presentedItems
        )

        VStack(spacing: 0) {
            header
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(FlashTheme.font(12))
        .foregroundStyle(FlashTheme.text)
        .tint(FlashTheme.accent)
        .background(FlashTheme.sidebar)
        .task(id: taskIdentity) {
            model.setDirectoryMonitoringEnabled(isSelectedSession)
            guard isSelectedSession else { return }
            let request = sessionState.revealRequest
            await model.synchronize(
                sessionID: sessionState.sessionID,
                directory: sessionState.workingDirectoryURL
            )
            guard !Task.isCancelled,
                  let request,
                  sessionState.revealRequest?.id == request.id else { return }
            await reveal(request)
        }
        .onDisappear {
            model.setDirectoryMonitoringEnabled(false)
        }
        .onChange(of: showingHiddenFiles) { newValue in
            revealPresentation = nil
            presentation.setRevealedItemID(nil)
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
            if case .create = dialog { dialog = nil }
            revealPresentation = nil
            let changedPath = directory.map {
                FlashFileBrowserPathPolicy.standardized($0).path
            }
            let currentPath = model.currentDirectory.map {
                FlashFileBrowserPathPolicy.standardized($0).path
            }
            guard changedPath == currentPath else { return }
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
            guard let revealPresentation,
                  !itemIDs.contains(revealPresentation.targetItemID) else { return }
            self.revealPresentation = nil
            presentation.setRevealedItemID(nil)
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
                    Task { await model.create(kind, named: name, at: revision) }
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
        .accessibilityLabel("Working Directory Files")
        .accessibilityIdentifier("terminal-file-sidebar")
    }

}
