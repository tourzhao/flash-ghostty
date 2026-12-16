import AppKit
import Testing
@testable import Ghostty

@Suite(.serialized) @MainActor
struct SessionWindowLifecycleTests {
    @Test func presentingSelectedBackgroundTabRaisesItWithoutChangingMembership() async {
        let fixture = PresentationFixture()

        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        #expect(fixture.first.presentationCount == 0)
        await nextMainQueueTurn()

        #expect(fixture.first.presentationCount == 1)
        #expect(fixture.first.becameKey)
        #expect(fixture.group.selectionWrites == 0)
        #expect(fixture.group.windows == [fixture.first, fixture.second])
    }

    @Test func presentingMinimizedSelectedTabRestoresBeforeRaisingIt() async {
        let fixture = PresentationFixture()
        fixture.first.minimized = true

        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        await nextMainQueueTurn()

        #expect(fixture.first.presentationEvents == ["deminiaturize", "present"])
        #expect(!fixture.first.isMiniaturized)
        #expect(fixture.first.becameKey)
    }

    @Test func presentationWaitsForDeferredNativeSelection() async {
        let fixture = PresentationFixture()
        fixture.group.defersSelection = true

        var paneFocusCount = 0
        let accepted = fixture.adapter.presentSession(fixture.secondID, in: fixture.group) {
            paneFocusCount += 1
            #expect(fixture.second.becameKey)
        }
        #expect(accepted)
        await nextMainQueueTurn()
        #expect(paneFocusCount == 0)
        #expect(fixture.first.presentationCount == 0)
        #expect(fixture.second.presentationCount == 0)

        fixture.group.confirmSelection(fixture.second)
        _ = fixture.adapter.reconcile(fixture.group)
        await nextMainQueueTurn()

        #expect(fixture.second.presentationCount == 1)
        #expect(paneFocusCount == 1)
        #expect(fixture.group.windows == [fixture.first, fixture.second])
        #expect(fixture.workspace.selectedSessionID == fixture.secondID)
    }

    @Test func incompleteGroupCannotPresentUntilReconciled() async {
        let fixture = PresentationFixture()
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        fixture.group.members = [fixture.first]
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 0)

        fixture.group.members = [fixture.first, fixture.second]
        _ = fixture.adapter.reconcile(fixture.group)
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 1)
    }

    @Test func newerSelectionCancelsPendingPresentation() async {
        let fixture = PresentationFixture()
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        #expect(fixture.adapter.selectSession(fixture.secondID, in: fixture.group))
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 0)
        #expect(fixture.second.presentationCount == 0)
    }

    @Test func lateNativeConfirmationCannotReviveSupersededRequest() async {
        let fixture = PresentationFixture()
        fixture.group.defersSelection = true
        let accepted = fixture.adapter.presentSession(fixture.secondID, in: fixture.group) {
            Issue.record("A superseded request must not move focus to its old split")
        }
        #expect(accepted)
        await nextMainQueueTurn()

        #expect(fixture.adapter.selectSession(fixture.firstID, in: fixture.group))
        fixture.group.confirmSelection(fixture.second)
        _ = fixture.adapter.reconcile(fixture.group)
        await nextMainQueueTurn()
        #expect(fixture.second.presentationCount == 0)
    }

    @Test func presentingAnotherWorkspaceSupersedesDeferredFocus() async {
        let firstWorkspace = PresentationFixture()
        let secondWorkspace = PresentationFixture()
        firstWorkspace.group.defersSelection = true
        #expect(firstWorkspace.adapter.presentSession(firstWorkspace.secondID, in: firstWorkspace.group))
        #expect(secondWorkspace.adapter.presentSession(secondWorkspace.firstID, in: secondWorkspace.group))

        firstWorkspace.group.confirmSelection(firstWorkspace.second)
        _ = firstWorkspace.adapter.reconcile(firstWorkspace.group)
        await nextMainQueueTurn()
        #expect(firstWorkspace.second.presentationCount == 0)
        #expect(secondWorkspace.first.presentationCount == 1)
    }

    @Test func presentingStandaloneWindowSupersedesDeferredTabFocus() async {
        let fixture = PresentationFixture()
        let standalone = PresentationWindow()
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        NativeTabGroupAdapter.presentStandaloneWindow(standalone)
        await nextMainQueueTurn()

        #expect(standalone.presentationCount == 1)
        #expect(fixture.first.presentationCount == 0)
    }

    @Test func transferringSessionCancelsOldWorkspacePresentation() async {
        let fixture = PresentationFixture()
        let destination = NativeTabGroupAdapter(workspace: SessionWorkspace())
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        #expect(fixture.adapter.transferSession(
            fixture.firstID,
            window: fixture.first,
            to: destination
        ))
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 0)
    }

    @Test func nativeGroupTransitionDuringDeminiaturizationDefersOrdering() async {
        let fixture = PresentationFixture()
        fixture.first.minimized = true
        fixture.first.onDeminiaturize = { fixture.group.members = [fixture.first] }
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 0)

        fixture.group.members = [fixture.first, fixture.second]
        _ = fixture.adapter.reconcile(fixture.group)
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 1)
        fixture.first.onDeminiaturize = nil
    }

    @Test func closingSessionCancelsPendingPresentation() async {
        let fixture = PresentationFixture()
        #expect(fixture.adapter.presentSession(fixture.firstID, in: fixture.group))
        #expect(fixture.adapter.unregisterSession(fixture.firstID))
        await nextMainQueueTurn()
        #expect(fixture.first.presentationCount == 0)
    }

    @Test func groupRedoSurvivesOriginalControllerReleaseAndClosesOnlyRestorations() {
        let undoManager = ExpiringUndoManager()
        undoManager.groupsByEvent = false
        let applicationOwner = NSObject()
        var original: ClosedController? = ClosedController(undoManager: undoManager)
        weak var releasedController = original
        let restorations = SessionUndoRestorationSet<RestoredSession>()
        var liveSessions: [RestoredSession] = []
        var redoIDs: [Int] = []

        undoManager.beginUndoGrouping()
        for id in [1, 2] {
            // Individual close actions use the application as their weak undo
            // target and deliberately delegate redo to the group coordinator.
            undoManager.registerUndo(withTarget: applicationOwner, expiresAfter: .seconds(60)) { _ in
                let restored = RestoredSession(id: id)
                liveSessions.append(restored)
                restorations.insert(restored)
            }
        }
        restorations.registerUndo(
            withOwner: applicationOwner,
            in: undoManager,
            expiresAfter: .seconds(60),
            afterRestore: { [weak original] in _ = original },
            redo: { restored in
                redoIDs = restored.map(\.id).sorted()
                liveSessions.removeAll { session in restored.contains { $0 === session } }
            }
        )
        undoManager.endUndoGrouping()
        original = nil
        #expect(releasedController == nil)

        undoManager.undo()
        #expect(liveSessions.map(\.id).sorted() == [1, 2])
        #expect(undoManager.canRedo)

        // New sessions created after undo were not part of the close request.
        liveSessions.append(RestoredSession(id: 3))
        undoManager.redo()
        #expect(redoIDs == [1, 2])
        #expect(liveSessions.map(\.id) == [3])
        undoManager.removeAllActions()
    }

    @Test func immediateRedoCancelsDeferredRestorationFocus() async {
        let undoManager = ExpiringUndoManager()
        undoManager.groupsByEvent = false
        let applicationOwner = NSObject()
        let restorations = SessionUndoRestorationSet<RestoredSession>()
        let stillRetainedAfterClose = RestoredSession(id: 1)
        var presentationCount = 0
        var didClose = false

        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: applicationOwner, expiresAfter: .seconds(60)) { _ in
            restorations.insert(stillRetainedAfterClose)
        }
        restorations.registerUndo(
            withOwner: applicationOwner,
            in: undoManager,
            expiresAfter: .seconds(60),
            afterRestore: { presentationCount += 1 },
            redo: { _ in didClose = true }
        )
        undoManager.endUndoGrouping()

        undoManager.undo()
        undoManager.redo()
        await nextMainQueueTurn()
        #expect(didClose)
        #expect(restorations.liveValues.count == 1)
        #expect(presentationCount == 0)
        undoManager.removeAllActions()
    }

    private func nextMainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

@MainActor
private struct PresentationFixture {
    let firstID = SessionWorkspace.SessionID()
    let secondID = SessionWorkspace.SessionID()
    let first = PresentationWindow()
    let second = PresentationWindow()
    let group = PresentationTabGroup()
    let workspace: SessionWorkspace
    let adapter: NativeTabGroupAdapter

    init() {
        workspace = SessionWorkspace(sessionIDs: [firstID, secondID], selectedSessionID: firstID)
        adapter = NativeTabGroupAdapter(workspace: workspace)
        group.members = [first, second]
        group.confirmSelection(first)
        _ = adapter.register(first, as: firstID)
        _ = adapter.register(second, as: secondID)
    }
}

/// Record AppKit presentation effects without displaying test windows.
@MainActor
private final class PresentationWindow: NSWindow {
    var presentationEvents: [String] = []
    var minimized = false
    var becameKey = false
    var onDeminiaturize: (() -> Void)?
    var presentationCount: Int { presentationEvents.filter { $0 == "present" }.count }

    init() {
        super.init(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)
    }

    override var isMiniaturized: Bool { minimized }

    override func deminiaturize(_ sender: Any?) {
        minimized = false
        presentationEvents.append("deminiaturize")
        onDeminiaturize?()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        becameKey = true
        presentationEvents.append("present")
    }
}

/// Model AppKit's accepted setter preceding its selectedWindow getter update.
@MainActor
private final class PresentationTabGroup: NativeTabGroupSelecting {
    var members: [NSWindow] = []
    var defersSelection = false
    var selectionWrites = 0
    private var confirmedSelection: NSWindow?

    var windows: [NSWindow] { members }
    var selectedWindow: NSWindow? {
        get { confirmedSelection }
        set {
            selectionWrites += 1
            if !defersSelection { confirmedSelection = newValue }
        }
    }

    func confirmSelection(_ window: NSWindow) {
        confirmedSelection = window
    }

    func selectWindowSafely(_ window: NSWindow) -> Bool {
        guard members.contains(where: { $0 === window }) else { return false }
        selectedWindow = window
        return true
    }
}

private final class ClosedController {
    let undoManager: ExpiringUndoManager

    init(undoManager: ExpiringUndoManager) {
        self.undoManager = undoManager
    }

    deinit {
        undoManager.removeAllActions(withTarget: self)
    }
}

private final class RestoredSession {
    let id: Int

    init(id: Int) {
        self.id = id
    }
}
