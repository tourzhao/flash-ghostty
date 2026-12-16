import Combine
import Foundation
@testable import Ghostty
import GhosttyKit
import Testing

struct SurfaceViewAppKitTests {
    @MainActor
    @Test func pixelResizesOnlyPublishGridTransitionsToTheOverlays() {
        let view = Ghostty.OSSurfaceView(id: nil, frame: .zero)
        var invalidations = 0
        var sizes: [Ghostty.SurfaceGrid.Size] = []
        let observer = view.objectWillChange.sink { invalidations += 1 }
        let labels = view.grid.$size.compactMap { $0 }.sink { sizes.append($0) }
        defer {
            observer.cancel()
            labels.cancel()
        }

        var metrics = ghostty_surface_size_s(
            columns: 80, rows: 24, width_px: 960, height_px: 576,
            cell_width_px: 12, cell_height_px: 24
        )
        for pixel in 960..<972 {
            metrics.width_px = UInt32(pixel)
            view.grid.update(metrics)
        }
        metrics.width_px = 972
        metrics.columns = 81
        view.grid.update(metrics)
        // A font change can alter the grid without a pixel resize.
        metrics.cell_height_px = 18
        metrics.rows = 32
        view.grid.update(metrics)
        #expect(sizes == [
            .init(columns: 80, rows: 24),
            .init(columns: 81, rows: 24),
            .init(columns: 81, rows: 32),
        ])
        #expect(invalidations == 0)

        var replay: Ghostty.SurfaceGrid.Size?
        let late = view.grid.$size.first().sink { replay = $0 }
        #expect(replay == sizes.last)
        late.cancel()
    }

    @MainActor
    @Test func pointerSamplesOnlyNotifyInterestedOverlays() {
        let view = Ghostty.OSSurfaceView(id: nil, frame: .zero)
        var invalidations = 0
        var positions: [CGPoint?] = []
        let observer = view.objectWillChange.sink { invalidations += 1 }
        let overlay = view.mouseLocationPublisher.sink { positions.append($0) }
        defer {
            observer.cancel()
            overlay.cancel()
        }
        let point = CGPoint(x: 8, y: 10)
        view.mouseLocationInSurface = point
        view.mouseLocationInSurface = point

        // Recreated overlays start with the last position, including nil on exit.
        var replay: [CGPoint?] = []
        let second = view.mouseLocationPublisher.sink { replay.append($0) }
        defer { second.cancel() }
        view.mouseLocationInSurface = nil
        #expect(positions == [nil, point, nil])
        #expect(replay == [point, nil])
        #expect(invalidations == 0)
        view.hoverUrl = "https://example.com"
        #expect(invalidations == 1)
    }

    @Test func sessionMetadataSelectionIsPinnedToTheActiveScreen() {
        let selection = Ghostty.SurfaceView.sessionMetadataTextSelection

        #expect(selection.top_left.tag == GHOSTTY_POINT_ACTIVE)
        #expect(selection.top_left.coord == GHOSTTY_POINT_COORD_TOP_LEFT)
        #expect(selection.bottom_right.tag == GHOSTTY_POINT_ACTIVE)
        #expect(selection.bottom_right.coord == GHOSTTY_POINT_COORD_BOTTOM_RIGHT)
        #expect(!selection.rectangle)
    }

    @MainActor
    @Test func sessionRestorationKeepsTheLastNonEmptyWorkingDirectory() {
        let view = Ghostty.OSSurfaceView(
            id: nil,
            frame: .zero,
            initialWorkingDirectory: "/initial"
        )

        #expect(view.pwd == "/initial")
        #expect(view.lastKnownWorkingDirectory == "/initial")

        view.pwd = "/latest"
        #expect(view.lastKnownWorkingDirectory == "/latest")

        // OSC 7 uses an empty value to reset the current-directory UI. That
        // must not replace the stable directory written to the restore archive.
        view.pwd = ""
        #expect(view.pwd == "")
        #expect(view.lastKnownWorkingDirectory == "/latest")
    }

    @MainActor
    @Test func sessionRestorationDoesNotInventAWorkingDirectory() {
        let view = Ghostty.OSSurfaceView(id: nil, frame: .zero)
        let emptyView = Ghostty.OSSurfaceView(
            id: nil,
            frame: .zero,
            initialWorkingDirectory: ""
        )

        #expect(view.pwd == nil)
        #expect(view.lastKnownWorkingDirectory == nil)
        #expect(emptyView.pwd == nil)
        #expect(emptyView.lastKnownWorkingDirectory == nil)
    }

    @Test(arguments: [
        ("\u{0008}", true),
        ("\u{001F}", true),
        ("\u{007F}", false),
        (" ", false),
        ("h", false),
        ("", false),
        ("\u{0009}x", false),
        ("\u{0009}\u{0009}", false),
    ])
    func suppressesOnlySingleC0ControlTextWhileComposing(
        text: String,
        expected: Bool
    ) {
        #expect(
            Ghostty.SurfaceView.shouldSuppressComposingControlInput(
                text,
                composing: true
            ) == expected
        )
    }

    @Test func doesNotSuppressControlTextWhenNotComposing() {
        #expect(
            Ghostty.SurfaceView.shouldSuppressComposingControlInput(
                "\u{0008}",
                composing: false
            ) == false
        )
    }

    @Test func doesNotSuppressMissingText() {
        #expect(
            Ghostty.SurfaceView.shouldSuppressComposingControlInput(
                nil,
                composing: true
            ) == false
        )
    }
}
