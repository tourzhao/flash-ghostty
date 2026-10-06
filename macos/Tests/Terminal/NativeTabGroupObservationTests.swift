import AppKit
import Testing
@testable import Ghostty

@Suite(.serialized) @MainActor
struct NativeTabGroupObservationTests {
    @Test(arguments: ["windows", "selectedWindow"])
    func oneNativeEventReconcilesAGroupOnceForAllSubscribers(key: String) throws {
        let fixture = try GroupFixture()
        defer { fixture.window.close() }
        let group = fixture.group
        let subscribers = (0..<100).map { _ in Subscriber(group: group) }
        let observation = FlashNativeTabGroupObservation.shared(for: group)
        #expect(subscribers.allSatisfy { $0.observation === observation })

        group.willChangeValue(forKey: key)
        group.didChangeValue(forKey: key)

        #expect(subscribers.allSatisfy { $0.refreshCount == 1 })
        #expect(subscribers.reduce(0) { $0 + $1.reconciliationCount } == 1)
    }

    @Test func detachedSubscribersRebindAndReconcileEachResultingGroupOnce() throws {
        let originalFixture = try GroupFixture()
        let detachedFixture = try GroupFixture()
        defer {
            originalFixture.window.close()
            detachedFixture.window.close()
        }
        let original = originalFixture.group
        let detached = detachedFixture.group
        let subscribers = (0..<4).map { _ in Subscriber(group: original) }
        let observation = FlashNativeTabGroupObservation.shared(for: original)
        subscribers[2].nextGroup = detached
        subscribers[3].nextGroup = detached

        observation.nativeGroupDidChange()

        #expect(subscribers.allSatisfy { $0.refreshCount == 1 })
        #expect(subscribers.reduce(0) { $0 + $1.reconciliationCount } == 2)
        #expect(subscribers[2].observation === subscribers[3].observation)
        #expect(subscribers[2].observation !== observation)

        let previousRefreshes = subscribers.map(\.refreshCount)
        observation.nativeGroupDidChange()
        #expect(subscribers[2].refreshCount == previousRefreshes[2])
        #expect(subscribers[3].refreshCount == previousRefreshes[3])
    }

    @Test func observationsDoNotRetainSubscribersOrClosedBindings() throws {
        let fixture = try GroupFixture()
        defer { fixture.window.close() }
        let group = fixture.group
        let observation = FlashNativeTabGroupObservation.shared(for: group)
        weak var weakSubscriber: Subscriber?
        autoreleasepool {
            let subscriber = Subscriber(group: group)
            weakSubscriber = subscriber
        }
        let closed = Subscriber(group: group)
        closed.observation?.unsubscribe(closed)

        observation.nativeGroupDidChange()

        #expect(weakSubscriber == nil)
        #expect(closed.refreshCount == 0)
        #expect(closed.reconciliationCount == 0)
    }

    @Test func reentrantNativeEventsRetryOnceAfterTheCurrentReconciliation() async throws {
        let fixture = try GroupFixture()
        defer { fixture.window.close() }
        let group = fixture.group
        let subscriber = Subscriber(group: group)
        let observation = FlashNativeTabGroupObservation.shared(for: group)
        subscriber.didReconcile = { count in
            if count == 1 {
                observation.nativeGroupDidChange()
                observation.nativeGroupDidChange()
            }
        }

        observation.nativeGroupDidChange()
        #expect(subscriber.reconciliationCount == 1)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(subscriber.reconciliationCount == 2)
    }

    @Test func registryDoesNotKeepAnUnusedNativeObservationAlive() throws {
        let fixture = try GroupFixture()
        defer { fixture.window.close() }
        weak var releasedObservation: FlashNativeTabGroupObservation?
        autoreleasepool {
            let subscriber = Subscriber(group: fixture.group)
            releasedObservation = subscriber.observation
        }
        #expect(releasedObservation == nil)
    }

    @MainActor
    private struct GroupFixture {
        let window: NSWindow
        let group: NSWindowTabGroup

        init() throws {
            _ = NSApplication.shared
            window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            window.tabbingMode = .preferred
            group = try #require(window.tabGroup)
        }
    }

    private final class Subscriber: FlashNativeTabGroupObservationSubscriber {
        var nextGroup: NSWindowTabGroup?
        private var observedGroup: NSWindowTabGroup?
        private(set) var observation: FlashNativeTabGroupObservation?
        private(set) var refreshCount = 0
        private(set) var reconciliationCount = 0
        var didReconcile: ((Int) -> Void)?

        init(group: NSWindowTabGroup) {
            nextGroup = group
            bind(to: group)
        }

        func refreshNativeTabGroupObservation() -> NSWindowTabGroup? {
            refreshCount += 1
            bind(to: nextGroup)
            return nextGroup
        }

        func reconcileNativeTabGroup(_ tabGroup: NSWindowTabGroup?) {
            reconciliationCount += 1
            didReconcile?(reconciliationCount)
        }

        private func bind(to group: NSWindowTabGroup?) {
            guard observedGroup !== group else { return }
            observation?.unsubscribe(self)
            observedGroup = group
            observation = group.map { FlashNativeTabGroupObservation.shared(for: $0) }
            observation?.subscribe(self)
        }
    }
}
