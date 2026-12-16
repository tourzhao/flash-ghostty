import Combine
import Foundation

@MainActor
protocol SessionAttentionSource: AnyObject {
    var tool: TerminalSessionTool { get }
    var attentionUpdates: AnyPublisher<TerminalSessionActivitySnapshot, Never> { get }
    func startAttentionMonitoring()
    func stopAttentionMonitoring()
}

/// Owns subscriptions, not terminal views. A removed source cannot resurrect an
/// alert, even if an old publisher delivers another value during cancellation.
@MainActor
final class SessionAttentionTracker {
    private final class Registration {
        let source: any SessionAttentionSource
        var subscription: AnyCancellable?
        var wasViewed = false
        var lastViewedUptime: TimeInterval?

        init(source: any SessionAttentionSource) {
            self.source = source
        }
    }

    private var state = SessionAttentionState()
    private var registrations: [UUID: Registration] = [:]
    private var deadlineWork: DispatchWorkItem?
    private var publicationWork: DispatchWorkItem?
    private var scheduledDeadline: TimeInterval?
    private var cachedProjection: (revision: UInt, value: SessionAttentionState.Projection)?
    private var publishedCount = 0
    private var publishedSummaries: [UUID: SessionAttentionSummary] = [:]
    private let makeSource: (UUID) -> (any SessionAttentionSource)?
    private let isViewed: (UUID) -> Bool
    private let countDidChange: (Int) -> Void
    private let summariesDidChange: ([UUID: SessionAttentionSummary]) -> Void
    private let now: () -> TimeInterval
    private let automaticallySchedule: Bool
    private let coalescesUpdates: Bool

    init(
        makeSource: @escaping (UUID) -> (any SessionAttentionSource)?,
        isViewed: @escaping (UUID) -> Bool,
        countDidChange: @escaping (Int) -> Void,
        summariesDidChange: @escaping ([UUID: SessionAttentionSummary]) -> Void = { _ in },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        automaticallySchedule: Bool = true,
        coalescesUpdates: Bool = true
    ) {
        self.makeSource = makeSource
        self.isViewed = isViewed
        self.countDidChange = countDidChange
        self.summariesDidChange = summariesDidChange
        self.now = now
        self.automaticallySchedule = automaticallySchedule
        self.coalescesUpdates = coalescesUpdates
    }

    var count: Int { projection.count }
    var sessionSummaries: [UUID: SessionAttentionSummary] { projection.sessionSummaries }

    func needsInput(surfaceID: UUID) -> Bool {
        state.needsInput(surfaceID: surfaceID)
    }

    /// Reuse the per-pane process attribution, including a shell overriding a
    /// stale agent title. An unregistered pane has no process evidence yet.
    func tool(surfaceID: UUID) -> TerminalSessionTool? {
        registrations[surfaceID]?.source.tool
    }

    private var projection: SessionAttentionState.Projection {
        if let cachedProjection, cachedProjection.revision == state.revision {
            return cachedProjection.value
        }
        let value = state.projection
        cachedProjection = (state.revision, value)
        return value
    }

    func reconcile(owners: [UUID: UUID]) {
        state.reconcile(owners: owners)
        for id in Array(registrations.keys) where owners[id] == nil {
            let removed = registrations.removeValue(forKey: id)
            removed?.subscription?.cancel()
            removed?.source.stopAttentionMonitoring()
        }
        for id in owners.keys where registrations[id] == nil {
            guard let source = makeSource(id) else { continue }
            let registration = Registration(source: source)
            registrations[id] = registration
            registration.subscription = source.attentionUpdates
                .sink { [weak self, weak registration] snapshot in
                    guard let self, let registration,
                          registrations[id] === registration else { return }
                    let uptime = now()
                    let deadlineHasMatured = state.nextDeadline.map { $0 <= uptime } ?? false
                    let viewed = recordVisibility(for: id, registration: registration, at: uptime)
                    let viewedAfterObservation = snapshot.observedAt.map { observedAt in
                        registration.lastViewedUptime.map { $0 >= observedAt } ?? false
                    } ?? false
                    state.update(
                        surfaceID: id,
                        tool: snapshot.tool,
                        status: snapshot.status,
                        isViewed: viewed || viewedAfterObservation,
                        now: snapshot.observedAt ?? uptime
                    )
                    state.advance(to: uptime)
                    if deadlineHasMatured {
                        // Metadata can promote another pane's completion before
                        // the timer runs. Acknowledge visible panes first.
                        refreshVisibility(at: uptime)
                    } else {
                        // Focus changes already refresh global visibility. An
                        // ordinary source event needs only its own history.
                        schedulePublication()
                    }
                }
            source.startAttentionMonitoring()
        }
        refreshVisibility()
    }

    func refreshVisibility() {
        refreshVisibility(at: now())
    }

    private func refreshVisibility(at uptime: TimeInterval) {
        for (id, registration) in registrations where recordVisibility(
            for: id, registration: registration, at: uptime
        ) {
            state.markViewed(surfaceID: id)
        }
        publishAndSchedule()
    }

    private func recordVisibility(for id: UUID, registration: Registration, at uptime: TimeInterval) -> Bool {
        let viewed = isViewed(id)
        // Keep the end of a viewing interval as well as visits while focused.
        // A completion can arrive before provider discovery, then be replayed
        // after the user has already read it and switched away.
        if viewed || registration.wasViewed {
            registration.lastViewedUptime = uptime
        }
        registration.wasViewed = viewed
        return viewed
    }

    /// Public inside the module so tests can drive the same deadline path with
    /// a deterministic clock instead of sleeping or manipulating a run loop.
    func advance() {
        let uptime = now()
        state.advance(to: uptime)
        refreshVisibility(at: uptime)
    }

    func stop() {
        publicationWork?.cancel()
        publicationWork = nil
        reconcile(owners: [:])
        deadlineWork?.cancel()
        deadlineWork = nil
        scheduledDeadline = nil
    }

    private func schedulePublication() {
        guard coalescesUpdates else {
            publishAndSchedule()
            return
        }
        guard publicationWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            publicationWork = nil
            publishAndSchedule()
        }
        publicationWork = work
        DispatchQueue.main.async(execute: work)
    }

    private func publishAndSchedule() {
        publicationWork?.cancel()
        publicationWork = nil
        var current = projection
        let revision = state.revision
        let summaries = current.sessionSummaries
        if publishedSummaries != summaries {
            publishedSummaries = summaries
            summariesDidChange(summaries)
        }
        // A summary consumer may synchronously acknowledge or remove a pane.
        // Read the current state after delivery rather than publishing an old count.
        if revision != state.revision { current = projection }
        let count = current.count
        if publishedCount != count {
            publishedCount = count
            countDidChange(publishedCount)
        }
        // Count delivery can also synchronously stop or reconfigure a source.
        let deadline = projection.nextDeadline
        guard automaticallySchedule, scheduledDeadline != deadline else { return }
        deadlineWork?.cancel()
        deadlineWork = nil
        scheduledDeadline = deadline
        guard let deadline else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            deadlineWork = nil
            scheduledDeadline = nil
            advance()
        }
        deadlineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - now()), execute: work)
    }
}
