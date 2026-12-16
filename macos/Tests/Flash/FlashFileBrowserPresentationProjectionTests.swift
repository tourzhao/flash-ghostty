import Foundation
import Testing
@testable import Ghostty

@Suite
struct FileBrowserProjectionTests {
    @Test
    func defaultDateOrderIsNewestFirstWithNaturalStableTies() {
        let newer = Date(timeIntervalSince1970: 200)
        let older = Date(timeIntervalSince1970: 100)
        let input = makeInput(items: [
            makeItem("file10.swift", inode: 1, modificationDate: newer),
            makeItem("unknown.swift", inode: 2),
            makeItem("older.swift", inode: 3, modificationDate: older),
            makeItem("file2.swift", inode: 4, modificationDate: newer),
        ])

        let result = FlashFileBrowserPresentationProjector.project(input)

        #expect(result.snapshot.items.map(\.name) == [
            "file2.swift",
            "file10.swift",
            "older.swift",
            "unknown.swift",
        ])
    }

    @Test
    func projectOrderGroupsFoldersFirstWithNaturalNames() {
        let input = makeInput(items: [
            makeItem("a.swift", inode: 1),
            makeItem("File10", inode: 2, isDirectory: true),
            makeItem("File2", inode: 3, isDirectory: true),
        ], sort: .projectOrder)

        #expect(FlashFileBrowserPresentationProjector.project(input).snapshot.items.map(\.name) == [
            "File2", "File10", "a.swift",
        ])
    }

    @Test
    func nameOrderUsesFinderStyleNumericComparisonInBothDirections() {
        let items = [
            makeItem("file10", inode: 1),
            makeItem("file2", inode: 2),
            makeItem("file1", inode: 3),
        ]
        let ascending = FlashFileBrowserPresentationProjector.project(
            makeInput(
                items: items,
                sort: .init(field: .name, direction: .ascending)
            )
        )
        let descending = FlashFileBrowserPresentationProjector.project(
            makeInput(
                items: items,
                sort: .init(field: .name, direction: .descending)
            )
        )

        #expect(ascending.snapshot.items.map(\.name) == ["file1", "file2", "file10"])
        #expect(descending.snapshot.items.map(\.name) == ["file10", "file2", "file1"])
    }

    @Test
    func filterSearchRevealAndAvailableTypesShareOneProjection() {
        let folder = makeItem("Sources", inode: 1, isDirectory: true)
        let source = makeItem("file2.swift", inode: 2)
        let otherSource = makeItem("file10.swift", inode: 3)
        let revealed = makeItem("README.md", inode: 4)
        let selectedType = FlashFileBrowserFileType(fileExtension: "swift")
        let input = makeInput(
            items: [revealed, otherSource, folder, source],
            query: "file",
            selectedTypes: [selectedType],
            revealedItemID: revealed.id,
            sort: .init(field: .name, direction: .ascending)
        )

        let result = FlashFileBrowserPresentationProjector.project(input)

        #expect(result.sourceVisitCount == input.items.count)
        #expect(result.snapshot.items.map(\.name) == [
            "file2.swift",
            "file10.swift",
            "README.md",
        ])
        #expect(result.snapshot.availableFileTypes == [
            FlashFileBrowserFileType(fileExtension: "md"),
            selectedType,
        ])
    }

    @Test
    func dismissingRevealResumesTheUnchangedQueryAndTypeSelection() {
        let selectedType = FlashFileBrowserFileType(fileExtension: "swift")
        let source = makeItem("source.swift", inode: 1)
        let target = makeItem("README.md", inode: 2)
        var input = makeInput(
            items: [source, target],
            query: "source",
            selectedTypes: [selectedType],
            revealedItemID: target.id,
            sort: .init(field: .name, direction: .ascending)
        )

        let revealed = FlashFileBrowserPresentationProjector.project(input)
        #expect(revealed.snapshot.items == [target, source])
        #expect(input.query == "source")
        #expect(input.selectedTypes == [selectedType])

        input.revealedItemID = nil
        let resumed = FlashFileBrowserPresentationProjector.project(input)
        #expect(resumed.snapshot.items == [source])
        #expect(input.query == "source")
        #expect(input.selectedTypes == [selectedType])
    }

    @Test
    func staleGenerationCannotCommitAfterANewerRequestBegins() {
        var generation = FlashFileBrowserProjectionGeneration()
        let staleRequest = generation.beginRequest()
        let currentRequest = generation.beginRequest()

        #expect(!generation.accepts(staleRequest))
        #expect(generation.accepts(currentRequest))
    }

    @Test
    func staleRowIndexCannotSelectAReplacementFile() {
        let old = makeItem("report.swift", inode: 1)
        let replacement = makeItem("report.swift", inode: 2)
        let other = makeItem("notes.txt", inode: 3)
        let snapshot = FlashFileBrowserPresentationSnapshot(
            items: [replacement, other], availableFileTypes: [],
            rowByItemID: [old.id: 0, other.id: 1]
        )
        #expect(snapshot.resolveSelection([old.id]) == nil)
        #expect(snapshot.resolveSelection([old.id, other.id]) == nil)
    }

    @Test
    func selectionUsesTheRowIndexWithoutDuplicatingItemStorage() {
        let first = makeItem("first.swift", inode: 1)
        let second = makeItem("second.swift", inode: 2)
        let projection = FlashFileBrowserPresentationProjector.project(
            makeInput(
                items: [second, first],
                sort: .init(field: .name, direction: .ascending)
            )
        )

        #expect(
            projection.snapshot.resolveSelection([second.id, first.id]) ==
                [first, second]
        )
        #expect(
            projection.snapshot.reconciledSelection([first.id, "stale-id"]) ==
                [first.id]
        )
        #expect(projection.snapshot.reconciledSelection(["stale-id"]).isEmpty)
        #expect(projection.snapshot.resolveSelection(["stale-id"]) == nil)
        #expect(projection.snapshot.resolveSelection([]) == nil)
    }

    @Test
    func selectionPreservesDisplayOrderAndRejectsAReplacedItemEvenAfterSelectAll() {
        let first = makeItem("file1", inode: 1)
        let second = makeItem("file2", inode: 2)
        let last = makeItem("file10", inode: 3)
        let replaced = makeItem("file2", inode: 4)
        let snapshot = FlashFileBrowserPresentationProjector.project(
            makeInput(items: [last, first, second], sort: .projectOrder)
        ).snapshot

        #expect(snapshot.resolveSelection([last.id, first.id]) == [first, last])
        #expect(snapshot.resolveSelection([last.id, first.id, second.id]) == snapshot.items)
        #expect(snapshot.resolveSelection([first.id, replaced.id, last.id]) == nil)
        #expect(snapshot.resolveSelection([last.id, replaced.id]) == nil)
    }

    @Test
    func tenThousandItemProjectionResolvesEachTypeOnceAndBuildsSelectionIndex() {
        let items = (0..<10_000).map { index in
            makeItem(
                "file\(index).\(index.isMultiple(of: 2) ? "swift" : "txt")",
                inode: UInt64(index + 1),
                modificationDate: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        let input = makeInput(
            items: items,
            query: "file",
            selectedTypes: [FlashFileBrowserFileType(fileExtension: "swift")]
        )

        var fileTypeResolutionCount = 0
        let result = FlashFileBrowserPresentationProjector.project(
            input,
            fileTypeResolver: { item in
                fileTypeResolutionCount += 1
                return FlashFileBrowserTypeFilter.fileType(for: item)
            }
        )

        #expect(result.sourceVisitCount == 10_000)
        #expect(fileTypeResolutionCount == 10_000)
        #expect(result.snapshot.items.count == 5_000)
        #expect(result.snapshot.rowByItemID.count == 5_000)
        #expect(result.snapshot.items.first?.name == "file9998.swift")
        #expect(result.snapshot.items.last?.name == "file0.swift")
        if let first = result.snapshot.items.first {
            #expect(result.snapshot.rowByItemID[first.id] == 0)
        }
    }

    @Test
    func tenThousandItemNameSortIndexesATypeFilteredRevealOverride() throws {
        let itemCount = 10_000
        let targetIndex = 4_321
        let selectedTypes: Set<FlashFileBrowserFileType> = [
            FlashFileBrowserFileType(fileExtension: "swift"),
        ]
        let items = (0..<itemCount).reversed().map { index in
            makeItem(
                "file\(index).\(index == targetIndex ? "md" : "swift")",
                inode: UInt64(index + 1)
            )
        }
        let target = try #require(items.first { $0.name == "file\(targetIndex).md" })
        #expect(!FlashFileBrowserTypeFilter.isVisible(
            target,
            query: "",
            selectedTypes: selectedTypes
        ))

        let result = FlashFileBrowserPresentationProjector.project(
            makeInput(
                items: items,
                selectedTypes: selectedTypes,
                revealedItemID: target.id,
                sort: .init(field: .name, direction: .ascending)
            )
        )

        #expect(result.sourceVisitCount == itemCount)
        #expect(result.snapshot.items.count == itemCount)
        #expect(result.snapshot.items.first?.name == "file0.swift")
        #expect(result.snapshot.items.last?.name == "file9999.swift")
        #expect(result.snapshot.rowByItemID[target.id] == targetIndex)
        #expect(result.snapshot.items[targetIndex] == target)
    }

    @Test
    func tableComparatorsMapToPresentationSortState() {
        #expect(
            FlashFileBrowserListOrdering.presentationSort(
                from: FlashFileBrowserListOrdering.defaultSortOrder
            ) == .defaultOrder
        )
        #expect(
            FlashFileBrowserListOrdering.presentationSort(
                from: [KeyPathComparator(\.displayName, order: .forward)]
            ) == .init(field: .name, direction: .ascending)
        )
        #expect(
            FlashFileBrowserListOrdering.presentationSort(
                from: [KeyPathComparator(\.displayName, order: .reverse)]
            ) == .init(field: .name, direction: .descending)
        )
    }

    @Test
    func cachedPreparationSurvivesQueryTypeAndRevealChanges() async throws {
        let worker = FlashFileBrowserPresentationWorker()
        let source = makeItem("file2.swift", inode: 1)
        let target = makeItem("file10.md", inode: 2)
        var input = makeInput(
            items: [target, source],
            sort: .init(field: .name, direction: .ascending)
        )
        input.sourceRevision = 1

        let initial = try #require(await worker.project(input))
        #expect(initial.snapshot.items == [source, target])
        input.query = "file2"
        let searched = try #require(await worker.project(input))
        #expect(searched.snapshot.items == [source])

        let missingType = FlashFileBrowserFileType(fileExtension: "zig")
        input.selectedTypes = [missingType]
        let filtered = try #require(await worker.project(input))
        #expect(filtered.snapshot.items.isEmpty)
        #expect(filtered.snapshot.availableFileTypes == [
            FlashFileBrowserFileType(fileExtension: "md"),
            FlashFileBrowserFileType(fileExtension: "swift"),
            missingType,
        ])

        input.revealedItemID = target.id
        let revealed = try #require(await worker.project(input))
        #expect(revealed.snapshot.items == [target])
        #expect(revealed.snapshot.rowByItemID == [target.id: 0])
        #expect(await worker.preparationCount == 1)
    }

    @Test
    func sourceAndSortChangesRebuildCachedPreparation() async throws {
        let worker = FlashFileBrowserPresentationWorker()
        let older = makeItem("file2.swift", inode: 1, modificationDate: .distantPast)
        let newer = makeItem("file10.md", inode: 2, modificationDate: .distantFuture)
        var input = makeInput(items: [older, newer])
        input.sourceRevision = 1
        let initial = try #require(await worker.project(input))
        #expect(initial.snapshot.items == [newer, older])

        input.sort = .init(field: .name, direction: .ascending)
        let sorted = try #require(await worker.project(input))
        #expect(sorted.snapshot.items == [older, newer])
        #expect(await worker.preparationCount == 2)

        let replacement = makeItem("file2.swift", inode: 3, modificationDate: .distantFuture)
        input.items = [replacement]
        input.sourceRevision = 2
        let refreshed = try #require(await worker.project(input))
        #expect(refreshed.snapshot.items == [replacement])
        #expect(refreshed.snapshot.rowByItemID[older.id] == nil)
        #expect(refreshed.snapshot.availableFileTypes == [
            FlashFileBrowserFileType(fileExtension: "swift"),
        ])
        #expect(await worker.preparationCount == 3)
    }

    private func makeInput(
        items: [FlashFileBrowserItem],
        query: String = "",
        selectedTypes: Set<FlashFileBrowserFileType> = [],
        revealedItemID: FlashFileBrowserItem.ID? = nil,
        sort: FlashFileBrowserPresentationSort = .defaultOrder
    ) -> FlashFileBrowserPresentationInput {
        .init(
            items: items,
            directoryPath: "/tmp",
            query: query,
            selectedTypes: selectedTypes,
            revealedItemID: revealedItemID,
            sort: sort
        )
    }

    private func makeItem(
        _ name: String,
        inode: UInt64,
        isDirectory: Bool = false,
        modificationDate: Date? = nil
    ) -> FlashFileBrowserItem {
        FlashFileBrowserItem(
            url: URL(fileURLWithPath: "/tmp/\(name)"),
            identity: .init(device: 1, inode: inode),
            name: name,
            isDirectory: isDirectory,
            isPackage: false,
            isSymbolicLink: false,
            isHidden: false,
            modificationDate: modificationDate
        )
    }
}

private actor AsyncProjectionProbe {
    private let projectionStarts: AsyncStream<Void>
    private let projectionStartContinuation: AsyncStream<Void>.Continuation
    private let projectionFinishes: AsyncStream<Void>
    private let projectionFinishContinuation: AsyncStream<Void>.Continuation
    private var releaseFirstWasRequested = false
    private var releaseFirstContinuation: CheckedContinuation<Void, Never>?
    private var activeProjectionCount = 0
    private var maximumActiveProjectionCount = 0
    private var queries: [String] = []
    private var firstItemNames: [String?] = []

    init() {
        let starts = AsyncStream<Void>.makeStream(bufferingPolicy: .unbounded)
        projectionStarts = starts.stream
        projectionStartContinuation = starts.continuation
        let finishes = AsyncStream<Void>.makeStream(bufferingPolicy: .unbounded)
        projectionFinishes = finishes.stream
        projectionFinishContinuation = finishes.continuation
    }

    var startedQueries: [String] {
        queries
    }

    var maximumConcurrentProjectionCount: Int {
        maximumActiveProjectionCount
    }

    var startedFirstItemNames: [String?] {
        firstItemNames
    }

    func waitForProjectionStart() async -> Bool {
        await waitForNextEvent(in: projectionStarts)
    }

    func waitForProjectionFinish() async -> Bool {
        await waitForNextEvent(in: projectionFinishes)
    }

    func releaseFirstProjection() {
        guard let releaseFirstContinuation else {
            releaseFirstWasRequested = true
            return
        }
        self.releaseFirstContinuation = nil
        releaseFirstContinuation.resume()
    }

    func project(
        _ input: FlashFileBrowserPresentationInput
    ) async -> FlashFileBrowserPresentationProjection {
        activeProjectionCount += 1
        maximumActiveProjectionCount = max(
            maximumActiveProjectionCount,
            activeProjectionCount
        )
        queries.append(input.query)
        firstItemNames.append(input.items.first?.name)
        let isFirstProjection = queries.count == 1
        projectionStartContinuation.yield()
        defer {
            activeProjectionCount -= 1
            projectionFinishContinuation.yield()
        }

        if isFirstProjection {
            await withTaskCancellationHandler {
                await waitForFirstRelease()
            } onCancel: {
                Task { await self.releaseFirstProjection() }
            }
        }
        return .init(
            snapshot: .empty,
            sourceVisitCount: input.items.count
        )
    }

    private func waitForFirstRelease() async {
        if releaseFirstWasRequested {
            releaseFirstWasRequested = false
            return
        }
        await withCheckedContinuation { continuation in
            precondition(releaseFirstContinuation == nil)
            releaseFirstContinuation = continuation
        }
    }

    private func waitForNextEvent(
        in events: AsyncStream<Void>
    ) async -> Bool {
        await withTaskGroup(of: Bool.self, returning: Bool.self) { group in
            group.addTask {
                var iterator = events.makeAsyncIterator()
                return await iterator.next() != nil
            }
            group.addTask {
                do {
                    try await Task.sleep(for: .seconds(5))
                    return false
                } catch {
                    return false
                }
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }
}

@Suite @MainActor
struct FileBrowserPresentationStoreTests {
    @Test
    func unchangedSelectionResolvesOncePerSnapshot() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Selection")
        let items = makeItems(prefix: "file", count: 1_000, identityOffset: 0, directory: directory)
        let store = FlashFileBrowserPresentationStore(sort: .projectOrder)
        _ = await store.presentRevealedItem(items[0].id, items: items, directory: directory)

        let all = Set(items.map(\.id))
        for _ in 0..<100 {
            #expect(store.presentedSelection(all).count == items.count)
        }
        #expect(store.selectionResolutionCount == 1)

        let partial: Set = [items[2].id, items[0].id]
        #expect(store.presentedSelection(partial) == [items[0], items[2]])
        #expect(store.presentedSelection(partial) == [items[0], items[2]])
        #expect(store.selectionResolutionCount == 2)
        #expect(store.presentedSelection([items[1].id, items[0].id]) == [items[0], items[1]])
        #expect(store.selectionResolutionCount == 3)

        var refreshed = items
        refreshed[1] = makeItem(items[1].name, inode: 2_000, directory: directory)
        _ = await store.presentRevealedItem(items[0].id, items: refreshed, directory: directory)
        #expect(store.presentedSelection([items[1].id, items[0].id]).isEmpty)
        #expect(store.presentedSelection(all).isEmpty)
        #expect(store.selectionResolutionCount == 5)
        #expect(store.presentedSelection([]).isEmpty)
    }

    @Test
    func duplicateRevisionWhileRevealingPreservesSelectionAndScroll() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Sharing")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(worker: .init { input in
            _ = await probe.project(input)
            return FlashFileBrowserPresentationProjector.project(input)
        })
        let target = makeItem("source.swift", inode: 1, directory: directory)
        let reveal = Task {
            await store.presentRevealedItem(
                target.id, items: [target], directory: directory, sourceRevision: 42
            )
        }
        #expect(await probe.waitForProjectionStart())
        store.setSource(items: [target], directory: directory, sourceRevision: 42)
        await probe.releaseFirstProjection()
        let snapshot = await reveal.value
        #expect(snapshot?.rowByItemID[target.id] == 0)
        #expect(store.projectionStartCount == 1)
    }

    @Test
    func revealFollowsSiblingUpdatesWhileSortingAndDismissalRestoresFilters() async throws {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Live")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(
            selectedTypes: [.init(fileExtension: "swift")],
            sort: .projectOrder,
            worker: .init { input in
                _ = await probe.project(input)
                return FlashFileBrowserPresentationProjector.project(input)
            }
        )
        let target = makeItem("README.md", inode: 1, directory: directory)
        let sibling = makeItem("a.swift", inode: 2, directory: directory)
        let reveal = Task {
            await store.presentRevealedItem(target.id, items: [target], directory: directory, sourceRevision: 1)
        }
        #expect(await probe.waitForProjectionStart())
        store.setSource(items: [sibling, target], directory: directory, sourceRevision: 2)
        store.setSource(items: [target, sibling], directory: directory, sourceRevision: 3)
        #expect(store.pendingProjectionCount == 1)
        await probe.releaseFirstProjection()
        let snapshot = await reveal.value
        #expect(snapshot?.rowByItemID[target.id] == 1)
        #expect(store.projectionStartCount == 2)

        // A subsequent request for the same root has no leaf to select.
        store.dismissReveal()
        let deadline = ContinuousClock.now + .seconds(2)
        while store.snapshot.items.count != 1 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.snapshot.items == [sibling])
    }

    @Test
    func filteringDuringRefreshCancelsTheOriginalReveal() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Filter")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(worker: .init { await probe.project($0) })
        let item = makeItem("target.swift", inode: 1, directory: directory)
        let reveal = Task {
            await store.presentRevealedItem(item.id, items: [item], directory: directory)
        }
        #expect(await probe.waitForProjectionStart())
        store.setSource(items: [item], directory: directory)
        store.setSearchQuery("unrelated")
        await probe.releaseFirstProjection()
        #expect(await reveal.value == nil)
    }

    @Test
    func revealWithTheSameSourceRevisionReusesPreparedRows() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Revision")
        let item = makeItem("file.swift", inode: 1, directory: directory)
        let worker = FlashFileBrowserPresentationWorker()
        let store = FlashFileBrowserPresentationStore(worker: worker)
        _ = await store.presentRevealedItem(
            item.id, items: [item], directory: directory, sourceRevision: 7
        )
        _ = await store.presentRevealedItem(
            item.id, items: [item], directory: directory, sourceRevision: 7
        )
        #expect(await worker.preparationCount == 1)

        let replacement = makeItem("replacement.txt", inode: 2, directory: directory)
        _ = await store.presentRevealedItem(
            replacement.id, items: [replacement], directory: directory, sourceRevision: 8
        )
        #expect(store.snapshot.items == [replacement])
        #expect(await worker.preparationCount == 2)
    }

    @Test
    func largeSourceChurnKeepsOnlyTheLatestPendingProjection() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Churn")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(
            worker: .init { await probe.project($0) }
        )

        store.setSource(
            items: makeItems(
                prefix: "refresh-0",
                count: 10_000,
                identityOffset: 0,
                directory: directory
            ),
            directory: directory
        )
        let firstStarted = await probe.waitForProjectionStart()
        #expect(firstStarted)

        for refresh in 1...8 {
            store.setSource(
                items: makeItems(
                    prefix: "refresh-\(refresh)",
                    count: 10_000,
                    identityOffset: refresh * 10_000,
                    directory: directory
                ),
                directory: directory
            )
        }

        #expect(store.projectionStartCount == 1)
        #expect(store.pendingProjectionCount == 1)

        await probe.releaseFirstProjection()
        let latestStarted = await probe.waitForProjectionStart()
        #expect(latestStarted)
        let startedFirstItemNames = await probe.startedFirstItemNames
        #expect(startedFirstItemNames == [
            "refresh-0-0",
            "refresh-8-0",
        ])
        let maximumConcurrentProjectionCount = await probe
            .maximumConcurrentProjectionCount
        #expect(maximumConcurrentProjectionCount == 1)
        #expect(store.projectionStartCount == 2)
        #expect(store.pendingProjectionCount == 0)
    }

    @Test
    func cancelledDebouncesOnlyProjectTheLatestQuery() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Debounce")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(
            searchDebounceDuration: .zero,
            worker: .init { await probe.project($0) }
        )

        store.setSource(
            items: makeItems(
                prefix: "debounce",
                count: 10_000,
                identityOffset: 0,
                directory: directory
            ),
            directory: directory
        )
        let firstStarted = await probe.waitForProjectionStart()
        #expect(firstStarted)

        for queryIndex in 0..<100 {
            store.setSearchQuery("query-\(queryIndex)")
        }
        let latestBecamePending = await waitForPendingProjection(in: store)
        #expect(latestBecamePending)
        #expect(store.projectionStartCount == 1)

        await probe.releaseFirstProjection()
        let latestStarted = await probe.waitForProjectionStart()
        #expect(latestStarted)
        let startedQueries = await probe.startedQueries
        #expect(startedQueries == ["", "query-99"])
        let maximumConcurrentProjectionCount = await probe
            .maximumConcurrentProjectionCount
        #expect(maximumConcurrentProjectionCount == 1)
        #expect(store.projectionStartCount == 2)
    }

    @Test
    func cancellingAPendingRevealDropsItWithoutStartingAnotherProjection() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Cancel")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(
            worker: .init { await probe.project($0) }
        )
        let blockingItem = makeItem(
            "blocking.swift",
            inode: 1,
            directory: directory
        )
        store.setSource(items: [blockingItem], directory: directory)
        let firstStarted = await probe.waitForProjectionStart()
        #expect(firstStarted)

        let revealTarget = makeItem(
            "reveal.swift",
            inode: 2,
            directory: directory
        )
        let revealTask = Task { @MainActor in
            await store.presentRevealedItem(
                revealTarget.id,
                items: [revealTarget],
                directory: directory
            )
        }
        let revealBecamePending = await waitForPendingProjection(in: store)
        #expect(revealBecamePending)

        revealTask.cancel()
        let revealResult = await revealTask.value
        #expect(revealResult == nil)
        #expect(store.pendingProjectionCount == 0)

        await probe.releaseFirstProjection()
        let firstFinished = await probe.waitForProjectionFinish()
        #expect(firstFinished)
        await Task.yield()
        let startedFirstItemNames = await probe.startedFirstItemNames
        #expect(startedFirstItemNames == ["blocking.swift"])
        #expect(store.projectionStartCount == 1)
    }

    @Test
    func newerSourceSupersedesAPendingRevealAndResumesItsCaller() async {
        let directory = URL(fileURLWithPath: "/tmp/Projection-Supersede")
        let probe = AsyncProjectionProbe()
        let store = FlashFileBrowserPresentationStore(
            worker: .init { await probe.project($0) }
        )
        let blockingItem = makeItem(
            "blocking.swift",
            inode: 1,
            directory: directory
        )
        store.setSource(items: [blockingItem], directory: directory)
        let firstStarted = await probe.waitForProjectionStart()
        #expect(firstStarted)

        let revealTarget = makeItem(
            "reveal.swift",
            inode: 2,
            directory: directory
        )
        let revealTask = Task { @MainActor in
            await store.presentRevealedItem(
                revealTarget.id,
                items: [revealTarget],
                directory: directory
            )
        }
        let revealBecamePending = await waitForPendingProjection(in: store)
        #expect(revealBecamePending)

        // A different inode at the original path must not inherit this reveal.
        let latestItem = makeItem(
            revealTarget.name,
            inode: 3,
            directory: directory
        )
        store.setSource(items: [latestItem], directory: directory)
        let revealResult = await revealTask.value
        #expect(revealResult == nil)
        #expect(store.pendingProjectionCount == 1)

        await probe.releaseFirstProjection()
        let latestStarted = await probe.waitForProjectionStart()
        #expect(latestStarted)
        let startedFirstItemNames = await probe.startedFirstItemNames
        #expect(startedFirstItemNames == [
            "blocking.swift",
            revealTarget.name,
        ])
        #expect(store.projectionStartCount == 2)
    }

    @Test
    func revealUsesExplicitSourceAndDelayedDirectoryCallbackCannotEraseIt() async {
        let directory = URL(fileURLWithPath: "/tmp/Reveal")
        let target = FlashFileBrowserItem(
            url: directory.appendingPathComponent("target.swift"),
            identity: .init(device: 1, inode: 1),
            name: "target.swift",
            isDirectory: false,
            isPackage: false,
            isSymbolicLink: false,
            isHidden: false,
            modificationDate: nil
        )
        let store = FlashFileBrowserPresentationStore()

        let snapshot = await store.presentRevealedItem(
            target.id,
            items: [target],
            directory: directory
        )

        #expect(snapshot?.items == [target])
        #expect(store.snapshot.items == [target])
        let projectionCount = store.projectionStartCount

        // Simulates a delayed SwiftUI currentDirectory callback for the same
        // navigation event after reveal has already installed its source.
        store.setDirectory(directory)
        #expect(store.projectionStartCount == projectionCount)
        #expect(store.snapshot.items == [target])
    }

    @Test
    func directoryChangeClearsOldRowsSynchronously() async {
        let oldDirectory = URL(fileURLWithPath: "/tmp/Old")
        let item = FlashFileBrowserItem(
            url: oldDirectory.appendingPathComponent("old.swift"),
            identity: .init(device: 1, inode: 1),
            name: "old.swift",
            isDirectory: false,
            isPackage: false,
            isSymbolicLink: false,
            isHidden: false,
            modificationDate: nil
        )
        let store = FlashFileBrowserPresentationStore()
        _ = await store.presentRevealedItem(
            item.id,
            items: [item],
            directory: oldDirectory
        )
        #expect(store.snapshotRevision == 1)

        store.setDirectory(URL(fileURLWithPath: "/tmp/New"))

        #expect(store.snapshot.items.isEmpty)
        #expect(store.snapshotRevision == 2)
    }

    private func waitForPendingProjection(
        in store: FlashFileBrowserPresentationStore
    ) async -> Bool {
        for _ in 0..<1_000 {
            if store.pendingProjectionCount == 1 { return true }
            await Task.yield()
        }
        return false
    }

    private func makeItems(
        prefix: String,
        count: Int,
        identityOffset: Int,
        directory: URL
    ) -> [FlashFileBrowserItem] {
        (0..<count).map { index in
            makeItem(
                "\(prefix)-\(index)",
                inode: UInt64(identityOffset + index + 1),
                directory: directory
            )
        }
    }

    private func makeItem(
        _ name: String,
        inode: UInt64,
        directory: URL
    ) -> FlashFileBrowserItem {
        FlashFileBrowserItem(
            url: directory.appendingPathComponent(name),
            identity: .init(device: 1, inode: inode),
            name: name,
            isDirectory: false,
            isPackage: false,
            isSymbolicLink: false,
            isHidden: false,
            modificationDate: nil
        )
    }
}
