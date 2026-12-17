import Combine
import Foundation

/// Fans out the tracker's projection without making every sidebar row observe
/// every session. Subscribing never starts a monitor or changes unread state.
@MainActor
final class SessionAttentionStore {
    private let summaries = CurrentValueSubject<[UUID: SessionAttentionSummary], Never>([:])

    func update(_ value: [UUID: SessionAttentionSummary]) {
        guard summaries.value != value else { return }
        summaries.send(value)
    }

    func updates(for sessionID: UUID) -> AnyPublisher<SessionAttentionSummary, Never> {
        summaries
            .map { $0[sessionID] ?? SessionAttentionSummary() }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Count sessions, even when several splits in one tab need input.
    func waitingCount(for sessions: Set<UUID>) -> AnyPublisher<Int, Never> {
        summaries
            .map { values in
                sessions.reduce(into: 0) { count, id in
                    if values[id]?.needsInput == true { count += 1 }
                }
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}
