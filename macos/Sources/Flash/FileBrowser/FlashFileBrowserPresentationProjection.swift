import Combine
import Foundation

/// Sort state used by the presentation projection rather than by SwiftUI's
/// render path. Keeping this value Sendable lets a large directory be sorted
/// away from the main actor.
struct FlashFileBrowserPresentationSort: Equatable, Sendable {
    enum Field: Equatable, Sendable {
        case project
        case name
        case modificationDate
    }

    enum Direction: Equatable, Sendable {
        case ascending
        case descending
    }

    static let defaultOrder = Self(
        field: .modificationDate,
        direction: .descending
    )

    static let projectOrder = Self(field: .project, direction: .ascending)

    let field: Field
    let direction: Direction
}

struct FlashFileBrowserPresentationInput: Equatable, Sendable {
    var items: [FlashFileBrowserItem]
    var sourceRevision: UInt = 0
    var directoryPath: String?
    var query: String
    var selectedTypes: Set<FlashFileBrowserFileType>
    var revealedItemID: FlashFileBrowserItem.ID?
    var sort: FlashFileBrowserPresentationSort
}

/// An immutable projection consumed directly by the SwiftUI view. The row
/// lookup keeps selection work proportional to the selected rows instead of
/// rescanning a 10k-entry directory on every unrelated view update.
struct FlashFileBrowserPresentationSnapshot: Equatable, Sendable {
    static let empty = Self(
        items: [],
        availableFileTypes: [],
        rowByItemID: [:]
    )

    let items: [FlashFileBrowserItem]
    let availableFileTypes: [FlashFileBrowserFileType]
    let rowByItemID: [FlashFileBrowserItem.ID: Int]

    func reconciledSelection(
        _ selectedIDs: Set<FlashFileBrowserItem.ID>
    ) -> Set<FlashFileBrowserItem.ID> {
        Set(selectedIDs.lazy.filter { rowByItemID[$0] != nil })
    }

    func resolveSelection(
        _ selectedIDs: Set<FlashFileBrowserItem.ID>
    ) -> [FlashFileBrowserItem]? {
        guard !selectedIDs.isEmpty, selectedIDs.count <= items.count else { return nil }
        // Select All is already in display order. Check membership because
        // a refresh may replace a file while leaving the row count unchanged.
        if selectedIDs.count == items.count {
            guard items.allSatisfy({ selectedIDs.contains($0.id) }) else { return nil }
            return items
        }

        // Sort only offsets, keeping complete item records out of the sort.
        var rows: [Int] = []
        rows.reserveCapacity(selectedIDs.count)
        for id in selectedIDs {
            guard let row = rowByItemID[id], items.indices.contains(row), items[row].id == id else { return nil }
            rows.append(row)
        }
        rows.sort()
        return rows.map { items[$0] }
    }
}

struct FlashFileBrowserPresentationProjection: Sendable {
    let snapshot: FlashFileBrowserPresentationSnapshot
    /// Source rows visited by filtering. Prepared sorting and type metadata
    /// may be reused by subsequent requests for the same source revision.
    let sourceVisitCount: Int
}

/// Pure, Sendable projection suitable for detached execution and unit tests.
enum FlashFileBrowserPresentationProjector {
    struct PreparedSource: Sendable {
        struct Row: Sendable {
            let item: FlashFileBrowserItem
            let fileType: FlashFileBrowserFileType?
        }

        let rows: [Row]
        let availableTypes: Set<FlashFileBrowserFileType>
    }

    /// Prepare only when source rows or sorting change. Filtering this order
    /// preserves the same stable comparator without sorting each search result.
    static func prepare(
        _ input: FlashFileBrowserPresentationInput,
        fileTypeResolver: (FlashFileBrowserItem) -> FlashFileBrowserFileType? = {
            FlashFileBrowserTypeFilter.fileType(for: $0)
        }
    ) -> PreparedSource {
        var types: Set<FlashFileBrowserFileType> = []
        var rows = input.items.map { item in
            let fileType = fileTypeResolver(item)
            if let fileType { types.insert(fileType) }
            return PreparedSource.Row(item: item, fileType: fileType)
        }
        rows.sort {
            isOrderedBefore($0.item, $1.item, using: input.sort)
        }
        return .init(rows: rows, availableTypes: types)
    }

    static func project(
        _ input: FlashFileBrowserPresentationInput,
        preparedSource: PreparedSource
    ) -> FlashFileBrowserPresentationProjection {
        let query = FlashFileBrowserTypeFilter.normalizedQuery(input.query)
        var items: [FlashFileBrowserItem] = []
        items.reserveCapacity(preparedSource.rows.count)

        for row in preparedSource.rows where FlashFileBrowserTypeFilter.isVisible(
            row.item,
            normalizedQuery: query,
            selectedTypes: input.selectedTypes,
            resolvedFileType: row.fileType,
            revealing: input.revealedItemID
        ) {
            items.append(row.item)
        }

        var rowByItemID: [FlashFileBrowserItem.ID: Int] = [:]
        rowByItemID.reserveCapacity(items.count)
        for (row, item) in items.enumerated() {
            rowByItemID[item.id] = row
        }

        return .init(
            snapshot: .init(
                items: items,
                availableFileTypes: preparedSource.availableTypes
                    .union(input.selectedTypes).sorted(),
                rowByItemID: rowByItemID
            ),
            sourceVisitCount: preparedSource.rows.count
        )
    }

    static func project(
        _ input: FlashFileBrowserPresentationInput,
        fileTypeResolver: (FlashFileBrowserItem) -> FlashFileBrowserFileType? = {
            FlashFileBrowserTypeFilter.fileType(for: $0)
        }
    ) -> FlashFileBrowserPresentationProjection {
        project(input, preparedSource: prepare(input, fileTypeResolver: fileTypeResolver))
    }

    private static func isOrderedBefore(
        _ lhs: FlashFileBrowserItem,
        _ rhs: FlashFileBrowserItem,
        using sort: FlashFileBrowserPresentationSort
    ) -> Bool {
        let primaryOrder: ComparisonResult
        switch sort.field {
        case .project, .name:
            if sort.field == .project, lhs.isNavigableFolder != rhs.isNavigableFolder {
                return lhs.isNavigableFolder
            }
            primaryOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
        case .modificationDate:
            primaryOrder = lhs.listModificationDateSortValue.compare(
                rhs.listModificationDateSortValue
            )
        }

        if primaryOrder != .orderedSame {
            switch sort.direction {
            case .ascending:
                return primaryOrder == .orderedAscending
            case .descending:
                return primaryOrder == .orderedDescending
            }
        }

        // Date ties retain Finder-style natural name ordering. Exact name
        // ties use the stable filesystem identity so refreshes cannot shuffle.
        let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
        if nameOrder != .orderedSame {
            return nameOrder == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}

/// Monotonic commit gate shared by immediate and debounced requests. Results
/// from an older worker request can never replace a newer projection.
struct FlashFileBrowserProjectionGeneration: Sendable {
    private(set) var current: UInt = 0

    mutating func beginRequest() -> UInt {
        current &+= 1
        return current
    }

    func accepts(_ generation: UInt) -> Bool {
        generation == current
    }
}

/// Runs CPU-bound projections away from the main actor. The presentation store
/// is the sole caller and never submits more than one projection at a time;
/// actor isolation is the execution boundary, not the request-coalescing
/// mechanism.
actor FlashFileBrowserPresentationWorker {
    typealias Projector = @Sendable (
        FlashFileBrowserPresentationInput
    ) async -> FlashFileBrowserPresentationProjection

    private let projector: Projector?
    private var preparedSource: FlashFileBrowserPresentationProjector.PreparedSource?
    private var preparationKey: PreparationKey?
    private(set) var preparationCount = 0

    init(
        projector: Projector? = nil
    ) {
        self.projector = projector
    }

    func project(
        _ input: FlashFileBrowserPresentationInput
    ) async -> FlashFileBrowserPresentationProjection? {
        guard !Task.isCancelled else { return nil }
        let projection: FlashFileBrowserPresentationProjection
        if let projector {
            projection = await projector(input)
        } else {
            let key = PreparationKey(
                sourceRevision: input.sourceRevision,
                directoryPath: input.directoryPath,
                sort: input.sort,
                localeIdentifier: Locale.current.identifier
            )
            if key != preparationKey || preparedSource == nil {
                preparedSource = FlashFileBrowserPresentationProjector.prepare(input)
                preparationKey = key
                preparationCount += 1
            }
            guard let preparedSource else { return nil }
            projection = FlashFileBrowserPresentationProjector.project(
                input,
                preparedSource: preparedSource
            )
        }
        guard !Task.isCancelled else { return nil }
        return projection
    }

    private struct PreparationKey: Equatable {
        let sourceRevision: UInt
        let directoryPath: String?
        let sort: FlashFileBrowserPresentationSort
        let localeIdentifier: String
    }
}

/// Owns the presentation pipeline independently of filesystem state. Search
/// typing is debounced; directory, type, reveal, and sort changes are projected
/// immediately. All expensive work runs outside the main actor.
@MainActor
final class FlashFileBrowserPresentationStore: ObservableObject {
    /// Keep the 10k-row payload out of SwiftUI's change-comparison path. Views
    /// observe the scalar revision and read this immutable snapshot on demand.
    private(set) var snapshot = FlashFileBrowserPresentationSnapshot.empty {
        didSet {
            cachedSelection = nil
            snapshotRevision &+= 1
        }
    }
    @Published private(set) var snapshotRevision: UInt = 0
    private var cachedSelection: (ids: Set<FlashFileBrowserItem.ID>, items: [FlashFileBrowserItem])?
    private(set) var selectionResolutionCount = 0
    private(set) var projectionStartCount = 0
    /// Diagnostic evidence for the one-replaceable-pending invariant.
    var pendingProjectionCount: Int { pendingProjection == nil ? 0 : 1 }

    private var input: FlashFileBrowserPresentationInput
    private var lastSourceRevision: UInt?
    private var generation = FlashFileBrowserProjectionGeneration()
    private var debounceTask: Task<Void, Never>?
    private var projectionTask: Task<Void, Never>?
    private var pendingProjection: UInt?
    // A reveal follows a file identity across directory refreshes. Each
    // projection still has its own generation and may only commit once.
    private struct RevealWaiter {
        let id: UInt
        let continuation: CheckedContinuation<FlashFileBrowserPresentationSnapshot?, Never>
    }
    private var revealWaiter: RevealWaiter?
    private let searchDebounceDuration: Duration
    private let worker: FlashFileBrowserPresentationWorker

    init(
        selectedTypes: Set<FlashFileBrowserFileType> = [],
        sort: FlashFileBrowserPresentationSort = .defaultOrder,
        searchDebounceDuration: Duration = .milliseconds(150),
        worker: FlashFileBrowserPresentationWorker = .init()
    ) {
        input = .init(
            items: [],
            directoryPath: nil,
            query: "",
            selectedTypes: selectedTypes,
            revealedItemID: nil,
            sort: sort
        )
        self.searchDebounceDuration = searchDebounceDuration
        self.worker = worker
    }

    deinit {
        debounceTask?.cancel()
        projectionTask?.cancel()
        revealWaiter?.continuation.resume(returning: nil)
    }

    /// Unrelated redraws reuse the selection in display order. Even a same-size
    /// snapshot can change row order, metadata or filesystem identity.
    func presentedSelection(_ ids: Set<FlashFileBrowserItem.ID>) -> [FlashFileBrowserItem] {
        guard !ids.isEmpty else {
            cachedSelection = nil
            return []
        }
        if let cachedSelection, cachedSelection.ids == ids { return cachedSelection.items }
        let items = snapshot.resolveSelection(ids) ?? []
        cachedSelection = (ids, items)
        selectionResolutionCount += 1
        return items
    }

    func setSource(
        items: [FlashFileBrowserItem],
        directory: URL?,
        sourceRevision: UInt? = nil
    ) {
        let directoryPath = normalizedDirectoryPath(directory)
        // Reveal already installed this exact source. A delayed SwiftUI
        // notification must not supersede its pending selection and scroll.
        if let sourceRevision, sourceRevision == lastSourceRevision,
           directoryPath == input.directoryPath, revealWaiter != nil {
            return
        }
        if input.directoryPath != directoryPath {
            input.revealedItemID = nil
            clearSnapshotIfNeeded()
        } else if revealWaiter != nil, let target = input.revealedItemID,
                  !items.contains(where: { $0.id == target }) {
            // If a different file took the same path, release the caller
            // immediately, even when an older sort is still blocked.
            input.revealedItemID = nil
        }
        installSource(items, directoryPath: directoryPath, sourceRevision: sourceRevision)
        scheduleImmediateProjection()
    }

    /// Invalidates rows synchronously when navigation changes directory. A
    /// delayed SwiftUI callback for a directory already installed by reveal is
    /// a no-op, so it cannot erase that reveal's newer explicit source.
    func setDirectory(_ directory: URL?) {
        let directoryPath = normalizedDirectoryPath(directory)
        guard input.directoryPath != directoryPath else { return }
        input.directoryPath = directoryPath
        input.items = []
        input.sourceRevision &+= 1
        lastSourceRevision = nil
        input.revealedItemID = nil
        clearSnapshotIfNeeded()
        scheduleImmediateProjection()
    }

    func setSearchQuery(_ query: String) {
        guard input.query != query || input.revealedItemID != nil else { return }
        input.query = query
        input.revealedItemID = nil
        scheduleDebouncedProjection()
    }

    func setSelectedTypes(_ selectedTypes: Set<FlashFileBrowserFileType>) {
        guard input.selectedTypes != selectedTypes || input.revealedItemID != nil else { return }
        input.selectedTypes = selectedTypes
        input.revealedItemID = nil
        scheduleImmediateProjection()
    }

    func setSort(_ sort: FlashFileBrowserPresentationSort) {
        guard input.sort != sort else { return }
        input.sort = sort
        scheduleImmediateProjection()
    }

    func dismissReveal() {
        guard input.revealedItemID != nil else { return }
        input.revealedItemID = nil
        scheduleImmediateProjection()
    }

    /// Wait for the latest sort of the same directory and target. A new
    /// reveal or a change to the directory or filters cancels the wait.
    func presentRevealedItem(
        _ itemID: FlashFileBrowserItem.ID,
        items: [FlashFileBrowserItem],
        directory: URL?,
        sourceRevision: UInt? = nil
    ) async -> FlashFileBrowserPresentationSnapshot? {
        let directoryPath = normalizedDirectoryPath(directory)
        if input.directoryPath != directoryPath {
            clearSnapshotIfNeeded()
        }
        installSource(items, directoryPath: directoryPath, sourceRevision: sourceRevision)
        finishReveal(nil)
        input.revealedItemID = itemID
        let requestID = beginRequest()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                revealWaiter = RevealWaiter(id: requestID, continuation: continuation)
                enqueueProjection(requestID)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelReveal(id: requestID)
            }
        }
    }

    private func finishReveal(_ result: FlashFileBrowserPresentationSnapshot?) {
        let waiter = revealWaiter
        revealWaiter = nil
        waiter?.continuation.resume(returning: result)
    }

    private func cancelReveal(id: UInt) {
        guard revealWaiter?.id == id else { return }
        input.revealedItemID = nil
        finishReveal(nil)
        // A later refresh may carry a new directory listing. Keep that work
        // scheduled, without the temporary reveal filter exception.
        if !generation.accepts(id) {
            scheduleImmediateProjection()
        } else {
            pendingProjection = nil
            _ = generation.beginRequest()
            projectionTask?.cancel()
        }
    }

    private func normalizedDirectoryPath(_ directory: URL?) -> String? {
        directory.map { FlashFileBrowserPathPolicy.standardized($0).path }
    }

    private func installSource(
        _ items: [FlashFileBrowserItem],
        directoryPath: String?,
        sourceRevision: UInt?
    ) {
        if sourceRevision == nil || sourceRevision != lastSourceRevision ||
            directoryPath != input.directoryPath {
            input.sourceRevision &+= 1
        }
        input.items = items
        input.directoryPath = directoryPath
        lastSourceRevision = sourceRevision
    }

    private func clearSnapshotIfNeeded() {
        guard snapshot != .empty else { return }
        snapshot = .empty
    }

    private func scheduleImmediateProjection() {
        enqueueProjection(beginRequest())
    }

    private func scheduleDebouncedProjection() {
        let requestGeneration = beginRequest()
        let debounceDuration = searchDebounceDuration
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: debounceDuration)
            } catch {
                return
            }
            guard !Task.isCancelled,
                  let self,
                  self.generation.accepts(requestGeneration) else { return }
            self.debounceTask = nil
            self.enqueueProjection(requestGeneration)
        }
    }

    /// Invalidates any request that has not started yet. The running projection
    /// is deliberately left alone because Swift's synchronous sort cannot be
    /// preempted; once it finishes, its generation gate rejects the stale
    /// result and the single latest pending request starts.
    private func beginRequest() -> UInt {
        debounceTask?.cancel()
        debounceTask = nil
        pendingProjection = nil
        if input.revealedItemID == nil { finishReveal(nil) }
        return generation.beginRequest()
    }

    /// At most one projection runs and one waits. Only the latest input is
    /// retained while a previous synchronous sort finishes.
    private func enqueueProjection(_ request: UInt) {
        guard projectionTask == nil else {
            pendingProjection = request
            return
        }
        projectionStartCount += 1
        let requestInput = input
        let worker = worker
        projectionTask = Task { @MainActor [weak self] in
            let projection = await worker.project(requestInput)
            guard let self else { return }
            self.projectionTask = nil
            if self.generation.accepts(request) {
                if !Task.isCancelled, let projection {
                    self.snapshot = projection.snapshot
                    if let target = self.input.revealedItemID,
                       projection.snapshot.rowByItemID[target] == nil {
                        self.input.revealedItemID = nil
                    }
                    self.finishReveal(self.input.revealedItemID == nil ? nil : projection.snapshot)
                } else {
                    self.input.revealedItemID = nil
                    self.finishReveal(nil)
                }
            }
            if let pending = self.pendingProjection {
                self.pendingProjection = nil
                self.enqueueProjection(pending)
            }
        }
    }
}
