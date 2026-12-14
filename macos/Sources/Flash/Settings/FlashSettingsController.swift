import AppKit
import SwiftUI

@MainActor
final class FlashSettingsController: NSWindowController, NSWindowDelegate {
    private let model: FlashSettingsModel

    init(app: Ghostty.App) {
        model = FlashSettingsModel(app: app)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "FLASH-Ghostty Settings"
        window.identifier = NSUserInterfaceItemIdentifier("flash-settings")
        window.minSize = NSSize(width: 740, height: 580)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.setFrameAutosaveName("FlashSettingsWindow")
        window.contentView = NSHostingView(rootView: SettingsView(model: model))
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func show() {
        if window?.isVisible != true { model.discard() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // The application's Close menu items use these terminal-specific actions.
    // Route through performClose so keyboard shortcuts also ask about drafts.
    @IBAction func close(_ sender: Any) {
        window?.performClose(sender)
    }

    @IBAction func closeWindow(_ sender: Any) {
        window?.performClose(sender)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.isDirty else { return true }
        unsavedChangesAlert().beginSheetModal(for: sender) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                if self.model.apply() { sender.close() }
            case .alertSecondButtonReturn:
                self.model.discard()
                sender.close()
            default: break
            }
        }
        return false
    }

    func confirmBeforeQuitting() -> Bool {
        guard model.isDirty else { return true }
        guard window?.attachedSheet == nil else { return false }
        window?.makeKeyAndOrderFront(nil)
        switch unsavedChangesAlert().runModal() {
        case .alertFirstButtonReturn: return model.apply()
        case .alertSecondButtonReturn:
            model.discard()
            return true
        default: return false
        }
    }

    private func unsavedChangesAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Save your settings changes?"
        alert.informativeText = "Your changes have not been applied yet."
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Discard Changes")
        alert.addButton(withTitle: "Cancel")
        return alert
    }
}
