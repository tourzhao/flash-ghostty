import Foundation

/// The same session-level reasons drive both the Dock count and sidebar cues.
/// A session can contain an unread completion and an approval in different panes.
struct SessionAttentionSummary: Equatable {
    var hasUnreadCompletion = false
    var needsInput = false

    var needsAttention: Bool { hasUnreadCompletion || needsInput }
}

/// Tracks attention for live agent panes, counting each owning session once.
/// Time and visibility come from the caller so this state has no UI or timer
/// dependencies and can be reconciled before handling asynchronous callbacks.
struct SessionAttentionState {
    private enum Completion: Equatable {
        case none
        case pending(deadline: TimeInterval)
        case unread
    }

    private struct SurfaceState: Equatable {
        var tool: TerminalSessionTool
        var armed = false
        var approval = false
        var completion: Completion = .none

        var hasUnreadCompletion: Bool {
            if case .unread = completion { return true }
            return false
        }

        var needsAttention: Bool { approval || hasUnreadCompletion }
    }

    private let completionDelay: TimeInterval
    private var owners: [UUID: UUID] = [:]
    private var surfaces: [UUID: SurfaceState] = [:]
    private var pendingCompletions: [UUID: TimeInterval] = [:]
    private(set) var revision: UInt = 0

    struct Projection {
        let sessionSummaries: [UUID: SessionAttentionSummary]
        let nextDeadline: TimeInterval?

        var count: Int { sessionSummaries.count }
    }

    init(completionDelay: TimeInterval = 1.0) {
        precondition(completionDelay.isFinite && completionDelay >= 0)
        self.completionDelay = completionDelay
    }

    var count: Int { projection.count }

    /// Navigation needs the actual waiting pane, even if its session also
    /// contains an unread completion or a different focused pane.
    func needsInput(surfaceID: UUID) -> Bool {
        surfaces[surfaceID]?.approval == true
    }

    /// Excludes delayed completions and sessions that no longer need attention.
    /// Multiple panes contribute reasons, not additional session counts.
    var sessionSummaries: [UUID: SessionAttentionSummary] {
        projection.sessionSummaries
    }

    /// Summaries, count, and the deadline describe one state revision. A caller
    /// can reuse this value unless a synchronous consumer changes the state.
    var projection: Projection {
        var sessions: [UUID: SessionAttentionSummary] = [:]
        for (surfaceID, state) in surfaces where state.needsAttention {
            guard let owner = owners[surfaceID] else { continue }
            var summary = sessions[owner] ?? SessionAttentionSummary()
            summary.hasUnreadCompletion = summary.hasUnreadCompletion || state.hasUnreadCompletion
            summary.needsInput = summary.needsInput || state.approval
            sessions[owner] = summary
        }
        return Projection(sessionSummaries: sessions, nextDeadline: nextDeadline)
    }

    var nextDeadline: TimeInterval? {
        pendingCompletions.values.min()
    }

    /// A pane keeps its round and unread state when it moves between sessions.
    /// Removed panes lose their state, including any pending completion timer.
    mutating func reconcile(owners: [UUID: UUID]) {
        guard self.owners != owners else { return }
        self.owners = owners
        surfaces = surfaces.filter { owners[$0.key] != nil }
        pendingCompletions = pendingCompletions.filter { owners[$0.key] != nil }
        revision &+= 1
    }

    mutating func update(
        surfaceID: UUID,
        tool: TerminalSessionTool,
        status: TerminalSessionActivityStatus,
        isViewed: Bool,
        now: TimeInterval
    ) {
        // Late metadata from closed panes must not recreate attention state.
        guard owners[surfaceID] != nil else { return }
        defer { advance(to: now) }

        guard tool == .codex || tool == .claudeCode else {
            if surfaces.removeValue(forKey: surfaceID) != nil {
                pendingCompletions.removeValue(forKey: surfaceID)
                revision &+= 1
            }
            return
        }

        var state = surfaces[surfaceID] ?? SurfaceState(tool: tool)
        if state.tool != tool { state = SurfaceState(tool: tool) }

        switch status {
        case .active:
            state.armed = true
            state.approval = false
            state.completion = .none

        case .paused:
            state.armed = true
            state.approval = true
            state.completion = .none

        case .completed:
            state.approval = false
            // Consume this round even if the pane is already viewed. A
            // repeated completed sample cannot re-arm a read completion.
            if state.armed {
                state.armed = false
                state.completion = isViewed ? .none : .pending(deadline: now + completionDelay)
            } else if isViewed {
                state.completion = .none
            }

        case .ready, .failed:
            state.armed = false
            state.approval = false
            state.completion = .none
        }

        setState(state, for: surfaceID)
    }

    /// Acknowledges this pane's completion only. Approval still requires the
    /// agent to resume or leave its paused state, even while the pane is shown.
    mutating func markViewed(surfaceID: UUID) {
        guard var state = surfaces[surfaceID] else { return }
        state.completion = .none
        setState(state, for: surfaceID)
    }

    mutating func advance(to now: TimeInterval) {
        // Most live agent panes have no pending completion. Do not walk every
        // pane again for each ordinary title/progress event.
        for (surfaceID, deadline) in pendingCompletions where deadline <= now {
            guard var state = surfaces[surfaceID] else { continue }
            state.completion = .unread
            setState(state, for: surfaceID)
        }
    }

    private mutating func setState(_ state: SurfaceState, for surfaceID: UUID) {
        guard surfaces[surfaceID] != state else { return }
        surfaces[surfaceID] = state
        if case .pending(let deadline) = state.completion {
            pendingCompletions[surfaceID] = deadline
        } else {
            pendingCompletions.removeValue(forKey: surfaceID)
        }
        revision &+= 1
    }
}
