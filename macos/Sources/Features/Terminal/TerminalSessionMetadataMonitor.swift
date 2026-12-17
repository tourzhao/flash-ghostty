import Combine
import Foundation
import GhosttyKit

/// `CachedValue` protects its fetch/cache state with an `NSLock`, and the
/// underlying Ghostty text API protects renderer state with its own mutex.
/// This narrow wrapper also keeps the AppKit view (and therefore libghostty's
/// unretained userdata) alive until the read is handed back to the main actor.
private final class TerminalSessionVisibleContentsSource: @unchecked Sendable {
    private static let analysisCache = SessionVisibleContentsAnalysisCache()
    private let owner: Ghostty.SurfaceView
    private let surfaceID: UUID
    private let value: CachedValue<String>

    init(_ owner: Ghostty.SurfaceView) {
        self.owner = owner
        self.surfaceID = owner.id
        self.value = owner.cachedActiveScreenContents
    }

    func analyze(tool: TerminalSessionTool) -> TerminalSessionVisibleContentsAnalysis {
        withExtendedLifetime(owner) {
            Self.analysisCache.analyze(surfaceID: surfaceID, tool: tool, contents: value.get())
        }
    }
}

/// Lets a surface/tool generation invalidate a queued read before it reaches
/// the renderer lock. A cancellation that races after `isCancelled` is checked
/// can still enter `read`; the result is rejected again on the main actor.
private final class TerminalSessionVisibleContentsReadTicket: @unchecked Sendable {
    let requestID: UInt
    private let lock = NSLock()
    private var cancelled = false

    init(requestID: UInt) {
        self.requestID = requestID
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// The event-driven surface values owned by a metadata binding. Keeping this
/// seam narrower than `Ghostty.SurfaceView` lets the binding lifecycle be
/// tested without starting a terminal process.
@MainActor
protocol TerminalSessionMetadataBindingSource: AnyObject {
    var sessionMetadataSurface: Ghostty.SurfaceView? { get }
    var sessionMetadataSurfaceID: UUID? { get }
    var sessionMetadataForegroundPID: Int32? { get }
    var sessionMetadataProgressProcessID: Int32? { get }
    var sessionMetadataTitlePublisher: AnyPublisher<String, Never> { get }
    var sessionMetadataBellPublisher: AnyPublisher<Bool, Never> { get }
    var sessionMetadataFontSizePublisher: AnyPublisher<Double?, Never> { get }
    var sessionMetadataProgressPublisher:
        AnyPublisher<Ghostty.Action.ProgressReport?, Never> { get }
    var sessionMetadataWorkingDirectoryPublisher:
        AnyPublisher<String?, Never> { get }
}

extension TerminalSessionMetadataBindingSource {
    var sessionMetadataFontSizePublisher: AnyPublisher<Double?, Never> {
        sessionMetadataSurface?.fontSizePoints.eraseToAnyPublisher() ?? Just(nil).eraseToAnyPublisher()
    }

    var sessionMetadataSurfaceID: UUID? { sessionMetadataSurface?.id }
    var sessionMetadataForegroundPID: Int32? {
        sessionMetadataSurface?.surfaceModel?.foregroundPID.flatMap { Int32(exactly: $0) }
    }
    var sessionMetadataProgressProcessID: Int32? { sessionMetadataSurface?.progressReportProcessID }
}

extension Ghostty.SurfaceView: TerminalSessionMetadataBindingSource {
    var sessionMetadataSurface: Ghostty.SurfaceView? { self }
    var sessionMetadataTitlePublisher: AnyPublisher<String, Never> {
        $title.eraseToAnyPublisher()
    }
    var sessionMetadataBellPublisher: AnyPublisher<Bool, Never> {
        $bell.eraseToAnyPublisher()
    }
    var sessionMetadataProgressPublisher:
        AnyPublisher<Ghostty.Action.ProgressReport?, Never> {
        $progressReport.eraseToAnyPublisher()
    }
    var sessionMetadataWorkingDirectoryPublisher:
        AnyPublisher<String?, Never> {
        $pwd.eraseToAnyPublisher()
    }
}

/// Owns the live metadata for one terminal session independently of window and
/// sidebar presentation. AppKit controllers bind a logical surface and relay
/// title changes; provider detection and process discovery stay in this model.
@MainActor
final class TerminalSessionMetadataMonitor: ObservableObject {
    typealias ProcessLookup = @MainActor (
        Int32, @escaping @MainActor @Sendable (String?) -> Void
    ) -> Void

    // Raw PTY updates still reach the controller, but spinner frames should
    // only invalidate sidebar rows when their displayed state changes.
    private(set) var dynamicTitle = "" {
        didSet {
            if processTool == nil { detectedTool = .detect(fromDynamicTitle: dynamicTitle) }
        }
    }
    private(set) var foregroundProcessName: String? {
        didSet {
            processTool = .foregroundTool(for: foregroundProcessName)
            detectedTool = processTool ?? .detect(fromDynamicTitle: dynamicTitle)
        }
    }
    private var processTool: TerminalSessionTool?
    private var detectedTool: TerminalSessionTool = .terminal
    @Published private(set) var tool: TerminalSessionTool = .terminal
    @Published private(set) var activityStatus: TerminalSessionActivityStatus = .ready
    @Published private(set) var activitySnapshot = TerminalSessionActivitySnapshot(
        tool: .terminal,
        status: .ready
    )
    @Published private(set) var lastInstruction: String?
    @Published private(set) var workingDirectory: URL?

    /// Timelines read this once a minute. Do not invalidate the full row for
    /// each title animation or progress update while it already says "now".
    private(set) var lastActivity = Date()

    func recordActivity(at date: Date = Date()) {
        if date.timeIntervalSince(lastActivity) >= 60 { objectWillChange.send() }
        lastActivity = date
    }

    // Only the active window's chrome needs the bound pane's text size.
    // Publishing this through objectWillChange would invalidate every session row.
    let fontSizePoints = CurrentValueSubject<Double?, Never>(nil)

    private static let processLookupQueue = DispatchQueue(
        label: "com.flashghostty.session-metadata.process-lookup",
        qos: .utility,
        attributes: .concurrent
    )
    private static let sharedProcessLookup = SessionProcessLookupCoalescer(lookup: startProcessLookup)
    /// Renderer-backed active-screen reads and their string scans are deliberately
    /// serialized away from the main actor. Serializing also prevents one
    /// scheduler tick from making every session contend for renderer locks at
    /// the same time.
    private static let visibleContentsQueue = DispatchQueue(
        label: "com.flashghostty.session-metadata.visible-contents",
        qos: .utility
    )

    private weak var bindingSource: (any TerminalSessionMetadataBindingSource)?
    private weak var surface: Ghostty.SurfaceView?
    private var surfaceCancellables: Set<AnyCancellable> = []
    /// Cancellation prevents future publisher delivery; the generation also
    /// rejects a callback already queued when the source is rebound or cleared.
    private var bindingGeneration: UInt = 0
    private var progressReport: Ghostty.Action.ProgressReport?
    private var titleRevision: UInt = 0
    private var progressTitleRevision: UInt?
    private var lastInstructions = SessionInstructionStore()
    private var instructionCaptureGeneration: UInt = 0
    private var processLookupGeneration: UInt = 0
    private var processLookupIsInFlight = false
    private var processLookupThrottle = SessionProcessLookupThrottle()
    private var acceptedProcessID: Int32?
    private var pendingProcessActivity: SessionPendingProcessActivity?
    private let lookupProcess: ProcessLookup
    private let capturesInstructions: Bool
    private let now: () -> TimeInterval
    private var claudeVisibleContentsAnalysis: TerminalSessionVisibleContentsAnalysis?
    private var lastClaudeVisibleContentsRefreshUptime: TimeInterval?
    private var visibleContentsReadGeneration: UInt = 0
    private var claudeRequestState = SessionContentsRequestState()
    private var codexRequestState = SessionContentsRequestState()
    private var claudeReadTicket: TerminalSessionVisibleContentsReadTicket?
    private var codexReadTicket: TerminalSessionVisibleContentsReadTicket?
    private var visibleContentsTrailingRefresh: DispatchWorkItem?
    private var deferredInstructionCapture = DeferredInstructionCaptureState()
    private var refreshThrottle = SessionMetadataRefreshThrottle()
    /// Remain registered while suspended without keeping the timer running.
    weak var refreshScheduler: TerminalSessionMetadataRefreshScheduler?

    init(
        processLookup: ProcessLookup? = nil,
        capturesInstructions: Bool = true,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.lookupProcess = processLookup ?? { processID, completion in
            Self.sharedProcessLookup.request(processID, completion: completion)
        }
        self.capturesInstructions = capturesInstructions
        self.now = now
    }

    private static func startProcessLookup(
        _ processID: Int32,
        completion: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        processLookupQueue.async {
            let name = TerminalSessionProcessResolver.foregroundProcessName(startingAt: processID)
            DispatchQueue.main.async { completion(name) }
        }
    }

    // Sample once per event or timer tick. Asynchronous completions must take
    // a fresh sample before attributing their results to the current binding.
    private struct ProcessSample {
        let generation: UInt
        let surfaceID: UUID?
        let processID: Int32?

        func awaitsIdentity(acceptedProcessID: Int32?) -> Bool {
            surfaceID != nil && (processID == nil || processID != acceptedProcessID)
        }
    }

    private var currentProcess: ProcessSample {
        ProcessSample(
            generation: processLookupGeneration,
            surfaceID: bindingSource?.sessionMetadataSurfaceID,
            processID: bindingSource?.sessionMetadataForegroundPID
        )
    }

    var boundSurface: Ghostty.SurfaceView? { surface }
    var requiresPeriodicRefresh: Bool {
        refreshThrottle.mode != .suspended
    }

    /// Bind to the best live surface from the controller's logical split tree.
    /// Transient focus loss preserves the previous valid source; removal from
    /// the tree clears it immediately.
    func bind(
        to requestedSurface: Ghostty.SurfaceView?,
        preserving previousSurface: Ghostty.SurfaceView?,
        contains: (Ghostty.SurfaceView) -> Bool,
        titleDidChange: @escaping (_ title: String, _ bell: Bool) -> Void
    ) {
        bindMetadataSource(
            to: requestedSurface,
            preserving: previousSurface,
            contains: { source in
                guard let surface = source as? Ghostty.SurfaceView else {
                    return false
                }
                return contains(surface)
            },
            titleDidChange: titleDidChange
        )
    }

    func bindMetadataSource(
        to requestedSource: (any TerminalSessionMetadataBindingSource)?,
        preserving previousSource: (any TerminalSessionMetadataBindingSource)?,
        contains: (any TerminalSessionMetadataBindingSource) -> Bool,
        titleDidChange: @escaping (_ title: String, _ bell: Bool) -> Void
    ) {
        let candidates = [requestedSource, bindingSource, previousSource]
        guard let nextSource = candidates.compactMap({ $0 }).first(where: contains) else {
            clear(titleDidChange: titleDidChange)
            return
        }

        guard nextSource !== bindingSource || surfaceCancellables.isEmpty else {
            return
        }

        bindingGeneration &+= 1
        let generation = bindingGeneration
        surfaceCancellables = []
        bindingSource = nextSource
        surface = nextSource.sessionMetadataSurface
        instructionCaptureGeneration &+= 1
        processLookupGeneration &+= 1
        processLookupIsInFlight = false
        processLookupThrottle.reset()
        acceptedProcessID = nil
        pendingProcessActivity = nil
        progressReport = nil
        activityStatus = .ready
        tool = .terminal
        publishActivitySnapshot()
        lastInstruction = nil
        foregroundProcessName = nil
        invalidateVisibleContentsReads()
        deferredInstructionCapture.reset()

        // The initial samples replay the current state on a split change.
        // Merely switching focus should not move the activity timestamp.
        var isInitialTitle = true
        nextSource.sessionMetadataTitlePublisher
            .removeDuplicates()
            .combineLatest(
                nextSource.sessionMetadataBellPublisher.removeDuplicates()
            )
            .sink { [weak self] title, bell in
                guard let self,
                      bindingGeneration == generation else { return }
                if !isInitialTitle && (dynamicTitle != title || bell) { recordActivity() }
                isInitialTitle = false
                if dynamicTitle != title {
                    dynamicTitle = title
                    titleRevision &+= 1
                    activityEvent()
                }
                titleDidChange(title, bell)
            }
            .store(in: &surfaceCancellables)

        var isInitialProgressSample = true
        nextSource.sessionMetadataProgressPublisher
            .sink { [weak self] incomingReport in
                guard let self,
                      bindingGeneration == generation else { return }

                let isInitial = isInitialProgressSample
                isInitialProgressSample = false
                // Surface progress reports expire for display cleanup. A nil
                // value is not a protocol-level completion event.
                guard let incomingReport else { return }
                if !isInitial { recordActivity() }
                activityEvent(progress: incomingReport, isInitialProgress: isInitial)
            }
            .store(in: &surfaceCancellables)

        nextSource.sessionMetadataFontSizePublisher
            .removeDuplicates()
            .sink { [weak self] points in
                guard let self, bindingGeneration == generation else { return }
                fontSizePoints.send(points)
            }
            .store(in: &surfaceCancellables)

        var isInitialDirectory = true
        nextSource.sessionMetadataWorkingDirectoryPublisher
            .removeDuplicates()
            .map { path -> URL? in
                guard let path, !path.isEmpty else { return nil }
                return URL(fileURLWithPath: path)
            }
            .removeDuplicates()
            .sink { [weak self] workingDirectory in
                guard let self,
                      bindingGeneration == generation else { return }
                if !isInitialDirectory { recordActivity() }
                isInitialDirectory = false
                self.workingDirectory = workingDirectory
            }
            .store(in: &surfaceCancellables)

        refresh()
    }

    /// Refresh screen-derived state immediately and schedule process ancestry
    /// resolution off the main thread. Repeated timer ticks coalesce while a
    /// lookup is already in flight.
    func refresh() {
        refresh(allowClaudeSnapshotReuse: false)
    }

    func updateRefreshContext(
        sidebarIsVisible: Bool,
        sessionIsSelected: Bool,
        attentionIsEnabled: Bool = false
    ) {
        let nextMode = SessionMetadataPollingMode.resolve(
            sidebarIsVisible: sidebarIsVisible,
            sessionIsSelected: sessionIsSelected,
            attentionIsEnabled: attentionIsEnabled
        )
        guard nextMode != refreshThrottle.mode else { return }

        let wasSuspended = refreshThrottle.mode == .suspended
        let shouldRefreshImmediately = refreshThrottle.update(mode: nextMode)
        if wasSuspended || nextMode == .suspended {
            refreshScheduler?.refreshContextDidChange(self)
        }
        if nextMode == .suspended {
            // Without a visible sidebar or attention consumer, no renderer-
            // backed metadata is needed.
            // Cancel queued reads before they enter the renderer lock and reject
            // a read that is already running. Reopening starts from a fresh
            // snapshot because invalidation also clears its refresh timestamp.
            invalidateVisibleContentsReads()
            return
        }
        guard shouldRefreshImmediately else { return }
        if wasSuspended {
            // Reopening the sidebar must not reuse a snapshot retained while
            // reads were suspended; the immediate refresh below fetches fresh
            // terminal contents instead.
            lastClaudeVisibleContentsRefreshUptime = nil
        }
        refreshPeriodicMetadata()
    }

    /// Invalidate every asynchronous result owned by the monitoring lifecycle.
    /// Window close can leave a controller alive briefly for AppKit teardown, so
    /// unregistering it from the scheduler alone is not sufficient cancellation.
    func stopMonitoring() {
        bindingGeneration &+= 1
        instructionCaptureGeneration &+= 1
        processLookupGeneration &+= 1
        processLookupIsInFlight = false
        processLookupThrottle.reset()
        acceptedProcessID = nil
        pendingProcessActivity = nil
        surfaceCancellables.removeAll()
        bindingSource = nil
        surface = nil
        fontSizePoints.send(nil)
        _ = refreshThrottle.update(mode: .suspended)
        refreshScheduler?.unregister(self)
        invalidateVisibleContentsReads()
        deferredInstructionCapture.reset()
    }

    func refreshWhenRegistered() {
        guard refreshThrottle.mode != .suspended else { return }
        refreshPeriodicMetadata()
    }

    func refreshPeriodically() {
        guard refreshThrottle.consumeTick() else { return }
        refreshPeriodicMetadata()
    }

    private func refreshPeriodicMetadata() {
        let defersVisibleContentsRefresh = hasRecentScrollInput(
            now: ProcessInfo.processInfo.systemUptime
        )
        refresh(
            allowClaudeSnapshotReuse: true,
            defersVisibleContentsRefresh: defersVisibleContentsRefresh
        )
        retryPendingInstructionCapture(
            defersVisibleContentsRefresh: defersVisibleContentsRefresh
        )
    }

    private func refresh(
        allowClaudeSnapshotReuse: Bool,
        defersVisibleContentsRefresh: Bool = false
    ) {
        let process = currentProcess
        refreshActivityStatus(
            process: process,
            allowClaudeSnapshotReuse: allowClaudeSnapshotReuse,
            defersVisibleContentsRefresh: defersVisibleContentsRefresh
        )
        requestProcessLookup(process)
    }

    /// Events perform only the cheap PID check synchronously. Attribution
    /// remains off-main and coalesced, while semantic evidence is retained for
    /// fast rounds that can end before the lookup returns.
    private func activityEvent(
        progress: Ghostty.Action.ProgressReport? = nil,
        isInitialProgress: Bool = false
    ) {
        let process = currentProcess
        if process.awaitsIdentity(acceptedProcessID: acceptedProcessID) {
            // An unavailable PID is not evidence of a provider transition. Keep
            // already-attributed observations, but do not attach this event to
            // the last PID merely because it was the most recently visible one.
            guard let processID = process.processID else { return }
            // A surface retains progress after a process exits. Only replay a
            // bootstrap report if it was emitted by this foreground process.
            if isInitialProgress && bindingSource?.sessionMetadataProgressProcessID != processID { return }
            preparePendingActivity(processID: processID)
            if progress != nil { progressTitleRevision = titleRevision }
            pendingProcessActivity?.observe(
                title: dynamicTitle, progressReport: progress, observedAt: now()
            )
            requestProcessLookup(process)
            return
        }

        pendingProcessActivity = nil
        if progress != nil { progressTitleRevision = titleRevision }
        progressReport = TerminalSessionActivityClassifier.retainedProgressReport(
            current: progressReport, incoming: progress
        )
        refreshActivityStatus(process: process)
    }

    private func preparePendingActivity(processID: Int32) {
        guard pendingProcessActivity?.processID != processID else { return }
        pendingProcessActivity = SessionPendingProcessActivity(
            processID: processID, previousTool: tool, previousStatus: activityStatus
        )
        progressReport = nil
        progressTitleRevision = nil
        instructionCaptureGeneration &+= 1
        invalidateVisibleContentsReads()
        deferredInstructionCapture.reset()
    }

    private func requestProcessLookup(_ process: ProcessSample) {
        // A synchronous status subscriber can stop or rebind this monitor.
        guard process.generation == processLookupGeneration, !processLookupIsInFlight,
              let surfaceID = process.surfaceID,
              let processID = process.processID else { return }

        let lookupUptime = now()
        guard processLookupThrottle.shouldLookup(
            processID: processID,
            now: lookupUptime
        ) else { return }

        if processID != acceptedProcessID {
            preparePendingActivity(processID: processID)
        }

        processLookupIsInFlight = true
        let request = SessionProcessLookupRequest(
            generation: processLookupGeneration,
            surfaceID: surfaceID,
            processID: processID
        )

        lookupProcess(request.processID) { [weak self] processName in
            guard let self else { return }
            let current = currentProcess

            switch request.disposition(
                currentGeneration: processLookupGeneration,
                currentSurfaceID: current.surfaceID,
                currentProcessID: current.processID
            ) {
            case .discard:
                return
            case .retryCurrentProcess:
                processLookupIsInFlight = false
                // The surface stayed bound while its foreground process
                // changed. Reject the old ancestry result and immediately
                // resolve the current PID instead of waiting for another tick.
                refreshActivityStatus(process: current)
                requestProcessLookup(current)
                return
            case .accept:
                processLookupIsInFlight = false
            }

            // Transient proc_* failures keep the buffered evidence for retry.
            // A successful ordinary-shell result clears provider attention.
            if let processName {
                processLookupThrottle.accept(processID: request.processID, now: now())
                acceptProcessIdentity(processName, process: current)
            }
        }
    }

    private func acceptProcessIdentity(_ name: String, process: ProcessSample) {
        guard let processID = process.processID else { return }
        let pending = pendingProcessActivity?.processID == processID ? pendingProcessActivity : nil
        pendingProcessActivity = nil
        acceptedProcessID = processID
        let changed = foregroundProcessName != name
        if changed { foregroundProcessName = name }
        guard changed || pending != nil else { return }

        // Settle the provider without emitting a speculative intermediate
        // completion or approval. Replay only the last round's minimal evidence,
        // never old titles or historical instruction-capture work.
        refreshActivityStatus(process: process, publishesSnapshot: false)
        var replayObservedActivity = false
        if let pending {
            progressReport = pending.retainedProgress(for: tool)
            // Preserve the report until a subsequent title signal, rather
            // than letting the unchanged spinner undo a fresh completion.
            if progressReport != nil { progressTitleRevision = titleRevision }
            for snapshot in pending.replay(for: tool) {
                replayObservedActivity = replayObservedActivity || snapshot.status == .active
                activityStatus = snapshot.status
                activitySnapshot = snapshot
            }
        }
        refreshActivityStatus(process: process)
        if replayObservedActivity { scheduleLastInstructionCapture() }
    }

    private func clear(
        titleDidChange: (_ title: String, _ bell: Bool) -> Void
    ) {
        bindingGeneration &+= 1
        instructionCaptureGeneration &+= 1
        processLookupGeneration &+= 1
        processLookupIsInFlight = false
        processLookupThrottle.reset()
        acceptedProcessID = nil
        pendingProcessActivity = nil
        surfaceCancellables = []
        bindingSource = nil
        surface = nil
        fontSizePoints.send(nil)
        dynamicTitle = ""
        foregroundProcessName = nil
        progressReport = nil
        tool = .terminal
        activityStatus = .ready
        publishActivitySnapshot()
        lastInstruction = nil
        workingDirectory = nil
        invalidateVisibleContentsReads()
        deferredInstructionCapture.reset()
        titleDidChange("👻", false)
    }

    private func invalidateVisibleContentsReads() {
        visibleContentsReadGeneration &+= 1
        visibleContentsTrailingRefresh?.cancel()
        visibleContentsTrailingRefresh = nil
        claudeReadTicket?.cancel()
        codexReadTicket?.cancel()
        claudeReadTicket = nil
        codexReadTicket = nil
        claudeRequestState.reset()
        codexRequestState.reset()
        claudeVisibleContentsAnalysis = nil
        lastClaudeVisibleContentsRefreshUptime = nil
    }

    func hasRecentScrollInput(now: TimeInterval) -> Bool {
        guard let lastScrollInput = surface?.lastScrollInputUptime else { return false }
        return now - lastScrollInput < SessionContentsRefreshPolicy.scrollCooldown
    }

    private func claudeAnalysis(
        allowSnapshotReuse: Bool,
        defersSnapshotRefresh: Bool
    ) -> TerminalSessionVisibleContentsAnalysis? {
        guard let surface else {
            return TerminalSessionVisibleContentsAnalysis(
                requiresUserInput: false,
                lastInstruction: nil
            )
        }

        let now = ProcessInfo.processInfo.systemUptime
        let decision = SessionContentsRefreshPolicy.decision(
            now: now,
            lastScrollInput: surface.lastScrollInputUptime,
            lastRefresh: lastClaudeVisibleContentsRefreshUptime,
            allowsSnapshotReuse: allowSnapshotReuse,
            defersSnapshotRefresh: defersSnapshotRefresh
        )

        switch decision {
        case .deferUntilScrollingStops:
            return nil
        case .reuseSnapshot:
            if let claudeVisibleContentsAnalysis {
                return claudeVisibleContentsAnalysis
            }
            scheduleClaudeAnalysisRead(from: surface, purpose: .status)
            return nil
        case .refreshSnapshot:
            scheduleClaudeAnalysisRead(
                from: surface,
                purpose: .status,
                requiresFreshResultIfBusy: true
            )
            return nil
        }
    }

    private func scheduleClaudeAnalysisRead(
        from surface: Ghostty.SurfaceView,
        purpose: SessionContentsRequestState.Purpose,
        requiresFreshResultIfBusy: Bool = false
    ) {
        guard refreshThrottle.mode.allowsVisibleContentsReads else { return }
        let action = claudeRequestState.request(
            purpose,
            now: ProcessInfo.processInfo.systemUptime,
            requiresFreshResultIfBusy: requiresFreshResultIfBusy
        )
        switch action {
        case .start(let request):
            visibleContentsTrailingRefresh?.cancel()
            visibleContentsTrailingRefresh = nil
            enqueueClaudeAnalysisRead(from: surface, request: request)
        case .scheduleTrailing(let trailingRefresh):
            replaceClaudeTrailingRefresh(trailingRefresh)
        case .coalesced:
            break
        }
    }

    private func replaceClaudeTrailingRefresh(
        _ trailingRefresh: SessionContentsRequestState.TrailingRefresh
    ) {
        visibleContentsTrailingRefresh?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      let request = self.claudeRequestState.beginTrailingRefresh(
                        id: trailingRefresh.id
                      ) else { return }
                self.visibleContentsTrailingRefresh = nil
                guard self.refreshThrottle.mode.allowsVisibleContentsReads,
                      let surface = self.surface,
                      self.detectedTool == .claudeCode else {
                    self.claudeRequestState.reset()
                    return
                }
                self.enqueueClaudeAnalysisRead(from: surface, request: request)
            }
        }
        visibleContentsTrailingRefresh = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + trailingRefresh.delay,
            execute: workItem
        )
    }

    private func enqueueClaudeAnalysisRead(
        from surface: Ghostty.SurfaceView,
        request: SessionContentsRequestState.Request
    ) {
        let source = TerminalSessionVisibleContentsSource(surface)
        let surfaceID = surface.id
        let generation = visibleContentsReadGeneration
        let ticket = TerminalSessionVisibleContentsReadTicket(requestID: request.id)
        claudeReadTicket = ticket

        Self.visibleContentsQueue.async { [weak self] in
            // Coalesced requests never enqueue a job. Generation invalidation
            // cancels queued jobs before this last pre-lock check. Cancellation
            // can still race immediately after the check; the main-actor
            // generation/request validation rejects that result.
            let analysis: TerminalSessionVisibleContentsAnalysis?
            if ticket.isCancelled {
                analysis = nil
            } else {
                let candidate = source.analyze(tool: .claudeCode)
                analysis = ticket.isCancelled ? nil : candidate
            }

            DispatchQueue.main.async { [weak self, source] in
                // Ensure a surface removed while the queue was reading is
                // released on AppKit's actor, never on the utility queue.
                defer { withExtendedLifetime(source) {} }
                guard let self,
                      let analysis,
                      visibleContentsReadGeneration == generation,
                      self.surface?.id == surfaceID else { return }

                let completionUptime = ProcessInfo.processInfo.systemUptime
                let completion = claudeRequestState.complete(
                    requestID: request.id,
                    now: completionUptime
                )
                guard completion.acceptsResult else { return }
                if claudeReadTicket?.requestID == request.id {
                    claudeReadTicket = nil
                }

                // A superseded request must not briefly apply stale permission
                // or title facts. Keep only the follow-up requirement and let
                // the next read produce the state that reaches the sidebar.
                if let followUpPurpose = completion.followUpPurpose {
                    let defersVisibleContentsRefresh = hasRecentScrollInput(
                        now: ProcessInfo.processInfo.systemUptime
                    )
                    switch followUpPurpose {
                    case .status:
                        lastClaudeVisibleContentsRefreshUptime = nil
                        if !defersVisibleContentsRefresh,
                           let currentSurface = self.surface,
                           currentSurface.id == surfaceID,
                           detectedTool == .claudeCode {
                            scheduleClaudeAnalysisRead(
                                from: currentSurface,
                                purpose: .status
                            )
                        }
                    case .instructionCapture:
                        retryPendingInstructionCapture(
                            defersVisibleContentsRefresh:
                                defersVisibleContentsRefresh
                        )
                    }
                    return
                }

                claudeVisibleContentsAnalysis = analysis
                lastClaudeVisibleContentsRefreshUptime = completionUptime
                if let captureID = completion.fulfilledCaptureID,
                   deferredInstructionCapture.consume(id: captureID) {
                    storeLastInstruction(analysis.lastInstruction)
                }
                refreshActivityStatus(
                    process: currentProcess,
                    allowClaudeSnapshotReuse: true,
                    providedClaudeAnalysis: analysis
                )
                if deferredInstructionCapture.isPending {
                    retryPendingInstructionCapture(
                        defersVisibleContentsRefresh: hasRecentScrollInput(
                            now: ProcessInfo.processInfo.systemUptime
                        )
                    )
                }
            }
        }
    }

    private func captureLastInstruction() {
        guard capturesInstructions, detectedTool != .terminal, surface != nil,
              !currentProcess.awaitsIdentity(acceptedProcessID: acceptedProcessID) else { return }

        deferredInstructionCapture.markDeferred()
        retryPendingInstructionCapture(
            defersVisibleContentsRefresh: hasRecentScrollInput(
                now: ProcessInfo.processInfo.systemUptime
            )
        )
    }

    private func retryPendingInstructionCapture(
        defersVisibleContentsRefresh: Bool
    ) {
        guard refreshThrottle.mode.allowsVisibleContentsReads else { return }
        guard InstructionCaptureRetryPolicy.shouldRetry(
            hasPendingCapture: deferredInstructionCapture.isPending,
            defersVisibleContentsRefresh: defersVisibleContentsRefresh
        ) else { return }
        guard let captureID = deferredInstructionCapture.pendingID,
              let surface else { return }

        let purpose = SessionContentsRequestState.Purpose
            .instructionCapture(captureID)
        switch detectedTool {
        case .claudeCode:
            scheduleClaudeAnalysisRead(from: surface, purpose: purpose)
        case .codex:
            scheduleCodexInstructionRead(from: surface, purpose: purpose)
        case .terminal:
            deferredInstructionCapture.reset()
        }
    }

    private func scheduleCodexInstructionRead(
        from surface: Ghostty.SurfaceView,
        purpose: SessionContentsRequestState.Purpose
    ) {
        guard refreshThrottle.mode.allowsVisibleContentsReads else { return }
        let action = codexRequestState.request(
            purpose,
            now: ProcessInfo.processInfo.systemUptime
        )
        switch action {
        case .start(let request):
            visibleContentsTrailingRefresh?.cancel()
            visibleContentsTrailingRefresh = nil
            enqueueCodexInstructionRead(from: surface, request: request)
        case .scheduleTrailing(let trailingRefresh):
            replaceCodexTrailingRefresh(trailingRefresh)
        case .coalesced:
            break
        }
    }

    private func replaceCodexTrailingRefresh(
        _ trailingRefresh: SessionContentsRequestState.TrailingRefresh
    ) {
        visibleContentsTrailingRefresh?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      let request = self.codexRequestState.beginTrailingRefresh(
                        id: trailingRefresh.id
                      ) else { return }
                self.visibleContentsTrailingRefresh = nil
                guard self.refreshThrottle.mode.allowsVisibleContentsReads,
                      let surface = self.surface,
                      self.detectedTool == .codex else {
                    self.codexRequestState.reset()
                    return
                }
                self.enqueueCodexInstructionRead(from: surface, request: request)
            }
        }
        visibleContentsTrailingRefresh = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + trailingRefresh.delay,
            execute: workItem
        )
    }

    private func enqueueCodexInstructionRead(
        from surface: Ghostty.SurfaceView,
        request: SessionContentsRequestState.Request
    ) {
        let source = TerminalSessionVisibleContentsSource(surface)
        let surfaceID = surface.id
        let sourceGeneration = visibleContentsReadGeneration
        let ticket = TerminalSessionVisibleContentsReadTicket(requestID: request.id)
        codexReadTicket = ticket

        Self.visibleContentsQueue.async { [weak self] in
            let analysis: TerminalSessionVisibleContentsAnalysis?
            if ticket.isCancelled {
                analysis = nil
            } else {
                let candidate = source.analyze(tool: .codex)
                analysis = ticket.isCancelled ? nil : candidate
            }

            DispatchQueue.main.async { [weak self, source] in
                defer { withExtendedLifetime(source) {} }
                guard let self,
                      let analysis,
                      visibleContentsReadGeneration == sourceGeneration,
                      self.surface?.id == surfaceID,
                      detectedTool == .codex else { return }

                let completion = codexRequestState.complete(
                    requestID: request.id,
                    now: ProcessInfo.processInfo.systemUptime
                )
                guard completion.acceptsResult else { return }
                if codexReadTicket?.requestID == request.id {
                    codexReadTicket = nil
                }
                if let captureID = completion.fulfilledCaptureID,
                   deferredInstructionCapture.consume(id: captureID) {
                    storeLastInstruction(analysis.lastInstruction)
                }
                if completion.requiresFollowUp || deferredInstructionCapture.isPending {
                    retryPendingInstructionCapture(
                        defersVisibleContentsRefresh: hasRecentScrollInput(
                            now: ProcessInfo.processInfo.systemUptime
                        )
                    )
                }
            }
        }
    }

    private func storeLastInstruction(_ instruction: String?) {
        guard let instruction,
              let surfaceID = surface?.id,
              tool != .terminal else { return }

        lastInstructions.store(instruction, surfaceID: surfaceID, tool: tool)
        if lastInstruction != instruction {
            recordActivity()
            lastInstruction = instruction
        }
    }

    private func scheduleLastInstructionCapture() {
        guard capturesInstructions else { return }
        instructionCaptureGeneration &+= 1
        deferredInstructionCapture.reset()
        let generation = instructionCaptureGeneration
        let surfaceID = surface?.id

        // Agent TUIs update their title and active screen in neighboring render
        // passes. Bounded retries cross the visible-content cache interval.
        for delay in [0.0, 0.6, 1.2] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      instructionCaptureGeneration == generation,
                      surface?.id == surfaceID else { return }
                captureLastInstruction()
            }
        }
    }

    private func refreshActivityStatus(
        process: ProcessSample,
        allowClaudeSnapshotReuse: Bool = false,
        defersVisibleContentsRefresh: Bool = false,
        providedClaudeAnalysis: TerminalSessionVisibleContentsAnalysis? = nil,
        publishesSnapshot: Bool = true
    ) {
        // Cached provider identity must never label a new PID's events. A
        // shell/editor can emit the same generic OSC progress as an agent.
        guard process.generation == processLookupGeneration,
              !process.awaitsIdentity(acceptedProcessID: acceptedProcessID) else { return }
        // Every path, including a deferred screen read after a provider change,
        // publishes only the final coherent pair. Async reads reenter here.
        defer { if publishesSnapshot { publishActivitySnapshot() } }

        if tool != detectedTool {
            // Structured reports are scoped to the provider process that
            // emitted them. Do not carry a crashed/exited agent's last report
            // into the shell or a subsequently launched provider.
            instructionCaptureGeneration &+= 1
            progressReport = nil
            activityStatus = .ready
            invalidateVisibleContentsReads()
            deferredInstructionCapture.reset()
            tool = detectedTool
            if let surfaceID = surface?.id {
                lastInstruction = lastInstructions.instruction(
                    surfaceID: surfaceID,
                    tool: detectedTool
                )
            } else {
                lastInstruction = nil
            }
        }

        var currentAnalysis = providedClaudeAnalysis
        let requiresVisibleContents =
            TerminalSessionActivityClassifier.requiresVisibleContentsFallback(
                tool: detectedTool,
                progressReport: progressReport
            )
        // Only preflight titles when the result can avoid a screen read.
        // Reuse definitive results to avoid a second pass over spinner titles.
        var definitiveStatus: TerminalSessionActivityStatus?
        if requiresVisibleContents {
            definitiveStatus = TerminalSessionActivityClassifier.statusWithoutVisibleContentsIfDefinitive(
                tool: detectedTool,
                dynamicTitle: dynamicTitle,
                progressReport: progressReport,
                previous: activityStatus
            )
        }
        let requiresSnapshot = SessionContentsRefreshPolicy.requiresSnapshot(
            forStatusFallback: requiresVisibleContents,
            contentIndependentStatus: definitiveStatus
        )

        if requiresSnapshot {
            if currentAnalysis == nil {
                currentAnalysis = claudeAnalysis(
                    allowSnapshotReuse: allowClaudeSnapshotReuse,
                    defersSnapshotRefresh: defersVisibleContentsRefresh
                )
            }
            if currentAnalysis == nil {
                // A deferred event-driven refresh must not let the next timer
                // reuse the snapshot that predates the scroll gesture.
                lastClaudeVisibleContentsRefreshUptime = nil
                // Structured progress and active spinner titles remain
                // authoritative even while active-screen reads are deferred.
                guard definitiveStatus != nil else { return }
            }
        }

        let analysis = currentAnalysis ?? TerminalSessionVisibleContentsAnalysis(
            requiresUserInput: false,
            lastInstruction: nil
        )

        // Completed and failed are latched structured events. A later explicit
        // provider signal starts a new turn even if the surface still retains
        // its previous remove/error report during display cleanup.
        if let report = progressReport,
           report.state == .remove || report.state == .error,
           progressTitleRevision != titleRevision || currentAnalysis?.requiresUserInput == true {
            let providerStatus = TerminalSessionActivityClassifier.status(
                tool: detectedTool,
                dynamicTitle: dynamicTitle,
                progressReport: nil,
                visibleContentsAnalysis: analysis,
                previous: activityStatus
            )
            if providerStatus == .active || providerStatus == .paused {
                progressReport = nil
                definitiveStatus = providerStatus
            }
        }

        let nextStatus = definitiveStatus ?? TerminalSessionActivityClassifier.status(
            tool: detectedTool,
            dynamicTitle: dynamicTitle,
            progressReport: progressReport,
            visibleContentsAnalysis: analysis,
            previous: activityStatus
        )
        let previousStatus = activityStatus
        if previousStatus != nextStatus {
            if previousStatus != .ready { recordActivity() }
            activityStatus = nextStatus
        }

        if publishesSnapshot && ((previousStatus != .active && nextStatus == .active) ||
            (previousStatus == .active && nextStatus != .active)) {
            scheduleLastInstructionCapture()
        }
    }

    private func publishActivitySnapshot() {
        let snapshot = TerminalSessionActivitySnapshot(
            tool: tool,
            status: activityStatus
        )
        if activitySnapshot.tool != snapshot.tool || activitySnapshot.status != snapshot.status {
            activitySnapshot = snapshot
        }
    }
}
