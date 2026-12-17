import Combine
import Foundation

/// Narrow, session-owned state consumed by the file-browser sidebar.
///
/// Keeping this separate from `TerminalController` prevents terminal title,
/// process, and activity updates from invalidating a potentially large file
/// list. It also gives reveal requests an explicit directory lifecycle: a
/// reveal keeps its originating working directory until a later terminal CWD
/// update, even if split focus changed before the menu action completed.
@MainActor
final class FlashFileBrowserSessionState: ObservableObject {
    /// A reveal starts one synchronization. Keep its ID after consuming the
    /// request so acknowledgement alone cannot restart the sidebar task and
    /// clear a reveal error with another directory read.
    struct SynchronizationID: Equatable, Sendable {
        let sessionID: SessionWorkspace.SessionID
        var workingDirectoryURL: URL?
        var isSelectedSession: Bool
        let latestRevealID: UUID?
    }

    @Published private(set) var synchronizationID: SynchronizationID
    @Published private(set) var selectedFileTypes: Set<FlashFileBrowserFileType>
    @Published var showsChanges = false
    private(set) var revealRequest: FlashFileBrowserRevealRequest?

    var workingDirectoryURL: URL? { synchronizationID.workingDirectoryURL }
    var isSelectedSession: Bool { synchronizationID.isSelectedSession }

    private var terminalWorkingDirectoryURL: URL?
    private var hasDeferredTerminalDirectoryUpdate = false

    init(
        sessionID: SessionWorkspace.SessionID,
        workingDirectoryURL: URL? = nil,
        selectedFileTypes: Set<FlashFileBrowserFileType> = [],
        isSelectedSession: Bool = true
    ) {
        let directory = Self.normalized(workingDirectoryURL)
        self.terminalWorkingDirectoryURL = directory
        self.synchronizationID = SynchronizationID(
            sessionID: sessionID,
            workingDirectoryURL: directory,
            isSelectedSession: isSelectedSession,
            latestRevealID: nil
        )
        self.selectedFileTypes = selectedFileTypes
    }

    func synchronizeTerminalWorkingDirectory(_ directory: URL?) {
        let directory = Self.normalized(directory)
        guard terminalWorkingDirectoryURL != directory else { return }
        terminalWorkingDirectoryURL = directory

        // Finish the current reveal before rebinding its filesystem root,
        // then apply the latest terminal update received during that reveal.
        guard revealRequest == nil else {
            hasDeferredTerminalDirectoryUpdate = true
            return
        }
        if workingDirectoryURL != directory {
            synchronizationID.workingDirectoryURL = directory
        }
    }

    func synchronizeSelection(_ isSelected: Bool) {
        guard isSelectedSession != isSelected else { return }
        synchronizationID.isSelectedSession = isSelected
    }

    func synchronizeSelectedFileTypes(
        _ selectedTypes: Set<FlashFileBrowserFileType>
    ) -> Bool {
        guard selectedFileTypes != selectedTypes else { return false }
        selectedFileTypes = selectedTypes
        return true
    }

    func requestReveal(
        _ lexicalURL: URL,
        workingDirectoryURL: URL?,
        expectedIdentity: FlashFilesystemIdentity? = nil
    ) {
        let request = FlashFileBrowserRevealRequest(
            lexicalURL: lexicalURL,
            workingDirectoryURL: workingDirectoryURL,
            expectedIdentity: expectedIdentity
        )
        hasDeferredTerminalDirectoryUpdate = false
        showsChanges = false
        revealRequest = request
        synchronizationID = SynchronizationID(
            sessionID: synchronizationID.sessionID,
            workingDirectoryURL: Self.normalized(request.workingDirectoryURL) ?? terminalWorkingDirectoryURL,
            isSelectedSession: isSelectedSession,
            latestRevealID: request.id
        )
    }

    func acknowledgeRevealRequest(_ requestID: UUID) {
        guard revealRequest?.id == requestID else { return }
        revealRequest = nil
        guard hasDeferredTerminalDirectoryUpdate else { return }
        hasDeferredTerminalDirectoryUpdate = false
        if workingDirectoryURL != terminalWorkingDirectoryURL {
            synchronizationID.workingDirectoryURL = terminalWorkingDirectoryURL
        }
    }

    private static func normalized(_ directory: URL?) -> URL? {
        guard let directory, directory.isFileURL else { return directory }
        return FlashFileBrowserPathPolicy.standardized(directory)
    }
}
