import Combine
import Foundation

enum FlashBlockPart: CaseIterable {
    case command, output, both

    var title: String {
        switch self {
        case .command: return "Copy Command"
        case .output: return "Copy Output"
        case .both: return "Copy Command and Output"
        }
    }

    func text(command: String, output: String) -> String? {
        switch self {
        case .command: return command.isEmpty ? nil : command
        case .output: return output.isEmpty ? nil : output
        case .both:
            guard !command.isEmpty else { return nil }
            return output.isEmpty ? command : command + "\n" + output
        }
    }
}

/// A surface-owned bookmark follows terminal content through output and reflow.
/// Pins survive overlay reconstruction, but are not restored in a new surface.
struct FlashSurfacePin: Equatable, Identifiable {
    let number: Int
    let bookmarkID: UInt64
    var isAvailable: Bool

    var id: Int { number }
}

enum FlashSurfaceBookmarkResolution: Equatable {
    case valid(row: UInt64)
    case inactive
    case invalid
}

enum FlashSurfaceBookmarkStatus {
    case valid
    case inactive
    case invalid
}

/// Weakly held by the UI so navigation cannot extend the terminal's lifetime.
@MainActor
protocol FlashSurfaceBookmarkSource: AnyObject {
    func createBookmark() -> UInt64
    func resolveBookmark(_ bookmarkID: UInt64) -> FlashSurfaceBookmarkResolution
    /// Report each status without resolving rows. The source retires invalid handles.
    func refreshBookmarks(
        _ pins: [FlashSurfacePin],
        update: (FlashSurfacePin, FlashSurfaceBookmarkStatus) -> Void
    )
    func scrollToBookmark(_ bookmarkID: UInt64) -> Bool
    func releaseBookmark(_ bookmarkID: UInt64)
}

enum FlashSurfacePinAddResult: Equatable {
    case added(FlashSurfacePin)
    case duplicate(FlashSurfacePin)
    case full
    case unavailable
}

enum FlashSurfaceNavigationAction: Equatable {
    case scrollToBottom

    var bindingAction: String { "scroll_to_bottom" }
}

/// Existing numbers stay stable; deletion frees the lowest slot for reuse.
struct FlashSurfacePinState: Equatable {
    static let maximumCount = 5

    private(set) var pins: [FlashSurfacePin] = []

    var canAddPin: Bool { pins.count < Self.maximumCount }

    mutating func add(
        bookmarkID: UInt64,
        isAvailable: Bool = true
    ) -> FlashSurfacePinAddResult {
        guard bookmarkID != 0 else { return .unavailable }
        if let existing = pins.first(where: { $0.bookmarkID == bookmarkID }) {
            return .duplicate(existing)
        }
        guard canAddPin else { return .full }
        guard let number = (1...Self.maximumCount).first(where: { candidate in
            !pins.contains(where: { $0.number == candidate })
        }) else { return .full }

        let pin = FlashSurfacePin(
            number: number,
            bookmarkID: bookmarkID,
            isAvailable: isAvailable
        )
        pins.append(pin)
        pins.sort { $0.number < $1.number }
        return .added(pin)
    }

    @discardableResult
    mutating func remove(number: Int) -> FlashSurfacePin? {
        guard let index = pins.firstIndex(where: { $0.number == number }) else {
            return nil
        }
        return pins.remove(at: index)
    }

    mutating func setAvailable(_ available: Bool, number: Int) {
        guard let index = pins.firstIndex(where: { $0.number == number }) else {
            return
        }
        // Preserve the shared array storage on unchanged scroll frames.
        if pins[index].isAvailable != available { pins[index].isAvailable = available }
    }
}

struct FlashSurfaceHistoryShape: Equatable {
    let total: UInt64
    let length: UInt64

    var bottomOffset: UInt64? {
        guard length > 0, total >= length else { return nil }
        return total - length
    }
}

struct FlashSurfaceNavigationSnapshot: Equatable {
    static let empty = Self(
        history: FlashSurfaceHistoryShape(total: 0, length: 0),
        offset: 0
    )

    let history: FlashSurfaceHistoryShape
    let offset: UInt64

    var presentation: FlashSurfaceNavigationPresentation {
        FlashSurfaceNavigationPresentation(history: history, offset: offset)
    }

    func replacingOffset(_ offset: UInt64) -> Self {
        Self(history: history, offset: offset)
    }
}

enum FlashSurfaceNavigationPolicy {
    /// AppKit surface coordinates have their origin at the bottom left.
    /// Allow a little room to approach the 28 pt button inset by 12 pt.
    static func isNearPinControl(_ point: CGPoint?, in bounds: CGRect) -> Bool {
        guard let point, bounds.contains(point) else { return false }
        return bounds.maxX - point.x <= 72 && bounds.maxY - point.y <= 72
    }

    static func isScrollToBottomEnabled(
        total: UInt64,
        offset: UInt64,
        length: UInt64
    ) -> Bool {
        guard length > 0, total > length else { return false }
        return offset < total - length
    }
}

struct FlashSurfaceNavigationPresentation: Equatable {
    let isScrollToBottomEnabled: Bool
    let isPinningAvailable: Bool

    init(history: FlashSurfaceHistoryShape, offset: UInt64) {
        isScrollToBottomEnabled =
            FlashSurfaceNavigationPolicy.isScrollToBottomEnabled(
                total: history.total,
                offset: offset,
                length: history.length
            )
        // The live viewport is pinnable too, even before scrollback exists.
        isPinningAvailable = history.bottomOffset.map { offset <= $0 } ?? false
    }
}

@MainActor
final class FlashSurfaceNavigationModel: ObservableObject {
    typealias FrameDrain = @MainActor @Sendable () -> Void
    typealias FrameScheduler = (@escaping FrameDrain) -> Void

    @Published private(set) var pinState = FlashSurfacePinState()
    @Published private(set) var presentation =
        FlashSurfaceNavigationSnapshot.empty.presentation

    private weak var bookmarkSource: (any FlashSurfaceBookmarkSource)?
    private let scheduleFrame: FrameScheduler
    private var gridSize: Ghostty.SurfaceGrid.Size?
    private var pendingSnapshot: FlashSurfaceNavigationSnapshot?
    private var isFrameDrainScheduled = false
    private(set) var latestSnapshot = FlashSurfaceNavigationSnapshot.empty

    var pins: [FlashSurfacePin] { pinState.pins }
    var canAddPin: Bool { pinState.canAddPin }

    init(
        bookmarkSource: (any FlashSurfaceBookmarkSource)? = nil,
        scheduleFrame: @escaping FrameScheduler = { drain in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) {
                MainActor.assumeIsolated { drain() }
            }
        }
    ) {
        self.bookmarkSource = bookmarkSource
        self.scheduleFrame = scheduleFrame
    }

    func bindBookmarkSource(_ source: (any FlashSurfaceBookmarkSource)?) {
        guard bookmarkSource !== source else { return }
        removeAllPins()
        bookmarkSource = source
    }

    /// Only changes to the controls or a possible pin invalidation need a
    /// scheduled update. A new sample supersedes any pending transition.
    func enqueue(_ snapshot: FlashSurfaceNavigationSnapshot) {
        if pins.isEmpty, presentation == snapshot.presentation {
            pendingSnapshot = nil
            latestSnapshot = snapshot
            return
        }
        pendingSnapshot = snapshot
        guard !isFrameDrainScheduled else { return }
        isFrameDrainScheduled = true
        scheduleFrame { [weak self] in self?.drainFrame() }
    }

    private func drainFrame() {
        isFrameDrainScheduled = false
        guard let snapshot = pendingSnapshot else { return }
        pendingSnapshot = nil
        commitSnapshot(snapshot)
    }

    func setSnapshot(_ snapshot: FlashSurfaceNavigationSnapshot) {
        // Button actions and direct refreshes supersede queued geometry.
        pendingSnapshot = nil
        commitSnapshot(snapshot)
    }

    private func commitSnapshot(_ snapshot: FlashSurfaceNavigationSnapshot) {
        latestSnapshot = snapshot
        if presentation != snapshot.presentation {
            presentation = snapshot.presentation
        }
        refreshPins()
    }

    func updateCurrentOffset(_ offset: UInt64) {
        setSnapshot(latestSnapshot.replacingOffset(offset))
    }

    @discardableResult
    func addPin(create: (() -> UInt64)? = nil) -> FlashSurfacePinAddResult {
        refreshPins()
        guard let bookmarkSource else { return .unavailable }
        guard canAddPin else { return .full }

        // Capture the actual core viewport, never a queued scrollbar offset.
        let bookmarkID = create?() ?? bookmarkSource.createBookmark()
        guard bookmarkID != 0 else { return .unavailable }
        let resolution = bookmarkSource.resolveBookmark(bookmarkID)
        if resolution == .invalid {
            bookmarkSource.releaseBookmark(bookmarkID)
            return .unavailable
        }
        if case .valid(let row) = resolution,
           let existing = pins.first(where: {
               bookmarkSource.resolveBookmark($0.bookmarkID) == .valid(row: row)
           }) {
            bookmarkSource.releaseBookmark(bookmarkID)
            return .duplicate(existing)
        }

        var nextState = pinState
        let result = nextState.add(
            bookmarkID: bookmarkID,
            isAvailable: resolution != .inactive
        )
        pinState = nextState
        return result
    }

    /// Inactive-screen bookmarks remain stored. Only the core can declare a
    /// tracked position invalid; geometry changes never delete other pins.
    func refreshPins() {
        guard !pins.isEmpty else { return }
        guard let bookmarkSource else {
            pinState = FlashSurfacePinState()
            return
        }
        var nextState = pinState
        bookmarkSource.refreshBookmarks(pins) { pin, status in
            switch status {
            case .valid:
                nextState.setAvailable(true, number: pin.number)
            case .inactive:
                nextState.setAvailable(false, number: pin.number)
            case .invalid:
                nextState.remove(number: pin.number)
            }
        }
        if nextState != pinState { pinState = nextState }
    }

    @discardableResult
    func scrollToPin(number: Int) -> Bool {
        guard let pin = pins.first(where: { $0.number == number }),
              let bookmarkSource else { return false }
        // The core resolves and scrolls under one renderer lock. A screen
        // switch or prune between refresh and click cannot redirect the pin.
        let didScroll = bookmarkSource.scrollToBookmark(pin.bookmarkID)
        refreshPins()
        return didScroll
    }

    func removePin(number: Int) {
        var nextState = pinState
        guard let pin = nextState.remove(number: number) else { return }
        bookmarkSource?.releaseBookmark(pin.bookmarkID)
        pinState = nextState
    }

    func removeAllPins() {
        guard !pins.isEmpty else { return }
        for pin in pins { bookmarkSource?.releaseBookmark(pin.bookmarkID) }
        pinState = FlashSurfacePinState()
    }

    @discardableResult
    func updateGridSize(_ nextSize: Ghostty.SurfaceGrid.Size) -> Bool {
        guard gridSize != nextSize else { return false }
        gridSize = nextSize
        refreshPins()
        return true
    }
}

/// Survives SwiftUI split-tree reconstruction without retaining the surface.
@MainActor
final class FlashSurfaceNavigationRegistry {
    static let shared = FlashSurfaceNavigationRegistry()

    private let models = NSMapTable<Ghostty.SurfaceView, FlashSurfaceNavigationModel>(
        keyOptions: .weakMemory,
        valueOptions: .strongMemory
    )

    private init() {}

    func model(for surfaceView: Ghostty.SurfaceView) -> FlashSurfaceNavigationModel {
        if let existing = models.object(forKey: surfaceView) {
            existing.bindBookmarkSource(surfaceView.surfaceModel)
            return existing
        }
        let model = FlashSurfaceNavigationModel(bookmarkSource: surfaceView.surfaceModel)
        models.setObject(model, forKey: surfaceView)
        return model
    }
}
