import Foundation

/// Selection and scroll coordinates derived from the list exactly as it is
/// presented. Keeping the row calculation pure prevents sorting from sending
/// the AppKit scroller to a different item than SwiftUI selected.
struct FlashFileBrowserRevealPresentation: Equatable {
    let requestID: UUID
    let directoryPath: String
    let targetItemID: FlashFileBrowserItem.ID
    let selectedItemIDs: Set<FlashFileBrowserItem.ID>
    let rowIndex: Int

    static func resolve(
        requestID: UUID,
        target: FlashFileBrowserItem,
        in snapshot: FlashFileBrowserPresentationSnapshot
    ) -> Self? {
        guard let rowIndex = snapshot.rowByItemID[target.id],
              snapshot.items.indices.contains(rowIndex),
              snapshot.items[rowIndex].id == target.id else { return nil }

        return .init(
            requestID: requestID,
            directoryPath: FlashFileBrowserPathPolicy.standardized(
                target.url.deletingLastPathComponent()
            ).path,
            targetItemID: target.id,
            selectedItemIDs: [target.id],
            rowIndex: rowIndex
        )
    }

    /// The directory can reorder after selection but before AppKit scrolls.
    /// Resolve the row again by identity, even for the same request UUID.
    func validated(
        currentDirectory: URL?,
        snapshot: FlashFileBrowserPresentationSnapshot
    ) -> Self? {
        guard let currentDirectory,
              FlashFileBrowserPathPolicy.standardized(currentDirectory).path == directoryPath,
              let row = snapshot.rowByItemID[targetItemID],
              snapshot.items.indices.contains(row),
              snapshot.items[row].id == targetItemID else { return nil }
        guard row != rowIndex else { return self }
        return Self(requestID: requestID, directoryPath: directoryPath, targetItemID: targetItemID,
                    selectedItemIDs: selectedItemIDs, rowIndex: row)
    }
}
