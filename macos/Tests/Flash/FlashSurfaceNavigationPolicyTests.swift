import Foundation
import Testing
@testable import Ghostty

@Suite
struct FlashSurfaceNavigationPolicyTests {
    @MainActor
    private final class BookmarkSource: FlashSurfaceBookmarkSource {
        var currentRow: UInt64 = 0
        var nextID: UInt64 = 1
        var failsCreation = false
        var creationResolution: FlashSurfaceBookmarkResolution?
        var resolutions: [UInt64: FlashSurfaceBookmarkResolution] = [:]
        var createCount = 0
        var resolveCount = 0
        var refreshCount = 0
        var scrollCount = 0
        var released: [UInt64] = []

        func createBookmark() -> UInt64 {
            createCount += 1
            guard !failsCreation else { return 0 }
            let id = nextID
            nextID += 1
            resolutions[id] = creationResolution ?? .valid(row: currentRow)
            return id
        }

        func resolveBookmark(_ bookmarkID: UInt64) -> FlashSurfaceBookmarkResolution {
            resolveCount += 1
            return resolutions[bookmarkID] ?? .invalid
        }

        func refreshBookmarks(
            _ pins: [FlashSurfacePin],
            update: (FlashSurfacePin, FlashSurfaceBookmarkStatus) -> Void
        ) {
            refreshCount += 1
            for pin in pins {
                switch resolutions[pin.bookmarkID] ?? .invalid {
                case .valid: update(pin, .valid)
                case .inactive: update(pin, .inactive)
                case .invalid:
                    releaseBookmark(pin.bookmarkID)
                    update(pin, .invalid)
                }
            }
        }

        func scrollToBookmark(_ bookmarkID: UInt64) -> Bool {
            scrollCount += 1
            guard case .valid(let row) = resolutions[bookmarkID] else { return false }
            currentRow = row
            return true
        }

        func releaseBookmark(_ bookmarkID: UInt64) {
            released.append(bookmarkID)
            resolutions[bookmarkID] = nil
        }
    }

    private func snapshot(
        total: UInt64 = 100,
        length: UInt64 = 24,
        offset: UInt64 = 20
    ) -> FlashSurfaceNavigationSnapshot {
        FlashSurfaceNavigationSnapshot(
            history: FlashSurfaceHistoryShape(total: total, length: length),
            offset: offset
        )
    }

    @Test func pinRevealIsLimitedToTheTopRightOfItsOwnPane() {
        let bounds = CGRect(x: 10, y: 20, width: 600, height: 400)
        let near = FlashSurfaceNavigationPolicy.isNearPinControl
        #expect(near(CGPoint(x: 584, y: 394), bounds))
        #expect(near(CGPoint(x: 550, y: 360), bounds))
        #expect(!near(CGPoint(x: 590, y: 40), bounds))
        #expect(!near(CGPoint(x: 40, y: 390), bounds))
        #expect(!near(CGPoint(x: 612, y: 390), bounds))
        #expect(!near(CGPoint(x: 590, y: 423), bounds))
        #expect(!near(nil, bounds))
    }

    @Test func navigationActionEncodesCoreBindingName() {
        #expect(FlashSurfaceNavigationAction.scrollToBottom.bindingAction == "scroll_to_bottom")
    }

    @Test func blockCopyPreservesOutputAndOmitsEmptyValues() {
        #expect(FlashBlockPart.command.text(command: "ls", output: "abc") == "ls")
        #expect(FlashBlockPart.output.text(command: "ls", output: "  文件\nabc") == "  文件\nabc")
        #expect(FlashBlockPart.both.text(command: "ls", output: "  文件\nabc") == "ls\n  文件\nabc")
        #expect(FlashBlockPart.output.text(command: "true", output: "") == nil)
        #expect(FlashBlockPart.both.text(command: "true", output: "") == "true")
    }

    @Test @MainActor func blockPinsShareSlotsWithoutFallingBackToViewport() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        source.resolutions[42] = .valid(row: 14)
        let result = model.addPin { 42 }
        #expect(result == .added(.init(number: 1, bookmarkID: 42, isAvailable: true)))
        #expect(model.addPin { 0 } == .unavailable)
        #expect(source.createCount == 0)
        #expect(model.scrollToPin(number: 1))
        #expect(source.currentRow == 14)
        #expect(model.addPin() == .duplicate(model.pins[0]))
    }

    @Test(arguments: [
        (UInt64(24), UInt64(0), UInt64(24), false),
        (12, 0, 24, false),
        (12, 0, 0, false),
        (100, 75, 24, true),
        (100, 76, 24, false),
        (100, 100, 24, false),
        (UInt64.max, 0, 1, true),
        (UInt64.max, UInt64.max - 1, 1, false),
    ])
    func scrollToBottomAvailability(
        total: UInt64,
        offset: UInt64,
        length: UInt64,
        enabled: Bool
    ) {
        #expect(FlashSurfaceNavigationPolicy.isScrollToBottomEnabled(
            total: total,
            offset: offset,
            length: length
        ) == enabled)
    }

    @Test func historyReportsItsExactBottomOffset() {
        #expect(FlashSurfaceHistoryShape(total: 100, length: 24).bottomOffset == 76)
        #expect(FlashSurfaceHistoryShape(total: 24, length: 24).bottomOffset == 0)
        #expect(FlashSurfaceHistoryShape(total: 12, length: 24).bottomOffset == nil)
        #expect(FlashSurfaceHistoryShape(total: 12, length: 0).bottomOffset == nil)
    }

    @Test func liveViewportIsPinnableBeforeScrollbackExists() {
        let live = snapshot(total: 24, offset: 0).presentation
        #expect(live.isPinningAvailable)
        #expect(!live.isScrollToBottomEnabled)

        let bottom = snapshot(offset: 76).presentation
        #expect(bottom.isPinningAvailable)
        #expect(!bottom.isScrollToBottomEnabled)

        let history = snapshot().presentation
        #expect(history.isPinningAvailable)
        #expect(history.isScrollToBottomEnabled)

        #expect(!FlashSurfaceNavigationSnapshot.empty.presentation.isPinningAvailable)
        #expect(!snapshot(offset: 77).presentation.isPinningAvailable)
        #expect(!snapshot(total: 12).presentation.isPinningAvailable)
    }

    @Test func pinSlotsStayStableAndReuseTheLowestAvailableNumber() {
        var state = FlashSurfacePinState()
        for number in 1...FlashSurfacePinState.maximumCount {
            #expect(state.add(bookmarkID: UInt64(number)) == .added(
                FlashSurfacePin(number: number, bookmarkID: UInt64(number), isAvailable: true)
            ))
        }
        #expect(!state.canAddPin)
        #expect(state.add(bookmarkID: 6) == .full)
        #expect(state.remove(number: 2)?.bookmarkID == 2)
        #expect(state.pins.map(\.number) == [1, 3, 4, 5])
        #expect(state.add(bookmarkID: 6) == .added(
            FlashSurfacePin(number: 2, bookmarkID: 6, isAvailable: true)
        ))
        #expect(state.pins.map(\.number) == [1, 2, 3, 4, 5])
    }

    @Test func duplicateAndInvalidHandlesDoNotChangeSlots() {
        var state = FlashSurfacePinState()
        #expect(state.add(bookmarkID: 0) == .unavailable)
        let pin = FlashSurfacePin(number: 1, bookmarkID: 9, isAvailable: true)
        #expect(state.add(bookmarkID: 9) == .added(pin))
        #expect(state.add(bookmarkID: 9) == .duplicate(pin))
        #expect(state.remove(number: 2) == nil)
        #expect(state.pins == [pin])
    }

    @Test @MainActor func idleNavigationModelSchedulesNoFrameDrain() {
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        _ = FlashSurfaceNavigationModel { drains.append($0) }
        #expect(drains.isEmpty)
    }

    @Test @MainActor func pinlessGeometryBurstDoesNotQueryTheCore() throws {
        let source = BookmarkSource()
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel(bookmarkSource: source) { drains.append($0) }
        for offset in 0..<10_000 {
            model.enqueue(snapshot(total: 20_000, offset: UInt64(offset)))
        }
        try #require(drains.count == 1)
        #expect(source.resolveCount == 0)
        drains.removeFirst()()
        #expect(model.latestSnapshot.offset == 9_999)
        #expect(source.resolveCount == 0)
        #expect(source.refreshCount == 0)
        #expect(drains.isEmpty)
    }

    @Test @MainActor func pinlessOutputAtBottomNeedsNoFrameUntilControlsChange() throws {
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel { drains.append($0) }
        model.setSnapshot(snapshot(total: 24, offset: 0))
        for offset in 1...10_000 {
            model.enqueue(snapshot(total: UInt64(offset + 24), offset: UInt64(offset)))
        }
        #expect(drains.isEmpty)
        #expect(model.latestSnapshot.offset == 10_000)

        model.enqueue(snapshot(total: 10_024, offset: 100))
        try #require(drains.count == 1)
        // The viewport returned to the bottom before the pending frame.
        model.enqueue(snapshot(total: 10_025, offset: 10_001))
        drains.removeFirst()()
        #expect(model.latestSnapshot.offset == 10_001)
        #expect(!model.presentation.isScrollToBottomEnabled)

        model.enqueue(snapshot(total: 10_025, offset: 90))
        try #require(drains.count == 1)
        drains.removeFirst()()
        #expect(model.presentation.isScrollToBottomEnabled)
        model.enqueue(snapshot(total: 10_025, offset: 80))
        #expect(drains.isEmpty)
        #expect(model.latestSnapshot.offset == 80)
    }

    @Test @MainActor func unchangedControlsStillRefreshPinsOnScroll() throws {
        let source = BookmarkSource()
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel(bookmarkSource: source) { drains.append($0) }
        model.setSnapshot(snapshot())
        _ = model.addPin()
        source.resolutions[1] = .invalid
        model.enqueue(snapshot())
        try #require(drains.count == 1)
        drains.removeFirst()()
        #expect(model.pins.isEmpty)
        #expect(source.released == [1])
    }

    @Test(arguments: [1, FlashSurfacePinState.maximumCount])
    @MainActor func scrollbarBurstValidatesPinsOnlyOncePerFrame(count: Int) throws {
        let source = BookmarkSource()
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel(bookmarkSource: source) { drains.append($0) }
        for row in 0..<count {
            source.currentRow = UInt64(row)
            _ = model.addPin()
        }
        source.resolveCount = 0
        source.refreshCount = 0
        for offset in 0..<100 {
            model.enqueue(snapshot(total: 1_000, offset: UInt64(offset)))
        }
        try #require(drains.count == 1)
        #expect(source.resolveCount == 0)
        #expect(source.refreshCount == 0)
        drains.removeFirst()()
        #expect(source.resolveCount == 0)
        #expect(source.refreshCount == 1)
        #expect(model.latestSnapshot.offset == 99)
        #expect(model.pins.count == count)
    }

    @Test @MainActor func unchangedGeometryStillUpdatesMixedPinStates() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        model.setSnapshot(snapshot())
        for row in 0..<3 {
            source.currentRow = UInt64(row)
            _ = model.addPin()
        }
        source.resolutions[1] = .inactive
        source.resolutions[2] = .invalid
        model.setSnapshot(snapshot())
        #expect(model.pins.map(\.number) == [1, 3])
        #expect(model.pins.map(\.isAvailable) == [false, true])
        source.resolutions[1] = .valid(row: 0)
        model.setSnapshot(snapshot())
        #expect(model.pins.map(\.isAvailable) == [true, true])
        #expect(source.released == [2])
    }

    @Test @MainActor func directSnapshotSupersedesPendingFrame() throws {
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel { drains.append($0) }
        model.enqueue(snapshot(offset: 10))
        model.setSnapshot(snapshot(offset: 40))
        try #require(drains.count == 1)
        drains.removeFirst()()
        #expect(model.latestSnapshot.offset == 40)
    }

    @Test @MainActor func pinCreationUsesCoreViewportInsteadOfQueuedGeometry() throws {
        let source = BookmarkSource()
        source.currentRow = 40
        var drains: [FlashSurfaceNavigationModel.FrameDrain] = []
        let model = FlashSurfaceNavigationModel(bookmarkSource: source) { drains.append($0) }
        // Leaving the live bottom queues a change to the scroll button.
        model.setSnapshot(snapshot(offset: 76))
        model.enqueue(snapshot(offset: 30))
        try #require(drains.count == 1)

        #expect(model.addPin() == .added(
            FlashSurfacePin(number: 1, bookmarkID: 1, isAvailable: true)
        ))
        source.currentRow = 70
        #expect(model.scrollToPin(number: 1))
        #expect(source.currentRow == 40)
        model.setSnapshot(snapshot(offset: 40))
        drains.removeFirst()()
        #expect(model.latestSnapshot.offset == 40)
    }

    @Test @MainActor func duplicatePositionReleasesTheUnusedCoreHandle() {
        let source = BookmarkSource()
        source.currentRow = 40
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        let pin = FlashSurfacePin(number: 1, bookmarkID: 1, isAvailable: true)
        #expect(model.addPin() == .added(pin))
        #expect(model.addPin() == .duplicate(pin))
        #expect(model.pins == [pin])
        #expect(source.released == [2])
        #expect(source.resolutions.count == 1)
    }

    @Test @MainActor func fullPinRailDoesNotAllocateAnotherHandle() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        for row in 0..<5 {
            source.currentRow = UInt64(row)
            _ = model.addPin()
        }
        #expect(model.addPin() == .full)
        #expect(source.createCount == 5)
        #expect(model.pins.count == 5)
    }

    @Test @MainActor func failedCreationKeepsExistingPins() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source.failsCreation = true
        #expect(model.addPin() == .unavailable)
        #expect(model.pins.count == 1)
        #expect(source.released.isEmpty)
    }

    @Test @MainActor func immediatelyInvalidBookmarkIsReleased() {
        let source = BookmarkSource()
        source.creationResolution = .invalid
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        #expect(model.addPin() == .unavailable)
        #expect(model.pins.isEmpty)
        #expect(source.released == [1])
    }

    @Test @MainActor func resizeAndReflowKeepPinsAndUseTheirResolvedPositions() {
        let source = BookmarkSource()
        source.currentRow = 20
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        let initial = Ghostty.SurfaceGrid.Size(columns: 80, rows: 24)
        #expect(model.updateGridSize(initial))
        #expect(!model.updateGridSize(initial))
        source.resolutions[1] = .valid(row: 35)
        #expect(model.updateGridSize(.init(columns: 40, rows: 30)))
        model.setSnapshot(snapshot(total: 80, length: 30, offset: 40))

        #expect(model.pins.count == 1)
        #expect(source.released.isEmpty)
        #expect(model.scrollToPin(number: 1))
        #expect(source.currentRow == 35)
    }

    @Test @MainActor func pruningRemovesOnlyInvalidPins() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        for row in [20, 40, 60] {
            source.currentRow = UInt64(row)
            _ = model.addPin()
        }
        source.resolutions[1] = .invalid
        source.resolutions[2] = .valid(row: 10)
        source.resolutions[3] = .valid(row: 30)
        model.setSnapshot(snapshot(total: 70, offset: 40))

        #expect(model.pins.map(\.number) == [2, 3])
        #expect(source.released == [1])
        #expect(model.scrollToPin(number: 2))
        #expect(source.currentRow == 10)
        source.currentRow = 45
        _ = model.addPin()
        #expect(model.pins.map(\.number) == [1, 2, 3])
    }

    @Test @MainActor func resetReleasesAllInvalidPinsOnce() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source.currentRow = 20
        _ = model.addPin()
        source.resolutions[1] = .invalid
        source.resolutions[2] = .invalid
        model.setSnapshot(snapshot(total: 24, offset: 0))
        model.refreshPins()
        #expect(model.pins.isEmpty)
        #expect(source.released == [1, 2])
    }

    @Test @MainActor func inactiveScreenPinsStayStoredAndDoNotMoveTheViewport() {
        let source = BookmarkSource()
        source.currentRow = 20
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source.resolutions[1] = .inactive
        source.currentRow = 70
        model.setSnapshot(snapshot(offset: 70))

        #expect(model.pins.count == 1)
        #expect(model.pins.first?.isAvailable == false)
        #expect(!model.scrollToPin(number: 1))
        #expect(source.currentRow == 70)
        #expect(source.released.isEmpty)

        source.resolutions[1] = .valid(row: 25)
        model.refreshPins()
        #expect(model.pins.first?.isAvailable == true)
        #expect(model.scrollToPin(number: 1))
        #expect(source.currentRow == 25)
    }

    @Test @MainActor func screenSwitchBetweenCreationAndResolveKeepsTheNewPin() {
        let source = BookmarkSource()
        source.creationResolution = .inactive
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        #expect(model.addPin() == .added(
            FlashSurfacePin(number: 1, bookmarkID: 1, isAvailable: false)
        ))
        #expect(source.released.isEmpty)
    }

    @Test @MainActor func clickRevalidatesPruningWithoutFallingBackToBottom() {
        let source = BookmarkSource()
        source.currentRow = 20
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source.resolutions[1] = .invalid
        source.currentRow = 60

        #expect(!model.scrollToPin(number: 1))
        #expect(source.currentRow == 60)
        #expect(model.pins.isEmpty)
        #expect(source.released == [1])
        #expect(!model.scrollToPin(number: 1))
        #expect(source.scrollCount == 1)
    }

    @Test @MainActor func removingPinsReleasesHandlesExactlyOnce() {
        let source = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source.currentRow = 20
        _ = model.addPin()
        model.removePin(number: 1)
        model.removePin(number: 1)
        model.removeAllPins()
        model.removeAllPins()
        #expect(source.released == [1, 2])
        #expect(model.pins.isEmpty)
    }

    @Test @MainActor func rebindingSameSurfacePreservesPinsButNewSurfaceReleasesThem() {
        let original = BookmarkSource()
        let replacement = BookmarkSource()
        let model = FlashSurfaceNavigationModel(bookmarkSource: original)
        _ = model.addPin()
        model.bindBookmarkSource(original)
        #expect(model.pins.count == 1)
        #expect(original.released.isEmpty)
        model.bindBookmarkSource(replacement)
        #expect(model.pins.isEmpty)
        #expect(original.released == [1])
        #expect(model.addPin() == .added(
            FlashSurfacePin(number: 1, bookmarkID: 1, isAvailable: true)
        ))
    }

    @Test @MainActor func navigationModelDoesNotKeepAClosedSurfaceAlive() {
        var source: BookmarkSource? = BookmarkSource()
        weak var weakSource = source
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        source = nil

        #expect(weakSource == nil)
        #expect(!model.scrollToPin(number: 1))
        model.refreshPins()
        #expect(model.pins.isEmpty)
        #expect(model.addPin() == .unavailable)
    }

    @Test @MainActor func outputGrowthKeepsPinsWithoutUpdatingTheirHandles() {
        let source = BookmarkSource()
        source.currentRow = 20
        let model = FlashSurfaceNavigationModel(bookmarkSource: source)
        _ = model.addPin()
        model.setSnapshot(snapshot(total: 120, offset: 40))
        #expect(model.pins.first?.bookmarkID == 1)
        #expect(source.createCount == 1)
        #expect(source.released.isEmpty)
        #expect(model.scrollToPin(number: 1))
        #expect(source.currentRow == 20)
    }
}
