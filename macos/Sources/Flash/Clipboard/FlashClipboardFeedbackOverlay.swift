import Combine
import Foundation
import SwiftUI

extension SwiftUI.Notification.Name {
    static let flashTerminalSelectionCopied = Self("com.flashghostty.terminalSelectionCopied")
    static let flashBlockCopyFailed = Self("com.flashghostty.blockCopyFailed")
}

/// Brief, surface-local feedback for an explicit selection copy.
struct FlashClipboardFeedbackOverlay: View {
    let surfaceView: Ghostty.SurfaceView

    @State private var copyEventID: UUID?
    @State private var copyError: String?

    var body: some View {
        ZStack {
            if copyEventID != nil {
                Label(copyError ?? "Copied to Clipboard", systemImage: copyError == nil ? "checkmark.circle.fill" : "info.circle")
                    .font(FlashTheme.font(12, weight: .medium))
                    .foregroundStyle(FlashTheme.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(FlashTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: FlashTheme.cornerRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: FlashTheme.cornerRadius)
                            .strokeBorder(FlashTheme.selectionBorder)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(copyError ?? "Copied to Clipboard")
                    .accessibilityIdentifier(
                        "terminal-surface.clipboard-feedback.\(surfaceView.id.uuidString)"
                    )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.horizontal, 12)
        .padding(.bottom, 56)
        .allowsHitTesting(false)
        .onReceive(copyPublisher) { notification in
            copyError = notification.userInfo?["message"] as? String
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
            .merge(with: NotificationCenter.default.publisher(for: .flashBlockCopyFailed, object: surfaceView))
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}
