import Foundation

/// A transient request to reveal one terminal-linked filesystem entry in the
/// file browser belonging to the same session.
///
/// The UUID intentionally changes for every click so selecting the same path
/// twice still produces a new navigation request.
struct FlashFileBrowserRevealRequest: Equatable, Identifiable, Sendable {
    let id: UUID
    let lexicalURL: URL
    let workingDirectoryURL: URL?
    let expectedIdentity: FlashFilesystemIdentity?

    init(
        id: UUID = UUID(),
        lexicalURL: URL,
        workingDirectoryURL: URL? = nil,
        expectedIdentity: FlashFilesystemIdentity? = nil
    ) {
        self.id = id
        self.lexicalURL = lexicalURL.standardizedFileURL
        self.workingDirectoryURL = workingDirectoryURL?.standardizedFileURL
        self.expectedIdentity = expectedIdentity
    }
}

extension FlashFileBrowserItemIdentity {
    var filesystemIdentity: FlashFilesystemIdentity {
        .init(
            device: device,
            inode: inode,
            generation: generation,
            birthtimeSeconds: birthtimeSeconds,
            birthtimeNanoseconds: birthtimeNanoseconds
        )
    }
}
