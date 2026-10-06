import Combine
import Foundation
import SwiftUI

extension SwiftUI.Notification.Name {
    static let flashTerminalSelectionCopied = Self("com.flashghostty.terminalSelectionCopied")
}

/// Brief, surface-local feedback for an explicit selection copy.
struct FlashClipboardFeedbackOverlay: View {
    let surfaceView: Ghostty.SurfaceView

    @State private var copyEventID: UUID?

    var body: some View {
        ZStack {
            if copyEventID != nil {
                Label("Copied to Clipboard", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Copied to Clipboard")
                    .accessibilityIdentifier(
                        "terminal-surface.clipboard-feedback.\(surfaceView.id.uuidString)"
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 12)
        .padding(.bottom, 72)
        .allowsHitTesting(false)
        .onReceive(copyPublisher) { _ in
            copyEventID = UUID()
        }
        .task(id: copyEventID) {
            guard let eventID = copyEventID else { return }
            do {
                try await Task.sleep(for: .seconds(3))
            } catch {
                return
            }
            guard !Task.isCancelled, copyEventID == eventID else { return }
            copyEventID = nil
        }
    }

    private var copyPublisher: AnyPublisher<SwiftUI.Notification, Never> {
        NotificationCenter.default
            .publisher(for: .flashTerminalSelectionCopied, object: surfaceView)
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
